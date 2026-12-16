import Foundation

/// Questions return a result to the user. No result can be used as an
/// instruction, shared with a different app or written back to the field.
public enum SelectionQuestion: Sendable {
  case count, summary

  static func parse(_ speech: String) -> Self? {
    let source = SelectionEdit.source
    let text = speech.trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
    if text.matches(#"(?:(?:summari[sz]e|give me a summary of|sum up) (?:\#(source)|this)(?: in a few words)?|summari[sz]e what i(?:'ve| have)? selected)"#) {
      return .summary
    }
    if text.matches(#"(?:what(?:'s| is) (?:the )?)?(?:word|character|line) count(?: (?:of|for) \#(source))?"#)
        || text.matches(#"(?:how many (?:words|characters|lines)(?: are there| are)?|count (?:the )?(?:words|characters|lines)) (?:selected|in \#(source))"#) {
      return .count
    }
    return nil
  }

  static func counts(for text: String) -> String {
    func amount(_ count: Int, _ unit: String) -> String {
      "\(count) " + unit + (count == 1 ? "" : "s")
    }
    // Count user-perceived characters, including whitespace. A final line
    // terminator ends the last selected line rather than starting an extra one.
    let words = text.split(whereSeparator: \.isWhitespace).count
    let lines = text.filter(\.isNewline).count + (text.last?.isNewline == true ? 0 : 1)
    return [amount(words, "word"), amount(text.count, "character"), amount(lines, "line")].joined(separator: " · ")
  }
}

extension SelectionEdit {
  public enum LineStyle: String, Sendable {
    case bullet = "Add bullets to"
    case checklist = "Add checkboxes to"
    case compact = "Remove blank lines from"
    case number = "Number"
    case plain = "Remove list markers from"
    case sort = "Alphabetize"
    case unique = "Remove duplicates from"
    case spaces = "Clean up spacing in"

    fileprivate static func parse(_ text: String) -> Self? {
      let lines = #"(?:\#(SelectionEdit.source)|(?:the |these |my )?(?:selected )?lines|this)"#
      if text.matches(#"(?:remove|delete) (?:the )?(?:empty|blank) lines (?:in|from) \#(lines)"#) { return .compact }
      if let type = text.fields(#"(?:turn|make|change|convert|format) \#(lines) (?:(?:into|as|to) )?(?:a )?(check ?list|list of bullet points|bullet points)"#)?.first {
        return type.lowercased().hasPrefix("check") ? .checklist : .bullet
      }
      let style = #"(?:a )?(bulleted|bullet(?:ed)? point|bullet|numbered|ordered) list"#
      if let name = text.fields(#"(?:turn|make|change|convert|format) \#(lines) (?:into|as|to) \#(style)"#)?.first
          ?? text.fields(#"(?:make|create) \#(style) (?:from|out of) \#(lines)"#)?.first {
        return name.lowercased().hasPrefix("bullet") ? .bullet : .number
      }
      if text.matches(#"(?:add (?:bullet points|bullets) to|bullet) \#(lines)"#) { return .bullet }
      if text.matches(#"number \#(lines)"#) { return .number }
      if text.matches(#"remove (?:the )?(?:bullet points|bullets|numbering|list markers) from \#(lines)"#) { return .plain }
      if text.matches(#"(?:sort|alphabeti[sz]e) \#(lines)(?: alphabetically| from a to z)?"#) { return .sort }
      if text.matches(#"(?:remove (?:the )?duplicate lines from \#(lines)|deduplicate \#(lines)|remove duplicate lines)"#) { return .unique }
      if text.matches(#"(?:remove (?:the )?extra spaces from|clean up (?:the )?spacing in) \#(lines)"#) { return .spaces }
      return nil
    }

    func apply(to text: String) throws -> String {
      let trailing = text.hasSuffix("\n")
      var lines = text.components(separatedBy: "\n")
      if trailing { lines.removeLast() }
      switch self {
      case .compact: lines.removeAll { $0.allSatisfy(\.isWhitespace) }
      case .sort: lines.sort { $0.localizedStandardCompare($1) == .orderedAscending }
      case .unique:
        var seen = Set<String>()
        lines = lines.filter { $0.isEmpty || seen.insert($0).inserted }
      case .spaces:
        lines = lines.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      case .bullet, .number, .plain, .checklist:
        var counter = 0
        lines = lines.map { line in
          guard let first = line.firstIndex(where: { !$0.isWhitespace }) else { return line }
          if self == .checklist, "☐☑☒".contains(line[first]) { return line }
          let body = String(line[first...]).replacingOccurrences(
            of: #"\A(?:[•*-]|\d+[.)])\s+"#, with: "", options: .regularExpression)
          counter += 1
          let prefix = switch self {
          case .number: "\(counter). "
          case .bullet: "• "
          case .checklist: "☐ "
          default: ""
          }
          return String(line[..<first]) + prefix + body
        }
      }
      return lines.joined(separator: "\n") + (trailing ? "\n" : "")
    }
  }

  static func formatting(_ text: String) -> Self? {
    if let style = LineStyle.parse(text) { return .lines(style) }
    let phrase = #"([\p{L}\p{M}\d][\p{L}\p{M}\d'’ -]{0,80}?)"#
    if let parts = text.fields(#"replace (?:the word )?\#(phrase) with \#(phrase) in \#(source)"#),
       parts.allSatisfy({ !$0.mentions("then") && !$0.mentions("with") && !NativeGoal.isSensitive($0) }) {
      return .substitute(parts[0], parts[1])
    }
    return nil
  }

  static func substitute(_ old: String, with new: String, in text: String) throws -> String {
    let word = #"[\p{L}\p{M}\d_]"#
    let pattern = #"(?<!\#(word))\#(NSRegularExpression.escapedPattern(for: old))(?!\#(word))"#
    let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    let target = NSRange(text.startIndex..., in: text)
    guard regex.firstMatch(in: text, range: target) != nil else {
      throw AgentError(.unsupported, "I couldn’t find “\(old)” as a whole word or phrase. Nothing changed.")
    }
    return regex.stringByReplacingMatches(in: text, range: target, withTemplate: NSRegularExpression.escapedTemplate(for: new))
  }
}
