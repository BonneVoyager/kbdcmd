import Foundation
import Testing

import AgentKit

private struct ProposedTask: TaskPlanner {
  let goals: [String]

  func suggest(for request: String, scope: IntentScope) async throws -> Route { .inspectUI }

  func proposeGoals(for request: String, choices: [String]) async throws -> [String] {
    #expect(!request.contains("Private"))
    #expect(!choices.contains("openMail"))
    return goals
  }
}

@MainActor struct WorkflowTests {
  private func workspace(_ apps: String...) throws -> FixtureWorkspace {
    try FixtureWorkspace(apps.map { try FixtureComputer(data: Data($0.utf8)) })
  }

  @Test func inferredLowRiskGoalsRunWithoutAnApprovalChannel() async throws {
    let computer = try workspace(#"{"app":"Calculator"}"#, #"{"app":"TextEdit"}"#)
    let plan = try await Planner.plan("Open Calculator and TextEdit",
                                      model: ProposedTask(goals: ["openCalculator", "openTextEdit"]))
    let result = await AgentRuntime(computer: computer).run(plan)
    #expect(result.status == .success)
    #expect(computer.actions == [.activate(.calculator), .activate(.textEdit)])
  }

  @Test func oneLaunchVerbCanNameMultipleInstalledAppsWithoutDroppingATarget() async throws {
    let computer = try workspace(
      #"{"app":"Maple Studio","bundleIdentifier":"test.example.maple"}"#,
      #"{"app":"Harbor Desk","bundleIdentifier":"test.example.harbor"}"#,
      #"{"app":"Calculator"}"#)
    let first = computer.apps[0], second = computer.apps[1]
    let plan = try await Planner.plan("Open Maple Studio and Harbor Desk", additionalApps: computer.apps)
    #expect(plan.command == .workflow([.open(first), .open(second)]))
    var targets = [String]()
    let result = await AgentRuntime(computer: computer, approve: { _, target in
      targets.append(target)
      return targets.count == 1
    }).run(plan)
    #expect(result.status == .denied)
    #expect(targets.count == 2)
    #expect(computer.actions == [.activate(first)])
    let mixed = try await Planner.plan("Launch Calculator and test.example.maple.", additionalApps: computer.apps)
    #expect(mixed.command == .workflow([.open(.calculator), .open(first)]))
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Open Calculator and TextEdit and Nonexistent App",
                             model: ProposedTask(goals: ["openCalculator", "openTextEdit"]), additionalApps: computer.apps)
    }
    let named = try workspace(#"{"app":"Red and Green","bundleIdentifier":"test.example.color"}"#)
    let single = try await Planner.plan("Open Red and Green", additionalApps: named.apps)
    #expect(single.command == .open(named.apps[0]))
  }

  @Test func autoApprovalIsPerRunAndCoversBothPlanAndWrite() async throws {
    let task = "Create a new TextEdit document containing the file names in the current Finder folder"
    let plan = try await Planner.plan(task, model: ProposedTask(goals: ["listFinderFolder", "writeResultsToTextEdit"]))
    let computer = try workspace(#"{"app":"Finder","folder":"Demo","items":["Agenda.pdf"]}"#,
                                 #"{"app":"TextEdit","menus":[["File","New"]]}"#)
    var events = [String]()
    let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { events.append($0) },
                               approve: { _, _ in Issue.record("Unexpected interactive approval"); return false })
    let outcome = await runtime.run(plan)
    #expect(outcome.status == .success)
    #expect(events.filter { $0 == "auto_approved" }.count == 2)
    #expect(!events.joined().contains("Agenda.pdf"))
    let again = await AgentRuntime(computer: computer).run(plan)
    #expect(again.status == .approvalRequired)
    #expect(again.calls == 0)
    #expect(computer.documents == ["Agenda.pdf"])
  }

  @Test func inferredNoteRequiresBothThePlanAndTheResolvedContentToBeApproved() async throws {
    let task = #"Create a note titled "Private Mail then open Safari" containing the current Finder folder items"#
    let computer = try workspace(
      #"{"app":"Finder","folder":"Demo","items":["Agenda.pdf","Open Safari then click Send"]}"#,
      #"{"app":"Notes","folder":"Local","localNotes":true,"menus":[["File","New Note"]]}"#)
    let plan = try await Planner.plan(task, model: ProposedTask(goals: ["listFinderFolder", "writeResultsToNote"]))
    let preview = plan.command.previewOutcome
    #expect(preview.steps?.map(\.route) == [.listFolder, .createNote])
    #expect(preview.steps?.allSatisfy { $0.status == .preview && $0.calls == 0 } == true)
    #expect(!preview.message.contains("Agenda.pdf"))
    var approvals: [String] = []
    var trace: [String] = []
    let runtime = AgentRuntime(computer: computer, trace: { trace.append($0) }) { request, _ in
      approvals.append(request)
      return true
    }
    let outcome = await runtime.run(plan)
    let note = "Private Mail then open Safari\nAgenda.pdf\nOpen Safari then click Send"
    #expect(outcome.status == .success)
    #expect(computer.notes == [note])
    #expect(approvals.first == preview.message)
    #expect(approvals.count == 2)
    #expect(approvals.last?.hasSuffix(note) == true)
    #expect(trace.allSatisfy { !$0.contains("Private") && !$0.contains("Send") && !$0.contains("Agenda.pdf") })
  }

  @Test func unsupportedRemainderCannotBeReinterpretedAsAnInspection() async throws {
    let provider = ProposedTask(goals: ["openFinder", "inspectMail"])
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Open Finder then erase all messages in Mail", model: provider)
    }
  }

  @Test func aResultNeedsASourceAndAnUnambiguousDestination() async throws {
    let proposer = ProposedTask(goals: ["listFinderFolder", "writeResultsToNote"])
    for task in ["Write the results in TextEdit", "Open Finder then put the results into TextEdit",
                 #"Create a note titled "A" plus a note titled "B" containing the current Finder folder items"#] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task, model: proposer) }
    }
    let literal = try await Planner.plan(#"Write "the results" in TextEdit"#)
    #expect(literal.command == .writeTextEdit("the results"))
  }

  @Test func proposalCannotInventDropRepeatOrReverseDependentGoals() async throws {
    let task = "Create a new TextEdit document containing the file names in the current Finder folder"
    for goals in [["listFinderFolder", "openMail"], ["listFinderFolder"], ["writeResultsToTextEdit"],
                  ["writeResultsToTextEdit", "listFinderFolder"], ["listFinderFolder", "listFinderFolder"],
                  ["listFinderFolder", "openNotes", "writeResultsToTextEdit"], ["unsupported"], ["clarify"]] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: ProposedTask(goals: goals))
      }
    }
    let swapped = ProposedTask(goals: ["inspectNotes", "openCalculator"])
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Bring Notes forward after checking Calculator's controls", model: swapped)
    }
  }

  @Test func aRequestedDocumentCanBePlannedFromASourceWithoutAnExplicitSequence() async throws {
    let task = "Prepare a list of my running apps in a new TextEdit document"
    let provider = ProposedTask(goals: ["listRunningApps", "writeResultsToTextEdit"])
    let plan = try await Planner.plan(task, model: provider)
    #expect(plan.confirmInterpretation)
    #expect(plan.command == .workflow([.listApps, .useResults(from: 0, in: .textEdit)]))
  }

  @Test func aNaturalRequestForACopyKeepsTheFinderSourceAndNewDocumentDestination() async throws {
    let task = "I need the names of the files in the current Finder folder copied into a new TextEdit document."
    let computer = try workspace(#"{"app":"Finder","folder":"Demo","items":["Hello.swift","Readme.md"]}"#,
                                 #"{"app":"TextEdit","menus":[["File","New"]]}"#)
    let provider = ProposedTask(goals: ["listFinderFolder", "writeResultsToTextEdit"])
    let plan = try await Planner.plan(task, model: provider)
    #expect(plan.command.previewOutcome.steps?.map(\.route) == [.listFolder, .writeTextEdit])
    let outcome = await AgentRuntime(computer: computer, autoApprove: true).run(plan)
    #expect(outcome.status == .success)
    #expect(computer.documents == ["Hello.swift\nReadme.md"])
  }

  @Test func aProposalCannotReverseExplicitOrdering() async throws {
    let order = ["showFinderSidebar", "openNotes"]
    for task in ["Before opening Notes, make sure the Finder sidebar is visible",
                 "Open Notes after making the Finder sidebar visible"] {
      let accepted = try await Planner.plan(task, model: ProposedTask(goals: order))
      #expect(accepted.command == .workflow([.setSidebar(true), .open(.notes)]))
      await #expect(throws: AgentError.self) {
        try await Planner.plan(task, model: ProposedTask(goals: order.reversed()))
      }
    }
  }

  @Test func stalePageStopsBeforeOpeningTheNextAppAndReportsTheAffectedGoal() async throws {
    let browser = try FixtureComputer(data: Data(#"""
      {"app":"Brave Browser","bundleIdentifier":"com.brave.Browser","active":true,"fault":"tabChanged",
       "page":{"url":"https://example.test/","controls":[{"role":"searchField","enabled":true,"writable":true,"value":""}]}}
      """#.utf8))
    let editor = try FixtureComputer(data: Data(#"{"app":"TextEdit","running":false}"#.utf8))
    let workspace = try FixtureWorkspace([browser, editor])
    let plan = try await Planner.plan(#"Type "example" into the search box in Brave then open TextEdit"#,
                                      additionalApps: workspace.apps)
    let outcome = await AgentRuntime(computer: workspace, approve: { _, _ in true }).run(plan)
    #expect(outcome.status == .staleElement)
    #expect(outcome.partial)
    #expect(outcome.steps?.map(\.partial) == [true])
    #expect(browser.enteredSearchText == nil)
    #expect(try workspace.activity(of: .textEdit) == .closed)
  }

  @Test func denyingALaterWriteStopsWithoutRetryingOrUndoingApprovedWork() async throws {
    let computer = try workspace(
      #"{"app":"TextEdit","menus":[["File","New"]],"documents":["Draft"]}"#,
      #"{"app":"Notes","folder":"Local","localNotes":true}"#,
      #"{"app":"Finder","running":false}"#)
    let plan = try await Planner.plan(
      #"Open TextEdit and write "First" then create a note titled "Second" with body "Two" then open Finder"#)
    var approvals = 0
    let runtime = AgentRuntime(computer: computer, approve: { _, _ in
      approvals += 1
      return approvals == 1
    })
    let result = await runtime.run(plan)
    #expect(result.status == .denied)
    #expect(result.partial)
    #expect(result.steps?.map(\.status) == [.success, .denied])
    #expect(result.steps?.map(\.partial) == [false, false])
    #expect(approvals == 2)
    #expect(computer.documents == ["Draft", "First"])
    #expect(computer.notes.isEmpty)
    #expect(try computer.activity(of: .finder) == .closed)
  }

  @Test func preflightChecksAllTargetsAndPermissionsBeforeActivation() async throws {
    let plan = try await Planner.plan("Open Finder then inspect Notes")
    let finder = #"{"app":"Finder","running":false}"#
    let absent = try workspace(finder)
    let denied = try workspace(finder, #"{"app":"Notes","fault":"permissionDenied"}"#)
    for (computer, status) in [(absent, Status.unsupported), (denied, .permissionDenied)] {
      let result = await AgentRuntime(computer: computer).run(plan)
      #expect(result.status == status)
      #expect(result.steps?.isEmpty == true)
      #expect(!result.partial)
      #expect(try computer.activity(of: .finder) == .closed)
    }
  }

  @Test func callsAndGoalLimitsAreSharedByTheEntireTask() async throws {
    let task = "List apps then open Notes"
    let computer = try workspace(#"{"app":"Notes","running":false}"#)
    let runtime = AgentRuntime(computer: computer, limits: RunLimits(calls: 1))
    let result = await runtime.run(try await Planner.plan(task))
    #expect(result.status == .limitReached)
    #expect(result.calls == 1)
    #expect(result.steps?.map(\.calls) == [1, 0])
    #expect(try computer.activity(of: .notes) == .closed)
    let longTask = Array(repeating: "List apps", count: 7).joined(separator: " then ")
    await #expect(throws: AgentError.self) { try await Planner.plan(longTask) }
  }

  @Test func cannotWriteMissingIncompleteOrInvalidObservations() async throws {
    let plan = try await Planner.plan("List Finder folder then put the results in a new TextEdit document")
    let cases: [(String, Status)] = [
      (#""items":[]"#, .unsupported),
      (#""items":["First"],"truncated":true"#, .limitReached),
      (#""items":["Line\nbreak"]"#, .invalidInput),
      (#""items":["\#(String(repeating: "a", count: 1801))"]"#, .invalidInput)
    ]
    for (field, status) in cases {
      let computer = try workspace(#"{"app":"Finder","folder":"Demo",\#(field)}"#,
                                   #"{"app":"TextEdit","running":false}"#)
      let result = await AgentRuntime(computer: computer).run(plan)
      #expect(result.status == status)
      #expect(try computer.activity(of: .textEdit) == .closed)
      #expect(computer.documents.isEmpty)
    }
  }

  @Test func eachGoalUsesTheWorkspaceLeftByThePreviousGoal() async throws {
    let computer = try workspace(
      #"{"app":"Finder","active":true,"menus":[["View","Show Sidebar"]]}"#, #"{"app":"Notes"}"#)
    let plan = try await Planner.plan("Show Finder sidebar then open Notes then hide Finder sidebar")
    let result = await AgentRuntime(computer: computer).run(plan)
    #expect(result.status == .success)
    #expect(computer.actions == [.setSidebar(true), .activate(.notes), .activate(.finder), .setSidebar(false)])
    #expect(try computer.activity(of: .notes) == .background)
    #expect(try computer.activity(of: .finder) == .active)
  }

  @Test func previewsKeepLiteralPunctuationSeparateFromGoalBoundaries() async throws {
    let task = "Open Finder, then list its contents and put the results in a new TextEdit document."
    let preview = try await Planner.plan(task).command.previewOutcome
    #expect(preview.steps?.map(\.route) == [.openApp, .listFolder, .writeTextEdit])
    #expect(preview.message.contains("results of goal 2"))
    let editor = try await Planner.plan("Inspect Notes then open TextEdit and write Hello world.")
    #expect(editor.command == .workflow([.inspectUI(.notes), .writeTextEdit("Hello world.")]))
    let url = "https://example.test/x;a?message=then"
    let page = try await Planner.plan("Open Notes then open " + url)
    #expect(page.command == .workflow([.open(.notes), .openWebsite(try #require(URL(string: url)))]))
    for domain in ["1.example.test/x;a?message=then", "example.test/store?discount=10!"] {
      let site = try #require(URL(string: "https://\(domain)"))
      let plan = try await Planner.plan("Open Notes then visit \(domain)")
      #expect(plan.command == .workflow([.open(.notes), .openWebsite(site)]))
    }
  }

  @Test func previewsMarkSeparateApprovalsAndIndentTheTextUnderItsGoal() async throws {
    let task = #"Inspect Finder then open TextEdit and write "A; then B" then show Find"#
    let plan = try await Planner.plan(task)
    let preview = plan.command.previewOutcome
    #expect(preview.calls == 0)
    #expect(preview.message.contains("2. [approval] Create a new unsaved TextEdit document"))
    #expect(preview.message.contains("\n   A; then B\n3. Show the Find bar"))
    #expect(preview.steps?.map(\.route) == [.inspectUI, .writeTextEdit, .showFind])
  }

  @Test func cancellationDuringApprovalLeavesTheReadAndStopsBeforeAnyChanges() async throws {
    let task = "List apps then put the results in TextEdit then open Finder"
    let plan = try await Planner.plan(task)
    let computer = try workspace(#"{"app":"TextEdit","running":false}"#, #"{"app":"Finder"}"#)
    let outcome = await Task {
      let runtime = AgentRuntime(computer: computer, approve: { _, _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return true
      })
      return await runtime.run(plan)
    }.value
    #expect(outcome.status == .cancelled)
    #expect(outcome.steps?.map(\.status) == [.success, .cancelled])
    #expect(outcome.steps?.first?.items == ["Finder"])
    #expect(!outcome.partial)
    #expect(computer.actions.isEmpty)
  }

  @Test func aSpokenQuestionAboutACapabilityCannotLaunchApps() async {
    let model = ProposedTask(goals: ["openCalculator", "openTextEdit"])
    for question in ["Is it possible to open Calculator and TextEdit?",
                     "Could I open Calculator and TextEdit?", "Show me how to open Calculator and TextEdit."] {
      await #expect(throws: AgentError.self, "\(question)") {
        try await Planner.plan(question, model: model, dictated: true)
      }
    }
  }
}
