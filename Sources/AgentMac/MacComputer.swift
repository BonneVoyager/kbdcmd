import AppKit
import ApplicationServices
import AgentKit
import Core

extension AgentApp {
  /// Safari's system symlink can resolve outside the standard applications directories.
  /// Only accept the known system location, never a path from the prompt.
  func bundle() throws -> URL {
    if isThirdParty {
      guard let location, InstalledApplications.application(at: location) == self else { throw AgentError.stale }
      return location
    }
    let directory = switch self {
    case .finder: "/System/Library/CoreServices"
    case .safari: "/Applications"
    default: "/System/Applications"
    }
    guard let url = ApplicationManager.resolveTargetBundle("\(directory)/\(rawValue).app"),
          Bundle(url: url)?.bundleIdentifier == identifier,
          url.path.hasPrefix("/System/") || (self == .safari && url.path == "/Applications/Safari.app")
    else { throw AgentError(.unsupported, "Cannot identify the system copy of \(rawValue).") }
    return url
  }

  func running(at url: URL) throws -> NSRunningApplication? {
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
      .filter { !$0.isTerminated }
    guard matches.count <= 1 else {
      throw AgentError(.ambiguousTarget, "More than one \(rawValue) process is running.")
    }
    if let app = matches.first {
      guard ApplicationManager.matches(app, bundleAt: url),
            !isThirdParty || app.activationPolicy == .regular else { throw AgentError.stale }
    }
    return matches.first
  }
}

@MainActor public final class MacComputer: Computer {
  private var changes: ChangeObserver?

  public init() {}

  public static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

  public static let thirdPartyApps = InstalledApplications.discover()

  public static var installedApps: [AgentApp] {
    AgentApp.builtIns.filter { (try? $0.bundle()) != nil } + thirdPartyApps
  }

  public func runningApps() throws -> [AgentApp] {
    let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    return Self.installedApps.filter {
      running.contains($0.identifier) && (try? $0.running(at: $0.bundle())) != nil
    }
  }

  public func activity(of app: AgentApp) throws -> AppActivity {
    guard let process = try app.running(at: app.bundle()) else { return .closed }
    return process.isActive ? .active : .background
  }

  public func inspect(_ app: AgentApp, matching title: String?) throws -> InterfaceSummary {
    try Self.requireAccessibility()
    let activity = try activity(of: app)
    if activity == .closed { return InterfaceSummary(activity: activity, window: .none) }
    return try observe(app).interfaceSummary(matching: title)
  }

  public func inspectPage(_ app: AgentApp, matching title: String?, searchOnly: Bool) throws -> PageSummary {
    try Command.inspectPage(app, matching: title).validate()
    let surface = try BravePage(observe(app))
    return try surface.initialSnapshot(searchOnly ? .searchFields : .overview).summary(matching: title)
  }

  public func observeControl(_ goal: ControlGoal, includingMenus: Bool) throws -> ObservedControl {
    let view = try observe(goal.app)
    guard view.process.isActive else { throw AgentError.stale }
    switch goal {
    case .find: return try view.findControl(includingMenus: includingMenus)
    case .sidebar(let visible): return try view.sidebarControl(visible, includingMenus: includingMenus)
    }
  }

  public func controls(in app: AgentApp, for goal: NativeGoal) throws -> ControlSession {
    try goal.validate(in: app)
    let view = try observe(app)
    return ControlSession(goal: goal) { () -> NativeWindow? in
      guard !view.process.isTerminated else { throw AgentError.stale }
      guard view.root.element(kAXFocusedWindowAttribute) != nil || view.root.element(kAXMainWindowAttribute) != nil
      else { return nil }
      return try NativeWindow(view, goal: goal)
    }
  }

  public func checkTarget(_ app: AgentApp) throws {
    _ = try app.bundle()
  }

  public func requireAccessibility() throws {
    try Self.requireAccessibility()
  }

  public func prepare(_ change: Change) throws -> PreparedStep {
    switch change {
    case .activate(let app): return try activation(app)
    case .pressButton(let app, let title):
      try ButtonTarget.validate(title, in: app)
      return try observe(app).prepareButton(named: title)
    case .showFind, .pressFindButton:
      let ui = try observeControl(.find, includingMenus: change == .showFind)
      guard let step = change == .showFind ? ui.menu : ui.button else { throw AgentError.stale }
      return step
    case .setSidebar(let visible):
      guard let step = try observeControl(.sidebar(visible), includingMenus: true).menu else { throw AgentError.stale }
      return step
    case .newNote(let text):
      let target = try observe(.notes)
      return try target.newNote(text)
    case .newTextDocument(let text):
      try Command.writeTextEdit(text).validate()
      return try observe(.textEdit).newTextDocument(text)
    case .web(let app, let action):
      try action.validate(in: app)
      return try BravePage(observe(app)).preparePageAction(action, in: app)
    case .navigate(let url, let browser):
      try Command.openWebsite(url, browser: browser).validate()
      try Self.requireAccessibility()
      return try navigation(url, in: browser)
    }
  }

  public func menuPaths(in app: AgentApp, matching title: String) throws -> [String] {
    try observe(app).menus(matching: title).map(\.description)
  }

  public func listMenus(in app: AgentApp, section: String?) throws -> [String] {
    let view = try observe(app)
    guard let bar = view.root.element(kAXMenuBarAttribute) else {
      throw AgentError(.unsupported, "The app did not expose a menu bar.")
    }
    var items = [String]()
    try view.scan(bar, menus: true) { element, role, path in
      if role == kAXMenuBarItemRole {
        guard let title = path.first else { return false }
        if let section { return ButtonTarget.matches(title, section) }
        items.append(title)
        return false
      }
      if role == kAXMenuItemRole, path.count > 1, element.get(Ax.titleAttr)?.isEmpty == false {
        items.append(MenuMatch(element: element, path: path, enabled: element.get(Ax.enabledAttr) == true).description)
      }
      return items.count <= InterfaceSummary.limit
    }
    return items
  }

  public func currentFolder() throws -> Folder {
    try observe(.finder).folder()
  }

  private func observe(_ app: AgentApp) throws -> ApplicationView {
    try Self.requireAccessibility()
    let view = try ApplicationView(app)
    changes = ChangeObserver(pid: view.process.processIdentifier, root: view.root)
    return view
  }

  static func requireAccessibility() throws {
    guard accessibilityTrusted else {
      throw AgentError(.permissionDenied, "Accessibility is required. Grant access to your terminal or the signed kbdcmd-agent in System Settings → Privacy & Security → Accessibility.")
    }
    Ax.setGlobalMessagingTimeout(0.35)
  }

  private func activation(_ app: AgentApp) throws -> PreparedStep {
    let bundle = try app.bundle()
    let original = try app.running(at: bundle)
    return PreparedStep(target: app.approvalName) {
      guard try app.bundle() == bundle, try app.running(at: bundle) == original,
            original?.isTerminated != true else { throw AgentError.stale }
      if let original {
        if !original.isActive { original.activate() }
      } else {
        NSWorkspace.shared.openApplication(at: bundle, configuration: .init())
      }
    } check: {
      guard original?.isTerminated != true else { throw AgentError.stale }
      guard let front = NSWorkspace.shared.frontmostApplication,
            front.isFinishedLaunching, ApplicationManager.matches(front, bundleAt: bundle) else { return .pending }
      guard original == nil || front == original else { throw AgentError.stale }
      return .verified
    }
  }

  private func navigation(_ url: URL, in browser: AgentApp) throws -> PreparedStep {
    let bundle = try browser.bundle()
    let original = try browser.running(at: bundle)
    return PreparedStep(target: browser.approvalName) {
      try Self.requireAccessibility()
      guard try browser.bundle() == bundle, try browser.running(at: bundle) == original,
            original?.isTerminated != true else { throw AgentError.stale }
      NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration())
    } check: {
      guard original?.isTerminated != true else { throw AgentError.stale }
      try Self.requireAccessibility()
      guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == browser.identifier else {
        return browser.isBrave ? .navigation(.browserBackground) : .pending
      }
      guard front.isFinishedLaunching else { return browser.isBrave ? .navigation(.browserStarting) : .pending }
      let view = try ApplicationView(browser)
      guard original == nil || original == view.process else { throw AgentError.stale }
      if browser.isBrave {
        do {
          return try BravePage(view).document().verification(of: url)
        } catch let loading as PageNotReady {
          return .navigation(loading.observation)
        } catch is EmptyBraveTab {
          return .navigation(.windowUnavailable)
        } catch let error as AgentError where error.status == .unsupported {
          return .navigation(.windowUnavailable)
        }
      }
      return try view.hasWebAddress(url) ? .verified : .pending
    }
  }

  public func waitForChange() async throws {
    // Unsupported AX notifications fall back to a bounded poll.
    for _ in 0..<6 {
      if changes?.consume() == true { return }
      try await Task.sleep(for: .milliseconds(25))
    }
  }
}

private final class ChangeObserver {
  private var observer: AXObserver?
  private var changed = false

  init?(pid: pid_t, root: AXUIElement) {
    var value: AXObserver?
    guard AXObserverCreate(pid, { _, _, _, context in
      guard let context else { return }
      Unmanaged<ChangeObserver>.fromOpaque(context).takeUnretainedValue().changed = true
    }, &value) == .success, let value else { return nil }
    observer = value
    let context = Unmanaged.passUnretained(self).toOpaque()
    for name in [kAXFocusedUIElementChangedNotification, kAXValueChangedNotification, kAXWindowCreatedNotification,
                 kAXSelectedRowsChangedNotification, kAXFocusedWindowChangedNotification] {
      AXObserverAddNotification(value, root, name as CFString, context)
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(value), .commonModes)
  }

  func consume() -> Bool {
    defer { changed = false }
    return changed
  }

  deinit {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
  }
}
