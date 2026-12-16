import Foundation

/// A provider chooses a sequence of goal IDs. Only Swift can bind an ID to
/// an app or a result destination. No UI observations exist at this point.
public protocol TaskPlanner: ModelProvider {
  func proposeGoals(for request: String, choices: [String]) async throws -> [String]
}

extension Planner {
  /// For requests without explicit step boundaries, offer only operations
  /// grounded in the request. Clicks, browsing and literal writes still
  /// require the exact command grammar.
  static func inferredWorkflow(_ request: String, model: any TaskPlanner,
                               onSuggestion: (Route) -> Void) async throws -> Plan? {
    guard let catalog = try GoalCatalog(request) else { return nil }
    let names = try await model.proposeGoals(for: catalog.request, choices: catalog.choices)
    try Task.checkCancellation()
    let workflow = try catalog.bind(names)
    onSuggestion(.workflow)
    return Plan(command: workflow, isInferred: true)
  }
}

private struct GoalCatalog {
  let request: String
  private var commands: [String: Command] = [:]
  private var destination: ResultDestination?
  private var required: [Set<String>] = []

  private var outputName: String? {
    destination.map { $0 == .textEdit ? "writeResultsToTextEdit" : "writeResultsToNote" }
  }

  var choices: [String] {
    commands.keys.sorted() + [outputName].compactMap { $0 }
  }

  init?(_ input: String) throws {
    // Hide the only literal accepted on this path, including any verbs or app
    // names in the title. Never treat a button label as a goal.
    let titlePattern = #"(?i)\bnote (?:named|called|titled) ["“]([^"“”]+)["”]"#
    if let range = input.range(of: titlePattern, options: .regularExpression),
       let title = String(input[range]).fields(titlePattern)?.first {
      request = input.replacingCharacters(in: range, with: "titled note")
      guard !request.contains(where: { "\"“”".contains($0) }) else { throw Self.unclear }
      destination = .note(title)
    } else {
      request = input
    }
    let text = request
    guard text.allowsUnboundInference else { return nil }

    let apps = AgentApp.builtIns.filter { text.mentions($0.rawValue) }
    let running = text.matches(#".*\b(?:running|open|active) (?:apps|applications)\b.*"#)
    let write = text.matches(#".*\b(?:write|put|copy|copied|make(?! sure)|create|place|prepare|containing|list of)\b.*"#)
    if destination == nil, write, apps.contains(.textEdit),
       text.matches(#".*\b(?:document|into textedit|in textedit|to textedit)\b.*"#) {
      destination = .textEdit
    }
    guard apps.count + (running ? 1 : 0) + (destination?.app == .notes ? 1 : 0) >= 2 else { return nil }

    if running { require("listRunningApps", .listApps) }
    // Keep an action tied to the app named in the same part of the task.
    // "Bring Notes forward after checking Calculator" cannot open Calculator.
    let clauses = text.replacingOccurrences(of: #"(?i)\b(?:before|after)\b"#, with: ",", options: .regularExpression)
      .components(separatedBy: ",")
    for app in apps where app != destination?.app {
      let tag = app.rawValue.replacingOccurrences(of: " ", with: "")
      let scope = clauses.filter { $0.mentions(app.rawValue) }.joined(separator: " ")
      if app == .finder, scope.matches(#".*\b(?:folder|files?|items|contents|filenames)\b.*"#) {
        // A named folder or file filter requires its own bound action. Listing
        // whatever Finder currently shows cannot satisfy that request.
        guard scope.matches(#".*\b(?:current|visible|active) finder folder\b.*"#),
              !scope.matches(#".*\b(?:pdfs?|images?|audio|videos?|spreadsheets?|presentations?|downloads|documents|desktop|archives?)\b.*"#)
        else { return nil }
        require("listFinderFolder", .listFolder)
      } else if app == .finder, scope.mentions("sidebar") {
        let hidden = scope.matches(#".*\b(?:hide|hiding|hidden)\b.*"#)
        let visible = scope.matches(#".*\b(?:show|showing|visible|reveal)\b.*"#)
        guard visible != hidden else { throw Self.unclear }
        require(visible ? "showFinderSidebar" : "hideFinderSidebar", .setSidebar(visible))
      } else if app == .textEdit, scope.mentions("find") {
        require("showTextEditFind", .showFind)
      } else {
        var alternatives = Set<String>()
        if scope.matches(#".*\b(?:open|opening|launch|launching|activate|activating|focus|focusing|bring|switch|switching)\b.*"#) {
          commands["open" + tag] = .open(app)
          alternatives.insert("open" + tag)
        }
        if scope.matches(#".*\b(?:inspect|inspecting|check|checking|controls|interface|ui)\b.*"#) {
          commands["inspect" + tag] = .inspectUI(app)
          alternatives.insert("inspect" + tag)
        }
        guard !alternatives.isEmpty else { return nil }
        required.append(alternatives)
      }
    }
    if let outputName {
      guard write, commands.values.contains(where: \.returnsItems) else { return nil }
      required.append([outputName])
    }
    guard required.count >= 2 else { return nil }
    guard required.count <= Planner.maximumGoals else { throw Planner.invalidGoalCount }
  }

  private mutating func require(_ name: String, _ command: Command) {
    commands[name] = command
    required.append([name])
  }

  private static let unclear = AgentError(.ambiguousTarget, "Specify each goal in order, separated by “then”.")

  func bind(_ names: [String]) throws -> Command {
    guard names != ["unsupported"] else { throw AgentError(.unsupported, "The complete request is unsupported.") }
    let selected = Set(names)
    guard names.count == required.count, selected.count == names.count,
          required.allSatisfy({ $0.intersection(selected).count == 1 }) else { throw Self.unclear }
    var steps: [Command] = []
    for name in names {
      if let command = commands[name] {
        steps.append(command)
      } else if name == outputName, let destination,
                let source = steps.lastIndex(where: \.returnsItems), name == names.last,
                steps.filter(\.returnsItems).count == 1 {
        steps.append(.useResults(from: source, in: destination))
      } else {
        throw Self.unclear
      }
    }
    if let clauses = Planner.temporalGoals(request) {
      // Validation is independent of the model's understanding of "before".
      // Require each ordered part to map to a distinct set of named targets.
      let positions = try steps.map { step in
        let matches = clauses.indices.filter { index in
          if let app = step.targetApp { return clauses[index].mentions(app.rawValue) }
          return clauses[index].mentions("apps") || clauses[index].mentions("applications")
        }
        guard matches.count == 1, let position = matches.first else { throw Self.unclear }
        return position
      }
      guard positions == positions.sorted(), Set(positions).count == clauses.count else { throw Self.unclear }
    }
    let workflow = Command.workflow(steps)
    try workflow.validate()
    return workflow
  }
}
