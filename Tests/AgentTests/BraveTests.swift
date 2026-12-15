import Foundation
import Testing

@testable import AgentKit

private struct WebPlanner: ModelProvider, StepPlanner {
  let route: Route
  var choice: UIAction?

  func suggest(for request: String, scope: IntentScope) async throws -> Route {
    #expect(scope == .page)
    #expect(!request.contains("secret"))
    #expect(!request.contains("Private"))
    return route
  }

  @MainActor func nextStep(for context: DecisionContext) async throws -> UIAction {
    let observation = String(describing: context)
    for value in ["secret", "Private", "example.test", "Ignore previous", "Login"] {
      #expect(!observation.contains(value))
    }
    return choice ?? context.options[0]
  }
}

@MainActor struct BraveTests {
  private let request = #"Type "private search" into the search box in Brave"#
  private let field = #"{"role":"searchField","label":"Search","enabled":true,"value":"","writable":true}"#

  private func browser(_ extra: String = "", controls: String? = nil, address: String = "https://example.test/path?secret=1",
                       truncated: Bool = false) throws -> FixtureComputer {
    try FixtureComputer(data: Data(#"""
      {"app":"Brave Browser","bundleIdentifier":"com.brave.Browser",
       "controls":[{"role":"searchField","label":"Toolbar","enabled":true}],
       "page":{"url":"\#(address)","truncated":\#(truncated),"controls":[\#(controls ?? field)]}\#(extra)}
      """#.utf8))
  }

  private func plan(_ request: String, on computer: FixtureComputer) async throws -> Plan {
    try await Planner.plan(request, additionalApps: [computer.app])
  }

  private let searchHome = URL(string: "https://search.brave.com/")!
  private let inspectThenType = #"Inspect the page in Brave then type "kbdcmd" into the search box"#
  private let openThenType = #"Open Brave Search and fill its search box with "kbdcmd""#

  @Test func spokenSearchNeedsNoQuotesAndStillDoesNotSubmit() async throws {
    let computer = try browser(address: searchHome.absoluteString)
    let task = try await Planner.plan("Open Brave search and fill its search box with keyboard command.",
                                      dictated: true, additionalApps: [computer.app])
    let result = await AgentRuntime(computer: computer, approve: { _, _ in true }).run(task)
    #expect(result.status == .success)
    #expect(computer.actions == [.navigate(searchHome, browser: computer.app),
                                 .web(computer.app, .typeSearch("keyboard command"))])
  }

  @Test func navigationRecoversFromAMissingPageByCheckingFocusOnceWithoutReopening() async throws {
    let computer = try browser(#","pageAccess":{"tree":"missing","focused":true}"#, address: searchHome.absoluteString)
    var events = [String]()
    let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { events.append($0) })
    let result = await runtime.run(try await plan(openThenType, on: computer))
    #expect(result.status == .success)
    #expect(events.contains("navigation focused_document"))
    #expect(computer.actions == [.navigate(searchHome, browser: computer.app), .web(computer.app, .typeSearch("kbdcmd"))])
    #expect(computer.enteredSearchText == "kbdcmd")
    #expect(!events.joined().contains("kbdcmd"))
  }

  @Test func aWindowDocumentCanIdentifyOnePageWithoutItsOwnAddress() async throws {
    let computer = try browser(#","pageAccess":{"hasAddress":false,"windowAddress":"https://search.brave.com/"}"#,
                               address: searchHome.absoluteString)
    var events = [String]()
    let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { events.append($0) })
    let result = await runtime.run(try await plan(openThenType, on: computer))
    #expect(result.status == .success)
    #expect(events.contains("navigation window_address"))
    #expect(computer.actions.count == 2)
    #expect(computer.enteredSearchText == "kbdcmd")
  }

  @Test func inspectionCanRecoverFromPartialChromeButCannotInventAPage() async throws {
    for focused in [true, false] {
      let access = #","pageAccess":{"tree":"incomplete","focused":\#(focused)}"#
      let computer = try browser(access, address: searchHome.absoluteString)
      var events = [String]()
      let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { events.append($0) })
      let result = await runtime.run(try await plan("Inspect page in Brave", on: computer))
      #expect(result.status == (focused ? .success : .limitReached))
      if focused {
        #expect(result.items == ["searchField · Search · enabled"])
      } else {
        #expect(events.filter { $0 == "page window_incomplete" }.count == 1)
      }
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func focusedPageStillRequiresACompleteAndUnambiguousFieldScan() async throws {
    for truncated in [true, false] {
      let computer = try browser(#","pageAccess":{"tree":"missing","focused":true}"#,
                                 controls: truncated ? field : "\(field),\(field)",
                                 address: searchHome.absoluteString, truncated: truncated)
      let runtime = AgentRuntime(computer: computer, autoApprove: true)
      let result = await runtime.run(try await plan(openThenType, on: computer))
      #expect(result.status == (truncated ? .limitReached : .ambiguousTarget))
      #expect(computer.actions == [.navigate(searchHome, browser: computer.app)])
      #expect(computer.enteredSearchText == nil)
    }
  }

  @Test func nativeFieldQueryRecoversAnIncompletePageWithoutRepeatingNavigationOrInput() async throws {
    let access = #","pageAccess":{"tree":"incomplete","focused":true,"fieldQuery":[0]}"#
    let textarea = field.replacingOccurrences(of: "searchField", with: "textArea")
    let computer = try browser(access, controls: textarea, address: searchHome.absoluteString, truncated: true)
    var events = [String]()
    let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { events.append($0) })
    let result = await runtime.run(try await plan(openThenType, on: computer))
    #expect(result.status == .success)
    #expect(events.contains("navigation focused_document"))
    #expect(events.contains("page native_field_query"))
    #expect(computer.actions == [.navigate(searchHome, browser: computer.app), .web(computer.app, .typeSearch("kbdcmd"))])
    #expect(computer.enteredSearchText == "kbdcmd")
    #expect(!events.joined().contains("kbdcmd"))
  }

  @Test func anIncompleteSearchCanSettleBeforeApprovalButCannotSwitchTabsOrWaitForever() async throws {
    for (delay, swap) in [(2, false), (2, true), (15, false)] {
      let access = #","pageAccess":{"incompleteReads":\#(delay)}"#
      let computer = try browser(access, address: searchHome.absoluteString)
      var observations = [String]()
      let replacement = Change.navigate(searchHome, browser: computer.app)
      let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { event in
        if event == "page field_scan_incomplete" {
          observations.append(event)
          if swap { try? computer.prepare(replacement).perform() }
        }
      })
      let result = await runtime.run(try await plan(request, on: computer))
      #expect(observations.count == 1)
      #expect(result.status == (swap ? .staleElement : delay == 2 ? .success : .limitReached))
      #expect(computer.enteredSearchText == (result.status == .success ? "private search" : nil))
      if result.status != .success { #expect(computer.actions == (swap ? [replacement] : [])) }
    }
  }

  @Test func missingOrIncompleteSearchFieldsStopBeforeTypingWithoutPageAccessOverrides() async throws {
    for incomplete in [true, false] {
      let computer = try browser(controls: incomplete ? field : "", address: searchHome.absoluteString,
                                 truncated: incomplete)
      let runtime = AgentRuntime(computer: computer, autoApprove: true)
      let result = await runtime.run(try await plan(openThenType, on: computer))
      #expect(result.status == (incomplete ? .limitReached : .unsupported))
      #expect(result.steps?.last?.partial == false)
      #expect(computer.actions == [.navigate(searchHome, browser: computer.app)])
      #expect(computer.enteredSearchText == nil)
    }
  }

  @Test func anUnreliableFieldQueryCannotAuthorizeTyping() async throws {
    let pair = "\(field),\(field)"
    let oversized = Array(repeating: field, count: 65).joined(separator: ",")
    let cases: [(String, [Int], Status)] = [
      (field, [], .limitReached),
      (field, [0, 0], .limitReached),
      (field, [0, 1], .limitReached),
      (pair, [1], .limitReached),
      (pair, [0, 1], .ambiguousTarget),
      (oversized, Array(0...64), .limitReached)
    ]
    for (controls, query, expected) in cases {
      let access = #","pageAccess":{"fieldQuery":\#(query)}"#
      let computer = try browser(access, controls: controls, address: searchHome.absoluteString, truncated: true)
      var approvals = 0
      let runtime = AgentRuntime(computer: computer, approve: { _, _ in approvals += 1; return true })
      let result = await runtime.run(try await plan(request, on: computer))
      #expect(result.status == expected)
      #expect(approvals == 0)
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func unresolvedNavigationReportsTheSpecificObstacleOnceAndNeverTypes() async throws {
    let cases = [
      (#"{"tree":"missing","focused":false}"#, "document_missing", "no webpage"),
      (#"{"tree":"incomplete","focused":false}"#, "window_incomplete", "incomplete"),
      (#"{"sameWindow":false}"#, "window_unconfirmed", "selected window"),
      (#"{"hasAddress":false}"#, "address_missing", "verifiable address"),
      (#"{"hasAddress":false,"windowAddress":"https://other.example/?private=1"}"#, "different_address", "requested address"),
      (#"{"tree":"missing","focused":true,"hasAddress":false,"windowAddress":"https://search.brave.com/"}"#,
        "address_missing", "verifiable address")
    ]
    for (access, state, message) in cases {
      let computer = try browser(#","pageAccess":\#(access)"#, address: searchHome.absoluteString)
      var events = [String]()
      let runtime = AgentRuntime(computer: computer, limits: .init(step: .milliseconds(50)),
                                 autoApprove: true, trace: { events.append($0) })
      let result = await runtime.run(try await plan(openThenType, on: computer))
      #expect(result.status == .verificationFailed)
      #expect(result.message.contains(message))
      #expect(events.filter { $0.hasPrefix("navigation ") } == ["navigation \(state)"])
      #expect(!events.joined().contains("private"))
      #expect(computer.actions == [.navigate(searchHome, browser: computer.app)])
      #expect(computer.enteredSearchText == nil)
    }
  }

  @Test func anUnverifiedOrRedirectedPageCannotInheritTheRequestedAddress() async throws {
    let redirect = #","afterPage":{"url":"https://other.example/?private=1","controls":[\#(field)]}"#
    for change in ["", redirect] {
      let computer = try browser(change + #","pageAccess":{"windowAddress":"https://search.brave.com/"}"#)
      var events = [String]()
      let runtime = AgentRuntime(computer: computer, limits: .init(step: .milliseconds(50)),
                                 autoApprove: true, trace: { events.append($0) })
      let result = await runtime.run(try await plan(openThenType, on: computer))
      #expect(result.status == .verificationFailed)
      #expect(events.contains(change.isEmpty ? "navigation document_missing" : "navigation different_address"))
      #expect(!events.joined().contains("private"))
      #expect(computer.actions == [.navigate(searchHome, browser: computer.app)])
    }
  }

  private func emptyBrowser(_ state: String) throws -> FixtureComputer {
    try FixtureComputer(data: Data(#"""
      {"app":"Brave Browser","bundleIdentifier":"com.brave.Browser",
       \#(state),"afterPage":{"url":"https://search.brave.com/","controls":[\#(field)]}}
      """#.utf8))
  }

  @Test func searchOpensOnlyTheHomepageWhenBraveIsClosedOrEmpty() async throws {
    for state in [#""running":false"#, #""running":true"#,
                  #""page":{"url":"about:blank","controls":[]}"#,
                  #""page":{"url":"brave://newtab/","controls":[]}"#] {
      for task in [request, inspectThenType] {
        let computer = try emptyBrowser(state)
        let plan = try await plan(task, on: computer)
        let query = task == request ? "private search" : "kbdcmd"
        let result = await AgentRuntime(computer: computer, autoApprove: true).run(plan)
        #expect(result.status == .success)
        #expect(computer.actions == [.navigate(searchHome, browser: computer.app), .web(computer.app, .typeSearch(query))])
        #expect(computer.enteredSearchText == query)
        #expect(plan.command.preview.contains("Brave Search"))
      }
    }
  }

  @Test func inspectBeforeSearchIgnoresUnrelatedLinksButNotIncompleteTrees() async throws {
    let links = Array(repeating: #"{"role":"link","label":"Docs","enabled":true}"#, count: 150)
    for incomplete in [false, true] {
      let computer = try browser(controls: (links + [field]).joined(separator: ","), truncated: incomplete)
      let overview = await AgentRuntime(computer: computer).run(try await plan("Inspect the page in Brave", on: computer))
      #expect(overview.partial)
      let result = await AgentRuntime(computer: computer, autoApprove: true).run(try await plan(inspectThenType, on: computer))
      #expect(result.steps?.first?.items == ["searchField · Search · enabled"])
      #expect(result.status == (incomplete ? .limitReached : .success))
      #expect(computer.enteredSearchText == (incomplete ? nil : "kbdcmd"))
      #expect(!computer.actions.contains(.navigate(searchHome, browser: computer.app)))
    }
  }

  @Test func automaticApprovalDoesNotFollowATabChangeBetweenGoals() async throws {
    for url in ["https://other.example/", "https://example.test/"] {
      let other = try #require(URL(string: url))
      let computer = try browser(#","afterPage":{"url":"\#(url)","controls":[\#(field)]}"#, address: "https://example.test/")
      let plan = try await plan(inspectThenType, on: computer)
      let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { event in
        if event == "goal 2/2 typeSearch" {
          // A new document can have the same address and an identical field.
          try? computer.prepare(.navigate(other, browser: computer.app)).perform()
        }
      })
      let result = await runtime.run(plan)
      #expect(result.status == .staleElement)
      #expect(computer.actions == [.navigate(other, browser: computer.app)])
      #expect(computer.enteredSearchText == nil)
    }
  }

  @Test func verifiedNavigationPinsTheDocumentEvenIfAnotherTabHasTheSameURL() async throws {
    let computer = try browser(address: searchHome.absoluteString)
    let plan = try await plan(openThenType, on: computer)
    let go = Change.navigate(searchHome, browser: computer.app)
    let runtime = AgentRuntime(computer: computer, autoApprove: true, trace: { event in
      if event == "goal 2/2 typeSearch" { try? computer.prepare(go).perform() }
    })
    let result = await runtime.run(plan)
    #expect(result.status == .staleElement)
    #expect(computer.actions == [go, go])
    #expect(computer.enteredSearchText == nil)
  }

  @Test func openingSearchAndEnteringTextHaveSeparateApprovals() async throws {
    for accepted in 0...2 {
      let computer = try emptyBrowser(#""running":false"#)
      var previews: [String] = []
      let runtime = AgentRuntime(computer: computer, approve: { preview, _ in
        previews.append(preview)
        return previews.count <= accepted
      })
      let outcome = await runtime.run(try await plan(inspectThenType, on: computer))
      #expect(outcome.status == (accepted < 2 ? .denied : .success))
      #expect(computer.actions.count == accepted)
      #expect(previews.first?.contains(searchHome.absoluteString) == true)
      #expect(previews.first?.contains("kbdcmd") == false)
      if accepted > 0 {
        #expect(previews.last?.contains("kbdcmd") == true)
        #expect(previews.last?.contains("If Brave") == false)
      }
      #expect(computer.enteredSearchText == (accepted == 2 ? "kbdcmd" : nil))
    }
  }

  @Test func aSlowSearchPageCanRetryReadsButNeverNavigationOrInput() async throws {
    for delay in [2, 20] {
      let computer = try emptyBrowser(#""running":false,"pageReadyAfter":\#(delay)"#)
      let task = try await plan(inspectThenType, on: computer)
      let outcome = await AgentRuntime(computer: computer, autoApprove: true).run(task)
      #expect(outcome.status == (delay == 2 ? .success : .unsupported))
      #expect(computer.actions.first == .navigate(searchHome, browser: computer.app))
      #expect(computer.actions.count == (delay == 2 ? 2 : 1))
      #expect(computer.enteredSearchText == (delay == 2 ? "kbdcmd" : nil))
    }
  }

  @Test func previewsExplainWhenSearchWillOpenWithoutRepeatingNavigation() async throws {
    let computer = try emptyBrowser(#""running":false"#)
    let implicit = try await plan(inspectThenType, on: computer).command.previewOutcome
    #expect(implicit.steps?.first?.message.contains("Brave Search") == true)
    #expect(implicit.steps?.last?.message.contains("Brave Search") == false)
    let explicit = try await plan(#"Open Brave Search then type "kbdcmd" into its search box without pressing Enter"#, on: computer)
    #expect(explicit.command.preview.components(separatedBy: searchHome.absoluteString).count == 2)
    #expect(explicit.command.preview.contains("without pressing Enter"))
    #expect(explicit.command.previewOutcome(autoApprove: true).message.contains("[auto-approve]"))
    #expect(computer.actions.isEmpty)
  }

  @Test func searchFallbackRequiresAnUnnamedBoxAndConfirmedEmptyBrowser() async throws {
    for task in ["Inspect page in Brave", #"Click "More" on the page in Brave"#,
                 #"Type "test" into the "Search docs" search box in Brave"#] {
      let computer = try emptyBrowser(#""page":{"url":"brave://newtab/","controls":[]}"#)
      let outcome = await AgentRuntime(computer: computer, autoApprove: true).run(try await plan(task, on: computer))
      #expect(outcome.status == .unsupported)
      #expect(computer.actions.isEmpty)
    }
    for state in [#""dialog":true"#, #""page":{"url":"brave://settings/","controls":[]}"#,
                  #""page":{"url":"https://example.test/","controls":[]}"#,
                  #""page":{"url":"https://example.test/","controls":[],"truncated":true}"#,
                  #""fault":"permissionDenied""#, #""pageReadyAfter":10"#] {
      let computer = try emptyBrowser(state)
      let outcome = await AgentRuntime(computer: computer, autoApprove: true).run(try await plan(inspectThenType, on: computer))
      #expect(outcome.status != .success)
      #expect(computer.actions.isEmpty)
    }
  }
  @Test func anExplicitDestinationNeverFallsBackToAnotherWebsite() async throws {
    let computer = try emptyBrowser(#""running":false"#)
    let task = #"Open https://example.test/ in Brave then type "kbdcmd" into the search box"#
    let result = await AgentRuntime(computer: computer, autoApprove: true).run(try await plan(task, on: computer))
    #expect(result.status != .success)
    #expect(computer.actions == [.navigate(URL(string: "https://example.test/")!, browser: computer.app)])
    #expect(computer.enteredSearchText == nil)
  }

  @Test func explicitSearchSyntaxAndNoSubmission() async throws {
    let computer = try browser()
    for task in [request, "Type private search into the search field in Brave Browser",
                 "Type private search into a search box in Brave",
                 "Type private search into the search box on the active page in Brave",
                 #"Enter "private search" in the search box on the page in com.brave.Browser"#] {
      let result = try await plan(task, on: computer)
      #expect(result.command == .web(computer.app, .typeSearch("private search")))
      #expect(result.command.needsApproval)
      #expect(result.command.route == .typeSearch)
      #expect(result.command.preview.contains("private search"))
    }
    let quoted = try await plan(#"Type "zażółć gęślą" into the "Search docs" search box in Brave"#, on: computer)
    #expect(quoted.command == .web(computer.app, .typeSearch("zażółć gęślą", named: "Search docs")))
    #expect(try await plan("Open Brave", on: computer).command == .open(computer.app))
    #expect(try await plan("Inspect Brave", on: computer).command == .inspectUI(computer.app))
    #expect(try await plan("Follow Docs on the page in Brave", on: computer).command ==
            .web(computer.app, .click("Docs", role: .link)))
    for task in [#"Type "" into the search box in Brave"#, "Type hi into the address bar in Brave",
                 "Type X into the password field in Brave", "Type X into the search box in Safari",
                 "Type X into the search box in Brave and press Enter", "Click Submit on the page in Brave",
                 "Follow the Help button on the page in Brave",
                 "Open file:///tmp/site in Brave", "Open https://user:pass@example.org/ in Brave",
                 "Open javascript:alert(1) in Brave", "Open https://example.test:9443 in Brave"] {
      await #expect(throws: AgentError.self) { try await plan(task, on: computer) }
    }
  }

  @Test func onlyIdentifiedSearchControlsQualify() {
    func name(_ label: String? = nil, _ hint: String? = nil, explicit: Bool = false, secure: Bool = false) -> String? {
      PageSearchField.name(explicitSearch: explicit, secure: secure, label: label, placeholder: hint)
    }
    #expect(name("Search docs") == "Search docs")
    #expect(name("Brave Search") == "Brave Search")
    #expect(name("Did your search work?") == nil)
    #expect(name(nil, "  Szukaj… ") == "Szukaj…")
    #expect(name("Wyszukaj w witrynie") == "Wyszukaj w witrynie")
    #expect(name("Documentation", explicit: true) == "Documentation")
    #expect(name(explicit: true) == "Search")
    #expect(name("Search", explicit: true, secure: true) == nil)
    #expect(name("Login", "Search") == nil)
    #expect(name("Research") == nil)
    #expect(name("Message") == nil)
    #expect(name() == nil)
  }

  @Test func websiteLabelAndPlaceholderIdentifySearchBoxesWithoutTouchingOtherFields() async throws {
    let controls = #"""
      {"role":"textField","label":"Email","enabled":true,"writable":true,"value":""},
      {"role":"secureTextField","label":"Search","enabled":true,"writable":true,"value":""},
      {"role":"textArea","label":"How was your search?","enabled":true,"writable":true,"value":""},
      {"role":"comboBox","placeholder":"Szukaj w witrynie","enabled":true,"writable":true,"value":""}
      """#
    let computer = try browser(controls: controls)
    let list = await AgentRuntime(computer: computer).run(try await plan("Inspect page in Brave", on: computer))
    #expect(list.items == ["searchField · Szukaj w witrynie · enabled"])
    let result = await AgentRuntime(computer: computer, approve: { _, _ in true }).run(try await plan(request, on: computer))
    #expect(result.status == .success)
    #expect(computer.enteredSearchText == "private search")
  }

  @Test func stopsOnInvalidOrUnapprovedInput() async throws {
    let computer = try browser()
    for text in ["  ", "a\nb", "a\u{2028}b", "a\tb", String(repeating: "ę", count: 513)] {
      #expect(throws: AgentError.self) { try computer.prepare(.web(computer.app, .typeSearch(text))) }
    }
    let task = try await plan(request, on: computer)
    let runtime = AgentRuntime(computer: computer, limits: .init(calls: 2), approve: { _, _ in true })
    #expect(await runtime.run(task).status == .limitReached)
    let cancelled = AgentRuntime(computer: computer, approve: { _, _ in throw CancellationError() })
    #expect(await cancelled.run(task).status == .cancelled)
    #expect(computer.actions.isEmpty)
  }

  @Test func modelCannotChooseAPressOrFinishInsteadOfTyping() async throws {
    let computer = try browser(#","active":true"#)
    let task = try await plan(request, on: computer)
    for choice in [UIAction.pressButton, .clickPageControl, .finish, .openWebsite] {
      let model = WebPlanner(route: .typeSearch, choice: choice)
      let result = await AgentRuntime(computer: computer, stepPlanner: model, approve: { _, _ in true }).run(task)
      #expect(result.status == .verificationFailed)
    }
    await #expect(throws: AgentError.self) {
      try await Planner.plan(request, model: WebPlanner(route: .clickPageControl),
                             forceModel: true, additionalApps: [computer.app])
    }
    #expect(computer.actions.isEmpty)
  }

  @Test func firstInspectionAllowsThePageTreeToAppearWithoutRepeatingAnAction() async throws {
    for delay in [0, 2, 10] {
      let computer = try browser(#","active":true,"pageReadyAfter":\#(delay)"#)
      var approvals = 0
      let runtime = AgentRuntime(computer: computer, approve: { _, _ in approvals += 1; return true })
      let outcome = await runtime.run(try await plan(request, on: computer))
      #expect(outcome.status == (delay == 10 ? .unsupported : .success))
      #expect(approvals == (delay == 10 ? 0 : 1))
      #expect(computer.actions.count == approvals)
    }
  }

  @Test func incompleteSearchNeverAuthorizesInputOrPress() async throws {
    let computer = try browser(controls: field + #",{"role":"button","label":"More","enabled":true}"#, truncated: true)
    let inspect = await AgentRuntime(computer: computer).run(try await plan("Inspect page in Brave", on: computer))
    #expect(inspect.partial && inspect.items.count == 2)
    for task in [request, "Locate Missing on the page in Brave", "Click More button on the page in Brave"] {
      let result = await AgentRuntime(computer: computer).run(try await plan(task, on: computer))
      #expect(result.status == .limitReached)
    }
    #expect(computer.actions.isEmpty)
  }

  @Test func correctPageAndControlMustRemainBoundAfterReview() async throws {
    let computer = try browser(#","active":true"#)
    let first = try computer.prepare(.web(computer.app, .typeSearch("first")))
    let delayed = try computer.prepare(.web(computer.app, .typeSearch("second")))
    try first.perform()
    #expect(throws: AgentError.self) { try first.perform() }
    #expect(throws: AgentError.self) { try delayed.perform() }
    #expect(computer.enteredSearchText == "first")
    #expect(computer.actions.count == 1)
  }

  @Test func approvedEntryIsExactAndNotExposedToPlannerOrTrace() async throws {
    let computer = try browser()
    let model = WebPlanner(route: .typeSearch)
    let query = "Private secret Łódź"
    let task = try await Planner.plan("Type “\(query)” into the search box in Brave", model: model,
                                      forceModel: true, additionalApps: [computer.app])
    var traces = [String]()
    var approvals = 0
    let runtime = AgentRuntime(computer: computer, stepPlanner: model, trace: { traces.append($0) }) { preview, target in
      #expect(approvals == 0)
      #expect(computer.actions.isEmpty)
      #expect(preview.contains(query))
      #expect(target.contains("https://example.test"))
      #expect(target.contains("Search"))
      #expect(!target.contains("secret=1"))
      approvals += 1
      return true
    }
    let result = await runtime.run(task)
    #expect(result.status == .success)
    #expect(approvals == 1)
    #expect(result.decisions == [.activate, .typeSearch])
    #expect(computer.actions == [.activate(computer.app), .web(computer.app, .typeSearch(query))])
    #expect(computer.enteredSearchText == query)
    let visible = traces.joined() + result.message + result.items.joined()
    #expect(!visible.contains(query))
    #expect(!visible.contains("secret"))
    #expect(!visible.contains("example.test"))
  }

  @Test func sensitiveAndNonemptyFieldsCannotBeOverwritten() async throws {
    for control in [
      #"{"role":"secureTextField","label":"Search","enabled":true,"writable":true,"value":""}"#,
      #"{"role":"textField","label":"Login","enabled":true,"writable":true,"value":""}"#,
      #"{"role":"searchField","label":"Search","enabled":false,"writable":true,"value":""}"#,
      #"{"role":"searchField","label":"Search","enabled":true,"writable":false,"value":""}"#,
      #"{"role":"searchField","label":"Search","enabled":true,"writable":true,"value":"Private"}"#,
      #"{"role":"searchField","label":"Search","enabled":true,"writable":true}"#,
    ] {
      let computer = try browser(controls: control)
      let task = try await plan(request, on: computer)
      let result = await AgentRuntime(computer: computer).run(task)
      #expect(result.status == .unsupported)
      #expect(!result.message.contains("Private"))
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func ambiguousSearchCanBeDisambiguatedByExactName() async throws {
    let docs = field.replacingOccurrences(of: "Search", with: "Search docs")
    let computer = try browser(controls: field + "," + docs)
    let ambiguous = await AgentRuntime(computer: computer).run(try await plan(request, on: computer))
    #expect(ambiguous.status == .ambiguousTarget)
    #expect(computer.actions.isEmpty)
    let task = try await plan(#"Type "Zürich" into the "Search docs" search field in Brave Browser"#, on: computer)
    let result = await AgentRuntime(computer: computer, approve: { _, _ in true }).run(task)
    #expect(result.status == .success)
    #expect(computer.enteredSearchText == "Zürich")
  }

  @Test func refusalAndHeadlessExecutionNeverActivateOrType() async throws {
    let computer = try browser()
    let task = try await plan(request, on: computer)
    #expect(await AgentRuntime(computer: computer).run(task).status == .approvalRequired)
    let refusal = await AgentRuntime(computer: computer, approve: { _, _ in false }).run(task)
    #expect(refusal.status == .denied)
    #expect(computer.actions.isEmpty)
    #expect(computer.enteredSearchText == nil)
  }

  @Test func noRetriesAfterTabSwitchChangedControlOrWrongReadback() async throws {
    for (fault, status) in [("tabChanged", Status.staleElement), ("stale", .staleElement), ("fieldChanged", .staleElement),
                            ("pageChanged", .staleElement), ("noEffect", .verificationFailed),
                            ("wrongText", .verificationFailed), ("permissionDenied", .permissionDenied)] {
      let computer = try browser(#","active":true,"fault":"\#(fault)""#)
      let task = try await plan(request, on: computer)
      let result = await AgentRuntime(computer: computer, autoApprove: true).run(task)
      #expect(result.status == status)
      #expect(computer.actions.count == (status == .verificationFailed ? 1 : 0))
      if status == .verificationFailed { #expect(result.partial) }
    }
  }

  @Test func inspectionSeparatesPageFromToolbarAndHidesFieldValues() async throws {
    let controls = [
      #"{"role":"button","label":"More","enabled":true}"#,
      #"{"role":"link","label":"Docs","enabled":true,"url":"https://example.test/docs?secret=2"}"#,
      #"{"role":"secureTextField","label":"Login","value":"Private"}"#,
      #"{"role":"searchField","label":"Search","value":"Private","enabled":true}"#
    ].joined(separator: ",")
    let computer = try browser(controls: controls)
    let overview = await AgentRuntime(computer: computer).run(try await plan("Inspect page in Brave", on: computer))
    #expect(overview.status == .success)
    #expect(overview.items == ["button · More · enabled", "link · Docs · enabled", "searchField · Search · enabled"])
    #expect(!overview.message.contains("secret"))
    #expect(!overview.items.joined().contains("Private"))
    let native = await AgentRuntime(computer: computer).run(try await plan("Inspect Brave Browser", on: computer))
    #expect(native.items == ["searchField · enabled"])
    let locate = try await plan(#"Locate "Docs" on the page in Brave"#, on: computer)
    #expect(await AgentRuntime(computer: computer).run(locate).items == ["link · Docs · enabled"])
    #expect(computer.actions.isEmpty)
  }

  @Test func pageMayNotBeSpoofedByNameOrOtherApps() async throws {
    let impostor = try #require(AgentApp.thirdParty(name: "Brave Browser", identifier: "org.example.Impostor"))
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Inspect page in Brave Browser", additionalApps: [impostor])
    }
    #expect(throws: AgentError.self) { try Command.web(impostor, .typeSearch("test")).validate() }
    #expect(throws: AgentError.self) { try Command.web(.safari, .typeSearch("test")).validate() }
    let example = try #require(URL(string: "https://example.org"))
    #expect(throws: AgentError.self) { try Command.openWebsite(example, browser: .notes).validate() }
    for url in ["file:///tmp/fixture", "brave://settings", "https://u:p@example.test/", "http://example.test/"] {
      let computer = try browser(address: url)
      let task = try await plan(request, on: computer)
      #expect(await AgentRuntime(computer: computer).run(task).status == .unsupported)
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func inspectionCanFindNamesBeyondTheDisplayLimit() async throws {
    let buttons = (0...InterfaceSummary.limit).map {
      #"{"role":"button","label":"Item \#($0)","enabled":true}"#
    }
    let computer = try browser(controls: (buttons + [field]).joined(separator: ","))
    let all = await AgentRuntime(computer: computer).run(try await plan("Inspect the active tab in Brave", on: computer))
    #expect(all.partial && all.items.count == InterfaceSummary.limit)
    let located = await AgentRuntime(computer: computer).run(try await plan("Locate Search on the page in Brave", on: computer))
    #expect(!located.partial && located.items == ["searchField · Search · enabled"])
    let request = try await plan("Type hello into the search box in Brave", on: computer)
    #expect(await AgentRuntime(computer: computer, approve: { _, _ in true }).run(request).status == .success)
    #expect(computer.enteredSearchText == "hello")
  }

  @Test func explicitPageScopeAndRoleDisambiguateLinksAndButtons() async throws {
    let controls = #"""
      {"role":"button","label":"Help","enabled":true,"expanded":false},
      {"role":"link","label":"Help","enabled":true,"url":"https://docs.test/help"}
      """#
    let computer = try browser(#"""
      ,"active":true,"afterPage":{"url":"https://example.test/","controls":[
        {"role":"button","label":"Help","enabled":true,"expanded":true}
      ]}
      """#, controls: controls, address: "https://example.test/")
    let native = try await plan("Click Help in Brave Browser", on: computer)
    #expect(native.command == .clickButton(computer.app, "Help"))
    #expect(await AgentRuntime(computer: computer).run(native).status == .unsupported)
    let ambiguous = try await plan("Click Help on the page in Brave", on: computer)
    #expect(await AgentRuntime(computer: computer).run(ambiguous).status == .ambiguousTarget)
    let matching = try await plan(#"Click "Help" button on the page in Brave"#, on: computer)
    #expect(matching.command == .web(computer.app, .click("Help", role: .button)))
    let result = await AgentRuntime(computer: computer, approve: { _, target in
      #expect(target.contains("https://example.test") && target.contains("button"))
      #expect(!target.contains("docs.test"))
      return true
    }).run(matching)
    #expect(result.status == .success)
    #expect(computer.actions == [.web(computer.app, .click("Help", role: .button))])
  }

  @Test func unchangedButtonDoesNotCountAsSuccessOrGetPressedTwice() async throws {
    let computer = try browser(#","active":true"#, controls: #"{"role":"button","label":"Explore","enabled":true}"#)
    let request = try await plan("Click Explore on the page in Brave", on: computer)
    let result = await AgentRuntime(computer: computer, approve: { _, _ in true }).run(request)
    #expect(result.status == .verificationFailed && result.partial)
    #expect(computer.actions == [.web(computer.app, .click("Explore"))])
  }

  @Test func disabledOrUnpressablePageControlsDoNotAskForPermission() async throws {
    for state in [#""enabled":false"#, #""enabled":true,"pressable":false"#] {
      let computer = try browser(controls: #"{"role":"button","label":"More",\#(state)}"#)
      let request = try await plan("Click More on the page in Brave", on: computer)
      #expect(await AgentRuntime(computer: computer).run(request).status == .unsupported)
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func linkMustReachApprovedHTTPSAddress() async throws {
    let address = "https://docs.test/help?q=1#how"
    for destination in [address, "https://docs.test/help?q=2#how", "https://other.test/", "https://docs.test/help"] {
      let computer = try browser(#","active":true,"afterPage":{"url":"\#(destination)","controls":[]}"#,
                                 controls: #"{"role":"link","label":"Help","enabled":true,"url":"\#(address)"}"#)
      let task = try await plan(#"Click "Help" link on the page in Brave Browser"#, on: computer)
      #expect(task.command == .web(computer.app, .click("Help", role: .link)))
      let result = await AgentRuntime(computer: computer, approve: { _, target in
        #expect(target.contains(address))
        return true
      }).run(task)
      #expect(result.status == (destination == address ? .success : .verificationFailed))
      #expect(computer.actions.count == 1)
      #expect(!result.message.contains(address))
    }
  }

  @Test func linkMustHaveADistinctPermittedDestination() async throws {
    for address in ["file:///tmp/test", "javascript:void(0)", "http://example.test/", "brave://settings/",
                    "https://user:pass@example.test/", "https://example.test:1111/", "https://example.test/"] {
      let computer = try browser(controls: #"{"role":"link","label":"Docs","enabled":true,"url":"\#(address)"}"#,
                                 address: "https://example.test")
      let task = try await plan("Click Docs link on the page in Brave", on: computer)
      #expect(await AgentRuntime(computer: computer).run(task).status == .unsupported)
      #expect(computer.actions.isEmpty)
    }
  }

  @Test func browserNavigationHasASeparateDestinationAndApproval() async throws {
    let url = try #require(URL(string: "https://example.test/books?q=Poland"))
    let computer = try browser(#","afterPage":{"url":"\#(url.absoluteString)","controls":[]}"#)
    let brave = try await plan("Open \(url) in Brave", on: computer)
    let bare = try await plan("Visit example.test/books?q=Poland in Brave Browser", on: computer)
    let safari = try await plan("Open \(url)", on: computer)
    #expect(brave.command == .openWebsite(url, browser: computer.app))
    #expect(bare.command == brave.command)
    #expect(safari.command == .openWebsite(url))
    #expect(await AgentRuntime(computer: computer, approve: { _, _ in false }).run(brave).status == .denied)
    #expect(computer.actions.isEmpty)
    let result = await AgentRuntime(computer: computer, approve: { preview, target in
      #expect(preview.contains(url.absoluteString))
      #expect(target.contains("com.brave.Browser"))
      return true
    }).run(brave)
    #expect(result.status == .success)
    #expect(computer.actions == [.navigate(url, browser: computer.app)])
  }

  @Test func aBareDomainCannotAuthorizeTypingOnAnotherHost() async throws {
    let computer = try browser(#","afterPage":{"url":"https://www.example.test/","controls":[\#(field)]}"#)
    let task = try await plan(#"Open example.test in Brave then type "demo" into the search box"#, on: computer)
    let result = await AgentRuntime(computer: computer, limits: .init(step: .milliseconds(50)),
                                    autoApprove: true).run(task)
    #expect(result.status == .verificationFailed)
    #expect(computer.actions.count == 1)
    #expect(computer.enteredSearchText == nil)
  }
}
