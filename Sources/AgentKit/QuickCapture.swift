import Foundation

extension Planner {
  /// Capture an entire utterance as data before the workflow splitter can
  /// turn an item or the contents of a note into a second action.
  static func quickCapture(_ speech: String) throws -> Command? {
    let text = speech.hasSuffix(".") ? String(speech.dropLast()) : speech
    let note = #"(?:open notes and )?(?:take|make|create|add|write|jot down) (?:a )?(?:quick |new )?note(?: in notes)?(?: for me)?"#
    let separator = #"(?:[,:.]\s*|\s+)"#
    let simple = #"(?:open notes and )?(?:take (?:a )?(?:quick )?note|note to self|jot down a note|(?:make|create|write) a quick note|write (?:down )?(?:the following )?in notes)"#
    if let body = text.fields(note + separator + #"(?:saying|that says|that|with (?:the )?text)"# + separator + "(.+)")?.first
        ?? text.fields(note + #"[,:.]\s*(.+)"#)?.first
        ?? text.fields(simple + separator + #"(?:(?:to|that) )?(.+)"#)?.first {
      let literal = body.fields(#"["“]([^"“”]+)["”]"#)?.first
      if literal == nil {
        guard !body.matches(#"(?:in|using|from|with|for|and|titled|called|named|based on|about my last) .+"#),
              !body.matches(#".*\b(?:then|unless|if|and (?:open|search|click|type|write|launch|create|show|press|make|move))\b.*"#),
              !body.contains(where: { "\"“”;".contains($0) }) else { throw noteGuidance }
      }
      let contents = literal ?? body
      guard !NativeGoal.isSensitive(contents), !contents.matches(#".*\b(?:clipboard|selected text|selection)\b.*"#)
      else { throw noteGuidance }
      return .createNote(title: nil, body: contents)
    }
    if text.matches(#"(?:make|open|create|start) (?:a )?(?:new |blank |new blank )note(?: in notes)?"#) {
      return .createNote(title: nil, body: nil)
    }
    if text.matches(note) || text.matches(simple) { throw noteGuidance }
    return try listNote(text)
  }

  private static var noteGuidance: AgentError {
    AgentError(.invalidInput, "Say “Take a note” followed by the words to save, for example “Take a note that the train leaves at six.”")
  }

  static func listNote(_ text: String) throws -> Command? {
    guard let parts = text.fields(#"(?:open notes and )?(?:make|create|write|start) (?:a )?(shopping|grocery|packing|reading|to[- ]do) list(?: in notes)?(?: with| of| containing|:)\s+(.+)"#)
    else { return nil }
    let items = parts[1].replacingOccurrences(of: #"(?i),\s*(?:and )?|\s+and\s+"#, with: "\n",
                                              options: .regularExpression)
    guard !NativeGoal.isSensitive(items), !items.split(separator: "\n", omittingEmptySubsequences: false)
      .contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
      throw AgentError(.invalidInput, "Say the list items separated by commas or “and”.")
    }
    let kind = parts[0].matches("to[- ]do") ? "To-do" : parts[0].capitalized
    return .createNote(title: kind + " list", body: items)
  }
}

extension Command {
  static func noteText(title: String?, body: String) -> String {
    (title.map { $0 + "\n" } ?? "") + body
  }
}
