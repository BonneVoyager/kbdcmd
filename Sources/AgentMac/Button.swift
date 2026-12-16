import AppKit
import ApplicationServices
import AgentKit
import Core

extension AXUIElement {
  func isPressableButton(in window: AXUIElement) -> Bool {
    let chrome = [kAXCloseButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
                  kAXMinimizeButtonSubrole, kAXToolbarButtonSubrole]
    return !chrome.contains(get(Ax.subroleAttr) ?? "") && canPress && element(kAXWindowAttribute) == window
  }

  // Unlike a read-only summary, a click cannot silently ignore an unreadable
  // label. That button might have exactly the name we are looking for.
  func accessibleLabel() throws -> String? {
    for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
      var value: CFTypeRef?
      switch AXUIElementCopyAttributeValue(self, attribute as CFString, &value) {
      case .attributeUnsupported, .noValue: continue
      case .success:
        guard let label = value as? String else { throw AgentError.stale }
        if !label.isEmpty { return label }
      default: throw AgentError(.limitReached, "The app did not expose a complete set of control labels.")
      }
    }
    return nil
  }

  func buttonState() throws -> ButtonTarget.State {
    try ButtonTarget.State(label: accessibleLabel(), enabled: get(Ax.enabledAttr),
                           expanded: attribute(kAXExpandedAttribute) as? Bool,
                           selected: attribute(kAXSelectedAttribute) as? Bool)
  }
}

private struct ButtonSearch {
  var matches: [AXUIElement] = []
  var buttons = Set<AXUIElement>()
  var hasSearchField = false
}

extension ApplicationView {
  private func searchButtons(named name: String, in window: AXUIElement) throws -> ButtonSearch {
    var search = ButtonSearch()
    _ = try scanControls(in: window) { element, role in
      if role == .searchField { search.hasSearchField = true }
      guard role == .button else { return }
      search.buttons.insert(element)
      if try ButtonTarget.matches(element.accessibleLabel(), name) { search.matches.append(element) }
    }
    return search
  }

  func prepareButton(named name: String) throws -> PreparedStep {
    let original = try window()
    let caption = original.get(Ax.titleAttr)
    let search = try searchButtons(named: name, in: original)
    let button = try ButtonTarget.unique(search.matches)
    let state = try button.buttonState()
    let identifier = button.get(Ax.identifierAttr)
    let subrole = button.get(Ax.subroleAttr)
    guard let label = state.label, ButtonTarget.matches(label, name) else { throw AgentError.stale }
    try ButtonTarget.validate(label, in: app)
    guard button.isPressableButton(in: original) else { throw ButtonTarget.disabled }
    try recheck(original, frontmost: false)

    // The title is only shown at the review prompt. Never send it to the
    // planner or the trace. Compare the full value again, including any suffix.
    let windowName = caption.flatMap { $0.isEmpty ? nil : String($0.prefix(100)) } ?? "Untitled window"
    let target = "\(app.approvalName) · PID \(process.processIdentifier) → \(windowName) → \(label)"
    var windowsBeforePress: Set<AXUIElement>?
    var hadSearchField = false
    return PreparedStep(target: target) {
      try recheck(original)
      let current = try searchButtons(named: name, in: original)
      guard current.matches == [button] else { throw AgentError.stale }
      hadSearchField = current.hasSearchField
      windowsBeforePress = try? root.uniqueElements(kAXWindowsAttribute, limit: 100, unavailable: "No window list.")
      try press(button, in: original) {
        guard button.element(kAXWindowAttribute) == original,
              button.get(Ax.roleAttr) == kAXButtonRole, button.get(Ax.subroleAttr) == subrole,
              button.get(Ax.identifierAttr) == identifier, try button.buttonState() == state,
              original.get(Ax.titleAttr) == caption,
              NSWorkspace.shared.frontmostApplication == process else { throw AgentError.stale }
      }
    } check: {
      try MacComputer.requireAccessibility()
      guard !process.isTerminated, try app.running(at: app.bundle()) == process, process.isActive else {
        throw AgentError.stale
      }
      guard let front = root.element(kAXFocusedWindowAttribute) ?? root.element(kAXMainWindowAttribute),
            front.belongs(to: process.processIdentifier) else { return .pending }
      if front != original {
        guard let windowsBeforePress, !windowsBeforePress.contains(front),
              front.get(Ax.roleAttr) == kAXWindowRole else { throw AgentError.stale }
        return .verified
      }
      if let children = original.attribute(kAXChildrenAttribute) as? [AXUIElement],
         children.contains(where: { $0.belongs(to: process.processIdentifier) && $0.get(Ax.roleAttr) == kAXSheetRole }) {
        return .verified
      }
      try recheck(original)
      if button.element(kAXWindowAttribute) == original, try button.buttonState().changed(from: state) {
        return .verified
      }
      // A replacement with the same label is inconclusive. Never press it.
      let remaining = try searchButtons(named: name, in: original)
      try recheck(original)
      if !hadSearchField && remaining.hasSearchField { return .verified }
      return remaining.matches.isEmpty && !remaining.buttons.contains(button) ? .verified : .pending
    }
  }
}
