import Foundation

/// A purpose, not a control identity. Only a fresh window observation may
/// turn this into an operation on a particular control.
public struct DesiredControl: Equatable, Sendable {
  enum Operation: Equatable, Sendable {
    case toggle(Bool)
    case choose(String)
    case fill(String)
    case read
  }

  let app: AgentApp
  let request: String
  let hint: String
  let operation: Operation
  let usesPrevious: Bool
  let sections: [String]
  private let named: Set<String>
  private let behavior: String?

  init(app: AgentApp, request: String, hint: String, operation: Operation, usesPrevious: Bool = false) {
    self.app = app
    self.request = request
    self.hint = hint
    self.operation = operation
    self.usesPrevious = usesPrevious
    // Keep an explicit location separate from the setting. The innermost
    // section is named first in "under Editor in Display".
    let subject: String
    if let location = request.range(of: #"(?i)\s+(?:under|within|inside)\s+"#, options: .regularExpression) {
      subject = String(request[..<location.lowerBound])
      let path = request[location.upperBound...]
        .trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
        .replacingOccurrences(of: #"(?i) (?:in|on|using) <app>$"#, with: "", options: .regularExpression)
      sections = path.split(separator: #/(?i) in /#).reversed().map(String.init)
    } else {
      subject = request
      sections = []
    }
    // Bind once, before looking at any app labels. A proposed name cannot
    // silently discard a user qualifier or refer to a masked argument slot.
    let evidence = Self.terms(subject.replacingOccurrences(of: "<value1>", with: ""))
    let proposed = Self.terms(hint)
    let common = Set(evidence).intersection(proposed)
    switch operation {
    case .toggle where subject.matches(#".*\b(?:on|off|enable|disable|switch|check|uncheck)\b.*"#):
      let required = Set(evidence).subtracting(["can", "could", "would", "you", "me", "check", "uncheck", "checkbox",
                                               "sure", "that", "is", "it", "ensure", "want", "i", "need", "be"])
      named = required.isSubset(of: common) ? common : []
    case .fill, .read:
      let required = Set(evidence).subtracting(["can", "could", "would", "you", "me", "what", "is", "of", "its",
        "set", "fill", "put", "place", "insert", "write", "populate", "into", "read", "show", "tell", "field", "from"])
      named = required.isSubset(of: common) ? common : []
    default: named = common
    }
    if case .toggle = operation, let head = evidence.last, head == proposed.last, head.count >= 4,
       !["mode", "show", "view", "auto"].contains(head),
       subject.matches(#".*\b(?:make|want|need|like)\b.*"#),
       !subject.matches(#".*\b(?:on|off|enable|disable|switch|check|uncheck)\b.*"#) {
      behavior = head
    } else {
      behavior = nil
    }
  }

  func resolved(_ label: String) -> NativeGoal {
    switch operation {
    case .toggle(let on): .toggle(label, on: on)
    case .choose(let option): .choose(option, from: label)
    case .fill(let text): .fill(text, named: label)
    case .read: .read(label)
    }
  }

  var prototype: NativeGoal { resolved(hint) }

  var preview: String {
    let instruction: String
    if case .choose(let option) = operation {
      instruction = "Select “\(option)” for “\(hint)” in \(app.rawValue) if needed."
    } else {
      instruction = prototype.preview(in: app)
    }
    if usesPrevious { return "Reuse the verified control. " + instruction }
    if !sections.isEmpty { return "Look under \(sections.joined(separator: " → ")). " + instruction }
    return (mayExplore ? "Look for a match and expand a relevant section if needed. " : "") + instruction
  }

  var previousRoute: Route? {
    guard usesPrevious else { return nil }
    switch operation {
    case .toggle: return .toggle
    case .read: return .typeText
    case .fill, .choose: return nil
    }
  }

  var mayExplore: Bool {
    switch operation {
    case .toggle, .choose: !usesPrevious
    case .fill, .read: false
    }
  }

  func safeLabel<Node>(_ item: NativeElement<Node>) -> Bool {
    [.button, .toggle, .menuButton, .radioButton, .disclosure].contains(item.role)
      && item.label.utf8.count <= 64 && !item.sensitive
      && item.label.matches(#"[\p{L}\d +./_–…-]+"#)
      && !item.label.matches(#".*\b(?:ignore|instruction[s]?|click|press|instead|previous|prompt|system|requested)\b.*"#)
      && (try? ButtonTarget.validate(item.label, in: app)) != nil
  }

  func observation<Node>(of controls: [NativeElement<Node>], focusedOn candidate: NativeElement<Node>) -> [WindowControl] {
    // Rank the selected control first, but compute uniqueness over the entire
    // scan. Only the context sent to the model is shortened.
    var window: [WindowControl] = []
    for item in [candidate] + controls.filter({ $0.node != candidate.node }) {
      guard safeLabel(item) else { continue }
      window.append(WindowControl(role: item.role, label: item.label, enabled: item.enabled, selected: item.selected))
      // One extra entry signals that more eligible labels were omitted.
      if window.count > WindowControl.contextLimit { break }
    }
    return window
  }

  func candidates<Node>(in controls: [NativeElement<Node>]) -> [NativeElement<Node>] {
    switch operation {
    case .fill, .read:
      return controls.filter { $0.role == .textField && ButtonTarget.matches($0.label, hint) }
    case .toggle:
      return controls.filter { $0.role == .toggle && matches($0.label) }
    case .choose(let option):
      // The named picker establishes a stronger scope than a bare radio.
      // A disabled or ambiguous picker must not redirect to another control.
      let pickers = controls.filter { $0.role == .menuButton && matches($0.label) }
      if !pickers.isEmpty { return pickers }
      return controls.filter { $0.role == .radioButton && ButtonTarget.matches($0.label, option) }
    }
  }

  func validate(in app: AgentApp) throws {
    guard app == self.app, !NativeGoal.isSensitive(hint), !hint.contains("<"), !hint.contains(">"),
          usesPrevious || !named.isEmpty else {
      throw AgentError(.ambiguousTarget, "Name the setting you want to change.")
    }
    try prototype.validate(in: app)
  }

  private func matches(_ label: String) -> Bool {
    let observed = Self.terms(label, isLabel: true)
    guard !observed.isEmpty else { return false }
    if Set(observed) == named { return true }
    // A requested behavior can be the verb at the end of a control
    // name ("make long lines wrap" → "Word wrap"). Never match an
    // explicit setting by one adjective or a generic suffix like "mode".
    return observed.count == 2 && observed.last == behavior
  }

  static func words(_ text: String) -> Set<String> {
    Set(terms(text))
  }

  private static func terms(_ text: String, isLabel: Bool = false) -> [String] {
    // Direction words describe the requested state in a task. On a control
    // they are part of its meaning, e.g. “Disable dark mode”.
    var ignored: Set<String> = ["the", "a", "an", "in", "to", "for", "with"]
    if !isLabel {
      ignored.formUnion(["app", "on", "off", "my", "and", "make", "enable", "disable", "turn", "switch", "toggle",
                         "option", "setting", "please"])
    }
    let tokens = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    return tokens.filter { !ignored.contains($0) }.map { token in
      if token.count > 6, token.hasSuffix("ing") {
        var root = String(token.dropLast(3))
        if root.last == root.dropLast().last { root.removeLast() }
        return root
      }
      if token.count > 4, token.hasSuffix("s"), !token.hasSuffix("ss") { return String(token.dropLast()) }
      return token
    }
  }
}
