import Foundation

/// Keep the similarly named native and page actions out of each other's
/// classification schema. Only a literal Brave request can enter page scope.
public enum IntentScope: Equatable, Sendable {
  case application, page
  case bound([Route])

  public var routes: [Route] {
    let pageActions: [Route] = [.inspectPage, .locatePageControl, .clickPageControl, .typeSearch]
    switch self {
    case .application:
      return [.listApps, .openApp, .findMenu, .showFind, .listFolder, .createNote, .writeTextEdit, .openWebsite,
              .inspectUI, .locateControl, .clickButton, .showSidebar, .hideSidebar, .clarify, .unsupported]
    case .page: return pageActions + [.openWebsite, .clarify, .unsupported]
    case .bound(let actions): return actions + [.clarify, .unsupported]
    }
  }
}

/// Classify intent before reading the UI. A model cannot supply an app identifier,
/// a URL, note text, a menu path or a claim that the task succeeded.
public protocol ModelProvider {
  func suggest(for request: String, scope: IntentScope) async throws -> Route
}

public struct Plan: Sendable {
  public let command: Command
  public let isInferred: Bool

  /// Only review an inferred sequence if it contains a protected action.
  /// Single actions already get their own target-specific approval.
  public var confirmInterpretation: Bool {
    isInferred && command.route == .workflow && command.needsApproval
  }
}

public enum Planner {
  public static func plan(_ input: String, model: (any ModelProvider)? = nil,
                          forceModel: Bool = false, additionalApps: [AgentApp] = [],
                          onSuggestion: (Route) -> Void = { _ in }) async throws -> Plan {
    try Task.checkCancellation()
    let request = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty, request.utf8.count <= 2_048, !request.contains(where: \.isNewline),
          request.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw AgentError(.invalidInput, "Enter one request on a single line, up to 2,048 bytes.") }

    return try await compose(request, model: model, forceModel: forceModel,
                             additionalApps: additionalApps, onSuggestion: onSuggestion)
  }

  static func single(_ request: String, model: (any ModelProvider)?, forceModel: Bool,
                     additionalApps: [AgentApp], onSuggestion: (Route) -> Void,
                     allowInference: Bool = false, previousApp: AgentApp? = nil,
                     submitSearch: Bool = false) async throws -> Plan {
    var direct = try parse(request, additionalApps: additionalApps)
    if submitSearch, let command = direct { direct = try command.submittingQuery() }
    try direct?.validate()
    if direct == nil, let model {
      let intent = try BoundIntent(request, apps: additionalApps, previousApp: previousApp)
      if let plan = try await intent?.interpret(with: model, submitSearch: submitSearch, onSuggestion: onSuggestion) {
        return plan
      }
      // Resolve an entire data flow before considering a single in-window
      // outcome. A quoted note title, for example, is never a field value.
      if allowInference, intent?.app.isThirdParty != true, let planner = model as? any TaskPlanner,
         let plan = try await inferredWorkflow(request, model: planner, onSuggestion: onSuggestion) {
        return plan
      }
      if let intent, let planner = model as? any GoalPlanner,
         let plan = try await intent.interpretGoal(with: planner, submitSearch: submitSearch, onSuggestion: onSuggestion) {
        return plan
      }
      // The remaining classifiers only know the built-in vocabulary.
      // Never pass an unbound installed app name into those prompts.
      if intent?.app.isThirdParty == true { throw clarification }
    }
    // Every explicit clause must be understood in full. Guessing a different
    // operation here could allow earlier goals to run for an impossible task.
    guard direct != nil || allowInference else {
      throw AgentError(.unsupported, "One of the goals is unsupported. Use --help for exact commands.")
    }
    if let direct, !forceModel {
      return Plan(command: direct, isInferred: false)
    }
    guard let model else {
      throw AgentError(forceModel ? .modelUnavailable : .unsupported,
                       forceModel ? "No local planner is available." : "No exact command matched. See --help for examples.")
    }
    if direct == nil, !request.allowsUnboundInference {
      // The unbound classifier must never receive a literal argument or
      // turn a conditional, negative or unsupported task into a partial one.
      if request.contains(where: { "\"“”".contains($0) }) { throw clarification }
      throw AgentError(.unsupported, "That request is outside the supported commands.")
    }

    // Keep an imperative label such as “New Note” out of the instruction.
    // Installed filenames and button labels are data, never planner instructions.
    let intent = switch direct {
    case .native(_, let goal): goal.intent
    case .inspectPage(_, nil): "Inspect the active web page in Brave"
    case .inspectPage: "Locate a named control on the web page in Brave"
    case .web(_, .typeSearch): "Type text into a website search box in Brave"
    case .web(_, .click): "Click a named control on the web page in Brave"
    case .openWebsite(_, let browser): "Open https://example.org/ in \(browser.isBrave ? "Brave" : "Safari")"
    case .createNote: "Create a local note in Notes with a supplied title and body"
    case .writeTextEdit: "Open TextEdit and write supplied text in a new unsaved document"
    case .open(let app) where app.isThirdParty: "Open \(app.plannerName)"
    case .inspectUI(let app) where app.isThirdParty: "Inspect the UI of \(app.plannerName)"
    case .locateControl(let app, _): "Locate a named control in \(app.plannerName)"
    case .clickButton(let app, _, _): "Click a named button in \(app.plannerName)"
    case .findMenu(let app, _): "Where is a menu item in \(app.plannerName)"
    case .listMenus: "List available menus and menu items"
    default: request
    }
    let scope: IntentScope = switch direct {
    case .native(_, let goal): .bound([goal.route])
    case .listMenus: .bound([.listMenus])
    case .inspectPage, .web: .page
    case .openWebsite(_, let browser) where browser.isBrave: .page
    default: .application
    }
    let suggestion = try await model.suggest(for: intent, scope: scope)
    try Task.checkCancellation()
    onSuggestion(suggestion)
    guard suggestion != .unsupported else { throw AgentError(.unsupported, "That request is outside the supported commands.") }
    guard suggestion != .clarify else { throw clarification }
    if let direct {
      guard suggestion == direct.route else { throw clarification }
      return Plan(command: direct, isInferred: false)
    }

    // Only low-risk single actions have a free-form path.
    // Writes and navigation always require the exact grammar and literal user arguments.
    let apps = AgentApp.builtIns.filter { request.mentions($0.rawValue) }
    guard apps.count <= 1 else { throw clarification }
    let command: Command
    switch suggestion {
    case .openApp where apps.count == 1:
      guard request.onlyAsksToOpen(apps[0]) else {
        throw AgentError(.unsupported, "Opening the app would leave part of the request unfinished. See --help for supported tasks.")
      }
      command = .open(apps[0])
    case .listApps where apps.isEmpty && request.matches(#".*\b(?:apps|applications)\b.*"#): command = .listApps
    case .listFolder where apps == [.finder]: command = .listFolder
    case .inspectUI where apps.count == 1: command = .inspectUI(apps[0])
    case .showFind where apps == [.textEdit]: command = .showFind
    default: throw clarification
    }
    return Plan(command: command, isInferred: true)
  }

  private static var clarification: AgentError {
    AgentError(.ambiguousTarget, "Please specify one supported action and its exact target. See --help for examples.")
  }

  static func parse(_ request: String, additionalApps: [AgentApp]) throws -> Command? {
    func resolve(_ name: String) throws -> AgentApp? {
      try AgentApp.resolve(name, additionalApps: additionalApps)
    }
    func requiredApp(_ name: String) throws -> AgentApp {
      guard let app = try resolve(name) else {
        throw AgentError(.unsupported, "Unknown app. Use its exact installed name or bundle ID. List apps shows running targets.")
      }
      return app
    }

    if request.matches(#"(?:list|show) (?:running )?(?:applications|apps)"#) { return .listApps }
    if let parts = request.fields(#"(?:list|inspect|show) (?:the )?(?:menus|["“]([^"“”]+)["”] menu) in (.+?)[.!?]?"#) {
      return try .listMenus(requiredApp(parts.last!), section: parts.count == 2 ? parts[0] : nil)
    }
    if let page = try parseBrave(request, additionalApps: additionalApps) { return page }
    if let native = try nativeCommand(request, apps: additionalApps) { return native }
    // Split off the app first so unquoted labels such as “Zoom In” work.
    let press = #"(?:click|press) (?:on )?(.+)"#
    if let fields = request.fields(#"(?:please )?"# + press + #" (?:in|on) (.+)"#) {
      return try .clickButton(requiredApp(fields[1]), buttonName(fields[0]))
    }
    if let fields = request.fields(#"(?:please )?(?:open|launch) (.+?) (?:and|then) "# + press),
       let app = try resolve(fields[0]) {
      return try .clickButton(app, buttonName(fields[1]), openIfNeeded: true)
    }
    if request.matches(#"(?:please )?(?:click|press)\b.*"#) {
      throw AgentError(.unsupported, "Specify one named button and an exact app, for example Click “Back” in Preview.")
    }
    if let fields = request.fields(#"(?:open|launch|activate|focus|switch to) (.+?)"#)
      ?? request.fields(#"bring (.+?) (?:to (?:the )?front|forward)"#),
       let app = try resolve(fields[0]) { return .open(app) }
    if request.matches(#"(?:open|focus|launch|activate|open it|switch to it)"#) { throw clarification }
    if request.matches(#"(?:list|show|inspect) (?:the )?(?:current |visible )?(?:items in (?:the )?)?finder folder"#) {
      return .listFolder
    }
    if request.matches(#"(?:show|open) (?:the )?find(?: bar)? in textedit"#)
      || request.matches(#"open textedit and show (?:the )?find(?: bar)?"#) { return .showFind }
    if let fields = request.fields(#"(show|hide) (?:the )?(?:finder sidebar|sidebar in finder)"#)
      ?? request.fields(#"open finder and (show|hide) (?:the )?sidebar"#) {
      return .setSidebar(fields[0].lowercased() == "show")
    }
    if let fields = request.fields(#"(?:inspect (?:the )?(?:(?:ui|controls) (?:of|in|for) )?|(?:list|show) (?:the )?controls in )(.+?)(?: ui)?"#) {
      return try .inspectUI(requiredApp(fields[0]))
    }
    let lookup = #"(?:["“]([^"“”]+)["”]|(.+)) in (.+?)\??"#
    if let fields = request.fields(#"(?:locate|look for|find (?:the )?control) "# + lookup) {
      return try .locateControl(requiredApp(fields[1]), fields[0])
    }
    if let fields = request.fields(#"(?:please )?(?:open|launch|activate) textedit (?:and|then) (?:write|type|enter):? +(.+)"#)
      ?? request.fields(#"(?:please )?(?:write|type|enter) (.+) in (?:a new )?textedit(?: document)?"#) {
      return .writeTextEdit(try documentText(fields[0]))
    }
    if let fields = request.fields(#"(?:where is|find menu|look up) "# + lookup) {
      return try .findMenu(requiredApp(fields[1]), fields[0])
    }
    if let fields = request.fields(#"(?:open|visit) (\S+)(?: in safari)?"#), fields[0].contains(":") {
      guard let url = URL(string: fields[0], encodingInvalidCharacters: false) else {
        throw AgentError(.invalidInput, "Supply one exact HTTPS address.")
      }
      return .openWebsite(url)
    }
    if let fields = request.fields(#"(?:open notes and )?(?:make|create) (?:a )?(?:local )?note(?: in notes)? (?:called |titled )?["“]([^"”]+)["”] (?:with (?:body |text )?)?["“]([^"”]+)["”]"#) {
      return .createNote(title: fields[0], body: fields[1])
    }
    if let fields = request.fields(#"(?:open notes and )?(?:make|create) (?:a )?shopping list(?: in notes)? with (.+)"#) {
      let items = fields[0].replacingOccurrences(of: #"(?i),\s*(?:and )?|\s+and\s+"#, with: "\n",
                                                 options: .regularExpression)
      return .createNote(title: "Shopping list", body: items)
    }
    return nil
  }

  private static func buttonName(_ input: String) throws -> String {
    guard let parts = input.fields(#"(?:the )?(?:["“]([^"“”]+)["”]|([^"“”]+?))(?: button)?"#)
    else { throw AgentError(.invalidInput, "Quote one exact button label.") }
    return parts[0]
  }

  private static func documentText(_ input: String) throws -> String {
    let text = input.trimmingCharacters(in: .whitespaces)
    if text.first == "\"" || text.first == "“" {
      guard let quoted = text.fields(#"["“]([^"”]+)["”]"#) else { throw clarification }
      return quoted[0]
    }
    // Disambiguate a second instruction from prose. Quoted text is always literal.
    if text.range(of: #"(?i)(?:\b(?:and|then)\b|[,;])\s*(?:save|close|quit|print|send|share|delete|open|run|publish|upload|export|email)\b"#,
                  options: .regularExpression) != nil {
      throw AgentError(.unsupported, "Only a new unsaved document is supported. Quote the text to include it literally.")
    }
    return text
  }
}

extension Command {
  package func validate() throws {
    switch self {
    case .workflow(let steps):
      guard (2...Planner.maximumGoals).contains(steps.count) else { throw Planner.invalidGoalCount }
      for (index, step) in steps.enumerated() {
        guard step.route != .workflow else { throw AgentError(.invalidInput, "Nested plans are unsupported.") }
        if case .useResults(let source, let destination) = step {
          guard source >= 0, source < index, steps[source].returnsItems else { throw Planner.missingSource }
          if case .note(let title) = destination { try Self.validateNoteTitle(title) }
        } else {
          try step.validate()
        }
      }
    case .useResults: throw Planner.missingSource
    case .clickButton(let app, let title, _):
      try ButtonTarget.validate(title, in: app)
    case .writeTextEdit(let text):
      try Self.validateEditorText(text)
    case .inspectPage(let app, let label):
      guard app.isBrave else { throw PageAction.unsupportedBrowser }
      if let label { try PageAction.validateName(label) }
    case .web(let app, let action):
      try action.validate(in: app)
    case .native(let app, let goal):
      try goal.validate(in: app)
    case .listMenus(_, let section?):
      try PageAction.validateName(section)
    case .openWebsite(let url, let browser):
      guard browser == .safari || browser.isBrave, url.absoluteString.utf8.count <= 2_048, url.normalizedWebAddress != nil else {
        throw AgentError(.unsupported, "Use an HTTPS address on the standard port without embedded credentials.")
      }
    case .createNote(let title, let body):
      try Self.validateNoteTitle(title)
      try Self.validateEditorText(body)
    case .findMenu(_, let item), .locateControl(_, let item):
      guard !item.menuLookupName.isEmpty, item.utf8.count <= 128
      else { throw AgentError(.invalidInput, "Provide one exact control or menu item name.") }
    default: break
    }
  }

  private static func validateNoteTitle(_ title: String) throws {
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 128,
          title.rangeOfCharacter(from: .controlCharacters) == nil, !title.contains(where: \.isNewline)
    else { throw AgentError(.invalidInput, "Supply a nonempty note title of up to 128 bytes.") }
  }

  private static func validateEditorText(_ text: String) throws {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 1_800,
          text.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n"))) == nil
    else { throw AgentError(.invalidInput, "Supply nonempty text of up to 1,800 bytes.") }
  }
}

extension String {
  var allowsUnboundInference: Bool {
    !contains(where: { "\"“”:/".contains($0) }) &&
      !matches(#".*\b(?:or|instead|unless|never|not|don['’]t|if|without|except|click|press|type|enter|visit|run|send|submit|post|delete|erase|save|share|buy|pay|install|quit|close|remove|replace|overwrite|upload|execute|download|publish|print)\b.*"#)
  }

  func fields(_ pattern: String) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: #"\A"# + pattern + #"\z"#, options: .caseInsensitive),
          let result = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self))
    else { return nil }
    return (1..<result.numberOfRanges).compactMap { i in
      Range(result.range(at: i), in: self).map { String(self[$0]) }
    }
  }

  func matches(_ pattern: String) -> Bool { fields(pattern) != nil }

  // Match the entire request. An app name alone is insufficient evidence that
  // a model-suggested activation would accomplish everything the user asked.
  func onlyAsksToOpen(_ app: AgentApp) -> Bool {
    let name = NSRegularExpression.escapedPattern(for: app.rawValue)
    return matches(
      #"(?:(?:can|could|would) you )?(?:please )?(?:open|launch|activate|focus(?: on)?|switch to|bring(?: up)?|show(?: me)?|start|go to|pull up) "#
        + #"(?:the )?(?:apple )?"# + name + #"(?: app(?:lication)?)?"#
        + #"(?: (?:forward|to (?:the )?front|to (?:the )?foreground|up))?(?: for me)?(?:,? please)?[.!?]?"#
    )
  }

  func mentions(_ word: String) -> Bool {
    range(of: #"(?i)\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b"#, options: .regularExpression) != nil
  }
}
