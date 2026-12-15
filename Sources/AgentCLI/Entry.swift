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
      if options.dictation {
        let channel = AgentPromptChannel(reader: .standardInput, writer: .standardOutput)
        try channel.send(AgentPromptChannel.version)
        let outcome: Outcome
        do {
          let request = try await channel.receive(String.self, until: .now.advanced(by: RunLimits().task))
          outcome = await runTask(request, model: model, fixture: fixture, channel: channel)
        } catch is CancellationError {
          // Escape can arrive after the handshake but before the prompt is read.
          outcome = Outcome(.cancelled, "Cancelled.")
        }
        try channel.finish(outcome)
        return exitStatus(outcome.status)
      }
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
    return exitStatus(outcome.status)
  }

  private func exitStatus(_ status: Status) -> Int32 {
    switch status {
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
               channel: AgentPromptChannel? = nil,
               approveSimulation: Bool = true, onSuggestion: @escaping (Route) -> Void = { _ in }) async -> Outcome {
    let worker = Task { @MainActor in
      do {
        // A simulation resolves only its synthetic target and the built-in
        // vocabulary. Never consult real installed apps for a fixture.
        let additionalApps = fixture?.apps ?? MacComputer.thirdPartyApps
        let plan = try await Planner.plan(request, model: model, forceModel: options.planner == .apple,
                                          dictated: options.dictation,
                                          additionalApps: additionalApps) { route in
          onSuggestion(route)
          if options.trace { diagnostic("[agent] model suggested \(route.rawValue)") }
        }
        if options.trace { diagnostic("[agent] route \(plan.command.route.rawValue)") }
        if options.dryRun { return plan.command.previewOutcome(autoApprove: options.autoApprove) }
        let computer: any Computer = fixture ?? MacComputer()
        let approve: AgentRuntime.Approval
        let clarify: AgentRuntime.Clarification?
        if let channel {
          approve = { preview, target in
            let answer = try await channel.ask(.approval(target: target, preview: preview))
            guard case .approve(let approved) = answer else { return false }
            return approved
          }
          clarify = { target, labels in
            let answer = try await channel.ask(.choose(target: target, labels: labels))
            guard case .select(let index) = answer else { return nil }
            return index
          }
        } else if fixture != nil {
          approve = { _, _ in approveSimulation }
          clarify = nil
        } else {
          if plan.command.route == .workflow && plan.command.needsApproval && !options.autoApprove {
            guard Self.canConfirm else {
              return Outcome(.approvalRequired, Self.approvalGuidance, route: .workflow, steps: [])
            }
            diagnostic("Return to this terminal to review each action that needs approval.")
          }
          approve = Self.confirm
          clarify = Self.canConfirm ? Self.chooseSearchBox : nil
        }
        let stepPlanner = options.planner == .apple || plan.isInferred ? model : nil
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

private extension AgentPromptChannel {
  func finish(_ outcome: Outcome) throws {
    var details: [String] = []
    for (index, step) in (outcome.steps ?? []).enumerated() where step.status == .success {
      details.append("\(index + 1). \(step.message)")
      details.append(contentsOf: step.items)
    }
    details.append(contentsOf: outcome.items)
    if outcome.status == .success && outcome.partial {
      details.append("Results are incomplete.")
    } else if outcome.steps?.last?.partial ?? outcome.partial {
      details.append("An action may have taken effect. Check the result before retrying.")
    }
    let message = outcome.status == .permissionDenied
      ? "Check access for Kbdcmd and kbdcmd-agent in System Settings → Privacy & Security → Accessibility."
      : TerminalText.escapeControls(outcome.message)
    try send(AgentPromptSession.Event.finished(status: outcome.status.rawValue, message: message,
      details: details.map(TerminalText.escapeControls)))
  }

  func ask(_ event: AgentPromptSession.Event) async throws -> AgentPromptSession.Answer {
    try Task.checkCancellation()
    try send(event)
    return try await receive(AgentPromptSession.Answer.self, until: .now.advanced(by: RunLimits().task))
  }
}
