import Foundation

/// Safe to trace. These observations contain no UI strings or addresses.
public enum NavigationObservation: String, Sendable {
  case browserStarting = "browser_starting"
  case browserBackground = "browser_background"
  case windowUnavailable = "window_unavailable"
  case windowIncomplete = "window_incomplete"
  case documentMissing = "document_missing"
  case windowUnconfirmed = "window_unconfirmed"
  case addressMissing = "address_missing"
  case differentAddress = "different_address"
  case fieldScanIncomplete = "field_scan_incomplete"
  case searchFieldMissing = "search_field_missing"

  var problem: String {
    switch self {
    case .browserStarting: "The browser did not finish launching."
    case .browserBackground: "The browser did not come to the front."
    case .windowUnavailable: "Brave did not expose a regular window. Check for a dialog or minimized window."
    case .windowIncomplete: "Brave’s window scan was incomplete and the focused page could not be confirmed."
    case .documentMissing: "Brave exposed a window but no webpage. Focus the page and try inspecting it again."
    case .windowUnconfirmed: "Brave did not associate the webpage with the selected window."
    case .addressMissing: "Brave exposed the webpage but no verifiable address."
    case .differentAddress: "The active page did not match the requested address. Check the tab for a redirect."
    case .fieldScanIncomplete: "Brave could not confirm all search fields on this page. No text was entered."
    case .searchFieldMissing: "Brave Search did not expose a search box. Check that the page has loaded."
    }
  }
}

/// Keep the verified document handle inside the runtime. Only the source of
/// the evidence can appear in the trace.
public struct VerifiedNavigation {
  enum Source: String {
    case document = "document_address"
    case window = "window_address"
    case focus = "focused_document"
  }
  let identity: PageIdentity
  let source: Source
}

/// The real browser and simulations must establish the same facts. When
/// the window tree is incomplete, require an independently focused page.
package struct BrowserDocument<Node: Hashable> {
  package let node: Node
  package let url: URL
  private let source: VerifiedNavigation.Source

  package init(scanned: Node?, incomplete: Bool, focused: @autoclosure () -> Node?,
               belongsToWindow: (Node) -> Bool, address: (Node) -> URL?,
               windowAddress: @autoclosure () -> URL?) throws {
    if let scanned, !incomplete {
      node = scanned
    } else {
      guard let active = focused() else {
        throw PageNotReady(incomplete ? .windowIncomplete : .documentMissing)
      }
      guard scanned == nil || scanned == active else { throw AgentError.stale }
      node = active
    }
    guard belongsToWindow(node) else { throw PageNotReady(.windowUnconfirmed) }
    let unique = scanned != nil && !incomplete
    if let location = address(node) {
      url = location
      source = unique ? .document : .focus
    } else if unique, let location = windowAddress() {
      // Only a complete, single-document scan can bind a window URL to the
      // page. Never use this fallback to override an observed redirect.
      url = location
      source = .window
    } else {
      throw PageNotReady(.addressMissing)
    }
  }

  package func verification(of requested: URL) -> PreparedStep.Check {
    guard requested.matchesWebAddress(url) else { return .navigation(.differentAddress) }
    return .arrived(VerifiedNavigation(identity: PageIdentity(url: url, document: node), source: source))
  }
}
