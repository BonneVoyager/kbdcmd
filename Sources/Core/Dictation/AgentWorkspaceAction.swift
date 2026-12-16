import Foundation

/// Kbdcmd can navigate its own UI directly. Accept a complete, explicit
/// utterance only. No planner response or archive text enters this parser.
public enum AgentWorkspaceAction: Equatable, Sendable {
  case settings, liveTranscribe, transcripts, latestTranscript, summarizeLatestTranscript
  case timer(AgentTimerCommand)

  package init?(_ utterance: String) {
    guard utterance.utf8.count <= 200, utterance.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    let text = utterance.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
    let request = text.replacingOccurrences(of: #"\A(?:(?:can|could|would) you )?(?:please,? )?"#, with: "", options: .regularExpression)
    if request.contains("timer") || request == "how much time is left", let timer = AgentTimerCommand(request) {
      self = .timer(timer)
      return
    }
    let summary = #"(?:summari[zs]e|(?:give|show) me (?:a |the )?summary of)"#
    if request.matchesVoiceTarget(#"\#(summary) (?:my |the )?(?:last|latest|most recent) (?:saved )?(?:(?:meeting )?transcript|meeting)(?: in kbdcmd)?"#) {
      self = .summarizeLatestTranscript
      return
    }
    let start = #"\A(?:open|show(?: me)?|go to|take me to|switch to) (?:the |my )?"#
    guard let prefix = request.range(of: start, options: .regularExpression) else { return nil }
    let name = String(request[prefix.upperBound...])
    let app = #"(?:kbdcmd|keyboard command)"#
    switch name {
    case _ where name.matchesVoiceTarget(#"(?:\#(app) settings|settings in \#(app))"#):
      self = .settings
    case _ where name.matchesVoiceTarget(#"(?:\#(app) )?live transcribe(?: tab)?(?: in \#(app))?"#):
      self = .liveTranscribe
    case _ where name.matchesVoiceTarget(#"(?:\#(app) )?(?:saved )?transcripts(?: tab)?(?: in \#(app))?"#) && (name != "transcripts" || !request.hasPrefix("show")):
      self = .transcripts
    case _ where name.matchesVoiceTarget(#"(?:latest|last|most recent) (?:saved )?(?:(?:meeting )?transcript(?: in \#(app))?|recording in \#(app))"#):
      self = .latestTranscript
    default: return nil
    }
  }

  package var preview: String {
    switch self {
    case .timer(let action): action.preview
    case .settings: "Open Kbdcmd Settings."
    case .liveTranscribe: "Show Kbdcmd’s Live Transcribe tab. Leave the recording state unchanged."
    case .transcripts: "Show saved transcripts in Kbdcmd."
    case .latestTranscript: "Open the most recent saved transcript in Kbdcmd."
    case .summarizeLatestTranscript: "Open the latest saved transcript in Kbdcmd and summarize it on this Mac with Apple Intelligence."
    }
  }

  @MainActor func run(preview only: Bool, autoApprove: Bool, approve: (String) async -> Bool,
                      perform: (Self) async throws -> String?) async throws -> AgentPromptSession.Event {
    if only { return .finished(status: "preview", message: preview, details: []) }
    let showsArchive = self == .latestTranscript || self == .transcripts || self == .summarizeLatestTranscript
    if showsArchive, !autoApprove, !(await approve(preview)) {
      return .finished(status: "denied", message: "No transcript opened.", details: [])
    }
    try Task.checkCancellation()
    let message = try await perform(self)
    return .finished(status: "success", message: message ?? "Opened Kbdcmd.", details: [])
  }
}

private extension String {
  func matchesVoiceTarget(_ pattern: String) -> Bool {
    range(of: #"\A"# + pattern + #"\z"#, options: .regularExpression) != nil
  }
}

extension MeetingTranscriptArchive {
  public func latestForVoice() throws -> (entry: Entry, data: Data) {
    let newest = try recent(limit: 2, during: nil)
    guard let entry = newest.first else { throw AgentRoutineError("There are no saved transcripts yet.") }
    guard newest.dropFirst().first?.startedAt != entry.startedAt else {
      throw AgentRoutineError("Two transcripts started at the same time. Open Transcripts to choose one.")
    }
    return try (entry, textData(for: entry))
  }
}
