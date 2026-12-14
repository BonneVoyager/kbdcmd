import Foundation

public struct RunLimits {
  public let calls: Int
  public let task: Duration
  public let step: Duration

  public init(calls: Int = 25, task: Duration = .seconds(120), step: Duration = .seconds(10)) {
    self.calls = calls
    self.task = task
    self.step = step
  }
}

/// One session per request. No planner input can create an executable step.
@MainActor public final class AgentRuntime {
  public typealias Approval = @MainActor (_ preview: String, _ target: String) async throws -> Bool

  private let computer: any Computer
  private let stepPlanner: (any StepPlanner)?
  private var history: [UIAction] = []
  private var decisions: [UIAction] = []
  private let approve: Approval
  private let trace: (String) -> Void
  private let limits: RunLimits
  private var calls = 0
  private var didAttemptChange = false
  private var deadline = ContinuousClock.now
  private var started = false

  public init(computer: any Computer, limits: RunLimits = .init(), stepPlanner: (any StepPlanner)? = nil,
              trace: @escaping (String) -> Void = { _ in },
              approve: @escaping Approval = { _, _ in
                throw AgentError(.approvalRequired, "Interactive approval is required.")
              }) {
    self.computer = computer
    self.stepPlanner = stepPlanner
    self.approve = approve
    self.trace = trace
    self.limits = limits
  }

  public func run(_ plan: Plan) async -> Outcome {
    guard !started else { return Outcome(.invalidInput, "Start a new session for each request.") }
    started = true
    deadline = .now.advanced(by: limits.task)
    let command = plan.command
    do {
      try checkTime()
      try command.validate()
      if let app = command.targetApp { try computer.checkTarget(app) }
      // Check the whole task before even activating an app. The adapter checks
      // again at the actual point of use in case the grant changes.
      switch command {
      case .open, .listApps: break
      case .inspectUI, .locateControl, .clickButton, .findMenu, .listFolder, .showFind, .setSidebar,
           .createNote, .writeTextEdit, .openWebsite, .inspectPage, .web:
        try computer.requireAccessibility()
      }
      if plan.confirmInterpretation && !command.needsApproval {
        try await confirm(command.preview, target: "Model interpretation")
      }
      let result = try await execute(command)
      try checkTime()
      return Outcome(.success, result.message, route: command.route, calls: calls,
                     partial: result.partial, items: result.items, decisions: decisions)
    } catch {
      let failure: AgentError
      if error is CancellationError {
        failure = AgentError(.cancelled, "Cancelled.")
      } else {
        failure = error as? AgentError ?? AgentError(.verificationFailed, "The Mac did not confirm the requested result.")
      }
      return Outcome(failure.status, failure.message, route: command.route, calls: calls,
                     partial: didAttemptChange, decisions: decisions)
    }
  }

  private func execute(_ command: Command) async throws -> Outcome {
    switch command {
    case .listApps:
      let apps = try observe("list_apps") { try computer.runningApps() }
      return Outcome(.success, "Running supported apps", items: apps.map(\.approvalName))
    case .open(let app):
      try await bringForward(app, for: command, approval: command.needsApproval ? command.preview : nil)
      return Outcome(.success, "\(app.rawValue) is in front.")
    case .inspectUI(let app):
      return try observe("get_state") { try computer.inspect(app, matching: nil) }.outcome(for: app)
    case .locateControl(let app, let title):
      return try await locate(title, in: app, for: command)
    case .inspectPage(let app, let title):
      let page = try await observePage("inspect_page") { try computer.inspectPage(app, matching: title) }
      return Outcome(.success, "Page controls on \(page.origin)", partial: page.truncated, items: page.items)
    case .web(let app, let action):
      guard try activity(app) != .closed else {
        throw AgentError(.unsupported, "Open an HTTPS page in Brave first.")
      }
      let step = try await observePage("resolve_target") { try computer.prepare(.web(app, action)) }
      guard let fact = step.source else { throw AgentError.stale }
      try await interact(step, in: app, for: command, preview: command.preview, facts: [.pageInspected, fact],
                         action: command.route == .typeSearch ? .typeSearch : .clickPageControl)
      switch fact {
      case .emptySearchField: return Outcome(.success, "Verified the text in the page search box. Enter was not pressed.")
      case .pageLink: return Outcome(.success, "Brave shows the approved link destination.")
      default: return Outcome(.success, "Pressed the page button and observed a change in its state.")
      }
    case .clickButton(let app, let title, let openIfNeeded):
      if try activity(app) == .closed {
        guard openIfNeeded else {
          throw AgentError(.unsupported, "Open \(app.rawValue) first, or ask to open the app and click the button.")
        }
        try await bringForward(app, for: command, approval: "Open \(app.rawValue) to look for “\(title)”? Return to this terminal to review the button separately.")
      }
      // Resolve before approval, while the terminal is still in front. Never
      // replace this handle with a different matching control after activation.
      let step = try prepare(.pressButton(app, title))
      try await interact(step, in: app, for: command, preview: Command.clickButton(app, title).preview,
                         facts: [.windowInspected, .uniqueEnabledButton], action: .pressButton)
      return Outcome(.success, "Pressed the button in \(app.rawValue) and observed a change in its UI.")
    case .findMenu(let app, let title):
      let paths = try observe("get_menus") { try computer.menuPaths(in: app, matching: title) }
      guard !paths.isEmpty else { throw AgentError(.unsupported, "No matching menu item was exposed.") }
      return Outcome(.success, "Matching menu items in \(app.rawValue)", items: paths)
    case .listFolder:
      let folder = try observe("inspect_folder") { try computer.currentFolder() }
      return Outcome(.success, "Observed items in \(folder.name)", partial: folder.truncated, items: folder.items)
    case .showFind:
      return try await resolve(.find, for: command)
    case .setSidebar(let visible):
      return try await resolve(.sidebar(visible), for: command)
    case .openWebsite(let url, let browser):
      let step = try prepare(.navigate(url, browser: browser))
      try await confirm(command.preview, target: step.target)
      try await perform(step, action: .openWebsite)
      return Outcome(.success, "\(browser.rawValue) shows the requested address.")
    case .writeTextEdit(let text):
      try await bringForward(.textEdit, for: command, approval: command.preview)
      let step = try prepare(.newTextDocument(text))
      try await decide(command, facts: [.active] + [step.source].compactMap { $0 }, options: [.newDocument])
      try await perform(step, action: .newDocument)
      return Outcome(.success, "Verified the requested text in a new unsaved TextEdit document.")
    case .createNote(let title, let body):
      if try activity(.notes) == .closed {
        try await bringForward(.notes, for: command, approval: "Open Notes to check the selected local folder?")
      }
      let step = try prepare(.newNote(title + "\n" + body))
      try await confirm(command.preview, target: step.target)
      // The confirmation may have brought the terminal to the front.
      try await bringForward(.notes, for: command)
      try await decide(command, facts: [.active, .localFolder, .newNoteMenu], options: [.newNote])
      try await perform(step, action: .newNote)
      return Outcome(.success, "Verified one new local note with the requested title and text.")
    }
  }

  private func interact(_ step: PreparedStep, in app: AgentApp, for command: Command,
                        preview: String, facts: [UIFact], action: UIAction) async throws {
    let activation = try prepare(.activate(app))
    try await confirm(preview, target: step.target)
    try await bringForward(app, for: command, boundActivation: activation)
    try await decide(command, facts: [.active] + facts, options: [action])
    try await perform(step, action: action)
  }

  private func confirm(_ preview: String, target: String) async throws {
    try checkTime()
    trace("approval")
    guard try await approve(preview, target) else { throw AgentError(.denied, "Approval declined.") }
    try checkTime()
  }

  private func prepare(_ change: Change) throws -> PreparedStep {
    try observe("resolve_target") { try computer.prepare(change) }
  }

  private func observePage<T>(_ name: String, _ read: () throws -> T) async throws -> T {
    let end = ContinuousClock.now.advanced(by: min(limits.step, .seconds(1)))
    for attempt in 1...5 {
      do { return try observe(name, read) }
      catch is PageNotReady {
        guard attempt < 5, ContinuousClock.now < end else { break }
        try await computer.waitForChange()
      }
    }
    throw AgentError(.unsupported, "Brave did not expose a page. Select a loaded HTTPS tab and try again.")
  }

  private func observe<T>(_ name: String, _ read: () throws -> T) throws -> T {
    try charge(name)
    let end = ContinuousClock.now.advanced(by: limits.step)
    let value = try read()
    try checkTime()
    guard ContinuousClock.now < end else { throw AgentError(.timeout, "The app did not respond in time.") }
    return value
  }

  private func activity(_ app: AgentApp) throws -> AppActivity {
    try observe("get_state") { try computer.activity(of: app) }
  }

  @discardableResult
  private func decide(_ command: Command, facts: [UIFact], options: [UIAction]) async throws -> UIAction {
    guard let app = command.targetApp, let preferred = options.first else {
      throw AgentError(.unsupported, "No supported control can complete this request.")
    }
    let context = DecisionContext(goal: command.route, app: app.plannerName, facts: facts,
                                  options: options, history: Array(history.suffix(6)))
    trace("observed " + facts.map(\.rawValue).joined(separator: ", "))
    trace("available " + options.map(\.rawValue).joined(separator: ", "))
    let action: UIAction
    if let stepPlanner {
      try charge("decide")
      action = try await stepPlanner.nextStep(for: context)
      try checkTime()
    } else {
      action = preferred
    }
    trace("next \(action.rawValue)")
    guard action != .stop else { throw AgentError(.unsupported, "The planner stopped without confirming the goal.") }
    guard options.contains(action) else {
      throw AgentError(.verificationFailed, "The proposed step was unavailable in the observed UI.")
    }
    decisions.append(action)
    return action
  }

  private func locate(_ title: String, in app: AgentApp, for command: Command) async throws -> Outcome {
    let window = try observe("get_state") { try computer.inspect(app, matching: title) }
    guard window.activity != .closed else {
      throw AgentError(.unsupported, "Open \(app.rawValue) before looking for a control.")
    }
    let matches = window.controls
    let disabled = !matches.isEmpty && matches.allSatisfy { $0.enabled == false }
    var facts: [UIFact] = [window.activity.fact, .windowInspected, matches.isEmpty ? .controlMissing : .controlFound]
    if window.truncated { facts.append(.windowIncomplete) }
    if disabled { facts.append(.controlDisabled) }
    var items = matches.map(\.description)
    let options: [UIAction] = matches.isEmpty || disabled ? [.inspectMenus] : [.finish, .inspectMenus]
    if try await decide(command, facts: facts, options: options) == .inspectMenus {
      let paths = try observe("get_menus") { try computer.menuPaths(in: app, matching: title) }
      guard !paths.isEmpty || !items.isEmpty else {
        if window.truncated { throw AgentError(.limitReached, "The window search was incomplete. No match was confirmed.") }
        throw AgentError(.unsupported, "No matching control or menu item was exposed.")
      }
      history.append(.inspectMenus)
      facts.append(.menusInspected)
      if !paths.isEmpty { facts.append(.menuMatch) }
      items += paths
      try await decide(command, facts: facts, options: [.finish])
    }
    return Outcome(.success, "Matches in \(app.rawValue)",
                   partial: window.truncated || items.count > InterfaceSummary.limit,
                   items: Array(items.prefix(InterfaceSummary.limit)))
  }

  private func bringForward(_ app: AgentApp, for command: Command, approval: String? = nil,
                            boundActivation: PreparedStep? = nil) async throws {
    let state = try activity(app)
    if state == .active && approval == nil { return }
    guard state != .closed || boundActivation == nil else { throw AgentError.stale }
    let activation = try boundActivation ?? prepare(.activate(app))
    if state != .active {
      try await decide(command, facts: [state.fact], options: [.activate])
    }
    if let approval { try await confirm(approval, target: activation.target) }
    if state == .active, try activity(app) == .active { return }
    try await perform(activation, action: .activate)
    history.append(.activate)
  }

  private func resolve(_ goal: ControlGoal, for command: Command) async throws -> Outcome {
    try await bringForward(goal.app, for: command)
    var menus = false
    var changed = false
    while true {
      let ui = try observe(menus ? "get_menus" : "get_state") {
        try computer.observeControl(goal, includingMenus: menus)
      }
      var facts: [UIFact] = [.active]
      if let visible = ui.visible {
        switch goal {
        case .find: facts.append(visible ? .findVisible : .findHidden)
        case .sidebar: facts.append(visible ? .sidebarVisible : .sidebarHidden)
        }
      }
      if menus { facts.append(.menusInspected) }
      if ui.visible == goal.desiredVisibility {
        try await decide(command, facts: facts, options: [.finish])
        try observe("verify_goal") { try ui.verifyCurrent() }
        return Outcome(.success, goal.result)
      }
      guard !changed else { throw AgentError.stale }
      var options: [UIAction] = []
      if goal == .find && ui.visible == false && ui.button != nil {
        options.append(.pressFindButton)
        facts.append(.findButton)
      }
      if menus, ui.menu != nil, ui.visible != nil {
        options.append(goal.menuAction)
        if goal == .find { facts.append(.findMenu) }
      }
      if !menus { options.append(.inspectMenus) }
      let choice = try await decide(command, facts: facts, options: options)
      if choice == .inspectMenus {
        try observe("verify_window") { try ui.verifyCurrent() }
        menus = true
      } else {
        guard let step = choice == .pressFindButton ? ui.button : ui.menu else { throw AgentError.stale }
        try await perform(step, action: choice)
        changed = true
      }
      history.append(choice)
    }
  }

  private func perform(_ first: PreparedStep, action: UIAction) async throws {
    var step = first
    var current = action
    steps: while true {
      // Never change state if there is no budget left to verify that change.
      try charge(current.rawValue, reserving: current.requiredNextAction == nil ? 1 : 3)
      let end = ContinuousClock.now.advanced(by: limits.step)
      didAttemptChange = true
      try step.perform()
      try charge("verify")
      while true {
        try checkTime()
        try checkVerificationTime(end)
        let check = try step.verify()
        try checkTime()
        try checkVerificationTime(end)
        switch check {
        case .verified:
          guard current.requiredNextAction == nil else {
            throw AgentError(.verificationFailed, "Could not verify the new editor and text.")
          }
          return
        case .next(let next):
          guard let followUp = current.requiredNextAction, next.target == first.target else { throw AgentError.stale }
          current = followUp
          step = next
          continue steps
        case .pending:
          try await computer.waitForChange()
        }
      }
    }
  }

  private func checkVerificationTime(_ end: ContinuousClock.Instant) throws {
    guard ContinuousClock.now < end else {
      throw AgentError(.verificationFailed, "Could not verify the result in time. Check the app before retrying.")
    }
  }

  private func charge(_ name: String, reserving extra: Int = 0) throws {
    try checkTime()
    guard calls + extra < limits.calls else { throw AgentError(.limitReached, "Reached the step limit.") }
    calls += 1
    trace(name)
  }

  private func checkTime() throws {
    try Task.checkCancellation()
    guard limits.step > .zero, ContinuousClock.now < deadline else {
      throw AgentError(.timeout, "The request timed out.")
    }
  }
}
