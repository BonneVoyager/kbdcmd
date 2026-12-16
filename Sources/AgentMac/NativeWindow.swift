import AppKit
import ApplicationServices
import AgentKit
import Core

/// Keep all handles in this process and original window across model calls,
/// approvals and verification. Never write via the clipboard or keystrokes.
@MainActor struct NativeWindow: ControlSurface {
  private let view: ApplicationView
  private let window: AXUIElement
  private let caption: String?
  private let roles: Set<InterfaceSummary.Control.Role>
  private let runsSearch: Bool
  private let browserScroll: BrowserScrollArea?

  init(_ view: ApplicationView, goal: NativeGoal) throws {
    self.view = view
    window = try view.window()
    caption = window.get(Ax.titleAttr)
    if view.app == .safari || view.app.isBrave {
      guard case .scroll = goal else { throw AgentError.stale }
      browserScroll = try BrowserScrollArea(view: view, window: window)
    } else { browserScroll = nil }
    if case .search(_, _, .run) = goal { runsSearch = true } else { runsSearch = false }
    roles = switch goal {
    case .adaptive:
      if goal.route == .typeText || goal.route == .readText {
        [.textField, .disclosure]
      } else {
        [.toggle, .button, .disclosure, .radioButton, .menuButton]
      }
    case .search, .showSearch: [.searchField, .textField, .button]
    case .fill, .read: [.textField]
    case .select: [.radioButton]
    case .selectItem: [.radioButton, .row]
    case .choose: [.menuButton]
    case .toggle: [.toggle]
    case .selectRow: [.row]
    case .scroll: [.scrollBar]
    }
  }

  var target: String {
    "\(view.app.approvalName) · PID \(view.process.processIdentifier) → \(String((caption ?? "Window").prefix(100)))"
  }

  private func validate(frontmost: Bool) throws {
    try view.recheck(window, frontmost: frontmost)
    guard window.get(Ax.titleAttr) == caption,
          !frontmost || NSWorkspace.shared.frontmostApplication == view.process else { throw AgentError.stale }
  }

  func elements(frontmost: Bool) throws -> [NativeElement<AXUIElement>] {
    try validate(frontmost: frontmost)
    if let browserScroll {
      let bar = try browserScroll.revalidated(in: view, window: window)
      try validate(frontmost: frontmost)
      return [Self.scrollBar(bar)]
    }
    var result: [NativeElement<AXUIElement>] = []
    _ = try view.scanControls(in: window, includeRows: roles.contains(.row)) { element, role in
      guard roles.contains(role) else { return }
      if role == .scrollBar {
        result.append(Self.scrollBar(element))
        return
      }
      if role == .row {
        result.append(.init(element, role: role, label: try element.accessibleLabel() ?? "",
                            enabled: element.get(Ax.enabledAttr) == true, writable: element.writable(kAXSelectedAttribute),
                            selected: element.attribute(kAXSelectedAttribute) as? Bool))
        return
      }
      if role == .button || role == .toggle || role == .radioButton || role == .menuButton || role == .disclosure {
        if role == .menuButton, element.get(Ax.roleAttr) != kAXPopUpButtonRole { return }
        let selection = element.selection(for: role)
        result.append(.init(element, role: role, label: try element.accessibleLabel() ?? "",
                            enabled: element.get(Ax.enabledAttr) == true, pressable: element.canPress, selected: selection))
        return
      }
      guard role == .searchField || role == .textField else { return }
      guard let name = try element.nonSecureFieldName(isSearch: role == .searchField) else { return }
      result.append(.init(element, role: role, label: name, enabled: element.get(Ax.enabledAttr) == true,
                          writable: element.writableValue,
                          searchTrigger: role == .searchField ? try searchTrigger(element) : nil))
    }
    try validate(frontmost: frontmost)
    return result
  }

  private func checkField(_ field: AXUIElement) throws {
    guard field.belongs(to: view.process.processIdentifier), field.element(kAXWindowAttribute) == window,
          field.get(Ax.roleAttr) == kAXTextFieldRole, try field.fieldSubrole() != kAXSecureTextFieldSubrole,
          field.get(Ax.enabledAttr) == true else { throw AgentError.stale }
  }

  func menus(matching names: Set<String>) throws -> [NativeElement<AXUIElement>] {
    try validate(frontmost: false)
    return try view.menus(matchingAny: names).map { item in
      .init(item.element, role: .menuButton, label: item.path.last ?? "", enabled: item.enabled,
            pressable: item.element.canPress, menuPath: item.path)
    }
  }

  func text(of element: NativeElement<AXUIElement>, limit: Int) throws -> String {
    let field = element.node
    try checkField(field)
    if let size = field.attribute(kAXNumberOfCharactersAttribute) as? Int, size > limit {
      throw AgentError.fieldExceedsLimit(limit)
    }
    guard let value = field.attribute(kAXValueAttribute) as? String else {
      throw AgentError(.unsupported, "The field value is unavailable.")
    }
    guard value.utf16.count <= limit else { throw AgentError.fieldExceedsLimit(limit) }
    return value
  }

  func fill(_ element: NativeElement<AXUIElement>, with value: String) throws {
    try validate(frontmost: true)
    guard element.node.writableValue, try text(of: element, limit: 0).isEmpty else { throw AgentError.stale }
    try set(kAXValueAttribute, of: element.node, to: value as CFString)
  }

  /// Ordinary fields also expose AXConfirm. Only a native search field
  /// may authorize it or identify a specific button via AXSearchButton.
  private func searchTrigger(_ field: AXUIElement) throws -> NativeElement<AXUIElement>.SearchTrigger? {
    guard runsSearch, try field.fieldSubrole() == kAXSearchFieldSubrole else { return nil }
    if field.canPerform(kAXConfirmAction) { return .confirm }
    guard let button = field.element(kAXSearchButtonAttribute), button != field.element(kAXClearButtonAttribute),
          button.belongs(to: view.process.processIdentifier), button.element(kAXWindowAttribute) == window,
          button.get(Ax.roleAttr) == kAXButtonRole, button.canPress,
          let label = try button.accessibleLabel(), NativeGoal.searchNames.contains(label.menuLookupName) else {
      return nil
    }
    return .button(button)
  }

  func submitSearch(_ field: NativeElement<AXUIElement>, query: String) throws {
    try validate(frontmost: true)
    guard let trigger = field.searchTrigger, try searchTrigger(field.node) == trigger,
          try text(of: field, limit: query.utf16.count).utf8.elementsEqual(query.utf8) else { throw AgentError.stale }
    try Task.checkCancellation()
    // A timeout can mean the app already searched. Never try a second path.
    let result = switch trigger {
    case .confirm: AXUIElementPerformAction(field.node, kAXConfirmAction as CFString)
    case .button(let button): AXUIElementPerformAction(button, kAXPressAction as CFString)
    }
    guard result == .success else { throw AgentError.searchUnconfirmed }
  }

  private func set(_ attribute: String, of node: AXUIElement, to value: CFTypeRef) throws {
    try validate(frontmost: true)
    guard node.belongs(to: view.process.processIdentifier), node.element(kAXWindowAttribute) == window,
          node.get(Ax.enabledAttr) == true, node.writable(attribute) else { throw AgentError.stale }
    try Task.checkCancellation()
    let result = AXUIElementSetAttributeValue(node, attribute as CFString, value)
    guard result == .success || result == .cannotComplete else {
      throw AgentError(.verificationFailed, "The app rejected the change. Check the control.")
    }
  }

  private static func scrollBar(_ element: AXUIElement) -> NativeElement<AXUIElement> {
    .init(element, role: .scrollBar, label: "", enabled: element.get(Ax.enabledAttr) == true,
          writable: element.writableValue, position: element.scrollPosition)
  }

  func scroll(_ element: NativeElement<AXUIElement>, to position: Double, byPage: Bool) throws {
    guard (0...1).contains(position), element.node.get(Ax.roleAttr) == kAXScrollBarRole,
          let original = element.position, element.node.scrollPosition == original else { throw AgentError.stale }
    if byPage {
      // A page is defined by the control, not a percentage of a document.
      let subrole = position > original ? kAXIncrementPageSubrole : kAXDecrementPageSubrole
      let targets = try element.node.uniqueElements(kAXChildrenAttribute, limit: 12, unavailable: "No page controls.")
        .filter { $0.get(Ax.subroleAttr) == subrole && $0.get(Ax.roleAttr) == kAXButtonRole && $0.canPress }
      guard targets.count == 1, let button = targets.first else {
        throw AgentError(.unsupported, "This app doesn’t expose a page control. Try “Scroll down” or “Scroll up”.")
      }
      try view.press(button, in: window) {
        try validate(frontmost: true)
        guard button.element(kAXParentAttribute) == element.node, element.node.scrollPosition == original,
              button.get(Ax.subroleAttr) == subrole else { throw AgentError.stale }
        _ = try browserScroll?.revalidated(in: view, window: window)
      }
    } else {
      try set(kAXValueAttribute, of: element.node, to: NSNumber(value: position))
    }
  }

  func selection(of picker: NativeElement<AXUIElement>) throws -> String {
    guard picker.node.element(kAXWindowAttribute) == window,
          picker.node.get(Ax.roleAttr) == kAXPopUpButtonRole,
          let current = picker.node.attribute(kAXValueAttribute) as? String else {
      throw AgentError(.unsupported, "The dropdown does not expose a selected value.")
    }
    return current
  }

  func options(of picker: NativeElement<AXUIElement>) throws -> [NativeElement<AXUIElement>]? {
    try validate(frontmost: true)
    var menu: AXUIElement?
    var items: [NativeElement<AXUIElement>] = []
    try view.scan(picker.node) { element, role, _ in
      if element == picker.node { return true }
      if role == kAXMenuRole {
        guard menu == nil else { throw AgentError(.ambiguousTarget, "Multiple dropdown menus are open.") }
        menu = element
        return true
      }
      guard role == kAXMenuItemRole, let menu, element.element(kAXParentAttribute) == menu else { return false }
      items.append(.init(element, role: .menuButton, label: try element.accessibleLabel() ?? "",
                         enabled: element.get(Ax.enabledAttr) == true, pressable: element.canPress))
      return false
    }
    return menu == nil ? nil : items
  }

  func choose(_ option: NativeElement<AXUIElement>, in picker: NativeElement<AXUIElement>) throws {
    try view.press(option.node, in: window) {
      guard try options(of: picker)?.contains(option) == true else { throw AgentError.stale }
    }
  }

  func press(_ element: NativeElement<AXUIElement>) throws {
    if element.role == .row {
      guard element.node.get(Ax.roleAttr) == kAXRowRole, try element.node.accessibleLabel() == element.label,
            element.node.attribute(kAXSelectedAttribute) as? Bool == false else { throw AgentError.stale }
      try set(kAXSelectedAttribute, of: element.node, to: kCFBooleanTrue)
      return
    }
    try view.press(element.node, in: window) {
      try validate(frontmost: true)
      guard element.menuPath.isEmpty ? element.node.element(kAXWindowAttribute) == window
              : element.node.get(Ax.roleAttr) == kAXMenuItemRole,
            element.node.get(Ax.enabledAttr) == true, try element.node.accessibleLabel() == element.label,
            element.selected == nil || element.node.selection(for: element.role) == element.selected else {
        throw AgentError.stale
      }
    }
  }
}

extension AXUIElement {
  func nonSecureFieldName(isSearch: Bool) throws -> String? {
    guard try fieldSubrole() != kAXSecureTextFieldSubrole else { return nil }
    return try accessibleLabel() ?? (attribute(kAXPlaceholderValueAttribute) as? String)
      ?? (isSearch ? "Search" : "")
  }

  /// An unreadable subrole is different from a field with no subrole. A timeout
  /// must never turn a secure field with a search-like label into plain input.
  func fieldSubrole() throws -> String? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(self, kAXSubroleAttribute as CFString, &value) {
    case .noValue, .attributeUnsupported: return nil
    case .success:
      guard let subrole = value as? String else { throw AgentError.stale }
      return subrole
    default: throw AgentError.stale
    }
  }
}

private extension AXUIElement {
  var scrollPosition: Double? {
    guard attribute(kAXOrientationAttribute) as? String == kAXVerticalOrientationValue,
          attribute(kAXMinValueAttribute) as? Double == 0,
          attribute(kAXMaxValueAttribute) as? Double == 1 else { return nil }
    return attribute(kAXValueAttribute) as? Double
  }
}

extension AXUIElement {
  func selection(for role: InterfaceSummary.Control.Role) -> Bool? {
    if role == .disclosure {
      guard get(Ax.roleAttr) == kAXDisclosureTriangleRole else { return nil }
      if let expanded = attribute(kAXExpandedAttribute) as? Bool { return expanded }
    } else if role != .toggle && role != .radioButton { return nil }
    if let number = attribute(kAXValueAttribute) as? NSNumber {
      switch number.doubleValue {
      case 0: return false
      case 1: return true
      default: return nil // A mixed checkbox is neither on nor off.
      }
    }
    return role == .disclosure ? nil : attribute(kAXSelectedAttribute) as? Bool
  }
}
