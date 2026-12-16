import Foundation

/// A voice request can inspect one window, propose an action and verify the
/// result. Message bodies never enter the planner or a subsequent command.
@MainActor struct TelegramSession {
  let app: AgentApp
  let screen: (TelegramRequest) throws -> TelegramScreen
  let approve: (String, String, Bool) async throws -> Void
  let perform: (PreparedStep, UIAction) async throws -> Void
  let clarify: AgentRuntime.Clarification?
  let waitForChange: () async throws -> Void
  let rewrite: AgentRuntime.Rewrite?
  let summarize: (String) async throws -> String

  func run(_ request: TelegramRequest, inPath: Bool = false) async throws -> Outcome {
    switch request {
    case .cell(let action, let point, _):
      let (label, step, kind) = try screen(request).cell(action, at: point, in: app)
      if let step {
        try await approve("\(request.preview)\n\(label)", step.target, kind != .scroll)
        try await perform(step, kind)
        if action == .menu {
          let popup = try screen(.controls(nil))
          if popup.isMenu { return popup.controls(in: app, matching: nil, page: 1) }
        }
      }
      return Outcome(.success, "Telegram · \(label)")
    case .replyToLast(let text):
      let chat = try currentChat()
      let composer = try screen(.draft(text))
      guard composer.title == chat else { throw AgentError.stale }
      _ = try composer.emptyComposer(for: text)
      let reply = TelegramRequest.contextMenu(.message(fromBottom: 1), choosing: .reply)
      let view = try screen(reply)
      guard view.title == chat else { throw AgentError.stale }
      let menu = try view.menu(for: .message(fromBottom: 1))
      try await approve(request.preview, "Telegram · " + chat, true)
      try await perform(menu.step, .expand)
      try await choose(.reply, from: screen(.controls(nil)))
      return try await writeDraft(text, destination: chat, threaded: true)
    case .contextMenu(let target, let choice):
      let menu = try screen(request).menu(for: target)
      try await approve(request.preview, "Telegram · \(menu.chat)", true)
      try await perform(menu.step, .expand)
      let popup = try screen(.controls(nil))
      if let choice {
        try await choose(choice, from: popup)
        return Outcome(.success, "Telegram · Chose “\(choice.rawValue)” for \(menu.chat).")
      }
      if popup.isMenu { return popup.controls(in: app, matching: nil, page: 1) }
      return Outcome(.success, "Telegram · Say “Show numbers” to choose a menu item.")
    case .chats(let unread): return try screen(request).list(unread: unread)
    case .suggestions: return try screen(request).suggestions(in: app)
    case .controls(let filter, let page): return try screen(request).controls(in: app, matching: filter, page: page)
    case .toggle(let label, let desired):
      let (step, action) = try screen(request).pick(label, in: app, set: desired)
      if let step {
        try await approve(request.preview, step.target, true)
        try await perform(step, action)
      }
      return Outcome(.success, "Telegram · \(label) is \(desired ? "on" : "off").")
    case .path(let steps):
      var result: Outcome?
      for step in steps {
        try Task.checkCancellation()
        let outcome = try await run(step.request, inPath: true)
        if outcome.presentation != nil || outcome.status != .success { return outcome }
        result = outcome
      }
      guard let result else { throw AgentError.stale }
      return result
    case .dismissMenu: return try await dismissMenu(screen(request))
    case .choose, .navigate:
      let view = try screen(request)
      if view.isMenu && inPath { throw AgentError(.unsupported, "Close the Telegram menu before navigating settings.") }
      if view.isMenu, request == .navigate("Back", tab: true) { return try await dismissMenu(view) }
      let resolved: String
      switch try view.resolve(request, in: app) {
      case .exact(let label): resolved = label
      case .suggestions(let outcome): return outcome
      }
      let (step, action) = try view.pick(resolved, in: app)
      if let step {
        let preview = action == .select ? TelegramRequest.openChat(resolved).preview : TelegramRequest.choose(resolved).preview
        // Arbitrary Telegram buttons can trigger a bot or publish a choice.
        // Automatic approval covers known navigation, never an unknown label.
        let navigation = action == .select || (action == .pressButton &&
          ["back", "chat info", "settings", "chats", "contacts", "search", "scroll to bottom"].contains(resolved.lowercased()))
        try await approve(preview, step.target, !navigation)
        try await perform(step, action)
      }
      return Outcome(.success, "Telegram · \(resolved)")
    case .current:
      let title = try currentChat()
      return Outcome(.success, "Current Telegram chat · \(title)")
    case .openChat(let name):
      let opened = try await open(name)
      return Outcome(.success, "Telegram chat open · \(opened)")
    case .browse(let position, let unread):
      let view = try screen(request)
      let name = try view.chat(at: position, unread: unread)
      try await open(name, on: view)
      return Outcome(.success, "Telegram chat open · \(name)")
    case .scroll(let up, let chats):
      let step = try screen(request).scroll(up: up, chats: chats)
      try await approve(request.preview, step.target, false)
      try await perform(step, .scroll)
      return Outcome(.success, "Scrolled the Telegram \(chats ? "chat list" : "messages") \(up ? "up" : "down").")
    case .searchAction(let action):
      let chat = try currentChat()
      let view = try screen(request)
      guard view.title == chat else { throw AgentError.stale }
      let result = try view.searchAction(action)
      try await approve(request.preview, "Telegram · " + chat, false)
      try await perform(result.step, .pressButton)
      return Outcome(.success, result.count.map { "Telegram · Result " + $0 } ?? "Telegram · Chat search closed.")
    case .searchChat(let name, let query):
      let destination = try await open(name)
      return try await search(query, chat: currentChat(matching: destination))
    case .search(let query, let inChat):
      return try await search(query, chat: inChat ? currentChat() : nil)
    case .existingDraft(let action):
      let chat = try currentChat()
      let target = "Telegram · \(chat)"
      if action == .read { try await approve(request.preview, target, false) }
      let view = try screen(request)
      guard view.title == chat else { throw AgentError.stale }
      if action == .read {
        return try Outcome(.success, "\(target) · Unsent draft", items: [view.existingDraft().text])
      }
      let edit = try await view.editDraft(action, rewrite: rewrite)
      try await approve(edit.preview, target, true)
      try await perform(edit.step, .typeText)
      return Outcome(.success, "\(target) · " + (action == .clear ? "Draft cleared." : "Draft updated, unsent."))
    case .sendDraft:
      let chat = try currentChat()
      let view = try screen(request)
      guard view.title == chat else { throw AgentError.stale }
      let draft = try view.sendDraft()
      try await approve("Send the following message to the open chat?\n\n\(draft.text)", "Telegram · \(chat)", true)
      try await perform(draft.step, .pressButton)
      return Outcome(.success, "Telegram · \(chat) · The outgoing message appeared in the conversation.")
    case .visibleDraft(let phrase):
      let view = try screen(.current)
      let draft = try view.addressedDraft(phrase)
      try await open(draft.name, on: view)
      return try await writeDraft(draft.text, destination: draft.name)
    case .draft(let text, let name):
      let destination: String?
      if let name { destination = try await open(name) } else { destination = nil }
      return try await writeDraft(text, destination: destination)
    case .messages(let count, let mode, let name):
      let destination: String?
      if let name { destination = try await open(name) } else { destination = nil }
      let title = try currentChat(matching: destination)
      try await approve(TelegramRequest.messages(count: count, mode: mode).preview, "Telegram · \(title)", mode == .aloud)
      let conversation = try screen(request)
      guard conversation.title == title else { throw AgentError.stale }
      let lines = try conversation.messages(limit: count)
      if mode == .aloud {
        guard lines.joined().utf8.count <= 4_096 else {
          throw AgentError(.limitReached, "Ask for fewer messages to read aloud.")
        }
        return Outcome(.success, "\(title) · Read aloud", items: lines, presentation: .readAloud)
      }
      if mode == .summarize {
        let source = lines.joined(separator: "\n")
        guard source.utf8.count <= 5_000 else { throw AgentError(.limitReached, "Ask for fewer messages to summarize.") }
        let result = try await summarize(source)
        guard try currentChat() == title else { throw AgentError.stale }
        return Outcome(.success, "\(title) · Summary of \(lines.count) visible messages", items: [result])
      }
      return Outcome(.success, "\(title) · Last \(lines.count) visible message\(lines.count == 1 ? "" : "s")", items: lines)
    }
  }

  private func search(_ query: String?, chat: String?) async throws -> Outcome {
    let inChat = chat != nil
    let request = TelegramRequest.search(query, inChat: inChat)
    var view = try screen(request)
    let target = chat.map { "Telegram · " + $0 } ?? "Telegram"
    guard chat == nil || view.title == chat else { throw AgentError.stale }
    if query != nil, let reveal = try view.revealSearch(inChat: inChat) {
      try await approve("Show the search field.", target, false)
      try await perform(reveal, .showFind)
      view = try screen(request)
      guard chat == nil || view.title == chat else { throw AgentError.stale }
    }
    guard let step = try view.search(query, inChat: inChat) else { return Outcome(.success, "Telegram search is empty.") }
    try await approve(request.preview, target, false)
    try await perform(step, .typeSearch)
    guard let query else { return Outcome(.success, "Telegram search cleared.") }
    if !inChat {
      let (_, peers) = try await results(for: query)
      if !peers.isEmpty {
        return Outcome(.success, "Matching Telegram chats", items: peers.map(\.displayName),
                       presentation: .telegramChoices(frames: peers.map(\.frame), chats: true))
      }
    }
    return Outcome(.success, "Searching Telegram. Say “Show numbers” to choose a visible result.")
  }

  private func dismissMenu(_ view: TelegramScreen) async throws -> Outcome {
    let step = try view.dismissMenu()
    try await approve(TelegramRequest.dismissMenu.preview, "Telegram", false)
    try await perform(step, .dismissMenu)
    return Outcome(.success, "Telegram · Menu closed.")
  }

  private func choose(_ choice: TelegramRequest.MenuAction, from popup: TelegramScreen) async throws {
    guard popup.isMenu else { throw AgentError.stale }
    let (step, kind) = try popup.pick(choice.rawValue, in: app)
    guard let step, kind == .invokeMenu else { throw AgentError.stale }
    try await perform(step, kind)
  }

  private func writeDraft(_ text: String, destination: String?, threaded: Bool = false) async throws -> Outcome {
    let chat = try currentChat(matching: destination)
    let request = TelegramRequest.draft(text, to: chat)
    let view = try screen(request)
    guard view.title == chat else { throw AgentError.stale }
    let step = try view.draft(text)
    let check = threaded ? "Check the reply banner in Telegram before approving. " : ""
    try await approve(check + request.preview, "Telegram · \(chat)", true)
    try await perform(step, .typeText)
    return Outcome(.success, "Telegram · \(chat) · Draft ready, unsent.")
  }

  @discardableResult
  private func open(_ name: String, on current: TelegramScreen? = nil) async throws -> String {
    var view = try current ?? screen(.openChat(name))
    var destination = name
    if current == nil, !view.hasChat(name), let clarify {
      var peers = view.suggestions(for: name)
      if peers.isEmpty {
        // A missing recipient is never permission to send private message
        // text as a query. Confirm even if automatic approval is enabled.
        guard name.matches(#"@?[\p{L}\d][\p{L}\d_. '’-]{0,62}"#) else {
          throw AgentError(.unsupported, "Search for a shorter name in Telegram first.")
        }
        let search = TelegramRequest.search(name, inChat: false)
        view = try screen(search)
        if !view.hasGlobalQuery(name) {
          try await approve("That chat isn’t visible. " + search.preview, "Telegram", true)
          if let reveal = try view.revealSearch(inChat: false) {
            try await perform(reveal, .showFind)
            view = try screen(search)
          }
          guard let step = try view.search(name, inChat: false) else { throw AgentError.stale }
          try await perform(step, .typeSearch)
        }
        (view, peers) = try await results(for: name)
      }
      guard !peers.isEmpty else {
        throw AgentError(.unsupported, "No unique matching chats visible. Check the spelling or say “Show numbers” after results appear.")
      }
      guard let index = try await clarify("Telegram · Opening a chat may mark it read.", peers.map(\.displayName)) else {
        throw AgentError(.cancelled, "No chat selected.")
      }
      guard peers.indices.contains(index) else { throw AgentError.stale }
      destination = peers[index].name
    }
    guard let step = try view.chat(named: destination) else { return destination }
    try await approve(TelegramRequest.openChat(destination).preview, step.target, false)
    try await perform(step, .select)
    return destination
  }

  private func results(for query: String) async throws -> (TelegramScreen, [TelegramElement.Chat]) {
    // Network-backed results can arrive after the search field accepts
    // the query. Stop at a short bound and never pick a result by rank.
    for attempt in 1...4 {
      try await waitForChange()
      let view = try screen(.search(query, inChat: false))
      guard view.hasGlobalQuery(query) else { throw AgentError.stale }
      let peers = view.suggestions(for: query)
      if !peers.isEmpty || attempt == 4 { return (view, peers) }
    }
    throw AgentError.stale
  }

  private func currentChat(matching destination: String? = nil) throws -> String {
    guard let title = try screen(.current).title else {
      throw AgentError(.unsupported, "Telegram didn’t expose a single chat title. Choose a conversation first.")
    }
    if let destination, !ButtonTarget.matches(destination, title) { throw AgentError.stale }
    return title
  }
}
