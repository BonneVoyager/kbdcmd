import Foundation

/// A first Accessibility query can cause Chromium to build the page tree.
/// Only an initial read may be repeated, before there is an approved target.
package struct PageNotReady: Error {
  package let observation: NavigationObservation
  let identity: PageIdentity?

  package init(_ observation: NavigationObservation = .documentMissing) {
    self.observation = observation
    self.identity = nil
  }

  init(_ observation: NavigationObservation, on identity: PageIdentity) {
    self.observation = observation
    self.identity = identity
  }

  var failure: AgentError {
    let incomplete = observation == .windowIncomplete || observation == .fieldScanIncomplete
    return AgentError(incomplete ? .limitReached : .unsupported, observation.problem)
  }
}

/// A confirmed empty browser is different from an unreadable or busy page.
package struct EmptyBraveTab: Error {
  package init() {}
}

package extension URL {
  static let braveSearch = URL(string: "https://search.brave.com/")!

  var isBlankBravePage: Bool {
    switch absoluteString.lowercased() {
    case "about:blank", "brave://newtab", "brave://newtab/", "chrome://newtab", "chrome://newtab/",
         "brave://new-tab-page/", "chrome://new-tab-page/", "chrome-search://local-ntp/local-ntp.html":
      true
    default: false
    }
  }
}

/// Chromium also exposes some site searches as plain text fields or editable
/// combo boxes. A label must identify the purpose before reading any value.
package enum PageSearchField {
  package static let queryLimit = 64

  package static func name(explicitSearch: Bool, secure: Bool, label: String?, placeholder: String?) -> String? {
    guard !secure else { return nil }
    let names = [label, placeholder].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    if explicitSearch { return names.first ?? "Search" }
    // A passing mention of search in a feedback form is insufficient.
    guard let name = names.first, name.utf8.count <= 128,
          name.range(of: #"(?i)\A(?:(?:search|szukaj|wyszukaj|wyszukiwarka)\b|[\p{L}\d.-]+ search[.…:]?\z)"#,
                     options: .regularExpression) != nil
    else { return nil }
    return name
  }
}

/// Navigation and inspection pin both URL and document, so a subsequent
/// action cannot silently pick a new tab with the same address.
/// Neither the address nor the handle is serialized or sent to the planner.
struct PageIdentity {
  let url: URL
  let document: AnyHashable

  func verify(_ observed: PageIdentity?) throws {
    guard let observed, url.matchesWebAddress(observed.url),
          document == observed.document else { throw AgentError.stale }
  }
}

/// Only short control labels and the origin appear in inspection results.
public struct PageSummary {
  let identity: PageIdentity
  let origin: String
  let items: [String]
  let truncated: Bool
  let controls: [(role: PageRole, state: ButtonTarget.State)]

  func answer(_ question: VoiceGuide.PageQuestion, in app: AgentApp) -> Outcome {
    switch question {
    case .commands: return suggestions(in: app)
    case .site: return Outcome(.success, "You’re on \(origin).")
    case .links:
      let names = controls.compactMap { role, state -> String? in
        guard role == .link, let name = state.label, VoiceGuide.safeLabel(name) else { return nil }
        return name
      }
      let message = names.isEmpty ? "No readable link labels found on \(origin)." : "Links on \(origin)"
      return Outcome(.success, message, partial: truncated || names.count > 12, items: Array(names.prefix(12)))
    }
  }

  private func suggestions(in app: AgentApp) -> Outcome {
    var phrases: [String] = []
    if !truncated {
      for (role, state) in controls where state.enabled == true {
        if role == .searchField {
          if controls.filter({ $0.role == .searchField }).count == 1 {
            phrases.append("Type project updates into the search box in Brave")
          }
        } else if let label = state.label, VoiceGuide.safeLabel(label),
                  controls.filter({ ButtonTarget.matches($0.state.label, label) }).count == 1,
                  (try? PageAction.click(label, role: role).validate(in: app)) != nil {
          phrases.append("Click the \(label) \(role.rawValue) on this page")
        }
      }
    }
    let message = phrases.isEmpty ? "No unique, supported controls found on \(origin)." : "Try saying these on \(origin)"
    return Outcome(.success, message, partial: truncated, items: Array(phrases.prefix(12)))
  }
}

/// Avoid loading the names and destinations of every link on a long page
/// when the only requested operation is filling a search field.
public enum PageRead {
  case overview, searchFields, buttonsAndLinks, address

  package func includes(input: Bool) -> Bool {
    switch self {
    case .overview: true
    case .searchFields: input
    case .buttonsAndLinks: !input
    case .address: false
    }
  }
}

package struct PageControl<Node: Equatable>: Equatable {
  package let node: Node
  package let role: PageRole
  package let state: ButtonTarget.State
  package let destination: URL?

  package init(_ node: Node, role: PageRole, label: String, enabled: Bool?, destination: URL? = nil,
               expanded: Bool? = nil, selected: Bool? = nil) {
    self.node = node
    self.role = role
    self.state = .init(label: label, enabled: enabled, expanded: expanded, selected: selected)
    self.destination = destination
  }

  var label: String { state.label ?? "" }

  var description: String {
    var parts = [role.rawValue, String(label.prefix(100))]
    if let enabled = state.enabled { parts.append(enabled ? "enabled" : "disabled") }
    return parts.joined(separator: " · ")
  }

  var fact: UIFact {
    switch role {
    case .searchField: .emptySearchField
    case .button: .pageButton
    case .link: .pageLink
    }
  }
}

package struct PageSnapshot<Node: Hashable> {
  package let document: Node
  package let url: URL
  package let controls: [PageControl<Node>]
  let truncated: Bool
  let usedFieldQuery: Bool
  let origin: String
  var identity: PageIdentity { PageIdentity(url: url, document: document) }

  package init(document: Node, url: URL, controls: [PageControl<Node>], truncated: Bool = false,
               fieldQuery: [PageControl<Node>]? = nil) throws {
    guard url.normalizedWebAddress != nil, let host = url.host else {
      throw AgentError(.unsupported, "Select a regular HTTPS page in Brave.")
    }
    self.document = document
    self.url = url
    // A native query can complete a partial field scan only if it accounts
    // for every field already seen. Conflicting observations are inconclusive.
    if truncated, let fields = fieldQuery, (1...PageSearchField.queryLimit).contains(fields.count),
       fields.allSatisfy({ $0.role == .searchField }),
       Set(fields.map(\.node)).count == fields.count, controls.allSatisfy(fields.contains) {
      self.controls = fields
      self.truncated = false
      self.usedFieldQuery = true
    } else {
      self.controls = controls
      self.truncated = truncated
      self.usedFieldQuery = false
    }
    self.origin = "https://" + host
  }

  func sameDocument(as other: Self) -> Bool {
    document == other.document && url.matchesWebAddress(other.url)
  }

  package func summary(matching name: String?) throws -> PageSummary {
    let found = name.map { label in controls.filter { ButtonTarget.matches($0.label, label) } } ?? controls
    if name != nil && found.isEmpty {
      guard !truncated else { throw Self.incomplete }
      throw AgentError(.unsupported, "No matching page control was exposed.")
    }
    return PageSummary(identity: identity, origin: origin, items: found.prefix(InterfaceSummary.limit).map(\.description),
                       truncated: truncated || found.count > InterfaceSummary.limit,
                       controls: found.prefix(InterfaceSummary.limit).map { ($0.role, $0.state) })
  }

  static var incomplete: AgentError {
    AgentError(.limitReached, "The page search was incomplete. No control can be selected safely.")
  }

  func resolve(_ action: PageAction) throws -> PageControl<Node> {
    guard !truncated else { throw Self.incomplete }
    let matches = controls.filter { control in
      switch action {
      case .typeSearch(_, let name):
        return control.role == .searchField && (name.map { ButtonTarget.matches(control.label, $0) } ?? true)
      case .click(let name, let role):
        return control.role != .searchField && (role == nil || role == control.role)
          && ButtonTarget.matches(control.label, name)
      }
    }
    guard let control = matches.first else {
      throw AgentError(.unsupported, "No matching page control. Use Inspect page in Brave to see available labels.")
    }
    guard matches.count == 1 else {
      if case .typeSearch = action {
        throw AgentError(.ambiguousTarget, "Multiple search boxes match. Name one, for example Type “text” into the “Search docs” search box in Brave.")
      }
      throw AgentError(.ambiguousTarget, "Multiple page controls match. Specify a unique label and control type.")
    }
    guard control.state.enabled == true else { throw AgentError(.unsupported, "The page control is unavailable.") }
    if control.role == .link {
      guard let target = control.destination, target.normalizedWebAddress != nil,
            target.absoluteString.utf8.count <= 2_048, !url.matchesWebAddress(target) else {
        throw AgentError(.unsupported, "The link needs a distinct, verifiable HTTPS destination.")
      }
    }
    return control
  }
}

/// Both the real adapter and fixtures run the same approval binding and
/// verification. Handles never leave their adapter or reach the planner.
@MainActor package protocol PageSurface {
  associatedtype Node: Hashable
  func snapshot(_ read: PageRead, frontmost: Bool) throws -> PageSnapshot<Node>
  func searchField(_ control: PageControl<Node>, contains text: String) throws -> Bool
  func canPress(_ control: PageControl<Node>) -> Bool
  func apply(_ action: PageAction, to control: PageControl<Node>, on page: PageSnapshot<Node>) throws
}

package extension PageSurface {
  /// Retry a loading search page only before binding an action. Subsequent
  /// reads must still match the approved document and control.
  func initialSnapshot(_ read: PageRead) throws -> PageSnapshot<Node> {
    let page = try snapshot(read, frontmost: false)
    if read == .searchFields, page.url.matchesWebAddress(.braveSearch) {
      if page.truncated { throw PageNotReady(.fieldScanIncomplete, on: page.identity) }
      if page.controls.isEmpty { throw PageNotReady(.searchFieldMissing, on: page.identity) }
    }
    return page
  }

  func preparePageAction(_ action: PageAction, in app: AgentApp) throws -> PreparedStep {
    try action.validate(in: app)
    let read: PageRead = switch action {
    case .typeSearch: .searchFields
    case .click: .buttonsAndLinks
    }
    let page = try initialSnapshot(read)
    let control = try page.resolve(action)
    try PageAction.validateName(control.label)
    if control.role == .searchField {
      guard try searchField(control, contains: "") else {
        throw AgentError(.unsupported, "Choose an empty, writable search box. Existing text will be preserved.")
      }
    } else {
      try ButtonTarget.validate(control.label, in: app)
      guard canPress(control) else { throw ButtonTarget.disabled }
    }
    let description = control.role == .searchField ? "search box" : control.role.rawValue
    var target = "\(app.approvalName) → \(page.origin) → \(description) “\(control.label)”"
    if let link = control.destination { target += " → \(link.absoluteString)" }
    let step = PreparedStep(target: target, source: control.fact) {
      let current = try snapshot(read, frontmost: true)
      guard current.sameDocument(as: page), try current.resolve(action) == control else { throw AgentError.stale }
      if control.role == .searchField, try !searchField(control, contains: "") { throw AgentError.stale }
      if control.role != .searchField, !canPress(control) { throw AgentError.stale }
      try Task.checkCancellation()
      try apply(action, to: control, on: current)
    } check: {
      let after: PageSnapshot<Node>
      do { after = try snapshot(control.role == .link ? .address : read, frontmost: true) }
      catch is PageNotReady where control.role == .link { return .pending }
      if control.role == .link, let url = control.destination {
        if url.matchesWebAddress(after.url) { return .verified }
        guard after.sameDocument(as: page) else {
          throw AgentError(.verificationFailed, "Brave did not show the approved link destination. Check the tab.")
        }
        return .pending
      }
      guard page.sameDocument(as: after) else { throw AgentError.stale }
      guard !after.truncated else { throw PageSnapshot<Node>.incomplete }
      let observed = after.controls.first { $0.node == control.node }
      switch action {
      case .typeSearch(let text, _):
        guard observed?.role == .searchField, observed?.label == control.label else { throw AgentError.stale }
        return try searchField(control, contains: text) ? .verified : .pending
      case .click:
        if let observed { return observed.state.changed(from: control.state) ? .verified : .pending }
        let replaced = after.controls.contains { $0.role == .button && ButtonTarget.matches($0.label, control.label) }
        return replaced ? .pending : .verified
      }
    }
    step.pageIdentity = page.identity
    step.usedFieldQuery = page.usedFieldQuery
    return step
  }
}
