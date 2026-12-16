import Foundation

/// A click is a single, literal AXButton request. Menu aliases, coordinates
/// and suggested actions are deliberately outside this resolver.
package enum ButtonTarget {
  /// Only positive observations count. A missing attribute or a focus
  /// change alone does not establish that the button did anything.
  package struct State: Equatable {
    package let label: String?
    let enabled: Bool?
    let expanded: Bool?
    let selected: Bool?

    package init(label: String?, enabled: Bool?, expanded: Bool? = nil, selected: Bool? = nil) {
      self.label = label
      self.enabled = enabled
      self.expanded = expanded
      self.selected = selected
    }

    package func changed(from original: Self) -> Bool {
      if let label, !label.isEmpty, label != original.label { return true }
      if let expanded, let previous = original.expanded, expanded != previous { return true }
      if let selected, let previous = original.selected, selected != previous { return true }
      return enabled == false && original.enabled == true
    }
  }

  package static func validate(_ title: String, in app: AgentApp) throws {
    guard !title.isEmpty, title == title.trimmingCharacters(in: .whitespacesAndNewlines),
          title.utf8.count <= 128, title.rangeOfCharacter(from: .controlCharacters) == nil,
          !title.contains(where: { $0.isNewline || "\"“”".contains($0) }),
          title.range(of: #"(?i)\A(?:first|last|next to|any|at \d|button \d)|\b(?:then|and (?:click|press|open))\b|\d+\s*[,;]\s*\d+"#,
                      options: .regularExpression) == nil
    else { throw AgentError(.invalidInput, "Use a single exact button label, without coordinates or additional steps.") }

    // Reject known consequential commands even when requested literally.
    // Labels alone cannot establish intent. All other presses still require
    // interactive approval of the actual app, window and control.
    let restricted = [
      "send|submit|post|publish|share|invite|upload|forward message|call|join|record",
      "delete|remove|erase|clear|discard|trash|empty|reset|uninstall|quit|close|replace|overwrite|save|export",
      "buy|pay|order|purchase|checkout|transfer|subscribe|confirm|accept|agree|approve",
      "allow|authorize|grant|unlock|password|passkey|sign in|sign out|log in|log out|install|update|execute|run",
      "wyślij|opublikuj|udostępnij|usuń|wymaż|zapisz|kup|zapłać|zatwierdź|zezwól|uruchom",
    ].joined(separator: "|")
    guard !app.limitsInteraction, title.range(of: "(?i)\\b(?:\(restricted))\\b", options: .regularExpression) == nil else {
      throw AgentError(.unsupported, "This action needs to be handled directly in the app.")
    }
  }

  package static func matches(_ label: String?, _ requested: String) -> Bool {
    label?.caseInsensitiveCompare(requested) == .orderedSame
  }

  package static func unique<Element>(_ matches: [Element]) throws -> Element {
    guard let first = matches.first else {
      throw AgentError(.unsupported, "No button has that exact label. Use Inspect to see the app’s controls.")
    }
    guard matches.count == 1 else {
      throw AgentError(.ambiguousTarget, "More than one button has that label. Select a different window or control.")
    }
    return first
  }

  package static var disabled: AgentError {
    AgentError(.unsupported, "The button is disabled or does not expose a press action.")
  }
}
