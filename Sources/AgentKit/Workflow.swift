import Foundation

extension Planner {
  package static let maximumGoals = 6
  package static let invalidGoalCount = AgentError(.limitReached, "Use at most \(maximumGoals) goals in one request.")
  static let missingSource = AgentError(.invalidInput, "List, inspect or locate something before using its results.")

  /// Resolve the entire request before the runtime can observe or activate an app.
  static func compose(_ request: String, model: (any ModelProvider)?, forceModel: Bool, dictated: Bool,
                      foreground: AgentApp?, additionalApps: [AgentApp], onSuggestion: (Route) -> Void) async throws -> Plan {
    var clauses = try instructions(in: request).flatMap {
      try expandLaunchList($0, apps: additionalApps, spoken: dictated)
    }
    guard clauses.count <= maximumGoals else { throw invalidGoalCount }
    if clauses.count == 1, let ordered = temporalGoals(request),
       try ordered.allSatisfy({ try parse($0, additionalApps: additionalApps) != nil }) {
      clauses = ordered
    }
    if clauses.count == 1, let goal = clauses.first {
      let goal = dictated ? try spokenGoal(goal, apps: additionalApps) : goal
      if ResultDestination.parse(goal) != nil { throw missingSource }
      return try await single(goal, model: model, forceModel: forceModel, additionalApps: additionalApps,
                              onSuggestion: onSuggestion, allowInference: true, dictated: dictated, foreground: foreground)
    }
    var steps: [Command] = []
    var inferred = false
    var boundForeground: AgentApp?
    var pending = clauses[...]
    while let raw = pending.popFirst() {
      let clause = dictated ? try spokenGoal(raw, apps: additionalApps) : goalText(raw)
      if dictated, let other = clause.fields(#"(?:put|place|move) (?:it|its window) (?:next to|beside) (.+)"#)?.first,
         case .open(let left) = steps.last,
         let right = try AgentApp.resolve(other, additionalApps: additionalApps) {
        steps.append(.sideBySide(left: left, right: right))
        continue
      }
      if clause.matches(#"(?:put|place|arrange|tile) (?:them|both windows|the two windows) side[ -]by[ -]side"#) {
        guard steps.count == 2, case .open(let left) = steps[0], case .open(let right) = steps[1] else {
          throw AgentError(.ambiguousTarget, "Name exactly two apps to open side by side.")
        }
        steps.append(.sideBySide(left: left, right: right))
        continue
      }
      if clause.matches(#"(?:please )?read (?:it|that field|the same field)(?: back)?"#) {
        guard let last = steps.last, last.route == .typeText, let app = last.targetApp else {
          throw AgentError(.ambiguousTarget, "Name the field or refer to the field just filled.")
        }
        let next = DesiredControl(app: app, request: clause, hint: "previous field",
                                  operation: .read, usesPrevious: true)
        steps.append(.native(app, .adaptive(next)))
        continue
      }
      if let state = clause.fields(#"(?:please )?(?:turn|switch|set) (?:it|that switch) (?:to )?(on|off)"#)?.first {
        guard let last = steps.last, last.route == .toggle, let app = last.targetApp else {
          throw AgentError(.ambiguousTarget, "Name the switch or refer to the immediately preceding switch.")
        }
        let next = DesiredControl(app: app, request: clause, hint: "previous switch",
                                  operation: .toggle(state.lowercased() == "on"), usesPrevious: true)
        steps.append(.native(app, .adaptive(next)))
        continue
      }
      if let destination = ResultDestination.parse(clause) {
        guard let source = steps.lastIndex(where: \.returnsItems) else { throw missingSource }
        steps.append(.useResults(from: source, in: destination))
        continue
      }
      // Bind the qualifier before classification. It can only complete a
      // native query from this clause, never act on the current focus.
      let submit = pending.first.map {
        goalText($0).matches(#"(?:search|run the search|submit the search|press (?:enter|return))"#)
      } ?? false
      if submit {
        guard withoutSubmitQualifier(clause) == clause else {
          throw AgentError(.ambiguousTarget, "Specify whether to submit the search or just fill the box.")
        }
        pending.removeFirst()
      }
      let request = try contextualRequest(clause, after: steps.last, dictated: dictated)
      let plan = try await single(request, model: model, forceModel: forceModel,
                                  additionalApps: additionalApps, onSuggestion: onSuggestion,
                                  previousApp: steps.last?.targetApp, submitSearch: submit,
                                  dictated: dictated, foreground: steps.isEmpty ? foreground : nil)
      if steps.isEmpty { boundForeground = plan.foreground }
      inferred = inferred || plan.isInferred
      steps.append(contentsOf: plan.command.steps)
    }
    let workflow = steps.count == 1 ? steps[0] : Command.workflow(steps)
    try workflow.validate()
    return Plan(command: workflow, isInferred: inferred, foreground: boundForeground)
  }

  /// One verb can govern several installed apps. Give an exact command
  /// (including an app with “and” in its name) precedence over a list.
  private static func expandLaunchList(_ clause: String, apps: [AgentApp], spoken: Bool) throws -> [String] {
    guard let list = clause.fields(#"(?:please )?(?:open|launch|activate) (.+ and .+?)[.!?]?"#)?.first,
          try parse(clause, additionalApps: apps, spoken: spoken) == nil else { return [clause] }
    if list.matches(#".+ (?:side[ -]by[ -]side|next to each other|right(?: half| side)?)"#),
       case .sideBySide(let left, let right) = try windowCommand("Put " + list, apps: apps) {
      return ["Open " + left.identifier, "Open " + right.identifier, "Put them side by side"]
    }
    if spoken && list.contains(",") {
      // Only expand a dictated comma list if every item resolves to an
      // app. Never split the text of a field, document or search.
      let names = list.replacingOccurrences(of: #"(?i),\s*(?:and )?|\s+and\s+"#, with: "\n",
                                            options: .regularExpression).components(separatedBy: "\n")
      let targets = try names.compactMap { try AgentApp.resolve($0, additionalApps: apps) }
      if targets.count == names.count { return targets.map { "Open " + $0.identifier } }
    }
    var launches: [String] = []
    var rest = list
    while true {
      guard launches.count < maximumGoals else { throw invalidGoalCount }
      let separator = rest.range(of: " and ", options: .caseInsensitive)
      let name = String(rest[..<(separator?.lowerBound ?? rest.endIndex)])
      guard let app = try AgentApp.resolve(name, additionalApps: apps) else {
        // After a known app the remainder may be an outcome, not another
        // app. Plan it in full before opening anything. Preserve literals.
        guard !launches.isEmpty else { throw AgentError(.unsupported, "Name the app to open.") }
        return launches + [rest]
      }
      launches.append("Open " + (app.isThirdParty ? app.identifier : app.rawValue))
      guard let separator else { return launches }
      rest = String(rest[separator.upperBound...])
    }
  }

  // Speech does not normally quote a search phrase. Bind only the query
  // after splitting goals. Normal app resolution and submission checks apply.
  private static func spokenGoal(_ clause: String, apps: [AgentApp]) throws -> String {
    var text = goalText(clause)
    if let choice = text.fields(#"(?:open|launch|go to|switch to) (.+)"#)?.first,
       text.mentions("app") || text.matches("go to .+") {
      let name = choice.fields(#"(?:the )?(.+) app"#)?.first ?? choice
      if let app = try AgentApp.resolve(choice, additionalApps: apps) ?? AgentApp.resolve(name, additionalApps: apps) {
        return "Open " + app.identifier
      }
    }
    if let body = text.fields(#"((?:open|launch|activate) text ?edit and write) down (.+)"#) {
      return body[0] + " " + body[1]
    }
    let document = #"(?:a )?(?:new|fresh|blank|unsaved) (?:text ?edit (?:document|window)|document in text ?edit)"#
    if let body = text.fields(#"(?:write|jot down|type|put) (?:the (?:words|text) )?(.+) (?:in|into) "# + document)?.first
        ?? clause.fields(#"(?:start|create|make|prepare) \#(document) (?:containing|saying|with the text|with the words|that says) (.+)"#)?.first {
      guard !body.matches(#"(?:(?:the|my|this|your) )?(?:clipboard|selection|selected text|highlighted text|clipboard contents)[.!?]?"#),
            !(body.mentions("field") && NativeGoal.isSensitive(body))
      else { throw AgentError(.unsupported, "Say the words to write in the new TextEdit document.") }
      return "Open TextEdit and write " + body
    }
    if text.matches(#"(?:open|launch) .+ (?:and|then) (?:click|press) [^"“”]+[.!?]"#) { text.removeLast() }
    let search = withoutSubmitQualifier(text)
    // Detect unresolved conditions before binding unquoted speech to the
    // query. Otherwise the condition itself can become submitted text.
    try validateSpokenSearch(search)
    if let phrase = search.fields(#"(?:find|look for|look up|search for) [^"“”]+ and ([^"“”]+)"#)?.first,
       let app = try AgentApp.resolve(phrase, additionalApps: apps) {
      // Speech recognition sometimes hears “in Notes” as “and notes”.
      // Neither guess the destination nor submit its name with the query.
      throw AgentError(.ambiguousTarget, "Did you mean to search \(app.rawValue)? Say “Search \(app.rawValue) for” followed by the words to find.")
    }
    let suffix = text.dropFirst(search.count)
    if let parts = search.fields(#"(?:search for|look up|find) (.+) on (\#(webProvider))"#) {
      return "Search " + parts[1] + " for " + parts[0] + suffix
    }
    if let value = search.fields(#"(?:find|show|search(?: for)?) (?:the |my |these )?notes? (?:about|mentioning|containing|on|for) (.+)"#)?.first {
      return "Search Notes for " + value + suffix
    }
    if let parts = search.fields(#"look in (.+?) for (.+)"#), let app = try AgentApp.resolve(parts[0], additionalApps: apps) {
      return "Search " + app.identifier + " for " + parts[1] + suffix
    }
    if search.matches(#"(?:please )?search \#(webEngine) for .+"#) { return text }
    if let value = search.fields(#"search (?:this|the current) app for (.+)"#)?.first {
      return "Search for " + value + suffix
    }
    guard let parts = search.fields(#"((?:please )?search(?: [^"“”]+?)? for) ([^"“”]+)"#) else { return text }
    if parts[0].matches(#"(?:please )?search for"#),
       let scoped = parts[1].fields(#"(.+?) ((?:in|on) .+)"#) {
      return "\(parts[0]) \"\(scoped[0])\" \(scoped[1])\(suffix)"
    }
    return "\(parts[0]) \"\(parts[1])\"\(suffix)"
  }

  // A path, query or fragment can contain punctuation that also separates goals.
  private static let bareResource = #"\#(URL.domainPattern)(?::443)?[/?#]\S*"#

  private static func goalText(_ clause: String) -> String {
    guard let last = clause.last, ".!?".contains(last), !clause.contains("://"),
          !clause.matches(#"(?:please )?(?:open|visit) \#(bareResource)"#) else { return clause }
    let text = String(clause.dropLast())
    // Keep trailing punctuation in a bare document body or button label.
    if text.matches(#".*\btext ?edit and (?:write|type|enter)\b.*"#) && ResultDestination.parse(text) == nil
        || text.matches(#".* (?:and|then) (?:click|press) .+"#) {
      if text.last != "\"" && text.last != "”" { return clause }
    }
    return text
  }

  /// Resolve explicit precedence before consulting a model. Restrict the
  /// gerund to a standalone goal so "after" in dictated text stays literal.
  static func temporalGoals(_ request: String) -> [String]? {
    let verbs = ["opening": "Open", "launching": "Launch", "inspecting": "Inspect",
                 "showing": "Show", "hiding": "Hide", "listing": "List", "activating": "Activate"]
    let other: String, main: String, first: Bool
    if let parts = request.fields(#"(?:please )?(before|after) ([^,"“”:]+), +(.+)"#) {
      (other, main, first) = (parts[1], parts[2], parts[0].lowercased() == "after")
    } else if let parts = request.fields(#"((?:open|inspect|show|hide|list|activate|bring) [^,"“”:]+) (before|after) ([^,"“”:]+)"#),
              !parts[0].matches(#".*\b(?:write|type|enter|click|press|create|make)\b.*"#) {
      (other, main, first) = (parts[2], parts[0], parts[1].lowercased() == "after")
    } else {
      return nil
    }
    let goal: String
    if let fields = other.fields(#"(\w+) (.+)"#), let verb = verbs[fields[0].lowercased()] {
      goal = verb + " " + fields[1]
    } else {
      goal = other
    }
    return first ? [goal, main] : [main, goal]
  }

  /// Context is supplied by the user's previous goal, never by a foreground
  /// window, observed label or model-generated target.
  private static func contextualRequest(_ clause: String, after previous: Command?, dictated: Bool) throws -> String {
    guard let previous, let app = previous.targetApp else { return clause }
    let onPage: Bool = switch previous {
    case .inspectPage, .web, .openWebsite: app.isBrave
    default: false
    }
    if onPage, clause.matches("inspect it") { return "Inspect the page in Brave" }
    let search = withoutSubmitQualifier(clause)
    // Speech rarely includes quotation marks. Bind the query only after
    // splitting goals, with an explicit box and an already resolved app.
    let query = dictated ? #"(?:["“]([^"“”]+)["”]|([^"“”]+))"# : #"["“]([^"“”]+)["”]"#
    if let value = search.fields(#"(?:please )?(?:type|enter|put) \#(query) (?:in|into) (?:its|the|a) search (?:box|field|bar)"#)?.first
      ?? search.fields(#"(?:please )?fill (?:its?|the) search (?:box|field|bar) with \#(query)"#)?.first {
      return "Type \"\(value)\" into the search box in \(app.isBrave ? "Brave" : app.identifier)"
    }
    if clause.matches(#"inspect (?:it|the app|its controls)"#) { return "Inspect " + app.identifier }
    if !app.isBrave {
      // Insert the inherited app before any trailing no-submit constraint.
      let scoped = search + " in " + app.identifier + clause.dropFirst(search.count)
      if try nativeCommand(scoped, apps: [app]) != nil { return scoped }
    }
    if clause.matches(#"(?:locate|click|press|follow) ["“][^"“”]+["”](?: button| link)?"#) {
      return clause + (onPage ? " on the page in Brave" : " in " + app.identifier)
    }
    if clause.matches(#"(?:click|press) (?:it|that button)"#) {
      switch previous {
      case .locateControl(_, let label): return "Click \"\(label)\" in \(app.identifier)"
      case .inspectPage(_, let label?): return "Click \"\(label)\" on the page in Brave"
      default: return clause
      }
    }
    if app == .textEdit, clause.matches(#"(?:show|open) (?:the )?find(?: bar)?"#) {
      return clause + " in TextEdit"
    }
    if app == .finder {
      if dictated, let filter = clause.fields(#"((?:list|show(?: me)?) (?:the )?[a-z]+(?: files)?)"#)?.first,
         finderCommand(filter + " here", relative: true) != nil { return filter + " here" }
      if clause.matches(#"(?:list|show) (?:its|the|the current folder's) (?:contents|files|items)"#) {
        return "List Finder folder"
      }
      if case .setSidebar = previous, let action = clause.fields(#"(show|hide) it"#)?.first {
        return action + " Finder sidebar"
      }
      if clause.matches(#"(?:list|inspect|show) (?:the )?(?:current )?(?:items in (?:the )?)?folder"#) {
        return "List Finder folder"
      }
      if clause.matches(#"(?:show|hide) (?:the )?sidebar"#) { return clause + " in Finder" }
    }
    if app.isBrave {
      if clause.matches(#"inspect (?:the )?(?:active )?(?:web ?page|page|tab)"#) { return clause + " in Brave" }
      if let type = clause.fields(#"((?:please )?(?:type|enter|put) .+ search (?:box|field))(?: without pressing Enter)?"#)?.first {
        return type + " in Brave"
      }
      if onPage, clause.matches(#"(?:please )?(?:put|type|enter|fill) .*\bsearch (?:box|field|bar)\b.*"#) {
        return "In Brave, " + clause
      }
    }
    return clause
  }

  /// A separator inside a quoted label, a literal or a URL belongs to that argument.
  private static func instructions(in request: String) throws -> [String] {
    let verbs = "move|snap|tile|arrange|center|centre|maximize|maximise|open|launch|activate|bring|focus|switch|inspect|show|hide|locate|look|list|click|press|follow|type|fill|read|write|enter|put|copy|create|make|visit|turn|set|select|choose|scroll|enable|disable|place|pick|start|begin|reveal|invoke|search|run the search|submit the search"
    let tokens = try NSRegularExpression(pattern:
      #"(?i)https?://\S+|(?<!\S)\#(bareResource)|"[^"]*"|“[^”]*”|["“”]|,?\s+(?:and\s+)?then\b,?\s*|;\s*|(?:,\s+(?:and\s+)?|\s+and\s+)(?=(?:\#(verbs))\b)"#)
    var start = request.startIndex
    var parts: [String] = []
    var launch = ""
    for match in tokens.matches(in: request, range: NSRange(request.startIndex..., in: request)) {
      guard let range = Range(match.range, in: request) else { continue }
      let token = request[range]
      if let first = token.first, "\"“”".contains(first) {
        guard token.count > 1 else { throw AgentError(.invalidInput, "Close the quotation marks in the request.") }
        continue
      }
      if let first = token.first, first.isLetter || first.isNumber { continue }
      let clause = launch + request[start..<range.lowerBound].trimmingCharacters(in: .whitespaces)
      launch = ""
      if token.first == ",", clause.matches(#"(?:please )?(?:before|after|in|on) [^,]+"#) { continue }
      // Keep existing launch-and-act commands atomic. In particular TextEdit
      // needs approval before launch, even when it is the first goal of many.
      let rest = String(request[range.upperBound...])
      if clause.matches(#"(?:please )?(?:open|launch|activate) text ?edit"#),
         rest.matches(#"(?:write|type|enter)\b.*"#) {
        launch = clause + " and "
        start = range.upperBound
        continue
      }
      if token.trimmingCharacters(in: .whitespaces).lowercased() == "and" {
        if clause.matches("open notes"), rest.matches(#"(?:make|create)\b.*"#) { continue }
        if clause.matches("open text ?edit"), rest.matches(#"show (?:the )?find(?: bar)?"#) { continue }
        if clause.matches("open finder"), rest.matches(#"(?:show|hide) (?:the )?sidebar"#) { continue }
        if clause.matches(#"(?:please )?(?:open|launch) [^:"]+"#), rest.matches(#"(?:click|press) .+"#) { continue }
      }
      parts.append(clause)
      guard parts.count < maximumGoals else { throw invalidGoalCount }
      start = range.upperBound
    }
    parts.append(launch + request[start...].trimmingCharacters(in: .whitespaces))
    guard !parts.contains("") else { throw AgentError(.invalidInput, "Specify a goal on each side of the separator.") }
    return parts
  }
}

/// Observed text can only become the body of a freshly approved local item.
/// It can never become an instruction, URL, label, search query or target.
public enum ResultDestination: Equatable, Sendable {
  case textEdit
  case note(String)

  var app: AgentApp {
    switch self { case .textEdit: .textEdit; case .note: .notes }
  }

  var route: Route {
    switch self { case .textEdit: .writeTextEdit; case .note: .createNote }
  }

  var description: String {
    switch self {
    case .textEdit: "a new unsaved TextEdit document"
    case .note(let title): "a new local note titled “\(title)”"
    }
  }

  static func parse(_ clause: String) -> Self? {
    let reference = #"(?:them|it|their (?:names|file names)|(?:(?:the|these|those|its|the previous) )?(?:results?|items|list|names|output))"#
    let copy = #"(?:put|write|copy|place) "# + reference + #" (?:in|into|to) "#
    let note = #"(?:a )?(?:new )?(?:local )?note (?:titled|called|named) ["“]([^"“”]+)["”]"#
    if clause.matches(copy + #"(?:a )?(?:new )?text ?edit(?: document)?"#)
        || clause.matches(#"(?:please )?(?:open|launch|activate) text ?edit and (?:write|type|enter) "# + reference) {
      return .textEdit
    }
    if let match = clause.fields(copy + note)
        ?? clause.fields(#"(?:open notes and )?(?:make|create) "# + note + " with " + reference) {
      return .note(match[0])
    }
    return nil
  }
}

extension Command {
  var returnsItems: Bool {
    switch self {
    case .queryFolder(let query): !query.countOnly
    case .listApps, .listFolder, .inspectUI, .inspectPage, .locateControl, .findMenu, .listMenus, .native(_, .read): true
    case .native(_, .adaptive(let goal)): goal.prototype.route == .readText
    default: false
    }
  }

  func resolvingResults(_ completed: [Outcome]) throws -> Command {
    guard case .useResults(let index, let destination) = self else { return self }
    guard completed.indices.contains(index), completed[index].status == .success, !completed[index].partial else {
      throw Planner.missingSource
    }
    let items = completed[index].items
    guard !items.isEmpty else { throw AgentError(.unsupported, "There were no results to copy.") }
    guard items.allSatisfy({ !$0.contains(where: \.isNewline) && $0.rangeOfCharacter(from: .controlCharacters) == nil })
    else { throw AgentError(.invalidInput, "An item contains control characters. No text was copied.") }
    let text = items.joined(separator: "\n")
    let command: Command = switch destination {
    case .textEdit: .writeTextEdit(text)
    case .note(let title): .createNote(title: title, body: text)
    }
    try command.validate()
    return command
  }
}
