import Foundation

/// A single synthetic app. Each run gets a fresh copy. No file, Accessibility
/// or network operations are available through this adapter.
@MainActor public final class FixtureComputer: Computer {
  private struct Fixture: Decodable {
    let app: String
    let bundleIdentifier: String?
    let running: Bool?
    let active: Bool?
    let dialog: Bool?
    let findVisible: Bool?
    let controls: [InterfaceSummary.Control]?
    let afterPress: [InterfaceSummary.Control]?
    let page: Page?
    let afterPage: Page?
    let pageReadyAfter: Int?
    let disabledMenus: [String]?
    let menus: [[String]]?
    let folder: String?
    let items: [String]?
    let truncated: Bool?
    let localNotes: Bool?
    let documents: [String]?
    let fault: Fault?

    enum Fault: String, Decodable {
      case permissionDenied, stale, readOnly, noEffect, wrongText, tabChanged, pageChanged, fieldChanged
    }
  }

  private let fixture: Fixture
  public let app: AgentApp
  private var controls: [InterfaceSummary.Control]
  private var running: Bool
  private var active = false
  private var dialog: Bool
  private var findVisible = false
  private var menus: [[String]]
  private var address: URL?
  private var page: Page?
  private var pageReadCount = 0
  public private(set) var enteredSearchText: String?
  private var revision = 0
  private var entries: [String]
  public var notes: [String] { app == .notes ? entries : [] }
  public var documents: [String] { app == .textEdit ? entries : [] }
  public private(set) var actions: [Change] = []

  public init(data: Data) throws {
    let fixture = try JSONDecoder().decode(Fixture.self, from: data)
    self.fixture = fixture
    let target: AgentApp?
    if let id = fixture.bundleIdentifier {
      target = AgentApp.thirdParty(name: fixture.app, identifier: id)
    } else {
      target = AgentApp.builtIns.first { $0.rawValue == fixture.app }
    }
    guard let target else { throw AgentError(.invalidInput, "Use a built-in app or a third-party fixture with a valid bundleIdentifier.") }
    app = target
    controls = fixture.controls ?? []
    page = fixture.page
    running = fixture.running ?? true
    active = running && fixture.active == true
    dialog = fixture.dialog ?? false
    findVisible = fixture.findVisible ?? false
    menus = fixture.menus ?? []
    entries = app == .textEdit ? fixture.documents ?? [] : []
  }

  public func checkTarget(_ app: AgentApp) throws {
    guard self.app != app else { return }
    let hint = switch app {
    case .textEdit, .notes, .finder, .safari, .mail: "Use --fixture \(app.rawValue.lowercased())."
    case .settings: "Use --fixture settings."
    default: "Supply a JSON fixture for \(app.rawValue)."
    }
    throw AgentError(.unsupported, "This fixture simulates \(self.app.rawValue). The request targets \(app.rawValue). \(hint)")
  }

  public func requireAccessibility() throws {
    guard fixture.fault != .permissionDenied else {
      throw AgentError(.permissionDenied, "Accessibility denied by fixture.")
    }
  }

  public func runningApps() throws -> [AgentApp] { running ? [app] : [] }

  public func activity(of app: AgentApp) throws -> AppActivity {
    try checkTarget(app)
    return running ? (active ? .active : .background) : .closed
  }

  public func inspect(_ app: AgentApp, matching title: String?) throws -> InterfaceSummary {
    try require(app, needsWindow: false)
    let state = try activity(of: app)
    if !running { return InterfaceSummary(activity: state, window: .none) }
    var controls = self.controls
    if findVisible { controls.append(.init(role: .searchField, enabled: true, focused: true)) }
    return InterfaceSummary(activity: state, window: dialog ? .dialog : .regular,
                            controls: controls.filter { $0.matches(title) }, truncated: fixture.truncated ?? false)
  }

  private func hasButton(_ title: String) throws -> Bool {
    let matches = controls.filter { $0.role == .button && $0.label == title && $0.enabled == true }
    guard matches.count <= 1 else { throw AgentError(.ambiguousTarget, "Multiple matching buttons.") }
    return matches.count == 1
  }

  private func buttons(named name: String) -> [InterfaceSummary.Control] {
    controls.filter { $0.role == .button && ButtonTarget.matches($0.label, name) }
  }

  private func buttonTarget(_ name: String, in requested: AgentApp) throws -> String {
    try ButtonTarget.validate(name, in: requested)
    try require(requested)
    guard !dialog else { throw AgentError(.unsupported, "Dismiss the dialog first.") }
    guard fixture.truncated != true else { throw AgentError(.limitReached, "Incomplete control search.") }
    let button = try ButtonTarget.unique(buttons(named: name))
    guard button.enabled == true else { throw ButtonTarget.disabled }
    return "\(app.approvalName) → \(button.label ?? name)"
  }

  public func observeControl(_ goal: ControlGoal, includingMenus: Bool) throws -> ObservedControl {
    try require(goal.app)
    guard active else { throw AgentError.stale }
    guard !dialog else { throw AgentError(.unsupported, "Dismiss the dialog first.") }
    guard fixture.truncated != true else { throw AgentError(.limitReached, "Incomplete control search.") }
    let stamp = revision
    let verify: @MainActor () throws -> Void = { [self] in
      guard active, stamp == revision else { throw AgentError.stale }
    }
    switch goal {
    case .find:
      if findVisible { return ObservedControl(visible: true, verifyCurrent: verify) }
      let button = try hasButton("Find") ? prepare(.pressFindButton) : nil
      return try .hiddenFind(button: button, includingMenus: includingMenus, verifyCurrent: verify) {
        try prepare(.showFind)
      }
    case .sidebar(let desired):
      guard includingMenus else { return ObservedControl(visible: nil, verifyCurrent: verify) }
      let visible = try sidebarVisible()
      let menu = try visible == desired ? nil : prepare(.setSidebar(desired))
      return ObservedControl(visible: visible, menu: menu, verifyCurrent: verify)
    }
  }

  private func sidebarVisible() throws -> Bool {
    let matches = menus.filter { $0 == ["View", "Show Sidebar"] || $0 == ["View", "Hide Sidebar"] }
    guard matches.count < 2 else { throw AgentError(.ambiguousTarget, "Multiple sidebar commands.") }
    guard let command = matches.first?.last, fixture.disabledMenus?.contains(command) != true else {
      throw AgentError(.unsupported, "The sidebar command is unavailable.")
    }
    return command == "Hide Sidebar"
  }

  public func menuPaths(in app: AgentApp, matching title: String) throws -> [String] {
    try require(app)
    return menus.filter {
      $0.last?.menuLookupName == title.menuLookupName
    }.map { path in
      let disabled = fixture.disabledMenus?.contains(path.last ?? "") == true
      return path.joined(separator: " → ") + (disabled ? " (disabled)" : "")
    }
  }

  public func currentFolder() throws -> Folder {
    try require(.finder)
    guard let name = fixture.folder, let items = fixture.items else {
      throw AgentError(.unsupported, "No folder is selected in the fixture.")
    }
    return Folder(name: name, items: items, truncated: fixture.truncated ?? false)
  }

  public func prepare(_ change: Change) throws -> PreparedStep {
    let expectedRevision = revision
    let app = self.app
    var source: UIFact?
    var target = fixture.folder.map { "\(app.approvalName) → \($0)" } ?? app.approvalName
    switch change {
    case .activate(let requested):
      try checkTarget(requested)
    case .web(let requested, let action):
      try require(requested)
      return try preparePageAction(action, in: requested)
    case .pressButton(let requested, let name):
      target = try buttonTarget(name, in: requested)
    case .pressFindButton:
      try require(.textEdit)
      guard !findVisible, try hasButton("Find") else { throw AgentError.stale }
    case .setSidebar(let visible):
      try require(.finder)
      guard try sidebarVisible() != visible else { throw AgentError.stale }
    case .showFind, .newTextDocument:
      if case .newTextDocument = change {
        try require(.textEdit)
        if dialog {
          guard try hasButton("New Document") else { throw AgentError(.unsupported, "Dismiss the dialog first.") }
          source = .newDocumentButton
          break
        }
        source = .newDocumentMenu
      }
      let name = change == .showFind ? "Find" : "New"
      let matches = try menuPaths(in: .textEdit, matching: name)
      guard !matches.isEmpty, fixture.disabledMenus?.contains(name) != true else {
        throw AgentError(.unsupported, "No enabled \(name) command.")
      }
      guard matches.count == 1 else { throw AgentError(.ambiguousTarget, "Multiple \(name) commands.") }
    case .navigate(let url, let browser):
      try Command.openWebsite(url, browser: browser).validate()
      try require(browser, needsWindow: false)
    case .newNote:
      try require(.notes)
      guard !dialog, fixture.localNotes == true, fixture.folder != nil else {
        throw AgentError(.unsupported, "No verified local folder.")
      }
      if fixture.menus != nil {
        let matches = try menuPaths(in: .notes, matching: "New Note")
        guard matches.count == 1, fixture.disabledMenus?.contains("New Note") != true else {
          throw AgentError(.unsupported, "A unique New Note command is required.")
        }
      }
    }

    let oldCount = entries.count
    return PreparedStep(target: target, source: source) { [self] in
      guard revision == expectedRevision, fixture.fault != .stale || change == .activate(app)
      else { throw AgentError.stale }
      if case .pressButton = change, !active { throw AgentError.stale }
      actions.append(change)
      switch change {
      case .pressButton:
        if let after = fixture.afterPress, fixture.fault != .noEffect { controls = after }
      case .activate:
        running = true
        active = true
      case .showFind, .pressFindButton:
        guard active else { throw AgentError.stale }
        findVisible = fixture.fault != .noEffect
      case .setSidebar(let visible):
        guard active, let index = menus.firstIndex(of: ["View", visible ? "Show Sidebar" : "Hide Sidebar"])
        else { throw AgentError.stale }
        if fixture.fault != .noEffect { menus[index][1] = visible ? "Hide Sidebar" : "Show Sidebar" }
      case .web: throw AgentError.stale
      case .navigate(let url, _):
        if fixture.fault != .noEffect { address = url }
      case .newNote, .newTextDocument:
        guard active else { throw AgentError.stale }
        if fixture.fault != .noEffect {
          dialog = false
          entries.append("")
        }
      }
      if change != .activate(app) { revision += 1 }
    } check: { [self] in
      switch change {
      case .pressButton(_, let name):
        guard revision == expectedRevision + 1, active else { throw AgentError.stale }
        let matches = buttons(named: name)
        return matches.isEmpty || (matches.count == 1 && matches[0].enabled == false) ? .verified : .pending
      case .activate: return active && running ? .verified : .pending
      case .showFind, .pressFindButton: return findVisible ? .verified : .pending
      case .setSidebar(let visible): return try sidebarVisible() == visible ? .verified : .pending
      case .web: throw AgentError.stale
      case .navigate(let url, _): return address == url ? .verified : .pending
      case .newNote(let text), .newTextDocument(let text):
        guard entries.count == oldCount + 1 else { return .pending }
        let editorRevision = revision
        return .next(PreparedStep(target: target) { [self] in
          guard active, editorRevision == revision, entries.last == "" else { throw AgentError.stale }
          guard fixture.fault != .readOnly else { throw AgentError(.unsupported, "Read-only editor.") }
          entries[oldCount] = fixture.fault == .wrongText ? String(text.dropLast()) : text
          revision += 1
        } check: { [self] in
          entries.count == oldCount + 1 && entries[oldCount] == text ? .verified : .pending
        })
      }
    }
  }

  public func waitForChange() async throws {
    try Task.checkCancellation()
    if pageReadCount > 0, pageReadCount <= fixture.pageReadyAfter ?? 0 { return }
    throw AgentError(.verificationFailed, "The simulated app did not confirm the change.")
  }

  private func require(_ app: AgentApp, needsWindow: Bool = true) throws {
    try checkTarget(app)
    guard !needsWindow || running else {
      throw AgentError(.unsupported, "The requested app is unavailable in this fixture.")
    }
    try requireAccessibility()
  }
}

extension FixtureComputer: PageSurface {
  private struct Page: Decodable {
    let url: URL
    let truncated: Bool?
    var controls: [Control]

    struct Control: Decodable {
      let role: String
      let label: String?
      let placeholder: String?
      let enabled: Bool?
      let writable: Bool?
      let pressable: Bool?
      let url: URL?
      let expanded: Bool?
      let selected: Bool?
      let afterPage: Page?
      var value: String?
    }
  }

  public func inspectPage(_ app: AgentApp, matching title: String?) throws -> PageSummary {
    try require(app)
    return try snapshot(.overview, frontmost: false).summary(matching: title)
  }

  package func snapshot(_ read: PageRead, frontmost: Bool) throws -> PageSnapshot<Int> {
    try require(app)
    guard app.isBrave, !dialog, let page else { throw AgentError(.unsupported, "Select a page in Brave.") }
    guard !frontmost || active else { throw AgentError.stale }
    pageReadCount += 1
    if !frontmost, pageReadCount <= fixture.pageReadyAfter ?? 0 { throw PageNotReady() }
    let fault = frontmost ? fixture.fault : nil
    let url = fault == .pageChanged ? page.url.appendingPathComponent("changed") : page.url
    let controls = page.controls.enumerated().compactMap { index, item -> PageControl<Int>? in
      let role: PageRole
      let label: String
      switch item.role {
      case "searchField", "textField", "textArea", "comboBox", "secureTextField":
        guard read.includes(input: true),
              let name = PageSearchField.name(explicitSearch: item.role == "searchField",
                                               secure: item.role == "secureTextField",
                                               label: item.label, placeholder: item.placeholder) else { return nil }
        role = .searchField
        label = name
      default:
        guard read.includes(input: false), let kind = PageRole(rawValue: item.role), let name = item.label else { return nil }
        role = kind
        label = name
      }
      return PageControl(fault == .stale ? index + page.controls.count : index, role: role, label: label,
                         enabled: item.enabled, destination: role == .link ? item.url : nil,
                         expanded: item.expanded, selected: item.selected)
    }
    if frontmost, fault == .fieldChanged, let field = controls.first(where: { $0.role == .searchField }) {
      self.page?.controls[field.node].value = "Concurrent edit"
    }
    return try PageSnapshot(document: fault == .tabChanged ? -2 : -1, url: url, controls: controls,
                            truncated: page.truncated ?? false)
  }

  package func canPress(_ control: PageControl<Int>) -> Bool {
    guard let page, page.controls.indices.contains(control.node) else { return false }
    return page.controls[control.node].pressable != false
  }

  package func searchField(_ control: PageControl<Int>, contains text: String) throws -> Bool {
    guard let page, page.controls.indices.contains(control.node), control.role == .searchField,
          page.controls[control.node].writable == true, fixture.fault != .readOnly,
          let value = page.controls[control.node].value else { return false }
    return value.utf8.elementsEqual(text.utf8)
  }

  package func apply(_ action: PageAction, to control: PageControl<Int>, on snapshot: PageSnapshot<Int>) throws {
    try require(app)
    guard active, page?.controls.indices.contains(control.node) == true else { throw AgentError.stale }
    actions.append(.web(app, action))
    revision += 1
    guard fixture.fault != .noEffect else { return }
    switch action {
    case .typeSearch(let text, _):
      enteredSearchText = fixture.fault == .wrongText ? String(text.dropLast()) : text
      page?.controls[control.node].value = enteredSearchText
    case .click:
      if let after = page?.controls[control.node].afterPage ?? fixture.afterPage { page = after }
    }
  }
}
