import Foundation

/// Share one foreground app and one ordered action log across the supplied
/// simulations. No lookup can fall back to an application on the real Mac.
@MainActor public final class FixtureWorkspace: Computer {
  private let fixtures: [FixtureComputer]
  private var current: FixtureComputer
  public private(set) var actions: [Change] = []
  public private(set) var controlActions: [UIAction] = []
  public var deviceControls: (any DeviceControls)? { current.deviceControls }
  public var foreground: AgentApp? { fixtures.first(where: \.active)?.app }
  public var apps: [AgentApp] { fixtures.map(\.app) }
  public var documents: [String] { fixtures.flatMap(\.documents) }
  public var notes: [String] { fixtures.flatMap(\.notes) }
  public var enteredSearchText: String? { fixtures.compactMap(\.enteredSearchText).first }
  package var enteredFieldText: String? { fixtures.compactMap(\.enteredFieldText).first }

  public init(_ fixtures: [FixtureComputer]) throws {
    guard let first = fixtures.first, fixtures.count <= Planner.maximumGoals,
          Set(fixtures.map { $0.app.identifier }).count == fixtures.count,
          fixtures.filter(\.active).count <= 1 else {
      throw AgentError(.invalidInput, "Use distinct simulated apps with at most one active window.")
    }
    self.fixtures = fixtures
    self.current = first
    // Include changes made through a menu or button returned by observeControl.
    for fixture in fixtures {
      fixture.didUseControl = { [weak self] action in self?.controlActions.append(action) }
      fixture.didPerform = { [weak self] target, change in
        guard let self else { return }
        actions.append(change)
        if target.active {
          for other in self.fixtures where other !== target { other.active = false }
        }
      }
    }
  }

  private func fixture(_ app: AgentApp) throws -> FixtureComputer {
    guard let match = fixtures.first(where: { $0.app == app }) else {
      if fixtures.count == 1 { try current.checkTarget(app) }
      throw AgentError(.unsupported, "Include \(app.rawValue) in the simulated workspace.")
    }
    current = match
    return match
  }

  public func checkTarget(_ app: AgentApp) throws { _ = try fixture(app) }
  public func requireAccessibility() throws { try fixtures.forEach { try $0.requireAccessibility() } }
  public func runningApps() throws -> [AgentApp] { try fixtures.flatMap { try $0.runningApps() } }
  public func activity(of app: AgentApp) throws -> AppActivity { try fixture(app).activity(of: app) }
  public func telegram(in app: AgentApp, for request: TelegramRequest) throws -> TelegramScreen {
    try fixture(app).telegram(in: app, for: request)
  }
  public func selection(in app: AgentApp, forEditing: Bool) throws -> EditableSelection {
    try fixture(app).selection(in: app, forEditing: forEditing)
  }
  public func inspect(_ app: AgentApp, matching title: String?, forVoice: Bool) throws -> InterfaceSummary {
    try fixture(app).inspect(app, matching: title, forVoice: forVoice)
  }
  public func inspectPage(_ app: AgentApp, matching title: String?, read: PageRead) throws -> PageSummary {
    try fixture(app).inspectPage(app, matching: title, read: read)
  }
  public func observeControl(_ goal: ControlGoal, includingMenus: Bool) throws -> ObservedControl {
    try fixture(goal.app).observeControl(goal, includingMenus: includingMenus)
  }
  public func controls(in app: AgentApp, for goal: NativeGoal) throws -> ControlSession {
    try fixture(app).controls(in: app, for: goal)
  }
  public func menuPaths(in app: AgentApp, matching title: String) throws -> [String] {
    try fixture(app).menuPaths(in: app, matching: title)
  }
  public func listMenus(in app: AgentApp, section: String?) throws -> [String] {
    try fixture(app).listMenus(in: app, section: section)
  }
  public func currentFolder(includeDownloadDates: Bool) throws -> Folder {
    try fixture(.finder).currentFolder(includeDownloadDates: includeDownloadDates)
  }
  public func waitForChange() async throws { try await current.waitForChange() }

  public func prepare(_ change: Change) throws -> PreparedStep {
    let app: AgentApp = switch change {
    case .newBrowserTab(let app), .setFullScreen(let app, _), .setMinimized(let app, _), .arrangeWindow(let app, _, _): app
    case .activate(let app), .navigate(_, let app), .pressButton(let app, _), .web(let app, _): app
    case .newTextDocument, .showFind, .pressFindButton: .textEdit
    case .newNote: .notes
    case .openFolder, .setSidebar: .finder
    }
    return try fixture(app).prepare(change)
  }
}
