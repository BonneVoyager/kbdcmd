import Foundation

/// User-supplied values are opaque slots. The model can choose a supported
/// interpretation of the words around them, never supply or edit arguments.
struct BoundIntent {
  let app: AgentApp
  let text: String
  let inheritedApp: Bool
  let values: [String]

  init?(_ input: String, apps: [AgentApp], previousApp: AgentApp? = nil) throws {
    guard !input.contains("<"), !input.contains(">") else { return nil }
    var masked = ""
    var values: [String] = []
    var remaining = input[...]
    while let begin = remaining.firstIndex(where: { $0 == "\"" || $0 == "“" }) {
      let tail = remaining[remaining.index(after: begin)...]
      guard let end = tail.firstIndex(of: remaining[begin] == "“" ? "”" : "\""),
            end != tail.startIndex else { return nil }
      masked += remaining[..<begin] + "<value\(values.count + 1)>"
      values.append(String(tail[..<end]))
      remaining = tail[tail.index(after: end)...]
    }
    masked += remaining
    guard !masked.contains("”"), values.count <= 2 else { return nil }
    let names = Set((AgentApp.builtIns + apps).flatMap { [$0.rawValue, $0.identifier] } + ["Brave"])
    let pattern = names.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
    let matcher = try NSRegularExpression(pattern: #"(?i)(?<![\w-])(?:\#(pattern))(?![\w-])"#)
    let matches = matcher.matches(in: masked, range: NSRange(masked.startIndex..., in: masked))
    inheritedApp = matches.isEmpty
    if matches.isEmpty, let previousApp, !previousApp.isBrave {
      // Reuse a target from the user's previous clause only. A different
      // target in this clause always takes precedence over that context.
      app = previousApp
      text = "In <app>, " + masked
    } else {
      guard matches.count == 1, let match = matches.first, let range = Range(match.range, in: masked),
            let target = try AgentApp.resolve(String(masked[range]), additionalApps: apps) else { return nil }
      app = target
      text = masked.replacingCharacters(in: range, with: "<app>")
    }
    self.values = values
  }

  /// Normalize the position of the application and common request forms
  /// while the argument slots are still opaque. No quoted text is rewritten.
  private var operation: String? {
    func clean(_ input: String, _ pattern: String) -> String {
      input.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    }
    let polite = #"^(?:(?:can|could|would|will) you |(?:i['’]d like|i want) you to )?(?:please )?"#
    var words = Planner.withoutSubmitQualifier(text.lowercased())
    words = clean(words, #"(?:(?:,? please| for me))?[.?!]?$"#)
    words = clean(words, polite)
    if words.matches(#"search (?:in )?<app> for <value1>"#) { return "search for <value1>" }
    if words.matches(#"(?:in|on|using) <app>,? .+"#) {
      words = clean(words, #"^(?:in|on|using) <app>,? "#)
    } else if words.matches(#".+ (?:in|on|of|from) <app>"#) {
      words = clean(words, #" (?:in|on|of|from) <app>$"#)
    } else if words.contains("<app>'s ") || words.contains("<app>’s ") {
      words = clean(words, #"<app>['’]s "#)
    } else if words.contains(" in <app> with ") {
      words = clean(words, #" in <app>"#)
    } else { return nil }
    return clean(words, polite)
  }

  private var native: Command? {
    guard let words = operation else { return nil }
    // A desired state is an instruction only when the user asks us to
    // establish it. A question about the current state must not change it.
    let desired = #"(?:make sure|ensure|keep|leave|i (?:need|want)|i['’]d like) (?:that )?(?:the |a |my )?"#
    let insert = #"(?:put|type|enter|insert|place|paste|get|pop|leave) (?:the (?:words|text|phrase) )?<value1> (?:in|into) "#
    switch values.count {
    case 0:
      if let subject = words.fields(#"(?:show|list|inspect|check|get|give)(?: me)? (?:a list of )?(?:the )?(controls|interface|ui|menus)(?: (?:available|visible))?"#)?.first
          ?? words.fields(#"(?:what|which) (controls|menus) (?:are (?:there|visible|available)|can you see)"#)?.first {
        return subject == "menus" ? .listMenus(app, section: nil) : .inspectUI(app)
      }
      if let direction = words.fields(#"scroll (?:a (?:little|bit) )?(?:further )?(up|down)(?: a (?:bit|little))?"#)?.first {
        return .native(app, .scroll(direction == "up" ? .up : .down))
      }
      let searchControl = #"(?:search|find) (?:box|bar|field)"#
      if words.matches(#"(?:show|open|reveal|bring up) (?:the )?"# + searchControl)
          || words.matches(desired + searchControl + #" (?:visible|open)"#) {
        return app == .textEdit ? .showFind : .native(app, .showSearch())
      }
    case 1:
      let value = values[0]
      if !app.isBrave, words.matches(#"(?:search(?: for)?|look up) <value1>"#) {
        let mode: NativeGoal.SearchMode = Planner.withoutSubmitQualifier(text) == text ? .run : .fillOnly
        return .native(app, .search(value, mode: mode))
      }
      let search = #"(?:the |its |a )?search (?:box|bar|field)"#
      if words.matches(insert + search)
          || words.matches(desired + #"search for <value1> (?:ready|prepared|filled in)"#)
          || words.matches(desired + search + #" (?:set to|containing|filled (?:in )?with) <value1>"#)
          || words.matches(#"(?:fill|populate|prefill) "# + search + #" (?:with|using) <value1>"#) {
        return app.isBrave ? .web(app, .typeSearch(value)) : .native(app, .search(value))
      }
      if words.matches(#"(?:click|tap|press) (?:on )?(?:the )?<value1>(?: button)?"#) {
        return .clickButton(app, value)
      }
      if words.matches(#"(?:what['’]s in|what is in|read|show me (?:the )?(?:text|value) of) (?:the )?<value1> (?:text )?field"#)
          || words.matches(#"(?:(?:tell|show) me )?what (?:does )?(?:the )?<value1> (?:text )?field (?:says?|contains?|shows?)"#) {
        return .native(app, .read(value))
      }
      if let action = words.fields(#"(enable|disable|turn on|turn off|check|uncheck) (?:the )?<value1>(?: switch| checkbox)?"#)?.first
          ?? words.fields(#"(?:turn|switch|set) (?:the )?<value1>(?: switch| checkbox)? (?:to )?(on|off)"#)?.first
          ?? words.fields(desired + #"<value1>(?: switch| checkbox)? (?:is |to be )?(?:switched |turned )?(on|off|enabled|disabled|checked|unchecked)"#)?.first {
        return .native(app, .toggle(value, on: ["enable", "turn on", "check", "on", "enabled", "checked"].contains(action)))
      }
      if words.matches(#"(?:choose|select|switch to) (?:the )?<value1>(?: option| tab)?"#) {
        return .native(app, .select(value))
      }
      if words.matches(#"(?:choose|select) (?:the )?<value1> (?:row|list item)"#) { return .native(app, .selectRow(value)) }
    case 2:
      let a = values[0], b = values[1]
      if words.matches(#"(?:fill|populate|prefill|set) (?:the )?<value1> (?:text )?field (?:with|to|using) <value2>"#)
          || words.matches(desired + #"<value1> (?:text )?field (?:set to|containing|filled (?:in )?with) <value2>"#) {
        return .native(app, .fill(b, named: a))
      }
      if words.matches(insert + #"(?:the )?<value2> (?:text )?field"#) {
        return .native(app, .fill(a, named: b))
      }
      if words.matches(#"(?:choose|select|pick) <value1> (?:in|from) (?:the )?<value2> (?:dropdown|picker)"#) {
        return .native(app, .choose(a, from: b))
      }
      if words.matches(#"(?:set|change) (?:the )?<value1> (?:dropdown|picker) to <value2>"#)
          || words.matches(desired + #"<value1> (?:dropdown|picker) (?:is )?(?:set to|showing) <value2>"#) {
        return .native(app, .choose(b, from: a))
      }
    default: break
    }
    return nil
  }

  private var candidates: [Route: Command] {
    if let command = native { return [command.route: command] }
    if app.isThirdParty && values.isEmpty, text.replacingOccurrences(of: "<app>", with: app.rawValue).onlyAsksToOpen(app) {
      return [.openApp: .open(app)]
    }
    // A proposed operation must cover the entire request, excluding literal
    // arguments. For a lookup the model can distinguish a menu from a control.
    if let words = operation, values.count == 1,
       words.matches(#"(?:locate|find|look for|where is) (?:the )?<value1>(?: control| menu item| button)?"#) {
      return [.locateControl: .locateControl(app, values[0]), .findMenu: .findMenu(app, values[0])]
    }
    let instruction = Planner.withoutSubmitQualifier(text)
    if app.isThirdParty, values.isEmpty,
       let label = operation?.fields(#"(?:start|begin|create|open) (?:a )?(new [\p{L}\d-]+)"#)?.first {
      return [.clickButton: .clickButton(app, label.capitalized)]
    }
    if app.isBrave, values.count == 1,
       instruction.matches(#"(?:(?:can|could|would) you )?(?:please )?(?:open|launch|bring up|get|visit) <app> search(?: ready)? with <value1> in (?:the |its )?search (?:box|field|bar)[.!?]?"#) {
      return [.typeSearch: .workflow([.openWebsite(.braveSearch, browser: app), .web(app, .typeSearch(values[0]))])]
    }
    if app == .textEdit, values.count == 1 {
      // The quoted value must be the entire document body. A subject,
      // filename or substring of an existing document is not a body.
      let prefix = #"(?:(?:can|could|would|will) you )?(?:please )?"#
      let document = #"(?:a )?(?:new|fresh|blank|unsaved) <app> (?:document|window)"#
      let bodyFirst = #"(?:write|jot down|type|put|draft) <value1> (?:in|into) "# + document
      let documentFirst = #"(?:start|create|make|prepare|draft|write|compose) "# + document +
        #" (?:containing|saying|with(?: the text)?|that says) <value1>"#
      if text.matches(prefix + "(?:" + bodyFirst + "|" + documentFirst + #")(?: for me)?[?!.]?"#) {
        return [.writeTextEdit: .writeTextEdit(values[0])]
      }
    }
    return [:]
  }

  /// Name slots by their syntactic roles, without exposing their contents.
  /// Blank-looking placeholders otherwise cause the model to request values
  /// the user already supplied. The binding itself never leaves Swift.
  private func modelInput(for choices: [Route: Command]) -> String {
    var labels: [String] = []
    if choices.count == 1, let command = choices.values.first {
      switch command {
      case .native(_, .read): labels = ["field name"]
      case .native(_, .fill(_, let name)):
        labels = values.first == name ? ["field name", "text to insert"] : ["text to insert", "field name"]
      case .native(_, .choose(_, let picker)):
        labels = values.first == picker ? ["dropdown name", "option name"] : ["option name", "dropdown name"]
      case .native(_, .select), .native(_, .selectRow): labels = ["option name"]
      case .native(_, .toggle): labels = ["switch name"]
      case .native(_, .search), .web(_, .typeSearch): labels = ["search text"]
      default: break
      }
    }
    let target = app.isBrave ? "Brave" : (app.isThirdParty ? "the selected app" : app.rawValue)
    var prompt = text.replacingOccurrences(of: "<app>", with: target)
    for (index, label) in labels.enumerated() {
      prompt = prompt.replacingOccurrences(of: "<value\(index + 1)>", with: "\"\(label)\"")
    }
    return prompt
  }

  func interpret(with model: any ModelProvider, submitSearch: Bool,
                 onSuggestion: (Route) -> Void) async throws -> Plan? {
    var choices = candidates
    guard !choices.isEmpty else { return nil }
    if submitSearch {
      guard let query = choices[.typeSearch] else { throw AgentError(.unsupported, "Specify a search query.") }
      choices = [.runSearch: try query.submittingQuery()]
    }
    let routes = choices.keys.sorted { $0.rawValue < $1.rawValue }
    let prompt = modelInput(for: choices) + (submitSearch ? " and run the search" : "")
    let proposal = try await model.suggest(for: prompt, scope: .bound(routes))
    try Task.checkCancellation()
    onSuggestion(proposal)
    guard let command = choices[proposal] else {
      throw AgentError(proposal == .unsupported ? .unsupported : .ambiguousTarget,
                       "Specify the action and the target app. No changes were made.")
    }
    try command.validate()
    return Plan(command: command, isInferred: true)
  }
}
