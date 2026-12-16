import Foundation

/// Choices are scoped to one observation. Only the native adapter has handles.
public enum UIAction: String, Sendable, Codable {
  case adjustOutput = "adjust_output"
  case openFolder = "open_folder"
  case activate = "activate_app"
  case arrangeWindow = "arrange_window"
  case editSelection = "edit_selection"
  case inspectMenus = "inspect_menus"
  case waitForChange = "wait_for_change"
  case askUser = "ask_user"
  case invokeMenu = "invoke_menu"
  case pressFindButton = "press_find_button"
  case pressButton = "press_button"
  case expand
  case dismissMenu = "dismiss_menu"
  case typeSearch = "type_search"
  case prepareSearch = "prepare_search"
  case submitSearch = "submit_search"
  case typeText = "type_text"
  case readText = "read_text"
  case toggle, select, scroll
  case openPicker = "open_picker"
  case clickPageControl = "click_page_control"
  case showFind = "show_find"
  case showSidebar = "show_sidebar"
  case hideSidebar = "hide_sidebar"
  case newNote = "new_note"
  case newDocument = "new_document"
  case blankNote = "blank_note"
  case blankDocument = "blank_document"
  case setNoteText = "set_note_text"
  case setDocumentText = "set_document_text"
  case openWebsite = "open_website"
  case finish, stop

  var requiredNextAction: UIAction? {
    switch self {
    case .newNote: .setNoteText
    case .newDocument: .setDocumentText
    case .openPicker: .select
    case .prepareSearch: .submitSearch
    default: nil
    }
  }
}

public enum UIFact: String, Sendable {
  case closed, background, active
  case findVisible, findHidden, findButton, findMenu
  case sidebarVisible, sidebarHidden, menusInspected
  case windowInspected, windowIncomplete, controlFound, controlMissing, controlDisabled, menuMatch
  case uniqueEnabledButton, contextLimited
  case pageInspected, emptySearchField, pageButton, pageLink
  case emptyTextField, knownSwitchState, unselectedOption, verticalScrollBar
  case localFolder, newNoteMenu, newDocumentMenu, newDocumentButton
}

public struct DecisionContext: Sendable {
  public let goal: Route
  public let app: String
  public let facts: [UIFact]
  public let options: [UIAction]
  public let history: [UIAction]
}

public protocol StepPlanner {
  @MainActor func nextStep(for context: DecisionContext) async throws -> UIAction
  @MainActor func chooseControl(for context: ControlContext) async throws -> String
}

/// One reference per admissible action. References are valid only for the
/// current observation. All underlying handles stay in the local resolver.
public struct ControlReference: Sendable {
  public let id: String
  public let action: UIAction
  public let role: InterfaceSummary.Control.Role?
  public let label: String?
}

/// Bounded, non-editable UI metadata. No document text, field content, window
/// title or process identity is needed to choose a control.
public struct WindowControl: Sendable {
  static let contextLimit = 12
  public let role: InterfaceSummary.Control.Role
  public let label: String
  public let enabled: Bool
  public let selected: Bool?
}

public struct ControlContext: Sendable {
  public let decision: DecisionContext
  public let completed: [Route]
  public let references: [ControlReference]
  public let constraint: String
  public let window: [WindowControl]
  /// When present, classify this preference among the offered disclosures.
  /// Declining all categories is always valid.
  public let sectionQuery: String?
}

public extension StepPlanner {
  @MainActor func chooseControl(for context: ControlContext) async throws -> String {
    guard context.sectionQuery == nil else { return "stop" }
    let action = try await nextStep(for: context.decision)
    if action == .stop { return "stop" }
    let matches = context.references.filter { $0.action == action }
    guard matches.count == 1, let match = matches.first else { throw AgentError.stale }
    return match.id
  }
}

public enum AppActivity: String, Sendable {
  case closed, background, active

  var fact: UIFact {
    switch self {
    case .closed: .closed
    case .background: .background
    case .active: .active
    }
  }
}

/// One of the two supported reversible UI goals. An adapter may offer a
/// button, a menu command, or both. The runtime binds these to the same goal.
public enum ControlGoal: Equatable {
  case find
  case sidebar(Bool)

  public var app: AgentApp {
    switch self {
    case .find: .textEdit
    case .sidebar: .finder
    }
  }

  var desiredVisibility: Bool {
    switch self {
    case .find: true
    case .sidebar(let visible): visible
    }
  }

  var menuAction: UIAction {
    switch self {
    case .find: .showFind
    case .sidebar(let visible): visible ? .showSidebar : .hideSidebar
    }
  }

  var result: String {
    switch self {
    case .find: "The TextEdit Find bar is visible."
    case .sidebar(let visible): "The Finder sidebar is \(visible ? "visible" : "hidden")."
    }
  }
}

/// Only the adapter holds the original process, window and controls. A new
/// observation invalidates the previous choices. A completed goal must still
/// be true after the model returns.
@MainActor public struct ObservedControl {
  public let visible: Bool?
  public let button: PreparedStep?
  public let menu: PreparedStep?
  public let verifyCurrent: @MainActor () throws -> Void

  public init(visible: Bool?, button: PreparedStep? = nil, menu: PreparedStep? = nil,
              verifyCurrent: @escaping @MainActor () throws -> Void) {
    self.visible = visible
    self.button = button
    self.menu = menu
    self.verifyCurrent = verifyCurrent
  }

  // An absent or disabled menu does not invalidate a freshly verified button.
  // Ambiguity, a stale window or an incomplete traversal still stop the task.
  package static func hiddenFind(button: PreparedStep?, includingMenus: Bool,
                                 verifyCurrent: @escaping @MainActor () throws -> Void,
                                 resolveMenu: () throws -> PreparedStep) throws -> ObservedControl {
    let menu: PreparedStep?
    do {
      menu = try includingMenus ? resolveMenu() : nil
    } catch let error as AgentError where error.status == .unsupported && button != nil {
      menu = nil
    }
    return ObservedControl(visible: false, button: button, menu: menu, verifyCurrent: verifyCurrent)
  }
}

/// Read-only output for the person running "Inspect <app>". This data is
/// separate from DecisionContext. Field and row labels can be matched
/// locally on request, then are removed from the returned summary.
public struct InterfaceSummary {
  public enum Window: String { case regular, dialog, none }

  public struct Control: Decodable {
    public enum Role: String, Decodable, Sendable {
      case button, toggle, menuButton, radioButton, disclosure, slider, textField, searchField, editor, secureTextField, row, scrollBar
    }

    public let role: Role
    public let label: String?
    public let enabled: Bool?
    public let focused: Bool?
    let selected: Bool?

    public init(role: Role, label: String? = nil, enabled: Bool? = nil, focused: Bool = false, selected: Bool? = nil) {
      self.role = role
      self.label = label
      self.enabled = enabled
      self.focused = focused
      self.selected = role == .toggle ? selected : nil
    }

    fileprivate var readableLabel: String? {
      switch role {
      case .button, .toggle, .menuButton, .radioButton, .disclosure: label
      case .textField, .searchField, .editor, .secureTextField, .slider, .scrollBar, .row: nil
      }
    }

    package func matches(_ title: String?) -> Bool {
      guard role != .secureTextField else { return false }
      guard let title else { return true }
      if role == .textField || role == .searchField || role == .row {
        return !NativeGoal.isSensitive(title) && ButtonTarget.matches(label, title)
      }
      return readableLabel?.menuLookupName == title.menuLookupName
    }

    var description: String {
      var details = [role.rawValue]
      if let label = readableLabel, !label.isEmpty {
        let cleaned = label.components(separatedBy: .controlCharacters).joined(separator: " ")
        details.append(String(cleaned.prefix(80)) + (cleaned.count > 80 ? "…" : ""))
      }
      if let enabled { details.append(enabled ? "enabled" : "disabled") }
      if focused == true { details.append("focused") }
      return details.joined(separator: " · ")
    }
  }

  public static let limit = 32
  // Inspect a wider set for duplicate labels. The spoken result still
  // offers at most 12 choices and never sends this list to a planner.
  package static let discoveryLimit = 200
  public let activity: AppActivity
  public let window: Window
  public let controls: [Control]
  public let truncated: Bool

  public init(activity: AppActivity, window: Window, controls: [Control] = [], truncated: Bool = false, forVoice: Bool = false) {
    self.activity = activity
    self.window = window
    let visible = controls.filter { $0.role != .secureTextField }
    let limit = forVoice ? Self.discoveryLimit : Self.limit
    self.controls = visible.prefix(limit).map {
      Control(role: $0.role, label: $0.readableLabel, enabled: $0.enabled, focused: $0.focused ?? false,
              selected: forVoice ? $0.selected : nil)
    }
    self.truncated = truncated || visible.count > limit
  }

  func outcome(for app: AgentApp) -> Outcome {
    let title = "\(app.rawValue) · \(activity.rawValue) · \(window == .none ? "no window" : window.rawValue + " window")"
    return Outcome(.success, title, partial: truncated, items: controls.map(\.description))
  }
}
