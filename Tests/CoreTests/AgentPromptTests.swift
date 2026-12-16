import ApplicationServices
import Foundation
import Testing

@testable import Core

@MainActor struct AgentPromptSetupTests {
  @Test func spokenMeetingSummaryStaysInTheArchiveAndRespectsApproval() async throws {
    for speech in ["Give me a summary of my last meeting.", "Summarise the latest saved transcript.",
                   "Please summarize my most recent meeting transcript."] {
      let action = try #require(AgentWorkspaceAction(speech))
      var performed = 0
      for preview in [true, false] {
        let result = try await action.run(preview: preview, autoApprove: false, approve: { message in
          #expect(message.contains("Apple Intelligence"))
          return false
        }, perform: { _ in performed += 1; return nil })
        guard case .finished(let status, _, _) = result else { Issue.record("Missing summary outcome"); continue }
        #expect(status == (preview ? "preview" : "denied"))
      }
      #expect(performed == 0)
      _ = try await action.run(preview: false, autoApprove: false, approve: { _ in true },
                               perform: { _ in performed += 1; return nil })
      #expect(performed == 1)
    }
    for speech in ["Summarize this meeting.", "Summarize my last meeting and email it.", "Summarize my next meeting."] {
      #expect(AgentWorkspaceAction(speech) == nil)
    }
  }

  @Test func spokenRoutineReferencesRespectTheFullNameAndNeverGuess() throws {
    let a = AgentRoutine(name: "Writing setup", command: "Open Notes")
    let b = AgentRoutine(name: "My writing setup", command: "Open TextEdit")
    for speech in ["Run my writing setup routine.", "Start the writing setup routine.", "Run the writing setup."] {
      #expect(try AgentUtterance(speech, routines: [a]) == .task("Open Notes", preview: false))
    }
    #expect(try AgentUtterance("What routines do I have?", routines: [a]) == .routines(["Run Writing setup"]))
    #expect(try AgentUtterance("Preview run my writing setup.", routines: [a,b]) == .task("Open TextEdit", preview: true))
    #expect(throws: AgentRoutineError.self) { try AgentUtterance("Run my writing setup and send it.", routines: [a]) }
    #expect(try AgentUtterance("Start a five minute timer.", routines: [a]) == .task("Start a five minute timer.", preview: false))
  }

  @Test func spokenTimerFractionsHaveToBeCompleteAndUnambiguous() throws {
    for (speech, seconds) in [("Set a timer for a minute and a half.", 90),
                              ("Start a timer for an hour and a half.", 5400),
                              ("Set a timer for two and a half minutes.", 150),
                              ("Set a timer for half a minute.", 30)] {
      #expect(AgentWorkspaceAction(speech) == .timer(.start(seconds)))
    }
    for speech in ["Start a timer for a second and a half.", "Set a timer for 12 hours and a half.",
                   "Set a timer for half a minute then open Notes.", "Set a timer for one and a half."] {
      #expect(AgentWorkspaceAction(speech) == nil)
    }
  }

  @Test func settingsPreviewUsesTheSameLocalRoutineAsTheSpokenShortcut() async throws {
    let routine = AgentRoutine(name: "Coffee break", command: "Set a timer for five minutes")
    let routines = [routine]
    #expect(try await AgentPromptSession.preview("Run coffee break.", routines: routines) == AgentWorkspaceAction(routine.command)?.preview)
    #expect(try await AgentPromptSession.preview("List my routines", routines: routines) == "Run Coffee break")
    #expect(try await AgentPromptSession.preview("Preview, open live transcribe", routines: routines) == AgentWorkspaceAction("Open Live Transcribe")?.preview)
    await #expect(throws: (any Error).self) {
      _ = try await AgentPromptSession.preview("Run coffee break then send an email", routines: routines)
    }
  }

  @Test func aSpokenTimerIsBoundedAndNeedsACompleteRequest() async throws {
    let prompts = [("Start a timer for 20 minutes.", 1200), ("Set a five-minute timer.", 300),
                   ("Set a timer for twenty five minutes.", 1500), ("Please start a timer for a minute.", 60),
                   ("Start a timer for one hour and ten minutes.", 4200),
                   ("Start a timer for 3 minutes 45 seconds.", 225), ("Set a timer for half an hour.", 1800)]
    for (speech, seconds) in prompts {
      let command = try #require(AgentWorkspaceAction(speech))
      #expect(command == .timer(.start(seconds)))
      let preview = try await command.run(preview: true, autoApprove: true, approve: { _ in
        Issue.record("No approval for preview"); return false
      }, perform: { _ in
        Issue.record("Starting a timer in preview")
        return nil
      })
      guard case .finished("preview", let message, _) = preview else { Issue.record("Expected preview"); continue }
      #expect(message.contains("Kbdcmd"))
    }
    for speech in ["Do not start a timer.", "Start a timer.", "Start a timer for 3.", "Set a timer for 3.5 minutes.",
                   "Start a timer for 2 minutes and open Notes.", "Cancel the timer in Clock.", "Start a timer for 0 seconds.",
                   "Set a timer for ten minutes and seven minutes.", "Set a timer for twenty days."] {
      #expect(AgentWorkspaceAction(speech) == nil)
    }
    #expect(AgentWorkspaceAction("How much time is left on my timer?") == .timer(.status))
    #expect(AgentWorkspaceAction("Pause my timer.") == .timer(.pause))
    #expect(AgentWorkspaceAction("Resume the timer.") == .timer(.resume))
    #expect(AgentWorkspaceAction("Cancel the timer.") == .timer(.cancel))
  }

  @Test func timersCannotSilentlyOverwriteEachOtherAndOnlyFinishOnce() throws {
    let start = ContinuousClock.now
    var clock = AgentCountdown()
    #expect(throws: (any Error).self) { try clock.perform(.pause, at: start) }
    #expect(try clock.perform(.start(90), at: start).contains("1:30"))
    #expect(throws: (any Error).self) { try clock.perform(.start(50), at: start + .seconds(1)) }
    #expect(try clock.perform(.status, at: start + .milliseconds(1500)).contains("1:29"))
    #expect(try clock.perform(.pause, at: start + .seconds(15)).contains("1:15"))
    #expect(clock.deadline == nil)
    #expect(try clock.perform(.resume, at: start + .seconds(40)).contains("1:15"))
    #expect(clock.deadline == start + .seconds(115))
    let oldDeadline = clock.finishIfDue(at: start + .seconds(90))
    #expect(!oldDeadline)
    let firstExpiry = clock.finishIfDue(at: start + .seconds(116))
    #expect(firstExpiry)
    let duplicateExpiry = clock.finishIfDue(at: start + .seconds(117))
    #expect(!duplicateExpiry)
    #expect(clock.state == .finished)
    _ = try clock.perform(.cancel, at: start + .seconds(118))
    #expect(clock.state == .idle)
    _ = try clock.perform(.start(60), at: start + .seconds(120))
    _ = try clock.perform(.cancel, at: start + .seconds(130))
    let afterCancellation = clock.finishIfDue(at: start + .seconds(200))
    #expect(!afterCancellation)
    #expect(clock.state == .idle)
  }

  @Test func spokenKbdcmdNavigationIsExactAndPreviewsAndDenialsNeverOpenMeetings() async throws {
    let prompts: [(String, AgentWorkspaceAction)] = [
      ("Open Kbdcmd Settings.", .settings), ("Take me to Live Transcribe.", .liveTranscribe),
      ("Go to the Transcripts tab.", .transcripts), ("Open my most recent transcript.", .latestTranscript),
      ("Please open the latest transcript.", .latestTranscript), ("Show my last recording in Kbdcmd.", .latestTranscript)
    ]
    for (speech, target) in prompts {
      let command = try #require(AgentWorkspaceAction(speech))
      #expect(command == target)
      var approvals = 0
      var opened: [AgentWorkspaceAction] = []
      func attempt(_ preview: Bool, _ approved: Bool) async throws -> AgentPromptSession.Event {
        try await command.run(preview: preview, autoApprove: false, approve: { _ in
          approvals += 1
          return approved
        }) { action in
          opened.append(action)
          return nil
        }
      }
      guard case .finished("preview", let summary, _) = try await attempt(true, true) else {
        Issue.record("Missing preview"); continue
      }
      #expect(summary.contains("Kbdcmd") && opened.isEmpty && approvals == 0)
      if target == .latestTranscript || target == .transcripts {
        guard case .finished("denied", _, _) = try await attempt(false, false) else {
          Issue.record("Expected an approval"); continue
        }
        #expect(opened.isEmpty && approvals == 1)
      }
      _ = try await attempt(false, true)
      #expect(opened == [target])
    }
    for speech in ["Open Settings.", "Open System Settings.", "Don't open the last transcript.",
                   "Open my most recent transcript and email it.", "Open Notes and open the latest transcript.",
                   "Start Live Transcribe.", "Search transcripts for budget."] {
      #expect(AgentWorkspaceAction(speech) == nil)
    }
  }

  @Test func openingTheLatestMeetingStopsWhenTheMostRecentTimeIsAmbiguous() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = MeetingTranscriptArchive(directory: directory)
    await #expect(throws: (any Error).self) { try await archive.latestForVoice() }
    let instant = Date(timeIntervalSince1970: 1_755_600_000)
    _ = try await archive.save(id: UUID(), applicationName: "Zoom", startedAt: instant, duration: 35, text: "Text")
    let opened = try await archive.latestForVoice()
    #expect(opened.entry.startedAt == instant && opened.data == Data("Text".utf8))
    _ = try await archive.save(id: UUID(), applicationName: "Brave", startedAt: instant, duration: 35, text: "Other")
    await #expect(throws: (any Error).self) { try await archive.latestForVoice() }
  }

  @Test func spokenPreviewsNeverRunWhenDictationAddsPunctuation() throws {
    let writing = AgentRoutine(name: "Writing setup", command: "Open Notes and TextEdit side by side")
    for words in ["Preview, run writing setup.", "Preview. Run writing setup!", "Please preview: Run writing setup."] {
      #expect(try AgentUtterance(words, routines: [writing]) == .task(writing.command, preview: true))
    }
    #expect(try AgentUtterance("Please, run writing setup.", routines: [writing]) == .task(writing.command, preview: false))
    #expect(try AgentUtterance("Please list my routines.", routines: [writing]) == .routines(["Run Writing setup"]))
    #expect(try AgentUtterance("Preview: Search Notes for Run.", routines: []) == .task("Search Notes for Run.", preview: true))
    #expect(try AgentUtterance("Open Preview.", routines: []) == .task("Open Preview.", preview: false))
    #expect(throws: (any Error).self) { try AgentUtterance("Preview.", routines: []) }
  }

  @Test func routinesAreLocalExactWholeUtterancesAndNeverExpandOrdinaryDictation() throws {
    let suite = "test.kbdcmd.routines." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = AgentRoutineStore(defaults: defaults)
    let name = "Writing setup"
    let action = "Open Notes and TextEdit side by side"
    let routine = AgentRoutine(name: name, command: action)
    try store.save(routine)
    let reloaded = AgentRoutineStore(defaults: defaults)
    #expect(reloaded.routines == [routine])
    #expect(try AgentUtterance("Run WRITING setup.", routines: reloaded.routines) == .task(action, preview: false))
    #expect(try AgentUtterance("Preview run writing setup", routines: store.routines) == .task(action, preview: true))
    #expect(try AgentUtterance("Preview search Notes for coffee.", routines: []) == .task("search Notes for coffee.", preview: true))
    #expect(try AgentUtterance("List my routines.", routines: store.routines) == .routines(["Run Writing setup"]))
    #expect(try AgentUtterance("Don't run writing setup.", routines: store.routines) == .task("Don't run writing setup.", preview: false))
    for speech in ["Run Writing.", "Run writing setup and send it.", "Run writing setup then open Safari"] {
      #expect(throws: (any Error).self) { try AgentUtterance(speech, routines: store.routines) }
    }
    for (name, task) in [("WRITING   SETUP", "Open Maps"), ("", action), ("Nested", "Run writing setup"),
                         ("Other", "Preview this"), ("Bad", action + "\nOpen Calculator")] {
      #expect(throws: (any Error).self) { try store.save(.init(name: name, command: task)) }
    }
    var shortcut = FnStateMachine()
    _ = shortcut.handle(.fnDown, at: 0)
    _ = shortcut.handle(.holdTimerFired, at: 1)
    _ = shortcut.handle(.fnUp, at: 1.1)
    #expect(shortcut.delivery(for: "Run writing setup.", mode: .type, replacements: .empty) == .insert("Run writing setup.", .type))
    try store.delete(routine)
    #expect(AgentRoutineStore(defaults: defaults).routines.isEmpty)
    #expect(throws: (any Error).self) { try AgentUtterance("Run Writing setup", routines: store.routines) }
  }

  @Test func previousAppOnlyRefersToTheLastDistinctActivationAndExpiresOnReset() throws {
    var history = AgentRecentApps<Int>()
    history.activated(10)
    #expect(history.previous(before: 10) == nil)
    history.activated(20)
    history.activated(20)
    #expect(history.previous(before: 20) == 10)
    #expect(history.previous(before: 30) == nil)
    history.activated(30)
    #expect(history.previous(before: 30) == 20)
    history.clear()
    #expect(history.previous(before: 30) == nil)
  }

  @Test func privateChannelIncludesPreviousIdentityOnlyWhenRequested() throws {
    let request = AgentPromptChannel.Request(prompt: "Switch to my previous app.", buttons: [], previousPID: 20)
    let encoded = try JSONEncoder().encode(request)
    let decoded = try JSONDecoder().decode(AgentPromptChannel.Request.self, from: encoded)
    #expect(decoded.previousPID == 20)
    let simple = AgentPromptChannel.Request(prompt: "Take a note that we need to order more coffee.", buttons: [], previousPID: 20)
    #expect(simple.previousPID == nil)
    let legacy = try JSONDecoder().decode(AgentPromptChannel.Request.self, from: Data(#"{"prompt":"Click number two","buttons":["Help","Back"]}"#.utf8))
    #expect(legacy.previousPID == nil)
  }

  @Test func spokenChoicesAreBoundToOneWindowAndExpire() {
    let active = AXUIElementCreateApplication(getpid())
    let target = AgentPromptSource(processID: getpid(), window: active)
    let changed = AgentPromptSource(processID: getpid(), window: AXUIElementCreateSystemWide())
    let noWindow = AgentPromptSource(processID: getpid(), window: nil)
    #expect(target.isSameWindow(as: target))
    #expect(!target.isSameWindow(as: changed))
    #expect(!target.isSameWindow(as: AgentPromptSource(processID: 1, window: active)))
    #expect(!noWindow.isSameWindow(as: noWindow))
    let start = ContinuousClock.now
    let offer = AgentButtonOffer(source: target, labels: ["Play"], shownAt: start)
    #expect(offer.buttons(in: target, at: start) == ["Play"])
    #expect(offer.buttons(in: changed, at: start).isEmpty)
    #expect(offer.buttons(in: nil, at: start).isEmpty)
    #expect(offer.buttons(in: target, at: start.advanced(by: .seconds(30))).isEmpty)
    #expect(AgentButtonOffer(source: noWindow, labels: ["Play"]).buttons(in: noWindow).isEmpty)
  }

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
  @Test func settingsCanExplainAnImplicitTargetWithoutUsingALiveWindow() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    for (prompt, needsExample) in [("Count the words in my selection", true), ("Put this window on the left", true),
                                    ("Open Notes", false), ("Start a timer for five minutes", false)] {
      let session = try await AgentPromptSession(prompt: prompt, executable: URL(fileURLWithPath: path), previewOnly: true)
      defer { session.stop() }
      guard case .finished("preview", let message, _) = try await session.next() else {
        Issue.record("No settings preview for \(prompt)"); continue
      }
      #expect(message.contains("Example with TextEdit in front") == needsExample, "\(message)")
    }
  }

  @Test func aSpokenPreviewNeverActivatesAppsEvenWhenAutoApprovalIsEnabled() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    let preview = try await AgentPromptSession(prompt: "Open Notes and TextEdit side by side.",
      executable: URL(fileURLWithPath: path), fixture: "denied", autoApprove: true, previewOnly: true)
    defer { preview.stop() }
    guard case .finished("preview", let steps, _) = try await preview.next() else {
      Issue.record("A preview must stop before asking permission or touching the Mac")
      return
    }
    #expect(steps.contains("Notes") && steps.contains("TextEdit") && steps.contains("on the right"))
  }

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

  @Test func spokenEditsShowBothVersionsEvenWithAutoApproval() async throws {
    let session = try await start("Make the selection uppercase.", fixture: "selection", autoApprove: true)
    defer { session.stop() }
    guard case .approval(let app, let preview) = try await session.next() else {
      Issue.record("Replacing a selection needs explicit review")
      return
    }
    #expect(app.contains("TextEdit"))
    #expect(preview.contains("The release notes are ready."))
    #expect(preview.contains("THE RELEASE NOTES ARE READY."))
    try session.answer(.approve(true))
    guard case .finished("success", let message, let details) = try await session.next() else {
      Issue.record("Expected an independently verified edit")
      return
    }
    #expect(!message.contains("release notes") && details.isEmpty)
  }

  @Test func spokenActionUsesTheActiveWindowWithoutNamingAnApp() async throws {
    let session = try await start("Center this window.", fixture: "player")
    defer { session.stop() }
    guard case .approval(let app, let preview) = try await session.next() else {
      Issue.record("Expected the focused app and layout for review")
      return
    }
    #expect(app.contains("Example Player"))
    #expect(preview.contains("Center"))
    try session.answer(.approve(true))
    guard case .finished("success", _, _) = try await session.next() else {
      Issue.record("Expected verified placement")
      return
    }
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

  @Test func spokenHelpAndRecoveryDoNotPointToTheTerminal() async throws {
    let help = try await start("What can I click here?", fixture: "player")
    defer { help.stop() }
    guard case .buttons(_, let examples, nil) = try await help.next() else {
      Issue.record("Expected numbered buttons in the result overlay")
      return
    }
    #expect(examples == ["Play"])
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    let select = try await AgentPromptSession(prompt: "Click number one.", executable: URL(fileURLWithPath: path),
                                              fixture: "player", numberedButtons: examples)
    defer { select.stop() }
    guard case .approval(let app, let preview) = try await select.next() else {
      Issue.record("A spoken number must still show the exact button before pressing it")
      return
    }
    #expect(app.contains("Player"))
    #expect(preview.contains("Play"))
    try select.answer(.approve(false))
    guard case .finished("denied", _, _) = try await select.next() else {
      Issue.record("Declining a numbered button must cancel the action")
      return
    }
    let expired = try await start("Click number one.", fixture: "player", autoApprove: true)
    defer { expired.stop() }
    guard case .finished("ambiguous_target", let instruction, _) = try await expired.next() else {
      Issue.record("A spoken number must never fall back to a button or index")
      return
    }
    #expect(instruction.contains("Show numbers"))
    let bad = try await start("Do the impossible.", fixture: "player")
    defer { bad.stop() }
    guard case .finished(_, let message, let details) = try await bad.next() else {
      Issue.record("Expected guidance for an unsupported request")
      return
    }
    #expect(!message.contains("--help"))
    #expect(details.contains { $0.contains("What can I say") })
    #expect(details.contains { $0.contains("Do the impossible.") })
  }

  @Test func spokenReviewAnswersAreExactBoundedAndWindowScoped() throws {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    let other = AgentPromptSource(processID: getpid(), window: AXUIElementCreateSystemWide())
    let now = ContinuousClock.now
    let choice = try #require(AgentSpokenReview(.choose(target: "Search", labels: ["A", "B"]), source: source, at: now))
    let review = try #require(AgentSpokenReview(.telegramReview(target: "Design", preview: "Draft", purpose: .action), source: source, at: now))
    let send = try #require(AgentSpokenReview(.telegramReview(target: "Design", preview: "Hello", purpose: .send), source: source, at: now))
    #expect(try choice.answer("Choose number two.", beganIn: source, nowIn: source) == .select(1))
    #expect(try choice.answer("Cancel.", beganIn: source, nowIn: source) == .select(nil))
    #expect(try review.answer("Approve action.", beganIn: source, nowIn: source) == .approve(true))
    #expect(try review.answer("Open Notes.", beganIn: source, nowIn: source) == nil)
    #expect(try send.answer("Confirm send!", beganIn: source, nowIn: source) == .approve(true))
    #expect(try send.answer("Never mind.", beganIn: source, nowIn: source) == .approve(false))
    for phrase in ["yes", "Approve action", "Send it", "Don't confirm send.", "Confirm send and open Safari."] {
      #expect(try send.answer(phrase, beganIn: source, nowIn: source) != .approve(true))
    }
    #expect(throws: (any Error).self) { try send.answer("Confirm send", beganIn: other, nowIn: source) }
    #expect(throws: (any Error).self) { try send.answer("Confirm send", beganIn: source, nowIn: other) }
    #expect(throws: (any Error).self) { try send.answer("Confirm send", beganIn: source, nowIn: source, at: now.advanced(by: .seconds(31))) }
    #expect(AgentSpokenReview(.approval(target: "TextEdit", preview: "Edit"), source: source) == nil)
    #expect(AgentSpokenReview(.telegramReview(target: "Zoe", preview: "Hi", purpose: .send), source: nil) == nil)
  }

  @Test func aSecondUtteranceCanResumeTheSameTelegramReviewOnlyOnce() async throws {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    let session = try await start("Draft a reply in Telegram saying see you Friday.", fixture: "telegram", autoApprove: true)
    defer { session.stop() }
    let event = try await session.next()
    guard case .telegramReview(let target, let preview, .action) = event else {
      Issue.record("The Telegram draft needs review even with automatic approval. \(event)")
      return
    }
    #expect(target.contains("Design"))
    #expect(preview.contains("see you Friday."))
    let review = try #require(session.spokenReview(for: event, source: source))
    let reading = Task { try await session.next() }
    await Task.yield()
    reading.cancel()
    _ = try? await reading.value
    #expect(try review.reply("Approve action.", beganIn: source, nowIn: source))
    #expect(throws: (any Error).self) { try review.reply("Approve action.", beganIn: source, nowIn: source) }
    guard case .finished("success", let message, _) = try await session.next() else {
      Issue.record("The original review should resume"); return
    }
    #expect(message.contains("unsent"))
  }

  @Test func aSpokenGridUsesTopLeftCoordinatesAndOnlyExplicitCells() throws {
    let frame = CGRect(x: -1200, y: -100, width: 900, height: 630)
    let grid = try #require(AgentVoiceGrid(window: frame))
    #expect(grid.cell(1) == CGRect(x: -1200, y: -100, width: 300, height: 210))
    #expect(grid.cell(9) == CGRect(x: -600, y: 320, width: 300, height: 210))
    #expect(grid.cell(0) == nil)
    #expect(grid.cell(10) == nil)
    let zoom = try #require(grid.zoomed(into: 5))
    #expect(zoom.cell(3) == CGRect(x: -700, y: 110, width: 100, height: 70))
    #expect(zoom.parent == grid)
    #expect(AgentVoiceGrid(window: .zero) == nil)
    #expect(AgentVoiceGrid.Command("Show grid in Telegram.") == .show)
    #expect(AgentVoiceGrid.Command("Zoom into five.") == .zoom(5))
    #expect(AgentVoiceGrid.Command("Go back one level.") == .out)
    #expect(AgentVoiceGrid.Command("What's in cell two?") == .select(2, .identify))
    #expect(AgentVoiceGrid.Command("Click cell seven.") == .select(7, .press))
    #expect(AgentVoiceGrid.Command("Right click cell three.") == .select(3, .menu))
    #expect(AgentVoiceGrid.Command("Hide the grid.") == .hide)
    for phrase in ["Click number one.", "Show grid then click cell six.", "Tap cell ten", "Don't click cell two.", "Zoom 2 3"] {
      #expect(AgentVoiceGrid.Command(phrase) == nil)
    }
  }

  @Test func gridCellGoesThroughThePrivatePipeAndNeedsAnExactControl() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    let grid = try #require(AgentVoiceGrid(window: CGRect(x: 0, y: 0, width: 900, height: 600)))
    for (speech, status) in [("Click cell five.", "success"), ("Click cell one.", "unsupported"),
                             ("What's in cell five?", "success"), ("Right click cell five.", "success")] {
      let session = try await AgentPromptSession(prompt: speech, executable: URL(fileURLWithPath: path),
                                                fixture: "telegram", autoApprove: true, grid: grid)
      defer { session.stop() }
      var event = try await session.next()
      if status == "success", !speech.contains("?") {
        guard case .telegramReview(_, let preview, .action) = event else { Issue.record("Missing grid review for \(speech)"); continue }
        #expect(preview.contains("Chat info"))
        try session.answer(.approve(true))
        event = try await session.next()
      }
      if speech.hasPrefix("Right click") {
        guard case .buttons(_, let actions, _) = event else { Issue.record("Missing menu choices"); continue }
        #expect(actions.contains("Reply"))
        #expect(!actions.contains("Delete"))
        continue
      }
      guard case .finished(let result, let message, _) = event else { Issue.record("Missing result"); continue }
      #expect(result == status)
      if status == "success" { #expect(message.contains("Chat info")) }
    }
    let missing = try await start("Click cell five.", fixture: "telegram")
    defer { missing.stop() }
    guard case .finished("unsupported", _, _) = try await missing.next() else {
      Issue.record("A cell cannot run without a current grid.")
      return
    }
  }

  @Test func telegramSendNeedsAFreshSpokenConfirmationWithTheIntendedText() async throws {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    for (reply, status) in [("Approve action.", "denied"), ("Cancel.", "denied"), ("Confirm send.", "success")] {
      let session = try await start("Send this draft.", fixture: "telegram-draft", autoApprove: true)
      defer { session.stop() }
      let event = try await session.next()
      guard case .telegramReview(let target, let preview, .send) = event else {
        Issue.record("Expected explicit send review, got \(event)")
        return
      }
      #expect(target.contains("Zoe"))
      #expect(preview.contains("How about Friday?"))
      let review = try #require(session.spokenReview(for: event, source: source))
      guard try review.reply(reply, beganIn: source, nowIn: source) else {
        Issue.record("A mismatched approval should deny the pending send.")
        continue
      }
      guard case .finished(let result, _, _) = try await session.next() else {
        Issue.record("Should complete once after the confirmation")
        continue
      }
      #expect(status == result)
    }
  }

  @Test func onlyAnExplicitReviewedReadAloudRequestCarriesPlaybackInstructions() async throws {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    let show = try await start("Read the last two messages.", fixture: "telegram", autoApprove: true)
    defer { show.stop() }
    guard case .finished("success", _, let lines) = try await show.next() else {
      Issue.record("Reading should be silent by default")
      return
    }
    #expect(lines.count == 2)
    let session = try await start("Read the last message aloud.", fixture: "telegram", autoApprove: true)
    defer { session.stop() }
    let event = try await session.next()
    let review = try #require(session.spokenReview(for: event, source: source))
    #expect(try review.reply("Approve action.", beganIn: source, nowIn: source))
    guard case .readAloud(let title, let spoken) = try await session.next() else {
      Issue.record("Expected explicit playback through the app’s private pipe")
      return
    }
    #expect(title.contains("Design"))
    #expect(spoken == ["Emil · Friday at five works."])
  }

  @Test func aSpokenChatListCanBeUsedWithoutRepeatingANameOrBadge() async throws {
    let list = try await start("List unread chats.", fixture: "telegram", autoApprove: true)
    defer { list.stop() }
    guard case .buttons(_, let labels, .some) = try await list.next() else {
      Issue.record("Chat results should be a numbered voice offer")
      return
    }
    #expect(labels == ["Chat · Design · 2 unread", "Chat · Trip planning · 4 unread"])
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    let session = try await AgentPromptSession(prompt: "Open number two.", executable: URL(fileURLWithPath: path),
                                               fixture: "telegram", autoApprove: true, numberedButtons: labels)
    defer { session.stop() }
    guard case .finished("success", let result, _) = try await session.next() else {
      Issue.record("Expected to open the offered chat after checking its title")
      return
    }
    #expect(result.contains("Trip planning"))
  }

  @Test func aSpokenMessageCanFindANonVisibleContactAndResumeAfterChoosingTheirName() async throws {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    let session = try await start("Send a message to Alex on Telegram saying Friday works.", fixture: "telegram-contacts", autoApprove: true)
    defer { session.stop() }
    let search = try await session.next()
    guard case .telegramReview(_, let query, .action) = search else {
      Issue.record("Expected a query review, got \(search)")
      return
    }
    #expect(query.contains("Alex"))
    #expect(!query.contains("Friday"))
    let first = try #require(session.spokenReview(for: search, source: source))
    #expect(try first.reply("Approve action.", beganIn: source, nowIn: source))
    let choice = try await session.next()
    guard case .choose(let target, let names) = choice else {
      Issue.record("Expected voice resolution, got \(choice)")
      return
    }
    #expect(target.contains("chat"))
    #expect(names == ["Alex Smith · @smith_example", "Alex Novak"])
    #expect(throws: (any Error).self) { try first.reply("Approve action.", beganIn: source, nowIn: source) }
    let second = try #require(session.spokenReview(for: choice, source: source))
    #expect(try second.reply("Choose number two.", beganIn: source, nowIn: source))
    let draft = try await session.next()
    guard case .telegramReview(let recipient, let text, .action) = draft else {
      Issue.record("Selecting a name does not authorize writing")
      return
    }
    #expect(recipient.contains("Alex Novak"))
    #expect(text.contains("Friday works."))
    let final = try #require(session.spokenReview(for: draft, source: source))
    #expect(try final.reply("Approve action.", beganIn: source, nowIn: source))
    guard case .finished("success", let result, _) = try await session.next() else {
      Issue.record("Expected the unsent draft")
      return
    }
    #expect(result.contains("unsent"))
  }

  @Test func telegramNumbersStayAttachedToTheirListEntriesAcrossDisplaysAndMissingFrames() throws {
    let grid = try #require(AgentVoiceGrid(window: CGRect(x: -1200, y: -80, width: 900, height: 630)))
    let frames: [CGRect?] = [
      CGRect(x: -1198, y: -30, width: 280, height: 60), nil,
      CGRect(x: 800, y: 200, width: 150, height: 150),
      CGRect(x: -1198, y: -27, width: 280, height: 60),
      CGRect(x: -330, y: 0, width: 30, height: 30)
    ]
    let badges = grid.badges(for: frames)
    #expect(badges.map(\.number) == [1, 5])
    #expect(badges[0].center.y == 80)
    #expect(badges[0].center.x < 35)
    #expect(badges[1].center.x >= 870 && badges[1].center.x < 890)
  }

  @Test func gridCellHomophonesAreAcceptedOnlyAfterAnExactGridCommand() {
    #expect(AgentVoiceGrid.Command("Right click cell to.") == .select(2, .menu))
    #expect(AgentVoiceGrid.Command("Click cell free.") == .select(3, .press))
    #expect(AgentVoiceGrid.Command("What is in cell for?") == .select(4, .identify))
    #expect(AgentVoiceGrid.Command("Click cell too!") == .select(2, .press))
    #expect(AgentVoiceGrid.Command("Click for.") == nil)
    #expect(AgentVoiceGrid.Command("Zoom for a moment.") == nil)
    #expect(AgentVoiceGrid.Command("Hide the numbers.") == .hide)
    #expect(AgentVoiceGrid.Command("Do not press cell four.") == nil)
  }

  @Test func launchingTelegramByVoiceCanBeApprovedFromAnotherApp() async throws {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    for (spoken, status) in [("Approve action.", "success"), ("Cancel.", "denied"), ("Confirm send.", "denied")] {
      let session = try await start("Open Telegram.", fixture: "notes,telegram")
      defer { session.stop() }
      let event = try await session.next()
      guard case .telegramReview(let target, _, .launch) = event else {
        Issue.record("Expected a voice-answerable launch review, got \(event)")
        continue
      }
      #expect(target.contains("Telegram"))
      let review = try #require(session.spokenReview(for: event, source: source))
      #expect(try review.reply(spoken, beganIn: source, nowIn: source))
      guard case .finished(let result, _, _) = try await session.next() else {
        Issue.record("Expected the launch to finish")
        continue
      }
      #expect(result == status)
    }
  }

  @Test func telegramNumbersStayInTheirWindowButCanFollowAnExplicitSwitchToTelegram() {
    let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
    let anotherWindow = AgentPromptSource(processID: getpid(), window: AXUIElementCreateSystemWide())
    let otherApp = AgentPromptSource(processID: 1, window: AXUIElementCreateSystemWide())
    let unknown = AgentPromptSource(processID: getpid(), window: nil)
    #expect(source.acceptsTelegramOffer(from: source))
    #expect(source.acceptsTelegramOffer(from: otherApp))
    #expect(!anotherWindow.acceptsTelegramOffer(from: source))
    #expect(!unknown.acceptsTelegramOffer(from: otherApp))
    #expect(!source.acceptsTelegramOffer(from: unknown))
  }

  @Test func aWindowlessDesktopCanApproveOnlyOpeningTelegramInTheSameForegroundApp() async throws {
    let source = AgentPromptSource(processID: getpid(), window: nil)
    let other = AgentPromptSource(processID: 1, window: nil)
    let session = try await start("Open Telegram.", fixture: "notes,telegram")
    defer { session.stop() }
    let event = try await session.next()
    let review = try #require(session.spokenReview(for: event, source: source))
    #expect(throws: (any Error).self) { try review.reply("Approve action.", beganIn: source, nowIn: other) }
    #expect(try review.reply("Approve action.", beganIn: source, nowIn: source))
    guard case .finished("success", _, _) = try await session.next() else {
      Issue.record("The desktop launch didn't finish.")
      return
    }
    #expect(AgentSpokenReview(.telegramReview(target: "Zoe", preview: "Draft", purpose: .action), source: source) == nil)
    #expect(AgentSpokenReview(.telegramReview(target: "Zoe", preview: "Send", purpose: .send), source: source) == nil)
    #expect(AgentSpokenReview(.choose(target: "Telegram", labels: ["Zoe"]), source: source) == nil)
  }

  @Test func voiceScrollNeedsAGridAndAVisiblePanelAndCanBeDenied() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KBDCMD_TEST_AGENT"])
    let grid = try #require(AgentVoiceGrid(window: CGRect(x: 0, y: 0, width: 900, height: 600)))
    for (speech, expected) in [("Scroll down in cell six.", "success"), ("Scroll up cell six.", "denied"),
                               ("Scroll down in cell one.", "unsupported")] {
      let session = try await AgentPromptSession(prompt: speech, executable: URL(fileURLWithPath: path),
                                                fixture: "telegram", grid: grid)
      defer { session.stop() }
      var event = try await session.next()
      if expected != "unsupported" {
        guard case .telegramReview(let panel, let preview, .action) = event else {
          Issue.record("Missing scroll review for \(speech)")
          continue
        }
        #expect(panel.contains("Right panel"))
        #expect(preview.contains("Scroll"))
        try session.answer(.approve(expected == "success"))
        event = try await session.next()
      }
      guard case .finished(let status, _, _) = event else { Issue.record("Expected a status"); continue }
      #expect(status == expected)
    }
    #expect(AgentVoiceGrid.Command("Scroll down in cell zero.") == nil)
    #expect(AgentVoiceGrid.Command("Scroll up in cell 2 and send.") == nil)
  }
}
