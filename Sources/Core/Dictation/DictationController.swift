import AppKit
import Foundation
import os

extension FnStateMachine {
  enum Delivery: Equatable {
    case insert(String, DictationSettings.InsertMode)
    case agent(String)
    case noSpeech
  }

  // Only an ordinary dictation can reach cursor formatting or paste recovery.
  func delivery(for text: String, mode: DictationSettings.InsertMode, replacements: WordReplacements) -> Delivery? {
    guard state == .transcribing || state == .processingAgent else { return nil }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noSpeech }
    if state == .processingAgent { return .agent(replacements.applying(to: text).text) }
    return .insert(text, mode)
  }
}

// Drives FnStateMachine from the CGEvent tap and executes its effects. All
// handle* methods are called from the tap callback on the main run loop and
// keep synchronous work short. Ordinary dictation keeps the insertion target
// captured when it starts.
public final class DictationController {
  public static let shared = DictationController()

  private let log = Logger(subsystem: "org.libred.kbdcmd", category: "dictation")

  private var machine = FnStateMachine()
  private var fnWasDown = false
  private var fnModifierDown = false
  private enum FnToggleGesture { case none, stopOnRelease, justStarted }
  private var fnToggleGesture = FnToggleGesture.none
  private var shortcutInput = TranscribeShortcutInput()
  private var agentInput = TranscribeShortcutInput()
  public var agentShortcutEnabled = DictationSettings.agentShortcutEnabled {
    didSet {
      DictationSettings.agentShortcutEnabled = agentShortcutEnabled
      if !agentShortcutEnabled { recentApps.clear() }
      if !agentShortcutEnabled && machine.isAgentSession { deactivate() }
    }
  }
  public var transcribeShortcut = DictationSettings.transcribeShortcut {
    didSet { DictationSettings.transcribeShortcut = transcribeShortcut }
  }
  public var isEditingTranscribeShortcut = false
  private var holdTimer: DispatchWorkItem?
  private var tapTimer: DispatchWorkItem?
  private var maxSessionTimer: DispatchWorkItem?
  private var transcribeTask: Task<Void, Never>?
  public var onAgentWorkspaceAction: (@MainActor (AgentWorkspaceAction) async throws -> String?)?
  private var cancelAgent: (() -> Void)?
  private struct WaitingReview {
    let reply: AgentPromptSession.SpokenReply
    let source: AgentPromptSource?
    let autoApprove: Bool
    let stop: () -> Void
  }
  private var waitingReview: WaitingReview?
  private let voiceGrid = AgentVoiceGridOverlay()
  private var previewTask: Task<Void, Never>?
  private var sessionGeneration: UInt = 0
  private var sessionTarget: TextInserter.Target?
  private var sessionAutoApprove = false
  private var agentSource: AgentPromptSource?
  private var activationObserver: NSObjectProtocol?
  private var recentApps = AgentRecentApps<NSRunningApplication>()
  private var previousApp: NSRunningApplication?
  private var numberedButtons: [String] = []
  private var sessionSelection = SpeechUse.dictation.selection()
  private var sessionReplacements = WordReplacementStore.shared.dictation
  private var startCueGeneration = 0
  private var startCue: DispatchWorkItem?
  // Bumped per session so a cancelled preview loop that is already awaiting a
  // transcription cannot write its stale text into the next session's overlay.
  private var previewGeneration: UInt = 0

  private let capture = AudioCapture()
  private let overlay = DictationOverlayController.shared
  private let systemAudioMuter = SystemAudioMuter.shared

  private init() {
    // Observe only regular app switches. Nothing is written to preferences
    // or an activity log, and disabling voice commands discards the pair.
    activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] notification in
      guard let self, self.agentShortcutEnabled, self.isEnabled,
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.activationPolicy == .regular else { return }
      if self.overlay.isReadingMessages { self.overlay.hide() }
      self.recentApps.activated(app)
    }
    capture.onLevel = { [weak self] generation, level in
      guard let self, self.isCurrentSession(generation) else { return }
      self.overlay.model.pushLevel(level)
    }
    capture.onFailure = { [weak self] generation, message in
      guard let self, self.isCurrentSession(generation), self.canStartCapture else { return }
      self.fail(message)
    }
  }

  public var isEnabled: Bool { DictationSettings.enabled }

  public var isEngaged: Bool { machine.isEngaged }

  // Warm the selected recognizer without delaying capture on the first shortcut.
  public func activate() {
    if agentShortcutEnabled, let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular {
      recentApps.activated(app)
    }
    if transcribeShortcut == .fn {
      warnAboutGlobeSettingIfNeeded()
    }
    Task {
      do {
        try await ParakeetTranscriber.shared.preload(SpeechUse.dictation.selection())
      } catch {
        debugLog("Could not warm up the dictation model: \(error)")
      }
    }
  }

  /// Stops any active session and restores system audio.
  public func deactivate() {
    voiceGrid.hide()
    recentApps.clear()
    invalidateSession()
    holdTimer?.cancel()
    tapTimer?.cancel()
    maxSessionTimer?.cancel()
    capture.stop()
    invalidateStartCue()
    systemAudioMuter.restore()
    overlay.hide()
    fnWasDown = false
    fnModifierDown = false
    fnToggleGesture = .none
    shortcutInput = TranscribeShortcutInput()
    agentInput = TranscribeShortcutInput()
    machine = FnStateMachine(config: machine.config)
    Task { await ParakeetTranscriber.shared.setSessionActive(false) }
  }

  public func handleFnFlagChange(isDown: Bool, meetingShortcutAvailable: Bool = false) -> Bool {
    guard isDown != fnWasDown else { return false }
    if isDown {
      guard isEnabled, !isEditingTranscribeShortcut, transcribeShortcut == .fn else { return false }
    }
    fnWasDown = isDown
    if isDown && meetingShortcutAvailable {
      switch machine.state {
      case .toggleActive:
        // Wait to see if the held Fn becomes Fn+M before stopping dictation.
        fnToggleGesture = .stopOnRelease
        return true
      case .awaitingSecondTap:
        fnToggleGesture = .justStarted
      default: break
      }
    }
    if !isDown {
      let stopsToggle = fnToggleGesture == .stopOnRelease
      fnToggleGesture = .none
      if stopsToggle {
        if case .toggleActive = machine.state {
          dispatch(.fnDown)
          dispatch(.fnUp)
        }
        return true
      }
    }
    return dispatch(isDown ? .fnDown : .fnUp)
  }

  func interceptTranscribeShortcut(type: CGEventType, event: CGEvent) -> Bool {
    if machine.state != .idle && !isEnabled {
      deactivate()
      return false
    }
    let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
    if type == .flagsChanged && TranscribeShortcut.isFnKey(code) {
      fnModifierDown = event.flags.contains(.maskSecondaryFn)
    }
    let flags = shortcutFlags(from: event.flags)

    switch type {
    case .keyDown:
      // Dictation can emit Command-V and typed text. Never trigger on our own events.
      guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return false }
      let shortcut = transcribeShortcut != .fn && !isEditingTranscribeShortcut && isEnabled
        ? transcribeShortcut : nil
      let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
      let result = shortcutInput.keyDown(code, flags: flags, isRepeat: isRepeat, shortcut: shortcut)
      if result == .pressed { dispatch(.fnDown) }
      if result != .ignored { return true }
      let canPrompt = agentShortcutEnabled && !isEditingTranscribeShortcut
        && !transcribeShortcut.conflictsWithAgentPrompt && isEnabled
      let agent = agentInput.keyDown(code, flags: flags, isRepeat: isRepeat, shortcut: canPrompt ? .agentPrompt : nil)
      if agent == .pressed { dispatch(.agentDown) }
      return agent != .ignored
    case .keyUp:
      guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return false }
      let result = shortcutInput.keyUp(code)
      if result == .released { dispatch(.fnUp) }
      let agent = agentInput.keyUp(code)
      if agent == .released { dispatch(.agentUp) }
      return result != .ignored || agent != .ignored
    case .flagsChanged:
      if shortcutInput.modifiersChanged(flags) { dispatch(.fnUp) }
      if agentInput.modifiersChanged(flags) { dispatch(.agentUp) }
      return false
    default:
      return false
    }
  }

  func shortcutFlags(from flags: CGEventFlags) -> CGEventFlags {
    fnModifierDown ? flags.union(.maskSecondaryFn) : flags.subtracting(.maskSecondaryFn)
  }

  func handleMeetingShortcut(keyCode: Int64) {
    let gesture = fnToggleGesture
    fnToggleGesture = .none
    if gesture == .justStarted, case .toggleActive = machine.state {
      dispatch(.keyDown(keyCode: machine.config.cancelKeyCode))
    } else if machine.isEngaged {
      dispatch(.keyDown(keyCode: keyCode))
    }
  }

  public func handleKeyDown(keyCode: Int64) -> Bool {
    dispatch(.keyDown(keyCode: keyCode))
  }

  public func handleOtherModifierChange() {
    guard transcribeShortcut == .fn else { return }
    _ = dispatch(.otherModifierChanged)
  }

  @discardableResult
  private func dispatch(_ event: FnStateMachine.Event) -> Bool {
    guard isEnabled else {
      if machine.state != .idle { deactivate() }
      return false
    }
    machine.config.holdEnabled = DictationSettings.holdEnabled
    machine.config.doubleTapEnabled = DictationSettings.doubleTapEnabled
    machine.config.shortcutBehavior = DictationSettings.shortcutBehavior
    machine.config.cancelKeyCode = DictationSettings.cancelShortcut.rawValue
    // Let a running helper report completed steps. Before handoff, the
    // recording state machine simply discards the audio or cancels recognition.
    if event == .keyDown(keyCode: machine.config.cancelKeyCode), overlay.isReadingMessages {
      overlay.hide()
      return true
    }
    if event == .keyDown(keyCode: machine.config.cancelKeyCode), voiceGrid.isVisible {
      if voiceGrid.isNumbered { overlay.hide() }
      voiceGrid.hide()
      if machine.state == .idle { return true }
    }
    if event == .keyDown(keyCode: machine.config.cancelKeyCode), let cancelAgent {
      cancelAgent()
      return true
    }

    let stateBefore = machine.state
    let retry = event == .agentDown && stateBefore == .processingAgent && overlay.isReviewingAgent
    let starting = retry || ((event == .fnDown || event == .agentDown) && stateBefore == .idle)
    if starting { sessionSelection = SpeechUse.dictation.selection() }
    let output = machine.handle(
      event, at: ProcessInfo.processInfo.systemUptime,
      modelAvailable: !starting || modelIsAvailable, reviewingAgent: retry
    )
    if machine.state != stateBefore {
      let eventDescription = if case .keyDown = event {
        "keyDown"
      } else {
        String(describing: event)
      }
      log.info(
        "\(eventDescription, privacy: .public) -> \(String(describing: self.machine.state), privacy: .public), effects: \(String(describing: output.effects), privacy: .public)"
      )
    }
    for effect in output.effects {
      perform(effect)
    }
    if case .idle = machine.state {
      Task { await ParakeetTranscriber.shared.setSessionActive(false) }
    }
    return output.consumeEvent
  }

  private func perform(_ effect: FnStateMachine.Effect) {
    switch effect {
    case .startCapture:
      // Transfer ownership only for a prompt still visible at shortcut-down.
      invalidateSession(keepingReview: machine.isAgentSession && overlay.isReviewingAgent && waitingReview != nil)
      if overlay.isReadingMessages { overlay.hide() }
      if !machine.isAgentSession || voiceGrid.isNumbered { voiceGrid.hide() }
      sessionReplacements = WordReplacementStore.shared.dictation
      sessionTarget = machine.isAgentSession ? nil : TextInserter.Target.capture()
      // Capture before the non-activating overlay appears or speech recognition starts.
      agentSource = machine.isAgentSession ? AgentPromptSource.capture() : nil
      if let agentSource, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == agentSource.processID {
        previousApp = recentApps.previous(before: app)
      }
      numberedButtons = overlay.takeButtonLabels(in: agentSource)
      sessionAutoApprove = machine.isAgentSession && DictationSettings.autoApproveAgentCommands
      warmModelSoon()
      startCaptureSoon()
    case .showModelUnavailable:
      if DictationModelStatus.forModel(sessionSelection.model).state.isDownloading {
        overlay.showErrorAndHide("Model download in progress. Try again when it finishes.")
      } else if modelIsAvailable {
        overlay.showErrorAndHide("Model ready. Use your shortcut again to dictate.")
      } else {
        overlay.showErrorAndHide(modelSetupMessage)
      }
    case .showRecordingTimedOut:
      overlay.showErrorAndHide("Recording discarded after reaching the time limit.")
    case .discardCapture:
      invalidateSession()
      capture.stop()
      invalidateStartCue()
      systemAudioMuter.restore()
    case .playStartCue:
      playStartCueThenMute()
    case .showHoldOverlay, .showToggleOverlay:
      overlay.show(isAgentPrompt: machine.isAgentSession)
      if startCue == nil {
        _ = muteSystemAudioForListening()
      }
      // Only a new toggle session resets the buffer. A hold starts at key-down.
      if effect == .showHoldOverlay { startPreviewLoop() }
    case .hideOverlay:
      invalidateStartCue()
      systemAudioMuter.restore()
      overlay.hide()
    case .armHoldTimer(let delay):
      holdTimer = arm(replacing: holdTimer, delay: delay, event: .holdTimerFired)
    case .cancelHoldTimer:
      holdTimer?.cancel()
      holdTimer = nil
    case .armTapTimer(let delay):
      tapTimer = arm(replacing: tapTimer, delay: delay, event: .tapTimerFired)
    case .cancelTapTimer:
      tapTimer?.cancel()
      tapTimer = nil
    case .armMaxSessionTimer(let delay):
      maxSessionTimer = arm(replacing: maxSessionTimer, delay: delay, event: .maxSessionTimerFired)
    case .cancelMaxSessionTimer:
      maxSessionTimer?.cancel()
      maxSessionTimer = nil
    case .beginToggleSession:
      beginToggleSession()
    case .pauseDictation, .resumeDictation:
      let paused = effect == .pauseDictation
      capture.setPaused(paused)
      overlay.model.pausedForAgent = paused
    case .finishHoldSession, .finishToggleSession, .finishAgentPrompt:
      finishSession()
    case .cancelToggleSession:
      invalidateSession()
      capture.stop()
      invalidateStartCue()
      systemAudioMuter.restore()
      overlay.hide()
    }
  }

  private func arm(
    replacing current: DispatchWorkItem?, delay: TimeInterval, event: FnStateMachine.Event
  ) -> DispatchWorkItem {
    current?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.dispatch(event)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    return work
  }

  private var canStartCapture: Bool {
    switch machine.state {
    case .pending, .holdRecording, .awaitingSecondTap, .toggleActive, .agentRecording:
      return !capture.isRunning
    default: return false
    }
  }

  private func isCurrentSession(_ generation: UInt) -> Bool {
    isEnabled && sessionGeneration == generation
  }

  private func invalidateSession(keepingReview: Bool = false) {
    agentSource = nil
    previousApp = nil
    numberedButtons = []
    sessionGeneration &+= 1
    // App termination need not wait for the Swift task to resume.
    if !keepingReview {
      if let waitingReview { waitingReview.stop() } else { cancelAgent?() }
      waitingReview = nil
    }
    cancelAgent = nil
    sessionTarget = nil
    let oldPreview = previewGeneration
    previewGeneration &+= 1
    previewTask?.cancel()
    previewTask = nil
    transcribeTask?.cancel()
    transcribeTask = nil
    Task { await ParakeetTranscriber.shared.discardPreviewSession(generation: oldPreview) }
  }

  private func startCaptureIfPermitted(generation: UInt) {
    guard isCurrentSession(generation), canStartCapture else { return }
    switch MicPermission.status {
    case .granted:
      capture.start(generation: generation)
    case .undetermined:
      MicPermission.request { [weak self] granted in
        guard let self, self.isCurrentSession(generation), self.canStartCapture else { return }
        if granted {
          self.startCaptureIfPermitted(generation: generation)
        } else {
          self.fail("Microphone access denied")
        }
      }
    case .denied:
      MicPermission.openSystemSettings()
      fail("Microphone access denied — enable in System Settings")
    }
  }

  private func startCaptureSoon() {
    let generation = sessionGeneration
    DispatchQueue.main.async { [weak self] in
      self?.startCaptureIfPermitted(generation: generation)
    }
  }

  private func warmModelSoon() {
    let selection = sessionSelection
    let generation = sessionGeneration
    Task { @MainActor in
      guard isCurrentSession(generation) else { return }
      await ParakeetTranscriber.shared.setSessionActive(true, selection: selection)
      guard isCurrentSession(generation) else { return }
      do {
        try await ParakeetTranscriber.shared.prepare(selection)
      } catch {
        if isCurrentSession(generation), canStartCapture || isPreviewableState {
          fail(shortMessage(for: error))
        }
      }
    }
  }

  private var modelIsAvailable: Bool {
    !DictationModelStatus.forModel(sessionSelection.model).state.isDownloading && sessionSelection.canPrepare
  }

  private func beginToggleSession() {
    let generation = sessionGeneration
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isCurrentSession(generation), case .toggleActive = self.machine.state else { return }
      if self.capture.isRunning {
        self.capture.resetBuffer()
      } else {
        self.startCaptureIfPermitted(generation: generation)
      }
      self.startPreviewLoop()
    }
  }

  private func finishSession() {
    let generation = sessionGeneration
    let target = sessionTarget
    previewTask?.cancel()
    previewTask = nil
    invalidateStartCue()
    let insertMode = DictationSettings.insertMode
    overlay.showTranscribing()
    capture.stop { [weak self] samples in
      guard let self, self.isCurrentSession(generation),
        self.machine.state == .transcribing || self.machine.state == .processingAgent else { return }
      self.systemAudioMuter.restore()
      DictationFeedbackSound.playStop()
      self.transcribe(samples, insertMode: insertMode, target: target, generation: generation)
    }
  }

  private func playStartCueThenMute() {
    startCueGeneration &+= 1
    let generation = startCueGeneration
    startCue = DictationFeedbackSound.playStart { [weak self] in
      guard let self, self.startCueGeneration == generation else { return }
      self.startCue = nil
      guard self.isPreviewableState else { return }
      _ = self.muteSystemAudioForListening()
    }
  }

  private func invalidateStartCue() {
    startCueGeneration &+= 1
    startCue?.cancel()
    startCue = nil
  }

  private func muteSystemAudioForListening() -> Bool {
    guard DictationSettings.muteSystemAudioWhileListening else { return false }
    return systemAudioMuter.mute()
  }

  private func transcribe(
    _ samples: [Float], insertMode: DictationSettings.InsertMode,
    target: TextInserter.Target?, generation: UInt
  ) {
    guard samples.count >= ParakeetConstants.minimumSamples else {
      invalidateSession()
      overlay.showErrorAndHide(samples.isEmpty
        ? "No audio received. Check your microphone."
        : "Recording too short. Try again.")
      dispatch(.sessionCompleted)
      return
    }
    let finishingPreview = previewGeneration
    transcribeTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try Task.checkCancellation()
        try await self.ensureModelsReady()
        let text = try await ParakeetTranscriber.shared.finishPreviewSession(
          samples: samples, generation: finishingPreview)
        try Task.checkCancellation()
        guard self.isCurrentSession(generation) else { return }
        switch self.machine.delivery(for: text, mode: insertMode, replacements: self.sessionReplacements) {
        case nil:
          return
        case .noSpeech:
          self.overlay.showErrorAndHide("No speech detected. Check your microphone.")
        case .agent(let prompt):
          await self.runAgent(prompt, rawSpeech: text)
          guard !Task.isCancelled, self.isCurrentSession(generation) else { return }
        case .insert(let text, let mode):
          var formatting = DictationFormatting.current
          formatting.replacements = self.sessionReplacements
          do {
            if try TextInserter.insert(text, into: target, mode: mode, formatting: formatting) {
              self.overlay.hide()
            } else {
              self.overlay.showInsertionFailure(transcript: formatting.prepare(text).text)
            }
          } catch TextInserter.InsertionError.protectedClipboard {
            self.overlay.showInsertionFailure(
              transcript: formatting.prepare(text).text,
              message: TextInserter.InsertionError.protectedClipboard.localizedDescription)
          }
        }
      } catch {
        guard !Task.isCancelled, self.isCurrentSession(generation) else { return }
        self.overlay.showErrorAndHide(self.shortMessage(for: error))
      }
      self.invalidateSession()
      self.dispatch(.sessionCompleted)
    }
  }

  @MainActor private func runAgent(_ speech: String, rawSpeech: String) async {
    do {
      if let review = waitingReview {
        waitingReview = nil
        let session = review.reply.session
        let answered: Bool
        do {
          answered = try review.reply.reply(rawSpeech, beganIn: agentSource, nowIn: AgentPromptSource.capture())
        } catch {
          session.stop()
          throw error
        }
        if answered {
          try await displayAgent(session, source: review.source, autoApprove: review.autoApprove)
          return
        }
        // Unrelated speech is a retake. Stop the old helper before planning it.
        session.stop()
      }
      let request = try AgentUtterance(speech, routines: AgentRoutineStore.shared.routines)
      if case .routines(let phrases) = request {
        let message = phrases.isEmpty ? "Add a routine in Settings → Dictation → Voice commands." : "Your routines"
        overlay.showAgent(.response(.finished(status: "success", message: message, details: phrases)))
        return
      }
      guard case .task(let prompt, let preview) = request else { return }
      let generation = sessionGeneration
      // Only skip review if the user opted in before recording and still allows it at handoff.
      let autoApprove = sessionAutoApprove && DictationSettings.autoApproveAgentCommands
      let source = agentSource?.isSameWindow(as: AgentPromptSource.capture()) == true ? agentSource : nil
      let grid: AgentVoiceGrid?
      if let command = AgentVoiceGrid.Command(prompt) {
        if preview {
          overlay.showAgent(.response(.finished(status: "preview", message: command.preview, details: [])))
          return
        }
        guard command == AgentVoiceGrid.Command(rawSpeech) else {
          throw AgentRoutineError("Say the grid command directly.")
        }
        grid = try voiceGrid.handle(command, source: source)
        if grid == nil { overlay.hide(); return }
      } else {
        voiceGrid.hide()
        grid = nil
      }
      if let action = AgentWorkspaceAction(prompt) {
        guard let perform = onAgentWorkspaceAction else {
          throw AgentRoutineError("Open the Kbdcmd menu bar app to use this command.")
        }
        let result = try await action.run(preview: preview, autoApprove: autoApprove,
          approve: confirmWorkspaceAction, perform: perform)
        guard !Task.isCancelled, isCurrentSession(generation) else { return }
        if case .timer = action { overlay.showAgent(.response(result)) }
        else if case .finished("success", _, _) = result { overlay.hide() }
        else { overlay.showAgent(.response(result)) }
        return
      }
      let session = try await AgentPromptSession(prompt: prompt, executable: AgentPromptSession.installedExecutable,
        autoApprove: autoApprove, source: source, numberedButtons: source == nil ? [] : numberedButtons,
        previousPID: source != nil && previousApp?.isTerminated == false ? previousApp?.processIdentifier : nil, previewOnly: preview, grid: grid)
      guard !Task.isCancelled, isCurrentSession(generation) else { session.stop(); return }
      try await displayAgent(session, source: source, autoApprove: autoApprove)
    } catch {
      guard !Task.isCancelled else { return }
      overlay.showAgentError(error)
    }
  }

  @MainActor private func displayAgent(_ session: AgentPromptSession, source: AgentPromptSource?, autoApprove: Bool) async throws {
    let generation = sessionGeneration
    let prompt = session.spokenText
    let cancel: () -> Void = { [weak session] in session?.cancel() }
    cancelAgent = cancel
    // An interrupted generation has either stopped this helper or handed it
    // to the next recording. Never close its pipes from the old reader.
    defer {
      if generation == sessionGeneration {
        session.stop()
        waitingReview = nil
        cancelAgent = nil
      }
    }
    overlay.showAgent(.running(prompt), cancel: cancel)
    while !Task.isCancelled {
      let event = try await session.next()
      guard !Task.isCancelled, isCurrentSession(generation) else { return }
      switch event {
      case .buttons(let title, let labels, let frames):
        let current = AgentPromptSource.capture()
        let offerMatches = frames != nil
          ? current?.acceptsTelegramOffer(from: source) == true &&
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "ru.keepcoder.Telegram"
          : source?.isSameWindow(as: current) == true
        if let current, current.window != nil, offerMatches {
          if let frames { voiceGrid.showNumbers(frames, source: current) }
          overlay.showAgent(.response(event), source: current, cancel: { [weak self] in
            self?.voiceGrid.hideNumbers()
            self?.overlay.hide()
          })
        } else {
          overlay.showAgent(.response(.finished(status: "stale_element",
            message: "Ask again in the same window to use numbers.",
            details: [title] + labels.map { "Click " + $0 })))
        }
        return
      case .readAloud:
        guard let source, source.isSameWindow(as: AgentPromptSource.capture()) else {
          throw AgentPromptSession.Failure.windowChanged
        }
        overlay.showAgent(.response(event))
        return
      case .finished(let status, _, _):
        overlay.showAgent(.response(event), recognizedText: status == "success" && autoApprove ? prompt : nil)
        return
      case .approval, .choose, .telegramReview:
        waitingReview = session.spokenReview(for: event, source: AgentPromptSource.capture()).map {
          WaitingReview(reply: $0, source: source, autoApprove: autoApprove, stop: { session.stop() })
        }
        overlay.showAgent(.response(event), recognizedText: prompt, cancel: cancel) { [weak self, weak session] answer in
          guard let self, let session, self.isCurrentSession(generation) else { return }
          do {
            self.waitingReview = nil
            try session.answer(answer)
            self.overlay.showAgent(.running(prompt), cancel: cancel)
          } catch {
            self.deactivate()
            self.overlay.showAgentError(error)
          }
        }
      }
    }
  }

  @MainActor private func confirmWorkspaceAction(_ preview: String) async -> Bool {
    let (answers, reply) = AsyncStream<Bool>.makeStream()
    let generation = sessionGeneration
    let cancel = { reply.finish() }
    cancelAgent = cancel
    let timeout = Task {
      try await Task.sleep(for: .seconds(120))
      reply.finish()
    }
    defer {
      timeout.cancel()
      if generation == sessionGeneration { cancelAgent = nil }
    }
    overlay.showAgent(.response(.approval(target: "Kbdcmd · Saved transcripts on this Mac", preview: preview)),
                      cancel: cancel) { answer in
      if case .approve(let approved) = answer { reply.yield(approved) }
      reply.finish()
    }
    for await approved in answers { return approved && isCurrentSession(generation) }
    return false
  }

  private func ensureModelsReady() async throws {
    try await ParakeetTranscriber.shared.prepare(sessionSelection)
  }

  private var isPreviewableState: Bool {
    switch machine.state {
    case .holdRecording, .toggleActive, .agentRecording: return true
    default: return false
    }
  }

  private func startPreviewLoop() {
    previewTask?.cancel()
    previewTask = nil
    let generation = previewGeneration &+ 1
    previewGeneration = generation
    previewTask = Task { [weak self, replacements = sessionReplacements] in
      guard let self else { return }
      do {
        try await self.ensureModelsReady()
        try await ParakeetTranscriber.shared.beginPreviewSession(generation: generation)
      } catch {
        return
      }
      var nextPreview = ContinuousClock.now.advanced(by: .milliseconds(400))
      while !Task.isCancelled {
        let deadline = max(nextPreview, ContinuousClock.now.advanced(by: .milliseconds(100)))
        try? await Task.sleep(until: deadline, clock: .continuous)
        guard !Task.isCancelled else { return }
        nextPreview = ContinuousClock.now.advanced(by: .milliseconds(400))
        let samples = self.capture.snapshot()
        guard
          let update = try? await ParakeetTranscriber.shared.previewUpdate(samples: samples, generation: generation)
        else { continue }
        let preview = [update.committed, update.volatile].filter { !$0.isEmpty }.joined(separator: " ")
        let corrected = replacements.applying(to: preview).text
        await MainActor.run {
          guard self.isEnabled, self.isPreviewableState, self.previewGeneration == generation else { return }
          self.overlay.model.preview = corrected
        }
      }
    }
  }

  private func fail(_ message: String) {
    invalidateSession()
    holdTimer?.cancel()
    holdTimer = nil
    tapTimer?.cancel()
    tapTimer = nil
    maxSessionTimer?.cancel()
    maxSessionTimer = nil
    capture.stop()
    invalidateStartCue()
    systemAudioMuter.restore()
    overlay.showErrorAndHide(message)
    machine = FnStateMachine(config: machine.config)
    Task { await ParakeetTranscriber.shared.setSessionActive(false) }
  }

  private func shortMessage(for error: Error) -> String {
    if let dictationError = error as? DictationError {
      switch dictationError {
      case .modelsMissing, .modelIntegrityFailed: return modelSetupMessage
      case .downloadFailed: return "Model download failed"
      case .invalidAudio(let detail): return detail
      case .processingFailed: return "Transcription failed"
      }
    }
    return error.localizedDescription
  }

  private var modelSetupMessage: String {
    if let reason = sessionSelection.model.unavailableReason { return reason }
    if sessionSelection.model == .apple {
      return "Choose a language in Apple Speech Analyzer → Options."
    }
    if Bundle.main.bundleIdentifier == "org.libred.kbdcmd" || sessionSelection.model != .parakeetV3 {
      return "Download \(sessionSelection.model.displayName) in Kbdcmd Settings."
    }
    return "Run kbdcmd dictation download to set up dictation."
  }

  private func warnAboutGlobeSettingIfNeeded() {
    let usage = UserDefaults(suiteName: "com.apple.HIToolbox")?
      .object(forKey: "AppleFnUsageType") as? Int
    if let usage, usage != 0 {
      debugLog(
        "dictation: 'Press Globe key to' is set (AppleFnUsageType=\(usage)); "
          + "set it to 'Do Nothing' in System Settings > Keyboard to avoid conflicts")
    }
  }
}
