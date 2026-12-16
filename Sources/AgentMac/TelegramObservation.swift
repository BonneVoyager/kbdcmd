import AppKit
import ApplicationServices
import AgentKit
import Core

extension TelegramWindow {
  struct Row {
    let item: TelegramElement
    let frame: CGRect
    let ref: AXUIElement
    var scrollPosition: ScrollPosition?
  }

  /// A client may expose a scrollbar, moving accessibility rows, or both.
  /// Compare geometry with the original objects, never the text at the point.
  struct ScrollPosition {
    let fraction: Double?
    let anchors: [(ref: AXUIElement, y: CGFloat)]

    func moved(up: Bool, from old: Self) -> Bool {
      if let fraction, let previous = old.fraction {
        return up ? fraction < previous : fraction > previous
      }
      return old.anchors.contains { anchor in
        guard let frame = anchor.ref.telegramFrame else { return false }
        let delta = frame.midY - anchor.y
        return up ? delta > 1 : delta < -1
      }
    }
  }

  private func scrollRegion(at point: CGPoint, in bounds: CGRect) throws -> [Row] {
    guard bounds.contains(point), try popupMenu() == nil else { return [] }
    var anchors: [(AXUIElement, CGFloat)] = []
    for element in try hitPath(at: point) {
      guard let role = element.get(Ax.roleAttr), ![kAXMenuRole, "AXWebArea", kAXPopoverRole, kAXSheetRole].contains(role)
      else { return [] }
      guard let frame = element.telegramFrame, frame.contains(point) else { continue }
      if [kAXScrollAreaRole, kAXListRole, kAXTableRole].contains(role) {
        let visible = frame.intersection(bounds)
        guard visible.height >= 80, try hasNativeParent(element) else { return [] }
        let bar = element.element(kAXVerticalScrollBarAttribute)
        let fraction = (bar?.attribute(kAXValueAttribute) as? NSNumber)?.doubleValue
        let position = ScrollPosition(fraction: fraction, anchors: anchors)
        return [Row(item: TelegramElement(.scrollRegion, "Scrollable panel"),
                    frame: visible, ref: element, scrollPosition: position)]
      }
      if [kAXRowRole, kAXGroupRole, kAXButtonRole, kAXCheckBoxRole, kAXStaticTextRole].contains(role) {
        anchors.append((element, frame.midY))
      }
    }
    return []
  }

  private func hasNativeParent(_ element: AXUIElement) throws -> Bool {
    var current = element
    for _ in 0..<32 {
      try Task.checkCancellation()
      guard let parent = current.element(kAXParentAttribute), let role = parent.get(Ax.roleAttr),
            parent.belongs(to: view.process.processIdentifier),
            !["AXWebArea", kAXPopoverRole, kAXSheetRole].contains(role) else { return false }
      if parent == window { return true }
      current = parent
    }
    return false
  }

  /// Native menus can own focus. Loom can also draw a menu in a
  /// non-key panel while the conversation keeps keyboard focus.
  func popupMenu() throws -> AXUIElement? {
    var current = view.root.element(kAXFocusedUIElementAttribute)
    var focused: AXUIElement?
    for _ in 0..<12 {
      guard let item = current, item.belongs(to: view.process.processIdentifier) else { break }
      switch item.get(Ax.roleAttr) {
      case kAXMenuBarRole, kAXMenuBarItemRole:
        throw AgentError(.unsupported, "Close the Mac menu bar menu and try again.")
      case kAXMenuRole: if focused == nil { focused = item }
      default: break
      }
      if item == window || item == view.root { break }
      current = item.element(kAXParentAttribute)
    }
    if let focused { return focused }

    guard let bounds = window.telegramFrame else { throw AgentError.stale }
    let windows = try view.root.uniqueElements(kAXWindowsAttribute, limit: 32, unavailable: "Couldn’t check Telegram panels.")
    guard windows.contains(window) else { throw AgentError.stale }
    var budget = AXTree.Budget(limits: .init(maxDepth: 6, maxNodes: 96, maxChildren: 48, deadline: .now.advanced(by: .milliseconds(500))))
    var menus = Set<AXUIElement>()
    func inspectPanel(_ panel: AXUIElement, depth: Int) throws {
      try Task.checkCancellation()
      guard budget.visit(panel, depth: depth), panel.belongs(to: view.process.processIdentifier),
            let role = panel.get(Ax.roleAttr) else { return }
      if role == kAXMenuRole {
        menus.insert(panel)
      } else if [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, "AXUnknown"].contains(role) {
        for child in budget.children(of: panel, depth: depth) {
          try inspectPanel(child, depth: depth + 1)
        }
      }
    }
    for panel in windows where panel != window {
      guard let frame = panel.telegramFrame, frame.intersects(bounds),
            panel.get(Ax.minimizedAttr) != true, panel.get(Ax.modalAttr) != true,
            [kAXUnknownSubrole, kAXFloatingWindowSubrole, ""].contains(panel.get(Ax.subroleAttr) ?? "") else { continue }
      try inspectPanel(panel, depth: 0)
    }
    guard !budget.isIncomplete, menus.count <= 1 else {
      throw AgentError(.ambiguousTarget, "Close extra Telegram menus before choosing an action.")
    }
    return menus.first
  }

  func inspect(_ request: TelegramRequest) throws -> [Row] {
    try validate()
    guard let bounds = window.telegramFrame else { throw AgentError.stale }
    if case .cell(_, _, let original) = request, bounds != original { throw AgentError.stale }
    if case .cell(let action, let point, _) = request, action == .scrollUp || action == .scrollDown {
      return try scrollRegion(at: point, in: bounds)
    }
    let limit = AXTree.Limits(maxDepth: 32, maxNodes: 1_600, maxChildren: 400,
                              deadline: .now.advanced(by: .seconds(3)))
    var budget = AXTree.Budget(limits: limit)
    var visible: [Row] = []
    // Resolve the header before traversing any list. Its order in AXChildren
    // is not stable and a narrow window can hide the entire chat sidebar.
    var panes: [(ref: AXUIElement, depth: Int, region: CGRect)] = []
    var collectingPanes = true
    let needsComposer: Bool
    switch request {
    case .suggestions, .draft, .existingDraft, .sendDraft: needsComposer = true
    default: needsComposer = false
    }

    // Loom's outer AXSearchField can be read-only and can hide its
    // lazily-created NSTextView from AXChildren. Also check the focused
    // element, only in this app and window, never a web view or composer.
    let focused = view.root.element(kAXFocusedUIElementAttribute)
    func collectSearch(_ element: AXUIElement, role: String) {
      guard let inChat = request.searchInChat,
            role == kAXTextFieldRole || role == kAXTextAreaRole,
            let frame = element.telegramFrame, frame.intersects(bounds),
            (0...150).contains(frame.midY - bounds.minY),
            !visible.contains(where: { $0.ref == element }) else { return }
      let subrole = element.get(Ax.subroleAttr)
      guard subrole != kAXSecureTextFieldSubrole,
            subrole == kAXSearchFieldSubrole || (element == focused && role == kAXTextAreaRole),
            let label = element.telegramLabel,
            let kind = TelegramScreen.searchKind(label: label, offset: frame.minX - bounds.minX),
            kind == (inChat ? .chatSearch : .search),
            element.writableValue, element.get(Ax.enabledAttr) != false,
            let value = element.attribute(kAXValueAttribute) as? String else { return }
      visible.append(Row(item: TelegramElement(kind, label, value: value), frame: frame, ref: element))
    }

    func visit(_ element: AXUIElement, _ depth: Int, _ clip: CGRect, history: Bool = false, menu: Bool = false) throws {
      guard budget.visit(element, depth: depth) else { return }
      try Task.checkCancellation()
      guard let role = element.get(Ax.roleAttr), element.belongs(to: view.process.processIdentifier) else { return }
      if [kAXSheetRole, kAXPopoverRole, "AXWebArea", kAXMenuBarRole].contains(role) { return }
      // A focused NSMenu can live outside the regular window's bounds.
      if role == kAXMenuRole {
        for child in budget.children(of: element, depth: depth) {
          try visit(child, depth + 1, clip, menu: true)
        }
        return
      }
      if menu && (role == kAXMenuItemRole || role == kAXButtonRole) {
        if let frame = element.telegramFrame, let label = element.telegramLabel {
          var item = TelegramElement(.menuItem, label)
          item.enabled = element.canPress
          visible.append(Row(item: item, frame: frame, ref: element))
        }
        return
      }
      if role == kAXTextFieldRole || role == kAXTextAreaRole {
        if request.searchInChat != nil, element.telegramFrame?.intersects(clip) == true {
          collectSearch(element, role: role)
        }
        if needsComposer, role == kAXTextAreaRole, let frame = element.telegramFrame,
           frame.intersects(clip), frame.midY >= bounds.midY,
           element.get(Ax.subroleAttr) != kAXSecureTextFieldSubrole,
           let label = element.telegramLabel, TelegramScreen.isOrdinaryComposer(label) {
          let value = request == .suggestions ? nil : element.attribute(kAXValueAttribute) as? String
          var item = TelegramElement(.composer, label, value: value)
          item.enabled = element.writableValue && element.get(Ax.enabledAttr) != false
          visible.append(Row(item: item, frame: frame, ref: element))
        }
        return
      }
      if role == kAXStaticTextRole, case .searchAction = request, !history,
         let frame = element.telegramFrame, frame.intersects(clip), (0...150).contains(frame.midY - bounds.minY),
         let label = element.telegramLabel ?? (element.attribute(kAXValueAttribute) as? String),
         TelegramElement.resultCount(label) != nil {
        visible.append(Row(item: TelegramElement(.resultCount, label), frame: frame, ref: element))
      }
      if role == kAXStaticTextRole || role == kAXImageRole { return }
      let frame = element.telegramFrame
      let viewport = [kAXScrollAreaRole, kAXListRole, kAXTableRole].contains(role)
      let region = viewport ? clip.intersection(frame ?? clip) : clip
      guard !region.isEmpty else { return }
      if collectingPanes, !menu, role == kAXListRole, frame != nil {
        panes.append((element, depth, region))
        return
      }
      // The history exposes a long, partly virtual list. Its AXGroup
      // values include private text, so only read visible conversation rows
      // on a read request, after approval. Never inspect a web view.
      if history, role == kAXGroupRole, let frame {
        guard frame.intersects(region) else { return }
        switch request {
        case .suggestions, .scroll(_, false), .contextMenu(.message, _), .cell(.identify, _, _), .cell(.menu, _, _):
          // A marker contains geometry only. Do not copy the history into
          // the agent to scroll or open the menu for a visible message.
          visible.append(Row(item: TelegramElement(.message, String(visible.count)), frame: frame.intersection(region), ref: element))
          return
        default: break
        }
        let needsMessage: Bool
        switch request {
        case .messages: needsMessage = true
        case .sendDraft: needsMessage = element.telegramLabel.map(TelegramElement.isOutgoingLabel) ?? false
        default: needsMessage = false
        }
        if needsMessage, let label = element.telegramLabel,
           let value = element.attribute(kAXValueAttribute) as? String, !value.isEmpty {
          visible.append(Row(item: TelegramElement(.message, label, value: value), frame: frame, ref: element))
          return
        }
      }

      if let frame, frame.intersects(region),
         [kAXButtonRole, kAXGroupRole, kAXRowRole].contains(role),
         !history, frame.minX - bounds.minX < 110, frame.width >= 125, (46...86).contains(frame.height),
         frame.midY >= bounds.minY + 52,
         let label = element.telegramLabel, !label.isEmpty {
        // Classic rows are groups. Current chat and search rows are wide
        // buttons in the leading column. Never fetch AXValue to find a chat.
        if role != kAXGroupRole || element.attribute(kAXSelectedAttribute) != nil || element.canPress {
          var item = TelegramElement(.chat, label)
          item.enabled = element.canPress
          visible.append(Row(item: item, frame: frame, ref: element))
          return
        }
      }
      let switchControl = role == kAXCheckBoxRole || role == "AXSwitch"
      let control = switchControl || [kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
                                       kAXRadioButtonRole, kAXDisclosureTriangleRole, "AXTab"].contains(role)
      if collectingPanes, role == kAXButtonRole, let frame, frame.intersects(region),
         let label = element.telegramLabel,
         TelegramScreen.isHeader(frame, in: bounds, label: label, hasStatus: element.attribute(kAXValueAttribute) is String) {
        var item = TelegramElement(.title, label)
        item.enabled = element.canPress
        visible.append(Row(item: item, frame: frame, ref: element))
      } else if control, let frame, frame.intersects(region),
                let label = element.telegramLabel, !label.isEmpty,
                ![kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole].contains(element.get(Ax.subroleAttr) ?? "") {
        let isSend = request == .sendDraft && TelegramScreen.isSendLabel(label)
        var item = TelegramElement(isSend ? .send : switchControl ? .toggle : .button, label)
        if switchControl, let state = element.attribute(kAXValueAttribute) as? Int, state == 0 || state == 1 {
          item.value = state == 1 ? "on" : "off"
        }
        item.enabled = element.canPress
        visible.append(Row(item: item, frame: frame, ref: element))
      }
      if control { return }
      for child in budget.children(of: element, depth: depth) {
        try visit(child, depth + 1, region, history: history, menu: menu)
      }
    }
    let menu = try popupMenu()
    if menu == nil, request.searchInChat != nil, let focused,
       focused.belongs(to: view.process.processIdentifier), focused.element(kAXWindowAttribute) == window,
       let role = focused.get(Ax.roleAttr), try hasNativeParent(focused) {
      collectSearch(focused, role: role)
    }
    try visit(menu ?? window, 0, menu?.telegramFrame ?? bounds)
    collectingPanes = false
    let headers = visible.filter { $0.item.kind == .title }
    let header = headers.count == 1 ? headers[0].frame : nil
    let history = try TelegramScreen.historyIndex(in: panes.map(\.region), below: header)
    for (index, pane) in panes.enumerated() {
      if index == history {
        switch request {
        case .messages, .sendDraft, .suggestions, .scroll(_, false), .contextMenu(.message, _), .cell(.identify, _, _), .cell(.menu, _, _): break
        default: continue
        }
      }
      for child in budget.children(of: pane.ref, depth: pane.depth) {
        try visit(child, pane.depth + 1, pane.region, history: index == history)
      }
    }
    if request == .sendDraft {
      let editors = visible.filter { $0.item.kind == .composer }
      let buttons = visible.filter { $0.item.kind == .send }
      guard editors.count == 1, buttons.count <= 1,
            buttons.allSatisfy({ TelegramScreen.isSendButton($0.frame, beside: editors[0].frame) }) else {
        throw AgentError(.unsupported, "I couldn’t verify the ordinary Send button next to this draft.")
      }
    }
    if case .openChat(let name) = request, ButtonTarget.matches(name, "Saved Messages") {
      visible.append(Row(item: TelegramElement(.saved, "Saved Messages"), frame: bounds, ref: window))
    }
    if case .search(_, let inChat) = request,
       !visible.contains(where: { $0.item.kind == (inChat ? .chatSearch : .search) }) {
      if inChat {
        visible.append(Row(item: TelegramElement(.showChatSearch, "Find"), frame: bounds, ref: window))
      } else {
        let items = try view.menus(matchingAny: Set(["Global Search", "Wyszukiwanie globalne"].map(\.menuLookupName)))
        for menu in items where menu.enabled && menu.element.canPress {
          visible.append(Row(item: TelegramElement(.showSearch, "Global Search"), frame: bounds, ref: menu.element))
        }
      }
    }
    try validate()
    guard !budget.isIncomplete else {
      throw AgentError(.limitReached, "Telegram exposed an incomplete window. Close panels or narrow the search and try again.")
    }
    return visible.sorted { $0.frame.minY < $1.frame.minY }
  }
}

extension AXUIElement {
  var telegramFrame: CGRect? {
    guard let point = get(Ax.topLeftCornerAttr), let size = get(Ax.sizeAttr),
          size.width > 0, size.height > 0 else { return nil }
    return CGRect(origin: point, size: size)
  }

  var telegramLabel: String? {
    for name in [kAXDescriptionAttribute, kAXTitleAttribute, "AXLabel", kAXPlaceholderValueAttribute] {
      if let text = attribute(name) as? String {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty, label.utf8.count <= 512 { return label }
      }
    }
    return nil
  }
}
