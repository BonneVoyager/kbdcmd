import Foundation

/// A single, explicitly requested Kbdcmd countdown. No Clock.app control,
/// scheduled notifications, persistent alarm or timer surviving app exit.
public enum AgentTimerCommand: Equatable, Sendable {
  case start(Int)
  case status, pause, resume, cancel

  package init?(_ text: String) {
    let name = text.replacingOccurrences(of: #" (?:the|my) timer\z"#, with: " timer", options: .regularExpression)
    switch name {
    case "pause timer": self = .pause
    case "resume timer", "continue timer": self = .resume
    case "cancel timer", "stop timer", "dismiss timer": self = .cancel
    case "timer status", "how much time is left", "how much time is left on timer", "how long is left on timer",
         "how much longer on timer", "how much time is remaining on timer":
      self = .status
    default:
      guard let start = text.range(of: #"\A(?:start|set)(?: a)? "#, options: .regularExpression) else { return nil }
      var interval = String(text[start.upperBound...])
      if interval.hasPrefix("timer for ") { interval.removeFirst("timer for ".count) }
      else if interval.hasSuffix(" timer") { interval.removeLast(" timer".count) }
      else { return nil }
      guard let amount = Self.seconds(interval) else { return nil }
      self = .start(amount)
    }
  }

  private static let numberWords: [String: Int] = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .spellOut
    var names = ["a": 1, "an": 1]
    for n in 1...90 {
      guard let name = formatter.string(from: NSNumber(value: n)) else { continue }
      names[name.replacingOccurrences(of: "-", with: " ")] = n
    }
    return names
  }()

  private static func seconds(_ text: String) -> Int? {
    if text == "half an hour" { return 1_800 }
    if text == "half a minute" { return 30 }
    if text == "a quarter of an hour" { return 900 }
    let input = text.replacingOccurrences(of: #"(?<=\w)-(?=[a-z])"#, with: " ", options: .regularExpression)
    let units = ["hour": 3600, "hours": 3600, "minute": 60, "minutes": 60, "second": 1, "seconds": 1]
    var tokens = input.split(separator: " ")[...]
    var total = 0, lastUnit = Int.max
    while !tokens.isEmpty {
      guard let unitIndex = tokens.firstIndex(where: { units[String($0)] != nil }),
            let unit = units[String(tokens[unitIndex])], unit < lastUnit else { return nil }
      // “Two and a half minutes” and “two minutes and a half” have
      // the same duration. Accept a fraction only on the last unit.
      let prefix = tokens[..<unitIndex]
      let tail = tokens.suffix(from: unitIndex + 1)
      let half = ["and", "a", "half"].map { Substring($0) }
      let before = prefix.suffix(3).elementsEqual(half)
      let after = tail.elementsEqual(half)
      if before && !tail.isEmpty { return nil }
      let amount = (before ? prefix.dropLast(3) : prefix).joined(separator: " ")
      let number = amount.allSatisfy(\.isNumber) ? Int(amount) : numberWords[amount]
      guard let number, (1...43_200).contains(number), total == 0 || number < 60 else { return nil }
      total += number * unit
      if before || after {
        guard unit > 1 else { return nil }
        total += unit / 2
        break
      }
      lastUnit = unit
      tokens = tail
      if tokens.first == "and" {
        tokens = tokens.dropFirst()
        if tokens.isEmpty { return nil }
      }
    }
    return (1...43_200).contains(total) ? total : nil
  }

  var preview: String {
    switch self {
    case .start(let seconds): "Start a \(AgentCountdown.label(.seconds(seconds))) timer in Kbdcmd. Quitting Kbdcmd ends it."
    case .status: "Check the Kbdcmd timer."
    case .pause: "Pause the Kbdcmd timer."
    case .resume: "Resume the Kbdcmd timer."
    case .cancel: "Stop the Kbdcmd timer."
    }
  }
}

public struct AgentCountdown: Sendable {
  public enum State: Equatable, Sendable {
    case idle, running(ContinuousClock.Instant), paused(Duration), finished
  }

  public private(set) var state: State = .idle

  public init() {}

  public var deadline: ContinuousClock.Instant? {
    if case .running(let end) = state { return end }
    return nil
  }

  public static func label(_ remaining: Duration) -> String {
    let parts = remaining.components
    let seconds = max(0, parts.seconds + (parts.attoseconds > 0 ? 1 : 0))
    let time = Duration.seconds(seconds)
    return time.formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
  }

  @discardableResult public mutating func finishIfDue(at now: ContinuousClock.Instant) -> Bool {
    guard let deadline, deadline <= now else { return false }
    state = .finished
    return true
  }

  @discardableResult public mutating func perform(_ action: AgentTimerCommand, at now: ContinuousClock.Instant) throws -> String {
    finishIfDue(at: now)
    switch action {
    case .start(let seconds):
      guard state == .idle || state == .finished else {
        throw AgentRoutineError("A timer already exists. Say “Cancel my timer” before starting another.")
      }
      guard (1...43_200).contains(seconds) else { throw AgentRoutineError("Choose one second to 12 hours.") }
      state = .running(now + .seconds(seconds))
      return "Timer started · \(Self.label(.seconds(seconds)))"
    case .pause:
      guard let deadline else { throw AgentRoutineError("No timer is running.") }
      state = .paused(now.duration(to: deadline))
    case .resume:
      guard case .paused(let remaining) = state else { throw AgentRoutineError("No timer is paused.") }
      state = .running(now + remaining)
    case .cancel:
      guard state != .idle else { return "No active timer." }
      state = .idle
      return "Timer dismissed."
    case .status: break
    }
    switch state {
    case .idle: return "No active timer."
    case .running(let end): return "Timer · \(Self.label(now.duration(to: end))) remaining"
    case .paused(let duration): return "Timer paused · \(Self.label(duration)) remaining"
    case .finished: return "Time’s up."
    }
  }
}
