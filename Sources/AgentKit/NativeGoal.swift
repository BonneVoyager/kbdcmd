import Foundation

/// A desired state in a regular application window. Web content stays on
/// the page adapter, which additionally pins the active document and URL.
public enum NativeGoal: Equatable, Sendable {
  case adaptive(DesiredControl)
  case search(String, named: String? = nil, mode: SearchMode = .fillOnly)
  case showSearch(menu: [String]? = nil)
  case fill(String, named: String)
  case read(String)
  case toggle(String, on: Bool)
  case select(String)
  case selectRow(String)
  case selectItem(String)
  case choose(String, from: String)
  case scroll(Direction)

  public enum Direction: String, Sendable {
    case up, down, top = "to the top", bottom = "to the bottom", pageUp = "up one page", pageDown = "down one page"

    var byPage: Bool { self == .pageUp || self == .pageDown }

    func destination(from position: Double) -> Double {
      switch self {
      case .up, .pageUp: max(position - 0.2, 0)
      case .down, .pageDown: min(position + 0.2, 1)
      case .top: 0
      case .bottom: 1
      }
    }
  }
  public enum SearchMode: Sendable { case fillOnly, run }

  // Keep literal arguments out of the model's decision context.
  var constraint: String {
    switch self {
    case .adaptive(let goal): "\(goal.prototype.constraint) Requested purpose: \(goal.request)"
    case .search(_, _, .fillOnly): "Reveal the search box if needed. Fill once, empty only. Never submit."
    case .search(_, _, .run): "Run the requested search once in a native search field. Verify the query before confirming."
    case .showSearch: "Make the search box visible. Do not enter text."
    case .fill: "Fill the named field once, empty only. Never submit."
    case .read: "Read a short named field only."
    case .toggle(_, let on): "Set the requested switch \(on ? "on" : "off") only if needed."
    case .select, .selectItem, .selectRow, .choose: "Select the exact requested option only if needed."
    case .scroll(let direction): "Scroll \(direction.rawValue)."
    }
  }

  func role(for action: UIAction) -> InterfaceSummary.Control.Role? {
    switch action {
    case .pressButton: .button
    case .expand: .disclosure
    case .invokeMenu, .openPicker: .menuButton
    case .typeSearch, .prepareSearch, .submitSearch: .searchField
    case .typeText, .readText: .textField
    case .toggle: .toggle
    case .select:
      switch self {
      case .selectRow: .row
      case .selectItem: nil
      default: .radioButton
      }
    case .scroll: .scrollBar
    default: nil
    }
  }

  package var route: Route {
    switch self {
    case .adaptive(let goal): goal.prototype.route
    case .search(_, _, let mode): mode == .run ? .runSearch : .typeSearch
    case .showSearch(let path): path == nil ? .showSearch : .invokeMenu
    case .fill: .typeText
    case .read: .readText
    case .toggle: .toggle
    case .select, .selectItem, .selectRow, .choose: .select
    case .scroll: .scroll
    }
  }

  var intent: String {
    switch self {
    case .adaptive(let goal): goal.prototype.intent
    case .search(_, _, .fillOnly): "Type text in the search box of an application"
    case .search(_, _, .run): "Run a search for the supplied query in the selected native app"
    case .showSearch(let path): path == nil ? "Show the search box" : "Invoke the exact menu item to reveal a search box"
    case .fill: "Fill the named empty text field with supplied text"
    case .read: "Read the text from the named field"
    case .toggle: "Set a named switch to the requested on or off state"
    case .select, .selectItem, .selectRow, .choose: "Select a named option"
    case .scroll: "Scroll the window in the requested direction"
    }
  }

  var result: String {
    switch self {
    case .adaptive(let goal): goal.prototype.result
    case .search(_, _, .fillOnly): "Verified the text in the app’s search box. Enter was not pressed."
    case .search(_, _, .run): "Verified the query and submitted it to the app’s search field."
    case .showSearch: "Verified that the search box is visible."
    case .fill: "Verified the text in the requested field. Enter was not pressed."
    case .read: "Read the requested field."
    case .toggle(_, let on): "Verified that the switch is \(on ? "on" : "off")."
    case .select, .selectItem, .selectRow, .choose: "Verified the requested selection."
    case .scroll(let direction): "Verified scrolling \(direction.rawValue) or reaching the end of the range."
    }
  }

  func preview(in app: AgentApp) -> String {
    switch self {
    case .adaptive(let goal): return goal.preview
    case .showSearch(let path):
      let action = path.map { " using “\($0.joined(separator: " → "))”" } ?? ""
      return "Show the search box in \(app.rawValue)\(action) if needed."
    case .search(let text, let name, let mode):
      let field = name.map { "“\($0)” search box" } ?? "search box"
      if mode == .run {
        return "Use “\(text)” in the \(field) in \(app.rawValue), verify the query and submit the search. Keep any different text intact."
      }
      return "Fill the empty \(field) in \(app.rawValue) with “\(text)” without pressing Enter. The app may search as you type."
    case .fill(let text, let name):
      return "Fill the empty “\(name)” field in \(app.rawValue) with “\(text)” without pressing Enter."
    case .read(let name):
      return "Read up to 1,024 bytes from the “\(name)” field in \(app.rawValue) and display the result."
    case .toggle(let name, let on):
      return "Turn \(on ? "on" : "off") “\(name)” in \(app.rawValue) if needed."
    case .select(let name), .selectItem(let name):
      return "Select “\(name)” in \(app.rawValue) if needed."
    case .selectRow(let name):
      return "Select the row “\(name)” in \(app.rawValue) without opening it."
    case .choose(let option, let picker):
      return "Open the “\(picker)” dropdown in \(app.rawValue) and select “\(option)” if needed."
    case .scroll(let direction):
      let step = direction == .up || direction == .down ? " by up to 20% of the vertical range" : ""
      return "Scroll \(direction.rawValue)\(step) in \(app.rawValue)."
    }
  }

  package static let searchNames: Set<String> = ["search", "show search", "find", "szukaj", "znajdź"]

  package static func isSensitive(_ label: String) -> Bool {
    label.range(of: #"(?i)\b(?:pass(?:word|code|phrase|key)s?|credentials?|pins?|secrets?|tokens?|keychains?|one.time|otp|2fa|api keys?|private keys?|verification codes?|credit cards?|debit cards?|bank account numbers?|routing numbers?|security codes?|address bar|url|hasł[oa]|kod|log ?in|sign ?in)\b"#,
                options: .regularExpression) != nil
  }

  static func isSearchMenu(_ components: [String]) -> Bool {
    let path = components.map(\.menuLookupName)
    return (2...3).contains(path.count)
      && ["edit", "view", "find", "search", "edycja", "widok"].contains(path[0])
      && path.dropFirst().allSatisfy(searchNames.contains)
  }

  package static func validateScope(_ app: AgentApp) throws {
    let excluded = ["com.google.chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.browser",
                    "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable"]
    guard !app.isBrave, app != .safari, !app.limitsInteraction, !excluded.contains(app.identifier.lowercased()) else {
      throw AgentError(.unsupported, "This app needs a dedicated control adapter.")
    }
  }

  package func validate(in app: AgentApp) throws {
    // Only the pinned document's vertical scrollbar is accessible through
    // this operation. Browser text, buttons and menus stay out of scope.
    if case .scroll = self, app == .safari || app.isBrave { return }
    try Self.validateScope(app)
    func validateField(_ name: String) throws {
      try PageAction.validateName(name)
      guard !Self.isSensitive(name) else {
        throw AgentError(.unsupported, "Choose a non-sensitive text field.")
      }
    }
    func validateLine(_ text: String) throws {
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= 1_024, text.rangeOfCharacter(from: .controlCharacters) == nil,
            !text.contains(where: \.isNewline) else {
        throw AgentError(.invalidInput, "Supply one line of text up to 1,024 bytes.")
      }
    }
    switch self {
    case .adaptive(let goal):
      try goal.validate(in: app)
    case .search(let text, let name, _):
      if let name { try validateField(name) }
      try validateLine(text)
    case .fill(let text, let name):
      try validateField(name)
      try validateLine(text)
    case .read(let name):
      try validateField(name)
    case .toggle(let name, _), .select(let name), .selectItem(let name), .selectRow(let name):
      try ButtonTarget.validate(name, in: app)
    case .choose(let option, let picker):
      try ButtonTarget.validate(option, in: app)
      try ButtonTarget.validate(picker, in: app)
    case .scroll: break
    case .showSearch(let path):
      if let path, !Self.isSearchMenu(path) {
        throw AgentError(.unsupported, "Only a Find or Search menu path with a verifiable search box can be invoked.")
      }
    }
  }
}

extension Command {
  func submittingQuery() throws -> Command {
    guard case .native(let app, .search(let query, let name, .fillOnly)) = self else {
      throw AgentError(.unsupported, "Specify one native search box and its query before asking to search.")
    }
    return .native(app, .search(query, named: name, mode: .run))
  }
}

extension Planner {
  /// Filling a search box never submits the query. Accept an explicit
  /// no-submit qualifier only at the end of the instruction.
  static func withoutSubmitQualifier(_ request: String) -> String {
    let key = #"(?:the )?(?:return|enter)(?: key)?"#
    let subject = #"(?: it| (?:the |this )?(?:search|query))?"#
    let without = #"without (?:actually )?(?:(?:pressing|hitting) \#(key)|submitting\#(subject)|running the search)"#
    let negative = #"(?:don['’]?t|do not) (?:actually )?(?:submit\#(subject)|(?:press|hit) \#(key)|(?:run the )?search)"#
    let field = #"the (?:search )?(?:box|bar|field)"#
    let fill = #"(?:just|only) (?:fill (?:in )?\#(field)|type (?:it|the query)(?: in)?)"#
    let leave = #"(?:leave it (?:unsubmitted|in \#(field))|no (?:pressing |hitting )?\#(key))"#
    let instruction = #"(?:and |but )?(?:please )?(?:\#(without)|\#(negative)|\#(leave)|\#(fill))"#
    return request.replacingOccurrences(
      of: #"(?i)[,.]? (?:\#(instruction)|and wait)(?: yet)?(?:,? please)?[.!?]?\z"#,
      with: "", options: .regularExpression)
  }

  static func nativeCommand(_ request: String, apps: [AgentApp], spoken: Bool = false) throws -> Command? {
    let searchRequest = withoutSubmitQualifier(request)
    let literal = spoken ? #"(?:["“]([^"“”]+)["”]|([^"“”]+?))"# : #"["“]([^"“”]+)["”]"#
    let box = #" (?:the |a )?(?:\#(literal) )?search (?:box|field|bar)"#
    let suffix = #" (?:in|on) (.+?)[.!?]?"#
    // Keep an explicit no-submit qualifier authoritative, even for
    // "search for …". The quoted query is never parsed as instructions.
    let mode: NativeGoal.SearchMode = request == searchRequest ? .run : .fillOnly
    if let parts = searchRequest.fields(#"(?:please )?(?:search(?: for)?|look up) \#(literal)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .native(app, .search(parts[0], mode: mode))
    }
    if let parts = searchRequest.fields(#"(?:please )?search (?:in )?(.+?) for \#(literal)[.!?]?"#),
       let app = try AgentApp.resolve(parts[0], additionalApps: apps) {
      return .native(app, .search(parts[1], mode: mode))
    }
    if let parts = request.fields(#"(?:please )?(?:show|reveal|open) (?:the )?search (?:box|bar|field)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[0], additionalApps: apps) {
      return .native(app, .showSearch())
    }
    if let parts = request.fields(#"(?:please )?(?:invoke|choose) (?:the )?menu \#(literal)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      let path = parts[0].components(separatedBy: CharacterSet(charactersIn: ">→")).map { $0.trimmingCharacters(in: .whitespaces) }
      return .native(app, .showSearch(menu: path))
    }
    if let parts = searchRequest.fields(#"(?:please )?(?:type|enter|put) \#(literal) (?:in|into)\#(box)\#(suffix)"#),
       let app = try AgentApp.resolve(parts.last!, additionalApps: apps) {
      return .native(app, .search(parts[0], named: parts.count == 3 ? parts[1] : nil))
    }
    if let parts = searchRequest.fields(#"(?:please )?fill\#(box) in (.+?) with \#(literal)[.!?]?"#),
       let app = try AgentApp.resolve(parts[parts.count - 2], additionalApps: apps) {
      return .native(app, .search(parts.last!, named: parts.count == 3 ? parts.first : nil))
    }
    let field = #" (?:the )?\#(literal) (?:text )?field"#
    if let parts = request.fields(#"(?:please )?(?:type|enter|put) \#(literal) (?:in|into)\#(field)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[2], additionalApps: apps) {
      return .native(app, .fill(parts[0], named: parts[1]))
    }
    if let parts = request.fields(#"(?:please )?fill\#(field) in (.+?) with \#(literal)[.!?]?"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .native(app, .fill(parts[2], named: parts[0]))
    }
    if let parts = request.fields(#"(?:please )?read\#(field)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .native(app, .read(parts[0]))
    }
    if let parts = request.fields(#"(?:please )?(?:turn|switch) (on|off) (?:the )?\#(literal)(?: switch| checkbox)?\#(suffix)"#),
       let app = try AgentApp.resolve(parts[2], additionalApps: apps) {
      return .native(app, .toggle(parts[1], on: parts[0].lowercased() == "on"))
    }
    if let parts = request.fields(#"(?:please )?(?:set|turn|switch) (?:the )?\#(literal)(?: switch| checkbox)? (?:to )?(on|off)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[2], additionalApps: apps) {
      return .native(app, .toggle(parts[0], on: parts[1].lowercased() == "on"))
    }
    if let parts = request.fields(#"(?:please )?(?:select|choose) (?:the )?\#(literal) (?:row|list item)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .native(app, .selectRow(parts[0]))
    }
    if let parts = request.fields(#"(?:please )?(?:select|choose) \#(literal) from (?:the )?\#(literal)(?: dropdown| picker)?\#(suffix)"#),
       let app = try AgentApp.resolve(parts[2], additionalApps: apps) {
      return .native(app, .choose(parts[0], from: parts[1]))
    }
    if let parts = request.fields(#"(?:please )?(?:select|choose) (?:the )?\#(literal)(?: tab| option)?\#(suffix)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      let generic = spoken && !request.matches(#".+ (?:option|tab) (?:in|on) .+"#)
      return .native(app, generic ? .selectItem(parts[0]) : .select(parts[0]))
    }
    if let parts = request.fields(#"(?:please )?scroll (up|down)\#(suffix)"#),
       let app = try AgentApp.resolve(parts[1], additionalApps: apps) {
      return .native(app, .scroll(parts[0].lowercased() == "down" ? .down : .up))
    }
    return nil
  }
}
