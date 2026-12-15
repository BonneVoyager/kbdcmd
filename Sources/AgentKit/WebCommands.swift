import Foundation

public enum PageRole: String, Sendable, Decodable {
  case searchField, button, link
}

public enum PageAction: Equatable, Sendable {
  case typeSearch(String, named: String? = nil)
  case click(String, role: PageRole? = nil)

  static var unsupportedBrowser: AgentError {
    AgentError(.unsupported, "Choose Brave Browser installed in /Applications or ~/Applications.")
  }

  static func validateName(_ label: String) throws {
    guard !label.isEmpty, label.utf8.count <= 128,
          label == label.trimmingCharacters(in: .whitespacesAndNewlines),
          label.rangeOfCharacter(from: .controlCharacters) == nil,
          !label.contains(where: { $0.isNewline || "\"“”".contains($0) })
    else { throw AgentError(.invalidInput, "Specify one exact page control label.") }
  }

  package func validate(in app: AgentApp) throws {
    guard app.isBrave else { throw Self.unsupportedBrowser }
    switch self {
    case .typeSearch(let text, let name):
      if let name { try Self.validateName(name) }
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= 1_024, text.rangeOfCharacter(from: .controlCharacters) == nil,
            !text.contains(where: \.isNewline) else {
        throw AgentError(.invalidInput, "Supply one line of search text up to 1,024 bytes.")
      }
    case .click(let label, let role):
      guard role != .searchField else { throw AgentError(.unsupported, "Use Type to fill a search box.") }
      try Self.validateName(label)
      try ButtonTarget.validate(label, in: app)
    }
  }
}

extension Planner {
  private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  /// Only infer HTTPS for a complete DNS name. Preserve the user's path,
  /// query and fragment, and let Command.validate enforce the URL policy.
  static func websiteAddress(_ text: String, explicitSite: Bool) throws -> URL? {
    let address: String
    if let host = text.fields(#"(\#(URL.domainPattern))(?::443)?(?:[/?#].*)?"#)?.first, host.utf8.count <= 253 {
      if !explicitSite {
        // An unqualified "Open" can also name an app, a bundle ID or a file.
        // Resolve apps first and require macOS to recognize the entire link.
        let range = NSRange(text.startIndex..., in: text)
        guard !host.lowercased().hasSuffix(".app"),
              links?.firstMatch(in: text, range: range)?.range == range else { return nil }
      }
      address = "https://" + text
    } else {
      guard text.contains(":") else { return nil }
      address = text
    }
    guard let url = URL(string: address, encodingInvalidCharacters: false) else {
      throw AgentError(.invalidInput, "Supply one exact HTTPS address.")
    }
    return url
  }

  /// Page interactions require an explicit page or search-box scope. A toolbar
  /// command such as "Click Back in Brave Browser" must never reach a website.
  static func parseBrave(_ request: String, additionalApps: [AgentApp]) throws -> Command? {
    let browser = #"(?:Brave(?: Browser)?|com\.brave\.Browser)"#
    let page = #"(?:the )?(?:(?:current|active) )?(?:(?:web ?)?page|tab)"#
    func brave() throws -> AgentApp {
      guard let app = try AgentApp.resolve(AgentApp.braveIdentifier, additionalApps: additionalApps),
            app.isBrave else { throw PageAction.unsupportedBrowser }
      return app
    }
    if request.matches(#"(?:please )?(?:open|visit) Brave Search(?: in "# + browser + #")?"#) {
      return try .openWebsite(.braveSearch, browser: brave())
    }
    if let text = request.fields(#"(?:please )?(?:open|visit) (\S+) in \#(browser)[.!?]?"#)?.first,
       let address = try websiteAddress(text, explicitSite: true) {
      return try .openWebsite(address, browser: brave())
    }
    if request.matches(#"inspect "# + page + #" in "# + browser)
        || request.matches(#"inspect (?:the )?"# + browser + #" (?:page|tab)"#) {
      return try .inspectPage(brave())
    }
    let title = #"(?:["“]([^"“”]+)["”]|([^"“”]+?))"#
    let type = #"(?:please )?(?:type|enter|put) "# + title + #" (?:into|in) (?:(?:the|a|its) )?"#
    let search = #"(?:["“]([^"“”]+)["”] )?search (?:box|field)"#
    let suffix = #" (?:in|on) (?:"# + page + #" in )?"# + browser + #"(?: without pressing Enter)?"#
    if let fields = request.fields(type + search + suffix) {
      return try .web(brave(), .typeSearch(fields[0], named: fields.count > 1 ? fields[1] : nil))
    }
    let scope = #" (?:on|in) (?:"# + page + #" in "# + browser + #"|(?:the )?"# + browser + #" (?:page|tab))"#
    if let fields = request.fields(#"(?:locate|look for|find) "# + title + scope) {
      return try .inspectPage(brave(), matching: fields[0])
    }
    if let fields = request.fields(#"(?:please )?(click|press|follow) (?:on )?(?:the )?"# + title + #"(?: (button|link))?"# + scope) {
      let role = fields.count > 2 ? PageRole(rawValue: fields[2].lowercased()) : nil
      let follow = fields[0].lowercased() == "follow"
      guard !follow || role != .button else { throw AgentError(.invalidInput, "Follow requires a link.") }
      return try .web(brave(), .click(fields[1], role: follow ? .link : role))
    }
    // Never ask a model to reinterpret malformed text-entry requests.
    if request.matches(#"(?:please )?(?:type|enter|put) .+ (?:in|on) "# + browser + #"(?: .*)?"#) {
      throw AgentError(.unsupported, "Use Type “text” into the search box in Brave. Submission is separate.")
    }
    return nil
  }
}
