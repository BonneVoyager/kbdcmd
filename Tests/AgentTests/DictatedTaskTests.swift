import Testing

import AgentKit

struct DictatedTaskTests {
  @Test func spokenSearchKeepsTheAppAndAnyNoSubmitInstruction() async throws {
    let task = try await Planner.plan("Open Notes and search for quarterly report.", dictated: true)
    #expect(task.command == .workflow([.open(.notes), .native(.notes, .search("quarterly report", mode: .run))]))
    let fill = try await Planner.plan("Search Notes for quarterly report without pressing Enter.", dictated: true)
    #expect(fill.command == .native(.notes, .search("quarterly report", mode: .fillOnly)))
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Search for quarterly report.", dictated: true)
    }
  }

  @Test func spokenAppNamesResolveWithoutRewritingTheDocument() async throws {
    let list = try await Planner.plan("Open calculator and text edit.", dictated: true)
    #expect(list.command == .workflow([.open(.calculator), .open(.textEdit)]))
    let write = try await Planner.plan("Open text edit and write a text edit.", dictated: true)
    #expect(write.command == .writeTextEdit("a text edit."))
  }
}
