import Foundation

/// A read-only local search. Only an explicit user phrase can create one. It
/// cannot be a source of model input or feed another command in a workflow.
public struct TranscriptQuery: Equatable, Sendable {
  public enum Period: String, Sendable {
    case all, today, yesterday
    case thisWeek = "this week"
    case lastWeek = "last week"
    case sevenDays = "the last seven days"
  }

  public enum Request: Equatable, Sendable {
    case titles(limit: Int)
    case mentions(String)
  }

  public let request: Request
  public let period: Period

  var scope: String {
    switch period {
    case .all: "saved transcripts"
    case .sevenDays: "transcripts from the last seven days"
    default: "\(period.rawValue)’s transcripts"
    }
  }

  var preview: String {
    switch request {
    case .titles(let limit):
      let count = limit == 1 ? "the latest title" : "up to \(limit) recent titles"
      return "Show \(count) and recording time from \(scope) on this Mac."
    case .mentions(let phrase):
      return "Search \(scope) on this Mac for “\(phrase)”. Show up to five matching lines."
    }
  }

  func resultTitle(empty: Bool) -> String {
    switch request {
    case .titles: empty ? "No saved transcripts found." : "Recent transcripts"
    case .mentions(let phrase): empty ? "No matching transcript lines found." : "Matches for “\(phrase)”"
    }
  }

  public func interval(now: Date = Date(), calendar: Calendar = .current) throws -> DateInterval? {
    guard period != .all else { return nil }
    let failure = AgentError(.invalidInput, "Couldn’t determine the requested dates.")
    if period == .sevenDays {
      let today = calendar.startOfDay(for: now)
      guard let start = calendar.date(byAdding: .day, value: -6, to: today),
            let end = calendar.date(byAdding: .day, value: 1, to: today) else { throw failure }
      return DateInterval(start: start, end: end)
    }
    let unit: Calendar.Component = period == .lastWeek || period == .thisWeek ? .weekOfYear : .day
    let previous = period == .yesterday || period == .lastWeek
    guard let day = calendar.date(byAdding: unit, value: previous ? -1 : 0, to: now),
          let interval = calendar.dateInterval(of: unit, for: day) else { throw failure }
    return interval
  }

  private static let range = #"(today|yesterday|last week|this week|the last seven days|the last 7 days)"#
  private static let possessive = #"(today|yesterday|last week|this week)['’]s"#

  private static func period(_ words: String) throws -> Period {
    if words.lowercased() == "the last 7 days" { return .sevenDays }
    guard let scope = Period(rawValue: words.lowercased()) else {
      throw AgentError(.invalidInput, "Choose a single range of dates.")
    }
    return scope
  }

  private static func titles(_ input: String) throws -> Self? {
    let list = #"(?:list|show|find)(?: me)? (?:my |the )?"#
    if let parts = input.fields(list + #"(?:last|latest|most recent)(?: (\w+))? (transcripts?|meetings?)"#) {
      let count: Int
      if parts.count == 2 {
        guard let n = SpokenNumber.count(parts[0].lowercased(), upTo: 5) else {
          throw AgentError(.invalidInput, "Ask for one to five recent transcripts.")
        }
        count = n
      } else {
        count = parts[0].lowercased().hasSuffix("s") ? 5 : 1
      }
      return Self(request: .titles(limit: count), period: .all)
    }
    if input.matches(list + #"(?:recent (?:transcripts|meetings)|(?:saved )?transcripts)"#) {
      return Self(request: .titles(limit: 5), period: .all)
    }
    if let words = input.fields(list + possessive + #" (?:saved )?transcripts"#)?.first
        ?? input.fields(list + #"(?:saved )?transcripts (?:from |for )?"# + range)?.first
        ?? input.fields(#"what (?:meetings|calls) did (?:i|we) record "# + range)?.first {
      return try Self(request: .titles(limit: 5), period: period(words))
    }
    return nil
  }

  static func parse(_ text: String) throws -> Self? {
    let input = text.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
    if let listing = try titles(input) { return listing }
    let archive = #"(?:my |the )?(?:\#(possessive) )?(?:saved |meeting )?(?:transcripts|meetings)"#
    if input.matches(#"(?:show(?: me)?|list|what are) (?:my )?\#(possessive) meetings"#) {
      throw AgentError(.ambiguousTarget, "For recordings, say “Show this week’s transcripts”. Calendar appointments aren’t supported.")
    }
    if input.matches(#"(?:give me (?:a )?summary of|summari[zs]e) (?:my |the )?(?:last|latest|most recent) (?:meeting|transcript)"#) {
      throw AgentError(.unsupported, "Use Control Shift Space in Kbdcmd to request a summary of your latest saved transcript.")
    }
    let parts: [String]
    if let front = input.fields(#"(?:search|look through) "# + archive + " for (.+)")
        ?? input.fields(#"(?:find|show(?: me)?) (?:the |any |my )?(?:saved )?(?:meetings?|transcripts?) (?:where|in which) we (?:discussed|mentioned|talked about|said) (.+)"#)
        ?? input.fields(#"(?:when did we (?:say|mention|discuss|talk about)|what did we say about) (.+)"#) {
      parts = front
    } else if let end = input.fields(#"(?:look for|find) (.+) in "# + archive) {
      parts = end.reversed()
    } else { return nil }

    var value = parts.last!
    var scope = parts.count == 2 ? try period(parts[0]) : .all
    if let suffix = value.fields(#"(.+?) (?:in |over )?"# + range) {
      guard scope == .all else { throw AgentError(.ambiguousTarget, "Specify just one date range to search.") }
      scope = try period(suffix[1])
      value = suffix[0]
    }
    let quoted = value.fields(#"["“]([^"“”]+)["”]"#)?.first
    if quoted == nil, value.matches(#".*\b(?:then|and (?:put|write|copy|send|open|share|search|show|delete|click|type|press))\b.*"#)
        || value.contains(";") {
      throw AgentError(.unsupported, "Search transcripts as a separate task. Matching text stays in the results.")
    }
    if quoted == nil, value.matches(#".* (?:today|yesterday|tomorrow|(?:this|last|next) (?:week|month|year)|(?:the )?(?:past|last) \w+ days)"#) {
      throw AgentError(.ambiguousTarget, "Use today, yesterday, this week, last week or the last seven days. Quote literal date words.")
    }
    let phrase = (quoted ?? value).trimmingCharacters(in: .whitespaces)
    guard (4...120).contains(phrase.count), !phrase.contains(where: { "\"“”".contains($0) }),
          !NativeGoal.isSensitive(phrase) else {
      throw AgentError(.invalidInput, "Use a non-sensitive phrase of 4 to 120 characters.")
    }
    return Self(request: .mentions(phrase), period: scope)
  }
}
