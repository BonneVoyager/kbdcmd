import Foundation

/// The planner never receives a handle to the computer or to an individual step.
@MainActor public protocol Computer: AnyObject {
  func checkTarget(_ app: AgentApp) throws
  func requireAccessibility() throws
  var apps: [AgentApp] { get }
  var deviceControls: (any DeviceControls)? { get }
  func runningApps() throws -> [AgentApp]
  func activity(of app: AgentApp) throws -> AppActivity
  func verifySpokenTarget(_ app: AgentApp) throws
  func selection(in app: AgentApp, forEditing: Bool) throws -> EditableSelection
  func inspect(_ app: AgentApp, matching title: String?, forVoice: Bool) throws -> InterfaceSummary
  func inspectPage(_ app: AgentApp, matching title: String?, read: PageRead) throws -> PageSummary
  func controls(in app: AgentApp, for goal: NativeGoal) throws -> ControlSession
  func observeControl(_ goal: ControlGoal, includingMenus: Bool) throws -> ObservedControl
  func menuPaths(in app: AgentApp, matching title: String) throws -> [String]
  func listMenus(in app: AgentApp, section: String?) throws -> [String]
  func currentFolderName() throws -> String
  func currentFolder(includeDownloadDates: Bool) throws -> Folder
  func telegram(in app: AgentApp, for request: TelegramRequest) throws -> TelegramScreen
  func prepareReturn(to app: AgentApp) throws -> PreparedStep
  func prepare(_ change: Change) throws -> PreparedStep
  func waitForChange() async throws
}

public extension Computer {
  func prepareReturn(to app: AgentApp) throws -> PreparedStep {
    guard try activity(of: app) == .background else { throw AgentError.stale }
    return try prepare(.activate(app))
  }

  func selection(in app: AgentApp, forEditing: Bool) throws -> EditableSelection { throw EditableSelection.unavailable }
  func currentFolderName() throws -> String { try currentFolder(includeDownloadDates: false).name }
  func verifySpokenTarget(_ app: AgentApp) throws {
    guard try activity(of: app) == .active else { throw AgentError.stale }
  }
  func inspect(_ app: AgentApp, matching title: String?) throws -> InterfaceSummary {
    try inspect(app, matching: title, forVoice: false)
  }
}

public struct Folder {
  public let name: String
  public let items: [String]
  public let truncated: Bool

  let downloadDates: [String: Date]
  let prepareSelection: (@MainActor (String) throws -> PreparedStep)?

  public init(name: String, items: [String], truncated: Bool = false, downloadDates: [String: Date] = [:],
              prepareSelection: (@MainActor (String) throws -> PreparedStep)? = nil) {
    self.prepareSelection = prepareSelection
    self.downloadDates = downloadDates
    self.name = name
    self.items = Array(items.prefix(100))
    self.truncated = truncated || items.count > self.items.count
  }
}

public enum Change: Equatable {
  case activate(AgentApp)
  case newBrowserTab(AgentApp)
  case openFolder(FinderLocation)
  case setMinimized(AgentApp, Bool)
  case setFullScreen(AgentApp, Bool)
  case arrangeWindow(AgentApp, WindowLayout, mainDisplay: Bool = false)
  case showFind
  case pressFindButton
  case pressButton(AgentApp, String)
  case setSidebar(Bool)
  case newNote(String?)
  case newTextDocument(String?)
  case navigate(URL, browser: AgentApp = .safari)
  case web(AgentApp, PageAction)
}

/// A new editor must belong to the single new window. A startup panel may
/// disappear when New Document is pressed, but existing documents must remain.
package struct NewDocumentWindows<Window: Hashable> {
  private let original: Set<Window>
  private let retained: Set<Window>

  package init(_ windows: Set<Window>, dismissing panel: Window? = nil) {
    original = windows
    retained = panel.map { windows.subtracting([$0]) } ?? windows
  }

  package func created(in windows: Set<Window>) throws -> Window? {
    guard retained.isSubset(of: windows) else { throw AgentError.stale }
    let additions = windows.subtracting(original)
    guard additions.count <= 1 else {
      throw AgentError(.ambiguousTarget, "Multiple windows opened. No editor was selected.")
    }
    return additions.first
  }
}

package extension String {
  var menuLookupName: String {
    trimmingCharacters(in: CharacterSet(charactersIn: ".… ")).lowercased()
  }
}

package extension URL {
  internal static let domainPattern = #"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}"#

  /// Safari can display the root slash or omit the standard HTTPS port.
  /// Preserve the exact path, query and fragment to avoid accepting a redirect.
  var normalizedWebAddress: String? {
    guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443
    else { return nil }
    parts.scheme = "https"
    parts.host = host.lowercased()
    parts.port = nil
    if parts.path.isEmpty { parts.path = "/" }
    return parts.string
  }

  func matchesWebAddress(_ observed: URL) -> Bool {
    guard let expected = normalizedWebAddress else { return false }
    return expected == observed.normalizedWebAddress
  }

  /// Safari can land on the www homepage after opening the root domain.
  /// This exception never authorizes a page interaction or a link destination.
  func matchesSafariNavigation(_ observed: URL) -> Bool {
    guard let requested = normalizedWebAddress, let landed = observed.normalizedWebAddress else { return false }
    if requested == landed { return true }
    guard let name = host?.lowercased(), !name.hasPrefix("www."), name.matches(Self.domainPattern),
          requested == "https://\(name)/" else { return false }
    return landed == "https://www.\(name)/"
  }
}

/// A reference is a one-use capability held by the adapter. It captures the actual
/// process, window and control for this observation, never a path of tree indexes.
@MainActor public final class PreparedStep {
  public enum Check {
    case pending
    case navigation(NavigationObservation)
    case arrived(VerifiedNavigation)
    case verified
    case next(PreparedStep)
  }

  public let target: String
  public let source: UIFact?
  var pageIdentity: PageIdentity?
  var usedFieldQuery = false
  private var execute: (@MainActor () throws -> Void)?
  private let check: @MainActor () throws -> Check

  public init(target: String, source: UIFact? = nil, execute: @escaping @MainActor () throws -> Void,
              check: @escaping @MainActor () throws -> Check) {
    self.target = target
    self.source = source
    self.execute = execute
    self.check = check
  }

  public func perform() throws {
    guard let execute else { throw AgentError.stale }
    self.execute = nil
    try execute()
  }

  public func verify() throws -> Check {
    guard execute == nil else { throw AgentError.stale }
    return try check()
  }
}
