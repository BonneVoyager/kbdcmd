import AppKit
import ApplicationServices
import Carbon.HIToolbox
import AgentKit
import Core

extension MacComputer {
  public func telegram(in app: AgentApp, for request: TelegramRequest) throws -> TelegramScreen {
    try Self.requireAccessibility()
    guard app.isTelegram else { throw AgentError.stale }
    return try TelegramWindow(ApplicationView(app)).read(request)
  }
}

/// One regular, foreground window. Telegram has two accessibility renderers.
/// Its history may expose offscreen rows and the chat list need not be an AXTable.
@MainActor struct TelegramWindow {
  let view: ApplicationView
  let window: AXUIElement

  init(_ view: ApplicationView) throws {
    self.view = view
    window = try view.window()
  }

  func validate() throws {
    try view.recheck(window)
    guard NSWorkspace.shared.frontmostApplication == view.process else { throw AgentError.stale }
  }

  func read(_ request: TelegramRequest) throws -> TelegramScreen {
    let rows = try inspect(request)
    let elements = rows.map { row in
      var item = row.item
      item.frame = row.frame
      return item
    }
    return TelegramScreen(elements) { index, interaction in
      let chosen = rows[index]
      let menu: AXUIElement? = if case .dismissMenu = interaction { try popupMenu() } else { nil }
      var earlierOutgoing: [AXUIElement] = []
      var scrollOrigin: ScrollPosition?
      let originalState = [.button, .menuItem, .title].contains(chosen.item.kind) ? try chosen.ref.buttonState() : nil
      return PreparedStep(target: self.view.app.approvalName, execute: {
        let current = try inspect(request)
        let matches = current.filter { item in
          guard item.item.kind == chosen.item.kind, item.item.label == chosen.item.label else { return false }
          if case .searchButton = interaction { return item.ref == chosen.ref }
          if case .cell = request { return item.ref == chosen.ref }
          return true
        }
        guard matches.count == 1, let live = matches.first, live.ref == chosen.ref,
              live.frame == chosen.frame else { throw AgentError.stale }
        if live.item.kind == .chat, !live.item.isUniqueChat(in: current.map(\.item)) { throw AgentError.stale }
        if case .cell(_, let point, _) = request { try checkHit(point, target: live) }
        try validate()
        switch interaction {
        case .dismissMenu:
          guard let menu, try popupMenu() == menu else { throw AgentError.stale }
          if menu.canPerform(kAXCancelAction) {
            let result = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            guard result == .success || result == .cannotComplete else { throw AgentError.stale }
          } else {
            try shortcut(.dismissMenu)
          }
        case .showMenu:
          if case .contextMenu(.chat(nil), _) = request, !sameChat(rows, current) { throw AgentError.stale }
          if live.item.kind == .message, !sameChat(rows, current) { throw AgentError.stale }
          let hit: CGPoint? = if case .cell(_, let point, _) = request { point } else { nil }
          try showMenu(for: live, hit: hit)
        case .send(let text, let editorIndex):
          let editor = rows[editorIndex]
          let editors = current.filter { $0.item.kind == .composer }
          guard sameChat(rows, current), editors.count == 1, editors[0].ref == editor.ref,
                editors[0].item == editor.item, editors[0].item.value == text,
                editors[0].frame == editor.frame,
                TelegramScreen.isSendButton(live.frame, beside: editor.frame) else { throw AgentError.stale }
          earlierOutgoing = current.filter { $0.item.confirmsOutgoing(text) }.map(\.ref)
          try view.press(live.ref, in: window) {
            guard editor.ref.attribute(kAXValueAttribute) as? String == text, editor.ref.telegramLabel == editor.item.label,
                  live.ref.telegramLabel == live.item.label,
                  let header = rows.first(where: { $0.item.kind == .title }), header.ref.telegramLabel == header.item.label
            else { throw AgentError.stale }
          }
        case .searchButton:
          let state: (Row) -> Bool = { $0.item.kind == .chatSearch || $0.item.kind == .resultCount }
          guard sameChat(rows, current), rows.filter(state).map(\.item) == current.filter(state).map(\.item),
                live.item.enabled != false else { throw AgentError.stale }
          try view.press(live.ref, in: window)
        case .revealSearch(let inChat):
          if inChat {
            guard sameChat(rows, current) else { throw AgentError.stale }
            try shortcut(.find)
          } else {
            try view.press(live.ref, in: window)
          }
        case .write(let text):
          guard (live.item.kind == .search || sameChat(rows, current)), live.item == chosen.item, live.ref.writableValue,
                let previous = chosen.item.value, live.ref.attribute(kAXValueAttribute) as? String == previous else { throw AgentError.stale }
          guard AXUIElementSetAttributeValue(live.ref, kAXValueAttribute as CFString, text as CFString) == .success else {
            throw AgentError(.verificationFailed, "Telegram rejected the text. Check the draft before trying again.")
          }
        case .scroll(let up):
          if live.item.kind == .message, !sameChat(rows, current) { throw AgentError.stale }
          let point: CGPoint
          if case .cell(_, let marker, _) = request {
            guard let position = live.scrollPosition, position.fraction != nil || !position.anchors.isEmpty else {
              throw AgentError(.unsupported, "Center a grid cell on a row in a scrollable panel.")
            }
            scrollOrigin = position
            point = marker
          } else {
            point = CGPoint(x: live.frame.midX, y: live.frame.midY)
          }
          try scroll(at: point, up: up)
        case .toggle:
          guard live.item == chosen.item else { throw AgentError.stale }
          try view.press(live.ref, in: window)
        case .openChat where live.item.kind == .saved:
          try shortcut(.savedMessages)
        case .openChat, .press:
          if case .browse(let position, _) = request {
            if position == .next || position == .previous {
              guard sameChat(rows, current) else { throw AgentError.stale }
            }
            guard rows.filter({ $0.item.kind == .chat }).map(\.item) == current.filter({ $0.item.kind == .chat }).map(\.item)
            else { throw AgentError.stale }
          }
          try view.press(live.ref, in: window)
        }
      }, check: {
        let current = try inspect(request)
        switch interaction {
        case .dismissMenu:
          return try popupMenu() == nil && !current.contains(where: { $0.item.kind == .menuItem }) ? .verified : .pending
        case .showMenu:
          if current.contains(where: { $0.item.kind == .menuItem }) { return .verified }
          return try hasMenu(for: chosen.ref) ? .verified : .pending
        case .send(let text, let editorIndex):
          guard sameChat(rows, current) else { throw AgentError.stale }
          let cleared = current.contains { $0.ref == rows[editorIndex].ref && $0.item.kind == .composer && $0.item.value == "" }
          let appeared = current.contains { !earlierOutgoing.contains($0.ref) && $0.item.confirmsOutgoing(text) }
          return cleared && appeared ? .verified : .pending
        case .searchButton(let count):
          guard sameChat(rows, current) else { throw AgentError.stale }
          let fields = current.filter { $0.item.kind == .chatSearch }
          guard let count else { return fields.isEmpty && !current.contains(where: { $0.ref == chosen.ref }) ? .verified : .pending }
          let counters = current.filter { $0.item.kind == .resultCount }
          guard fields.count == 1, fields[0].item.value == rows.first(where: { $0.item.kind == .chatSearch })?.item.value,
                counters.count == 1, let (index, total) = TelegramElement.resultCount(counters[0].item.label) else { return .pending }
          return "\(index) of \(total)" == count ? .verified : .pending
        case .revealSearch(let inChat):
          return current.contains { $0.item.kind == (inChat ? .chatSearch : .search) } ? .verified : .pending
        case .write(let expected):
          guard (chosen.item.kind == .search || sameChat(rows, current)),
                let field = current.first(where: { $0.ref == chosen.ref && $0.item.kind == chosen.item.kind }) else {
            throw AgentError.stale
          }
          return field.item.value == expected ? .verified : .pending
        case .scroll(let up):
          if chosen.item.kind == .message, !sameChat(rows, current) { throw AgentError.stale }
          if let scrollOrigin {
            guard let pane = current.first, pane.frame == chosen.frame, pane.ref == chosen.ref,
                  let position = pane.scrollPosition else { throw AgentError.stale }
            return position.moved(up: up, from: scrollOrigin) ? .verified : .pending
          }
          let visible = current.filter { $0.item.kind == chosen.item.kind }
          // Check for displacement of a visible row, ignoring unrelated
          // changes to chat previews and unread badges.
          for before in rows where before.item.kind == chosen.item.kind {
            guard let after = visible.first(where: { $0.ref == before.ref }) else { continue }
            let delta = after.frame.midY - before.frame.midY
            if up ? delta > 1 : delta < -1 { return .verified }
          }
          return .pending
        case .toggle(let on):
          guard let control = current.first(where: { $0.ref == chosen.ref && $0.item.label == chosen.item.label }) else {
            throw AgentError.stale
          }
          return control.item.value == (on ? "on" : "off") ? .verified : .pending
        case .press:
          guard let originalState else { throw AgentError.stale }
          if chosen.item.kind == .menuItem {
            // Only a menu that visibly closed after the original item's
            // press confirms invocation. Never infer the resulting setting.
            return current.contains { $0.item.kind == .menuItem } ? .pending : .verified
          }
          if current.contains(where: { $0.ref == chosen.ref }), try chosen.ref.buttonState().changed(from: originalState) {
            return .verified
          }
          return TelegramScreen.navigationChanged(from: elements, to: current.map(\.item),
                                                    pressed: chosen.item.label) ? .verified : .pending
        case .openChat(let name):
          let headers = current.filter { $0.item.kind == .title }
          guard headers.count == 1 else { return .pending }
          let label = headers[0].item.label
          if chosen.item.kind == .saved { return TelegramScreen.isSavedLabel(label) ? .verified : .pending }
          return ButtonTarget.matches(label, name) ? .verified : .pending
        }
      })
    }
  }

  private func checkHit(_ point: CGPoint, target: Row) throws {
    guard try hitPath(at: point).contains(target.ref) else { throw AgentError.stale }
  }

  func hitPath(at point: CGPoint) throws -> [AXUIElement] {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(view.root, Float(point.x), Float(point.y), &hit) == .success else {
      throw AgentError.stale
    }
    var path: [AXUIElement] = []
    for _ in 0..<32 {
      try Task.checkCancellation()
      guard let element = hit, element.belongs(to: view.process.processIdentifier) else { break }
      path.append(element)
      if element == window { break }
      hit = element.element(kAXParentAttribute)
    }
    return path
  }

  private func showMenu(for row: Row, hit: CGPoint?) throws {
    try validate()
    try Task.checkCancellation()
    if row.ref.canPerform(kAXShowMenuAction) {
      let result = AXUIElementPerformAction(row.ref, kAXShowMenuAction as CFString)
      guard result == .success || result == .cannotComplete else { throw AgentError.stale }
      return
    }
    // Some Telegram renderers only support a secondary click. Resolve it
    // from a named, visible row and check the native hit before posting.
    guard [.message, .chat].contains(row.item.kind),
          let bounds = window.telegramFrame else {
      throw AgentError(.unsupported, "Telegram didn’t expose a context menu for this control.")
    }
    let area = row.frame.intersection(bounds)
    guard !area.isEmpty else { throw AgentError.stale }
    let point = hit ?? CGPoint(x: area.midX, y: area.midY)
    guard area.contains(point) else { throw AgentError.stale }
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right),
          let up = CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp, mouseCursorPosition: point, mouseButton: .right)
    else { throw AgentError(.unsupported, "The context menu is unavailable.") }
    down.flags = []
    up.flags = []
    try checkHit(point, target: row)
    try validate()
    down.postToPid(view.process.processIdentifier)
    up.postToPid(view.process.processIdentifier)
  }

  private func hasMenu(for element: AXUIElement) throws -> Bool {
    try validate()
    if try popupMenu() != nil { return true }
    return (element.attribute(kAXChildrenAttribute) as? [AXUIElement])?.contains { $0.get(Ax.roleAttr) == kAXMenuRole } == true
  }

  private func scroll(at point: CGPoint, up: Bool) throws {
    guard let bounds = window.telegramFrame, bounds.contains(point),
          let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                              wheel1: up ? 220 : -220, wheel2: 0, wheel3: 0) else { throw AgentError.stale }
    event.location = point
    event.flags = []
    try validate()
    try Task.checkCancellation()
    event.postToPid(view.process.processIdentifier)
  }

  // Telegram registers these shortcuts on the window. No key or modifier
  // comes from speech, and events go only to the verified process.
  private enum Shortcut { case find, savedMessages, dismissMenu }
  private func shortcut(_ shortcut: Shortcut) throws {
    let code: CGKeyCode = switch shortcut {
    case .find: CGKeyCode(kVK_ANSI_F)
    case .savedMessages: CGKeyCode(kVK_ANSI_0)
    case .dismissMenu: CGKeyCode(kVK_Escape)
    }
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    else { throw AgentError(.unsupported, "The Telegram shortcut was unavailable.") }
    down.flags = shortcut == .dismissMenu ? [] : .maskCommand
    up.flags = down.flags
    try validate()
    try Task.checkCancellation()
    down.postToPid(view.process.processIdentifier)
    up.postToPid(view.process.processIdentifier)
  }

  private func sameChat(_ original: [Row], _ current: [Row]) -> Bool {
    let before = original.filter { $0.item.kind == .title }
    let after = current.filter { $0.item.kind == .title }
    return before.count == 1 && after.count == 1 && before[0].item.label == after[0].item.label
      && before[0].ref == after[0].ref
  }
}
