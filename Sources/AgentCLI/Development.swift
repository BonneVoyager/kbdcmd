import Foundation
import AgentKit
import AgentMac
import Core

/// Resolve the prompt only when inference is actually requested. Exact commands
/// and the rules suite remain usable even while a prompt is being edited.
struct LocalPlanner: ModelProvider, StepPlanner {
  let promptPath: String?

  func suggest(for request: String, scope: IntentScope) async throws -> Route {
    let prompt = try Development.prompt(path: promptPath, filename: scope == .page ? "page.txt" : "planner.txt")
    return try await ApplePlanner(instructions: prompt).suggest(for: request, scope: scope)
  }

  func nextStep(for context: DecisionContext) async throws -> UIAction {
    let prompt = try Development.prompt(path: nil, filename: "next-step.txt")
    return try await ApplePlanner(instructions: prompt).nextStep(for: context)
  }
}

enum Development {
  // A local development build may discover the prompt next to its package.
  // An installed agent must never pull instructions from an arbitrary working directory.
  private static let dataDirectory: URL? = {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    let installed = executable.deletingLastPathComponent().appendingPathComponent("kbdcmd-agent-data")
    if FileManager.default.fileExists(atPath: installed.path) { return installed }
    var path = executable
    while path.pathComponents.count > 1 {
      if path.lastPathComponent == ".build" {
        return path.deletingLastPathComponent().appendingPathComponent("AgentDevelopment")
      }
      path.deleteLastPathComponent()
    }
    return nil
  }()

  private static func read(_ file: URL, limit: Int) throws -> Data {
    guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      throw AgentError(.invalidInput, "Expected a regular file.")
    }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
      throw AgentError(.invalidInput, "The development file is empty or too large.")
    }
    return data
  }

  static func prompt(path: String?, filename: String = "planner.txt") throws -> String {
    let url: URL
    if let path {
      url = URL(fileURLWithPath: path)
    } else if let file = dataDirectory?.appendingPathComponent("prompts/\(filename)"),
              FileManager.default.fileExists(atPath: file.path) {
      url = file
    } else {
      throw AgentError(.invalidInput, "Missing \(filename). Run make agent-install to refresh the planner prompts.")
    }
    guard let prompt = String(data: try read(url, limit: 4_096), encoding: .utf8),
          !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw AgentError(.invalidInput, "The prompt must be nonempty UTF-8.")
    }
    return prompt
  }

  @MainActor static func fixture(_ name: String, directory: URL? = nil) throws -> FixtureComputer {
    let file: URL
    if directory == nil && (name.contains("/") || name.hasSuffix(".json")) {
      file = URL(fileURLWithPath: name)
    } else {
      guard !name.isEmpty, name.utf8.count <= 64,
            name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
      else { throw AgentError(.invalidInput, "Invalid fixture name.") }
      guard let root = directory ?? dataDirectory else {
        throw AgentError(.invalidInput, "Missing fixture directory. Supply a JSON file with --fixture.")
      }
      file = root.appendingPathComponent("fixtures/\(name).json")
    }
    return try FixtureComputer(data: read(file, limit: 262_144))
  }

  struct Scenario: Decodable {
    let id: String
    let fixture: String
    let task: String
    let expected: Status
    let route: Route?
    let approve: Bool?
    let note: String?
    let document: String?
    let presses: [String]?
    let searchText: String?
    let pageClicks: [String]?
    let items: [String]?
    let partial: Bool?
    let decisions: [UIAction]?
  }

  static func scenarios(_ file: URL) throws -> [Scenario] {
    let cases = try JSONDecoder().decode([Scenario].self, from: read(file, limit: 262_144))
    guard (1...100).contains(cases.count), Set(cases.map(\.id)).count == cases.count else {
      throw AgentError(.invalidInput, "Supply 1–100 scenarios with unique IDs.")
    }
    return cases
  }
}

extension Runner {
  func runScenarios(_ path: String, model: LocalPlanner?) async throws -> Int32 {
    struct Result: Encodable {
      let id: String
      let failedChecks: [String]
      let passed: Bool
      let status: Status
      let suggestion: Route?
      let route: Route?
      let calls: Int
      let decisions: [UIAction]
      let partial: Bool
      let milliseconds: Int
    }
    let url = URL(fileURLWithPath: path)
    let directory = url.deletingLastPathComponent().deletingLastPathComponent()
    let scenarios = try Development.scenarios(url)
    var results: [Result] = []
    for scenario in scenarios {
      if Task.isCancelled { return 130 }
      let fixture = try Development.fixture(scenario.fixture, directory: directory)
      let existingDocuments = fixture.documents
      let start = ContinuousClock.now
      var suggestion: Route?
      let outcome = await runTask(scenario.task, model: model, fixture: fixture,
                                  approveSimulation: scenario.approve ?? true) { suggestion = $0 }
      if outcome.status == .cancelled { return 130 }
      let duration = start.duration(to: .now).components
      let elapsed = Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
      var failures: [String] = []
      if outcome.status != scenario.expected { failures.append("expected \(scenario.expected.rawValue)") }
      if let route = scenario.route, route != outcome.route { failures.append("expected \(route.rawValue)") }
      if let items = scenario.items, items != outcome.items { failures.append("items") }
      if let partial = scenario.partial, partial != outcome.partial { failures.append("partial") }
      if let decisions = scenario.decisions, decisions != outcome.decisions { failures.append("decisions") }
      let presses = fixture.actions.compactMap { action -> String? in
        if case .pressButton(let app, let title) = action, app == fixture.app { return title }
        return nil
      }
      if presses != (scenario.presses ?? []) { failures.append("button presses") }
      let pageActions = fixture.actions.compactMap { action -> PageAction? in
        if case .web(_, let pageAction) = action { return pageAction }
        return nil
      }
      let clicks = pageActions.compactMap { action -> String? in
        if case .click(let title, _) = action { return title }
        return nil
      }
      if clicks != (scenario.pageClicks ?? []) { failures.append("page clicks") }
      if fixture.enteredSearchText != scenario.searchText ||
          pageActions.count - clicks.count != (scenario.searchText == nil ? 0 : 1) {
        failures.append("search input")
      }
      if let note = scenario.note {
        if fixture.notes != [note] { failures.append("note content") }
      } else if scenario.expected != .success && !fixture.notes.isEmpty {
        failures.append("unexpected note")
      }
      if let document = scenario.document {
        if fixture.documents != existingDocuments + [document] { failures.append("document content") }
      } else if fixture.documents != existingDocuments {
        failures.append("unexpected document change")
      }
      let passed = failures.isEmpty
      results.append(Result(id: scenario.id, failedChecks: failures, passed: passed, status: outcome.status,
                            suggestion: suggestion, route: outcome.route, calls: outcome.calls, decisions: outcome.decisions,
                            partial: outcome.partial, milliseconds: elapsed))
      if !options.json {
        let detail = passed ? "" : "  " + failures.joined(separator: ", ")
        print("\(passed ? "PASS" : "FAIL")  \(TerminalText.escapeControls(scenario.id))  \(outcome.status.rawValue)  \(elapsed) ms\(detail)")
      }
    }
    let passed = results.filter(\.passed).count
    if options.json {
      try outputJSON(results)
    } else {
      print("\(passed)/\(results.count) simulations passed.")
    }
    return passed == results.count ? 0 : 1
  }
}
