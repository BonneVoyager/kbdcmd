import ApplicationServices
import Foundation
import AgentKit
import Core

extension ApplicationView {
  /// Only the selected folder under the local account is eligible. A name match on
  /// its own could refer to a folder in iCloud or another account.
  private func localFolder(in window: AXUIElement) throws -> (row: AXUIElement, name: String, list: AXUIElement) {
    var folders: [(AXUIElement, String)] = []
    var lists: [AXUIElement] = []
    try scan(window) { element, role, _ in
      if role == kAXTableRole {
        lists.append(element)
        return false
      }
      guard role == kAXOutlineRole else {
        return role != kAXTextAreaRole && role != kAXTextFieldRole
      }
      guard let selected = element.singleSelectedRow, let name = try rowName(selected),
            let account = selected.element(kAXDisclosedByRowAttribute),
            account.attribute(kAXDisclosureLevelAttribute) as? Int == 0,
            try rowName(account) == "On My Mac" else { return false }
      folders.append((selected, name))
      return false
    }
    guard folders.count == 1, let folder = folders.first, lists.count == 1, let list = lists.first else {
      throw AgentError(.unsupported, "Select a folder directly under On My Mac in Notes, show the sidebar and use List view. The local destination could not be verified.")
    }
    return (folder.0, folder.1, list)
  }

  private func rowName(_ row: AXUIElement) throws -> String? {
    if let name = row.get(Ax.titleAttr), !name.isEmpty { return name }
    var name: String?
    try scan(row) { element, role, _ in
      if role == kAXStaticTextRole && name == nil {
        name = element.attribute(kAXValueAttribute) as? String
      }
      return name == nil
    }
    return name
  }

  func newNote(_ text: String) throws -> PreparedStep {
    let original = try window()
    let folder = try localFolder(in: original)
    let target = "Notes → On My Mac → \(folder.name)"
    let previousRows = try folder.list.noteRows()
    guard previousRows.count < AXUIElement.noteRowLimit else {
      throw AgentError(.unsupported, "Choose a smaller folder so the new note can be verified.")
    }
    let command = try menuCommand("New Note", key: "N")

    func checkFolder() throws {
      try recheck(original)
      let current = try localFolder(in: original)
      guard CFEqual(current.row, folder.row), current.name == folder.name,
            CFEqual(current.list, folder.list) else { throw AgentError.stale }
    }

    return PreparedStep(target: target) {
      try checkFolder()
      guard try folder.list.noteRows() == previousRows,
            try CFEqual(command, menuCommand("New Note", key: "N")) else { throw AgentError.stale }
      try press(command, in: original)
    } check: {
      try checkFolder()
      let rows = try folder.list.noteRows()
      if rows == previousRows { return .pending }
      guard rows.count == previousRows.count + 1, rows.isSuperset(of: previousRows) else { throw AgentError.stale }
      guard let row = folder.list.singleSelectedRow, rows.contains(row), !previousRows.contains(row),
            let editor = root.element(kAXFocusedUIElementAttribute),
            editor.get(Ax.roleAttr) == kAXTextAreaRole else { return .pending }

      return .next(fillBlankEditor(editor, in: original, target: target, text: text) {
        try checkFolder()
        guard try folder.list.noteRows() == rows, folder.list.singleSelectedRow == row else { throw AgentError.stale }
      })
    }
  }
}

private extension AXUIElement {
  static var noteRowLimit: Int { 200 }

  var singleSelectedRow: AXUIElement? {
    guard let rows = attribute(kAXSelectedRowsAttribute) as? [AXUIElement], rows.count == 1 else { return nil }
    return rows[0]
  }

  /// Ensure the new selection was not already in the list. Read row identities
  /// only, never the text of any existing note.
  func noteRows() throws -> Set<AXUIElement> {
    try uniqueElements(kAXRowsAttribute, limit: Self.noteRowLimit,
                       unavailable: "Choose a small local Notes folder with a readable list.")
  }
}
