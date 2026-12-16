import AppKit
import ApplicationServices
import Carbon
import AgentKit
import Core

extension ApplicationView {
  /// Only work on the focused native editor. Read the selected range alone,
  /// then read the same range back after one AXSelectedText write.
  func editableSelection(forEditing: Bool) throws -> EditableSelection {
    let window = try window()
    guard let field = root.element(kAXFocusedUIElementAttribute) else { throw EditableSelection.unavailable }

    func verifyField() throws {
      try recheck(window)
      guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication == process,
            field.belongs(to: process.processIdentifier),
            root.element(kAXFocusedUIElementAttribute) == field, field.element(kAXWindowAttribute) == window,
            let role = field.get(Ax.roleAttr), [kAXTextAreaRole, kAXTextFieldRole].contains(role),
            field.get(Ax.enabledAttr) == true, try field.fieldSubrole() == nil,
            !NativeGoal.isSensitive(try field.nonSecureFieldName(isSearch: false) ?? ""),
            !forEditing || field.writable(kAXSelectedTextAttribute) else { throw EditableSelection.unavailable }
      // A browser or another app can expose an embedded document as plain
      // text fields. Refuse web content and incomplete ancestor chains.
      var node = field
      for _ in 0..<24 {
        guard let parent = node.element(kAXParentAttribute), let role = parent.get(Ax.roleAttr),
              role != "AXWebArea", parent.belongs(to: process.processIdentifier) else {
          throw EditableSelection.unavailable
        }
        if parent == window { return }
        node = parent
      }
      throw EditableSelection.unavailable
    }

    try verifyField()
    guard let range = field.get(Ax.selectedTextRangeAttr), let total = field.get(Ax.numberOfCharactersAttr),
          range.location >= 0, (1...EditableSelection.limit).contains(range.length),
          total >= range.length, range.location <= total - range.length,
          total <= Int.max - EditableSelection.limit,
          let original = TextInserter.readText(in: field, range: range), original.utf16.count == range.length,
          field.get(Ax.selectedTextRangeAttr) == range else { throw EditableSelection.unavailable }
    return try EditableSelection(text: original) { replacement in
      guard forEditing else { throw EditableSelection.unavailable }
      let edited = NSRange(location: range.location, length: replacement.utf16.count)
      return PreparedStep(target: self.app.approvalName + " · Selected text", execute: {
        try verifyField()
        guard field.get(Ax.numberOfCharactersAttr) == total,
              TextInserter.readText(in: field, range: range)?.utf16.elementsEqual(original.utf16) == true,
              field.get(Ax.selectedTextRangeAttr) == range else { throw AgentError.stale }
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, replacement as CFString) == .success else {
          throw AgentError(.verificationFailed, "Couldn’t confirm the edit. Check the selection before trying again.")
        }
      }, check: {
        try verifyField()
        guard field.get(Ax.numberOfCharactersAttr) == total - range.length + edited.length,
              TextInserter.readText(in: field, range: edited)?.utf16.elementsEqual(replacement.utf16) == true else { return .pending }
        return .verified
      })
    }
  }
}
