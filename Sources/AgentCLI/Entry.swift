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
        let promptReady = ["planner.txt", "page.txt", "next-step.txt", "task-plan.txt", "intent.txt", "controls.txt", "goal.txt", "section.txt", "rewrite.txt"].allSatisfy {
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
        let captured = options.sourcePID.map { MacComputer(sourcePID: $0) }
        let channel = AgentPromptChannel(reader: .standardInput, writer: .standardOutput)
        try channel.send(AgentPromptChannel.version)
        let outcome: Outcome
        do {
          let request = try await channel.receive(AgentPromptChannel.Request.self, until: .now.advanced(by: RunLimits().task))
          outcome = await runTask(request.prompt, model: model, fixture: fixture, captured: captured,
                                  channel: channel, numberedButtons: request.buttons, previousPID: request.previousPID, grid: request.grid)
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
      let message = TerminalText.escapeControls(outcome.message, preservingLayout: options.dryRun || outcome.route == .localAnswer)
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

  @MainActor private static func transcriptLines(_ query: TranscriptQuery) async throws -> (lines: [String], partial: Bool) {
    let archive = MeetingTranscriptArchive.shared
    let dates = try query.interval()
    switch query.request {
    case .titles(let limit):
      let entries = try await archive.recent(limit: limit, during: dates)
      return (entries.map { "\($0.displayTitle.prefix(64)) · \($0.startedAt.formatted(date: .abbreviated, time: .shortened))" }, false)
    case .mentions(let phrase):
      let hits = try await archive.mentions(of: phrase, during: dates)
      let lines = hits.matches.map { hit in
        let date = hit.startedAt.formatted(date: .abbreviated, time: .shortened)
        return "\(hit.title) · \(date) · \(hit.line)"
      }
      return (lines, hits.partial)
    }
  }

  private func provider() -> LocalPlanner? {
    if options.planner == .rules || (options.planner == .auto && options.scenarios != nil) { return nil }
    return LocalPlanner(promptPath: options.prompt)
  }

  func runTask(_ request: String, model: LocalPlanner?, fixture: FixtureWorkspace?, captured: MacComputer? = nil,
               channel: AgentPromptChannel? = nil, numberedButtons: [String] = [], previousPID: pid_t? = nil,
               grid: AgentVoiceGrid? = nil, simulatedSpeech: Bool = false,
               approveSimulation: Bool = true, onSuggestion: @escaping (Route) -> Void = { _ in }) async -> Outcome {
    let worker = Task { @MainActor in
      do {
        // The menu app handles its own navigation directly. Expose the same
        // preview here without letting a fixture reach the running workspace.
        if let action = AgentWorkspaceAction(request) {
          if options.trace { diagnostic("[agent] route workspace") }
          if options.dryRun { return Outcome(.preview, action.preview, route: .workspace) }
          return Outcome(.unsupported, "Use Control Shift Space in Kbdcmd for this command.", route: .workspace)
        }
        // A simulation resolves only its synthetic target and the built-in
        // vocabulary. Never consult real installed apps for a fixture.
        let additionalApps = fixture?.apps ?? MacComputer.thirdPartyApps
        let dictated = options.dictation || (simulatedSpeech && fixture != nil)
        let computer: any Computer
        let foreground: AgentApp?
        if let fixture {
          computer = fixture
          foreground = dictated ? fixture.foreground : nil
        } else {
          let mac = captured ?? MacComputer()
          computer = mac
          foreground = mac.foreground
        }
        // Settings has no shortcut-down window. Give implicit commands a
        // labelled example only in its read-only preview. Never invent a
        // target for a real request, a captured window, or a fixture.
        let example = options.dryRun && options.dictation && fixture == nil && captured == nil
        let plan: Plan
        if let command = AgentVoiceGrid.Command(request) {
          if options.dryRun { return Outcome(.preview, command.preview, route: .workspace) }
          guard dictated, let grid, case .select(let number, let action) = command,
                let cell = grid.cell(number), let gesture = TelegramRequest.CellAction(rawValue: action.rawValue) else {
            throw AgentError(.unsupported, "Keep Telegram in front and say “Show grid” using Control Shift Space.")
          }
          plan = try Planner.telegramCell(gesture, point: CGPoint(x: cell.midX, y: cell.midY),
                                          window: grid.window, foreground: foreground)
        } else {
          guard grid == nil else { throw AgentError.stale }
          plan = try await Planner.plan(request, model: model, forceModel: options.planner == .apple,
                                        dictated: dictated, foreground: example ? .textEdit : foreground,
                                        previousApplication: fixture == nil ? captured?.capturePrevious(previousPID) : nil,
                                        additionalApps: additionalApps, numberedButtons: numberedButtons) { route in
            onSuggestion(route)
            if options.trace { diagnostic("[agent] model suggested \(route.rawValue)") }
          }
        }
        if options.trace { diagnostic("[agent] route \(plan.command.route.rawValue)") }
        if options.dryRun {
          let result = plan.command.previewOutcome(autoApprove: options.autoApprove)
          if example, let app = plan.foreground {
            return Outcome(.preview, "Example with \(app.rawValue) in front\n\(result.message)",
                           route: result.route, steps: result.steps)
          }
          return result
        }
        let approve: AgentRuntime.Approval
        let clarify: AgentRuntime.Clarification?
        if let channel {
          approve = { preview, target in
            let review: AgentPromptSession.Event
            switch plan.command {
            case .telegram(_, let request):
              review = .telegramReview(target: target, preview: preview, purpose: request == .sendDraft ? .send : .action)
            case .open(let app) where app.isTelegram:
              review = .telegramReview(target: target, preview: preview, purpose: .launch)
            default:
              review = .approval(target: target, preview: preview)
            }
            let answer = try await channel.ask(review)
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
          clarify = Self.canConfirm ? Self.chooseTarget : nil
        }
        let stepPlanner = options.planner == .apple || plan.isInferred ? model : nil
        // Simulations can never fall through to the user's real meetings.
        let lookup: AgentRuntime.TranscriptLookup? = fixture == nil ? Self.transcriptLines : nil
        let rewrite: AgentRuntime.Rewrite? = model == nil ? nil : Self.reviseSelection
        let runtime = AgentRuntime(computer: computer, stepPlanner: stepPlanner,
                                   autoApprove: options.autoApprove && approveSimulation,
                                   transcriptLookup: lookup, rewrite: rewrite, clarify: clarify, trace: { name in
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
  private static func reviseSelection(_ text: String, mode: SelectionLanguageTask) async throws -> String {
    let prompt = try Development.prompt(path: nil, filename: "rewrite.txt")
    return try await ApplePlanner(instructions: prompt).revise(text, mode: mode)
  }

  private static let approvalGuidance = "Review this request in an interactive terminal. Protected actions always require confirmation."

  private static func confirm(_ preview: String, target: String) async throws -> Bool {
    guard canConfirm else { throw AgentError(.approvalRequired, approvalGuidance) }
    diagnostic("\nTarget  \(TerminalText.quoteField(target))")
    let lines = preview.components(separatedBy: "\n").map(TerminalText.quoteField)
    diagnostic("Request  " + lines.joined(separator: "\n         "))
    diagnostic("Type yes to confirm. Anything else cancels.")
    return try await answer() == "yes"
  }

  private static func chooseTarget(_ target: String, labels: [String]) async throws -> Int? {
    diagnostic("\nTarget  \(TerminalText.quoteField(target))")
    diagnostic(target.hasPrefix("Telegram · ") ? "Which chat should I open?" : "Which search box should I use?")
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
    if outcome.status == .success, outcome.route == .telegram, case .readAloud = outcome.presentation {
      try send(AgentPromptSession.Event.readAloud(title: TerminalText.escapeControls(outcome.message),
                                                   lines: outcome.items.map(TerminalText.escapeControls)))
      return
    }
    if outcome.status == .success, !outcome.items.isEmpty,
       case .telegramChoices(let frames, let chats) = outcome.presentation {
      let labels = chats ? outcome.items.map { "Chat · " + $0 } : outcome.items
      try send(AgentPromptSession.Event.buttons(title: outcome.message, labels: labels, telegramFrames: frames))
      return
    }
    if outcome.status == .success, outcome.route == .listButtons, !outcome.items.isEmpty {
      try send(AgentPromptSession.Event.buttons(title: outcome.message, labels: outcome.items))
      return
    }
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
      : TerminalText.escapeControls(outcome.message, preservingLayout: outcome.status == .preview || outcome.route == .localAnswer)
    try send(AgentPromptSession.Event.finished(status: outcome.status.rawValue, message: message,
      details: details.map(TerminalText.escapeControls)))
  }

  func ask(_ event: AgentPromptSession.Event) async throws -> AgentPromptSession.Answer {
    try Task.checkCancellation()
    try send(event)
    return try await receive(AgentPromptSession.Answer.self, until: .now.advanced(by: RunLimits().task))
  }
}
