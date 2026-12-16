import CoreGraphics
import Foundation

/// A single synthetic app. Each run gets a fresh copy. No file, Accessibility
/// or network operations are available through this adapter.
@MainActor public final class FixtureComputer: Computer {
  private struct Control: Decodable {
    let role: InterfaceSummary.Control.Role
    let label: String?
    let enabled: Bool?
    let focused: Bool?
    let writable: Bool?
    var selection: String?
    let confirmable: Bool?
    let searchButton: Int?
    let pressable: Bool?
    var selected: Bool?
    var position: Double?
    let options: [Control]?
    let reveals: [Control]?
    let appearsAfter: Int?
    var value: String?

    var summary: InterfaceSummary.Control {
      .init(role: role, label: label, enabled: enabled, focused: focused ?? false, selected: selected)
    }
  }

  private struct Fixture: Decodable {
    let app: String
    let bundleIdentifier: String?
    let running: Bool?
    let active: Bool?
    let dialog: Bool?
    let findVisible: Bool?
    let displays: Int?
    let minimizedWindows: Int?
    let controls: [Control]?
    let afterPress: [Control]?
    let controlsReadyAfter: Int?
    let windowReadyAfter: Int?
    let incompleteScans: Int?
    let telegram: [TelegramElement]?
    let telegramResults: [TelegramElement]?
    let telegramMenu: [TelegramElement]?
    let page: Page?
    let afterPage: Page?
    let pageAccess: PageAccess?
    let pageReadyAfter: Int?
    let disabledMenus: [String]?
    let menus: [[String]]?
    let tabs: Int?
    let folder: String?
    let items: [String]?
    let downloadDates: [String: TimeInterval]?
    let truncated: Bool?
    let localNotes: Bool?
    let documents: [String]?
    let notes: [String]?
    let output: SoundOutput?
    let fault: Fault?

    enum Fault: String, Decodable {
      case permissionDenied, stale, readOnly, noEffect, wrongText, tabChanged, pageChanged, fieldChanged
      case confirmationUncertain
    }
  }

  private var telegramRows: [TelegramElement]?
  private let fixture: Fixture
  public let app: AgentApp
  package var simulatedOutput: SoundOutput?
  public var deviceControls: (any DeviceControls)? { simulatedOutput == nil ? nil : self }
  private var controls: [Control]
  private var running: Bool
  var active = false
  private var dialog: Bool
  private var minimizedWindows: Int
  private var fullScreen = false
  private var tabCount: Int?
  private var findVisible = false
  private var menus: [[String]]
  private var address: URL?
  private var page: Page?
  private var documentID = 0
  public private(set) var windowFrame = CGRect(x: 100, y: 120, width: 800, height: 600)
  private var pageReadCount = 0
  private var observingPage = false
  private var observingWindow = false
  public private(set) var enteredSearchText: String?
  package private(set) var enteredFieldText: String?
  public private(set) var controlActions: [UIAction] = []
  private var revision = 0
  private var entries: [String]
  public var notes: [String] { app == .notes ? entries : [] }
  public var documents: [String] { app == .textEdit ? entries : [] }
  public private(set) var actions: [Change] = []
  var didPerform: ((FixtureComputer, Change) -> Void)?
  var didUseControl: ((UIAction) -> Void)?

  private func recordControl(_ action: UIAction) {
    controlActions.append(action)
    didUseControl?(action)
    revision += 1
  }

  private func record(_ change: Change) {
    observingPage = false
    observingWindow = false
    actions.append(change)
    didPerform?(self, change)
  }

  public init(data: Data, initiallyActive: Bool? = nil) throws {
    let fixture = try JSONDecoder().decode(Fixture.self, from: data)
    self.fixture = fixture
    telegramRows = fixture.telegram
    tabCount = fixture.tabs
    simulatedOutput = fixture.output
    minimizedWindows = min(max(fixture.minimizedWindows ?? 0, 0), 100)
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
    active = running && (initiallyActive ?? fixture.active) == true
    dialog = fixture.dialog ?? false
    findVisible = fixture.findVisible ?? false
    menus = fixture.menus ?? []
    entries = app == .textEdit ? fixture.documents ?? [] : (app == .notes ? fixture.notes ?? [] : [])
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

  public var apps: [AgentApp] { [app] }
  public func runningApps() throws -> [AgentApp] { running ? [app] : [] }

  public func activity(of app: AgentApp) throws -> AppActivity {
    try checkTarget(app)
    return running ? (active ? .active : .background) : .closed
  }

  public func telegram(in app: AgentApp, for request: TelegramRequest) throws -> TelegramScreen {
    try verifySpokenTarget(app)
    guard app.isTelegram, !dialog, let elements = telegramRows else { throw AgentError.stale }
    let stamp = revision
    return TelegramScreen(elements) { [self] index, action in
      PreparedStep(target: "Telegram · " + elements[index].label, execute: { [self] in
        guard active, !dialog, stamp == revision, fixture.fault != .stale else { throw AgentError.stale }
        switch action {
        case .send(let text, let editor):
          guard fixture.fault != .fieldChanged, telegramRows?[editor].value == text else { throw AgentError.stale }
          recordControl(.pressButton)
          telegramRows?[editor].value = ""
          telegramRows?.append(TelegramElement(.message, "Your message", value: text))
        case .searchButton(let count):
          recordControl(.pressButton)
          if let count, let counter = elements.firstIndex(where: { $0.kind == .resultCount }) {
            var item = TelegramElement(.resultCount, count)
            item.frame = elements[counter].frame
            telegramRows?[counter] = item
          } else {
            telegramRows = elements.filter { ![.resultCount, .chatSearch].contains($0.kind) }
          }
        case .revealSearch(let inChat):
          recordControl(.showFind)
          telegramRows?[index] = TelegramElement(inChat ? .chatSearch : .search, "Search", value: "")
        case .write(let text):
          guard fixture.fault != .readOnly, fixture.fault != .fieldChanged else { throw AgentError.stale }
          if elements[index].kind == .composer {
            recordControl(.typeText)
            enteredFieldText = text
          } else {
            recordControl(.typeSearch)
            enteredSearchText = text
          }
          telegramRows?[index].value = text
          if elements[index].kind == .search, let results = fixture.telegramResults {
            telegramRows = (telegramRows ?? []).filter { $0.kind != .chat } + results
          }
        case .dismissMenu:
          recordControl(.dismissMenu)
          telegramRows = elements.filter { $0.kind != .menuItem }
        case .showMenu:
          recordControl(.expand)
          if let menu = fixture.telegramMenu { telegramRows = elements + menu }
        case .scroll:
          recordControl(.scroll)
        case .toggle(let on):
          recordControl(.toggle)
          telegramRows?[index].value = on ? "on" : "off"
        case .press:
          recordControl(elements[index].kind == .menuItem ? .invokeMenu : .pressButton)
          if elements[index].kind == .menuItem {
            telegramRows = elements.filter { $0.kind != .menuItem }
          } else {
            telegramRows?[index].enabled = false
          }
        case .openChat(let name):
          recordControl(.select)
          telegramRows = elements.filter { $0.kind != .title } + [TelegramElement(.title, name)]
        }
      }, check: { [self] in
        guard active, stamp + 1 == revision else { throw AgentError.stale }
        guard fixture.fault != .noEffect else { throw AgentError(.verificationFailed, "No change in Telegram.") }
        return .verified
      })
    }
  }

  public func selection(in app: AgentApp, forEditing: Bool) throws -> EditableSelection {
    try verifySpokenTarget(app)
    let fields = controls.indices.filter { controls[$0].focused == true }
    guard !dialog, fields.count == 1, let index = fields.first,
          [.editor, .textField].contains(controls[index].role),
          controls[index].enabled == true,
          !forEditing || (controls[index].writable == true && fixture.fault != .readOnly),
          !NativeGoal.isSensitive(controls[index].label ?? ""),
          let selected = controls[index].selection else { throw EditableSelection.unavailable }
    return try EditableSelection(text: selected) { [self] replacement in
      guard forEditing else { throw EditableSelection.unavailable }
      return PreparedStep(target: app.approvalName, execute: { [self] in
        try verifySpokenTarget(app)
        guard fixture.fault != .fieldChanged, controls.indices.contains(index),
              controls[index].selection == selected else { throw AgentError.stale }
        recordControl(.editSelection)
        if fixture.fault != .noEffect {
          enteredFieldText = fixture.fault == .wrongText ? "" : replacement
          controls[index].selection = nil
        }
      }, check: { [self] in
        guard enteredFieldText == replacement else { throw AgentError(.verificationFailed, "The selected text did not change as expected.") }
        return .verified
      })
    }
  }

  public func inspect(_ app: AgentApp, matching title: String?, forVoice: Bool) throws -> InterfaceSummary {
    try require(app, needsWindow: false)
    let state = try activity(of: app)
    if !running { return InterfaceSummary(activity: state, window: .none) }
    var controls = self.controls.map { control in
      if forVoice, control.role == .button, control.pressable == false {
        return InterfaceSummary.Control(role: .button, label: control.label, enabled: false)
      }
      return control.summary
    }
    if findVisible { controls.append(.init(role: .searchField, enabled: true, focused: true)) }
    return InterfaceSummary(activity: state, window: dialog ? .dialog : .regular,
                            controls: controls.filter { $0.matches(title) }, truncated: fixture.truncated ?? false,
                            forVoice: forVoice)
  }

  private func hasButton(_ title: String) throws -> Bool {
    let matches = controls.filter { $0.role == .button && $0.label == title && $0.enabled == true }
    guard matches.count <= 1 else { throw AgentError(.ambiguousTarget, "Multiple matching buttons.") }
    return matches.count == 1
  }

  private func buttons(named name: String) -> [Control] {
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

  public func listMenus(in app: AgentApp, section: String?) throws -> [String] {
    try require(app)
    var seen = Set<String>()
    return menus.compactMap { path in
      guard let first = path.first else { return nil }
      guard let section else { return seen.insert(first).inserted ? first : nil }
      guard ButtonTarget.matches(first, section) else { return nil }
      let disabled = fixture.disabledMenus?.contains(path.last ?? "") == true
      return path.joined(separator: " → ") + (disabled ? " (disabled)" : "")
    }
  }

  private var openedFolder: FinderLocation?

  public func currentFolder(includeDownloadDates: Bool = false) throws -> Folder {
    try require(.finder)
    if let openedFolder, openedFolder.rawValue != fixture.folder {
      return Folder(name: openedFolder.rawValue, items: [])
    }
    guard let name = fixture.folder, let items = fixture.items else {
      throw AgentError(.unsupported, "No folder is selected in the fixture.")
    }
    let dates = includeDownloadDates ? fixture.downloadDates?.mapValues(Date.init(timeIntervalSince1970:)) : nil
    return Folder(name: name, items: items, truncated: fixture.truncated ?? false, downloadDates: dates ?? [:]) { [self] item in
      guard items.contains(item) else { throw AgentError.stale }
      return PreparedStep(target: name, execute: { [self] in
        guard active && fixture.fault != .stale else { throw AgentError.stale }
        recordControl(.select)
      }, check: { [self] in
        fixture.fault == .noEffect ? .pending : .verified
      })
    }
  }

  public func prepare(_ change: Change) throws -> PreparedStep {
    let expectedRevision = revision
    let app = self.app
    var source: UIFact?
    let originalFrame = windowFrame
    let originalTabs = tabCount
    let originalMinimizedCount = minimizedWindows
    var proposedFrame: CGRect?
    var target = fixture.folder.map { "\(app.approvalName) → \($0)" } ?? app.approvalName
    switch change {
    case .openFolder(let folder):
      try checkTarget(.finder)
      guard !dialog else { throw AgentError.stale }
      target = "Finder → " + folder.rawValue
    case .newBrowserTab(let requested):
      try require(requested)
      guard active, !dialog, let originalTabs, (1...200).contains(originalTabs),
            fixture.menus?.filter({ $0 == ["File", "New Tab"] }).count == 1 else {
        throw AgentError(.unsupported, "Cannot verify the browser tabs and New Tab command.")
      }
    case .setFullScreen(let requested, _):
      try require(requested)
      guard !dialog, fixture.fault != .readOnly else { throw AgentError(.unsupported, "Choose a regular window.") }
    case .setMinimized(let requested, let minimized):
      try require(requested)
      guard !dialog, fixture.fault != .readOnly else { throw AgentError(.unsupported, "Choose a regular window.") }
      if !minimized {
        guard minimizedWindows > 0 else { throw AgentError(.unsupported, "No minimized window found.") }
        guard minimizedWindows == 1 else { throw AgentError(.ambiguousTarget, "More than one window is minimized.") }
      }
    case .arrangeWindow(let requested, let layout, let main):
      try require(requested)
      let screens = (0..<min(max(1, fixture.displays ?? 1), 8)).map { CGRect(x: $0 * 1440, y: 24, width: 1440, height: 840) }
      proposedFrame = try layout.frame(in: screens, current: originalFrame, mainDisplay: main)
      guard !dialog, fixture.fault != .readOnly else {
        throw AgentError(.unsupported, "Choose a movable window without a dialog.")
      }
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
      switch change {
      case .pressButton:
        if let after = fixture.afterPress, fixture.fault != .noEffect { controls = after }
      case .newBrowserTab:
        if fixture.fault != .noEffect, let originalTabs {
          tabCount = originalTabs + 1
          page = nil
        }
      case .setFullScreen(_, let enabled):
        if fixture.fault != .noEffect { fullScreen = enabled }
      case .setMinimized(_, let minimized):
        if fixture.fault != .noEffect { minimizedWindows += minimized ? 1 : -1 }
      case .arrangeWindow:
        if fixture.fault != .noEffect, let proposedFrame { windowFrame = proposedFrame }
      case .openFolder(let location):
        if fixture.fault != .noEffect {
          openedFolder = location
          running = true
          active = true
        }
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
        if fixture.fault != .noEffect {
          address = url
          running = true
          active = true
          documentID += 1
          // A different address must never inherit the old page's controls.
          page = [page, fixture.afterPage, fixture.page].compactMap { $0 }.first { url.matchesWebAddress($0.url) }
            ?? fixture.afterPage
        }
      case .newNote, .newTextDocument:
        guard active else { throw AgentError.stale }
        if fixture.fault != .noEffect {
          dialog = false
          entries.append("")
        }
      }
      record(change)
      if change != .activate(app) { revision += 1 }
    } check: { [self] in
      switch change {
      case .pressButton(_, let name):
        guard revision == expectedRevision + 1, active else { throw AgentError.stale }
        let matches = buttons(named: name)
        return matches.isEmpty || (matches.count == 1 && matches[0].enabled == false) ? .verified : .pending
      case .newBrowserTab:
        guard let originalTabs, tabCount == originalTabs + 1 else { return .pending }
        return .verified
      case .setFullScreen(_, let enabled):
        return fullScreen == enabled ? .verified : .pending
      case .setMinimized(_, let minimized):
        return minimizedWindows == originalMinimizedCount + (minimized ? 1 : -1) ? .verified : .pending
      case .arrangeWindow:
        return windowFrame == proposedFrame ? .verified : .pending
      case .openFolder(let location): return active && openedFolder == location ? .verified : .pending
      case .activate: return active && running ? .verified : .pending
      case .showFind, .pressFindButton: return findVisible ? .verified : .pending
      case .setSidebar(let visible): return try sidebarVisible() == visible ? .verified : .pending
      case .web: throw AgentError.stale
      case .navigate(let url, let browser):
        guard address == url else { return .pending }
        guard browser.isBrave else {
          return url.matchesSafariNavigation(fixture.afterPage?.url ?? url) ? .verified : .pending
        }
        guard let page else { return .navigation(.documentMissing) }
        do { return try document(on: page).verification(of: url) }
        catch let loading as PageNotReady { return .navigation(loading.observation) }
      case .newNote(nil), .newTextDocument(nil):
        guard active, entries.count == oldCount + 1, entries.last == "", fixture.fault != .readOnly else { return .pending }
        return .verified
      case .newNote(let text?), .newTextDocument(let text?):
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
    // Discovery has its own bounded retries. A missing field is not a failed write.
    if observingPage || observingWindow || telegramRows != nil { return }
    if fixture.pageAccess != nil, case .navigate = actions.last {
      try await Task.sleep(for: .milliseconds(5))
      return
    }
    throw AgentError(.verificationFailed, "The simulated app did not confirm the change.")
  }

  private func require(_ app: AgentApp, needsWindow: Bool = true) throws {
    try checkTarget(app)
    guard !needsWindow || running else {
      throw AgentError(.unsupported, "The requested app is unavailable in this fixture.")
    }
    try requireAccessibility()
  }

  public func controls(in app: AgentApp, for goal: NativeGoal) throws -> ControlSession {
    try goal.validate(in: app)
    try require(app)
    var attempts = 0
    return ControlSession(goal: goal) { [self] () -> Window? in
      observingWindow = true
      attempts += 1
      return attempts > (fixture.windowReadyAfter ?? 0) ? Window(owner: self) : nil
    }
  }

  private final class Window: ControlSurface {
    let owner: FixtureComputer
    private var revision: Int
    private var reads = 0
    private var openedPicker: Int?
    init(owner: FixtureComputer) {
      self.owner = owner
      revision = owner.revision
    }

    var target: String { owner.app.approvalName }

    private func searchTrigger(_ field: Control) -> NativeElement<Int>.SearchTrigger? {
      guard field.role == .searchField else { return nil }
      if field.confirmable != false { return .confirm }
      guard let index = field.searchButton, owner.controls.indices.contains(index) else { return nil }
      let button = owner.controls[index]
      guard button.role == .button, button.enabled == true, button.pressable != false,
            let label = button.label, NativeGoal.searchNames.contains(label.menuLookupName) else { return nil }
      return .button(index)
    }

    func elements(frontmost: Bool) throws -> [NativeElement<Int>] {
      try owner.require(owner.app)
      guard revision == owner.revision else { throw AgentError.stale }
      guard !owner.dialog else { throw AgentError(.unsupported, "Dismiss the dialog first.") }
      if frontmost, !owner.active || owner.fixture.fault == .stale { throw AgentError.stale }
      reads += 1
      owner.observingWindow = !frontmost
      guard owner.fixture.truncated != true, reads > (owner.fixture.incompleteScans ?? 0) else {
        throw AgentError(.limitReached, "Incomplete control search.")
      }
      if reads <= owner.fixture.controlsReadyAfter ?? 0 { return [] }
      return owner.controls.enumerated().compactMap { index, control in
        guard control.role != .secureTextField, reads > (control.appearsAfter ?? 0) else { return nil }
        return NativeElement(index, role: control.role, label: control.label ?? (control.role == .searchField ? "Search" : ""),
                             enabled: control.enabled == true, writable: control.writable == true && owner.fixture.fault != .readOnly,
                             searchTrigger: searchTrigger(control),
                             pressable: control.pressable != false, selected: control.selected, position: control.position)
      }
    }

    func menus(matching names: Set<String>) throws -> [NativeElement<Int>] {
      owner.menus.enumerated().compactMap { index, path in
        guard let label = path.last, names.contains(label.menuLookupName) else { return nil }
        return NativeElement(-index - 1, role: .menuButton, label: label,
                             enabled: owner.fixture.disabledMenus?.contains(label) != true,
                             pressable: true, menuPath: path)
      }
    }

    func text(of element: NativeElement<Int>, limit: Int) throws -> String {
      guard owner.controls.indices.contains(element.node), let text = owner.controls[element.node].value else {
        throw AgentError(.unsupported, "The field value is unavailable.")
      }
      guard text.utf16.count <= limit else { throw AgentError.fieldExceedsLimit(limit) }
      if owner.active, owner.fixture.fault == .fieldChanged { throw AgentError.stale }
      return text
    }

    func fill(_ element: NativeElement<Int>, with value: String) throws {
      guard owner.active, owner.controls[element.node].value == "" else { throw AgentError.stale }
      owner.recordControl(element.role == .searchField ? .typeSearch : .typeText)
      revision = owner.revision
      guard owner.fixture.fault != .noEffect else { return }
      let actual = owner.fixture.fault == .wrongText ? String(value.dropLast()) : value
      owner.controls[element.node].value = actual
      if element.role == .searchField { owner.enteredSearchText = actual }
      else { owner.enteredFieldText = actual }
    }

    func submitSearch(_ field: NativeElement<Int>, query: String) throws {
      guard owner.active, let trigger = field.searchTrigger, searchTrigger(owner.controls[field.node]) == trigger,
            owner.controls[field.node].value?.utf8.elementsEqual(query.utf8) == true else { throw AgentError.stale }
      owner.recordControl(.submitSearch)
      revision = owner.revision
      if owner.fixture.fault == .confirmationUncertain { throw AgentError.searchUnconfirmed }
    }

    func press(_ element: NativeElement<Int>) throws {
      guard owner.active, element.enabled, element.role == .row ? element.writable : element.pressable else {
        throw AgentError.stale
      }
      let action: UIAction = switch element.role {
      case .menuButton where element.menuPath.isEmpty: .openPicker
      case .toggle: .toggle
      case .disclosure: .expand
      case .radioButton, .row: .select
      default: element.menuPath.isEmpty ? .pressButton : .invokeMenu
      }
      owner.recordControl(action)
      revision = owner.revision
      guard owner.fixture.fault != .noEffect else { return }
      if action == .openPicker {
        openedPicker = element.node
      } else if action == .expand {
        owner.controls[element.node].selected = true
        let revealed = owner.controls[element.node].reveals ?? []
        owner.controls.append(contentsOf: revealed)
      } else if let after = owner.fixture.afterPress {
        owner.controls = after
      } else if action == .toggle || action == .select {
        owner.controls[element.node].selected?.toggle()
      }
    }

    func scroll(_ element: NativeElement<Int>, to position: Double, byPage: Bool) throws {
      guard owner.active, element.writable, element.role == .scrollBar else { throw AgentError.stale }
      owner.recordControl(.scroll)
      revision = owner.revision
      if owner.fixture.fault != .noEffect { owner.controls[element.node].position = position }
    }

    func selection(of picker: NativeElement<Int>) throws -> String {
      guard let current = owner.controls[picker.node].value else {
        throw AgentError(.unsupported, "The picker has no readable selection.")
      }
      return current
    }

    func options(of picker: NativeElement<Int>) throws -> [NativeElement<Int>]? {
      guard openedPicker == picker.node else { return nil }
      return owner.controls[picker.node].options?.enumerated().map { index, item in
        .init(index, role: .menuButton, label: item.label ?? "", enabled: item.enabled == true, pressable: item.pressable != false)
      }
    }

    func choose(_ option: NativeElement<Int>, in picker: NativeElement<Int>) throws {
      guard owner.active, try options(of: picker)?.contains(option) == true else { throw AgentError.stale }
      owner.recordControl(.select)
      revision = owner.revision
      openedPicker = nil
      owner.controls[picker.node].value = option.label
    }
  }
}

extension FixtureComputer: PageSurface {
  private struct PageAccess: Decodable {
    enum Tree: String, Decodable { case complete, missing, incomplete }
    let tree: Tree?
    let focused: Bool?
    let sameWindow: Bool?
    let hasAddress: Bool?
    let windowAddress: URL?
    let fieldQuery: [Int]?
    let incompleteReads: Int?
  }

  private func document(on page: Page) throws -> BrowserDocument<Int> {
    let access = fixture.pageAccess
    return try BrowserDocument(scanned: access?.tree == .missing ? nil : documentID,
                               incomplete: access?.tree == .incomplete,
                               focused: access?.focused == true ? documentID : nil,
                               belongsToWindow: { _ in access?.sameWindow != false },
                               address: { _ in access?.hasAddress == false ? nil : page.url },
                               windowAddress: access?.windowAddress)
  }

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

  public func inspectPage(_ app: AgentApp, matching title: String?, read: PageRead) throws -> PageSummary {
    try require(app)
    return try initialSnapshot(read).summary(matching: title)
  }

  package func snapshot(_ read: PageRead, frontmost: Bool) throws -> PageSnapshot<Int> {
    try require(app)
    guard app.isBrave, !dialog else { throw AgentError(.unsupported, "Select a page in Brave.") }
    guard !frontmost || active else { throw AgentError.stale }
    observingPage = !frontmost
    pageReadCount += 1
    if !frontmost, pageReadCount <= fixture.pageReadyAfter ?? 0 { throw PageNotReady() }
    guard let page, !page.url.isBlankBravePage else {
      if frontmost { throw AgentError.stale }
      throw EmptyBraveTab()
    }
    let document = try document(on: page)
    let fault = frontmost ? fixture.fault : nil
    let url = fault == .pageChanged ? document.url.appendingPathComponent("changed") : document.url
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
    let query = read == .searchFields ? fixture.pageAccess?.fieldQuery : nil
    let fields = query?.compactMap { index in controls.first { $0.node == index } }
    let incomplete = page.truncated == true || pageReadCount <= fixture.pageAccess?.incompleteReads ?? 0
    return try PageSnapshot(document: fault == .tabChanged ? -1 : document.node, url: url, controls: controls,
                            truncated: incomplete, fieldQuery: fields?.count == query?.count ? fields : nil)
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
    record(.web(app, action))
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

extension FixtureComputer: DeviceControls {
  public func report(_ question: DeviceRequest) throws -> String {
    switch question {
    case .battery: return "Battery · 75% · charging"
    case .systemVersion: return "macOS 26.0"
    case .displays: return "Active displays · \(fixture.displays ?? 1)"
    default: throw AgentError.stale
    }
  }

  public func soundOutput() throws -> SoundOutput {
    guard let simulatedOutput else { throw AgentError.stale }
    return simulatedOutput
  }

  public func changeOutput(from current: SoundOutput, to target: SoundOutput) throws {
    guard simulatedOutput == current else { throw AgentError.stale }
    recordControl(.adjustOutput)
    simulatedOutput = target
  }
}
