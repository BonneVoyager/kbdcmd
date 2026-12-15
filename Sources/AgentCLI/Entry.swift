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
        let promptReady = ["planner.txt", "page.txt", "next-step.txt", "task-plan.txt", "intent.txt", "controls.txt", "goal.txt", "section.txt"].allSatisfy {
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
      if !options.dryRun, let steps = outcome.steps {
        for (index, step) in steps.enumerated() where step.status == .success {
          print("\(prefix)\(index + 1). \(TerminalText.escapeControls(step.message))")
          for item in step.items { print("   \(TerminalText.escapeControls(item))") }
        }
      }
      if outcome.status == .success || outcome.status == .preview {
        print("\(prefix)\(options.dryRun ? "[preview] " : "")\(message)")
        for item in outcome.items { print("  \(TerminalText.escapeControls(item))") }
        if outcome.partial { print("Results are incomplete.") }
      } else {
        diagnostic("\(prefix)[\(outcome.status.rawValue)] \(message)")
        // A workflow can be partial solely because earlier goals succeeded.
        // Those verified steps are already printed above.
        if outcome.steps?.last?.partial ?? outcome.partial {
          diagnostic("An action may have taken effect. Check the result before retrying.")
        }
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

  func runTask(_ request: String, model: LocalPlanner?, fixture: FixtureWorkspace?,
               approveSimulation: Bool = true, onSuggestion: @escaping (Route) -> Void = { _ in }) async -> Outcome {
    let worker = Task { @MainActor in
      do {
        // A simulation resolves only its synthetic target and the built-in
        // vocabulary. Never consult real installed apps for a fixture.
        let additionalApps = fixture?.apps ?? MacComputer.thirdPartyApps
        let plan = try await Planner.plan(request, model: model, forceModel: options.planner == .apple,
                                          additionalApps: additionalApps) { route in
          onSuggestion(route)
          if options.trace { diagnostic("[agent] model suggested \(route.rawValue)") }
        }
        if options.trace { diagnostic("[agent] route \(plan.command.route.rawValue)") }
        if options.dryRun { return plan.command.previewOutcome(autoApprove: options.autoApprove) }
        let computer: any Computer
        let approve: AgentRuntime.Approval
        if let fixture {
          computer = fixture
          approve = { _, _ in approveSimulation }
        } else {
          if plan.command.route == .workflow && plan.command.needsApproval && !options.autoApprove {
            guard Self.canConfirm else {
              return Outcome(.approvalRequired, Self.approvalGuidance, route: .workflow, steps: [])
            }
            diagnostic("Return to this terminal to review each action that needs approval.")
          }
          computer = MacComputer()
          approve = Self.confirm
        }
        let stepPlanner = options.planner == .apple || plan.isInferred ? model : nil
        let clarify: AgentRuntime.Clarification? = fixture == nil && Self.canConfirm ? Self.chooseSearchBox : nil
        let runtime = AgentRuntime(computer: computer, stepPlanner: stepPlanner,
                                   autoApprove: options.autoApprove && approveSimulation, clarify: clarify, trace: { name in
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
                     partial: result.partial, decisions: result.decisions, steps: result.steps)
    }
    return result
  }

  private static var canConfirm: Bool { isatty(STDIN_FILENO) == 1 && isatty(STDERR_FILENO) == 1 }
  private static let approvalGuidance = "Review this request in an interactive terminal, or use --auto-approve for a trusted task."

  private static func confirm(_ preview: String, target: String) async throws -> Bool {
    guard canConfirm else { throw AgentError(.approvalRequired, approvalGuidance) }
    diagnostic("\nTarget  \(TerminalText.quoteField(target))")
    let lines = preview.components(separatedBy: "\n").map(TerminalText.quoteField)
    diagnostic("Request  " + lines.joined(separator: "\n         "))
    diagnostic("Type yes to confirm. Anything else cancels.")
    return try await answer() == "yes"
  }

  private static func chooseSearchBox(_ target: String, labels: [String]) async throws -> Int? {
    diagnostic("\nTarget  \(TerminalText.quoteField(target))")
    diagnostic("Which search box should I use?")
    for (index, label) in labels.enumerated() {
      diagnostic("  \(index + 1). \(TerminalText.quoteField(label))")
    }
    diagnostic("Enter a number to choose. Anything else cancels. You’ll review the text separately.")
    guard let input = try await answer(), let number = Int(input), (1...labels.count).contains(number) else { return nil }
    return number - 1
  }

  private static func answer() async throws -> String? {
    var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    while poll(&descriptor, 1, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
    try Task.checkCancellation()
    return descriptor.revents & Int16(POLLIN) != 0 ? readLine() : nil
  }
}
