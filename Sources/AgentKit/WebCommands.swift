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
    let search = #"(?:["“]([^"“”]+)["”] )?search (?:box|field|bar)"#
    let suffix = #" (?:in|on) (?:"# + page + #" in )?"# + browser + #"(?: without pressing Enter)?"#
    if let fields = request.fields(type + search + suffix) {
      return try .web(brave(), .typeSearch(fields[0], named: fields.count > 1 ? fields[1] : nil))
    }
    let scope = #" (?:on|in) (?:"# + page + #" in "# + browser + #"|(?:the )?"# + browser + #" (?:page|tab))"#
    if let fields = request.fields(#"(?:locate|look for|find) "# + title + scope) {
      return try .inspectPage(brave(), matching: fields[0])
    }
    if let fields = request.fields(#"(?:click|press|tap) (?:on )?(?:the )?(button|link) (?:called|named) "# + title + scope) {
      return try .web(brave(), .click(fields[1], role: PageRole(rawValue: fields[0].lowercased())))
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

/// Each service owns its fixed HTTPS prefix. A query is always encoded as
/// one parameter and the preview uses that same mapping in reverse.
private enum SearchSite: String, CaseIterable {
  case brave = "Brave Search", google = "Google", duck = "DuckDuckGo"
  case video = "YouTube", code = "GitHub", encyclopedia = "Wikipedia", maps = "Google Maps"

  init(_ spoken: String) {
    let name = spoken.lowercased().replacingOccurrences(of: " ", with: "")
    self = Self.allCases.first { $0.rawValue.lowercased().replacingOccurrences(of: " ", with: "") == name } ?? .brave
  }

  var prefix: String {
    switch self {
    case .brave: "https://search.brave.com/search?q="
    case .google: "https://www.google.com/search?q="
    case .duck: "https://duckduckgo.com/?q="
    case .video: "https://www.youtube.com/results?search_query="
    case .code: "https://github.com/search?q="
    case .maps: "https://www.google.com/maps/search/?api=1&query="
    case .encyclopedia: "https://en.wikipedia.org/w/index.php?title=Special%3ASearch&fulltext=1&search="
    }
  }

  func address(for query: String) -> URL? {
    let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    guard let encoded = query.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
    return URL(string: prefix + encoded)
  }
}

extension Planner {
  static let webProvider = #"(?:the web|the internet|online|google(?: maps)?|brave search|duck ?duck ?go|you ?tube|git ?hub|wikipedia)"#
  static let webEngine = #"(?:\#(webProvider)|brave(?: browser)?|safari)"#

  /// Only an explicit web/engine request can submit a query. An unqualified
  /// "search for ..." always belongs to a local app or asks for clarification.
  static func webNavigation(_ request: String, spoken: Bool, apps: [AgentApp]) throws -> Command? {
    func browser(_ name: String) throws -> AgentApp {
      guard name.lowercased().hasPrefix("brave") else { return .safari }
      guard let app = try AgentApp.resolve(AgentApp.braveIdentifier, additionalApps: apps) else {
        throw PageAction.unsupportedBrowser
      }
      return app
    }
    let base = withoutSubmitQualifier(request)
    if let parts = base.fields(#"(?:please )?search (\#(webEngine)) for (.+)"#)
      ?? base.fields(#"(?:please )?(google) (.+)"#) {
      let engine = parts[0].lowercased()
      let scoped = parts[1].fields(#"(.+) (?:in|using) (safari|brave(?: browser)?)"#)
      let destination = try browser(scoped?[1] ?? engine)
      let raw = scoped?[0] ?? parts[1]
      let query = raw.fields(#"["“]([^"“”]+)["”]"#)?.first ?? raw
      guard !NativeGoal.isSensitive(query),
            !query.matches(#".*\b(?:clipboard|selected text|highlighted text|my selection|this selection)\b.*"#) else {
        throw AgentError(.unsupported, "That query may include private information. I didn’t send it to a search engine.")
      }
      guard !query.contains(where: { "\"“”".contains($0) }), query.utf8.count <= 1_024,
            !query.matches(#".*\b(?:don['’]t|do not|without submitting|instead of|unless)\b.*"#) else {
        throw AgentError(.invalidInput, "Say one search query, including the search engine you want.")
      }
      if request != base {
        guard spoken, engine.hasPrefix("brave"), destination.isBrave else {
          throw AgentError(.unsupported, "To fill without submitting, say “Type hiking trails into the search box in Brave”.")
        }
        return .workflow([.openWebsite(.braveSearch, browser: destination), .web(destination, .typeSearch(query))])
      }
      guard let url = SearchSite(engine).address(for: query) else { throw AgentError(.invalidInput, "Invalid search text.") }
      return .openWebsite(url, browser: destination)
    }
    // Spoken paths support literal, simple components. Do not synthesize a
    // protocol, port, userinfo, query or fragment from additional phrases.
    let action = #"(?:go to|open|visit|navigate to|take me to) (?:the website )?"#
    let hostPattern = #"(?:(?:[a-z0-9-]+ dot )+[a-z]{2,12}|\#(URL.domainPattern))"#
    let browserSuffix = #"(?: (?:in|using) (Safari|Brave(?: Browser)?))?"#
    if spoken, request.mentions("slash"), let parts = request.fields(action + #"(\#(hostPattern))((?:(?:/| slash )[a-z0-9_][a-z0-9._-]*){1,8})"# + browserSuffix) {
      let host = parts[0].lowercased().replacingOccurrences(of: " dot ", with: ".")
      let path = parts[1].replacingOccurrences(of: " slash ", with: "/", options: .caseInsensitive)
      guard !path.contains(".."), !NativeGoal.isSensitive(path),
            let url = try websiteAddress(host + path, explicitSite: parts.count == 3) else {
        throw AgentError(.unsupported, "Say the exact website, followed by slash and a simple path.")
      }
      return try .openWebsite(url, browser: browser(parts.count == 3 ? parts[2] : "Safari"))
    }
    guard spoken, let parts = request.fields(action + #"((?:[\w-]+ dot )+[a-z]{2,12}|\S+)"# + browserSuffix),
          request.matches(#"(?:go to|navigate to|take me to) .+"#) || parts[0].matches(#".+ dot .+"#)
          || request.mentions("website") || request.mentions("using") else { return nil }
    let host = parts[0].replacingOccurrences(of: " dot ", with: ".", options: .caseInsensitive)
    guard let url = try websiteAddress(host, explicitSite: parts.count > 1 || host.hasPrefix("https://")) else { return nil }
    return try .openWebsite(url, browser: browser(parts.count == 2 ? parts[1] : "Safari"))
  }
}

extension URL {
  func navigationPreview(in browser: AgentApp) -> String {
    for site in SearchSite.allCases where absoluteString.hasPrefix(site.prefix) {
      guard let query = absoluteString.dropFirst(site.prefix.count).removingPercentEncoding,
            query.rangeOfCharacter(from: .controlCharacters) == nil,
            site.address(for: query) == self else { break }
      return "Search \(site.rawValue) for “\(query)” in \(browser.rawValue). This sends your query to \(site.rawValue)."
    }
    return "Open \(absoluteString) in \(browser.rawValue)."
  }
}
