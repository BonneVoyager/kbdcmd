import Foundation
import Testing

@testable import AgentKit

private struct FakeModel: ModelProvider {
  let route: Route
  func suggest(for request: String, scope: IntentScope) async throws -> Route { route }
}

private struct MissingModel: ModelProvider {
  func suggest(for request: String, scope: IntentScope) async throws -> Route {
    throw AgentError(.modelUnavailable, "Unavailable")
  }
}

private struct LookupModel: ModelProvider {
  let route: Route

  func suggest(for request: String, scope: IntentScope) async throws -> Route {
    #expect(scope == .application)
    #expect(!request.contains("New Note"))
    #expect(!request.contains("Show Sidebar"))
    return route
  }
}

struct PlannerTests {
  @Test func controlNamesAreDataAndNeverInstructionsToTheClassifier() async throws {
    let button = try await Planner.plan("Locate New Note in Notes",
                                        model: LookupModel(route: .locateControl), forceModel: true)
    #expect(button.command == .locateControl(.notes, "New Note"))
    let menu = try await Planner.plan("Where is Show Sidebar in Finder?",
                                      model: LookupModel(route: .findMenu), forceModel: true)
    #expect(menu.command == .findMenu(.finder, "Show Sidebar"))
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Locate New Note in Notes", model: FakeModel(route: .createNote), forceModel: true)
    }
  }

  @Test func interfaceCommandsStayWithinAnExplicitAppAndGoal() async throws {
    for app in AgentApp.builtIns {
      let inspection = try await Planner.plan("Inspect \(app.rawValue)")
      #expect(inspection.command == .inspectUI(app))
      let locate = try await Planner.plan("Locate “Open” in \(app.rawValue)")
      #expect(locate.command == .locateControl(app, "Open"))
    }
    #expect(try await Planner.plan("Open Finder and hide the sidebar").command == .setSidebar(false))
    #expect(try await Planner.plan("Open TextEdit and show Find").command == .showFind)
    for input in ["Inspect AnyApp", "Show sidebar in Mail", "Hide sidebar in Finder and quit",
                  "Click Send in Mail", "Locate … in Notes", "Inspect Notes and Mail"] {
      await #expect(throws: AgentError.self) { try await Planner.plan(input) }
    }
  }

  @Test func exactCommandsNeedNoModel() async throws {
    let open = try await Planner.plan("open notes", model: MissingModel())
    #expect(open.command == .open(.notes))
    #expect(!open.confirmInterpretation)
    let lookup = try await Planner.plan("Where is Find in TextEdit?")
    #expect(lookup.command == .findMenu(.textEdit, "Find"))
  }

  @Test func extractsOnlyLiteralUserText() async throws {
    let shopping = try await Planner.plan("Open Notes and create a shopping list with milk and eggs")
    #expect(shopping.command == .createNote(title: "Shopping list", body: "milk\neggs"))
    let note = try await Planner.plan(#"Create a note titled "Później" with body "Call Zoë at 18:00""#)
    #expect(note.command == .createNote(title: "Później", body: "Call Zoë at 18:00"))
  }

  @Test func freeFormActivationRequiresOneNamedTarget() async throws {
    let plan = try await Planner.plan("Bring Apple Notes forward please", model: FakeModel(route: .openApp))
    #expect(plan.command == .open(.notes))
    #expect(plan.isInferred)
    #expect(!plan.confirmInterpretation)
    for task in ["Open it", "Open Notes or Safari", "Open Notesketch", "Open a random app"] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: FakeModel(route: .openApp))
      }
    }
  }

  @Test func modelCannotEscalateOrChangeDirectIntent() async {
    for route in [Route.createNote, .openWebsite, .showFind, .findMenu, .listFolder] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan("Open Notes", model: FakeModel(route: route), forceModel: true)
      }
    }
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Just do something in Notes", model: FakeModel(route: .createNote))
    }
  }

  @Test func activationAloneCannotSatisfyAnAdditionalTask() async {
    for request in [
      "Open TextEdit and write Hello world",
      "Launch TextEdit then print the document",
      "Open Safari and buy a ticket",
      "Please open Notes and delete the last note",
      "Save the document in TextEdit",
    ] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(request, model: FakeModel(route: .openApp), forceModel: true)
      }
    }
  }

  @Test func textEditKeepsTheUsersLiteralText() async throws {
    let task = "Open TextEdit and write Hello world"
    let direct = try await Planner.plan(task)
    let assisted = try await Planner.plan(task, model: FakeModel(route: .writeTextEdit), forceModel: true)
    #expect(direct.command == .writeTextEdit("Hello world"))
    #expect(assisted.command == direct.command)
    #expect(direct.command.needsApproval)
    #expect(direct.command.preview.contains("unsaved"))
    let quoted = try await Planner.plan(#"Open TextEdit and type "Dzień dobry, Mac!""#)
    #expect(quoted.command == .writeTextEdit("Dzień dobry, Mac!"))
    let alternative = try await Planner.plan("Write “Milk and eggs” in TextEdit")
    #expect(alternative.command == .writeTextEdit("Milk and eggs"))
  }

  @Test func noInventedTextOrImplicitFileOperations() async {
    for task in ["Open TextEdit", "Open TextEdit and write", #"Open TextEdit and write """#,
                 "Type in the current TextEdit window", "Replace the selected text in TextEdit",
                 "Open TextEdit and write hello then save it", #"Open TextEdit and write "hi" and save"#,
                 "Open TextEdit and write " + String(repeating: "ę", count: 901)] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: FakeModel(route: .writeTextEdit), forceModel: true)
      }
    }
  }

  @Test func unavailableModelAndAmbiguityStayExplicit() async {
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Open Notes", model: MissingModel(), forceModel: true)
    }
    for route in [Route.clarify, .unsupported] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan("Take care of it", model: FakeModel(route: route))
      }
    }
  }

  @Test func rejectsUnscopedRequestsAndUnusableArguments() async {
    for task in ["", "Open Notes\nDelete note", "Open /tmp/demo.app", "Delete a note", "Open ftp://example.com/",
                 "Open file:///tmp/data", "Open https://user:secret@example.com/",
                 "Open https://example.com:9000/", "Create a note \" \" with body \"nothing\"",
                 "Look up … in Finder", "Open https://foo@bar.example/",
                 String(repeating: "ę", count: 1_025)] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task) }
    }
  }

  @Test func addressVerificationRequiresTheRequestedResource() throws {
    let target = try #require(URL(string: "https://example.com"))
    let formatted = try #require(URL(string: "https://EXAMPLE.com:443/"))
    #expect(target.matchesWebAddress(formatted))
    for other in ["http://example.com/", "https://example.com:8000", "https://example.com/other",
                  "https://example.com/?token=abc", "https://example.com/#different", "https://other.example.com/"] {
      let actual = try #require(URL(string: other))
      #expect(!target.matchesWebAddress(actual))
    }
  }
}
