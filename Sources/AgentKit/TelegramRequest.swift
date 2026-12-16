import Foundation

extension AgentApp {
  package var isTelegram: Bool { identifier == "ru.keepcoder.Telegram" }
}

/// Telegram exposes chat titles as labels and private message previews as
/// values. A navigation request never needs to collect a message value.
public enum TelegramRequest: Equatable, Sendable {
  public enum CellAction: String, Sendable { case identify, press, menu, scrollUp, scrollDown }
  case cell(CellAction, point: CGPoint, window: CGRect)
  case chats(unread: Bool)
  public enum Reading: Sendable { case show, summarize, aloud }
  case messages(count: Int, mode: Reading, chat: String? = nil)
  case controls(String?, page: Int = 1)
  case suggestions
  public enum MenuTarget: Equatable, Sendable {
    case chat(String?), message(fromBottom: Int)
  }
  public enum MenuAction: String, CaseIterable, Sendable {
    case pin = "Pin", unpin = "Unpin", mute = "Mute", unmute = "Unmute"
    case archive = "Archive", unarchive = "Unarchive"
    case read = "Mark As Read", unread = "Mark As Unread", copy = "Copy", reply = "Reply"
  }
  case contextMenu(MenuTarget, choosing: MenuAction? = nil)
  case dismissMenu
  case toggle(String, on: Bool)
  case choose(String, fromOffer: Bool = false)
  case navigate(String, tab: Bool)
  public struct ControlStep: Equatable, Sendable {
    let label: String
    let state: Bool?

    var request: TelegramRequest {
      if let state { return .toggle(label, on: state) }
      return .navigate(label, tab: true)
    }
  }
  case path([ControlStep])
  case draft(String, to: String? = nil)
  case visibleDraft(String)
  case replyToLast(String)
  public enum DraftAction: Equatable, Sendable {
    case read, clear, replace(String), append(String), edit(SelectionEdit)
  }
  case existingDraft(DraftAction)
  public enum ChatPosition: Equatable, Sendable {
    case next, previous, last, ordinal(Int)
    var description: String {
      switch self {
      case .next: "next"
      case .previous: "previous"
      case .last: "last"
      case .ordinal(let index): VoiceGuide.ordinals.indices.contains(index) ? VoiceGuide.ordinals[index] : "requested"
      }
    }
  }
  case browse(ChatPosition, unread: Bool)
  case sendDraft
  case search(String?, inChat: Bool)
  case searchChat(String, for: String)
  public enum SearchAction: Sendable { case older, newer, close }
  case searchAction(SearchAction)
  case scroll(up: Bool, chats: Bool)
  case current
  case openChat(String)

  package var searchInChat: Bool? {
    switch self {
    case .search(_, let inChat): inChat
    case .searchAction: true
    default: nil
    }
  }

  var preview: String {
    switch self {
    case .cell(let action, _, _):
      switch action {
      case .scrollUp, .scrollDown: "Scroll \(action == .scrollUp ? "up" : "down") in the Telegram panel under the grid marker."
      case .identify: "Identify the Telegram control under the grid marker."
      case .press: "Press the Telegram control under the grid marker after review."
      case .menu: "Show the Telegram control’s context menu after review."
      }
    case .openChat(let name): "Open the visible Telegram chat “\(name)”. Telegram may mark messages read."
    case .messages(let count, let mode, let chat):
      (chat.map { "Open the Telegram chat “\($0)”. This may mark messages read. " } ?? "") + Self.readingPreview(count, mode)
    case .toggle(let label, let on): "Turn “\(label)” \(on ? "on" : "off") in Telegram."
    case .dismissMenu: "Close the open Telegram menu without choosing an item."
    case .contextMenu(let target, let action):
      switch target {
      case .chat(let name):
        if let action {
          "Choose “\(action.rawValue)” from the menu of \(name ?? "the current chat") in Telegram."
        } else {
          "Show the context menu of \(name ?? "the current chat") in Telegram."
        }
      case .message(let offset):
        if let action {
          "Choose “\(action.rawValue)” for visible message \(offset) counting up from the bottom."
            + (action == .copy ? " This replaces the clipboard." : " This does not send anything.")
        } else {
          "Show the menu for visible message \(offset) counting up from the bottom. This opens a menu only."
        }
      }
    case .suggestions: "Show voice commands for the current Telegram screen."
    case .controls(let filter, let page):
      "Number Telegram controls" + (page > 1 ? " on page \(page)" : "") + (filter.map { " matching “\($0)”." } ?? ".")
    case .path(let steps): steps.map { $0.request.preview }.joined(separator: "\n")
    case .navigate(let label, true): "Open the visible Telegram control “\(label)”."
    case .navigate(let label, false): "Open the visible Telegram item “\(label)”. Opening a chat may mark it read."
    case .choose(let label, _): "Choose “\(label)” in the current Telegram window."
    case .sendDraft: "Review the existing draft and current Telegram chat before sending. Manual confirmation is always required."
    case .browse(let position, let unread):
      "Open the \(position.description) visible \(unread ? "unread " : "")Telegram chat. It may be marked read."
    case .existingDraft(let change):
      switch change {
      case .read: "Show the unsent draft in the current Telegram conversation."
      case .clear: "Clear the current Telegram draft after review."
      case .edit(.rewrite): "Use Apple Intelligence on this Mac to edit the draft. Review both versions before replacing it."
      case .edit: "Edit the draft in the current Telegram chat. Review both versions before replacing it."
      case .replace(let text): "Replace the current Telegram draft after review.\n\(text)"
      case .append(let text): "Add to the current Telegram draft after review.\n\(text)"
      }
    case .replyToLast(let text):
      "Choose Reply on the last visible message in this chat, then review this unsent draft.\n\(text)"
    case .visibleDraft(let phrase):
      "Match one visible Telegram chat name at the start of this phrase, then review an unsent draft.\n\(phrase)"
    case .draft(let text, let name):
      "Place an unsent draft in \(name.map { "the Telegram chat “\($0)”" } ?? "the open Telegram chat"). Drafts may sync and show a typing indicator.\n\(text)"
    case .scroll(let up, let chats): "Scroll the Telegram \(chats ? "chat list" : "messages") \(up ? "up" : "down")."
    case .searchAction(.older): "Show the next older match in this conversation."
    case .searchAction(.newer): "Show the next newer match in this conversation."
    case .searchAction(.close): "Close the search in this Telegram conversation."
    case .searchChat(let name, let query):
      Self.openChat(name).preview + " " + Self.search(query, inChat: true).preview
    case .search(nil, let inChat): inChat ? "Clear the search in this Telegram chat." : "Clear the global Telegram search."
    case .search(let query?, let inChat):
      "Search \(inChat ? "the open Telegram chat" : "Telegram") for “\(query)”. The query may be sent to Telegram."
    case .current: "Identify the chat open in Telegram."
    case .chats(let unread): "List \(unread ? "unread " : "")chats visible in Telegram without opening them."
    }
  }

  private static func readingPreview(_ count: Int, _ mode: Reading) -> String {
    let scope = count == 1 ? "the last visible message" : "up to \(count) visible messages"
    return switch mode {
    case .aloud: "Read \(scope) aloud on this Mac. People nearby may hear."
    case .show: "Show \(scope) in the current Telegram chat."
    case .summarize: "Summarize \(scope) in the current Telegram chat on this Mac."
    }
  }

  static func plan(_ request: String, foreground: AgentApp?, apps: [AgentApp]) throws -> Plan? {
    guard foreground?.isTelegram == true || request.mentions("telegram") else { return nil }
    let text = request.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
    let scoped = text.fields(#"((?:read|show)(?: me)?(?: the)?(?: last| latest| recent)?(?: \w+)? messages?) and telegram"#)?.first
      ?? text.fields(#"(?:(?:in |on )?telegram[,.:]?|open telegram,? (?:and|then))\s+(?:please )?(.+)"#)?.first
      ?? text.fields(#"(.+?) (?:on|in|from) telegram"#)?.first
      ?? text.fields(#"((?:search|look|find))(?: my| in| on)? telegram (?:messages )?(.+)"#)?.joined(separator: " ")
      ?? text.fields(#"((?:list|show|read|open|clear)(?: me)?(?: my| the)?) telegram (.+)"#)?.joined(separator: " ")
    let current = foreground?.isTelegram == true
    let body = scoped ?? text
    // "Reply to the last message" selects a menu entry. Only treat a
    // literal after "reply" as a new draft when the whole phrase differs.
    let menu = scoped != nil || current ? try menuRequest(body, explicit: scoped != nil) : nil
    let draft = menu == nil ? try draftRequest(request, current: current) : nil
    guard scoped != nil || draft != nil || current else { return nil }
    guard let action = try menu ?? draft ?? parse(body, explicit: scoped != nil) else { return nil }
    if scoped == nil, case .navigate(let label, _) = action {
      // A command for a different app or a Finder folder keeps its normal
      // meaning even while Telegram is in front.
      if try AgentApp.resolve(label, additionalApps: apps) != nil || Planner.finderCommand(text) != nil ||
          label.matches(#"(?:(?:the |my )?(?:last|previous) app(?:lication)?|.+ (?:in|on|using|via) .+)"#) { return nil }
    }
    switch action {
    case .sendDraft, .existingDraft, .replyToLast, .messages(_, .aloud, _):
      guard foreground?.isTelegram == true else {
        throw AgentError(.unsupported, "Open the intended Telegram conversation first, then repeat the command.")
      }
    default: break
    }
    let matches = apps.filter(\.isTelegram)
    guard matches.count == 1, let app = matches.first else {
      throw AgentError(.unsupported, "Use a single installation of Telegram for macOS.")
    }
    switch action {
    case .path(let steps):
      guard steps.allSatisfy({ Self.allowsControl($0.label, in: app, mayBeMenu: false) }) else {
        throw AgentError(.unsupported, "Follow a path through visible Telegram controls only.")
      }
    case .choose(let label, _), .toggle(let label, _):
      guard Self.allowsControl(label, in: app, mayBeMenu: true) else {
        throw AgentError(.unsupported, "Use “Show numbers” for available controls. To send a reviewed draft, say “Send this draft”.")
      }
    default: break
    }
    return Plan(command: .telegram(app, action), isInferred: false, foreground: foreground?.isTelegram == true ? foreground : nil)
  }

  static func allowsControl(_ label: String, in app: AgentApp, mayBeMenu: Bool) -> Bool {
    guard !label.hasPrefix("Chat · "), (try? ButtonTarget.validate(label, in: app)) != nil,
          !NativeGoal.isSensitive(label) || (mayBeMenu && ["pin", "pin chat"].contains(label.lowercased())) else { return false }
    let restricted = [
      "forward|block|unblock|report|ban|start bot|add member|attach|gift|leave|giveaway|download",
      "react|like|vote|donate|tip|voice chat|live stream|answer|share contact|start recording",
      "przekaż|zablokuj|zgłoś|zadzwoń|enviar|envoyer|senden|invia|отправить|надіслати|发送|傳送|送信"
    ].joined(separator: "|")
    return label.range(of: "(?i)\\b(?:\(restricted))\\b", options: .regularExpression) == nil
  }

  // Bind the entire literal before workflow splitting. The words of a
  // message are never fed back into a classifier or parsed as a second step.
  private static func draftRequest(_ request: String, current: Bool) throws -> Self? {
    let command = #"(?:reply|(?:draft|write|compose|type) (?:a |the )?(?:reply|message|draft))"#
    let prefix = #"(?:(?:in |on )?telegram[,.:]?|open telegram,? (?:and|then))\s+"#
    let edit = request.fields(#"\#(prefix)(.+)"#)?.first ?? (current ? request : "")
    if let value = edit.fields(#"(?:replace|change) (?:my |the |this )?draft (?:with|to)[:,]? (.+)"#)?.first {
      return try .existingDraft(.replace(messageBody(value)))
    }
    if let value = edit.fields(#"(?:add|append) to (?:my |the |this )?draft(?: saying)?[:,]? (.+)"#)?.first {
      return try .existingDraft(.append(messageBody(value)))
    }
    // Share existing selection edit rules and protected-value checks.
    // Replace only the draft target phrase, never message or contact text.
    if let target = edit.range(of: #"(?i)\b(?:my|the|this) (?:telegram )?draft\b"#, options: .regularExpression),
       let change = try SelectionEdit.parse(edit.replacingCharacters(in: target, with: "the selection")) {
      switch change {
      case .rewrite, .substitute, .lowercase, .uppercase, .titleCase: return .existingDraft(.edit(change))
      default: break
      }
    }
    let delimiter = #"(?:[,.:]?\s+(?:saying|that(?: says)?|with(?: (?:the )?(?:words|text))?)[:,]? |[:,] | )"#
    let to = #"(?:(?:write|draft|compose|send) (?:a )?(?:message|reply) to|message|tell|write to|reply to)"#
    let separator = #",? (?:saying|that says)[:,]? "#
    if let reply = edit.fields(#"(?:(?:draft|write|compose) (?:a )?)?reply to (?:the )?(?:last|latest|bottom)(?: visible)? message\#(delimiter)(.+)"#)?.first {
      return try .replyToLast(messageBody(reply))
    }
    let addressed = request.fields(#"\#(prefix)\#(to) (.+?)\#(separator)(.+)"#)
      ?? request.fields(#"\#(to) (.+?) (?:on|in) telegram\#(separator)(.+)"#)
      ?? request.fields(#"(?:draft|write|compose|send) (?:a )?telegram message to (.+?)\#(separator)(.+)"#)
      ?? request.fields(#"send (.+?) (?:a )?telegram message\#(separator)(.+)"#)
      ?? edit.fields(#"(?:send|write|draft) (.+?) (?:a )?message(?:\#(separator)| that )(.+)"#)
      ?? request.fields(#"(?:message|tell|text) (.+?) (?:on|in) telegram[,:]? (?:that )?(.+)"#)
      ?? (current ? request.fields(#"\#(to) (.+?)\#(separator)(.+)"#) : nil)
    if let addressed {
      // Keep another app's explicit addressee out of Telegram. The message
      // itself can still contain a literal phrase like “in Slack”.
      if addressed[0].matches(#".+ (?:in|on|using|via) [\p{L}\d ]+"#) { return nil }
      if addressed[0].matches(#"(?:the )?(?:last|latest|bottom|this|that)(?: visible)? message"#) {
        throw AgentError(.unsupported, "Open the conversation and say “Reply to the last message saying” followed by your reply.")
      }
      return try .draft(messageBody(addressed[1]), to: chatName(addressed[0]))
    }
    if let phrase = edit.fields(#"(?:tell|message|text|write to|reply to) (.+)"#)?.first,
       !phrase.matches(#"me .*"#), !NativeGoal.isSensitive(phrase) {
      // Only a visible recipient can delimit this shorthand. A location
      // following the start of a sentence belongs to the message. An app
      // qualifier before the sentence still belongs to another destination.
      let address = phrase.fields(#"(.+?) (?:that|with|i|we|you|i['’]m|we['’]re) .+"#)?.first ?? phrase
      guard !address.matches(#".+ (?:in|on|via|using) .+"#) else { return nil }
      return .visibleDraft(phrase)
    }
    let start = request.fields(#"\#(prefix)\#(command)\#(delimiter)(.+)"#)?.first
      ?? request.fields(#"\#(command) (?:in|on) telegram\#(delimiter)(.+)"#)?.first
      ?? (current ? request.fields(#"\#(command)\#(delimiter)(.+)"#)?.first : nil)
    guard let value = start else { return nil }
    return try .draft(messageBody(value))
  }

  static func messageBody(_ value: String) throws -> String {
    let quoted = value.fields(#"["“]([^"”]+)["”][.?!]?"#)?.first
    let body = quoted ?? value
    guard !body.isEmpty, body.utf8.count <= 1_024, !body.hasPrefix("/"),
          !NativeGoal.isSensitive(body), !body.unicodeScalars.contains(where: { $0.properties.isBidiControl }),
          quoted != nil || !body.matches(#"(?:to |in |on |with |saying[.?!]?$|.*\b(?:then|and) (?:send|open|delete|forward)\b).*"#) else {
      throw AgentError(.unsupported, "Open one chat and say “Draft a reply saying” followed by the message.")
    }
    return body
  }

  private static func chatName(_ value: String) throws -> String {
    let name = value.fields(#"["“]([^"”]+)["”]"#)?.first ?? value
    guard !name.matches(#".*\b(?:and then|then|and (?:send|open|click|type|search|reply)|or|instead|unless)\b.*"#),
          !NativeGoal.isSensitive(name), name.utf8.count <= 160, !name.isEmpty,
          !name.unicodeScalars.contains(where: { $0.properties.isBidiControl }) else {
      throw AgentError(.invalidInput, "Name one Telegram chat.")
    }
    return name
  }

  // Common speech recognition variants only in fixed commands. Never
  // substitute words in a contact name, search query or message body.
  private static let unread = #"(?:unread|unred|onred|(?:on|in|and|un) (?:red|read))"#

  private static func menuRequest(_ text: String, explicit: Bool) throws -> Self? {
    if let action = text.fields(#"(copy|reply to) (?:the )?(?:last|latest|bottom)(?: visible)? message"#)?.first {
      return .contextMenu(.message(fromBottom: 1), choosing: action.lowercased() == "copy" ? .copy : .reply)
    }
    let choice: MenuAction
    let target: String
    if let parts = text.fields(#"(pin|unpin|mute|unmute|archive|unarchive) (.+)"#),
       let action = MenuAction(rawValue: parts[0].capitalized) {
      choice = action
      if action == .mute || action == .unmute {
        target = parts[1].fields(#"notifications (?:for|in) (.+)"#)?.first ?? parts[1]
      } else {
        target = parts[1]
      }
    } else if let parts = text.fields(#"mark (.+?) (?:as )?(read|\#(unread))"#) {
      choice = parts[1].lowercased() == "read" ? .read : .unread
      target = parts[0]
    } else {
      return nil
    }
    if target.matches(#"(?:this|(?:the )?(?:current|open)) (?:chat|conversation)"#) {
      return .contextMenu(.chat(nil), choosing: choice)
    }
    let peer = target.fields(#"(?:the )?(.+?) (?:chat|conversation)"#)?.first
      ?? target.fields(#"(?:the )?(?:chat|conversation)(?: with)? (.+)"#)?.first
      ?? (explicit ? target : nil)
    guard let peer else { return nil }
    return try .contextMenu(.chat(chatName(peer)), choosing: choice)
  }

  // Bind every stage before taking the first step. Paths never contain
  // free text, chats, menu actions, or a mid-path setting change.
  private static func controlPath(_ text: String, explicit: Bool) throws -> Self? {
    guard text.mentions("then") else { return nil }
    let parts = text.replacingOccurrences(of: #"(?i)[,.]? (?:and )?then,? +"#, with: "\n",
                                          options: .regularExpression).components(separatedBy: "\n")
    guard parts.count > 1, let start = parts.first,
          start.matches(#"(?:go to|take me to|open|switch to|click|tap|select) .+"#),
          explicit || start.matches(#"(?:go to|take me to|open|switch to) (?:the )?settings"#),
          !start.matches(#".+ (?:chat|conversation)"#) else { return nil }
    guard parts.count <= 4 else { throw AgentError(.limitReached, "Use up to four Telegram controls at a time.") }
    var steps: [ControlStep] = []
    for (index, part) in parts.enumerated() {
      if let toggle = part.fields(#"turn (on|off) (?:the )?(.+)"#) {
        guard index == parts.count - 1 else { throw AgentError(.unsupported, "Put the setting change last.") }
        steps.append(ControlStep(label: toggle[1], state: toggle[0].lowercased() == "on"))
      } else {
        let label = part.fields(#"(?:go to|take me to|open|switch to|click(?: on)?|tap|select) (?:the )?(.+)"#)?.first ?? part
        guard !label.matches(#"(?:tell|reply|type|write|message|search|draft|turn|toggle|switch|scroll|read) .+"#) else {
          throw AgentError(.unsupported, "Name each Telegram button, then an optional switch.")
        }
        steps.append(ControlStep(label: label, state: nil))
      }
    }
    return .path(steps)
  }

  private static func parse(_ text: String, explicit: Bool) throws -> Self? {
    if text.matches(#"(?:what can (?:i|you) (?:do|say)|what(?:['’]s| is) possible|(?:what|which) (?:voice )?commands (?:work|are available)) (?:here|on this screen|in this (?:menu|window|app))"#) {
      return .suggestions
    }
    if let path = try controlPath(text, explicit: explicit) { return path }
    if text.matches(#"(?:scroll|go|jump) to (?:the )?(?:bottom(?: of (?:this|the) (?:chat|conversation))?|(?:latest|newest) messages?)"#) {
      return .navigate("Scroll to Bottom", tab: true)
    }
    let area = #"(?:in )?(?:the )?(chat list|chats|messages|conversation|chat)"#
    if let parts = text.fields(#"(?:scroll|page) (up|down)(?: \#(area))?"#)
      ?? text.fields(#"(?:scroll|page) \#(area) (up|down)"#) {
      let words = parts.map { $0.lowercased() }
      return .scroll(up: words.contains("up"), chats: words.contains("chat list") || words.contains("chats"))
    }
    if let direction = text.fields(#"(?:show|go to|scroll to)(?: me)? (older|earlier|newer|later) messages"#)?.first {
      return .scroll(up: ["older", "earlier"].contains(direction.lowercased()), chats: false)
    }
    if let target = text.fields(#"(?:(?:show|open)(?: me)?(?: the)? (?:actions|options|(?:context )?menu) (?:on|for)|right[ -]click(?: on)?) (?:the )?(.+)"#)?.first {
      if target.matches(#"(?:this|current|open) (?:chat|conversation)"#) { return .contextMenu(.chat(nil)) }
      if target.matches(#"(?:last|latest|bottom)(?: visible)? message"#) { return .contextMenu(.message(fromBottom: 1)) }
      if let ordinal = target.fields(#"(second|third|fourth|fifth)(?:[ -]to[ -]last message| message from the bottom)"#)?.first,
         let offset = ["second", "third", "fourth", "fifth"].firstIndex(of: ordinal.lowercased()) {
        return .contextMenu(.message(fromBottom: offset + 2))
      }
      if let peer = target.fields(#"(.+?) (?:chat|conversation)"#)?.first
        ?? target.fields(#"(?:chat|conversation)(?: with)? (.+)"#)?.first {
        return try .contextMenu(.chat(chatName(peer)))
      }
    }
    if let number = text.fields(#"(?:show|list)(?: me)?(?: the)? (?:numbers|controls|buttons)(?:,)? page (\w+)"#)?.first,
       let index = VoiceGuide.count(number, maximum: 100) {
      return .controls(nil, page: index)
    }
    if text.matches(#"(?:show|list|number)(?: me)?(?: the)? (?:chat numbers|numbered chats|chats with numbers)"#) {
      return .controls("Chat · ")
    }
    if text.matches(#"(?:close|cancel|dismiss|hide) (?:this |the |that )?(?:context |actions |popup )?menu"#) {
      return .dismissMenu
    }
    if text.matches(#"(?:go |navigate |take me )?back(?: to (?:my |the )?(?:chats|chat list))?"#) { return .navigate("Back", tab: true) }
    if text.matches(#"(?:open|view|show)(?: me)?(?: this| the)? (?:chat|conversation|contact) (?:info|information|details|profile)"#) {
      return .navigate("Chat info", tab: true)
    }
    if let label = text.fields(#"(?:go to|take me to|select|open|switch to|show(?: me)?) (?:(?:the|my) )?(.+?) (?:tab|section|folder|page)"#)?.first {
      return .navigate(label, tab: true)
    }
    if text.matches(#"(?:go to|switch to) (?:the )?settings"#) ||
       (explicit && text.matches(#"(?:open|show|go to|switch to) (?:the )?(?:settings|preferences)"#)) {
      return .choose("Settings")
    }
    if text.matches(#"(?:close|exit|dismiss) (?:this |the |the current )?(?:chat |conversation )?search"#) {
      return .searchAction(.close)
    }
    if let direction = text.fields(#"(?:(?:go to|show|show me) )?(?:the )?(next|previous|older|newer) (?:search )?(?:result|match)"#)?.first {
      return .searchAction(direction.matches(#"(?:next|older)"#) ? .older : .newer)
    }
    if text.matches(#"(?:search|find|look) .+"#) { return try searchRequest(text, explicit: explicit) }
    if let label = text.fields(#"(?:click|tap|press|choose)(?: on)? (?:the )?(.+?)(?: button| tab)?"#)?.first {
      if !explicit && label.matches(#".+ (?:in|on|using|via) .+"#) { return nil }
      return .choose(label.fields(#"["“]([^"”]+)["”]"#)?.first ?? label)
    }
    if !explicit && text.matches(#".* (?:in|using) [\p{L} ]+"#) && text.matches(#"(?:turn|switch) .+"#) { return nil }
    if let parts = text.fields(#"(?:turn|switch) (on|off) (?:the )?(.+)"#) {
      return .toggle(parts[1], on: parts[0].lowercased() == "on")
    }
    if let parts = text.fields(#"(?:turn|switch) (?:the )?(.+?) (on|off)"#) {
      return .toggle(parts[0], on: parts[1].lowercased() == "on")
    }
    if text.matches(#"(?:(?:open|select|show|go to|switch to) )?(?:my )?saved messages"#) {
      return .openChat("Saved Messages")
    }
    if let parts = text.fields(#"(?:(?:open|go to|show(?: me)?|switch to) )?(?:the )?(\w+) (?:visible )?(\#(unread) )?(?:chat|conversation)(?:,? please)?"#) {
      let word = parts[0].lowercased()
      let position: ChatPosition? = switch word {
      case "next": .next
      case "previous", "prior": .previous
      case "last", "bottom": .last
      case "top": .ordinal(0)
      default: VoiceGuide.ordinals.firstIndex(of: word).map(ChatPosition.ordinal)
      }
      if let position { return .browse(position, unread: parts.count == 2) }
    }
    if text.matches(#"(?:(?:show|read|review)(?: me)?|what is|what['’]s) (?:this|the|my|the current) (?:telegram )?(?:draft|draught)"#) { return .existingDraft(.read) }
    if text.matches(#"(?:clear|discard) (?:this|the|my|the current) (?:telegram )?(?:draft|draught)"#) { return .existingDraft(.clear) }
    if text.matches(#"send (?:this|the|my|the current) (?:telegram )?(?:draft|draught)"#) { return .sendDraft }
    if text.matches(#"clear (?:the |my )?(?:global )?search(?: field| box| query)?"#) { return .search(nil, inChat: false) }
    if text.matches(#"clear (?:the |this |current )?(?:chat|conversation) search(?: field| query)?"#)
        || text.matches(#"clear (?:the )?search in (?:this|the current) (?:chat|conversation)"#) {
      return .search(nil, inChat: true)
    }
    if text.matches(#"(?:(?:open|show|list)(?: me)?(?: all)?(?: my| the)?|do i have(?: any)?|are there(?: any)?) \#(unread) (?:chats|conversations|messages)"#)
        || (explicit && text.matches(#"(?:what['’]s|what is|anything) new"#)) {
      return .chats(unread: true)
    }
    if text.matches(#"(?:(?:list|show|read)(?: me)?(?: my| the)? (?:visible )?(?:\#(unread) )?(?:chats|conversations|shats|shots)|(?:which|what) chats are \#(unread))"#) {
      return .chats(unread: text.matches(#".*\b\#(unread)\b.*"#))
    }
    if let reading = try conversationRequest(text) { return reading }
    return try navigationRequest(text, explicit: explicit)
  }

  private static func searchRequest(_ text: String, explicit: Bool) throws -> Self? {
    let chat = #"(?:this|the current|the) (?:chat|conversation)"#
    let verb = #"(?:search|find|look(?: up)?)"#
    let description = #"(?:a message|messages)(?: about| mentioning| containing)"#
    let inside = text.fields(#"\#(verb) (?:in )?\#(chat) (?:for )?(.+)"#)?.first
      ?? text.fields(#"\#(verb) (?:for )?(?:a message|messages) in \#(chat) (?:about|mentioning|containing) (.+)"#)?.first
      ?? text.fields(#"\#(verb) (?:for )?(.+?) in \#(chat)"#)?.first
    let named = text.fields(#"\#(verb) (?:in )?(?:the )?(.+?) (?:chat|conversation) for (.+)"#)
      ?? text.fields(#"\#(verb) (?:for )?(.+?) in (?:the )?(.+?) (?:chat|conversation)"#).map { [$0[1], $0[0]] }
    // An unscoped “Search Notes for …” still belongs to Notes when
    // Telegram is in front. Keep app names and website queries out of chat.
    let global = explicit ? text.fields(#"\#(verb) (?:for )?(.+)"#)?.first
      : text.fields(#"\#(verb) for (.+)"#)?.first
    guard let raw = inside ?? named?.last ?? global else { return nil }
    if !explicit && inside == nil && raw.matches(#".+ (?:in|on|using|via) .+"#) { return nil }
    let phrase = raw.fields(#"\#(description) (.+)"#)?.first ?? raw
    let query = phrase.fields(#"["“]([^"”]+)["”]"#)?.first ?? phrase
    guard !query.isEmpty, query.utf8.count <= 256, !NativeGoal.isSensitive(query),
          !query.matches(#"(?:for|in .+|.*\b(?:then|and (?:send|open|click|type|search|reply)|instead|unless)\b.*)"#) else {
      throw AgentError(.invalidInput, "Say “Search Telegram for” followed by just the search term.")
    }
    if inside == nil, let name = named?.first {
      if name.matches(#"(?:this|current|my)"#) { return .search(query, inChat: true) }
      return try .searchChat(chatName(name), for: query)
    }
    return .search(query, inChat: inside != nil)
  }

  private static func conversationRequest(_ text: String) throws -> Self? {
    var question = text
    var chat: String?
    if let parts = text.fields(#"open (?:the )?(.+?) (?:chat|conversation),? (?:and|then) (.+)"#) {
      chat = try chatName(parts[0])
      question = parts[1]
    } else if let parts = text.fields(#"((?:show|read|summari[sz]e) .+?messages?) (?:in|from) (?:the )?(.+?) (?:chat|conversation)"#) {
      question = parts[0]
      if !parts[1].matches(#"(?:this|current)"#) { chat = try chatName(parts[1]) }
    } else if let parts = text.fields(#"((?:show|read|summari[sz]e) .+?messages?) from (.+)"#),
              !parts[1].matches(#".+ (?:on|in|via|using) .+"#) {
      question = parts[0]
      chat = try chatName(parts[1])
    } else if let peer = text.fields(#"(?:summari[sz]e|catch me up on) (?:the )?(.+?) (?:chat|conversation)"#)?.first {
      if !peer.matches(#"(?:this|current|my)"#) { chat = try chatName(peer) }
      question = "Summarize this chat"
    }
    if question.matches(#"(?:catch me up|what did i miss|summari[sz]e what i missed)"#) { question = "Summarize this chat" }
    let aloud = question.fields(#"read (?:out loud|aloud) (.+)"#)?.first
      ?? question.fields(#"read (.+?) (?:aloud|out loud)"#)?.first
    let reading = aloud.map { "Read " + $0 } ?? question
    if let parts = reading.fields(#"(read|show|summari[sz]e|sum up|give me a summary of)(?: me)?(?: the| this| my)?(?: last| latest| recent| visible)?(?: (\w+))? (messages?|chat|conversation)(?: in (?:this|the current) chat)?"#),
       parts.count != 3 || VoiceGuide.count(parts[1], maximum: 10) != nil {
      let count = parts.count == 3 ? VoiceGuide.count(parts[1], maximum: 10) : nil
      let summary = !["read", "show"].contains(parts[0].lowercased())
      return .messages(count: count ?? (parts.last?.lowercased() == "message" ? 1 : 8),
                       mode: aloud != nil ? .aloud : summary ? .summarize : .show, chat: chat)
    }
    if chat != nil { throw AgentError(.unsupported, "Ask to read or summarize messages in a single chat.") }
    return nil
  }

  private static func navigationRequest(_ text: String, explicit: Bool) throws -> Self? {
    if let parts = text.fields(#"(?:show|list|number)(?: me)?(?: the| all)?(?: visible| available)? (?:numbers|controls|buttons|actions)(?: (?:matching|containing|for) (.+))?"#) {
      return .controls(parts.first)
    }
    if text.matches(#"(?:what can (?:i|you) (?:click|press|choose)|(?:what|which) (?:actions|controls|buttons) are available)(?: here)?"#) {
      return .controls(nil)
    }
    if text.matches(#"(?:what|which) (?:chat|conversation) (?:am i in|is (?:this|open)|is selected)"#) {
      return .current
    }
    if let name = text.fields(#"(?:open|select|show|go to|switch to) (?:the |my )?(?:chat|conversation)(?: with| named| called)? (.+)"#)?.first
      ?? text.fields(#"(?:open|select|show|go to|switch to) (?:the )?(.+?) (?:chat|conversation)"#)?.first {
      return try .openChat(chatName(name))
    }
    if explicit, let name = text.fields(#"(?:open|select|switch to|go to|take me to) (?:the )?(.+)"#)?.first {
      return try .navigate(chatName(name), tab: false)
    }
    if let label = text.fields(#"(?:go to|take me to) (?:the )?(.+)"#)?.first,
       !label.matches(#".*[.:/].*"#) {
      return try .navigate(chatName(label), tab: true)
    }
    return nil
  }
}

extension Planner {
  // A location can only be supplied by an active grid. It cannot be
  // inferred from a phrase, supplied by a model, or used to move the mouse.
  package static func telegramCell(_ action: TelegramRequest.CellAction, point: CGPoint, window: CGRect,
                                   foreground: AgentApp?) throws -> Plan {
    guard let foreground, foreground.isTelegram, window.contains(point), !window.isInfinite else { throw AgentError.stale }
    return Plan(command: .telegram(foreground, .cell(action, point: point, window: window)), isInferred: false, foreground: foreground)
  }
}
