import Foundation
import Testing

@testable import AgentKit

private struct ButtonModel: ModelProvider, StepPlanner {
  let suggestion: Route
  var choice: UIAction?

  func suggest(for request: String, scope: IntentScope) async throws -> Route {
    #expect(scope == .application)
    #expect(!request.contains("New Chat"))
    #expect(!request.contains("Sample App"))
    #expect(!request.contains("org.example"))
    return suggestion
  }

  @MainActor func nextStep(for context: DecisionContext) async throws -> UIAction {
    #expect(!String(describing: context).contains("New Chat"))
    #expect(!String(describing: context).contains("Sample App"))
    #expect(!String(describing: context).contains("org.example"))
    return choice ?? context.options[0]
  }
}

@MainActor struct ButtonTests {
  private func application(_ name: String = "Sample App", id: String = "org.example.Sample") throws -> AgentApp {
    try #require(AgentApp.thirdParty(name: name, identifier: id))
  }

  private func fixture(_ extra: String = "", controls: String = #"{"role":"button","label":"New Chat","enabled":true}"#) throws -> FixtureComputer {
    try FixtureComputer(data: Data(#"""
      {"app":"Sample App","bundleIdentifier":"org.example.Sample","controls":[\#(controls)],"afterPress":[{"role":"editor"}]\#(extra)}
      """#.utf8))
  }

  @Test func appLookupIsExplicitAndExact() async throws {
    let app = try application()
    for name in ["sAMple App", "org.example.Sample"] {
      #expect(try await Planner.plan("Open \(name)", additionalApps: [app]).command == .open(app))
      #expect(try await Planner.plan("Inspect \(name)", additionalApps: [app]).command == .inspectUI(app))
      #expect(try await Planner.plan("Locate Find in \(name)", additionalApps: [app]).command == .locateControl(app, "Find"))
      #expect(try await Planner.plan("Where is Copy in \(name)?", additionalApps: [app]).command == .findMenu(app, "Copy"))
    }
    #expect(Command.open(app).needsApproval)
    #expect(!Command.open(.notes).needsApproval)
    // A list is a workflow of individually resolved apps, never a partial match.
    #expect(try AgentApp.resolve("Sample App and Notes", additionalApps: [app]) == nil)
    #expect(try await Planner.plan("Open Sample App and Notes", additionalApps: [app]).command ==
      .workflow([.open(app), .open(.notes)]))
    for name in ["Sample", "Sample App and Notes Helper", "/Applications/Sample App.app", "org.example.Other"] {
      await #expect(throws: AgentError.self) { try await Planner.plan("Open \(name)", additionalApps: [app]) }
    }
    let second = try application(id: "org.example.Second")
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Inspect Sample App", additionalApps: [app, second])
    }
    #expect(try await Planner.plan("Inspect org.example.Second", additionalApps: [app, second]).command == .inspectUI(second))
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Inspect Sample App", additionalApps: [app, try application("Copy")])
    }
    #expect(AgentApp.thirdParty(name: "Spoof", identifier: "com.apple.Notes") == nil)
    #expect(AgentApp.thirdParty(name: "Notes", identifier: "org.example.SomeApp") == nil)
    #expect(AgentApp.thirdParty(name: "../Sample", identifier: "org.example.Sample") == nil)
    #expect(AgentApp.thirdParty(name: "Sample", identifier: "org.example.Sample\n") == nil)
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Inspect Notes Helper", model: ButtonModel(suggestion: .inspectUI))
    }
  }

  @Test func clickRequiresAnExactLiteralRequest() async throws {
    let app = try application()
    for request in [#"Click "New Chat" in Sample App"#, "Click the “New Chat” button in Sample App",
                    "Press New Chat in org.example.Sample"] {
      let model = ButtonModel(suggestion: .clickButton)
      let plan = try await Planner.plan(request, model: model, forceModel: true, additionalApps: [app])
      #expect(plan.command == .clickButton(app, "New Chat"))
      #expect(plan.command.needsApproval)
    }
    #expect(try await Planner.plan(#"Click "Zoom In" in Preview"#).command == .clickButton(.preview, "Zoom In"))
    #expect(try await Planner.plan("Click Zoom In in Preview").command == .clickButton(.preview, "Zoom In"))
    #expect(try await Planner.plan("Click on the Zoom In button in Preview").command == .clickButton(.preview, "Zoom In"))
    #expect(try await Planner.plan("Click 7 in Calculator").command == .clickButton(.calculator, "7"))
    for request in ["Click Send in Mail", "Click Delete… in Notes", "Click Allow in System Settings",
                    "Click 123,456 in Finder and then delete", "Click Save in TextEdit", "Click Run Script in Finder",
                    "Click Find then Click Next in Preview", #"Click "" in Notes"#, "Click at 20,30 in Notes",
                    "Click any button", "Click Play in Sample", "Click the first button in Sample App"] {
      await #expect(throws: AgentError.self) { try await Planner.plan(request, additionalApps: [app]) }
    }
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Do something in Notes", model: ButtonModel(suggestion: .clickButton))
    }
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Locate Find in Notes", model: ButtonModel(suggestion: .clickButton), forceModel: true)
    }
  }

  @Test func pressBindsNamedTargetAndActivatesOnlyAfterApproval() async throws {
    let computer = try fixture()
    let app = try application()
    let model = ButtonModel(suggestion: .clickButton)
    let plan = try await Planner.plan("Click New Chat in Sample App", model: model, forceModel: true, additionalApps: [computer.app])
    var approvals = 0
    var events: [String] = []
    let runtime = AgentRuntime(computer: computer, stepPlanner: model, trace: { events.append($0) }) { request, target in
      #expect(request.contains("New Chat"))
      #expect(target.contains(app.rawValue))
      #expect(target.contains(app.identifier))
      #expect(computer.actions.isEmpty)
      approvals += 1
      return true
    }
    let result = await runtime.run(plan)
    #expect(approvals == 1)
    #expect(result.status == .success)
    #expect(result.decisions == [.activate, .pressButton])
    #expect(computer.actions == [.activate(app), .pressButton(app, "New Chat")])
    #expect(!events.joined().contains("New Chat"))
    #expect(!events.joined().contains("Sample App"))
    #expect(!events.joined().contains(app.identifier))
  }

  @Test func refusalAndNoninteractivePressLeaveTheAppUntouched() async throws {
    let app = try application()
    for request in ["Open Sample App", "Click New Chat in Sample App"] {
      let computer = try fixture()
      let plan = try await Planner.plan(request, additionalApps: [app])
      let denied = await AgentRuntime(computer: computer, approve: { _, _ in false }).run(plan)
      let unattended = await AgentRuntime(computer: computer).run(plan)
      #expect(denied.status == .denied)
      #expect(unattended.status == .approvalRequired)
      #expect(!denied.partial)
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func openingAClosedAppNeverAuthorizesTheButton() async throws {
    let app = try application()
    let plan = try await Planner.plan(#"Open Sample App and click "New Chat""#, additionalApps: [app])
    #expect(plan.command == .clickButton(app, "New Chat", openIfNeeded: true))
    for permitted in 0...2 {
      let computer = try fixture(#","running":false"#)
      var approvals = 0
      let runtime = AgentRuntime(computer: computer, approve: { request, target in
        #expect(target.contains(app.identifier))
        #expect(request.contains("New Chat"))
        approvals += 1
        return approvals <= permitted
      })
      let result = await runtime.run(plan)
      #expect(result.status == (permitted == 2 ? .success : .denied))
      #expect(approvals == min(permitted + 1, 2))
      let expected: [Change] = [.activate(app), .pressButton(app, "New Chat")]
      #expect(computer.actions == Array(expected.prefix(permitted)))
      #expect(result.partial == (permitted == 1))
    }
  }

  @Test func onlyObservedButtonStateChangesCountAsEvidence() {
    let initial = ButtonTarget.State(label: "Play", enabled: true, expanded: false, selected: false)
    #expect(!initial.changed(from: initial))
    #expect(!ButtonTarget.State(label: nil, enabled: nil).changed(from: initial))
    #expect(!ButtonTarget.State(label: "Play", enabled: true).changed(from: initial))
    #expect(ButtonTarget.State(label: "Pause", enabled: true).changed(from: initial))
    #expect(ButtonTarget.State(label: "Play", enabled: false).changed(from: initial))
    #expect(ButtonTarget.State(label: "Play", enabled: true, expanded: true).changed(from: initial))
    #expect(ButtonTarget.State(label: "Play", enabled: true, selected: true).changed(from: initial))
  }

  @Test func ambiguousDisabledHiddenOrNonbuttonTargetsAreNotActionable() async throws {
    let button = #"{"role":"button","label":"New Chat","enabled":true}"#
    let disabled = #"{"role":"button","label":"New Chat","enabled":false}"#
    let plan = try await Planner.plan("Click New Chat in Sample App", additionalApps: [application()])
    for (controls, status) in [
      (button + "," + disabled, Status.ambiguousTarget), (disabled, .unsupported),
      (#"{"role":"button","label":"New Chat"}"#, .unsupported),
      (#"{"role":"button","label":"New Chat…","enabled":true}"#, .unsupported),
      (#"{"role":"textField","label":"New Chat","enabled":true}"#, .unsupported),
      (#"{"role":"secureTextField","label":"New Chat","enabled":true}"#, .unsupported),
    ] {
      let computer = try fixture(controls: controls)
      let result = await AgentRuntime(computer: computer).run(plan)
      #expect(result.status == status)
      #expect(computer.actions.isEmpty)
    }
    for (extra, status) in [
      (#","running":false"#, Status.unsupported), (#","truncated":true"#, .limitReached),
      (#","dialog":true"#, .unsupported), (#","fault":"permissionDenied""#, .permissionDenied),
    ] {
      let computer = try fixture(extra)
      let result = await AgentRuntime(computer: computer).run(plan)
      #expect(result.status == status)
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func noRetriesAfterStaleApprovalOrAnUnconfirmedPress() async throws {
    let app = try application()
    let plan = try await Planner.plan("Click New Chat in Sample App", additionalApps: [app])
    for (fault, status) in [("stale", Status.staleElement), ("noEffect", .verificationFailed)] {
      let computer = try fixture(#","active":true,"fault":"\#(fault)""#)
      let result = await AgentRuntime(computer: computer, approve: { _, _ in true }).run(plan)
      #expect(result.status == status)
      #expect(computer.actions == (fault == "stale" ? [] : [.pressButton(app, "New Chat")]))
      if fault == "noEffect" { #expect(result.partial) }
    }
  }

  @Test func preparedButtonExpiresEvenWhenAnotherPressLeavesTheLabelInPlace() throws {
    let computer = try fixture(#","active":true,"fault":"noEffect""#)
    let action = Change.pressButton(computer.app, "New Chat")
    let pending = try computer.prepare(action)
    let first = try computer.prepare(action)
    try first.perform()
    #expect(throws: AgentError.self) { try pending.perform() }
    #expect(throws: AgentError.self) { try first.perform() }
    #expect(computer.actions == [action])
  }

  @Test func hiddenDuplicatesBeyondTheDisplayLimitStillPreventAPress() async throws {
    let match = #"{"role":"button","label":"New Chat","enabled":true}"#
    let others = Array(repeating: #"{"role":"button","label":"Other","enabled":true}"#, count: InterfaceSummary.limit)
    let computer = try fixture(controls: ([match] + others + [match]).joined(separator: ","))
    let plan = try await Planner.plan("Click New Chat in Sample App", additionalApps: [computer.app])
    let result = await AgentRuntime(computer: computer).run(plan)
    #expect(result.status == .ambiguousTarget)
    #expect(computer.actions.isEmpty)
  }

  @Test func modelCannotChooseAnotherActionAndAToolCannotSkipValidation() async throws {
    let computer = try fixture(#","active":true"#)
    let app = try application()
    let plan = try await Planner.plan("Click New Chat in Sample App", additionalApps: [app])
    let model = ButtonModel(suggestion: .clickButton, choice: .newNote)
    let result = await AgentRuntime(computer: computer, stepPlanner: model, approve: { _, _ in true }).run(plan)
    #expect(result.status == .verificationFailed)
    #expect(computer.actions.isEmpty)
    #expect(throws: AgentError.self) { try computer.prepare(.pressButton(app, "Send")) }
    #expect(throws: AgentError.self) { try computer.prepare(.pressButton(.mail, "New Chat")) }
  }
}
