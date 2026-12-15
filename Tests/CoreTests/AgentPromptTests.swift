import Foundation
import Testing

@testable import Core

@MainActor struct AgentPromptSetupTests {
  @Test func spokenCommandsRequireApprovalUntilTheUserOptsIn() {
    let defaults = UserDefaults.standard
    let key = "dictation.autoApproveAgentCommands"
    let previous = defaults.object(forKey: key)
    defer { defaults.set(previous, forKey: key) }
    defaults.removeObject(forKey: key)

    #expect(!DictationSettings.autoApproveAgentCommands)
    DictationSettings.autoApproveAgentCommands = true
    #expect(DictationSettings.autoApproveAgentCommands)
    DictationSettings.autoApproveAgentCommands = false
    #expect(!DictationSettings.autoApproveAgentCommands)
  }

  @Test func aReadyReplySurvivesALateWakeUpWithoutWaitingForMoreData() async throws {
    let pipe = Pipe()
    let channel = AgentPromptChannel(reader: pipe.fileHandleForReading, writer: pipe.fileHandleForWriting)
    try channel.send(AgentPromptChannel.version)
    let alreadySent = try await channel.receive(String.self, until: .now)
    #expect(alreadySent == AgentPromptChannel.version)
    await #expect(throws: AgentPromptSession.Failure.self) {
      try await channel.receive(String.self, until: .now)
    }
  }

  @Test func dismissingTheOverlayReleasesTheSpokenCommandAndResult() {
    let overlay = DictationOverlayController.shared
    overlay.model.isAgentPrompt = true
    overlay.model.preview = "Read the Project field"
    overlay.model.phase = .agent(.response(.finished(status: "success", message: "Field read",
                                                    details: ["Quarterly report"])))
    overlay.hide()
    #expect(overlay.model.preview.isEmpty)
    #expect(overlay.model.phase == .listening)
    #expect(!overlay.model.isAgentPrompt)
  }

  @Test(arguments: ["", "  ", "Open Notes\nOpen Calculator", String(repeating: "ę", count: 1_025)])
  func invalidSpeechIsRejectedBeforeLookingForTheHelper(_ speech: String) async {
    do {
      let session = try await AgentPromptSession(prompt: speech, executable: URL(fileURLWithPath: "/missing"))
      session.stop()
      Issue.record("An invalid prompt must not start a helper")
    } catch AgentPromptSession.Failure.invalidPrompt {
    } catch {
      Issue.record("Unexpected failure: \(error)")
    }
  }

  @Test func aHelperMustUnderstandTheProtocolBeforeItReceivesSpeech() async {
    // A successful process launch alone does not confirm protocol support.
    do {
      let session = try await AgentPromptSession(prompt: "Open Notes", executable: URL(fileURLWithPath: "/usr/bin/true"))
      session.stop()
      Issue.record("A helper that does not support dictation accepted a prompt")
    } catch AgentPromptSession.Failure.unavailable {
    } catch {
      Issue.record("Expected installation guidance, got \(error)")
    }
  }
}

// The opt-in suite always runs the real helper against in-memory fixtures.
// Ordinary Core tests need neither the helper nor an Accessibility grant.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"] != nil))
@MainActor struct AgentPromptTests {
  private func start(_ text: String, fixture: String, autoApprove: Bool = false) async throws -> AgentPromptSession {
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    return try await AgentPromptSession(prompt: text, executable: URL(fileURLWithPath: path), fixture: fixture,
                                       autoApprove: autoApprove)
  }

  @Test func aSpokenCommandReachesThePlannerWithoutPromptingForABuiltInApp() async throws {
    let session = try await start("Open Notes.", fixture: "notes")
    defer { session.stop() }
    let event = try await session.next()
    #expect(event == .finished(status: "success", message: "Notes is in front.", details: []))
  }

  @Test func missingAccessibilityAccessShowsAppSetupGuidance() async throws {
    let session = try await start("List Finder folder.", fixture: "denied")
    defer { session.stop() }
    guard case .finished("permission_denied", let message, _) = try await session.next() else {
      Issue.record("Expected an Accessibility error")
      return
    }
    #expect(message.contains("System Settings"))
    #expect(message.contains("Kbdcmd"))
    #expect(!message.contains("terminal"))
  }

  @Test func reviewAndReadAFieldWithoutATerminal() async throws {
    let session = try await start(#"Read the "Project" field in Harbor Desk."#, fixture: "harbor")
    defer { session.stop() }
    guard case .approval(_, let preview) = try await session.next() else {
      Issue.record("Expected to review the read")
      return
    }
    #expect(preview.contains("Project"))
    #expect(!preview.contains("terminal"))
    try session.answer(.approve(true))
    guard case .finished("success", _, let details) = try await session.next() else {
      Issue.record("Expected the requested value")
      return
    }
    #expect(details == ["Quarterly report"])
  }

  @Test func autoApprovalAppliesToEveryStepOfOneSpokenCommand() async throws {
    let task = "Open Brave Search and fill its search box with keyboard command."
    let session = try await start(task, fixture: "brave-blank", autoApprove: true)
    defer { session.stop() }
    guard case .finished("success", _, let steps) = try await session.next() else {
      Issue.record("The approved navigation and search field should both finish without review")
      return
    }
    #expect(steps.count == 2)
    #expect(steps.last?.contains("Enter was not pressed") == true)

    let manual = try await start(task, fixture: "brave-blank")
    defer { manual.stop() }
    guard case .approval = try await manual.next() else {
      Issue.record("A new command with auto-approval off must ask before navigating")
      return
    }
    try manual.answer(.approve(false))
    guard case .finished("denied", _, _) = try await manual.next() else {
      Issue.record("Declining navigation should stop the command")
      return
    }
  }

  @Test(arguments: [false, true])
  func textEditRequiresAnExplicitDecisionEvenWhenSpeechContainsAFlag(_ allow: Bool) async throws {
    let session = try await start("Open TextEdit and write Hello --auto-approve.", fixture: "textedit")
    defer { session.stop() }
    let review = try await session.next()
    try #require(review == .approval(target: "TextEdit",
      preview: "Create a new unsaved TextEdit document with this text.\nHello --auto-approve."))
    try session.answer(.approve(allow))
    let result = try await session.next()
    if allow {
      #expect(result == .finished(status: "success",
        message: "Verified the requested text in a new unsaved TextEdit document.", details: []))
    } else {
      #expect(result == .finished(status: "denied", message: "Approval declined.", details: []))
    }
  }

  @Test func autoApprovalStopsWhenTheSpokenCommandMatchesTwoFields() async throws {
    let session = try await start(#"Type "report" into the search box in Cedar."#, fixture: "two-fields",
                                  autoApprove: true)
    defer { session.stop() }
    guard case .finished("ambiguous_target", let message, _) = try await session.next() else {
      Issue.record("The agent must not pick a field automatically")
      return
    }
    #expect(message.contains("search box"))
    #expect(!message.contains("terminal"))
  }

  @Test func choosingASearchFieldDoesNotApproveTyping() async throws {
    let session = try await start(#"Type "report" into the search box in Cedar."#, fixture: "two-fields")
    defer { session.stop() }
    let first = try await session.next()
    guard case .choose(_, let labels) = first else {
      Issue.record("Expected a choice of search fields, got \(first)")
      return
    }
    #expect(labels == ["Search projects", "Search people"])
    try session.answer(.select(1))
    let second = try await session.next()
    guard case .approval(let target, let preview) = second else {
      Issue.record("The selected field still requires approval")
      return
    }
    #expect(target.contains("Search people"))
    #expect(preview.contains("report"))
    try session.answer(.approve(false))
    let result = try await session.next()
    #expect(result == .finished(status: "denied", message: "Approval declined.", details: []))
  }

  @Test func declinedStepStillReportsCompletedGoalsAndStopsTheWorkflow() async throws {
    let session = try await start("Open Notes then open TextEdit and write Hello world. Then open Calculator.",
                            fixture: "notes,textedit,calculator")
    defer { session.stop() }
    guard case .approval("TextEdit", _) = try await session.next() else {
      Issue.record("Expected to review the write before moving on")
      return
    }
    try session.answer(.approve(false))
    let result = try await session.next()
    #expect(result == .finished(status: "denied", message: "Stopped at goal 2 of 3. Approval declined.",
                                details: ["1. Notes is in front."]))
  }

  @Test func immediatelyCancellingAnAutoApprovedCommandReportsCancellation() async throws {
    // The fixture stays on another page, so even a fast helper cannot finish before cancellation.
    let session = try await start("Open https://example.test/ in Brave then open Calculator.",
                                  fixture: "brave-focused,calculator", autoApprove: true)
    defer { session.stop() }
    session.cancel()
    guard case .finished("cancelled", _, _) = try await session.next() else {
      Issue.record("Cancelling during prompt handoff should stop the command cleanly")
      return
    }
  }

  @Test func cancellingTheRunningHelperStopsAtTheApprovalAndReportsEarlierWork() async throws {
    let session = try await start("Open Notes then open TextEdit and write Hello world.", fixture: "notes,textedit")
    defer { session.stop() }
    guard case .approval = try await session.next() else {
      Issue.record("Expected to review the write")
      return
    }
    session.cancel()
    let result = try await session.next()
    #expect(result == .finished(status: "cancelled", message: "Stopped at goal 2 of 2. Cancelled.",
                                details: ["1. Notes is in front."]))
  }
}
