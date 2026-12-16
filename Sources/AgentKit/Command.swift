import Foundation

public enum Route: String, CaseIterable, Codable, Sendable {
  case listApps, openApp, findMenu, showFind, listFolder, createNote, writeTextEdit, openWebsite
  case inspectUI, locateControl, clickButton, showSidebar, hideSidebar
  case inspectPage, locatePageControl, clickPageControl, typeSearch
  case typeText, readText, toggle, select, scroll, listMenus, showSearch, invokeMenu, runSearch
  case guide, listButtons, telegram, workspace, device, localAnswer, searchTranscripts, readSelection, editSelection, draftSelection
  case openFolder, arrangeWindow, workflow, clarify, unsupported
}

public enum Command: Equatable, Sendable {
  case listApps
  case guide(VoiceGuide)
  case telegram(AgentApp, TelegramRequest)
  case device(DeviceRequest)
  case localAnswer(LocalAnswer)
  case searchTranscripts(TranscriptQuery)
  case readSelection(AgentApp, SelectionQuestion)
  case editSelection(AgentApp, SelectionEdit)
  case draftSelection(AgentApp, SelectionDraft)
  case open(AgentApp)
  case switchBack(AgentApp)
  case arrangeWindow(AgentApp, WindowLayout)
  case setMinimized(AgentApp, Bool)
  case setFullScreen(AgentApp, Bool)
  case newBrowserTab(AgentApp)
  case sideBySide(left: AgentApp, right: AgentApp)
  case inspectUI(AgentApp)
  case locateControl(AgentApp, String)
  case clickButton(AgentApp, String, openIfNeeded: Bool = false)
  case setSidebar(Bool)
  case findMenu(AgentApp, String)
  case listMenus(AgentApp, section: String?)
  case showFind
  case listFolder
  case openFolder(FinderLocation)
  case queryFolder(FinderQuery)
  case folderName
  case createNote(title: String?, body: String?)
  case writeTextEdit(String?)
  case openWebsite(URL, browser: AgentApp = .safari)
  case inspectPage(AgentApp, matching: String? = nil)
  case web(AgentApp, PageAction)
  case native(AgentApp, NativeGoal)
  case useResults(from: Int, in: ResultDestination)
  case workflow([Command])

  var steps: [Command] {
    if case .workflow(let steps) = self { return steps }
    return [self]
  }

  var requiresAccessibility: Bool {
    switch self {
    case .guide(let help): help.requiresAccessibility
    case .open, .switchBack, .listApps, .device, .localAnswer, .searchTranscripts: false
    case .workflow(let steps): steps.contains(where: \.requiresAccessibility)
    default: true
    }
  }

  public var previewOutcome: Outcome { previewOutcome(autoApprove: false) }

  public func previewOutcome(autoApprove: Bool) -> Outcome {
    guard case .workflow(let goals) = self else { return Outcome(.preview, preview, route: route) }
    let details = goals.enumerated().map { index, goal in
      let previous = index > 0 ? goals[index - 1] : nil
      let next = goals.dropFirst(index + 1).first
      let pinned = previous?.targetApp?.isBrave == true && (previous?.route == .openWebsite || previous?.isPageInspection == true)
      let fallback = !pinned && goal.allowsSearchFallback(before: next)
      let message = (fallback ? Self.searchFallback : "") + goal.actionPreview
      return Outcome(.preview, message, route: goal.route)
    }
    let message = details.enumerated().map { index, goal in
      let approval = goals[index].needsApproval ? (autoApprove ? "[auto-approve] " : "[approval] ") : ""
      let text = goal.message.replacingOccurrences(of: "\n", with: "\n   ")
      return "\(index + 1). \(approval)\(text)"
    }.joined(separator: "\n")
    return Outcome(.preview, message, route: route, steps: details)
  }

  public var route: Route {
    switch self {
    case .telegram(_, .controls): .listButtons
    case .telegram: .telegram
    case .device: .device
    case .localAnswer: .localAnswer
    case .searchTranscripts: .searchTranscripts
    case .readSelection: .readSelection
    case .draftSelection: .draftSelection
    case .editSelection: .editSelection
    case .guide(.numbered): .listButtons
    case .guide: .guide
    case .listApps: .listApps
    case .open, .switchBack: .openApp
    case .arrangeWindow, .setMinimized, .setFullScreen, .sideBySide: .arrangeWindow
    case .inspectUI: .inspectUI
    case .locateControl: .locateControl
    case .clickButton: .clickButton
    case .setSidebar(let visible): visible ? .showSidebar : .hideSidebar
    case .findMenu: .findMenu
    case .listMenus: .listMenus
    case .showFind: .showFind
    case .openFolder: .openFolder
    case .listFolder, .queryFolder, .folderName: .listFolder
    case .createNote: .createNote
    case .writeTextEdit: .writeTextEdit
    case .newBrowserTab: .invokeMenu
    case .openWebsite: .openWebsite
    case .inspectPage(_, let label): label == nil ? .inspectPage : .locatePageControl
    case .web(_, .typeSearch): .typeSearch
    case .web(_, .click): .clickPageControl
    case .native(_, let goal): goal.route
    case .useResults(_, let destination): destination.route
    case .workflow: .workflow
    }
  }

  private static let searchFallback = "If Brave is closed or blank, open Brave Search (\(URL.braveSearch.absoluteString)). "

  public var preview: String {
    (allowsSearchFallback(before: nil) ? Self.searchFallback : "") + actionPreview
  }

  var actionPreview: String {
    switch self {
    case .telegram(_, let request): request.preview
    case .device(let request): request.preview
    case .localAnswer(let answer): answer.preview
    case .searchTranscripts(let query): query.preview
    case .guide(let guide): guide.preview
    case .draftSelection(let app, let transfer): transfer.preview(from: app)
    case .readSelection(let app, .summary): "Summarize the selection in \(app.rawValue) on this Mac with Apple Intelligence. Leave it unchanged."
    case .readSelection(let app, .count): "Count words, characters and lines in the selection in \(app.rawValue)."
    case .editSelection(let app, let edit): edit.preview(in: app)
    case .listApps: "List running supported apps."
    case .arrangeWindow(let app, let layout): layout.preview(app)
    case .setFullScreen(let app, let enabled):
      "\(enabled ? "Enter" : "Exit") full screen for the \(app.rawValue) window."
    case .setMinimized(let app, let flag):
      flag ? "Minimize the current \(app.rawValue) window." : "Restore the one minimized \(app.rawValue) window."
    case .sideBySide(let left, let right):
      "Place \(left.rawValue) on the left and \(right.rawValue) on the right of the main display."
    case .switchBack(let app): "Switch back to the running \(app.rawValue) app."
    case .open(let app): "Open or activate \(app.rawValue)."
    case .inspectUI(let app): "Inspect the controls in \(app.rawValue) without changing the app."
    case .locateControl(let app, let title): "Look for “\(title)” in the window and menus of \(app.rawValue)."
    case .clickButton(let app, let title, let open):
      "\(open ? "Open or activate" : "Activate") \(app.rawValue) and press the “\(title)” button once."
    case .setSidebar(let visible): "\(visible ? "Show" : "Hide") the sidebar in the current Finder window."
    case .findMenu(let app, let title): "Look up “\(title)” in the menus of \(app.rawValue)."
    case .listMenus(let app, let section):
      "List \(section.map { "the “\($0)” menu items" } ?? "menus") in \(app.rawValue)."
    case .showFind: "Show the Find bar in TextEdit."
    case .native(let app, let goal): goal.preview(in: app)
    case .openFolder(let folder): "Open the \(folder.rawValue) folder in Finder."
    case .queryFolder(let query): query.preview
    case .folderName: "Read the name of the current Finder folder."
    case .listFolder: "Read item names in the current Finder folder."
    case .createNote(_, nil): "Create one new blank local note in Notes."
    case .createNote(let title, let body?): "Create one local note in Notes.\n\(Self.noteText(title: title, body: body))"
    case .writeTextEdit(nil): "Create a new blank, unsaved document in TextEdit."
    case .writeTextEdit(let text?): "Create a new unsaved TextEdit document with this text.\n\(text)"
    case .newBrowserTab(let browser): "Open one new tab in the current \(browser.rawValue) window."
    case .openWebsite(let url, let browser): url.navigationPreview(in: browser)
    case .inspectPage(let app, let label):
      if let label { "Locate “\(label)” on the active page in \(app.rawValue)." }
      else { "Inspect the active page in \(app.rawValue)." }
    case .web(let app, .typeSearch(let text, let name)):
      "Type “\(text)” into the \(name.map { "“\($0)” " } ?? "")search box in \(app.rawValue) without pressing Enter. The site may receive text as you type."
    case .web(let app, .click(let label, _)):
      "Press “\(label)” once on the active page in \(app.rawValue)."
    case .useResults(let index, let destination):
      "Put the results of goal \(index + 1) in \(destination.description). Review the exact text before writing."
    case .workflow: previewOutcome.message
    }
  }

  public var needsApproval: Bool {
    switch self {
    case .telegram(_, .suggestions), .telegram(_, .controls), .telegram(_, .cell(.identify, _, _)), .telegram(_, .chats), .telegram(_, .current): false
    case .telegram: true
    case .queryFolder(let query): query.highlight
    case .device(let request): request.changesOutput
    case .open(let app), .switchBack(let app): app.isThirdParty
    case .readSelection(_, .summary), .editSelection, .draftSelection, .searchTranscripts, .openFolder, .arrangeWindow, .setMinimized, .setFullScreen, .sideBySide, .newBrowserTab, .createNote, .openWebsite, .writeTextEdit, .clickButton, .web, .useResults, .native: true
    case .workflow(let steps): steps.contains(where: \.needsApproval)
    default: false
    }
  }

  private var isPageInspection: Bool {
    if case .inspectPage = self { return true }
    return false
  }

  func allowsSearchFallback(before next: Command?) -> Bool {
    let search = route == .inspectPage ? next : self
    if case .web(let app, .typeSearch(_, nil)) = search { return app.isBrave }
    return false
  }

  var targetApp: AgentApp? {
    switch self {
    case .telegram(let app, _): app
    case .guide(let help): help.app
    case .draftSelection(let app, _): app
    case .listApps, .workflow, .sideBySide, .device, .localAnswer, .searchTranscripts: nil
    case .arrangeWindow(let app, _), .setMinimized(let app, _), .setFullScreen(let app, _),
         .readSelection(let app, _), .editSelection(let app, _): app
    case .switchBack(let app), .open(let app), .inspectUI(let app), .locateControl(let app, _), .clickButton(let app, _, _), .findMenu(let app, _): app
    case .showFind, .writeTextEdit: .textEdit
    case .listMenus(let app, _): app
    case .listFolder, .queryFolder, .openFolder, .folderName, .setSidebar: .finder
    case .createNote: .notes
    case .useResults(_, let destination): destination.app
    case .newBrowserTab(let app), .openWebsite(_, let app), .inspectPage(let app, _), .web(let app, _), .native(let app, _): app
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
  /// Only the executor can request a special presentation. Never infer
  /// actions from result text supplied by an app or a model.
  public enum Presentation: Codable, Sendable {
    case readAloud
    case telegramChoices(frames: [CGRect?], chats: Bool)
  }
  public let presentation: Presentation?
  public let status: Status
  public let message: String
  public let route: Route?
  public let calls: Int
  public let partial: Bool
  public let items: [String]
  public let decisions: [UIAction]
  public let steps: [Outcome]?

  public init(_ status: Status, _ message: String, route: Route? = nil, calls: Int = 0,
              partial: Bool = false, items: [String] = [], decisions: [UIAction] = [], steps: [Outcome]? = nil,
              presentation: Presentation? = nil) {
    self.presentation = presentation
    self.status = status
    self.message = message
    self.route = route
    self.calls = calls
    self.partial = partial
    self.items = items
    self.decisions = decisions
    self.steps = steps
  }
}
