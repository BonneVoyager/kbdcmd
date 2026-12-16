import Foundation

package extension AgentError {
  static var searchUnconfirmed: AgentError {
    .init(.verificationFailed, "The app did not acknowledge the search. Check the search box before retrying.")
  }

  static func fieldExceedsLimit(_ limit: Int) -> AgentError {
    if limit == 0 {
      return AgentError(.unsupported, "Choose an empty field. The existing text was preserved.")
    }
    return AgentError(.unsupported, "The field contains more text than expected. Check its contents in the app.")
  }
}

/// Only the adapter knows what a node is. The same resolver and verifier
/// handle AX elements and in-memory controls. No values are in a snapshot.
package struct NativeElement<Node: Hashable>: Equatable {
  package enum SearchTrigger: Equatable {
    case confirm
    case button(Node)
  }

  package let node: Node
  package let role: InterfaceSummary.Control.Role
  package let label: String
  package let enabled: Bool
  package let writable: Bool
  package let searchTrigger: SearchTrigger?
  package let pressable: Bool
  package let menuPath: [String]
  package let selected: Bool?
  package let position: Double?

  var sensitive: Bool { NativeGoal.isSensitive(label) }

  package init(_ node: Node, role: InterfaceSummary.Control.Role, label: String,
               enabled: Bool, writable: Bool = false, searchTrigger: SearchTrigger? = nil,
               pressable: Bool = false, menuPath: [String] = [],
               selected: Bool? = nil, position: Double? = nil) {
    self.node = node
    let isSearch = role == .textField && (NativeGoal.searchNames.contains(label.menuLookupName) ||
      PageSearchField.name(explicitSearch: false, secure: false, label: label, placeholder: nil) != nil)
    self.role = isSearch ? .searchField : role
    self.label = label
    self.enabled = enabled
    self.writable = writable
    self.searchTrigger = searchTrigger
    self.pressable = pressable
    self.menuPath = menuPath
    self.selected = selected
    self.position = position
  }
}

@MainActor package protocol ControlSurface {
  associatedtype Node: Hashable
  var target: String { get }
  func elements(frontmost: Bool) throws -> [NativeElement<Node>]
  func menus(matching names: Set<String>) throws -> [NativeElement<Node>]
  func text(of element: NativeElement<Node>, limit: Int) throws -> String
  func fill(_ element: NativeElement<Node>, with value: String) throws
  func submitSearch(_ field: NativeElement<Node>, query: String) throws
  func press(_ element: NativeElement<Node>) throws
  func scroll(_ element: NativeElement<Node>, to position: Double, byPage: Bool) throws
  func selection(of picker: NativeElement<Node>) throws -> String
  func options(of picker: NativeElement<Node>) throws -> [NativeElement<Node>]?
  func choose(_ option: NativeElement<Node>, in picker: NativeElement<Node>) throws
}

enum ControlObservation {
  case offers([ControlOffer], window: [WindowControl] = [], sectionQuery: String? = nil)
  case clarify(target: String, labels: [String], bind: @MainActor (Int) throws -> ControlObservation)
  case satisfied(@MainActor () throws -> Void)
  case read(target: String, @MainActor () throws -> String)
  case inspectMenus
  case waiting(Reason)

  enum Reason: String {
    case windowUnavailable, incompleteScan, controlMissing

    var error: AgentError {
      switch self {
      case .windowUnavailable: .init(.unsupported, "No regular window appeared. Open one in the app, then try again.")
      case .incompleteScan: .init(.limitReached, "The window search was incomplete. No control was selected.")
      case .controlMissing: .init(.unsupported, "The requested control was not exposed. Open it in the app, then try again.")
      }
    }
  }

  static func offer(_ offer: ControlOffer) -> Self { .offers([offer]) }
  static var missing: Self { .waiting(.controlMissing) }
}

@MainActor struct ControlOffer {
  let action: UIAction
  let step: PreparedStep
  let preview: String?
  let completesGoal: Bool
  let label: String?

  init(_ action: UIAction, _ step: PreparedStep, preview: String? = nil, completesGoal: Bool = true, label: String? = nil) {
    self.action = action
    self.step = step
    self.preview = preview
    self.completesGoal = completesGoal
    self.label = label
  }
}

@MainActor public final class ControlSession {
  private let capture: (Bool, DesiredControl?) throws -> ControlObservation

  /// The app process is already pinned. Wait for its initial window, then
  /// retain that exact window across subsequent observations and approvals.
  package init<Surface: ControlSurface>(goal: NativeGoal, window: @escaping @MainActor () throws -> Surface?) {
    var current: ControlResolver<Surface>?
    capture = { menus, followUp in
      if current == nil, let surface = try window() { current = ControlResolver(surface: surface) }
      guard let current else { return .waiting(.windowUnavailable) }
      do { return try current.prepare(followUp.map(NativeGoal.adaptive) ?? goal, includingMenus: menus) }
      catch let error as AgentError where error.status == .limitReached { return .waiting(.incompleteScan) }
    }
  }

  func observe(includingMenus: Bool, followUp: DesiredControl?) throws -> ControlObservation {
    try capture(includingMenus, followUp)
  }
}

@MainActor private final class ControlResolver<Surface: ControlSurface> {
  typealias Element = NativeElement<Surface.Node>
  private let surface: Surface
  private var revealed: Element?
  private var expanded: [Element] = []
  private var earlierSections: Set<Surface.Node> = []
  private var selection: (request: DesiredControl, node: Surface.Node)?
  private var verifiedControl: Element?
  private var insertedText: String?

  init(surface: Surface) { self.surface = surface }

  private func window(frontmost: Bool) throws -> [Element] {
    let controls = try surface.elements(frontmost: frontmost)
    // A second plausible control can appear while the planner or user is
    // deciding. Recheck the whole match, including alternatives with a
    // different label, before and after the approved operation.
    if let selection, selection.request.candidates(in: controls).map(\.node) != [selection.node] {
      throw AgentError.stale
    }
    for section in expanded {
      guard let current = try unique(.disclosure, named: section.label, in: controls),
            current.node == section.node, current.selected == true else { throw AgentError.stale }
    }
    return controls
  }

  private func unique(_ role: InterfaceSummary.Control.Role, named name: String?, in controls: [Element]) throws -> Element? {
    let matches = controls.filter { item in item.role == role && (name.map { ButtonTarget.matches(item.label, $0) } ?? true) }
    guard matches.count <= 1 else {
      throw AgentError(.ambiguousTarget, "Several controls match. Specify the exact label or choose a window with one match.")
    }
    return matches.first
  }

  private func revealControls(in controls: [Element], includingMenus: Bool, path: [String]?) throws -> [Element] {
    let names = NativeGoal.searchNames
    let buttons = controls.filter { path == nil && $0.role == .button && names.contains($0.label.menuLookupName) }
    guard buttons.count <= 1 else { throw AgentError(.ambiguousTarget, "Several search controls match. Open the desired box first.") }
    let visible = buttons.filter { $0.enabled && $0.pressable }
    guard includingMenus else { return visible }
    let items: [Element]
    do { items = try surface.menus(matching: names) }
    catch let error as AgentError where error.status == .unsupported { return visible }
    // macOS exposes both Edit → Find (a submenu) and its command
    // Edit → Find → Find… as menu items. Only the leaf is actionable.
    let parents = Set(items.map { Array($0.menuPath.dropLast()) })
    let matches = items.filter { item in
      guard !parents.contains(item.menuPath), NativeGoal.isSearchMenu(item.menuPath) else { return false }
      return path == nil || path?.map(\.menuLookupName) == item.menuPath.map(\.menuLookupName)
    }
    guard matches.count <= 1 else { throw AgentError(.ambiguousTarget, "Several search menu items match. Open the desired box first.") }
    return visible + matches.filter { $0.enabled && $0.pressable }
  }

  private func revealSearch(in controls: [Element], includingMenus: Bool, path: [String]? = nil) throws -> ControlObservation {
    let buttons = try revealControls(in: controls, includingMenus: includingMenus, path: path)
    guard !buttons.isEmpty else { return includingMenus ? .missing : .inspectMenus }
    return .offers(buttons.map { revealOffer($0, includingMenus: includingMenus, path: path) })
  }

  private func revealOffer(_ button: Element, includingMenus: Bool, path: [String]?) -> ControlOffer {
    let menu = !button.menuPath.isEmpty
    let title = menu ? button.menuPath.joined(separator: " → ") : button.label
    let step = PreparedStep(target: "\(surface.target) → \(title)", source: menu ? .menuMatch : .uniqueEnabledButton) { [self] in
      let current = try surface.elements(frontmost: true)
      guard try unique(.searchField, named: nil, in: current) == nil,
            try revealControls(in: current, includingMenus: includingMenus, path: path).contains(button) else { throw AgentError.stale }
      try Task.checkCancellation()
      try surface.press(button)
    } check: { [self] in
      revealed = try unique(.searchField, named: nil, in: surface.elements(frontmost: true))
      return revealed == nil ? .pending : .verified
    }
    return ControlOffer(menu ? .invokeMenu : .pressButton, step,
                        preview: "Press “\(title)” to reveal a search box.", completesGoal: false)
  }

  func prepare(_ goal: NativeGoal, includingMenus: Bool) throws -> ControlObservation {
    let controls = try window(frontmost: false)
    if case .adaptive(let request) = goal {
      return try discover(request, in: controls, includingMenus: includingMenus)
    }
    return try prepare(goal, in: controls, includingMenus: includingMenus)
  }

  private func discover(_ request: DesiredControl, in controls: [Element], includingMenus: Bool) throws -> ControlObservation {
    let candidates: [Element]
    if request.usesPrevious {
      guard let previous = verifiedControl,
            previous.role == (request.previousRoute == .typeText ? .textField : .toggle),
            try unique(previous.role, named: previous.label, in: controls) == previous else { throw AgentError.stale }
      candidates = [previous]
    } else {
      candidates = request.candidates(in: controls)
    }
    for name in request.sections {
      guard let section = try unique(.disclosure, named: name, in: controls) else { return .missing }
      guard section.selected == true else {
        guard candidates.isEmpty else {
          throw AgentError(.ambiguousTarget, "A matching control is visible outside the requested section.")
        }
        return try expand(request, in: controls, named: section)
      }
      if !expanded.contains(section) { expanded.append(section) }
    }
    guard let match = candidates.first else { return try expand(request, in: controls) }
    guard candidates.count == 1 else {
      throw AgentError(.ambiguousTarget, "Several controls match the requested change. Use an exact label.")
    }
    guard !match.sensitive else { throw AgentError(.unsupported, "Choose a non-sensitive control.") }
    let resolved = match.role == .radioButton ? NativeGoal.select(match.label) : request.resolved(match.label)
    try resolved.validate(in: request.app)
    if !request.usesPrevious { selection = (request, match.node) }
    let state = try prepare(resolved, in: controls, includingMenus: includingMenus)
    guard case .offers(let offers, _, _) = state else { return state }
    let window = request.observation(of: controls, focusedOn: match)
    return .offers(offers.map {
      ControlOffer($0.action, $0.step, preview: resolved.preview(in: request.app),
                   completesGoal: $0.completesGoal, label: window.first?.label == match.label ? match.label : nil)
    }, window: window)
  }

  /// A disclosure only reveals controls in the same window. It cannot itself
  /// satisfy a preference, authorize a button press or grant access to text.
  private func expand(_ request: DesiredControl, in controls: [Element], named: Element? = nil) throws -> ControlObservation {
    let sections = controls.filter { $0.role == .disclosure && !$0.label.isEmpty }
    let choices: [Element]
    if let named {
      guard named.selected == false else { return .missing }
      choices = [named]
    } else {
      // Follow one branch. A failed search never authorizes opening siblings.
      guard request.mayExplore, request.sections.isEmpty else { return .missing }
      choices = sections.filter {
        !earlierSections.contains($0.node) && $0.selected == false && $0.enabled && $0.pressable && request.safeLabel($0)
      }
      guard choices.count <= 6 else {
        throw AgentError(.ambiguousTarget, "Name a section to narrow the search.")
      }
    }
    guard let first = choices.first else { return .missing }
    let offers = try choices.map { section in
      guard try unique(.disclosure, named: section.label, in: controls) == section else { throw AgentError.stale }
      guard section.enabled, section.pressable, request.safeLabel(section) else { throw ButtonTarget.disabled }
      return expansion(of: section, for: request, sections: sections)
    }
    return .offers(offers, window: request.observation(of: controls, focusedOn: first),
                   sectionQuery: named == nil ? request.hint : nil)
  }

  private func expansion(of section: Element, for request: DesiredControl, sections: [Element]) -> ControlOffer {
    let step = PreparedStep(target: "\(surface.target) → \(section.label)") { [self] in
      let current = try window(frontmost: true)
      guard current.filter({ $0.role == .disclosure && !$0.label.isEmpty }) == sections,
            request.candidates(in: current).isEmpty,
            try unique(.disclosure, named: section.label, in: current) == section else { throw AgentError.stale }
      try Task.checkCancellation()
      try surface.press(section)
    } check: { [self] in
      let current = try window(frontmost: true)
      guard let changed = try unique(.disclosure, named: section.label, in: current),
            changed.node == section.node else { throw AgentError.stale }
      guard changed.selected == true else { return .pending }
      earlierSections.formUnion(sections.map(\.node))
      expanded.append(changed)
      return .verified
    }
    return ControlOffer(.expand, step, preview: "Expand “\(section.label)” to inspect its controls.",
                        completesGoal: false, label: section.label)
  }

  private func prepare(_ goal: NativeGoal, in controls: [Element], includingMenus: Bool) throws -> ControlObservation {
    switch goal {
    case .adaptive: throw AgentError.stale
    case .toggle(let name, let on):
      return try setState(in: controls, role: .toggle, name: name, desired: on)
    case .select(let name):
      return try setState(in: controls, role: .radioButton, name: name, desired: true)
    case .selectItem(let name):
      return try setState(in: controls, role: nil, name: name, desired: true)
    case .selectRow(let name):
      return try setState(in: controls, role: .row, name: name, desired: true)
    case .choose(let option, let name):
      return try choose(option, in: name, controls: controls)
    case .scroll(let direction):
      return try scroll(in: controls, direction: direction)
    case .showSearch(let path):
      let match = try unique(.searchField, named: nil, in: controls)
      if let revealed, match != revealed { throw AgentError.stale }
      if let field = match {
        return .satisfied { [self] in try recheck(field, named: nil, frontmost: false) }
      }
      return try revealSearch(in: controls, includingMenus: includingMenus, path: path)
    case .search(let value, let name, let mode):
      if name == nil, revealed == nil {
        let fields = controls.filter { $0.role == .searchField }
        if fields.count > 1 { return try clarify(fields, value: value, mode: mode) }
      }
      let match = try unique(.searchField, named: name, in: controls)
      if let revealed, match != revealed { throw AgentError.stale }
      guard let field = match else {
        guard name == nil else { throw AgentError(.unsupported, "No search box has that label.") }
        return try revealSearch(in: controls, includingMenus: includingMenus)
      }
      return try fill(field, named: name, with: value, mode: mode)
    case .fill(let value, let name):
      guard let field = try unique(.textField, named: name, in: controls) else { return .missing }
      return try fill(field, named: name, with: value)
    case .read(let name):
      guard let field = try unique(.textField, named: name, in: controls) else { return .missing }
      guard !field.sensitive, field.enabled else {
        throw AgentError(.unsupported, "Choose an enabled, non-sensitive text field.")
      }
      // Bind the field first. Fetch its contents only after the user approves.
      return .read(target: "\(surface.target) → \(field.label)") { [self] in
        try recheck(field, named: name, frontmost: false)
        try Task.checkCancellation()
        let value = try surface.text(of: field, limit: 1_024)
        if let insertedText, !insertedText.utf8.elementsEqual(value.utf8) { throw AgentError.stale }
        guard value.utf8.count <= 1_024, value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.contains(where: \.isNewline) else {
          throw AgentError(.unsupported, "Only short, single-line field values can be read.")
        }
        try recheck(field, named: name, frontmost: false)
        return value
      }
    }
  }

  private func recheck(_ element: Element, named name: String?, frontmost: Bool = true) throws {
    let current = try window(frontmost: frontmost)
    guard try unique(element.role, named: name, in: current) == element else { throw AgentError.stale }
  }

  private func clarify(_ fields: [Element], value: String, mode: NativeGoal.SearchMode) throws -> ControlObservation {
    let labels = fields.map(\.label)
    guard fields.count <= 8,
          fields.allSatisfy({ !$0.sensitive && !$0.label.isEmpty && $0.label.utf8.count <= 100
            && $0.label.rangeOfCharacter(from: .controlCharacters) == nil }),
          Set(labels.map { $0.lowercased() }).count == fields.count else {
      throw AgentError(.ambiguousTarget, "Several search boxes match. Choose a window with one clearly labelled box.")
    }
    return .clarify(target: surface.target, labels: labels) { [self] index in
      let field = fields[index]
      try recheck(field, named: field.label, frontmost: false)
      return try fill(field, named: field.label, with: value, mode: mode)
    }
  }

  private func setState(in controls: [Element], role: InterfaceSummary.Control.Role?, name: String,
                        desired: Bool) throws -> ControlObservation {
    // When the user says just “select”, the same label must be unique
    // across rows and radio buttons, including after approval.
    func candidate(in observed: [Element]) throws -> Element? {
      if let role { return try unique(role, named: name, in: observed) }
      let row = try unique(.row, named: name, in: observed)
      let option = try unique(.radioButton, named: name, in: observed)
      guard row == nil || option == nil else {
        throw AgentError(.ambiguousTarget, "Say whether to select the row or the option.")
      }
      return row ?? option
    }
    guard let item = try candidate(in: controls) else { return .missing }
    guard !item.sensitive, let selected = item.selected else {
      throw AgentError(.unsupported, "The control’s current state is unavailable.")
    }
    if selected == desired {
      return .satisfied { [self] in
        guard try candidate(in: window(frontmost: false)) == item else { throw AgentError.stale }
        if role == .toggle { verifiedControl = item }
      }
    }
    guard item.enabled, item.role == .row ? item.writable : item.pressable else {
      throw AgentError(.unsupported, "The control cannot be changed.")
    }
    let toggle = role == .toggle
    let step = PreparedStep(target: "\(surface.target) → \(item.label)",
                            source: toggle ? .knownSwitchState : .unselectedOption) { [self] in
      guard try candidate(in: window(frontmost: true)) == item else { throw AgentError.stale }
      try Task.checkCancellation()
      try surface.press(item)
    } check: { [self] in
      let controls = try window(frontmost: true)
      guard let current = try candidate(in: controls), current.node == item.node else { throw AgentError.stale }
      guard current.selected == desired else { return .pending }
      if toggle { verifiedControl = current }
      return .verified
    }
    return .offer(ControlOffer(toggle ? .toggle : .select, step))
  }

  private func scroll(in controls: [Element], direction: NativeGoal.Direction) throws -> ControlObservation {
    guard let bar = try unique(.scrollBar, named: nil, in: controls) else { return .missing }
    guard bar.enabled, bar.writable, let position = bar.position, (0...1).contains(position) else {
      throw AgentError(.unsupported, "Choose one vertical scroll area that exposes its position.")
    }
    let next = direction.destination(from: position)
    if position == next {
      return .satisfied { [self] in try recheck(bar, named: nil, frontmost: false) }
    }
    let step = PreparedStep(target: "\(surface.target) → Vertical scroll bar", source: .verticalScrollBar) { [self] in
      try recheck(bar, named: nil)
      try Task.checkCancellation()
      try surface.scroll(bar, to: next, byPage: direction.byPage)
    } check: { [self] in
      let controls = try surface.elements(frontmost: true)
      guard let current = try unique(.scrollBar, named: nil, in: controls), current.node == bar.node,
            let actual = current.position, (0...1).contains(actual) else { throw AgentError.stale }
      if direction.byPage {
        let moved = direction == .pageUp ? actual < position : actual > position
        return moved ? .verified : .pending
      }
      return abs(actual - next) <= 0.005 && actual != position ? .verified : .pending
    }
    return .offer(ControlOffer(.scroll, step))
  }

  // An approval is for this exact picker and option together. Looking for the
  // option only inside its opened menu prevents a neighbouring picker from
  // becoming the target.
  private func choose(_ option: String, in name: String, controls: [Element]) throws -> ControlObservation {
    guard let picker = try unique(.menuButton, named: name, in: controls) else { return .missing }
    guard picker.enabled, picker.pressable, !picker.sensitive else { throw AgentError(.unsupported, "Choose an enabled dropdown.") }
    let original = try surface.selection(of: picker)
    if ButtonTarget.matches(original, option) {
      return .satisfied { [self] in
        try recheck(picker, named: name, frontmost: false)
        guard try surface.selection(of: picker) == original else { throw AgentError.stale }
      }
    }
    let target = "\(surface.target) → \(name) → \(option)"
    func item() throws -> Element? {
      try recheck(picker, named: name)
      guard try surface.selection(of: picker) == original else { throw AgentError.stale }
      guard let choices = try surface.options(of: picker) else { return nil }
      guard let item = try unique(.menuButton, named: option, in: choices), item.enabled, item.pressable else {
        throw AgentError(.unsupported, "The dropdown does not offer that enabled option.")
      }
      return item
    }
    let step = PreparedStep(target: target, source: .unselectedOption) { [self] in
      try recheck(picker, named: name)
      guard try surface.selection(of: picker) == original else { throw AgentError.stale }
      try Task.checkCancellation()
      try surface.press(picker)
    } check: { [self] in
      guard let choice = try item() else { return .pending }
      return .next(PreparedStep(target: target) { [self] in
        guard try item() == choice else { throw AgentError.stale }
        try Task.checkCancellation()
        try surface.choose(choice, in: picker)
      } check: { [self] in
        try recheck(picker, named: name)
        return try ButtonTarget.matches(surface.selection(of: picker), option) ? .verified : .pending
      })
    }
    return .offer(ControlOffer(.openPicker, step))
  }

  private func fill(_ field: Element, named name: String?, with value: String,
                    mode: NativeGoal.SearchMode = .fillOnly) throws -> ControlObservation {
    let search = field.role == .searchField
    guard mode != .run || (search && field.searchTrigger != nil) else {
      throw AgentError(.unsupported, "This app does not expose a native search confirmation. Ask to fill the search box without submitting.")
    }
    guard !field.sensitive, field.enabled, field.writable else {
      throw AgentError(.unsupported, "Choose an enabled, empty, writable text field.")
    }
    let target = "\(surface.target) → \(field.label)"
    func matches() throws -> Bool {
      try recheck(field, named: name)
      return try surface.text(of: field, limit: value.utf16.count).utf8.elementsEqual(value.utf8)
    }
    func submission() -> PreparedStep {
      PreparedStep(target: target) { [self] in
        guard try matches() else { throw AgentError.stale }
        try Task.checkCancellation()
        try surface.submitSearch(field, query: value)
      } check: {
        guard try matches() else { throw AgentError.stale }
        return .verified
      }
    }
    // A previous fill-only request may already have prepared this exact
    // query. Never retype it or submit another value, even with auto-approval.
    let existing = try surface.text(of: field, limit: mode == .run ? value.utf16.count : 0)
    if !existing.isEmpty {
      guard mode == .run, existing.utf8.elementsEqual(value.utf8) else {
        throw AgentError(.unsupported, "The field already contains different text. Clear it before searching.")
      }
      return .offer(ControlOffer(.submitSearch, submission()))
    }
    let step = PreparedStep(target: target,
                            source: search ? .emptySearchField : .emptyTextField) { [self] in
      try recheck(field, named: name)
      guard try surface.text(of: field, limit: 0).isEmpty else { throw AgentError.stale }
      try Task.checkCancellation()
      try surface.fill(field, with: value)
    } check: { [self] in
      guard try matches() else { return .pending }
      if !search {
        verifiedControl = field
        insertedText = value
      }
      return mode == .run ? .next(submission()) : .verified
    }
    if mode == .run { return .offer(ControlOffer(.prepareSearch, step)) }
    return .offer(ControlOffer(search ? .typeSearch : .typeText, step))
  }
}
