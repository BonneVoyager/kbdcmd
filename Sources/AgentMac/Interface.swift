import AppKit
import ApplicationServices
import AgentKit
import Core

extension AXUIElement {
  var controlLabel: String? {
    if let title = get(Ax.titleAttr), !title.isEmpty { return title }
    return attribute(kAXDescriptionAttribute) as? String
  }

  /// Restrict the alternative to TextEdit's own toolbar. A similarly named
  /// button in a document, web view or dialog is never a Find command.
  var inToolbar: Bool {
    var ancestor = element(kAXParentAttribute)
    for _ in 0..<8 {
      guard let parent = ancestor else { break }
      if parent.get(Ax.roleAttr) == kAXToolbarRole { return true }
      if parent.get(Ax.roleAttr) == kAXWindowRole { break }
      ancestor = parent.element(kAXParentAttribute)
    }
    return false
  }
}

extension ApplicationView {
  /// Only traverse list rows for a lookup or selection. Exclude web content,
  /// documents and secure fields. Only observe switch state for voice guidance.
  func scanControls(in window: AXUIElement, allowPartial: Bool = false, includeRows: Bool = false,
                    visit: (AXUIElement, InterfaceSummary.Control.Role) throws -> Void) throws -> Bool {
    try scan(window, allowPartial: allowPartial) { element, role, _ in
      if element.attribute(kAXHiddenAttribute) as? Bool == true { return false }
      let kind: InterfaceSummary.Control.Role
      switch role {
      case kAXWindowRole: return element == window
      case kAXButtonRole: kind = .button
      case kAXDisclosureTriangleRole: kind = .disclosure
      case kAXCheckBoxRole: kind = .toggle
      case kAXPopUpButtonRole, kAXMenuButtonRole: kind = .menuButton
      case kAXRadioButtonRole: kind = .radioButton
      case kAXSliderRole: kind = .slider
      case kAXScrollBarRole:
        guard element.attribute(kAXOrientationAttribute) as? String == kAXVerticalOrientationValue else { return false }
        kind = .scrollBar
      case kAXListRole, kAXTableRole, kAXOutlineRole: return includeRows
      case kAXRowRole:
        guard includeRows else { return false }
        kind = .row
      case kAXTextFieldRole:
        kind = element.get(Ax.subroleAttr) == kAXSearchFieldSubrole ? .searchField : .textField
      case kAXTextAreaRole: kind = .editor
      case kAXSheetRole, kAXPopoverRole, kAXBrowserRole, kAXStaticTextRole,
           kAXImageRole, "AXLink", "AXWebArea", "AXDocument", "AXHTMLContent": return false
      default: return true
      }
      try visit(element, kind)
      return false
    }
  }

  func interfaceSummary(matching title: String?, forVoice: Bool = false) throws -> InterfaceSummary {
    let activity: AppActivity = process.isActive ? .active : .background
    func front() -> AXUIElement? {
      root.element(kAXFocusedWindowAttribute) ?? root.element(kAXMainWindowAttribute)
    }
    guard let window = front() else { return InterfaceSummary(activity: activity, window: .none) }
    guard window.belongs(to: process.processIdentifier) else { throw AgentError.stale }
    let focus = root.element(kAXFocusedUIElementAttribute)
    let dialog = window.get(Ax.modalAttr) == true || window.get(Ax.subroleAttr) == kAXDialogSubrole
      || window.get(Ax.subroleAttr) == kAXSystemDialogSubrole
    var controls: [InterfaceSummary.Control] = []
    let limit = forVoice ? InterfaceSummary.discoveryLimit : InterfaceSummary.limit
    let incomplete = try scanControls(in: window, allowPartial: true, includeRows: title != nil) { element, role in
      guard controls.count <= limit else { return }
      if forVoice, ![.button, .toggle, .radioButton, .searchField].contains(role) { return }
      let label: String?
      switch role {
      case .button, .toggle, .menuButton, .radioButton, .disclosure: label = element.controlLabel
      case .row: label = try element.accessibleLabel()
      case .textField, .searchField:
        label = title == nil ? nil : try element.nonSecureFieldName(isSearch: role == .searchField)
      default: label = nil
      }
      var enabled = element.get(Ax.enabledAttr)
      if forVoice, role == .button, !element.isPressableButton(in: window) { enabled = false }
      let state = forVoice && role == .toggle ? element.selection(for: role) : nil
      let control = InterfaceSummary.Control(role: role, label: label, enabled: enabled,
                                             focused: focus == element, selected: state)
      if control.matches(title) { controls.append(control) }
    }
    guard !process.isTerminated, try app.running(at: app.bundle()) == process, front() == window else {
      throw AgentError.stale
    }
    return InterfaceSummary(activity: activity, window: dialog ? .dialog : .regular,
                            controls: controls, truncated: incomplete, forVoice: forVoice)
  }

  private func findControls(in original: AXUIElement) throws -> (visible: Bool, button: AXUIElement?) {
    try recheck(original)
    var visible = false
    var buttons: [AXUIElement] = []
    _ = try scanControls(in: original) { element, role in
      if role == .searchField { visible = true }
      if role == .button, element.controlLabel == "Find", element.inToolbar, element.canPress {
        buttons.append(element)
      }
    }
    guard visible || buttons.count <= 1 else { throw AgentError(.ambiguousTarget, "Multiple Find buttons.") }
    return (visible, buttons.first)
  }

  func findControl(includingMenus: Bool) throws -> ObservedControl {
    let original = try window()
    let observed = try findControls(in: original)
    let verify: @MainActor () throws -> Void = {
      guard try findControls(in: original).visible == observed.visible else { throw AgentError.stale }
    }
    if observed.visible { return ObservedControl(visible: true, verifyCurrent: verify) }
    func prepareFind(_ control: AXUIElement, menu: Bool) -> PreparedStep {
      PreparedStep(target: "TextEdit") {
        let fresh = try findControls(in: original)
        guard !fresh.visible else { throw AgentError.stale }
        let current = try menu ? menuCommand("Find", key: "F") : fresh.button
        guard current == control else { throw AgentError.stale }
        try press(control, in: original)
      } check: {
        try findControls(in: original).visible ? .verified : .pending
      }
    }
    let button = observed.button.map { prepareFind($0, menu: false) }
    return try .hiddenFind(button: button, includingMenus: includingMenus, verifyCurrent: verify) {
      try prepareFind(menuCommand("Find", key: "F"), menu: true)
    }
  }

  /// Finder exposes a paired View command. An enabled “Hide Sidebar” is
  /// evidence that the sidebar is shown, and vice versa.
  private func sidebar(in original: AXUIElement) throws -> (visible: Bool, item: AXUIElement) {
    try recheck(original)
    let matches = try menus(matchingAny: ["show sidebar", "hide sidebar"]).filter {
      $0.path == ["View", "Show Sidebar"] || $0.path == ["View", "Hide Sidebar"]
    }
    guard matches.count <= 1 else { throw AgentError(.ambiguousTarget, "Multiple sidebar commands.") }
    guard let match = matches.first, match.enabled, match.element.canPress else {
      throw AgentError(.unsupported, "Select a Finder window with an enabled View menu sidebar command.")
    }
    return (match.path.last == "Hide Sidebar", match.element)
  }

  func sidebarControl(_ desired: Bool, includingMenus: Bool) throws -> ObservedControl {
    let original = try window()
    guard includingMenus else {
      return ObservedControl(visible: nil) { try recheck(original) }
    }
    let previous = try sidebar(in: original)
    let verify: @MainActor () throws -> Void = {
      let current = try sidebar(in: original)
      guard current.visible == previous.visible, current.item == previous.item else { throw AgentError.stale }
    }
    if desired == previous.visible { return ObservedControl(visible: desired, verifyCurrent: verify) }
    let step = PreparedStep(target: "Finder") {
      try verify()
      try press(previous.item, in: original)
    } check: {
      try sidebar(in: original).visible == desired ? .verified : .pending
    }
    return ObservedControl(visible: previous.visible, menu: step, verifyCurrent: verify)
  }
}
