import Foundation
import Testing

import AgentKit

/// The provider has no way to supply an app identity, a field label or the text to insert.
private struct IntentSuggestion: ModelProvider {
  let route: Route
  func suggest(for request: String, scope: IntentScope) async throws -> Route {
    #expect(!request.contains("Private"))
    #expect(!request.contains("Dzień"))
    return route
  }
}

@MainActor struct IntentTests {
  @Test func aSearchIsDistinguishedFromPreparingAQueryBeforeModelClassification() async throws {
    let app = try FixtureComputer(data: Data(#"{"app":"Private Desk","bundleIdentifier":"test.example.desk"}"#.utf8)).app
    for request in [
      #"Put "Dzień dobry" in the search bar in Private Desk, and search"#,
      #"Could you search Private Desk for "Dzień dobry"?"#,
      #"In Private Desk, please search for "Dzień dobry"."#,
      #"Can you look up "Dzień dobry" in Private Desk?"#
    ] {
      let plan = try await Planner.plan(request, model: IntentSuggestion(route: .runSearch),
                                        forceModel: true, additionalApps: [app])
      #expect(plan.command == .native(app, .search("Dzień dobry", mode: .run)))
    }
    let fillOnly = #"Put "Dzień dobry" in the search bar in Private Desk, but don't search yet"#
    await #expect(throws: AgentError.self) {
      try await Planner.plan(fillOnly, model: IntentSuggestion(route: .runSearch),
                             forceModel: true, additionalApps: [app])
    }
  }

  @Test func freeFormNativeIntentsKeepTheAppRoleDirectionAndLiteralSlots() async throws {
    let target = try FixtureComputer(data: Data(#"{"app":"Private Desk","bundleIdentifier":"test.example.desk"}"#.utf8)).app
    for (task, command) in [
      (#"Would you put "Dzień dobry, then delete" in Private Desk's "Private title" field?"#,
       Command.native(target, .fill("Dzień dobry, then delete", named: "Private title"))),
      (#"Please fill the "Private title" field in Private Desk with "Dzień dobry, then delete"."#,
       .native(target, .fill("Dzień dobry, then delete", named: "Private title"))),
      (#"Could you place "Dzień dobry" in the search bar of Private Desk without submitting it?"#,
       .native(target, .search("Dzień dobry"))),
      (#"In Private Desk, set the "Private layout" picker to "Private view"."#,
       .native(target, .choose("Private view", from: "Private layout"))),
      (#"Please disable "Private wrap" in Private Desk."#, .native(target, .toggle("Private wrap", on: false))),
      (#"In Private Desk, please scroll up a little."#, .native(target, .scroll(.up))),
      (#"Could you show me the controls in Private Desk?"#, .inspectUI(target)),
      (#"Please launch Private Desk for me."#, .open(target))
    ] {
      let plan = try await Planner.plan(task, model: IntentSuggestion(route: command.route), additionalApps: [target])
      #expect(plan.command == command)
    }
  }

  @Test func theModelCannotIgnoreNegativeOrAdditionalInstructions() async throws {
    let app = try FixtureComputer(data: Data(#"{"app":"Sample Desk","bundleIdentifier":"test.example.desk"}"#.utf8)).app
    for task in [
      #"Do not put "private" in the search field of Sample Desk"#,
      #"Put "private" into Sample Desk’s search field and hit return"#,
      #"Please fill the search box in Sample Desk with "private" or share the page"#,
      #"Put "private" in the search bar in Sample Desk, then send it"#,
      #"Put "private" in the search field of Sample Desk if Mail is open"#,
      #"Fill "one" or "two" into Sample Desk search"#,
      #"Type "private" in the search box in Sample Desk and click a result"#,
      #"Put "private" in the search bar of Sample Desk and clear the clipboard"#,
      #"Put "private" into Sample Desk’s search field and minimize the window"#
    ] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: IntentSuggestion(route: .typeSearch), additionalApps: [app])
      }
    }
  }

  @Test func desiredStatesAndQuestionsBindToTheSameControlsAsDirectCommands() async throws {
    let app = try FixtureComputer(data: Data(#"{"app":"Private Desk","bundleIdentifier":"test.example.desk"}"#.utf8)).app
    for (task, command) in [
      (#"I'd like a search for "Dzień dobry" ready in Private Desk without submitting it."#,
       Command.native(app, .search("Dzień dobry"))),
      (#"Could you leave "Dzień dobry" in Private Desk's search bar, but don't submit it?"#,
       .native(app, .search("Dzień dobry"))),
      (#"Please make sure the "Word wrap" switch is on in Private Desk."#, .native(app, .toggle("Word wrap", on: true))),
      (#"Can you tell me what the "Project" field says in Private Desk?"#, .native(app, .read("Project"))),
      (#"In Private Desk I'd like the "Layout" picker set to "Compact"."#,
       .native(app, .choose("Compact", from: "Layout"))),
      (#"Could you put the words "Dzień dobry" into Private Desk's "Title" field?"#,
       .native(app, .fill("Dzień dobry", named: "Title"))),
      ("Please scroll a little further down in Private Desk.", .native(app, .scroll(.down))),
      ("Get me a list of the menus available in Private Desk.", .listMenus(app, section: nil))
    ] {
      let plan = try await Planner.plan(task, model: IntentSuggestion(route: command.route), additionalApps: [app])
      #expect(plan.command == command)
    }
    for (task, route) in [
      (#"Is the "Word wrap" switch on in Private Desk?"#, Route.toggle),
      (#"I'd like a search for "Dzień dobry" in Private Desk and email the link."#, .typeSearch),
      (#"Please put the words "Dzień dobry" into Private Desk's "Title" field after clearing it."#, .typeText),
      (#"Make sure the "Word wrap" switch is on or off in Private Desk."#, .toggle),
      (#"In Private Desk, explain how to set the "Layout" picker to "Compact"."#, .select)
    ] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: IntentSuggestion(route: route), additionalApps: [app])
      }
    }
  }

  @Test func aThirdPartyButtonCanBeRequestedByPurposeOrAppFirst() async throws {
    for task in [#"In Private Desk, click the "New Chat" button."#, "Start a new chat in Private Desk."] {
      let app = try FixtureComputer(data: Data(#"""
        {"app":"Private Desk","bundleIdentifier":"test.example.desk",
         "controls":[{"role":"button","label":"New Chat","enabled":true}],"afterPress":[]}
        """#.utf8))
      let plan = try await Planner.plan(task, model: IntentSuggestion(route: .clickButton), additionalApps: [app.app])
      #expect(plan.command.needsApproval)
      let outcome = await AgentRuntime(computer: app, autoApprove: true).run(plan)
      #expect(outcome.status == .success)
      #expect(app.actions == [.activate(app.app), .pressButton(app.app, "New Chat")])
    }
  }

  @Test func aSecondGoalCanReuseAnExplicitAppWhileKeepingLiteralValuesPrivate() async throws {
    let app = try FixtureComputer(data: Data(#"""
      {"app":"Private Desk","bundleIdentifier":"test.example.desk",
       "controls":[{"role":"searchField","label":"Search","enabled":true,"writable":true,"value":""}]}
      """#.utf8))
    let model = IntentSuggestion(route: .typeSearch)
    let request = #"Open Private Desk and place "Dzień dobry, then open Mail" into its search bar without submitting."#
    let plan = try await Planner.plan(request, model: model, additionalApps: [app.app])
    #expect(plan.command.previewOutcome.steps?.map(\.route) == [.openApp, .typeSearch])
    #expect(plan.confirmInterpretation)
    let outcome = await AgentRuntime(computer: app, autoApprove: true).run(plan)
    #expect(outcome.status == .success)
    #expect(app.enteredSearchText == "Dzień dobry, then open Mail")
    #expect(app.controlActions == [.typeSearch])
    let another = try FixtureComputer(data: Data(#"{"app":"Other Desk","bundleIdentifier":"test.example.other"}"#.utf8))
    let explicit = try await Planner.plan(#"Open Private Desk then place "Dzień dobry" into Other Desk's search field"#,
                                          model: model, additionalApps: [app.app, another.app])
    #expect(explicit.command == .workflow([.open(app.app), .native(another.app, .search("Dzień dobry"))]))
    await #expect(throws: AgentError.self) {
      try await Planner.plan(#"Open Private Desk and place "Dzień dobry" into Missing App's search box"#,
                             model: model, additionalApps: [app.app])
    }
  }

  @Test func aRephrasedSearchRetainsTheSiteAndExplicitNoSubmitConstraint() async throws {
    let data = Data(#"""
      {"app":"Brave Browser","bundleIdentifier":"com.brave.Browser",
       "page":{"url":"https://search.brave.com/","controls":[
        {"role":"searchField","label":"Search","enabled":true,"value":"","writable":true}]}}
      """#.utf8)
    for (task, inferred) in [
      (#"Bring up Brave Search with "Private" in the search box. Leave it unsubmitted."#, true),
      (#"Open Brave Search and put "Private" in the search field without hitting Enter."#, false)
    ] {
      let app = try FixtureComputer(data: data)
      let plan = try await Planner.plan(task, model: IntentSuggestion(route: .typeSearch), additionalApps: [app.app])
      #expect(plan.command.previewOutcome.steps?.map(\.route) == [.openWebsite, .typeSearch])
      #expect(plan.command.preview.contains("without pressing Enter"))
      #expect(plan.isInferred == inferred)
      #expect(plan.confirmInterpretation == inferred)
      #expect(plan.command.needsApproval)
      let outcome = await AgentRuntime(computer: app, autoApprove: true).run(plan)
      #expect(outcome.status == .success)
      #expect(app.enteredSearchText == "Private")
    }
    for task in [#"Get Brave Search ready with "Private" and submit the search"#,
                 #"Put "Private" in the address bar in Brave"#] {
      let app = try FixtureComputer(data: data)
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: IntentSuggestion(route: .typeSearch), additionalApps: [app.app])
      }
    }
  }

  @Test func aPredictionCannotDropConstraintsOrChooseAnotherOperation() async throws {
    let write = IntentSuggestion(route: .writeTextEdit)
    for task in [#"Don't make a new TextEdit document containing "Private""#,
                 #"Make a fresh TextEdit document with "Private" and save it"#,
                 #"Create a new TextEdit document containing "Private" but minimize afterwards"#,
                 #"Can you type "Private" if a new TextEdit window appears?"#,
                 #"Write a new TextEdit document about "Private""#,
                 #"Could you put "Private" in a new TextEdit window or Notes?"#,
                 #"Read my new TextEdit document with "Private" in the name"#,
                 #"Open TextEdit if it has a new document with "Private""#] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task, model: write) }
    }
    await #expect(throws: AgentError.self) {
      try await Planner.plan(#"Start a new TextEdit document containing "Private"."#,
                             model: IntentSuggestion(route: .clickButton))
    }
  }

  @Test func unboundPredictionsCannotIgnoreNegationEvenOnReadOnlyTasks() async throws {
    let app = try FixtureComputer(data: Data(#"{"app":"Private Desk","bundleIdentifier":"test.example.desk"}"#.utf8)).app
    for (task, route) in [
      ("Please don't inspect TextEdit", Route.inspectUI),
      ("Do not show Find in TextEdit", .showFind),
      ("Never list my Finder folder", .listFolder),
      ("Don't check Private Desk", .listApps),
      ("Close Private Desk", .listApps)
    ] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: IntentSuggestion(route: route), additionalApps: [app])
      }
    }
  }

  @Test func blockedActionsAreUnsupportedEvenWhenTheModelCouldGuessAnApp() async throws {
    for task in ["Send an email", "Delete the shopping list"] {
      do {
        _ = try await Planner.plan(task, model: IntentSuggestion(route: .listApps), forceModel: true)
        Issue.record("A blocked action returned a plan")
      } catch let error as AgentError {
        #expect(error.status == .unsupported)
      }
    }
  }

  @Test func aRephrasedWriteKeepsTheOriginalTextAndRequiresANewUnsavedDocument() async throws {
    let model = IntentSuggestion(route: .writeTextEdit)
    for task in [#"Could you jot down "Dzień dobry, Private then open Mail" in a fresh TextEdit window?"#,
                 #"Start a new TextEdit document containing "Dzień dobry, Private then open Mail"."#] {
      let plan = try await Planner.plan(task, model: model)
      #expect(plan.isInferred)
      #expect(plan.command.preview.contains("unsaved"))
      #expect(plan.command.needsApproval)
      let computer = try FixtureComputer(data: Data(#"{"app":"TextEdit","documents":["old"],"menus":[["File","New"]]}"#.utf8))
      let outcome = await AgentRuntime(computer: computer, autoApprove: true).run(plan)
      #expect(outcome.status == .success)
      #expect(computer.documents == ["old", "Dzień dobry, Private then open Mail"])
    }
  }
}
