import Foundation

/// A first Accessibility query can cause Chromium to build the page tree.
/// Only an initial read may be repeated, before there is an approved target.
package struct PageNotReady: Error {
  package init() {}
}

/// Chromium also exposes some site searches as plain text fields or editable
/// combo boxes. A label must identify the purpose before reading any value.
package enum PageSearchField {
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

/// Only short control labels and the origin leave the page adapter. No field
/// values, page text, query strings or link destinations appear in inspection.
public struct PageSummary {
  let origin: String
  let items: [String]
  let truncated: Bool
}

/// Avoid loading the names and destinations of every link on a long page
/// when the only requested operation is filling a search field.
package enum PageRead {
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

package struct PageSnapshot<Node: Equatable> {
  package let document: Node
  package let url: URL
  package let controls: [PageControl<Node>]
  let truncated: Bool
  let origin: String

  package init(document: Node, url: URL, controls: [PageControl<Node>], truncated: Bool = false) throws {
    guard url.normalizedWebAddress != nil, let host = url.host else {
      throw AgentError(.unsupported, "Select a regular HTTPS page in Brave.")
    }
    self.document = document
    self.url = url
    self.controls = controls
    self.truncated = truncated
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
    return PageSummary(origin: origin, items: found.prefix(InterfaceSummary.limit).map(\.description),
                       truncated: truncated || found.count > InterfaceSummary.limit)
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
  associatedtype Node: Equatable
  func snapshot(_ read: PageRead, frontmost: Bool) throws -> PageSnapshot<Node>
  func searchField(_ control: PageControl<Node>, contains text: String) throws -> Bool
  func canPress(_ control: PageControl<Node>) -> Bool
  func apply(_ action: PageAction, to control: PageControl<Node>, on page: PageSnapshot<Node>) throws
}

package extension PageSurface {
  func preparePageAction(_ action: PageAction, in app: AgentApp) throws -> PreparedStep {
    try action.validate(in: app)
    let read: PageRead = switch action {
    case .typeSearch: .searchFields
    case .click: .buttonsAndLinks
    }
    let page = try snapshot(read, frontmost: false)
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
    return PreparedStep(target: target, source: control.fact) {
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
  }
}
