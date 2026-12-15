import Foundation

/// Share one foreground app and one ordered action log across the supplied
/// simulations. No lookup can fall back to an application on the real Mac.
@MainActor public final class FixtureWorkspace: Computer {
  private let fixtures: [FixtureComputer]
  private var current: FixtureComputer
  public private(set) var actions: [Change] = []
  public private(set) var controlActions: [UIAction] = []
  public var apps: [AgentApp] { fixtures.map(\.app) }
  public var documents: [String] { fixtures.flatMap(\.documents) }
  public var notes: [String] { fixtures.flatMap(\.notes) }
  public var enteredSearchText: String? { fixtures.compactMap(\.enteredSearchText).first }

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
  public func inspect(_ app: AgentApp, matching title: String?) throws -> InterfaceSummary {
    try fixture(app).inspect(app, matching: title)
  }
  public func inspectPage(_ app: AgentApp, matching title: String?, searchOnly: Bool) throws -> PageSummary {
    try fixture(app).inspectPage(app, matching: title, searchOnly: searchOnly)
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
  public func currentFolder() throws -> Folder { try fixture(.finder).currentFolder() }
  public func waitForChange() async throws { try await current.waitForChange() }

  public func prepare(_ change: Change) throws -> PreparedStep {
    let app: AgentApp = switch change {
    case .activate(let app), .navigate(_, let app), .pressButton(let app, _), .web(let app, _): app
    case .newTextDocument, .showFind, .pressFindButton: .textEdit
    case .newNote: .notes
    case .setSidebar: .finder
    }
    return try fixture(app).prepare(change)
  }
}
