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
    do { window = try view.window() }
    catch {
      // Brave can remain running with all windows closed. A minimized window,
      // dialog or failed AX read must not be mistaken for an empty browser.
      var count: CFIndex = 0
      if !view.process.isTerminated,
         AXUIElementGetAttributeValueCount(view.root, kAXWindowsAttribute as CFString, &count) == .success,
         count == 0 { throw EmptyBraveTab() }
      throw error
    }
  }

  /// Descend only as far as the outer web area. Multiple exposed documents
  /// (for example a split view) cannot establish a unique page.
  func document(frontmost: Bool = true) throws -> BrowserDocument<AXUIElement> {
    try view.recheck(window, frontmost: frontmost)
    var found: AXUIElement?
    let limits = AXTree.Limits(maxDepth: 48, maxNodes: 3_000, maxChildren: 500, deadline: .now.advanced(by: .seconds(2)))
    let incomplete = try view.scan(window, allowPartial: true, limits: limits) { element, role, _ in
      switch role {
      case "AXWebArea":
        guard element.attribute(kAXHiddenAttribute) as? Bool != true else { return false }
        guard found == nil else {
          throw AgentError(.ambiguousTarget, "Brave exposes multiple pages. Select a single page first.")
        }
        found = element
        return false
      case kAXWindowRole: return element == window
      // Chromium exposes the tab strip as an AXTabGroup. Walking every
      // tab consumes the document budget without revealing the page.
      case "AXIframe", kAXTabGroupRole, kAXToolbarRole, kAXMenuBarRole, kAXMenuRole, kAXSheetRole, kAXPopoverRole,
           kAXTextFieldRole, kAXButtonRole, kAXStaticTextRole, kAXImageRole, kAXScrollBarRole:
        return false
      default: return true
      }
    }
    let page = try BrowserDocument(scanned: found, incomplete: incomplete, focused: focusedDocument(),
                                   belongsToWindow: belongsToWindow,
                                   address: { $0.url(kAXURLAttribute) ?? $0.url(kAXDocumentAttribute) },
                                   windowAddress: windowAddress)
    try view.recheck(window, frontmost: frontmost)
    return page
  }

  private var windowAddress: URL? { window.url(kAXDocumentAttribute) ?? window.url(kAXURLAttribute) }

  // A page may be reachable from the focused control even when Chromium
  // omits its subtree from AXChildren. Never use focus as the action target.
  private func focusedDocument() -> AXUIElement? {
    guard let focus = view.root.element(kAXFocusedUIElementAttribute) else { return nil }
    return outerDocument(containing: focus)
  }

  private func belongsToWindow(_ element: AXUIElement) -> Bool {
    guard element.belongs(to: view.process.processIdentifier) else { return false }
    if let owner = element.element(kAXWindowAttribute) { return owner == window }
    return outerDocument(containing: element) != nil
  }

  private func outerDocument(containing start: AXUIElement) -> AXUIElement? {
    var document: AXUIElement?
    var node = start
    for _ in 0..<64 {
      if node == window { return document }
      guard !Task.isCancelled, node.belongs(to: view.process.processIdentifier),
            let role = node.get(Ax.roleAttr), node.attribute(kAXHiddenAttribute) as? Bool != true,
            let parent = node.element(kAXParentAttribute) else { return nil }
      switch role {
      case "AXWebArea":
        guard document == nil else { return nil }
        document = node
      case "AXIframe", kAXWindowRole, kAXSheetRole, kAXPopoverRole, kAXToolbarRole,
           kAXTabGroupRole, kAXMenuBarRole, kAXMenuRole: return nil
      default: break
      }
      node = parent
    }
    return nil
  }

  func snapshot(_ read: PageRead, frontmost: Bool) throws -> PageSnapshot<AXUIElement> {
    if !frontmost, windowAddress?.isBlankBravePage == true {
      try view.recheck(window, frontmost: false)
      throw EmptyBraveTab()
    }
    let page: BrowserDocument<AXUIElement>
    do { page = try document(frontmost: frontmost) }
    catch is PageNotReady where frontmost && read != .address { throw AgentError.stale }
    if page.url.isBlankBravePage {
      if frontmost { throw AgentError.stale }
      throw EmptyBraveTab()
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
    let fields = incomplete && read == .searchFields ? try querySearchFields(in: page.node) : nil
    let current = try document(frontmost: frontmost)
    guard current.node == page.node,
          page.url.matchesWebAddress(current.url) else { throw AgentError.stale }
    return try PageSnapshot(document: page.node, url: page.url, controls: controls, truncated: incomplete,
                            fieldQuery: fields)
  }

  /// Chromium can enumerate fields within the web area even when walking
  /// AXChildren failed on unrelated content. Include controls for combo boxes.
  private func querySearchFields(in document: AXUIElement) throws -> [PageControl<AXUIElement>]? {
    let limit = PageSearchField.queryLimit
    let query: [String: Any] = [
      "AXSearchKey": ["AXTextFieldSearchKey", "AXControlSearchKey"],
      "AXResultsLimit": limit + 1
    ]
    var value: CFTypeRef?
    guard AXUIElementCopyParameterizedAttributeValue(document, "AXUIElementsForSearchPredicate" as CFString,
                                                    query as CFDictionary, &value) == .success,
          let items = value as? [AXUIElement], items.count <= limit, Set(items).count == items.count else { return nil }
    var fields = [PageControl<AXUIElement>]()
    for item in items {
      try Task.checkCancellation()
      guard item.belongs(to: view.process.processIdentifier), let role = item.get(Ax.roleAttr) else { return nil }
      guard role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole else { continue }
      guard outerDocument(containing: item) == document, belongsToWindow(item) else { return nil }
      if let field = try control(item, role: role, read: .searchFields) { fields.append(field) }
    }
    return fields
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
    guard let label = field.element(kAXTitleUIElementAttribute), belongsToWindow(label),
          label.get(Ax.roleAttr) == kAXStaticTextRole else { return nil }
    return label.attribute(kAXValueAttribute) as? String
  }

  func canPress(_ item: PageControl<AXUIElement>) -> Bool {
    belongsToWindow(item.node) && item.node.canPress
  }

  func searchField(_ item: PageControl<AXUIElement>, contains text: String) throws -> Bool {
    let node = item.node
    guard item.role == .searchField, belongsToWindow(node), let role = node.get(Ax.roleAttr),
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
      let current = try document()
      guard current.node == page.document, page.url.matchesWebAddress(current.url), belongsToWindow(node),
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
