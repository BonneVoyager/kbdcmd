import AppKit
import ApplicationServices
import AgentKit
import Core

/// Keep browser chrome and site controls in separate trees. The page handle,
/// window and exact URL all have to survive the trip through the terminal.
@MainActor struct BravePage: PageSurface {
  private let view: ApplicationView
  private let window: AXUIElement

  init(_ view: ApplicationView) throws {
    guard view.app.isBrave else { throw AgentError(.unsupported, "Page controls require Brave Browser.") }
    // Chromium enables its Accessibility tree when a client requests the
    // application and web container roles. No browser settings are changed.
    guard view.root.get(Ax.roleAttr) == kAXApplicationRole else { throw AgentError.stale }
    self.view = view
    window = try view.window()
  }

  /// Descend only as far as the outer web area. Multiple exposed documents
  /// (for example a split view) cannot establish a unique page.
  func document(frontmost: Bool = true) throws -> (node: AXUIElement, url: URL)? {
    try view.recheck(window, frontmost: frontmost)
    var found: AXUIElement?
    try view.scan(window) { element, role, _ in
      switch role {
      case "AXWebArea":
        guard element.attribute(kAXHiddenAttribute) as? Bool != true else { return false }
        guard found == nil else {
          throw AgentError(.ambiguousTarget, "Brave exposes multiple pages. Select a single page first.")
        }
        found = element
        return false
      case kAXWindowRole: return element == window
      case kAXToolbarRole, kAXSheetRole, kAXPopoverRole, kAXTextFieldRole, kAXButtonRole, kAXStaticTextRole:
        return false
      default: return true
      }
    }
    try view.recheck(window, frontmost: frontmost)
    guard let node = found, node.element(kAXWindowAttribute) == window,
          let url = node.url(kAXURLAttribute) else { return nil }
    return (node, url)
  }

  func snapshot(_ read: PageRead, frontmost: Bool) throws -> PageSnapshot<AXUIElement> {
    guard let page = try document(frontmost: frontmost) else {
      if frontmost && read != .address { throw AgentError.stale }
      throw PageNotReady()
    }
    guard page.url.normalizedWebAddress != nil else {
      throw AgentError(.unsupported, "Select a regular HTTPS page in Brave.")
    }
    if read == .address { return try PageSnapshot(document: page.node, url: page.url, controls: []) }
    var controls: [PageControl<AXUIElement>] = []
    let limits = AXTree.Limits(maxDepth: 48, maxNodes: 3_000, maxChildren: 500, deadline: .now.advanced(by: .seconds(2)))
    let incomplete = try view.scan(page.node, allowPartial: true, limits: limits) { element, role, _ in
      switch role {
      case "AXWebArea": return element == page.node
      case "AXIframe", kAXWindowRole, kAXSheetRole, kAXPopoverRole, kAXStaticTextRole, kAXImageRole:
        return false
      case kAXTextFieldRole, kAXComboBoxRole, kAXTextAreaRole, "AXLink", kAXButtonRole:
        guard read.includes(input: role != "AXLink" && role != kAXButtonRole) else { return false }
        if let item = try control(element, role: role, read: read) { controls.append(item) }
        return false
      default: return true
      }
    }
    guard let current = try document(frontmost: frontmost), current.node == page.node,
          page.url.matchesWebAddress(current.url) else { throw AgentError.stale }
    return try PageSnapshot(document: page.node, url: page.url, controls: controls, truncated: incomplete)
  }

  /// Read labels and control state only, never arbitrary page text or form values.
  private func control(_ element: AXUIElement, role: String, read: PageRead) throws -> PageControl<AXUIElement>? {
    guard element.attribute(kAXHiddenAttribute) as? Bool != true else { return nil }
    let enabled = element.get(Ax.enabledAttr)
    switch role {
    case kAXTextFieldRole, kAXComboBoxRole, kAXTextAreaRole:
      let subrole = try element.fieldSubrole()
      guard subrole != kAXSecureTextFieldSubrole,
            let label = try PageSearchField.name(explicitSearch: subrole == kAXSearchFieldSubrole,
                                                 secure: subrole == kAXSecureTextFieldSubrole,
                                                 label: element.accessibleLabel() ?? linkedFieldLabel(element),
                                                 placeholder: element.attribute(kAXPlaceholderValueAttribute) as? String)
      else { return nil }
      return PageControl(element, role: .searchField, label: label, enabled: enabled)
    case "AXLink", kAXButtonRole:
      guard let name = try element.accessibleLabel()?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty else { return nil }
      let link = role == "AXLink"
      let detailed = read == .buttonsAndLinks
      return PageControl(element, role: link ? .link : .button, label: name, enabled: enabled,
                         destination: link && detailed ? element.url(kAXURLAttribute) : nil,
                         expanded: detailed && !link ? element.attribute(kAXExpandedAttribute) as? Bool : nil,
                         selected: detailed && !link ? element.attribute(kAXSelectedAttribute) as? Bool : nil)
    default: return nil
    }
  }

  /// Chromium can expose an HTML label through AXTitleUIElement. Only use
  /// the directly associated static label in this window.
  private func linkedFieldLabel(_ field: AXUIElement) -> String? {
    guard let label = field.element(kAXTitleUIElementAttribute),
          label.belongs(to: view.process.processIdentifier), label.element(kAXWindowAttribute) == window,
          label.get(Ax.roleAttr) == kAXStaticTextRole else { return nil }
    return label.attribute(kAXValueAttribute) as? String
  }

  func canPress(_ item: PageControl<AXUIElement>) -> Bool {
    item.node.belongs(to: view.process.processIdentifier) && item.node.element(kAXWindowAttribute) == window
      && item.node.canPress
  }

  func searchField(_ item: PageControl<AXUIElement>, contains text: String) throws -> Bool {
    let node = item.node
    guard item.role == .searchField, node.belongs(to: view.process.processIdentifier),
          node.element(kAXWindowAttribute) == window, let role = node.get(Ax.roleAttr),
          try control(node, role: role, read: .searchFields) == item,
          node.get(Ax.enabledAttr) == true, node.writableValue else { return false }
    if let size = node.attribute(kAXNumberOfCharactersAttribute) as? Int, size != text.utf16.count { return false }
    guard let value = node.attribute(kAXValueAttribute) as? String else { return false }
    return value.utf8.elementsEqual(text.utf8)
  }

  func apply(_ action: PageAction, to item: PageControl<AXUIElement>, on page: PageSnapshot<AXUIElement>) throws {
    let node = item.node
    func revalidate() throws {
      let read: PageRead = item.role == .searchField ? .searchFields : .buttonsAndLinks
      guard let current = try document(), current.node == page.document, page.url.matchesWebAddress(current.url),
            node.belongs(to: view.process.processIdentifier), node.element(kAXWindowAttribute) == window,
            let role = node.get(Ax.roleAttr), try control(node, role: role, read: read) == item,
            NSWorkspace.shared.frontmostApplication == view.process else { throw AgentError.stale }
    }
    switch action {
    case .typeSearch(let text, _):
      try revalidate()
      guard try searchField(item, contains: "") else { throw AgentError.stale }
      try Task.checkCancellation()
      // One value write on the approved element, never keystrokes or Return.
      let result = AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, text as CFString)
      guard result == .success || result == .cannotComplete else {
        throw AgentError(.verificationFailed, "Brave rejected the search text. Check the field.")
      }
    case .click:
      try view.press(node, in: window, validate: revalidate)
    }
  }
}

private extension AXUIElement {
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
