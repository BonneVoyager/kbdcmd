import Foundation

/// Resolve "today" in the source city, including when that city is a day
/// behind the Mac. Never silently move a time across a clock change.
public enum ClockQuestion: Equatable, Sendable {
  case date(offset: Int)
  case elapsed(minutes: Int)
  case times(String, TimeZone, String, TimeZone)
  case time(city: String?, zone: TimeZone?)
  case convert(hour: Int, minute: Int, from: String, source: TimeZone, to: String, destination: TimeZone)

  static func parse(_ text: String) throws -> Self? {
    let what = #"(?:what(?:['’]s| is)|tell me)"#
    if text.matches(#"(?:\#(what) (?:the date(?: today)?|today['’]s date)|what (?:day|date) is (?:it(?: today)?|today))"#) {
      return .date(offset: 0)
    }
    if text.matches(#"(?:what was (?:yesterday['’]s date|the date yesterday)|what (?:day|date) was (?:it )?yesterday)"#) {
      return .date(offset: -1)
    }
    if let label = text.fields(#"(?:what (?:day|date) (?:is|will) (?:it |it be )?|\#(what) the date )(tomorrow|the day after tomorrow)"#)?.first {
      return .date(offset: label == "tomorrow" ? 1 : 2)
    }
    if let parts = text.fields(#"what time (?:will it be|is it) in (.+?) (minutes?|hours?)"#)
        ?? text.fields(#"what time (?:will it be|was it) (.+?) (minutes?|hours?) (from now|ago)"#) {
      let unit = parts[1].hasPrefix("hour") ? 60 : 1
      guard let amount = SpokenNumber.count(parts[0], upTo: 1_440 / unit) else {
        throw AgentError(.invalidInput, "Use a time within 24 hours of now.")
      }
      return .elapsed(minutes: amount * unit * (parts.last == "ago" ? -1 : 1))
    }
    if let parts = text.fields(#"what (?:day|date) (?:is it|will it be|was it) (?:in )?(.+?) (days?|weeks?) (from today|from now|ago)"#)
        ?? text.fields(#"what (?:day|date) (?:is it|will it be) in (.+?) (days?|weeks?)"#) {
      guard let amount = SpokenNumber.count(parts[0], upTo: 365), amount * (parts[1].hasPrefix("week") ? 7 : 1) <= 365 else {
        throw AgentError(.invalidInput, "Ask about a date within 365 days of today.")
      }
      return .date(offset: amount * (parts[1].hasPrefix("week") ? 7 : 1) * (parts.last == "ago" ? -1 : 1))
    }
    let intro = #"(?:what time is it|\#(what) the (?:local )?time|tell me what time it is)"#
    if text.matches(intro + #"(?: (?:now|here))?"#) { return .time(city: nil, zone: nil) }
    if let pair = text.fields(intro + #" in (.+?) and (?:in )?(.+?)(?: right now| now)?"#) {
      return try .times(pair[0].title, zone(for: pair[0]), pair[1].title, zone(for: pair[1]))
    }
    if let city = text.fields(intro + #" in (.+?)(?: right now| now)?"#)?.first {
      return try .time(city: city.title, zone: zone(for: city))
    }
    let convert = #"(?:what(?:['’]s| is| time is)|convert) ([0-9:]+ ?(?:[ap]\.?m\.?)?|\w+ [ap]\.?m\.?|noon|midnight)"#
    if let parts = text.fields(convert + #" in (.+?) (?:in|to) (.+)"#)
        ?? text.fields(convert + #" (.+?) time (?:in|to) (.+?)(?: time)?"#) {
      guard let (hour, minute) = clock(parts[0]) else {
        throw AgentError(.invalidInput, "Include AM or PM, or use a 24-hour time such as 16:30.")
      }
      return try .convert(hour: hour, minute: minute, from: parts[1].title, source: zone(for: parts[1]),
                          to: parts[2].title, destination: zone(for: parts[2]))
    }
    return nil
  }

  private static func clock(_ text: String) -> (Int, Int)? {
    if text == "noon" { return (12, 0) }
    if text == "midnight" { return (0, 0) }
    let clean = text.replacingOccurrences(of: "a.m.", with: "am").replacingOccurrences(of: "p.m.", with: "pm")
    if let parts = clean.fields(#"(\w+)(?::([0-9]{2}))? ?([ap])m"#),
       let h = SpokenNumber.count(parts[0], upTo: 12) {
      let m = parts.count == 3 ? Int(parts[1]) : 0
      guard let m, m < 60 else { return nil }
      return (h % 12 + (parts.last == "p" ? 12 : 0), m)
    }
    if let parts = text.fields(#"([0-9]{2}):([0-9]{2})"#),
       let h = Int(parts[0]), let m = Int(parts[1]), h < 24, m < 60 { return (h, m) }
    return nil
  }

  private static let cityZones: [String: [String]] = {
    let ids = TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") && !$0.hasPrefix("Etc/") }
    return Dictionary(grouping: ids) {
      String($0.split(separator: "/").last ?? "").lowercased().replacingOccurrences(of: "_", with: " ")
    }
  }()

  private static func zone(for city: String) throws -> TimeZone {
    let aliases = ["san francisco": "America/Los_Angeles", "seattle": "America/Los_Angeles",
                   "new york city": "America/New_York", "nyc": "America/New_York",
                   "boston": "America/New_York", "washington dc": "America/New_York",
                   "amsterdam": "Europe/Amsterdam", "delhi": "Asia/Kolkata", "mumbai": "Asia/Kolkata",
                   "utc": "UTC", "gmt": "GMT"]
    if let id = aliases[city], let zone = TimeZone(identifier: id) { return zone }
    guard let ids = cityZones[city], ids.count == 1, let id = ids.first, let zone = TimeZone(identifier: id) else {
      throw AgentError(.ambiguousTarget, "Use a city with a known time zone, such as London, Warsaw or New York.")
    }
    return zone
  }

  func answer(at instant: Date, local: TimeZone) throws -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = local
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_GB")
    format.calendar = calendar
    format.timeZone = local
    format.dateFormat = "EEEE, d MMMM yyyy"
    switch self {
    case .date(let offset):
      guard let date = calendar.date(byAdding: .day, value: offset, to: instant) else { throw Self.invalidTime }
      return format.string(from: date)
    case .elapsed(let minutes):
      format.dateFormat = "HH:mm · EEEE, d MMMM yyyy"
      return "Local time · \(format.string(from: instant.addingTimeInterval(Double(minutes * 60))))"
    case .times(let first, let a, let second, let b):
      let left = try Self.time(city: first, zone: a).answer(at: instant, local: local)
      let right = try Self.time(city: second, zone: b).answer(at: instant, local: local)
      return left + "\n" + right
    case .time(let city, let zone):
      format.dateFormat = "HH:mm · EEEE, d MMMM yyyy"
      format.timeZone = zone ?? local
      return "\(city ?? "Local time") · \(format.string(from: instant))"
    case .convert(let hour, let minute, let from, let source, let to, let destination):
      format.dateFormat = "HH:mm · EEEE, d MMMM yyyy"
      calendar.timeZone = source
      let start = calendar.startOfDay(for: instant).addingTimeInterval(-1)
      let match = DateComponents(hour: hour, minute: minute, second: 0)
      guard let date = calendar.nextDate(after: start, matching: match, matchingPolicy: .strict, repeatedTimePolicy: .first),
            calendar.isDate(date, inSameDayAs: instant),
            date == calendar.nextDate(after: start, matching: match, matchingPolicy: .strict, repeatedTimePolicy: .last)
      else { throw Self.invalidTime }
      format.timeZone = source
      let sourceText = format.string(from: date)
      format.timeZone = destination
      return "\(from) · \(sourceText)\n\(to) · \(format.string(from: date))"
    }
  }

  private static let invalidTime = AgentError(.ambiguousTarget, "That local time is skipped or repeated today. Choose a different time.")
}

private extension String {
  var title: String {
    ["utc", "gmt", "nyc"].contains(self) ? uppercased() : capitalized
  }
}
