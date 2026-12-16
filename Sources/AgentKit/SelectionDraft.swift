import Foundation

/// A one-way transfer from the foreground selection to a brand new local
/// item. No selection content can become a command, title, URL or app name.
public struct SelectionDraft: Equatable, Sendable {
  enum Destination: Sendable { case note, document }
  let destination: Destination
  let summary: Bool

  var app: AgentApp { destination == .note ? .notes : .textEdit }

  func preview(from app: AgentApp) -> String {
    let source = summary ? "an on-device Apple Intelligence summary of the selection" : "the selection"
    let target = destination == .note ? "a new local note in Notes" : "a new unsaved TextEdit document"
    return "Copy \(source) from \(app.rawValue) into \(target). Review the text before writing."
  }

  func draft(with text: String) -> Command {
    switch destination {
    case .note: .createNote(title: nil, body: text)
    case .document: .writeTextEdit(text)
    }
  }

  static func parse(_ speech: String) -> Self? {
    let text = speech.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
    let source = SelectionEdit.source
    let document = #"(?:a )?(?:new )?text ?edit(?: document| draft)?"#
    let note = #"(?:a )?new (?:local )?note(?: in notes)?"#
    let action = #"(?:(put|copy|place|summari[sz]e) \#(source)|take \#(source) and (put|copy) it) (?:in|into|to) "#
    if let verb = text.fields(action + "(\(document)|\(note))") {
      return Self(destination: verb[1].mentions("note") ? .note : .document,
                  summary: verb[0].lowercased().hasPrefix("summari"))
    }
    if text.matches(#"(?:make|create|take) a (?:new )?note (?:from|of) \#(source)"#) {
      return Self(destination: .note, summary: false)
    }
    return nil
  }
}
