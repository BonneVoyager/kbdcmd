import ApplicationServices
import Foundation
import AgentKit
import Core

extension ApplicationView {
  func newTextDocument(_ text: String) throws -> PreparedStep {
    let before = try textEditWindows()
    let action = try newDocumentControl()
    let expected = NewDocumentWindows(before, dismissing: action.panel)
    let target = "TextEdit → New unsaved document"

    return PreparedStep(target: target, source: action.panel == nil ? .newDocumentMenu : .newDocumentButton) {
      let current = try newDocumentControl()
      guard action.panel == current.panel, action.control == current.control,
            try textEditWindows() == before else { throw AgentError.stale }
      try press(action.control)
    } check: {
      let windows = try textEditWindows()
      guard let created = try expected.created(in: windows),
            root.element(kAXFocusedWindowAttribute) == created,
            created.get(Ax.subroleAttr) == kAXStandardWindowSubrole,
            let editor = root.element(kAXFocusedUIElementAttribute),
            editor.element(kAXWindowAttribute) == created,
            editor.get(Ax.roleAttr) == kAXTextAreaRole else { return .pending }
      guard created.attribute(kAXEditedAttribute) as? Bool != true else { throw AgentError.stale }
      return .next(fillBlankEditor(editor, in: created, target: target, text: text) {
        try recheck(created)
        guard try expected.created(in: textEditWindows()) == created,
              root.element(kAXFocusedWindowAttribute) == created,
              try !created.hasFileReference() else { throw AgentError.stale }
      })
    }
  }

  private func textEditWindows() throws -> Set<AXUIElement> {
    try Task.checkCancellation()
    try MacComputer.requireAccessibility()
    guard app == .textEdit, process.isActive, try app.running(at: app.bundle()) == process else {
      throw AgentError.stale
    }
    return try root.uniqueElements(kAXWindowsAttribute, limit: 100,
                                   unavailable: "TextEdit did not expose a complete list of windows.")
  }

  private func newDocumentControl() throws -> (control: AXUIElement, panel: AXUIElement?) {
    // On launch TextEdit may present an Open panel instead of a document.
    // Only its dedicated New Document button is eligible. Never open a file.
    if let front = root.element(kAXFocusedWindowAttribute),
       front.get(Ax.modalAttr) == true || front.get(Ax.subroleAttr) == kAXDialogSubrole
        || front.get(Ax.subroleAttr) == kAXSystemDialogSubrole {
      var buttons: [AXUIElement] = []
      try scan(front) { element, role, _ in
        if role == kAXButtonRole, element.get(Ax.titleAttr) == "New Document", element.canPress {
          buttons.append(element)
        }
        return ![kAXTableRole, kAXOutlineRole, kAXBrowserRole, kAXTextAreaRole, kAXTextFieldRole].contains(role)
      }
      guard buttons.count == 1, let button = buttons.first else {
        throw AgentError(.unsupported, "Dismiss the dialog in TextEdit and try again.")
      }
      return (button, front)
    }
    return (try menuCommand("New", key: "N"), nil)
  }
}

private extension AXUIElement {
  func hasFileReference() throws -> Bool {
    for name in [kAXDocumentAttribute, kAXFilenameAttribute] {
      var value: CFTypeRef?
      switch AXUIElementCopyAttributeValue(self, name as CFString, &value) {
      case .noValue, .attributeUnsupported: continue
      case .success:
        if value as? String != "" { return true }
      default: throw AgentError.stale
      }
    }
    return false
  }
}
