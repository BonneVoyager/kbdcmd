import Foundation

package enum TelegramInteraction {
  case openChat(String)
  case press
  case showMenu
  case dismissMenu
  case scroll(up: Bool)
  case toggle(Bool)
  case write(String)
  case revealSearch(inChat: Bool)
  case searchButton(expectedCount: String?)
  case send(text: String, composer: Int)
}

@MainActor public struct TelegramScreen {
  package let elements: [TelegramElement]

  package typealias Prepare = @MainActor (Int, TelegramInteraction) throws -> PreparedStep
  private let prepare: Prepare

  package init(_ elements: [TelegramElement], prepare: @escaping Prepare) {
    // When a menu is frontmost, its entries are the only available actions.
    let menu = elements.indices.filter { elements[$0].kind == .menuItem }
    if menu.isEmpty {
      self.elements = elements
      self.prepare = prepare
    } else {
      self.elements = menu.map { elements[$0] }
      self.prepare = { try prepare(menu[$0], $1) }
    }
  }

  var isMenu: Bool { elements.first?.kind == .menuItem }

  func dismissMenu() throws -> PreparedStep {
    guard isMenu else { throw AgentError(.unsupported, "No Telegram menu is open.") }
    return try prepare(0, .dismissMenu)
  }

  package var title: String? {
    let labels = elements.filter { $0.kind == .title }
    guard labels.count == 1, let title = labels.first?.label,
          !title.isEmpty, title.utf8.count <= 256, !title.unicodeScalars.contains(where: {
            $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0)
          }) else { return nil }
    return title
  }

  package static func isSavedLabel(_ label: String) -> Bool {
    label.matches(#"(?:saved messages|zapisane wiadomości)"#)
  }

  /// The native client drops AXValue for an empty status. Saved Messages
  /// has no status by design. Only accept that special title in the 40 pt
  /// header pill, never a similarly named chat row or a small toolbar icon.
  package static func isHeader(_ frame: CGRect, in window: CGRect, label: String,
                               hasStatus: @autoclosure () -> Bool) -> Bool {
    guard !label.isEmpty, frame.width >= 55, (22...60).contains(frame.height),
          (0..<76).contains(frame.midY - window.minY), window.contains(CGPoint(x: frame.midX, y: frame.midY))
    else { return false }
    if (38...42).contains(frame.height) && isSavedLabel(label) { return true }
    return hasStatus()
  }

  /// Telegram lays the conversation under its title. The left chat list
  /// can collapse entirely, or there can be an inspector on the right.
  package static func historyIndex(in panes: [CGRect], below header: CGRect?) throws -> Int? {
    guard let header else { return nil }
    let candidates = panes.indices.filter { index in
      let pane = panes[index]
      return pane.width >= 160 && pane.height >= 90 && pane.maxY > header.maxY + 60
        && pane.minX <= header.midX && header.midX < pane.maxX
    }
    guard candidates.count < 2 else {
      throw AgentError(.ambiguousTarget, "More than one list is open under this chat. Close the extra panel and try again.")
    }
    return candidates.first
  }

  func menu(for target: TelegramRequest.MenuTarget) throws -> (chat: String, step: PreparedStep) {
    switch target {
    case .chat(let name):
      guard let chat = name ?? title else { throw AgentError(.unsupported, "Open a conversation first.") }
      let visible = elements.indices.filter { ButtonTarget.matches(elements[$0].chat?.name, chat) }
      guard visible.count == 1, let index = visible.first, let peer = elements[index].chat else {
        throw AgentError(.ambiguousTarget, "Show one matching row in the Telegram chat list.")
      }
      return try (peer.displayName, prepare(index, .showMenu))
    case .message(let offset):
      let rows = elements.indices.filter { elements[$0].kind == .message }
      guard let title, offset >= 1, offset <= rows.count else {
        throw AgentError(.unsupported, "Choose a message visible in the open conversation.")
      }
      return try (title, prepare(rows[rows.count - offset], .showMenu))
    }
  }

  func scroll(up: Bool, chats: Bool) throws -> PreparedStep {
    let markers = elements.indices.filter { elements[$0].kind == (chats ? .chat : .message) }
    guard !markers.isEmpty, chats || title != nil else {
      throw AgentError(.unsupported, "Open the \(chats ? "chat list" : "conversation") before scrolling.")
    }
    return try prepare(markers[markers.count / 2], .scroll(up: up))
  }

  func chat(at position: TelegramRequest.ChatPosition, unread: Bool) throws -> String {
    let rows = elements.compactMap(\.chat)
    switch position {
    case .ordinal(let index):
      let matches = rows.filter { !unread || ($0.badge ?? 0) > 0 }
      guard matches.indices.contains(index) else { throw AgentError(.unsupported, "That many matching chats aren’t visible.") }
      return matches[index].name
    case .last:
      guard let match = rows.last(where: { !unread || ($0.badge ?? 0) > 0 }) else {
        throw AgentError(.unsupported, "No matching chats are visible.")
      }
      return match.name
    case .next, .previous: break
    }
    let next = position == .next
    guard let title else { throw AgentError(.unsupported, "Open a conversation first.") }
    let positions = rows.indices.filter { ButtonTarget.matches(title, rows[$0].name) }
    guard positions.count == 1, let position = positions.first else {
      throw AgentError(.ambiguousTarget, "I can’t locate the current chat in the visible list.")
    }
    let range = next ? Array(rows.indices.dropFirst(position + 1)) : Array(rows.indices.prefix(position).reversed())
    guard let match = range.first(where: { !unread || (rows[$0].badge ?? 0) > 0 }) else {
      throw AgentError(.unsupported, "No matching chat in that direction. Scroll the chat list to see more.")
    }
    return rows[match].name
  }

  func hasChat(_ name: String) -> Bool {
    ButtonTarget.matches(title, name) || ButtonTarget.matches(name, "Saved Messages") ||
      elements.contains { ButtonTarget.matches($0.chat?.name, name) }
  }

  /// Partial matches are choices, never targets. Only full, unambiguous
  /// display names from this observation are eligible after a choice.
  func suggestions(for query: String) -> [TelegramElement.Chat] {
    let peers = elements.filter { $0.enabled != false }.compactMap(\.chat)
    let byName = Dictionary(grouping: peers, by: { $0.name.lowercased() })
    let matches = peers.filter { peer in
      guard byName[peer.name.lowercased()]?.count == 1, !NativeGoal.isSensitive(peer.displayName) else { return false }
      return peer.displayName.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
    return Array(matches.prefix(8))
  }

  func hasGlobalQuery(_ text: String) -> Bool {
    let inputs = searchEditors(inChat: false)
    return inputs.count == 1 && elements[inputs[0]].value == text
  }

  func chat(named name: String) throws -> PreparedStep? {
    if ButtonTarget.matches(name, "Saved Messages"), let saved = elements.firstIndex(where: { $0.kind == .saved }) {
      return try prepare(saved, .openChat("Saved Messages"))
    }
    let matches = elements.indices.filter { ButtonTarget.matches(elements[$0].chat?.name, name) }
    guard matches.count <= 1 else { throw AgentError(.ambiguousTarget, "Several Telegram chats have that name. Choose one in Telegram.") }
    if ButtonTarget.matches(title, name) { return nil }
    guard let index = matches.first, let chat = elements[index].chat, elements[index].enabled != false else {
      throw AgentError(.unsupported, "That chat isn’t visible. Say “Search Telegram for” and the name.")
    }
    return try prepare(index, .openChat(chat.name))
  }

  // Numbering is an offer, never a position in the accessibility tree.
  // Rebuild the eligible set for a spoken choice, including punctuation
  // in labels, and require a unique match even when a filter was used.
  private func choices(in app: AgentApp, usingLocation: Bool = false) -> [Int] {
    let labels = Dictionary(grouping: elements.indices, by: { elements[$0].displayLabel.lowercased() })
    let peers = Dictionary(grouping: elements.compactMap(\.chat), by: { $0.name.lowercased() })
    return elements.indices.filter { index in
      let item = elements[index], label = item.displayLabel
      guard item.enabled != false, [.chat, .button, .menuItem, .toggle, .title].contains(item.kind),
            !label.isEmpty, label.utf8.count <= 160,
            (usingLocation && item.kind != .chat) || labels[label.lowercased()]?.count == 1,
            !label.unicodeScalars.contains(where: { $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) }) else { return false }
      if let chat = item.chat { return peers[chat.name.lowercased()]?.count == 1 && !NativeGoal.isSensitive(label) }
      guard TelegramRequest.allowsControl(label, in: app, mayBeMenu: item.kind == .menuItem) else { return false }
      return item.kind != .toggle || item.value == "on" || item.value == "off"
    }
  }

  func cell(_ action: TelegramRequest.CellAction, at point: CGPoint, in app: AgentApp) throws -> (String, PreparedStep?, UIAction) {
    let scroll = action == .scrollUp || action == .scrollDown
    let hits = elements.indices.filter { index in
      let item = elements[index]
      return (item.kind == .scrollRegion) == scroll && item.frame?.contains(point) == true
    }
    let missing = AgentError(.unsupported, scroll
      ? "Center a grid cell on one scrollable Telegram panel."
      : "The cell center doesn’t identify one available control. Zoom in or say “Show numbers”.")
    guard hits.count == 1, let index = hits.first else { throw missing }
    let item = elements[index]
    let label: String
    if item.kind == .message, let title {
      // Only a row marker is needed. A press here could follow an arbitrary
      // link, so offer just the row’s menu and its on-screen position.
      let position = elements[index...].filter { $0.kind == .message }.count
      label = "\(title) · Visible message \(position) from the bottom"
    } else if scroll {
      label = action == .scrollUp ? "Scroll up in this panel" : "Scroll down in this panel"
    } else {
      guard choices(in: app, usingLocation: true).contains(index) else { throw missing }
      label = item.displayLabel
    }
    switch action {
    case .scrollUp, .scrollDown: return try (label, prepare(index, .scroll(up: action == .scrollUp)), .scroll)
    case .identify: return (label, nil, .readText)
    case .menu: return try (label, prepare(index, .showMenu), .expand)
    case .press:
      guard item.kind != .message else {
        throw AgentError(.unsupported, "Say “Right click cell” and a number for this message’s actions.")
      }
      let (step, operation) = try prepareChoice(index, set: nil)
      return (label, step, operation)
    }
  }

  /// Only suggest known phrases. A chat name, bot button, or message
  /// cannot inject an instruction into this list.
  func suggestions(in app: AgentApp) -> Outcome {
    let controls = choices(in: app).map { elements[$0] }
    var phrases = controls.isEmpty ? [] : ["Show numbers"]
    func available(_ label: String) -> Bool {
      controls.contains { ButtonTarget.matches($0.displayLabel, label) }
    }
    if isMenu {
      for action in TelegramRequest.MenuAction.allCases where available(action.rawValue) {
        phrases.append("Click " + action.rawValue)
      }
      phrases.append("Close menu")
    } else {
      if title != nil {
        if elements.contains(where: { $0.kind == .message }) {
          phrases += ["Read the last message", "Show actions for the last message", "Summarize this chat"]
        }
        if elements.contains(where: { $0.kind == .composer && $0.enabled != false }) {
          phrases += ["Show my draft", "Draft a reply saying sounds good"]
        }
        if available("Chat info") { phrases.append("Show chat info") }
      }
      let chats = controls.compactMap(\.chat)
      if chats.contains(where: { ($0.badge ?? 0) > 0 }) { phrases.append("Show my unread chats") }
      if !chats.isEmpty { phrases.append("Show chat numbers") }
      for label in ["Back", "Settings", "Chats", "Contacts", "Search"] where available(label) {
        phrases.append("Click " + label)
      }
    }
    if controls.count > 12 { phrases.append("Show controls page two") }
    if phrases.isEmpty { phrases.append("Show Telegram commands") }
    return Outcome(.success, "Try saying one of these in Telegram", items: phrases)
  }

  func controls(in app: AgentApp, matching filter: String?, page: Int) -> Outcome {
    let options = choices(in: app).filter { index in
      filter.map { elements[index].displayLabel.localizedCaseInsensitiveContains($0) } ?? true
    }
    return offer(options, page: page)
  }

  private func offer(_ options: [Int], page: Int, prompt: String? = nil) -> Outcome {
    let start = (page - 1) * 12
    let visible = Array(options.dropFirst(start).prefix(12))
    let more = start + 12 < options.count
    let message = prompt ?? (visible.isEmpty ? "No matching Telegram controls. Try “Show Telegram commands”." :
      (more ? "Say “Show controls page \(page + 1)” for more." : "Telegram controls"))
    return Outcome(.success, message, partial: more || start > 0, items: visible.map { elements[$0].displayLabel },
                   presentation: .telegramChoices(frames: visible.map { elements[$0].frame }, chats: false))
  }

  /// Telegram can keep an initiating toolbar button visible above a
  /// new panel. Require a menu, a navigation affordance, or a replaced
  /// toolbar. Incoming messages and changing unread counts are unrelated.
  package static func navigationChanged(from before: [TelegramElement], to after: [TelegramElement],
                                        pressed: String) -> Bool {
    if after.contains(where: { $0.kind == .menuItem }) {
      return !before.contains(where: { $0.kind == .menuItem })
    }
    func toolbar(_ items: [TelegramElement]) -> Set<String> {
      Set(items.filter { $0.kind == .button }.map(\.label))
    }
    let buttons = toolbar(after)
    if pressed == "Scroll to Bottom" {
      let titles = before.filter { $0.kind == .title }.map(\.label)
      return titles.count == 1 && titles == after.filter { $0.kind == .title }.map(\.label)
        && toolbar(before).contains(pressed) && !buttons.contains(pressed)
    }
    let added = buttons.subtracting(toolbar(before))
    if added.isEmpty { return false }
    if !buttons.contains(pressed) { return true }
    return added.contains { $0.matches(#"(?:back|wstecz|go back)"#) }
  }

  enum Resolution {
    case exact(String)
    case suggestions(Outcome)
  }

  func resolve(_ request: TelegramRequest, in app: AgentApp) throws -> Resolution {
    let text: String
    let allowChat: Bool
    let allowSwitch: Bool
    switch request {
    case .choose(let label, true): return .exact(label) // An offer can never be rematched loosely.
    case .choose(let label, false): (text, allowChat, allowSwitch) = (label, false, true)
    case .navigate(let label, let tab): (text, allowChat, allowSwitch) = (label, !tab, false)
    default: throw AgentError.stale
    }
    // Voice usually turns “&” into “and” and drops an ellipsis. Keep
    // this normalization out of chat identity and numbered follow-ups.
    func spokenLabel(_ text: String) -> String {
      text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .…"))
        .replacingOccurrences(of: "&", with: " and ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let words = spokenLabel(text)
    let available = choices(in: app).filter { index in
      let item = elements[index]
      return (allowSwitch || item.kind != .toggle) && (allowChat || item.kind != .chat)
    }
    let exact = available.filter { index in
      let item = elements[index]
      if let chat = item.chat { return ButtonTarget.matches(chat.name, text) }
      return !words.isEmpty && spokenLabel(item.displayLabel) == words
    }
    guard exact.count <= 1 else {
      throw AgentError(.ambiguousTarget, "Several Telegram items match. Say “Show numbers” and choose one.")
    }
    if let index = exact.first { return .exact(elements[index].displayLabel) }

    // Only propose a partial match. Even a single suggestion requires the
    // user to select it in a separate recording in the same window.
    let suggestions = available.filter { index in
      let item = elements[index]
      return words.count >= 3 && spokenLabel(item.chat?.displayName ?? item.displayLabel).localizedCaseInsensitiveContains(words)
    }
    guard !suggestions.isEmpty else {
      throw AgentError(.unsupported, "No matching Telegram item is visible. Say “Show numbers” or “Search Telegram for” and a name.")
    }
    return .suggestions(offer(suggestions, page: 1, prompt: "No exact match. Say “Choose number” and a number."))
  }

  func pick(_ label: String, in app: AgentApp, set desired: Bool? = nil) throws -> (PreparedStep?, UIAction) {
    let matches = choices(in: app).filter { index in
      let item = elements[index]
      if ButtonTarget.matches(item.displayLabel, label) { return true }
      guard let peer = item.chat else { return false }
      return ButtonTarget.matches("Chat · " + peer.titleWithBadge, label)
    }
    guard !matches.isEmpty else { throw AgentError(.unsupported, "No available control with that label. Say “Show numbers”.") }
    guard matches.count == 1, let index = matches.first else {
      throw AgentError(.ambiguousTarget, "That control changed or isn’t unique. Say “Show numbers” again.")
    }
    return try prepareChoice(index, set: desired)
  }

  private func prepareChoice(_ index: Int, set desired: Bool?) throws -> (PreparedStep?, UIAction) {
    let item = elements[index]
    if item.kind == .toggle {
      let on = item.value == "on"
      guard desired != on else { return (nil, .toggle) }
      return try (prepare(index, .toggle(!on)), .toggle)
    }
    guard desired == nil else { throw AgentError(.unsupported, "That control isn’t a switch.") }
    if let peer = item.chat { return try (chat(named: peer.name), .select) }
    return try (prepare(index, .press), item.kind == .menuItem ? .invokeMenu : .pressButton)
  }

  package static func searchKind(label: String, offset: CGFloat) -> TelegramElement.Kind? {
    if label.matches(#"(?:search|szukaj|szukaj w telegramie)\s*\(⌘K\)"#) { return .search }
    guard label.matches(#"(?:search|search messages|szukaj|szukaj wiadomości)(?:…|\.{3})?"#) else { return nil }
    return offset >= 110 ? .chatSearch : .search
  }

  private func searchEditors(inChat: Bool) -> [Int] {
    elements.indices.filter { index in
      let item = elements[index]
      return item.kind == (inChat ? .chatSearch : .search) && item.enabled != false && item.value != nil
    }
  }

  func searchAction(_ action: TelegramRequest.SearchAction) throws -> (step: PreparedStep, count: String?) {
    let inputs = searchEditors(inChat: true)
    guard inputs.count == 1, let frame = elements[inputs[0]].frame else {
      throw AgentError(.unsupported, "Search in this chat first.")
    }
    // The toolbar is distinct from other Next and Cancel buttons. Telegram
    // calls its older result Previous, even though its counter increases.
    let toolbar = elements.indices.filter { index in
      guard let rect = elements[index].frame else { return false }
      return abs(rect.midY - frame.midY) <= 12 && rect.midX >= frame.maxX - 1
    }
    let expected: String?
    let label: String
    if action == .close {
      label = "Cancel"
      expected = nil
    } else {
      let counts = toolbar.filter { elements[$0].kind == .resultCount }
      guard counts.count == 1, let (current, total) = TelegramElement.resultCount(elements[counts[0]].label) else {
        throw AgentError(.unsupported, "No single search result counter is visible.")
      }
      let next = current + (action == .older ? 1 : -1)
      guard (1...total).contains(next) else {
        throw AgentError(.unsupported, "You’re at result \(current) of \(total). Try the other direction.")
      }
      expected = "\(next) of \(total)"
      label = action == .older ? "Previous" : "Next"
    }
    let buttons = toolbar.filter { elements[$0].kind == .button && elements[$0].label == label && elements[$0].enabled != false }
    guard buttons.count == 1 else { throw AgentError(.unsupported, "Telegram didn’t expose that search control.") }
    return try (prepare(buttons[0], .searchButton(expectedCount: expected)), expected)
  }

  func revealSearch(inChat: Bool) throws -> PreparedStep? {
    guard searchEditors(inChat: inChat).isEmpty else { return nil }
    let triggers = elements.indices.filter { elements[$0].kind == (inChat ? .showChatSearch : .showSearch) }
    guard triggers.count == 1, let index = triggers.first, elements[index].enabled != false else {
      throw AgentError(.unsupported, "Open the Telegram search field and try again.")
    }
    return try prepare(index, .revealSearch(inChat: inChat))
  }

  func search(_ query: String?, inChat: Bool) throws -> PreparedStep? {
    let inputs = searchEditors(inChat: inChat)
    guard inputs.count == 1, let index = inputs.first, let value = elements[index].value else {
      throw AgentError(.unsupported, "Open the Telegram search field and try again.")
    }
    guard let query else { return value.isEmpty ? nil : try prepare(index, .write("")) }
    guard value.isEmpty else {
      let command = inChat ? "Clear this chat search" : "Clear Telegram search"
      throw AgentError(.unsupported, "There’s already a query. Say “\(command)” first.")
    }
    return try prepare(index, .write(query))
  }

  private func composer() throws -> Int {
    let inputs = elements.indices.filter { elements[$0].kind == .composer }
    guard inputs.count == 1, let index = inputs.first, elements[index].enabled != false,
          elements[index].value != nil,
          Self.isOrdinaryComposer(elements[index].label) else {
      throw AgentError(.unsupported, "Open a regular Telegram chat with an editable message field. Paid, scheduled and edited messages are excluded.")
    }
    return index
  }

  package static func isOrdinaryComposer(_ label: String) -> Bool {
    label.matches(#"(?:write a message|message|napisz wiadomość|wiadomość)(?:…|\.{3})?"#)
  }

  /// Without a spoken delimiter, splitting at the first word could put
  /// message text into a contact search. Resolve locally or ask for a retry.
  func addressedDraft(_ phrase: String) throws -> (name: String, text: String) {
    var candidates = elements.compactMap(\.chat).map(\.name)
    if let title, !candidates.contains(where: { ButtonTarget.matches(title, $0) }) { candidates.append(title) }
    let matches = candidates.compactMap { name -> (String, String)? in
      guard !NativeGoal.isSensitive(name),
            let range = phrase.range(of: name, options: [.anchored, .caseInsensitive]) else { return nil }
      let rest = String(phrase[range.upperBound...])
      guard let text = rest.fields(#"[,:]? +(?:(?:that|with) )?(.+)"#)?.first else { return nil }
      return (name, text)
    }
    guard matches.count == 1, let match = matches.first else {
      throw AgentError(.ambiguousTarget, "Say “Message”, the full chat name, then “saying” and the message.")
    }
    return try (match.0, TelegramRequest.messageBody(match.1))
  }

  func draft(_ text: String) throws -> PreparedStep {
    try prepare(emptyComposer(for: text), .write(text))
  }

  func emptyComposer(for text: String) throws -> Int {
    let index = try composer()
    guard elements[index].value == "" else { throw AgentError(.unsupported, "There is already a draft. I left it unchanged.") }
    guard isPlainDraft(text) else { throw AgentError(.unsupported, "Use a short plain-text message.") }
    return index
  }

  private func isPlainDraft(_ text: String) -> Bool {
    !text.isEmpty && text == text.trimmingCharacters(in: .whitespacesAndNewlines) && text.utf8.count <= 1_024
      && !text.hasPrefix("/") && !NativeGoal.isSensitive(text)
      && !text.unicodeScalars.contains(where: { $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) })
  }

  func existingDraft() throws -> (text: String, editor: Int) {
    let editor = try composer()
    guard let text = elements[editor].value, isPlainDraft(text) else {
      throw AgentError(.unsupported, "Review a short, plain-text draft in a regular Telegram conversation first.")
    }
    return (text, editor)
  }

  func editDraft(_ action: TelegramRequest.DraftAction, rewrite: AgentRuntime.Rewrite?) async throws
    -> (preview: String, step: PreparedStep) {
    let (before, editor) = try existingDraft()
    let after: String
    switch action {
    case .clear: after = ""
    case .replace(let text): after = text
    case .append(let text): after = before + " " + text
    case .edit(let change): after = try await change.replacement(for: before, rewrite: rewrite)
    case .read: throw AgentError.stale
    }
    guard (action == .clear || isPlainDraft(after)), before != after else {
      throw AgentError(.unsupported, "Check the proposed draft. I left it unchanged.")
    }
    let preview = after.isEmpty ? "Clear this draft?\n\(before)" :
      "Current draft\n\(before)\n\nNew draft · unsent\n\(after)"
    return try (preview, prepare(editor, .write(after)))
  }

  /// Send is a distinct capability. A generic control called "Send" can
  /// belong to a payment, forwarding panel or bot.
  func sendDraft() throws -> (text: String, step: PreparedStep) {
    let (text, editor) = try existingDraft()
    let buttons = elements.indices.filter { elements[$0].kind == .send }
    guard buttons.count == 1, let index = buttons.first, elements[index].enabled != false,
          Self.isSendLabel(elements[index].label) else {
      throw AgentError(.unsupported, "Review a short, plain-text draft in a regular Telegram conversation first.")
    }
    return try (text, prepare(index, .send(text: text, composer: editor)))
  }

  package static func isSendLabel(_ label: String) -> Bool {
    label.matches(#"(?:send|wyślij)"#)
  }

  // This client's ordinary send control is a 40 × 32 point button. Never
  // substitute a payment capsule, a modal button or an arbitrary Return key.
  package static func isSendButton(_ button: CGRect, beside editor: CGRect) -> Bool {
    (38...42).contains(button.width) && (30...42).contains(button.height)
      && (-2...180).contains(button.minX - editor.maxX)
      && button.midY >= editor.minY - 16 && button.midY <= editor.maxY + 16
  }

  func messages(limit: Int) throws -> [String] {
    let rows = elements.filter { $0.kind == .message }.suffix(limit)
    guard !rows.isEmpty else { throw AgentError(.unsupported, "No readable messages are visible. Open a Telegram conversation first.") }
    var lines: [String] = []
    for row in rows {
      guard let body = row.value, !body.isEmpty, body.utf8.count <= 4_096 else {
        throw AgentError(.unsupported, "One visible message is unavailable or too long. Select a smaller passage.")
      }
      let line = (row.label + " · " + body).split(whereSeparator: \.isNewline).joined(separator: " ")
      lines.append(line)
    }
    return lines
  }

  func list(unread: Bool) throws -> Outcome {
    let rows = elements.compactMap(\.chat)
    guard !rows.isEmpty else {
      throw AgentError(.unsupported, "Show Telegram’s chat list and try again.")
    }
    let matches = rows.filter { !unread || ($0.badge ?? 0) > 0 }
    let labels = matches.prefix(12).map(\.titleWithBadge)
    let message = labels.isEmpty ? "No unread badges visible in Telegram." : "Chats visible in Telegram"
    return Outcome(.success, message, partial: matches.count > labels.count, items: labels,
                   presentation: .telegramChoices(frames: matches.prefix(12).map(\.frame), chats: true))
  }
}
