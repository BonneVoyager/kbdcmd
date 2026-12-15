import Foundation

public struct RunLimits {
  public let calls: Int
  public let task: Duration
  public let step: Duration

  public init(calls: Int = 48, task: Duration = .seconds(120), step: Duration = .seconds(10)) {
    self.calls = calls
    self.task = task
    self.step = step
  }
}

/// One session per request. No planner input can create an executable step.
@MainActor public final class AgentRuntime {
  public typealias Approval = @MainActor (_ preview: String, _ target: String) async throws -> Bool
  /// A zero-based choice narrows the target. It never approves the operation.
  public typealias Clarification = @MainActor (_ target: String, _ labels: [String]) async throws -> Int?

  private let computer: any Computer
  private let stepPlanner: (any StepPlanner)?
  private var history: [UIAction] = []
  private var completedGoals: [Route] = []
  private var previousControl: (app: AgentApp, session: ControlSession)?
  private var decisions: [UIAction] = []
  private let autoApprove: Bool
  private let approve: Approval
  private let clarify: Clarification?
  private let trace: (String) -> Void
  private let limits: RunLimits
  private var calls = 0
  private var changeAttempts = 0
  private var expectedPage: PageIdentity?
  private var deadline = ContinuousClock.now
  private var started = false

  public init(computer: any Computer, limits: RunLimits = .init(), stepPlanner: (any StepPlanner)? = nil,
              autoApprove: Bool = false,
              clarify: Clarification? = nil,
              trace: @escaping (String) -> Void = { _ in },
              approve: @escaping Approval = { _, _ in
                throw AgentError(.approvalRequired, "Interactive approval is required.")
              }) {
    self.computer = computer
    self.stepPlanner = stepPlanner
    self.autoApprove = autoApprove
    self.approve = approve
    self.clarify = clarify
    self.trace = trace
    self.limits = limits
  }

  public func run(_ plan: Plan) async -> Outcome {
    guard !started else { return Outcome(.invalidInput, "Start a new session for each request.") }
    started = true
    defer { previousControl = nil }
    deadline = .now.advanced(by: limits.task)
    let command = plan.command
    let goals = command.steps
    var completed: [Outcome] = []
    var executing = false
    var stepCalls = 0
    var stepDecisions = 0
    var priorChanges = 0
    do {
      try checkTime()
      try command.validate()
      // Check every destination before the first change. Resolve live controls
      // only at their own step, after earlier steps have changed the UI.
      for goal in goals {
        if let app = goal.targetApp { try computer.checkTarget(app) }
      }
      if command.requiresAccessibility { try computer.requireAccessibility() }
      if plan.confirmInterpretation {
        try await confirm(command.preview, target: "Model interpretation")
      }
      for (index, goal) in goals.enumerated() {
        executing = true
        stepCalls = calls
        stepDecisions = decisions.count
        priorChanges = changeAttempts
        history.removeAll(keepingCapacity: true)
        if goal.targetApp?.isBrave != true { expectedPage = nil }
        if goals.count > 1 { trace("goal \(index + 1)/\(goals.count) \(goal.route.rawValue)") }
        try checkTime()
        let result = try await execute(goal.resolvingResults(completed), next: goals.dropFirst(index + 1).first)
        try checkTime()
        let outcome = Outcome(.success, result.message, route: goal.route, calls: calls - stepCalls,
                              partial: result.partial, items: result.items, decisions: Array(decisions.dropFirst(stepDecisions)))
        if goals.count == 1 { return outcome }
        completed.append(outcome)
        completedGoals.append(goal.route)
        executing = false
        guard !result.partial || index == goals.count - 1 else {
          throw AgentError(.limitReached, "Goal \(index + 1) returned incomplete results. Stopped before the next goal.")
        }
      }
      return Outcome(.success, "Completed all \(goals.count) goals.", route: .workflow, calls: calls,
                     partial: completed.contains(where: \.partial), decisions: decisions, steps: completed)
    } catch {
      let failure: AgentError
      if error is CancellationError {
        failure = AgentError(.cancelled, "Cancelled.")
      } else {
        failure = error as? AgentError ?? AgentError(.verificationFailed, "The Mac did not confirm the requested result.")
      }
      var message = failure.message
      if executing, goals.count > 1 {
        let index = completed.count
        message = "Stopped at goal \(index + 1) of \(goals.count). " + message
        completed.append(Outcome(failure.status, failure.message, route: goals[index].route, calls: calls - stepCalls,
                                 partial: changeAttempts > priorChanges, decisions: Array(decisions.dropFirst(stepDecisions))))
      }
      return Outcome(failure.status, message, route: command.route, calls: calls,
                     partial: changeAttempts > 0 || completed.contains(where: \.partial), decisions: decisions,
                     steps: goals.count > 1 ? completed : nil)
    }
  }

  private func execute(_ command: Command, next: Command?) async throws -> Outcome {
    switch command {
    case .useResults: throw Planner.missingSource
    case .native(let app, let goal):
      return try await resolve(goal, in: app, for: command, next: next)
    case .workflow: throw AgentError(.invalidInput, "Nested plans are unsupported.")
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
      // Limit the overview to the controls the next goal needs. Unrelated
      // links must not crowd a search box out of the inspection results.
      let searchOnly = title == nil && next?.route == .typeSearch
      let page = try await readPage("inspect_page", in: app, allowSearch: command.allowsSearchFallback(before: next)) {
        try computer.inspectPage(app, matching: title, searchOnly: searchOnly)
      }
      try expectedPage?.verify(page.identity)
      expectedPage = page.identity
      let label = searchOnly ? "Search boxes" : "Page controls"
      return Outcome(.success, "\(label) on \(page.origin)", partial: page.truncated, items: page.items)
    case .web(let app, let action):
      let step = try await readPage("resolve_target", in: app, allowSearch: command.allowsSearchFallback(before: next)) {
        try computer.prepare(.web(app, action))
      }
      try expectedPage?.verify(step.pageIdentity)
      if step.usedFieldQuery { trace("page native_field_query") }
      expectedPage = nil
      guard let fact = step.source else { throw AgentError.stale }
      try await interact(step, in: app, for: command, preview: command.actionPreview, facts: [.pageInspected, fact],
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
    case .listMenus(let app, let section):
      let items = try observe("get_menus") { try computer.listMenus(in: app, section: section) }
      guard !items.isEmpty else { throw AgentError(.unsupported, "The app did not expose the requested menu.") }
      return Outcome(.success, "Menus in \(app.rawValue)", partial: items.count > InterfaceSummary.limit,
                     items: Array(items.prefix(InterfaceSummary.limit)))
    case .listFolder:
      let folder = try observe("inspect_folder") { try computer.currentFolder() }
      return Outcome(.success, "Observed items in \(folder.name)", partial: folder.truncated, items: folder.items)
    case .showFind:
      return try await resolve(.find, for: command)
    case .setSidebar(let visible):
      return try await resolve(.sidebar(visible), for: command)
    case .openWebsite(let url, let browser):
      try await navigate(to: url, in: browser)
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

  private func resolve(_ goal: NativeGoal, in app: AgentApp, for command: Command, next: Command?) async throws -> Outcome {
    let session: ControlSession
    let followUp: DesiredControl?
    if case .adaptive(let request) = goal, request.usesPrevious {
      guard let previousControl, previousControl.app == app,
            completedGoals.last == request.previousRoute else { throw AgentError.stale }
      session = previousControl.session
      followUp = request
      trace("recheck_previous_control")
    } else {
      session = try observe("get_state") { try computer.controls(in: app, for: goal) }
      followUp = nil
    }
    // Keep a window handle only if the next goal explicitly refers back to it.
    previousControl = if case .native(_, .adaptive(let nextRequest)) = next, nextRequest.usesPrevious {
      (app, session)
    } else { nil }
    var menus = false
    var retries = 3
    var changed = false
    var expansions = 0
    while true {
      var state = try observe(menus ? "get_menus" : "resolve_target") {
        try session.observe(includingMenus: menus, followUp: followUp)
      }
      if case .clarify(let target, let labels, let bind) = state {
        guard !autoApprove, let clarify else {
          throw AgentError(.ambiguousTarget, "Several search boxes match. Name the box explicitly or use an interactive terminal without --auto-approve.")
        }
        try charge(UIAction.askUser.rawValue)
        guard let index = try await clarify(target, labels) else { throw AgentError(.cancelled, "No target selected.") }
        guard labels.indices.contains(index) else { throw AgentError(.ambiguousTarget, "No matching choice.") }
        history.append(.askUser)
        state = try observe("resolve_target") { try bind(index) }
      }
      switch state {
      case .clarify: throw AgentError.stale
      case .satisfied(let verify):
        try observe("verify_goal", verify)
        decisions.append(.finish)
        return Outcome(.success, goal.result)
      case .read(let target, let read):
        try await confirm(command.actionPreview, target: target)
        decisions.append(.readText)
        let value = try observe(UIAction.readText.rawValue, read)
        return Outcome(.success, goal.result, items: [value])
      case .inspectMenus:
        guard !menus, !changed else { throw AgentError.stale }
        menus = true
        history.append(.inspectMenus)
      case .waiting(let reason):
        guard (!changed || expansions > 0), retries > 0 else { throw reason.error }
        trace("observed \(reason.rawValue)")
        retries -= 1
        try charge(UIAction.waitForChange.rawValue)
        history.append(.waitForChange)
        try await computer.waitForChange()
      case .offers(let offers, let window, let sectionQuery):
        guard let offer = try await select(offers, for: goal, in: app, menus: menus,
                                           window: window, sectionQuery: sectionQuery) else {
          guard !menus, !changed else { throw AgentError.stale }
          history.append(.inspectMenus)
          decisions.append(.inspectMenus)
          menus = true
          continue
        }
        if offer.action == .expand {
          guard expansions < 3 else { throw AgentError(.limitReached, "Reached the section expansion limit.") }
          expansions += 1
        } else if changed && !offer.completesGoal { throw AgentError.stale }
        let activation = try prepare(.activate(app))
        try await confirm(offer.preview ?? command.actionPreview, target: offer.step.target)
        try await bringForward(app, for: command, boundActivation: activation)
        decisions.append(offer.action)
        try await perform(offer.step, action: offer.action)
        history.append(offer.action)
        if offer.completesGoal {
          return Outcome(.success, goal.result)
        }
        changed = true
        menus = false
      }
    }
  }

  /// Metadata is informational. Only IDs bound to the current set of offers
  /// can be executed. A result from an earlier observation fails the lookup.
  private func select(_ offers: [ControlOffer], for goal: NativeGoal, in app: AgentApp,
                      menus: Bool, window: [WindowControl], sectionQuery: String?) async throws -> ControlOffer? {
    guard let first = offers.first else { throw AgentError.stale }
    guard let stepPlanner else {
      guard sectionQuery == nil else { throw ControlObservation.Reason.controlMissing.error }
      return first
    }
    var actions = offers.map(\.action)
    if !menus && actions == [.pressButton] { actions.append(.inspectMenus) }
    let references = actions.enumerated().map { index, action in
      ControlReference(id: "r\(calls)e\(index + 1)", action: action, role: goal.role(for: action),
                       label: offers.indices.contains(index) ? offers[index].label : nil)
    }
    var facts: [UIFact] = [.windowInspected]
    if window.count > WindowControl.contextLimit { facts.append(.contextLimited) }
    if menus { facts.append(.menusInspected) }
    facts += offers.compactMap { $0.step.source }
    let decision = DecisionContext(goal: goal.route, app: app.plannerName, facts: facts,
                                   options: actions, history: Array(history.suffix(6)))
    let context = ControlContext(decision: decision, completed: completedGoals, references: references,
                                 constraint: goal.constraint, window: Array(window.prefix(WindowControl.contextLimit)),
                                 sectionQuery: sectionQuery)
    trace("available " + references.map { "\($0.id) \($0.action.rawValue)" }.joined(separator: ", "))
    try charge("choose_control")
    let id = try await stepPlanner.chooseControl(for: context)
    try checkTime()
    guard id != "stop" else { throw AgentError(.unsupported, "The planner could not identify a safe next step.") }
    guard let index = references.firstIndex(where: { $0.id == id }) else {
      throw AgentError(.verificationFailed, "The control reference does not belong to the current observation.")
    }
    trace("next \(references[index].action.rawValue)")
    if references[index].action == .inspectMenus { return nil }
    return offers[index]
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
    if autoApprove {
      trace("auto_approved")
    } else {
      trace("approval")
      guard try await approve(preview, target) else { throw AgentError(.denied, "Approval declined.") }
    }
    try checkTime()
  }

  private func prepare(_ change: Change) throws -> PreparedStep {
    try observe("resolve_target") { try computer.prepare(change) }
  }

  private func navigate(to url: URL, in browser: AgentApp) async throws {
    let step = try prepare(.navigate(url, browser: browser))
    try await confirm(Command.openWebsite(url, browser: browser).preview, target: step.target)
    try await perform(step, action: .openWebsite)
    if browser.isBrave {
      guard let identity = step.pageIdentity, url.matchesWebAddress(identity.url) else { throw AgentError.stale }
      expectedPage = identity
    }
  }

  private func readPage<T>(_ name: String, in app: AgentApp, allowSearch: Bool,
                           _ read: () throws -> T) async throws -> T {
    do {
      if try activity(app) == .closed { throw EmptyBraveTab() }
      return try await observePage(name, read)
    } catch is EmptyBraveTab {
      guard expectedPage == nil else { throw AgentError.stale }
      guard allowSearch else { throw AgentError(.unsupported, "Open an HTTPS page in Brave first.") }
      trace("open_brave_search")
      try await navigate(to: .braveSearch, in: app)
      do { return try await observePage(name, read) }
      catch is EmptyBraveTab { throw AgentError.stale }
    }
  }

  private func observePage<T>(_ name: String, _ read: () throws -> T) async throws -> T {
    let end = ContinuousClock.now.advanced(by: min(limits.step, .seconds(1)))
    var retries = 4
    var last: NavigationObservation?
    while true {
      do { return try observe(name, read) }
      catch let loading as PageNotReady {
        if let page = loading.identity {
          try expectedPage?.verify(page)
          expectedPage = page
        }
        if last != loading.observation {
          last = loading.observation
          trace("page \(loading.observation.rawValue)")
        }
        guard retries > 0, ContinuousClock.now < end else { throw loading.failure }
        retries -= 1
        try await computer.waitForChange()
      }
    }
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
    let options: [UIAction] = matches.isEmpty || disabled ? [.inspectMenus] : [.finish]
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
      changeAttempts += 1
      try step.perform()
      try charge("verify")
      var last: NavigationObservation?
      while true {
        try checkTime()
        try checkVerificationTime(end, last: last)
        let check = try step.verify()
        try checkTime()
        try checkVerificationTime(end, last: last)
        switch check {
        case .navigation(let observation):
          guard current == .openWebsite else { throw AgentError.stale }
          if last != observation {
            last = observation
            trace("navigation \(observation.rawValue)")
          }
          try await computer.waitForChange()
        case .arrived(let page):
          guard current == .openWebsite else { throw AgentError.stale }
          step.pageIdentity = page.identity
          trace("navigation \(page.source.rawValue)")
          return
        case .verified:
          guard current.requiredNextAction == nil else {
            throw AgentError(.verificationFailed, "Could not verify the required follow-up action.")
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

  private func checkVerificationTime(_ end: ContinuousClock.Instant, last: NavigationObservation?) throws {
    guard ContinuousClock.now < end else {
      if let problem = last?.problem { throw AgentError(.verificationFailed, problem) }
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
