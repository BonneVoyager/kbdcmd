import ApplicationServices
import AgentKit
import Core

extension ApplicationView {
  /// Only browser chrome is eligible. A website can use the same label as
  /// a browser command, so never press a page button or type a shortcut.
  func prepareNewTab() throws -> PreparedStep {
    try Command.newBrowserTab(app).validate()
    let target = try window()
    let unavailable = "I can’t verify the tabs in this window. Use Command-T to open a new tab."
    func tabs() throws -> Set<AXUIElement> {
      try recheck(target)
      var groups: [AXUIElement] = []
      try scan(target) { node, role, _ in
        switch role {
        case "AXWebArea", "AXDocument", "AXHTMLContent", kAXTextFieldRole, kAXTextAreaRole, kAXTableRole,
             kAXOutlineRole, kAXListRole: return false
        case kAXTabGroupRole:
          groups.append(node)
          return false
        default: return true
        }
      }
      guard groups.count == 1, let group = groups.first else { throw AgentError(.unsupported, unavailable) }
      let items = try group.uniqueElements(kAXTabsAttribute, limit: 200, unavailable: unavailable)
      guard !items.isEmpty, items.allSatisfy({ $0.belongs(to: process.processIdentifier) }) else {
        throw AgentError(.unsupported, unavailable)
      }
      return items
    }

    let original = try tabs()
    let command = try menuCommand("New Tab", key: "T")
    return PreparedStep(target: app.approvalName) {
      try press(command, in: target) {
        guard try menuCommand("New Tab", key: "T") == command, try tabs() == original else { throw AgentError.stale }
      }
    } check: {
      let current = try tabs()
      if current == original { return .pending }
      guard current.count == original.count + 1, original.isSubset(of: current) else { throw AgentError.stale }
      return .verified
    }
  }
}
