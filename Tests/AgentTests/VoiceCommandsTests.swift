import CoreGraphics
import Foundation
import Testing

import AgentKit

@MainActor struct VoiceCommandsTests {
  private func simulated(_ data: String) throws -> FixtureComputer {
    try FixtureComputer(data: Data(data.utf8))
  }

  @Test func spokenWindowPlacementIsApprovedAndVerified() async throws {
    let notes = try simulated(#"{"app":"Notes","active":true}"#)
    let request = try await Planner.plan("Move Notes to the right half of the screen.", dictated: true)
    var reviews = 0
    let result = await AgentRuntime(computer: notes, approve: { preview, target in
      reviews += 1
      #expect(preview.contains("right"))
      #expect(target.contains("Notes"))
      return true
    }).run(request)
    #expect(result.status == .success)
    #expect(reviews == 1)
    #expect(notes.actions.count == 1)
    let unchanged = try simulated(#"{"app":"Notes","active":true,"fault":"noEffect"}"#)
    let failure = await AgentRuntime(computer: unchanged, autoApprove: true).run(request)
    #expect(failure.status == .verificationFailed)
    #expect(unchanged.actions.count == 1)
  }

  @Test func sideBySideBindsBothWindowsBeforeMovingEither() async throws {
    let notes = try simulated(#"{"app":"Notes","active":true}"#)
    let edit = try simulated(#"{"app":"TextEdit"}"#)
    let workspace = try FixtureWorkspace([notes, edit])
    let plan = try await Planner.plan("Put Notes and Text Edit side by side.", dictated: true)
    let other = try await Planner.plan("Put Notes on the left and Text Edit on the right.", dictated: true)
    #expect(plan.command == other.command)
    let denied = await AgentRuntime(computer: workspace, approve: { _, _ in false }).run(plan)
    #expect(denied.status == .denied)
    let unavailable = try simulated(#"{"app":"TextEdit","dialog":true}"#)
    let invalid = try FixtureWorkspace([notes, unavailable])
    let stopped = await AgentRuntime(computer: invalid, autoApprove: true).run(plan)
    #expect(stopped.status == .unsupported)
    #expect(notes.actions.isEmpty)
    let result = await AgentRuntime(computer: workspace, autoApprove: true).run(plan)
    #expect(result.status == .success)
    #expect(notes.windowFrame == CGRect(x: 0, y: 24, width: 720, height: 840))
    #expect(edit.windowFrame == CGRect(x: 720, y: 24, width: 720, height: 840))
  }

  @Test func activeAppCanBeOmittedOnlyWhenSpeakingAndOnlyWhileItStaysActive() async throws {
    let notes = try simulated(#"{"app":"Notes","active":true}"#)
    let plan = try await Planner.plan("Put this window on the left.", dictated: true, foreground: notes.app)
    let result = await AgentRuntime(computer: notes, autoApprove: true).run(plan)
    #expect(result.status == .success)
    #expect(notes.windowFrame == CGRect(x: 0, y: 24, width: 720, height: 840))
    let changed = try simulated(#"{"app":"Notes","active":false}"#)
    let refused = await AgentRuntime(computer: changed, autoApprove: true).run(plan)
    #expect(refused.status == .staleElement)
    #expect(changed.actions.isEmpty)
    for task in ["Move Mystery to the left.", "Maximize this window."] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task, dictated: true) }
    }
  }

  @Test func unquotedVoiceControlsWorkWithOrWithoutAppNames() async throws {
    let click = #"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true,"controls":[{"role":"button","label":"New Chat","enabled":true}],"afterPress":[]}"#
    let source = #"""
    {"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true,"controls":[
      {"role":"searchField","enabled":true,"writable":true,"value":""},
      {"role":"textField","label":"Project","enabled":true,"value":"September"},
      {"role":"textField","label":"Title","enabled":true,"writable":true,"value":""},
      {"role":"toggle","label":"Word wrap","enabled":true,"selected":false},
      {"role":"row","label":"Drafts","enabled":true,"writable":true,"selected":false},
      {"role":"scrollBar","enabled":true,"writable":true,"position":0.1},
      {"role":"menuButton","label":"Layout","enabled":true,"value":"Default","options":[{"role":"menuButton","label":"Compact","enabled":true}]}]
    }
    """#
    let tasks: [(String, Route)] = [
      ("Scroll down", .scroll), ("Turn on word wrap", .toggle), ("Select Drafts row", .select),
      ("Select compact from layout", .select), ("Type budget into the title field", .typeText),
      ("Read the Project field", .readText), ("Click New Chat", .clickButton),
      ("Search for my project", .runSearch), ("Show the search box", .showSearch),
    ]
    for (task, expected) in tasks {
      for spoken in [task + ".", task + " in Cedar."] {
        let app = try simulated(expected == .clickButton ? click : source)
        let plan = try await Planner.plan(spoken, dictated: true, foreground: app.app, additionalApps: [app.app])
        #expect(plan.command.route == expected, "\(spoken)")
        let result = await AgentRuntime(computer: app, autoApprove: true).run(plan)
        #expect(result.status == .success, "\(spoken) — \(result.message)")
        if expected == .readText { #expect(result.items == ["September"]) }
        if expected == .runSearch { #expect(app.enteredSearchText == "my project") }
      }
    }
  }

  @Test func spokenHelpGivesUsableExamplesAndOnlySuggestsSafeUniqueControls() async throws {
    let source = #"""
    {"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true,"controls":[
      {"role":"button","label":"New Chat","enabled":true},
      {"role":"button","label":"Send","enabled":true},
      {"role":"button","label":"Delete","enabled":true},
      {"role":"button","label":"Open then click Buy","enabled":true},
      {"role":"button","label":"Archives","enabled":false},
      {"role":"secureTextField","label":"Pin","enabled":true},
      {"role":"button","label":"More","enabled":true},
      {"role":"button","label":"More","enabled":true}
    ],"afterPress":[]}
    """#
    let computer = try simulated(source)
    func speak(_ text: String) async throws -> Outcome {
      let plan = try await Planner.plan(text, dictated: true, foreground: computer.app, additionalApps: [computer.app])
      return await AgentRuntime(computer: computer, autoApprove: true).run(plan)
    }
    let general = try await speak("What can I say?")
    #expect(general.status == .success)
    #expect(general.items.count >= 5)
    let list = try await speak("What apps can I open?")
    #expect(list.items.contains("Cedar"))
    let current = try await speak("Which app am I using?")
    #expect(current.message.contains("Cedar"))
    let scoped = try await speak("What can you do in Cedar?")
    #expect(scoped.items.contains("Click New Chat in Cedar"))
    let buttons = try await speak("What can I click here?")
    #expect(buttons.items == ["New Chat"])
    #expect(computer.actions.isEmpty)
    let click = try await speak("Click " + (try #require(buttons.items.first)))
    #expect(click.status == .success)
  }

  @Test func spokenRequestsRespectExplicitTargetsAndDictatedText() async throws {
    let source = try simulated(#"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true}"#)
    let app = source.app
    let requests: [(String, Command)] = [
      ("Please open Notes for me.", .open(.notes)),
      ("Can you open Calculator and Text Edit?", .workflow([.open(.calculator), .open(.textEdit)])),
      ("Could you please put this window on the left?", .arrangeWindow(app, .left)),
      ("Search Notes for project updates.", .native(.notes, .search("project updates", mode: .run))),
      ("Find project updates.", .native(app, .search("project updates", mode: .run))),
      ("Type project updates in the search box.", .native(app, .search("project updates"))),
      ("Put May in the title field.", .native(app, .fill("May", named: "title"))),
      ("Make a new note called errands with the text pick up milk.", .createNote(title: "errands", body: "pick up milk")),
      ("Create a note titled weekend plans with buy apples and oranges.", .createNote(title: "weekend plans", body: "buy apples and oranges")),
      ("Open Notes and create a note titled Memo with text Invite Leah for me.", .createNote(title: "Memo", body: "Invite Leah for me")),
    ]
    for (speech, expected) in requests {
      let plan = try? await Planner.plan(speech, dictated: true, foreground: app, additionalApps: [app])
      #expect(plan?.command == expected, "\(speech) got \(String(describing: plan?.command))")
    }
    for speech in ["Search Missing for secret.", "Search for a memo in Missing.", "Click OK in Missing.",
      "Click send.", "Don't open Notes.", "Open Notes and then delete all my notes.",
      "Make a note called secret with hello and email it.", "Search for project and send it.",
      "Open Notes and search for data then delete it.", "What can I do in Missing?"] {
      let plan = try? await Planner.plan(speech, dictated: true, foreground: app, additionalApps: [app])
      #expect(plan == nil, "\(speech) \(String(describing: plan?.command))")
    }
  }

  @Test func spokenFinderRequestsVerifyTheFolderAndOnlyPassOnMatchingNames() async throws {
    let source = #"{"app":"Finder","active":true,"folder":"Demo","items":["Brief.PDF","Budget.txt","Read me.pdf","Photo.jpg","no.pdf.txt"]}"#
    let computer = try simulated(source)
    let docs = try await Planner.plan("Show my Documents folder in Finder.", dictated: true)
    var approved = false
    let result = await AgentRuntime(computer: computer, approve: { request, _ in
      approved = request.contains("Documents")
      return approved
    }).run(docs)
    #expect(approved)
    #expect(result.status == .success)
    #expect(result.message.contains("Documents"))
    #expect(result.items.isEmpty)
    #expect(try computer.currentFolder().name == "Documents")
    #expect(try computer.currentFolder().items.isEmpty)
    let ignored = try simulated(#"{"app":"Finder","fault":"noEffect","folder":"Demo","items":["Wrong.txt"]}"#)
    let downloads = try await Planner.plan("Open Downloads.", dictated: true)
    let failed = await AgentRuntime(computer: ignored, autoApprove: true).run(downloads)
    #expect(failed.status == .verificationFailed)
    let finder = try simulated(source)
    let names = try await Planner.plan("List the files in the current folder.", dictated: true, foreground: finder.app)
    let full = await AgentRuntime(computer: finder).run(names)
    #expect(full.items.count == 5)
    let textEdit = try simulated(#"{"app":"TextEdit","menus":[["File","New"]]}"#)
    let pair = try FixtureWorkspace([finder, textEdit])
    let workflow = try await Planner.plan("Show me the PDF files in Finder then put the results in Text Edit.", dictated: true)
    let copied = await AgentRuntime(computer: pair, autoApprove: true).run(workflow)
    #expect(copied.status == .success)
    #expect(textEdit.documents == ["Brief.PDF\nRead me.pdf"])
    let partial = try simulated(#"{"app":"Finder","active":true,"folder":"Demo","items":["Private.pdf"],"truncated":true}"#)
    let otherEdit = try simulated(#"{"app":"TextEdit","menus":[["File","New"]]}"#)
    let incomplete = try FixtureWorkspace([partial, otherEdit])
    let stopped = await AgentRuntime(computer: incomplete, autoApprove: true).run(workflow)
    #expect(stopped.status != .success)
    #expect(incomplete.actions.isEmpty)
    let audio = try await Planner.plan("Show all the audio files in Documents", dictated: true)
    #expect(audio.command == .workflow([.openFolder(.documents), .filterFolder(.audio)]))
    for task in ["Open /tmp/cache", "Show my unknown folder in Finder", "Show all the audio files in Documents/Private"] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task, dictated: true) }
    }
  }

  @Test func spokenWebSearchHasAnExplicitProviderAndPreservesTheLiteralQuery() async throws {
    let safari = try simulated(#"{"app":"Safari"}"#)
    let request = try await Planner.plan("Search the web for C++ & café #1.", dictated: true, foreground: .notes)
    let url = try #require(URL(string: "https://search.brave.com/search?q=C%2B%2B%20%26%20caf%C3%A9%20%231"))
    #expect(request.command == .openWebsite(url))
    #expect(request.command.preview.contains("Brave Search"))
    #expect(request.command.preview.contains("C++ & café #1"))
    #expect(request.command.needsApproval)
    let denied = await AgentRuntime(computer: safari, approve: { _, _ in false }).run(request)
    #expect(denied.status == .denied)
    #expect(safari.actions.isEmpty)
    let allowed = await AgentRuntime(computer: safari, autoApprove: true).run(request)
    #expect(allowed.status == .success)
    #expect(safari.actions == [.navigate(url)])
    let google = try await Planner.plan("Google sourdough recipes.", dictated: true)
    #expect(google.command == .openWebsite(URL(string: "https://www.google.com/search?q=sourdough%20recipes")!))
    let apple = try await Planner.plan("Go to apple dot com in Safari.", dictated: true)
    #expect(apple.command == .openWebsite(URL(string: "https://apple.com")!))
    let brave = try simulated(#"{"app":"Brave Browser","bundleIdentifier":"com.brave.Browser","active":true,"afterPage":{"url":"https://search.brave.com/search?q=train%20tickets","controls":[]}}"#)
    let search = try await Planner.plan("Search Brave for train tickets.", dictated: true, foreground: brave.app, additionalApps: [brave.app])
    let actual = await AgentRuntime(computer: brave, autoApprove: true).run(search)
    #expect(actual.status == .success)
    #expect(brave.actions == [.navigate(URL(string: "https://search.brave.com/search?q=train%20tickets")!, browser: brave.app)])
    for input in ["Search the web for my trip without pressing enter.", "Google nothing, don't submit.", "Search Missing for travel.",
                  "Go to apple dot com and Safari.", "Go to user@apple.com in Safari.", "Go to fake dot invalid dot."] {
      let got = try? await Planner.plan(input, dictated: true, foreground: .notes)
      #expect(got == nil, "\(input) \(String(describing: got?.command))")
    }
  }

  @Test func spokenAppNamesSupportSystemAppsAndSpacesButNeverGuessACollision() async throws {
    for name in ["Clock", "Maps", "Weather", "Music", "Photos", "Freeform", "Messages", "Books", "Podcasts"] {
      let plan = try? await Planner.plan("Open \(name).", dictated: true)
      #expect(plan?.command.preview == "Open or activate \(name).")
    }
    let chat = try simulated(#"{"app":"ChatGPT","bundleIdentifier":"test.example.chat"}"#)
    let splitName = try await Planner.plan("Open Chat GPT.", dictated: true, additionalApps: [chat.app])
    #expect(splitName.command == .open(chat.app))
    #expect(splitName.command.needsApproval)
    let other = try simulated(#"{"app":"Chat GPT","bundleIdentifier":"test.example.other"}"#)
    await #expect(throws: AgentError.self) {
      try await Planner.plan("Open Chat GPT.", dictated: true, additionalApps: [chat.app, other.app])
    }
    for text in ["Open terminal", "Open shortcuts", "Open My s t ery", "Open com . apple . Notes"] {
      await #expect(throws: AgentError.self) { try await Planner.plan(text, dictated: true) }
    }
  }

  @Test func spokenControlsUnderstandNaturalPhrasingAndFrontOrBackAppNames() async throws {
    let source = try simulated(#"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true}"#)
    let app = source.app
    let requests: [(String, Command)] = [
      ("Enable word wrap", .native(app, .toggle("word wrap", on: true))),
      ("Make sure word wrap is on", .native(app, .toggle("word wrap", on: true))),
      ("What does the Project field say", .native(app, .read("Project"))),
      ("Fill the title field with New Release", .native(app, .fill("New Release", named: "title"))),
      ("Set the layout dropdown to Compact", .native(app, .choose("Compact", from: "layout"))),
      ("Tap the Play button", .clickButton(app, "Play")),
      ("Click on Play", .clickButton(app, "Play")),
      ("Scroll down a little", .native(app, .scroll(.down))),
      ("Which menus are available", .listMenus(app, section: nil)),
      ("List the File menu", .listMenus(app, section: "File")),
      ("Show the search field", .native(app, .showSearch())),
      ("Fill the search field with My Plan", .native(app, .search("My Plan"))),
      ("Look for quarterly report", .native(app, .search("quarterly report", mode: .run))),
    ]
    for (speech, expected) in requests {
      for (request, sourceApp) in [(speech, app), ("In Cedar, " + speech, .notes), (speech + " in Cedar", .notes)] {
        let plan = try? await Planner.plan(request + ".", dictated: true, foreground: sourceApp, additionalApps: [app])
        #expect(plan?.command == expected, "\(request) got \(String(describing: plan?.command))")
      }
    }
    let extra: [(String, Command)] = [
      ("Open Cedar and click Play.", .clickButton(app, "Play", openIfNeeded: true)),
      ("Find notes about the product launch.", .native(.notes, .search("the product launch", mode: .run))),
      ("Find coffee in Notes.", .native(.notes, .search("coffee", mode: .run))),
      ("Move this to the top right corner.", .arrangeWindow(app, .topRight)),
      ("Make this window fill the screen.", .arrangeWindow(app, .maximize)),
    ]
    for (speech, expected) in extra {
      let plan = try? await Planner.plan(speech, dictated: true, foreground: app, additionalApps: [app])
      #expect(plan?.command == expected, "\(speech) got \(String(describing: plan?.command))")
    }
    for speech in ["In Other, turn on word wrap", "Switch to Notes in Missing", "Click on Send",
                   "Fill in the search field in Missing with X", "Check if Play is on", "Should I click Play?",
                   "How do I enable word wrap?", "Enable word wrap in an unknown app", "Look for my text in Missing"] {
      let plan = try? await Planner.plan(speech, dictated: true, foreground: app, additionalApps: [app])
      #expect(plan == nil, "\(speech) \(String(describing: plan?.command))")
    }
  }

  @Test func spokenSelectionResolvesOneRowOrOptionAndRefusesMixedMatches() async throws {
    let source = #"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true,"controls":[{"role":"row","label":"Drafts","enabled":true,"selected":false,"writable":true}]}"#
    let computer = try simulated(source)
    let request = try await Planner.plan("Select drafts.", dictated: true, foreground: computer.app, additionalApps: [computer.app])
    let selected = await AgentRuntime(computer: computer, autoApprove: true).run(request)
    #expect(selected.status == .success)
    #expect(computer.controlActions == [.select])
    let mixed = try simulated(source.replacingOccurrences(of: "]}", with:
      #",{"role":"radioButton","label":"Drafts","enabled":true,"selected":false}]}"#))
    let ambiguous = await AgentRuntime(computer: mixed, autoApprove: true).run(request)
    #expect(ambiguous.status == .ambiguousTarget)
    #expect(mixed.controlActions.isEmpty)
    let specific = try await Planner.plan("Select the drafts row.", dictated: true, foreground: mixed.app, additionalApps: [mixed.app])
    let exact = await AgentRuntime(computer: mixed, autoApprove: true).run(specific)
    #expect(exact.status == .success)
  }

  @Test func naturalFollowUpsAreReadOnlyAndUseTheRightScope() async throws {
    let app = try simulated(#"{"app":"Finder","active":true,"folder":"Launch","items":["one.pdf","two.mp4"],"controls":[{"role":"button","label":"Back","enabled":true}]}"#)
    for (request, contains) in [("Could you show me a list of voice commands?", "What can I click"),
                               ("What buttons can I press?", "Back"),
                               ("What folder am I in?", "Launch"),
                               ("How many files are in this folder?", "2")] {
      let plan = try await Planner.plan(request, dictated: true, foreground: app.app)
      let result = await AgentRuntime(computer: app).run(plan)
      #expect(result.status == .success)
      #expect(([result.message] + result.items).joined(separator: " ").contains(contains))
      #expect(!result.items.contains("one.pdf"))
      #expect(app.actions.isEmpty)
    }
    let note = try await Planner.plan("Search these notes for marketing ideas.", dictated: true, foreground: .notes)
    #expect(note.command == .native(.notes, .search("marketing ideas", mode: .run)))
    let menu = try await Planner.plan("Set the layout drop down to compact.", dictated: true, foreground: .notes)
    #expect(menu.command == .native(.notes, .choose("compact", from: "layout")))
  }

  @Test func spokenTranscriptLookupRequiresARealQueryAndStaysLocal() async throws {
    let source = try simulated(#"{"app":"Notes","active":true,"fault":"permissionDenied"}"#)
    let request = try await Planner.plan("When did we mention launch dates yesterday?", dictated: true, foreground: .notes)
    let other = try await Planner.plan("Search yesterday’s transcripts for launch dates.", dictated: true)
    #expect(request.command == other.command)
    #expect(request.command.needsApproval)
    var calls = 0
    let lookup: AgentRuntime.TranscriptLookup = { query in
      calls += 1
      #expect(query.request == .mentions("launch dates"))
      #expect(query.period == .yesterday)
      return (["Sprint · 00:20 Speaker: Launch dates are confirmed."], false)
    }
    let declined = await AgentRuntime(computer: source, transcriptLookup: lookup, approve: { _, _ in false }).run(request)
    #expect(declined.status == .denied)
    #expect(calls == 0)
    let result = await AgentRuntime(computer: source, transcriptLookup: lookup, approve: { prompt, target in
      #expect(prompt.contains("launch dates") && target.contains("Kbdcmd"))
      return true
    }).run(request)
    #expect(result.items.first?.contains("00:20") == true)
    #expect(calls == 1)
    #expect(source.actions.isEmpty)
    for task in ["Search transcripts for pin.", "Search my transcripts for the password.",
                 "Search my transcripts for budget then put the results in TextEdit.",
                 "When did we discuss travel and send it to Mark?"] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task, dictated: true, foreground: .notes) }
    }
  }

  @Test func spokenButtonNumbersPointToReviewedLabelsAndNeverToTreeIndexes() async throws {
    let source = try simulated(#"""
      {"app":"Library","bundleIdentifier":"test.example.library","active":true,
       "controls":[{"role":"button","label":"Previous","enabled":true},
                   {"role":"button","label":"Play","enabled":true},
                   {"role":"button","label":"Send","enabled":true},
                   {"role":"button","label":"Some item","enabled":true},
                   {"role":"button","label":"Some item","enabled":true},
                   {"role":"button","label":"Disabled","enabled":false}],
       "afterPress":[{"role":"button","label":"Pause","enabled":true}]}
      """#)
    let guide = try await Planner.plan("Show numbers.", dictated: true, foreground: source.app)
    let result = await AgentRuntime(computer: source).run(guide)
    #expect(result.items == ["Previous", "Play"])
    #expect(source.actions.isEmpty)
    let plan = try await Planner.plan("Click number two.", dictated: true, foreground: source.app,
                                      numberedButtons: result.items)
    #expect(plan.command == .clickButton(source.app, "Play"))
    let denied = await AgentRuntime(computer: source, approve: { preview, _ in
      #expect(preview.contains("Play"))
      return false
    }).run(plan)
    #expect(denied.status == .denied)
    #expect(source.actions.isEmpty)
    for choices in [[], ["Play"], ["Play", "Send"], ["Play", "Open Notes and click Play"], ["Play", "Play"]] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan("Click 2.", dictated: true, foreground: source.app, numberedButtons: choices)
      }
    }
    let approved = await AgentRuntime(computer: source, autoApprove: true).run(plan)
    #expect(approved.status == .success)
    #expect(source.actions == [.pressButton(source.app, "Play")])
    let gone = await AgentRuntime(computer: source, autoApprove: true).run(plan)
    #expect(gone.status != .success)
    #expect(source.actions.count == 1)
  }

  @Test func buttonDiscoveryChecksBeyondTheShortReadoutAndSkipsUnpressableButtons() async throws {
    let noise = Array(repeating: #"{"role":"textField","value":"Hidden"}"#, count: 40).joined(separator: ",")
    let computer = try simulated(#"""
      {"app":"Notes","active":true,"controls":[
        {"role":"button","label":"Duplicate","enabled":true},\#(noise),
        {"role":"button","label":"Duplicate","enabled":true},
        {"role":"button","label":"Unavailable","enabled":true,"pressable":false},
        {"role":"button","label":"Format","enabled":true}]}
      """#)
    #expect(try computer.inspect(.notes, matching: nil).truncated)
    let goal = try await Planner.plan("Show numbers", dictated: true, foreground: .notes)
    let result = await AgentRuntime(computer: computer).run(goal)
    #expect(result.items == ["Format"])
    #expect(computer.actions.isEmpty)
  }

  @Test func spokenWorkspaceLaunchesBothNamedAppsBeforeSplittingTheirWindows() async throws {
    for speech in ["Open Notes and Text Edit side by side.", "Open Notes and TextEdit, then put them side by side."] {
      let left = try simulated(#"{"app":"Notes","running":false}"#)
      let right = try simulated(#"{"app":"TextEdit","running":false}"#)
      let workspace = try FixtureWorkspace([left, right])
      let goal = try await Planner.plan(speech, dictated: true)
      #expect(goal.command == .workflow([.open(.notes), .open(.textEdit), .sideBySide(left: .notes, right: .textEdit)]))
      let result = await AgentRuntime(computer: workspace, autoApprove: true).run(goal)
      #expect(result.status == .success)
      #expect(left.windowFrame.maxX == right.windowFrame.minX)
    }
    for speech in ["Open Notes and put them side by side.", "Open Notes and Notes side by side.",
                   "Open Notes and Unknown App side by side.", "Open Notes and TextEdit and Finder then put them side by side."] {
      await #expect(throws: AgentError.self) { try await Planner.plan(speech, dictated: true) }
    }
  }

  @Test func spokenSearchKeepsAmbiguousAppNamesOutOfTheQuery() async throws {
    let app = try simulated(#"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true}"#).app
    for heard in ["Find coffee and notes.", "Search for a meeting and Cedar.", "Look for tomorrow and Calendar."] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(heard, dictated: true, foreground: .notes, additionalApps: [app])
      }
    }
    for (heard, value) in [("Find milk and eggs.", "milk and eggs"), ("Search Notes for coffee and notes.", "coffee and notes")] {
      let plan = try await Planner.plan(heard, dictated: true, foreground: .notes)
      #expect(plan.command == .native(.notes, .search(value, mode: .run)))
    }
  }

  @Test func spokenWebSearchKeepsTheDestinationSeparateFromTheQuery() async throws {
    let app = try simulated(#"{"app":"Brave Browser","bundleIdentifier":"com.brave.Browser","active":true}"#).app
    let query = URL(string: "https://search.brave.com/search?q=trains%20to%20London")!
    for (heard, browser) in [("Search the web for trains to London in Safari", AgentApp.safari),
                            ("Search the web for trains to London in Brave", app),
                            ("Search for trains to London on the web", .safari)] {
      let plan = try await Planner.plan(heard, dictated: true, foreground: .notes, additionalApps: [app])
      #expect(plan.command == .openWebsite(query, browser: browser))
    }
    let quoted = try await Planner.plan("Search the web for “tips in Safari”.", dictated: true)
    #expect(quoted.command == .openWebsite(URL(string: "https://search.brave.com/search?q=tips%20in%20Safari")!))
    for request in ["Google my password is sunshine.", "Search the web for my private key.", "Search the web for tips in Brave."] {
      await #expect(throws: AgentError.self) {
        try await Planner.plan(request, dictated: true, foreground: .notes)
      }
    }
  }

  @Test func spokenDiscoveryOnlyOffersUsableSingleActions() async throws {
    let source = try simulated(#"""
      {"app":"Studio","bundleIdentifier":"test.example.studio","active":true,
       "controls":[{"role":"button","label":"Next","enabled":true},
                   {"role":"button","label":"Send","enabled":true},
                   {"role":"button","label":"Play","enabled":true}]}
      """#)
    let other = try simulated(#"{"app":"Cedar then open Notes","bundleIdentifier":"test.example.other"}"#)
    let workspace = try FixtureWorkspace([source, other])
    let apps = [source.app, other.app]
    let guide = try await Planner.plan("What apps can I open?", dictated: true, additionalApps: apps)
    let inventory = await AgentRuntime(computer: workspace).run(guide)
    #expect(inventory.items == ["Studio"])
    for question in ["Show numbers", "What buttons can I click?", "Show me the buttons"] {
      let request = try await Planner.plan(question, dictated: true, foreground: source.app, additionalApps: apps)
      let buttons = await AgentRuntime(computer: workspace).run(request)
      #expect(buttons.items == ["Next", "Play"])
      let chosen = try await Planner.plan("Tap the first button", dictated: true, foreground: source.app, numberedButtons: buttons.items)
      #expect(chosen.command == .clickButton(source.app, "Next"))
    }
    #expect(source.actions.isEmpty && other.actions.isEmpty)
  }

  @Test func questionsAboutTheCurrentFolderKeepTheScopeAndFileFilter() async throws {
    for (phrase, expected) in [
      ("What files are in the current Finder folder?", Command.listFolder),
      ("Could you tell me what's in the folder I have open in Finder?", .listFolder),
      ("What’s inside the open folder in Finder?", .listFolder),
      ("Show me the PDFs in the folder I have open in Finder.", .filterFolder(.pdf))
    ] {
      for spoken in [false, true] {
        let plan = try? await Planner.plan(phrase, dictated: spoken, foreground: .notes)
        #expect(plan?.command == expected, "\(phrase)")
      }
    }
    for task in ["What files are in the client's folder in Finder?", "What's in the Downloads folder in Finder?",
                 "What recently opened items are in the Finder folder?"] {
      await #expect(throws: AgentError.self) { try await Planner.plan(task, dictated: true, foreground: .finder) }
    }
  }

  @Test func spokenSelectionChangesAlwaysReviewTheExactReplacementAndVerifyTheResult() async throws {
    let source = #"{"app":"TextEdit","active":true,"controls":[{"role":"editor","focused":true,"writable":true,"enabled":true,"selection":"Cześć World"}]}"#
    for (speech, replacement) in [
      ("Make the selection uppercase.", "CZEŚĆ WORLD"),
      ("Lowercase the selected text", "cześć world"),
      ("Replace the selection with the green team.", "the green team"),
      ("Replace the selection with Ready?", "Ready?"),
      ("Replace the selection with Great!", "Great!"),
      ("Replace the selection with “Agreed.”", "Agreed.")
    ] {
      let editor = try simulated(source)
      let plan = try await Planner.plan(speech, dictated: true, foreground: editor.app)
      #expect(plan.command.preview.contains("TextEdit"))
      var requests = 0
      let denied = await AgentRuntime(computer: editor, autoApprove: true, approve: { preview, target in
        requests += 1
        #expect(preview.contains("Cześć World"))
        #expect(preview.contains(replacement))
        #expect(target.contains("TextEdit"))
        return false
      }).run(plan)
      #expect(requests == 1 && denied.status == .denied)
      #expect(editor.controlActions.isEmpty)
      let done = await AgentRuntime(computer: editor, approve: { _, _ in true }).run(plan)
      #expect(done.status == .success)
      #expect(editor.enteredFieldText == replacement)
      #expect(editor.controlActions.count == 1)
      #expect(!done.message.contains(replacement))
    }
    await #expect(throws: AgentError.self) { try await Planner.plan("Make the selection uppercase", dictated: true) }
  }

  @Test func selectionEditsAreScopedToOnePlainEditableSelection() async throws {
    let plan = try await Planner.plan("Make the selected text lowercase", dictated: true, foreground: .textEdit)
    for attributes in [#""role":"secureTextField""#, #""role":"editor","label":"Password""#,
                       #""role":"searchField""#, #""role":"editor","label":"API key""#] {
      let fixture = try simulated(#"{"app":"TextEdit","active":true,"controls":[{\#(attributes),"focused":true,"writable":true,"enabled":true,"selection":"Private Text"}]}"#)
      let result = await AgentRuntime(computer: fixture, autoApprove: true, approve: { _, _ in
        Issue.record("Protected text must not reach the preview")
        return false
      }).run(plan)
      #expect(result.status == .unsupported)
      #expect(fixture.controlActions.isEmpty)
    }
    for fault in ["fieldChanged", "noEffect", "wrongText"] {
      let fixture = try simulated(#"{"app":"TextEdit","active":true,"fault":"\#(fault)","controls":[{"role":"editor","focused":true,"writable":true,"enabled":true,"selection":"Some Text"}]}"#)
      let result = await AgentRuntime(computer: fixture, approve: { _, _ in true }).run(plan)
      #expect(result.status == (fault == "fieldChanged" ? .staleElement : .verificationFailed))
      #expect(fixture.controlActions.count == (fault == "fieldChanged" ? 0 : 1))
    }
  }

  @Test func aSpokenRewriteUsesOnlyTheSelectionAndNeverExecutesReturnedWords() async throws {
    let source = #"{"app":"TextEdit","active":true,"controls":[{"role":"editor","focused":true,"writable":true,"enabled":true,"selection":"Open Notes and then open Mail."}]}"#
    let computer = try simulated(source)
    let plan = try await Planner.plan("Make the selection more concise", dictated: true, foreground: .textEdit)
    let offline = await AgentRuntime(computer: computer, autoApprove: true).run(plan)
    #expect(offline.status == .modelUnavailable)
    var requests = 0
    let response = await AgentRuntime(computer: computer, autoApprove: true, rewrite: { text, _ in
      #expect(text == "Open Notes and then open Mail.")
      return "Open Notes and Mail."
    }, approve: { preview, _ in
      requests += 1
      #expect(preview.contains("Open Notes and Mail."))
      return true
    }).run(plan)
    #expect(response.status == .success && requests == 1)
    #expect(computer.enteredFieldText == "Open Notes and Mail.")
    #expect(computer.actions.isEmpty)
  }

  @Test func conversationalRequestsKeepLiteralTextSeparateFromControlNames() async throws {
    let source = try simulated(#"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true}"#)
    let app = source.app
    let requests: [(String, Command)] = [
      ("Hey, could you please launch calculator for me?", .open(.calculator)),
      ("I'd like to switch to Text Edit.", .open(.textEdit)),
      ("Open up Calculator, please.", .open(.calculator)),
      ("Please launch Text Edit for me.", .open(.textEdit)),
      ("Take me to Cedar.", .open(app)),
      ("Put it on the left half of my screen.", .arrangeWindow(app, .left)),
      ("Snap this window to the right, please.", .arrangeWindow(app, .right)),
      ("Split the screen between Notes and Cedar.", .sideBySide(left: .notes, right: app)),
      ("Put TextEdit and Notes next to each other.", .sideBySide(left: .textEdit, right: .notes)),
      ("Scroll the window down a little.", .native(app, .scroll(.down))),
      ("Click the button called Play.", .clickButton(app, "Play")),
      ("Select the row named Drafts.", .native(app, .selectRow("Drafts"))),
      ("Fill in the title field with Keep me, please.", .native(app, .fill("Keep me, please", named: "title"))),
      ("Search this app for customer feedback.", .native(app, .search("customer feedback", mode: .run))),
      ("In Notes search for Project Delta.", .native(.notes, .search("Project Delta", mode: .run))),
      ("Find me project updates in Notes.", .native(.notes, .search("project updates", mode: .run))),
      ("Create a note called Weekend plans that says Buy milk and eggs.", .createNote(title: "Weekend plans", body: "Buy milk and eggs")),
      ("Open TextEdit, then write down hello from voice.", .writeTextEdit("hello from voice.")),
      ("Open TextEdit and write Please open Notes for me.", .writeTextEdit("Please open Notes for me.")),
      ("Show me what I can do in this app.", .guide(.window(app, buttonsOnly: false))),
      ("Which buttons are available here?", .guide(.numbered(app))),
    ]
    for (speech, expected) in requests {
      let plan = try? await Planner.plan(speech, dictated: true, foreground: app, additionalApps: [app])
      #expect(plan?.command == expected, "\(speech) => \(String(describing: plan?.command))")
    }
  }

  @Test func spokenRequestsCanNameTheTypeOfResourceOrControlNaturally() async throws {
    let brave = try simulated(#"{"app":"Brave Browser", "bundleIdentifier":"com.brave.Browser", "active":true}"#).app
    let requests: [(String, Command)] = [
      ("Type local restaurants in the search bar.", .web(brave, .typeSearch("local restaurants"))),
      ("Click the link called Documentation on this page.", .web(brave, .click("Documentation", role: .link))),
      ("What are the buttons on this page?", .guide(.page(brave))),
      ("Describe the page I'm looking at.", .inspectPage(brave)),
      ("Look up Swift examples on the web.", .openWebsite(URL(string: "https://search.brave.com/search?q=Swift%20examples")!)),
      ("Open the website apple dot com using Safari.", .openWebsite(URL(string: "https://apple.com")!)),
      ("Open the Downloads folder and show me the PDFs.", .workflow([.openFolder(.downloads), .filterFolder(.pdf)])),
    ]
    for (speech, expected) in requests {
      let plan = try? await Planner.plan(speech, dictated: true, foreground: brave, additionalApps: [brave])
      #expect(plan?.command == expected, "\(speech) => \(String(describing: plan?.command))")
    }
    let pdfs = try await Planner.plan("What PDFs do I have here?", dictated: true, foreground: .finder)
    #expect(pdfs.command == .filterFolder(.pdf))
    let sidebar = try await Planner.plan("Hide the sidebar for me.", dictated: true, foreground: .finder)
    #expect(sidebar.command == .setSidebar(false))
    for (speech, expected) in [("What did we say about shipping yesterday?", "Search yesterday’s transcripts for shipping"),
                               ("Look for the release date in my transcripts.", "Search my transcripts for the release date")] {
      let reference = try await Planner.plan(expected, dictated: true)
      let actual = try? await Planner.plan(speech, dictated: true, foreground: .notes)
      #expect(actual?.command == reference.command)
    }
  }

  @Test func spokenSwitchQuestionsReadTheCurrentStateAndOnlySuggestAChange() async throws {
    for active in [true, false] {
      let app = try simulated(#"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true,"controls":[{"role":"toggle","label":"Word wrap","enabled":true,"selected":\#(active)}]}"#)
      for speech in ["Is word wrap on?", "Is the Word wrap switch enabled in Cedar?"] {
        let request = try await Planner.plan(speech, dictated: true, foreground: app.app, additionalApps: [app.app])
        let result = await AgentRuntime(computer: app, autoApprove: true).run(request)
        #expect(result.status == .success)
        #expect(result.message.contains(active ? "is on" : "is off"))
      }
      let request = try await Planner.plan("What can I do here?", dictated: true, foreground: app.app)
      let guide = await AgentRuntime(computer: app).run(request)
      #expect(guide.items.contains("Turn \(active ? "off" : "on") Word wrap in Cedar"))
      #expect(app.controlActions.isEmpty && app.actions.isEmpty)
    }
  }

  @Test func aSpokenBraveSearchThatExplicitlyForbidsSubmissionOnlyFillsTheBox() async throws {
    for speech in ["Search Brave for pizza but don’t press Enter.",
                   "Open Brave Search and fill it search box with pizza."] {
      let computer = try simulated(#"""
        {"app":"Brave Browser","bundleIdentifier":"com.brave.Browser","active":true,
         "afterPage":{"url":"https://search.brave.com/","controls":[{"role":"searchField","label":"Search","enabled":true,"writable":true,"value":""}]}}
        """#)
      let plan = try await Planner.plan(speech, dictated: true, foreground: .notes, additionalApps: [computer.app])
      let result = await AgentRuntime(computer: computer, autoApprove: true).run(plan)
      #expect(result.status == .success)
      #expect(computer.enteredSearchText == "pizza")
      #expect(computer.actions == [.navigate(URL(string: "https://search.brave.com/")!, browser: computer.app),
                                   .web(computer.app, .typeSearch("pizza"))])
    }
  }

  @Test func aSpokenNoSubmitInstructionNeverBecomesQueryText() async throws {
    let fill: Command = .native(.notes, .search("coffee", mode: .fillOnly))
    for request in [
      "Search Notes for coffee and don't hit enter.",
      "Search for coffee, but don't submit the search.",
      "Look up coffee in Notes, and do not press the return key.",
      "Search Notes for coffee without actually submitting it.",
      "Search this app for coffee and leave it unsubmitted.",
      "Type coffee in the search bar and don't press enter.",
      "Search Notes for coffee, no enter please.",
      "Search Notes for coffee. Don't submit it yet.",
      "Search Notes for coffee, but just fill the box.",
      "Search Notes for coffee, just type it in.",
      "Find coffee in Notes, without running the search.",
      "Search Notes for coffee, but leave it in the field.",
      "Search Notes for coffee and wait.",
      "Search Notes for coffee but only type the query."
    ] {
      let plan = try? await Planner.plan(request, dictated: true, foreground: .notes)
      #expect(plan?.command == fill, "\(request) got \(String(describing: plan?.command))")
    }
    for request in [
      "Search Notes for coffee but don’t actually do a search.",
      "Search Notes for coffee and don't submit until I say so.",
      "Search for coffee without submitting and then search.",
      "Search the web for coffee but no pressing enter.",
      "Search Notes for coffee but leave it there.",
      "Search Notes for coffee but stop before you go any further.",
      "Search Notes for coffee and wait for my permission.",
      "Search Notes for coffee. Please skip the final step.",
      "Search the web for coffee, except don't actually send anything.",
      "Search Notes for coffee but wait for me to confirm.",
      "Search Notes for coffee but only if it is empty."
    ] {
      await #expect(throws: AgentError.self, "\(request)") {
        try await Planner.plan(request, dictated: true, foreground: .notes)
      }
    }
    let quoted = try await Planner.plan(#"Search Notes for "coffee and don't hit enter""#, dictated: true, foreground: .notes)
    #expect(quoted.command == .native(.notes, .search("coffee and don't hit enter", mode: .run)))
  }

  @Test func spokenDiscoveryAndWritingDoNotDependOnOneExactPhrase() async throws {
    let prompts: [(String, Command)] = [
      ("Can you show me what commands are available?", .guide(.examples)),
      ("What's possible here?", .guide(.window(.notes, buttonsOnly: false))),
      ("Show me the buttons I can click.", .guide(.numbered(.notes))),
      ("Which commands work in this app?", .guide(.window(.notes, buttonsOnly: false))),
      ("What can I do with TextEdit?", .guide(.window(.textEdit, buttonsOnly: false))),
      ("Write a note called Thursday with milk, bread, eggs.", .createNote(title: "Thursday", body: "milk, bread, eggs")),
      ("Put please call me tomorrow into a new text edit document.", .writeTextEdit("please call me tomorrow")),
      ("Write the words hello world in a new TextEdit window.", .writeTextEdit("hello world")),
      ("Make a new TextEdit document that says Keep the caps.", .writeTextEdit("Keep the caps.")),
      ("Create a new TextEdit document with the text Please join us!", .writeTextEdit("Please join us!"))
    ]
    for (words, expected) in prompts {
      let result = try? await Planner.plan(words, dictated: true, foreground: .notes)
      #expect(result?.command == expected, "\(words) gave \(String(describing: result?.command))")
    }
    for speech in ["Put this in an existing TextEdit document", "Write my selection in a new TextEdit window.",
                   "Put the results into a new TextEdit document.", "Put my clipboard into a new TextEdit document."] {
      await #expect(throws: AgentError.self, "\(speech)") {
        try await Planner.plan(speech, dictated: true, foreground: .notes)
      }
    }
  }

  @Test func spokenSearchNamesItsDestinationEvenWhenAnotherAppIsActive() async throws {
    let source = try simulated(#"{"app":"Cedar","bundleIdentifier":"test.example.cedar","active":true}"#)
    let notes: Command = .native(.notes, .search("project launch", mode: .run))
    let words: [(String, Command)] = [
      ("Find the note about project launch.", notes),
      ("Search for my notes about project launch.", notes),
      ("Search for notes on project launch.", notes),
      ("Look in Notes for project launch.", notes),
      ("Look in Cedar for project launch.", .native(source.app, .search("project launch", mode: .run))),
      ("Search my notes about project launch, without submitting.", .native(.notes, .search("project launch"))),
      ("Search this app for notes about project launch.", .native(source.app, .search("notes about project launch", mode: .run))),
      ("Find hiking routes on Google.", .openWebsite(URL(string: "https://www.google.com/search?q=hiking%20routes")!, browser: .safari)),
      ("Search online for hiking trails.", .openWebsite(URL(string: "https://search.brave.com/search?q=hiking%20trails")!, browser: .safari)),
    ]
    for (speech, expected) in words {
      let result = try? await Planner.plan(speech, dictated: true, foreground: source.app, additionalApps: [source.app])
      #expect(result?.command == expected, "\(speech) gave \(String(describing: result?.command))")
    }
    for speech in ["Find hiking routes on Google but don't submit.", "Search online for the password.",
                   "Look in Missing for project launch."] {
      await #expect(throws: AgentError.self, "\(speech)") {
        try await Planner.plan(speech, dictated: true, foreground: source.app, additionalApps: [source.app])
      }
    }
  }

  @Test func spokenFinderQueriesOpenTheNamedFolderBeforeCountingOrFiltering() async throws {
    let source = #"{"app":"Finder","active":true,"folder":"Downloads","items":["Brief.PDF","notes.txt","Plan.pdf"]}"#
    let files = try simulated(source)
    let list = try await Planner.plan("Find the PDFs in my downloads folder.", dictated: true, foreground: .notes)
    #expect(list.command == .workflow([.openFolder(.downloads), .filterFolder(.pdf)]))
    let denied = await AgentRuntime(computer: files, approve: { _, _ in false }).run(list)
    #expect(denied.status == .denied && files.actions.isEmpty && denied.items.isEmpty)
    let shown = await AgentRuntime(computer: files, autoApprove: true).run(list)
    #expect(shown.status == .success && shown.steps?.last?.items == ["Brief.PDF", "Plan.pdf"])
    let count = try await Planner.plan("How many PDFs are in my downloads?", dictated: true, foreground: .notes)
    let result = await AgentRuntime(computer: try simulated(source), autoApprove: true).run(count)
    #expect(result.status == .success && result.steps?.last?.message.contains("2 PDF files") == true)
    #expect(result.steps?.last?.items.isEmpty == true)
    let current = try await Planner.plan("Count the text files here.", dictated: true, foreground: .finder)
    let summary = await AgentRuntime(computer: try simulated(source), autoApprove: true).run(current)
    #expect(summary.message.contains("1 text file in Downloads"))
    let bad = try simulated(#"{"app":"Finder","fault":"noEffect","folder":"Private","items":["Private.pdf"]}"#)
    let outcome = await AgentRuntime(computer: bad, autoApprove: true).run(list)
    #expect(outcome.status == .verificationFailed && outcome.steps?.count == 1)
    await #expect(throws: AgentError.self) {
      try await Planner.plan("List all the PDFs in my private folder.", dictated: true, foreground: .finder)
    }
  }

  @Test func spokenRetractionsAndConditionsCannotTurnIntoActionsOrLiteralData() async throws {
    for speech in ["Never mind.", "Cancel that!", "Open Notes, actually cancel that.",
                   "Open Notes and TextEdit. Wait, never mind.", "Search Notes for coffee. Stop.",
                   "Search Notes for coffee, actually cancel it.", "Open Calculator, forget it."] {
      do {
        _ = try await Planner.plan(speech, dictated: true, foreground: .notes)
        Issue.record("Accepted a retracted request: \(speech)")
      } catch let error as AgentError { #expect(error.status == .cancelled, "\(speech)") }
    }
    for speech in [
      "Could you search Notes for coffee if it’s open?",
      "Search Notes for coffee if there's a search box.",
      "Search for coffee or open Notes.",
      "Look up coffee if you can find Notes.",
      "Search online for this selection.",
      "Search the web for my clipboard.",
      "Search the web for the contents of my last conversation.",
      "Search for my API key online.",
      "Write the password field into a new TextEdit document.",
      "Click the second item you saw earlier.",
      "Replace the selected text with the contents of my clipboard."
    ] {
      await #expect(throws: AgentError.self, "\(speech)") {
        try await Planner.plan(speech, dictated: true, foreground: .notes)
      }
    }
    let quoted = try await Planner.plan(#"Search Notes for "coffee, actually cancel that""#, dictated: true, foreground: .notes)
    #expect(quoted.command == .native(.notes, .search("coffee, actually cancel that", mode: .run)))
    let title = try await Planner.plan("Search Notes for stop.", dictated: true)
    #expect(title.command == .native(.notes, .search("stop", mode: .run)))
    let literal = try await Planner.plan("Search Notes for coffee or tea.", dictated: true)
    #expect(literal.command == .native(.notes, .search("coffee or tea", mode: .run)))
  }

  @Test func spokenHelpTopicsOfferActualCommandsWithoutNeedingAnOpenWindow() async throws {
    let computer = try simulated(#"{"app":"TextEdit","active":false}"#)
    let questions = [
      ("Show window commands.", "Put this window on the left"),
      ("What can I do with the selected text?", "Proofread the selection"),
      ("Show editing commands.", "Make the selected text uppercase"),
      ("Show me the file commands.", "Count the PDFs in my Downloads folder"),
      ("List search commands.", "Search Notes for project updates"),
      ("Show transcript commands.", "When did we mention launch dates yesterday?"),
    ]
    let overview = await AgentRuntime(computer: computer).run(try await Planner.plan("What can I say?", dictated: true))
    #expect(overview.items.contains("Show editing commands"))
    for (question, example) in questions {
      let request = try await Planner.plan(question, dictated: true)
      let reply = await AgentRuntime(computer: computer).run(request)
      #expect(reply.status == .success)
      #expect(reply.items.contains(example))
      for phrase in reply.items {
        let task = try await Planner.plan(phrase, dictated: true, foreground: .textEdit)
        #expect(task.command.route != .guide)
      }
    }
    #expect(computer.actions.isEmpty)
  }

  @Test func spokenFinderScopeKeepsTheFilterAndUsesTheCurrentFolder() async throws {
    let source = #"{"app":"Finder","active":true,"folder":"Launch","items":["one.pdf","two.mp4","Three.PDF"]}"#
    let computer = try simulated(source)
    for phrase in ["List the PDFs in this Finder folder.", "Show me the PDF files inside this Finder window.",
                   "Which PDFs are in the current Finder folder?"] {
      let request = try await Planner.plan(phrase, dictated: true, foreground: .finder)
      let reply = await AgentRuntime(computer: computer).run(request)
      #expect(request.command == .filterFolder(.pdf))
      #expect(reply.status == .success)
      #expect(reply.items == ["one.pdf", "Three.PDF"])
      #expect(computer.actions.isEmpty)
    }
    await #expect(throws: AgentError.self) {
      try await Planner.plan("List the PDFs in this unknown folder.", dictated: true, foreground: .finder)
    }
  }
}
