import Darwin
import Foundation
import AgentKit
import AgentMac
import Core

@main
struct Entry {
  static func main() {
    do {
      let options = try Options.parse()
      // Keep AppKit's main run loop alive for workspace and Accessibility notifications.
      let mainLoop = RunLoop.main
      mainLoop.add(Port(), forMode: .default)
      signal(SIGINT, SIG_IGN)
      let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
      let worker = Task { @MainActor in
        let status = await Runner(options: options).run()
        exit(status)
      }
      interrupt.setEventHandler { worker.cancel() }
      interrupt.resume()
      withExtendedLifetime(interrupt) { mainLoop.run() }
    } catch {
      Options.exit(withError: error)
    }
  }
}

func diagnostic(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}

func outputJSON(_ value: some Encodable) throws {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  print(TerminalText.escapeJSON(try encoder.encode(value)))
}

@MainActor
struct Runner {
  let options: Options

  func run() async -> Int32 {
    do {
      if options.doctor {
        let promptReady = ["planner.txt", "page.txt", "next-step.txt"].allSatisfy {
          (try? Development.prompt(path: nil, filename: $0)) != nil
        }
        let model = ApplePlanner.unavailableReason ?? (promptReady ? "Available" : "Missing planner prompts. Run make agent-install.")
        let access = MacComputer.accessibilityTrusted ? "Granted" : "Not granted"
        let apps = MacComputer.installedApps.filter { !$0.isThirdParty }.map(\.rawValue).joined(separator: ", ")
          + " and \(MacComputer.thirdPartyApps.count) third-party apps"
        if options.json {
          try outputJSON(["apple": model, "accessibility": access, "installed": apps])
        } else {
          print("Apple planner  \(model)\nAccessibility  \(access)\nInstalled apps found  \(apps)")
        }
        return 0
      }

      let model = provider()
      if let file = options.scenarios {
        return try await runScenarios(file, model: model)
      }
      let fixture = try options.fixture.map { try Development.fixture($0) }
      let outcome = await runTask(options.task.joined(separator: " "), model: model, fixture: fixture)
      return try display(outcome)
    } catch {
      let failure = error as? AgentError ?? AgentError(.invalidInput, "Check the prompt, fixture or scenario file.")
      return (try? display(Outcome(failure.status, failure.message))) ?? 1
    }
  }

  private func display(_ outcome: Outcome) throws -> Int32 {
    let mode = options.dryRun ? "preview" : (options.fixture != nil || options.scenarios != nil ? "fixture" : "live")
    if options.json {
      struct Result: Encodable {
        let mode: String
        let outcome: Outcome
      }
      try outputJSON(Result(mode: mode, outcome: outcome))
    } else {
      let message = TerminalText.escapeControls(outcome.message, preservingLayout: options.dryRun)
      let prefix = mode == "fixture" ? "[simulation] " : ""
      if outcome.status == .success || outcome.status == .preview {
        print("\(prefix)\(options.dryRun ? "[preview] " : "")\(message)")
        for item in outcome.items { print("  \(TerminalText.escapeControls(item))") }
        if outcome.partial { print("Results are incomplete.") }
      } else {
        diagnostic("\(prefix)[\(outcome.status.rawValue)] \(message)")
        if outcome.partial { diagnostic("An action may have taken effect. Check the result before retrying.") }
      }
    }
    switch outcome.status {
    case .success, .preview: return 0
    case .cancelled: return 130
    default: return 1
    }
  }

  private func provider() -> LocalPlanner? {
    if options.planner == .rules || (options.planner == .auto && options.scenarios != nil) { return nil }
    return LocalPlanner(promptPath: options.prompt)
  }

  func runTask(_ request: String, model: LocalPlanner?, fixture: FixtureComputer?,
               approveSimulation: Bool = true, onSuggestion: @escaping (Route) -> Void = { _ in }) async -> Outcome {
    let worker = Task { @MainActor in
      do {
        // A simulation resolves only its synthetic target and the built-in
        // vocabulary. Never consult real installed apps for a fixture.
        let additionalApps = fixture.map { [$0.app] } ?? MacComputer.thirdPartyApps
        let plan = try await Planner.plan(request, model: model, forceModel: options.planner == .apple,
                                          additionalApps: additionalApps) { route in
          onSuggestion(route)
          if options.trace { diagnostic("[agent] model suggested \(route.rawValue)") }
        }
        if options.trace { diagnostic("[agent] route \(plan.command.route.rawValue)") }
        if options.dryRun { return Outcome(.preview, plan.command.preview, route: plan.command.route) }
        let computer: any Computer
        let approve: AgentRuntime.Approval
        if let fixture {
          computer = fixture
          approve = { _, _ in approveSimulation }
        } else {
          computer = MacComputer()
          approve = Self.confirm
        }
        let stepPlanner = options.planner == .apple || plan.confirmInterpretation ? model : nil
        let runtime = AgentRuntime(computer: computer, stepPlanner: stepPlanner, trace: { name in
          if options.trace { diagnostic("[agent] \(name)") }
        }, approve: approve)
        return await runtime.run(plan)
      } catch is CancellationError {
        return Outcome(.cancelled, "Cancelled.")
      } catch let error as AgentError {
        return Outcome(error.status, error.message)
      } catch {
        return Outcome(.unsupported, "The request could not be interpreted.")
      }
    }
    let timer = Task.detached {
      try await Task.sleep(for: RunLimits().task)
      worker.cancel()
    }
    defer { timer.cancel() }
    let result = await withTaskCancellationHandler {
      await worker.value
    } onCancel: {
      worker.cancel()
    }
    if worker.isCancelled && !Task.isCancelled {
      return Outcome(.timeout, "The task timed out.", route: result.route, calls: result.calls,
                     partial: result.partial, decisions: result.decisions)
    }
    return result
  }

  private static func confirm(_ preview: String, target: String) async throws -> Bool {
    guard isatty(STDIN_FILENO) == 1, isatty(STDERR_FILENO) == 1 else {
      throw AgentError(.approvalRequired, "Run this command in an interactive terminal to review and approve it.")
    }
    diagnostic("\nTarget  \(TerminalText.quoteField(target))")
    diagnostic("Request  \(TerminalText.quoteField(preview))")
    diagnostic("Type yes to confirm. Anything else cancels.")
    var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    while poll(&descriptor, 1, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
    try Task.checkCancellation()
    return descriptor.revents & Int16(POLLIN) != 0 && readLine() == "yes"
  }
}
