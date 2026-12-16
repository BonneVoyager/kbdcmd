import Foundation

package struct TelegramElement: Decodable, Equatable {
  package enum Kind: String, Decodable {
    case chat, button, menuItem, toggle, message, title, composer, search, chatSearch, resultCount, showSearch, showChatSearch, send, saved, scrollRegion
  }
  package let kind: Kind
  package let label: String

  struct Chat {
    let name: String
    let handle: String?
    let badge: Int?
    let frame: CGRect?

    var displayName: String { name + (handle.map { " · " + $0 } ?? "") }
    var titleWithBadge: String { displayName + (badge.map { " · \($0) unread" } ?? "") }
  }

  /// A search hit can have role AXButton and label "title, private text,
  /// date". Require a recognized peer suffix before making it selectable.
  var chat: Chat? {
    guard kind == .chat, label.utf8.count <= 256 else { return nil }
    var parts = label.replacingOccurrences(of: "\n", with: ", ").components(separatedBy: ", ")
    var badge = unread
    if parts.count > 1, let number = parts.last?.fields(#"([1-9]\d{0,6})(?: unread messages?| nieprzeczytan(?:a wiadomość|e wiadomości|ych wiadomości))?"#)?.first {
      badge = Int(number)
      parts.removeLast()
    }
    guard let name = parts.first, !name.isEmpty, name.utf8.count <= 160,
          !name.unicodeScalars.contains(where: { $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) })
    else { return nil }
    var handle: String?
    if parts.count > 1 {
      let status = parts.dropFirst().joined(separator: ", ")
      if let username = status.fields(#"(@[a-z0-9_]{3,32})(?:, \d+ (?:members?|subscribers?))?"#)?.first {
        handle = username
      } else if !status.matches(#"(?:online|verified|last seen (?:recently|within a week|within a month|a long time ago)|bot|\d+ (?:members?|subscribers?))"#) {
        return nil
      }
    }
    return Chat(name: name, handle: handle, badge: badge, frame: frame)
  }

  // A second chat with the same title can appear while approval is
  // pending. Different handles and unread counts don't disambiguate the
  // conversation header that will be used to verify the result.
  package func isUniqueChat(in elements: [Self]) -> Bool {
    guard let name = chat?.name else { return false }
    let peers = elements.filter { ButtonTarget.matches($0.chat?.name, name) }
    return peers.count == 1 && peers.first?.label == label
  }

  package static func resultCount(_ label: String) -> (Int, Int)? {
    guard let parts = label.fields(#"(\d{1,8}) (?:of|z) (\d{1,8})"#),
          let current = Int(parts[0]), let total = Int(parts[1]), current > 0, current <= total else { return nil }
    return (current, total)
  }

  package var frame: CGRect?
  package var value: String?
  package var unread: Int?
  package var enabled: Bool?

  var displayLabel: String {
    switch kind {
    case .chat: chat.map { "Chat · " + $0.displayName } ?? ""
    case .title: enabled == true ? "Chat info" : ""
    default: label
    }
  }

  package static func isOutgoingLabel(_ label: String) -> Bool {
    label == "Your message" || label == "Twoja wiadomość"
  }

  package func confirmsOutgoing(_ text: String) -> Bool {
    guard kind == .message, Self.isOutgoingLabel(label), let value else { return false }
    let parts = value.components(separatedBy: "\n")
    return parts.first == text && !parts.dropFirst().contains(where: {
      ["Sending", "Failed to send", "Wysyłanie", "Nie udało się wysłać"].contains($0)
    })
  }

  package init(_ kind: Kind, _ label: String, value: String? = nil, unread: Int? = nil) {
    self.kind = kind
    self.label = label
    self.value = value
    self.unread = unread
  }
}
