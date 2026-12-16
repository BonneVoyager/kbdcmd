import Foundation

/// A second shortcut can answer the visible prompt. Only the original,
/// unexpanded recognition result is eligible. Routines, replacements and
/// message text must never manufacture an approval.
struct AgentSpokenReview {
  private enum Kind {
    case action, send, choice(Int)
  }

  private let kind: Kind
  private let source: AgentPromptSource
  private let expires: ContinuousClock.Instant

  init?(_ event: AgentPromptSession.Event, source: AgentPromptSource?, at now: ContinuousClock.Instant = .now) {
    guard let source else { return nil }
    switch event {
    // Only the standalone app launch has no target window. For example,
    // a user can ask to open Telegram while looking at the Finder desktop.
    case .telegramReview(_, _, .launch): kind = .action
    case .telegramReview(_, _, let purpose) where source.window != nil:
      kind = purpose == .send ? .send : .action
    case .choose(_, let labels) where source.window != nil: kind = .choice(labels.count)
    default: return nil
    }
    self.source = source
    expires = now.advanced(by: .seconds(30))
  }

  /// nil replaces the waiting task with a fresh request, just like retaking
  /// a command before voice approvals were available.
  func answer(_ speech: String, beganIn: AgentPromptSource?, nowIn: AgentPromptSource?,
              at now: ContinuousClock.Instant = .now) throws -> AgentPromptSession.Answer? {
    let words = speech.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
      .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    if ["cancel", "cancel that", "never mind", "nevermind", "no", "stop"].contains(words) {
      if case .choice = kind { return .select(nil) }
      return .approve(false)
    }
    let reply: AgentPromptSession.Answer
    switch kind {
    case .action where words == "approve action": reply = .approve(true)
    case .send where words == "confirm send": reply = .approve(true)
    case .send where words == "approve action", .action where words == "confirm send":
      return .approve(false)
    case .choice(let count) where words.hasPrefix("choose "):
      let number = words.dropFirst(words.hasPrefix("choose number ") ? 14 : 7)
      let names = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
      guard let index = names.indices.first(where: { names[$0] == number || String($0 + 1) == number }),
            index < count else { return nil }
      reply = .select(index)
    default: return nil
    }
    guard source == beganIn, source == nowIn else {
      throw AgentPromptSession.Failure.windowChanged
    }
    guard now < expires else { throw AgentRoutineError("The review expired. Repeat the original command.") }
    return reply
  }
}
