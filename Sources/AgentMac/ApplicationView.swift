import AppKit
import ApplicationServices
import AgentKit
import Core

extension AXUIElement {
  func attribute(_ name: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
    return value
  }

  func element(_ name: String) -> AXUIElement? {
    guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }

  func url(_ name: String) -> URL? {
    let value = attribute(name)
    if let url = value as? URL { return url }
    return (value as? String).flatMap { URL(string: $0) }
  }

  func belongs(to pid: pid_t) -> Bool {
    var owner: pid_t = 0
    return AXUIElementGetPid(self, &owner) == .success && owner == pid
  }

  /// Capture identities only. A partial list cannot establish that an editor
  /// or row is new, so reject scope changes and duplicate elements.
  func uniqueElements(_ name: String, limit: Int, unavailable: String) throws -> Set<AXUIElement> {
    let key = name as CFString
    var count: CFIndex = 0
    guard AXUIElementGetAttributeValueCount(self, key, &count) == .success, (0...limit).contains(count) else {
      throw AgentError(.unsupported, unavailable)
    }
    if count == 0 { return [] }
    var values: CFArray?
    guard AXUIElementCopyAttributeValues(self, key, 0, count + 1, &values) == .success,
          let elements = values as? [AXUIElement], elements.count == count else { throw AgentError.stale }
    let distinct = Set(elements)
    guard distinct.count == count else { throw AgentError.stale }
    return distinct
  }

  var canPress: Bool { canPerform(kAXPressAction) }

  func canPerform(_ action: String) -> Bool {
    var actions: CFArray?
    return get(Ax.enabledAttr) == true && AXUIElementCopyActionNames(self, &actions) == .success
      && (actions as? [String])?.contains(action) == true
  }

  var writableValue: Bool { writable(kAXValueAttribute) }

  func writable(_ attribute: String) -> Bool {
    var writable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(self, attribute as CFString, &writable) == .success
      && writable.boolValue
  }
}

struct MenuMatch {
  let element: AXUIElement
  let path: [String]
  let enabled: Bool

  var description: String {
    path.joined(separator: " → ") + (enabled ? "" : " (disabled)")
  }
}

@MainActor struct ApplicationView {
  let app: AgentApp
  let process: NSRunningApplication
  let root: AXUIElement

  init(_ app: AgentApp) throws {
    guard let process = try app.running(at: app.bundle()) else {
      throw AgentError(.unsupported, "Open \(app.rawValue) before inspecting it.")
    }
    self.app = app
    self.process = process
    root = AXUIElementCreateApplication(process.processIdentifier)
  }

  func window() throws -> AXUIElement {
    guard !process.isTerminated,
          let window = root.element(kAXFocusedWindowAttribute) ?? root.element(kAXMainWindowAttribute),
          window.belongs(to: process.processIdentifier), window.get(Ax.roleAttr) == kAXWindowRole,
          window.get(Ax.modalAttr) != true, window.get(Ax.minimizedAttr) != true,
          window.get(Ax.subroleAttr) != kAXDialogSubrole, window.get(Ax.subroleAttr) != kAXSystemDialogSubrole,
          (window.attribute(kAXChildrenAttribute) as? [AXUIElement])?.contains(where: {
            $0.get(Ax.roleAttr) == kAXSheetRole
          }) == false
    else { throw AgentError(.unsupported, "Choose a regular \(app.rawValue) window without a dialog.") }
    return window
  }

  func recheck(_ original: AXUIElement, frontmost: Bool = true) throws {
    try Task.checkCancellation()
    try MacComputer.requireAccessibility()
    guard !process.isTerminated, try app.running(at: app.bundle()) == process,
          !frontmost || process.isActive, let current = try? window(), CFEqual(original, current)
    else { throw AgentError.stale }
  }

  /// Visit only the requested subtree. A partial search cannot establish a unique action target.
  @discardableResult
  func scan(_ start: AXUIElement, menus: Bool = false, allowPartial: Bool = false, limits: AXTree.Limits? = nil,
            visit: (AXUIElement, String, [String]) throws -> Bool) throws -> Bool {
    var budget = AXTree.Budget(limits: limits ?? .init(
      maxDepth: 24, maxNodes: 1_200, maxChildren: 200, deadline: .now.advanced(by: .seconds(2))))
    var stack: [(AXUIElement, Int, [String])] = [(start, 0, [])]
    var incomplete = false
    while let (element, depth, ancestors) = stack.popLast() {
      try Task.checkCancellation()
      guard budget.canVisitMore else { incomplete = true; break }
      guard budget.visit(element, depth: depth) else { continue }
      guard element.belongs(to: process.processIdentifier), let role = element.get(Ax.roleAttr) else {
        incomplete = true
        continue
      }
      if role == kAXTextFieldRole && element.get(Ax.subroleAttr) == kAXSecureTextFieldSubrole { continue }
      var path = ancestors
      if menus, role == kAXMenuBarItemRole || role == kAXMenuItemRole,
         let title = element.get(Ax.titleAttr), !title.isEmpty {
        path.append(title)
      }
      guard try visit(element, role, path) else { continue }
      for child in budget.children(of: element, depth: depth).reversed() {
        stack.append((child, depth + 1, path))
      }
    }
    incomplete = incomplete || budget.isIncomplete
    if incomplete && !allowPartial {
      throw AgentError(.limitReached, "Accessibility search was incomplete. No control was selected.")
    }
    return incomplete
  }

  func menus(matching name: String) throws -> [MenuMatch] {
    try menus(matchingAny: [name.menuLookupName])
  }

  func menus(matchingAny requested: Set<String>) throws -> [MenuMatch] {
    guard let bar = root.element(kAXMenuBarAttribute) else {
      throw AgentError(.unsupported, "The app did not expose a menu bar.")
    }
    var matches: [MenuMatch] = []
    try scan(bar, menus: true) { element, role, path in
      if role == kAXMenuItemRole, let title = element.get(Ax.titleAttr), requested.contains(title.menuLookupName) {
        matches.append(MenuMatch(element: element, path: path, enabled: element.get(Ax.enabledAttr) == true))
      }
      return true
    }
    return matches
  }

  func menuCommand(_ name: String, key: String) throws -> AXUIElement {
    let matches = try menus(matching: name).filter {
      ($0.element.attribute(kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == key
        && ($0.element.attribute(kAXMenuItemCmdModifiersAttribute) as? Int) == 0
    }
    guard matches.count <= 1 else { throw AgentError(.ambiguousTarget, "More than one menu item matches.") }
    guard let item = matches.first, item.enabled, item.element.canPress else {
      throw AgentError(.unsupported, "The enabled \(name) menu command was unavailable.")
    }
    return item.element
  }

  func press(_ element: AXUIElement, in window: AXUIElement? = nil, validate: () throws -> Void = {}) throws {
    if let window {
      try recheck(window)
    } else {
      // TextEdit can have a File menu with no document windows.
      try MacComputer.requireAccessibility()
      guard process.isActive, try app.running(at: app.bundle()) == process else { throw AgentError.stale }
    }
    guard element.belongs(to: process.processIdentifier), element.canPress else { throw AgentError.stale }
    try validate()
    try Task.checkCancellation()
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    // An app may have processed AXPress even if the reply timed out. Verify without retrying.
    guard result == .success || result == .cannotComplete else {
      throw AgentError(.verificationFailed, "The app rejected the requested action.")
    }
  }

  /// Both document creation paths supply their own check of the new destination.
  /// Revalidate the focused editor before a single write and each readback.
  func fillBlankEditor(_ editor: AXUIElement, in window: AXUIElement, target: String, text: String,
                       checkDestination: @escaping @MainActor () throws -> Void) -> PreparedStep {
    @MainActor func checkEditor() throws {
      try checkDestination()
      guard editor.belongs(to: process.processIdentifier),
            editor.element(kAXWindowAttribute) == window,
            root.element(kAXFocusedUIElementAttribute) == editor,
            editor.get(Ax.roleAttr) == kAXTextAreaRole,
            editor.get(Ax.subroleAttr) != kAXSecureTextFieldSubrole,
            editor.get(Ax.enabledAttr) == true else { throw AgentError.stale }
    }
    return PreparedStep(target: target) {
      try checkEditor()
      guard editor.writableValue, editor.attribute(kAXNumberOfCharactersAttribute) as? Int == 0,
            editor.attribute(kAXValueAttribute) as? String == "" else {
        throw AgentError(.unsupported, "\(app.rawValue) did not expose a blank writable editor. Check the new item.")
      }
      try Task.checkCancellation()
      let result = AXUIElementSetAttributeValue(editor, kAXValueAttribute as CFString, text as CFString)
      guard result == .success || result == .cannotComplete else {
        throw AgentError(.verificationFailed, "\(app.rawValue) rejected the text. Check the new item.")
      }
    } check: {
      try checkEditor()
      guard let size = editor.attribute(kAXNumberOfCharactersAttribute) as? Int,
            size <= text.utf16.count + 1,
            let value = editor.attribute(kAXValueAttribute) as? String else { return .pending }
      return value == text || (app == .notes && value == text + "\n") ? .verified : .pending
    }
  }

  func folder() throws -> Folder {
    let original = try window()
    guard let folder = original.url(kAXDocumentAttribute), folder.isFileURL,
          folder.host?.isEmpty != false else {
      throw AgentError(.unsupported, "Select a local folder in a Finder window.")
    }
    var names: [String] = []
    var seen = Set<URL>()
    let incomplete = try scan(original, allowPartial: true) { element, role, _ in
      guard role != kAXToolbarRole, role != kAXTextFieldRole, role != kAXTextAreaRole else { return false }
      if let url = element.url(kAXURLAttribute), url.isFileURL,
         url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
         seen.insert(url).inserted {
        names.append(url.lastPathComponent)
      }
      return true
    }
    try recheck(original, frontmost: false)
    guard original.url(kAXDocumentAttribute) == folder else { throw AgentError.stale }
    guard !names.isEmpty else {
      throw AgentError(.unsupported, "Finder exposed no verifiable item URLs. Try List view in a nonempty folder.")
    }
    return Folder(name: folder.lastPathComponent, items: names, truncated: incomplete)
  }

  func hasWebAddress(_ url: URL) throws -> Bool {
    guard let current = try? window() else { return false }
    if let address = current.url(kAXDocumentAttribute) {
      try recheck(current)
      return url.matchesSafariNavigation(address)
    }
    var pages: [URL] = []
    try scan(current) { element, role, _ in
      if role == "AXWebArea" {
        if let page = element.url(kAXURLAttribute) { pages.append(page) }
        return false
      }
      return true
    }
    try recheck(current)
    return pages.count == 1 && url.matchesSafariNavigation(pages[0])
  }
}
