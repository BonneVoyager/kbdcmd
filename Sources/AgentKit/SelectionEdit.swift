import Foundation

/// Language operations have text input and output only. They are never
/// allowed to generate tool arguments or approve their own result.
public enum SelectionLanguageTask: Sendable {
  case edit(SelectionEdit.Rewrite)
  case summary
}

/// A one-shot change to an existing selection. Only a direct utterance in
/// the focused app can request it. Selection contents never enter planning.
public enum SelectionEdit: Equatable, Sendable {
  public enum Rewrite: Sendable { case shorten, proofread, professional, friendly, british }
  case uppercase, lowercase, titleCase, singleLine
  case lines(LineStyle), substitute(String, String)
  case replace(String)
  case rewrite(Rewrite)

  static let source = #"(?:(?:the |my |this )?(?:selection|selected text|highlighted text)|this text|the text i (?:selected|highlighted))"#

  static func parse(_ speech: String) throws -> Self? {
    let text = speech.trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
    // Deictic requests only apply to an actual selection. Do not let "it"
    // become a destination, a literal replacement, or a clipboard reference.
    let passage = #"(?:\#(source)|this|it)"#
    let check = #"(?:grammar(?: and spelling)?|spelling(?: and grammar)?)"#
    if text.matches(#"(?:shorten \#(passage)|make \#(passage) (?:shorter|more concise))"#) { return .rewrite(.shorten) }
    if text.matches(#"(?:proofread|clean up|fix (?:the )?\#(check) (?:in|of)) \#(passage)(?: for me)?"#) { return .rewrite(.proofread) }
    if text.matches(#"(?:make \#(passage) (?:sound )?(?:a (?:bit|little) )?(?:more )?(?:professional|formal)|rewrite \#(passage) (?:professionally|in a professional tone))"#) {
      return .rewrite(.professional)
    }
    if text.matches(#"(?:make \#(passage) (?:sound )?(?:a (?:bit|little) )?(?:friendlier|more friendly|warmer)|rewrite \#(passage) in a friendly tone)"#) {
      return .rewrite(.friendly)
    }
    if text.matches(#"(?:(?:change|convert|rewrite) \#(source) (?:to|in|into) british english|use british spelling (?:in|for) \#(source))"#) {
      return .rewrite(.british)
    }
    if let transform = formatting(text) { return transform }
    // Speech recognizers often append a full stop. Preserve expressive
    // punctuation and let quoted replacements keep their final period.
    let literalRequest = speech.hasSuffix(".") ? String(speech.dropLast()) : speech
    if let value = literalRequest.fields(#"replace \#(source) with (.+)"#)?.first {
      if let literal = value.fields(#"["“]([^"“”]+)["”]"#)?.first { return .replace(literal) }
      guard !value.matches(#".*\b(?:then|and (?:open|search|click|press|type|write|replace))\b.*"#),
            !value.contains(where: { "\"“”;".contains($0) }) else {
        throw AgentError(.unsupported, "Replace the selected text as a separate task.")
      }
      return .replace(value)
    }
    let style = #"(upper ?case|lower ?case|all caps|title case|one line|a single line)"#
    guard let name = text.fields(#"(?:make|change|convert|put) \#(passage) (?:(?:to|into|on) )?\#(style)"#)?.first
        ?? text.fields(#"\#(style) \#(source)"#)?.first else { return nil }
    switch name.lowercased().replacingOccurrences(of: " ", with: "") {
    case "uppercase", "allcaps": return .uppercase
    case "lowercase": return .lowercase
    case "titlecase": return .titleCase
    case "oneline", "asingleline": return .singleLine
    default: return nil
    }
  }

  func preview(in app: AgentApp) -> String {
    let action: String = switch self {
    case .uppercase: "Make the selected text uppercase"
    case .lowercase: "Make the selected text lowercase"
    case .titleCase: "Convert the selection to title case"
    case .singleLine: "Join the selected lines"
    case .lines(let style): "\(style.rawValue) the selected lines"
    case .substitute(let old, let new): "Replace “\(old)” with “\(new)” in the selection"
    case .replace(let value): "Replace the selection with “\(value)”"
    case .rewrite(.shorten): "Shorten the selection using Apple Intelligence"
    case .rewrite(.professional): "Make the selection more professional using Apple Intelligence"
    case .rewrite(.friendly): "Make the selection friendlier using Apple Intelligence"
    case .rewrite(.british): "Use British spelling in the selection with Apple Intelligence"
    case .rewrite(.proofread): "Proofread the selection using Apple Intelligence"
    }
    return "\(action) in \(app.rawValue). Review the edit before replacing text."
  }

  @MainActor func replacement(for original: String, rewrite: AgentRuntime.Rewrite?) async throws -> String {
    let replacement: String = switch self {
    case .uppercase: original.uppercased()
    case .lowercase: original.lowercased()
    case .titleCase: original.capitalized
    case .singleLine: original.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    case .lines(let style): try style.apply(to: original)
    case .substitute(let old, let new): try Self.substitute(old, with: new, in: original)
    case .replace(let value): value
    case .rewrite(let mode):
      try await proposedEdit(original, mode, rewrite)
    }
    try EditableSelection.validate(replacement)
    return replacement
  }

  // Preserve the actual values, including punctuation in amounts and times.
  // Comparing just digits misses "1.50" becoming "150".
  static func protectedValues(_ text: String) -> [String] {
    let pattern = #"(?i)https?://[^\s<>]+|[\p{L}\d._%+-]+@[\p{L}\d.-]+\.\p{L}+|[\p{Sc}+\-−]?\d+(?:[.,:/-]\d+)*%?"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [text] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
      Range(match.range, in: text).map { String(text[$0]).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?")) }
    }
  }

  @MainActor private func proposedEdit(_ text: String, _ mode: Rewrite, _ rewrite: AgentRuntime.Rewrite?) async throws -> String {
    guard let rewrite else { throw AgentError(.modelUnavailable, "This edit needs Apple Intelligence on this Mac.") }
    let result = try await rewrite(text, .edit(mode))
    try Task.checkCancellation()
    // A proposed edit is only display text. Never parse it as a new request.
    guard mode != .shorten || result.count < text.count,
          Self.protectedValues(result) == Self.protectedValues(text) else {
      throw AgentError(.unsupported, "I couldn’t suggest a reliable edit. Your selection is unchanged.")
    }
    return result
  }
}

/// The adapter keeps the original window, field and exact range, and
/// revalidates all three after the user has seen the proposed edit.
@MainActor public struct EditableSelection {
  package nonisolated static let unavailable = AgentError(.unsupported, "Select a short passage in an editable, non-sensitive text field first.")
  package nonisolated static let limit = 2_048
  let text: String
  let prepare: (String) throws -> PreparedStep

  public init(text: String, prepare: @escaping (String) throws -> PreparedStep) throws {
    try Self.validate(text)
    self.text = text
    self.prepare = prepare
  }

  nonisolated static func validate(_ text: String) throws {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          text.utf8.count <= limit, !NativeGoal.isSensitive(text),
          text.unicodeScalars.allSatisfy({ $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) }) else {
      throw AgentError(.unsupported, "Choose non-sensitive text up to 2,048 bytes.")
    }
  }
}
