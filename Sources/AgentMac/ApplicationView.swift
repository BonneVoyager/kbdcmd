import AppKit
import ApplicationServices
import CoreServices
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
  func checkNewEditor(_ editor: AXUIElement, in window: AXUIElement, target: String, text: String?,
                      checkDestination: @escaping @MainActor () throws -> Void) throws -> PreparedStep.Check {
    @MainActor func checkEditor() throws {
      try checkDestination()
      guard editor.belongs(to: process.processIdentifier),
            editor.element(kAXWindowAttribute) == window,
            root.element(kAXFocusedUIElementAttribute) == editor,
            editor.get(Ax.roleAttr) == kAXTextAreaRole,
            editor.get(Ax.subroleAttr) != kAXSecureTextFieldSubrole,
            editor.get(Ax.enabledAttr) == true else { throw AgentError.stale }
    }
    @MainActor func requireBlank() throws {
      try checkEditor()
      guard editor.writableValue, editor.attribute(kAXNumberOfCharactersAttribute) as? Int == 0,
            editor.attribute(kAXValueAttribute) as? String == "" else {
        throw AgentError(.unsupported, "\(app.rawValue) did not expose a blank writable editor. Check the new item.")
      }
    }
    guard let text else {
      try requireBlank()
      return .verified
    }
    return .next(PreparedStep(target: target) {
      try requireBlank()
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
    })
  }

  private func focusedFolder() throws -> (AXUIElement, URL) {
    let original = try window()
    guard let folder = original.url(kAXDocumentAttribute), folder.isFileURL,
          folder.host?.isEmpty != false else {
      throw AgentError(.unsupported, "Select a local folder in a Finder window.")
    }
    return (original, folder)
  }

  func currentFolderName() throws -> String {
    let (original, folder) = try focusedFolder()
    try recheck(original, frontmost: false)
    guard original.url(kAXDocumentAttribute) == folder else { throw AgentError.stale }
    return folder.lastPathComponent
  }

  func folder(includeDownloadDates: Bool) throws -> Folder {
    let (original, folder) = try focusedFolder()
    if includeDownloadDates, folder.standardizedFileURL.path != (try FinderLocation.downloads.url()).standardizedFileURL.path {
      throw AgentError.stale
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
    // Only on a request for recent downloads, ask Spotlight for one date
    // attribute of each visible local child. Never search the index or
    // substitute creation/modification time for an unknown download date.
    var dates: [String: Date] = [:]
    if includeDownloadDates {
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      for name in names.prefix(100) {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { break }
        let url = folder.appendingPathComponent(name, isDirectory: false)
        guard ![".", ".."].contains(name), !name.contains("/"),
              let item = MDItemCreateWithURL(nil, url as CFURL),
              let date = MDItemCopyAttribute(item, kMDItemDownloadedDate) as? Date else { continue }
        dates[name] = date
      }
      try recheck(original, frontmost: false)
      guard original.url(kAXDocumentAttribute) == folder else { throw AgentError.stale }
    }
    return Folder(name: folder.lastPathComponent, items: names, truncated: incomplete, downloadDates: dates) { name in
      try prepareFileSelection(name, in: folder, window: original)
    }
  }

  /// In Finder list view, pin an actual local child and the row that owns
  /// its URL. Only use the selection attribute. AXPress could open the file.
  private func prepareFileSelection(_ name: String, in folder: URL, window: AXUIElement) throws -> PreparedStep {
    try recheck(window, frontmost: false)
    guard window.url(kAXDocumentAttribute) == folder else { throw AgentError.stale }
    func container(of element: AXUIElement) -> (row: AXUIElement, table: AXUIElement)? {
      var ancestor = element
      for _ in 0..<8 {
        guard ancestor != window, ancestor.belongs(to: process.processIdentifier),
              let parent = ancestor.element(kAXParentAttribute) else { break }
        if ancestor.get(Ax.roleAttr) == kAXRowRole {
          guard let tableRole = parent.get(Ax.roleAttr), [kAXTableRole, kAXOutlineRole].contains(tableRole),
                parent.belongs(to: process.processIdentifier), parent.element(kAXWindowAttribute) == window,
                parent.attribute(kAXSubroleAttribute) as? String != "AXSourceList" else { break }
          return (ancestor, parent)
        }
        ancestor = parent
      }
      return nil
    }
    var matches: [(file: AXUIElement, url: URL, row: AXUIElement, table: AXUIElement)] = []
    try scan(window) { element, role, _ in
      guard role != kAXToolbarRole, role != kAXTextFieldRole, role != kAXTextAreaRole,
            element.attribute(kAXSubroleAttribute) as? String != "AXSourceList" else { return false }
      guard let url = element.url(kAXURLAttribute), url.isFileURL, url.host?.isEmpty != false,
            url.lastPathComponent == name,
            url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
            let (row, table) = container(of: element) else { return true }
      if !matches.contains(where: { $0.row == row }) { matches.append((element, url, row, table)) }
      return true
    }
    guard matches.count == 1, let match = matches.first, match.table.writable(kAXSelectedRowsAttribute) else {
      throw AgentError(.unsupported, "Finder must show one selectable row for that file. Try List view.")
    }
    @MainActor func currentSelection(frontmost: Bool = true) throws -> [AXUIElement] {
      try recheck(window, frontmost: frontmost)
      guard window.url(kAXDocumentAttribute) == folder, match.file.url(kAXURLAttribute) == match.url,
            let current = container(of: match.file), current.row == match.row, current.table == match.table,
            let rows = match.table.attribute(kAXSelectedRowsAttribute) as? [AXUIElement] else { throw AgentError.stale }
      return rows
    }
    let original = try currentSelection(frontmost: false)
    return PreparedStep(target: "Finder → " + folder.lastPathComponent, execute: {
      guard try currentSelection() == original else { throw AgentError.stale }
      if original == [match.row] { return }
      guard AXUIElementSetAttributeValue(match.table, kAXSelectedRowsAttribute as CFString, [match.row] as CFArray) == .success
      else { throw AgentError(.verificationFailed, "Finder didn’t accept the selection.") }
    }, check: {
      try currentSelection() == [match.row] ? .verified : .pending
    })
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
