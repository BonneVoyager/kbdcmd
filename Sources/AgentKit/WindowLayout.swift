import CoreGraphics
import Foundation

/// Screen and window rectangles use Accessibility coordinates, with Y increasing downwards.
public enum WindowLayout: String, Sendable {
  case left, right, top, bottom, center, maximize, grow, shrink, nextDisplay, previousDisplay
  case topLeft = "top left", topRight = "top right"
  case bottomLeft = "bottom left", bottomRight = "bottom right"

  /// Use the screen containing the largest part of the window. Display
  /// cycling follows the desktop arrangement and skips mirrored rectangles.
  package func frame(in screens: [CGRect], current: CGRect, mainDisplay: Bool) throws -> CGRect {
    guard let primary = screens.first else { throw AgentError.stale }
    if mainDisplay { return frame(in: primary, current: current) }
    func overlap(_ area: CGRect) -> CGFloat {
      let shared = area.intersection(current)
      return shared.isNull ? 0 : shared.width * shared.height
    }
    guard var screen = screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else {
      throw AgentError(.unsupported, "Show the window on a connected display first.")
    }
    if self == .nextDisplay || self == .previousDisplay {
      let displays = screens.reduce(into: [CGRect]()) { if !$0.contains($1) { $0.append($1) } }
        .sorted { ($0.minX, $0.minY) < ($1.minX, $1.minY) }
      guard displays.count > 1, let index = displays.firstIndex(of: screen) else {
        throw AgentError(.unsupported, "Connect a second display with an extended desktop.")
      }
      screen = displays[(index + (self == .nextDisplay ? 1 : displays.count - 1)) % displays.count]
    }
    return frame(in: screen, current: current)
  }

  private func frame(in visible: CGRect, current: CGRect) -> CGRect {
    let horizontal = visible.divided(atDistance: floor(visible.width / 2), from: .minXEdge)
    let vertical = visible.divided(atDistance: floor(visible.height / 2), from: .minYEdge)
    switch self {
    case .maximize: return visible
    case .grow, .shrink:
      let factor: CGFloat = self == .grow ? 1.2 : 0.8
      let width = min(visible.width, floor(current.width * factor))
      let height = min(visible.height, floor(current.height * factor))
      return CGRect(x: max(visible.minX, min(visible.maxX - width, floor(current.midX - width / 2))),
                    y: max(visible.minY, min(visible.maxY - height, floor(current.midY - height / 2))),
                    width: width, height: height)
    case .center, .nextDisplay, .previousDisplay:
      let width = min(current.width, visible.width)
      let height = min(current.height, visible.height)
      return CGRect(x: floor(visible.midX - width / 2), y: floor(visible.midY - height / 2),
                    width: width, height: height)
    case .left: return horizontal.slice
    case .right: return horizontal.remainder
    case .top: return vertical.slice
    case .bottom: return vertical.remainder
    case .topLeft: return horizontal.slice.intersection(vertical.slice)
    case .topRight: return horizontal.remainder.intersection(vertical.slice)
    case .bottomLeft: return horizontal.slice.intersection(vertical.remainder)
    case .bottomRight: return horizontal.remainder.intersection(vertical.remainder)
    }
  }

  func preview(_ app: AgentApp) -> String {
    switch self {
    case .grow: "Enlarge the \(app.rawValue) window by up to 20% within the desktop."
    case .shrink: "Reduce the \(app.rawValue) window by 20%."
    case .nextDisplay: "Move the \(app.rawValue) window to the next display."
    case .previousDisplay: "Move the \(app.rawValue) window to the previous display."
    case .maximize: "Fill the available desktop with the \(app.rawValue) window."
    case .center: "Center the \(app.rawValue) window."
    default: "Move the \(app.rawValue) window to the \(rawValue) \(rawValue.contains(" ") ? "quarter" : "half") of the desktop."
    }
  }
}

extension Planner {
  static func windowCommand(_ text: String, apps: [AgentApp]) throws -> Command? {
    let name = #"(?:the )?(.+?)(?: window)?"#
    let pair = #"(?:please )?(?:put|move|snap|tile|place|arrange) "#
    let split = #"(?: (?:on|to) the)? left(?: half| side)?(?:,? and |, )"#
    if let parts = text.fields(pair + name + " and " + name + " (?:side[ -]by[ -]side|next to each other)")
        ?? text.fields(#"split (?:the |my )?(?:screen|display|desktop) between "# + name + " and " + name)
        ?? text.fields(pair + name + split + name + #"(?: (?:on|to) the)? right(?: half| side)?"#) {
      guard let left = try AgentApp.resolve(parts[0], additionalApps: apps),
            let right = try AgentApp.resolve(parts[1], additionalApps: apps) else {
        throw AgentError(.unsupported, "Name two installed apps with open windows.")
      }
      return .sideBySide(left: left, right: right)
    }
    if let target = text.fields(#"(?:make|put|take) \#(name) (?:in(?:to)? )?full[ -]?screen"#)?.first,
       let app = try AgentApp.resolve(target, additionalApps: apps) {
      return .setFullScreen(app, true)
    }
    if let parts = text.fields(#"(enter|exit|leave) full[ -]?screen(?: mode)? (?:in|for) \#(name)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .setFullScreen(app, parts[0].lowercased() == "enter")
    }
    if let parts = text.fields(#"(?:please )?(maximi[sz]e|cent(?:er|re)) \#(name)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .arrangeWindow(app, parts[0].lowercased().hasPrefix("max") ? .maximize : .center)
    }
    if let parts = text.fields(#"make \#(name) (?:a (?:little|bit) )?(bigger|larger|smaller)"#),
       let app = try AgentApp.resolve(parts[0], additionalApps: apps) {
      return .arrangeWindow(app, parts[1].lowercased() == "smaller" ? .shrink : .grow)
    }
    if let parts = text.fields(#"(shrink|enlarge|grow) \#(name)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .arrangeWindow(app, parts[0].lowercased() == "shrink" ? .shrink : .grow)
    }
    if let parts = text.fields(#"(?:move|put|send) \#(name) (?:to|on) (?:the |my )?(next|previous|other) (?:screen|monitor|display)"#),
       let app = try AgentApp.resolve(parts[0], additionalApps: apps) {
      return .arrangeWindow(app, parts[1].lowercased() == "previous" ? .previousDisplay : .nextDisplay)
    }
    if let target = text.fields(#"minimi[sz]e \#(name)"#)?.first,
       let app = try AgentApp.resolve(target, additionalApps: apps) {
      return .setMinimized(app, true)
    }
    if let target = text.fields(#"(?:restore|unminimi[sz]e) (?:the )?(?:minimi[sz]ed )?(.+?) window"#)?.first,
       let app = try AgentApp.resolve(target, additionalApps: apps) {
      return .setMinimized(app, false)
    }
    let position = #"((?:top|bottom)(?:[ -](?:left|right))?|left|right|cent(?:er|re))"#
    if let parts = text.fields(#"(?:please )?(?:put|move|snap|tile|place) \#(name) (?:over )?(?:(?:on|to|in|into) )?(?:the )?\#(position)(?: (?:half|side|quarter|corner))?(?: of (?:the |my )?(?:screen|display|desktop))?"#),
       let app = try AgentApp.resolve(parts[0], additionalApps: apps),
       let layout = WindowLayout(rawValue: parts[1].lowercased().replacingOccurrences(of: "-", with: " ")
        .replacingOccurrences(of: "centre", with: "center")) {
      return .arrangeWindow(app, layout)
    }
    return nil
  }
}
