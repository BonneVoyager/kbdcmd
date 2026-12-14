import Foundation

public enum Route: String, CaseIterable, Codable, Sendable {
  case listApps, openApp, findMenu, showFind, listFolder, createNote, writeTextEdit, openWebsite
  case inspectUI, locateControl, clickButton, showSidebar, hideSidebar
  case inspectPage, locatePageControl, clickPageControl, typeSearch
  case clarify, unsupported
}

public enum Command: Equatable, Sendable {
  case listApps
  case open(AgentApp)
  case inspectUI(AgentApp)
  case locateControl(AgentApp, String)
  case clickButton(AgentApp, String, openIfNeeded: Bool = false)
  case setSidebar(Bool)
  case findMenu(AgentApp, String)
  case showFind
  case listFolder
  case createNote(title: String, body: String)
  case writeTextEdit(String)
  case openWebsite(URL, browser: AgentApp = .safari)
  case inspectPage(AgentApp, matching: String? = nil)
  case web(AgentApp, PageAction)

  public var route: Route {
    switch self {
    case .listApps: .listApps
    case .open: .openApp
    case .inspectUI: .inspectUI
    case .locateControl: .locateControl
    case .clickButton: .clickButton
    case .setSidebar(let visible): visible ? .showSidebar : .hideSidebar
    case .findMenu: .findMenu
    case .showFind: .showFind
    case .listFolder: .listFolder
    case .createNote: .createNote
    case .writeTextEdit: .writeTextEdit
    case .openWebsite: .openWebsite
    case .inspectPage(_, let label): label == nil ? .inspectPage : .locatePageControl
    case .web(_, .typeSearch): .typeSearch
    case .web(_, .click): .clickPageControl
    }
  }

  public var preview: String {
    switch self {
    case .listApps: "List running supported apps."
    case .open(let app): "Open or activate \(app.rawValue)."
    case .inspectUI(let app): "Inspect the controls in \(app.rawValue) without changing the app."
    case .locateControl(let app, let title): "Look for “\(title)” in the window and menus of \(app.rawValue)."
    case .clickButton(let app, let title, let open):
      "\(open ? "Open or activate" : "Activate") \(app.rawValue) and press the “\(title)” button once."
    case .setSidebar(let visible): "\(visible ? "Show" : "Hide") the sidebar in the current Finder window."
    case .findMenu(let app, let title): "Look up “\(title)” in the menus of \(app.rawValue)."
    case .showFind: "Show the Find bar in TextEdit."
    case .listFolder: "Read item names in the current Finder folder."
    case .createNote(let title, let body): "Create one local note in Notes.\n\(title)\n\(body)"
    case .writeTextEdit(let text): "Create a new unsaved TextEdit document with this text.\n\(text)"
    case .openWebsite(let url, let browser): "Open \(url.absoluteString) in \(browser.rawValue)."
    case .inspectPage(let app, let label):
      if let label { "Locate “\(label)” on the active page in \(app.rawValue)." }
      else { "Inspect the active page in \(app.rawValue)." }
    case .web(let app, .typeSearch(let text, let name)):
      "Type “\(text)” into the \(name.map { "“\($0)” " } ?? "")search box in \(app.rawValue) without pressing Enter. The site may receive text as you type."
    case .web(let app, .click(let label, _)):
      "Press “\(label)” once on the active page in \(app.rawValue)."
    }
  }

  public var needsApproval: Bool {
    switch self {
    case .open(let app): app.isThirdParty
    case .createNote, .openWebsite, .writeTextEdit, .clickButton, .web: true
    default: false
    }
  }

  var targetApp: AgentApp? {
    switch self {
    case .listApps: nil
    case .open(let app), .inspectUI(let app), .locateControl(let app, _), .clickButton(let app, _, _), .findMenu(let app, _): app
    case .showFind, .writeTextEdit: .textEdit
    case .listFolder, .setSidebar: .finder
    case .createNote: .notes
    case .openWebsite(_, let app), .inspectPage(let app, _), .web(let app, _): app
    }
  }
}

public enum Status: String, Codable, Sendable {
  case success, preview, unsupported, cancelled, timeout, denied
  case permissionDenied = "permission_denied"
  case approvalRequired = "approval_required"
  case staleElement = "stale_element"
  case ambiguousTarget = "ambiguous_target"
  case verificationFailed = "verification_failed"
  case modelUnavailable = "model_unavailable"
  case invalidInput = "invalid_input"
  case limitReached = "limit_reached"
}

public struct AgentError: LocalizedError, Sendable {
  public let status: Status
  public let message: String

  public init(_ status: Status, _ message: String) {
    self.status = status
    self.message = message
  }

  public var errorDescription: String? { message }

  public static var stale: Self {
    Self(.staleElement, "The app, window or control changed. Check the target and try again.")
  }
}

public struct Outcome: Codable, Sendable {
  public let status: Status
  public let message: String
  public let route: Route?
  public let calls: Int
  public let partial: Bool
  public let items: [String]
  public let decisions: [UIAction]

  public init(_ status: Status, _ message: String, route: Route? = nil, calls: Int = 0,
              partial: Bool = false, items: [String] = [], decisions: [UIAction] = []) {
    self.status = status
    self.message = message
    self.route = route
    self.calls = calls
    self.partial = partial
    self.items = items
    self.decisions = decisions
  }
}
