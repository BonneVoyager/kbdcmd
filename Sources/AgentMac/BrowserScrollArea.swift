import AppKit
import ApplicationServices
import AgentKit
import Core

/// Keep Safari/Brave scrolling out of the native control scan. A sidebar,
/// another tab or a nested frame must never supply the scroll target.
@MainActor struct BrowserScrollArea {
  private let page: AXUIElement
  private let address: URL
  private let bar: AXUIElement

  init(view: ApplicationView, window: AXUIElement) throws {
    var document: AXUIElement?
    let limits = AXTree.Limits(maxDepth: 48, maxNodes: 3_000, maxChildren: 500, deadline: .now.advanced(by: .seconds(2)))
    try view.scan(window, limits: limits) { element, role, _ in
      guard element.attribute(kAXHiddenAttribute) as? Bool != true else { return false }
      switch role {
      case "AXWebArea":
        guard document == nil else { throw AgentError(.ambiguousTarget, "Select a single webpage to scroll.") }
        document = element
        return false
      case kAXWindowRole: return element == window
      case kAXToolbarRole, kAXTabGroupRole, kAXTextFieldRole, kAXButtonRole, kAXSheetRole, kAXPopoverRole, "AXIframe":
        return false
      default: return true
      }
    }
    guard let page = document,
          let url = page.url(kAXURLAttribute) ?? page.url(kAXDocumentAttribute) ?? window.url(kAXDocumentAttribute),
          ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil,
          let parent = page.element(kAXParentAttribute), parent.get(Ax.roleAttr) == kAXScrollAreaRole,
          parent.belongs(to: view.process.processIdentifier), parent.element(kAXWindowAttribute) == window,
          let bar = parent.element(kAXVerticalScrollBarAttribute), bar.get(Ax.roleAttr) == kAXScrollBarRole,
          bar.belongs(to: view.process.processIdentifier), bar.element(kAXWindowAttribute) == window,
          bar.attribute(kAXOrientationAttribute) as? String == kAXVerticalOrientationValue else {
      throw AgentError(.unsupported, "The browser didn’t expose a page with a vertical scroll bar.")
    }
    self.page = page
    self.address = url
    self.bar = bar
  }

  func revalidated(in view: ApplicationView, window: AXUIElement) throws -> AXUIElement {
    let current = try Self(view: view, window: window)
    guard page == current.page, address == current.address, bar == current.bar else { throw AgentError.stale }
    return bar
  }
}
