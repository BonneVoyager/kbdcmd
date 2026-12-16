import Foundation

/// Window and cells stay in Accessibility's global, top-left coordinate space.
/// The helper derives the target from the same bounded path as the overlay.
package struct AgentVoiceGrid: Equatable, Codable, Sendable {
  package enum Action: String, Sendable { case identify, press, menu, scrollUp, scrollDown }
  package enum Command: Equatable {
    case show, hide, zoom(Int), out, select(Int, Action)

    package init?(_ speech: String) {
      guard speech.utf8.count <= 120, speech.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
      var words = speech.trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
        .lowercased().replacingOccurrences(of: "’", with: "'").split(separator: " ").map(String.init)
      if words.first == "please" { words.removeFirst() }
      if words.suffix(2) == ["in","telegram"] { words.removeLast(2) }
      switch words.joined(separator: " ") {
      case "show grid", "show the grid", "show telegram grid", "show voice grid", "reset grid": self = .show
      case "hide grid", "hide the grid", "dismiss grid", "close grid", "hide numbers", "hide the numbers",
           "dismiss numbers", "stop reading": self = .hide
      case "zoom out", "go back one level": self = .out
      default:
        let names = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        guard let last = words.popLast() else { return nil }
        // Local recognition frequently turns "cell two" into "cell to".
        // Do not repair ordinary words in message text or other commands.
        let number = words.last == "cell" ? (["to": "two", "too": "two", "free": "three", "for": "four"][last] ?? last) : last
        guard let index = names.indices.first(where: { names[$0] == number || String($0 + 1) == number }) else { return nil }
        if words.last == "number" { words.removeLast() }
        switch words.joined(separator: " ") {
        case "zoom", "zoom in", "zoom into", "zoom in on", "zoom cell", "zoom into cell": self = .zoom(index + 1)
        case "click cell", "tap cell", "press cell", "click grid": self = .select(index + 1, .press)
        case "scroll down in cell", "scroll down cell": self = .select(index + 1, .scrollDown)
        case "scroll up in cell", "scroll up cell": self = .select(index + 1, .scrollUp)
        case "right click cell", "right-click cell", "show menu for cell": self = .select(index + 1, .menu)
        case "what's in cell", "what is in cell", "describe cell", "identify cell": self = .select(index + 1, .identify)
        default: return nil
        }
      }
    }

    package var preview: String {
      switch self {
      case .show: "Show a numbered grid over the current Telegram window."
      case .hide: "Dismiss the Telegram overlay."
      case .out: "Zoom out one grid level."
      case .zoom(let cell): "Zoom into cell \(cell)."
      case .select(let cell, let action):
        switch action {
        case .scrollUp, .scrollDown: "Scroll \(action == .scrollUp ? "up" : "down") in the panel under cell \(cell)."
        case .press: "Review the Telegram control at the center of cell \(cell) before pressing it."
        case .menu: "Show the actions for the Telegram control in cell \(cell)."
        case .identify: "Identify the Telegram control at the center of cell \(cell)."
        }
      }
    }
  }

  package let window: CGRect
  private let path: [Int]
  init?(window: CGRect, path: [Int] = []) {
    guard !window.isEmpty, window.width.isFinite, window.height.isFinite,
          window.minX.isFinite, window.minY.isFinite, path.count <= 4, path.allSatisfy((1...9).contains) else { return nil }
    self.window = window
    self.path = path
  }

  package init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    guard let grid = try Self(window: c.decode(CGRect.self, forKey: .window), path: c.decode([Int].self, forKey: .path)) else {
      throw AgentRoutineError("Invalid grid. Say “Show grid” again.")
    }
    self = grid
  }

  private func slice(_ rect: CGRect, _ number: Int) -> CGRect {
    let width = rect.width / 3, height = rect.height / 3
    return CGRect(x: rect.minX + CGFloat((number - 1) % 3) * width, y: rect.minY + CGFloat((number - 1) / 3) * height,
                  width: width, height: height)
  }

  var region: CGRect { path.reduce(window, slice) }
  package func cell(_ number: Int) -> CGRect? {
    guard (1...9).contains(number) else { return nil }
    return slice(region, number)
  }

  func zoomed(into number: Int) -> Self? {
    guard let next = cell(number), min(next.width, next.height) >= 48 else { return nil }
    return Self(window: window, path: path + [number])
  }

  var parent: Self? { path.isEmpty ? nil : Self(window: window, path: Array(path.dropLast())) }

  struct Badge {
    let number: Int
    let center: CGPoint
  }

  /// Keep gaps in the numbering. A control without usable geometry is
  /// still available at the same number in the spoken results list.
  func badges(for frames: [CGRect?]) -> [Badge] {
    guard min(window.width, window.height) >= 24 else { return [] }
    var badges: [Badge] = []
    for (index, frame) in frames.prefix(12).enumerated() {
      guard let frame, !frame.isEmpty, !frame.isInfinite else { continue }
      let visible = window.intersection(frame)
      guard !visible.isNull, min(visible.width, visible.height) >= 10 else { continue }
      let center = CGPoint(
        x: max(12, min(window.width - 12, visible.minX - window.minX + min(15, visible.width / 2))),
        y: max(12, min(window.height - 12, visible.midY - window.minY))
      )
      if !badges.contains(where: { hypot($0.center.x - center.x, $0.center.y - center.y) < 23 }) {
        badges.append(Badge(number: index + 1, center: center))
      }
    }
    return badges
  }
}
