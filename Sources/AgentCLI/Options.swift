import ArgumentParser

struct Options: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "kbdcmd-agent",
    abstract: "Plan and verify a task on this Mac, preview it or simulate it in memory.",
    discussion: """
      Quick start
        kbdcmd-agent --doctor
        kbdcmd-agent "What can I say?"
        kbdcmd-agent --dry-run "Open Notes and TextEdit side by side"
        kbdcmd-agent --dry-run "Search the web for hiking trails"
        kbdcmd-agent --dry-run "Open Finder then list the current folder"
        kbdcmd-agent --planner apple --trace "Open Calculator and TextEdit"
        kbdcmd-agent --auto-approve --fixture brave-blank 'Inspect the page in Brave then type "kbdcmd" into the search box'
        kbdcmd-agent --fixture finder,textedit "List Finder folder then put the results in TextEdit"
        kbdcmd-agent --planner apple --fixture notes,textedit "Put my running apps in a new TextEdit document"
        kbdcmd-agent --fixture notes "Create a shopping list with milk and eggs"
        kbdcmd-agent --fixture notes --trace "Find my notes about the quarterly report."
        kbdcmd-agent --fixture textedit "Open TextEdit and write Hello world"
        kbdcmd-agent --planner apple --fixture finder --trace "Show sidebar in Finder"
        kbdcmd-agent --fixture chatgpt --trace 'Click "New Chat" in ChatGPT'
        kbdcmd-agent --fixture maple --trace 'Open Maple Studio and put "quarterly report" in the search box'
        kbdcmd-agent --fixture harbor,textedit 'Read the "Project" field in Harbor Desk then copy it to a new TextEdit document'
        kbdcmd-agent --fixture brave --trace 'Type "kbdcmd" into the search box in Brave'
        kbdcmd-agent --scenarios AgentDevelopment/scenarios/tasks.json

      Live commands
        List apps
        Open Calculator
        Inspect Slack
        Open Slack and put "quarterly report" in its search box without pressing Enter
        List menus in Preview
        List the "Edit" menu in TextEdit
        Invoke menu "Edit > Find > Find" in Preview
        Locate "New Chat" in ChatGPT
        Click "New Chat" in ChatGPT
        Open ChatGPT and click "New Chat"
        Inspect Notes
        Locate "New Note" in Notes
        Where is Find in TextEdit?
        Show Find in TextEdit
        Open TextEdit and write Hello world
        List Finder folder
        Show sidebar in Finder
        Hide sidebar in Finder
        Create a note titled "Shopping" with body "Milk and eggs"
        Open Notes and search for "quarterly report"
        Open apple.com in Safari
        Open https://search.brave.com/ in Brave
        Open Brave Search and fill its search box with "kbdcmd" without pressing Enter
        Inspect page in Brave
        Locate "Search" on the page in Brave
        Type "kbdcmd" into the search box in Brave
        Type "kbdcmd" into the "Search docs" search box in Brave
        Click "More" button on the page in Brave
        Click "Documentation" link on the page in Brave

      Native controls, using simulated app names
        Show the search box in Maple Studio
        Type "Budget" into the "Title" field in Harbor Desk
        Read the "Project" field in Harbor Desk
        Turn on "Word wrap" in Harbor Desk
        Select "Compact" from "Layout" in Harbor Desk
        Select the "Drafts" row in Harbor Desk
        Scroll down in Harbor Desk
      Use --fixture maple or --fixture harbor to try these. For live use,
      substitute an installed app and its exact control labels.

      Telegram for macOS (try --fixture telegram)
        Show Telegram commands
        Show my unread chats on Telegram
        Open the Design chat in Telegram
        Search Telegram for Alex
        Read the last two messages in Telegram
        Show numbers in Telegram
      For numbered follow-ups, the zoom grid and spoken reviews, use
      Control Shift Space in Kbdcmd. Telegram draft changes, menu actions
      and sending always need review, even with --auto-approve.

      With Apple Intelligence you can also describe an outcome
        In Harbor Desk, make long lines wrap
        Use a more compact layout in Harbor Desk
        Set the title in Harbor Desk to "Budget" then read it back
      Use --fixture harbor to simulate these. Swift checks the real control
      before each action. An unclear target stops the task.

      Combine up to six goals with "then". Quote literal text and labels.
      Use "it" for the previous target or "the results" to copy the latest
      listing or field read into a new TextEdit document or a titled local note.
      A failed or declined goal stops the plan. Earlier changes remain.

      Use the exact name or bundle ID of an app in /Applications or ~/Applications.
      A native click requires one enabled Accessibility button in a regular
      window. Specify "on the page in Brave" for website buttons and links.
      Type or Fill prepares a query. To run it, use Search Notes for "text"
      or add "and search" to a native search-box request. Only the matching
      field can confirm a search. A different existing query is preserved.
      Brave uses its active HTTPS page or opens Brave Search if closed or blank.
      Filling a page search box leaves Enter unpressed. Sites may search as
      you type. "Search the web for ..." sends a query to Brave Search in Safari.
      Inspection and built-in app launches run without a prompt. Review the
      target and type yes for third-party launches, field reads, changes and
      navigation. Use --auto-approve only for a trusted task. It cannot resolve
      ambiguous targets or bypass permission checks.
      TextEdit writes go to a new unsaved document. Fixtures never control real apps.
      Use --planner apple to test on-device planning and decisions.
      Inspect and Locate never press controls.
      """)
  enum Planner: String, ExpressibleByArgument {
    case auto, rules, apple
  }

  @Option(help: "Use exact rules first (auto), rules only, or on-device Apple Intelligence.")
  var planner: Planner = .auto

  @Option(help: "Read a replacement Apple intent classification prompt from this file.")
  var prompt: String?

  @Option(help: "Simulate one or more apps using comma-separated fixture names or JSON paths.")
  var fixture: String?

  @Option(help: "Run a JSON suite on fixtures only. Uses rules unless --planner apple is selected.")
  var scenarios: String?

  @Flag(help: "Preview the ordered goals without inspecting or controlling apps.")
  var dryRun = false

  @Flag(help: "Skip routine reviews. Selected text edits, Telegram drafts and other protected actions still need confirmation.")
  var autoApprove = false

  @Flag(help: "Report on-device model and Accessibility availability without requesting permission.")
  var doctor = false

  @Flag(help: "Print observed states, choices and verification steps without UI text to standard error.")
  var trace = false

  @Flag(help: "Print a machine-readable result.")
  var json = false

  // Private, bidirectional channel to the menu bar app. Speech is never argv.
  @Flag(help: .hidden)
  var dictation = false

  @Option(name: .customLong("source-pid"), help: .hidden)
  var sourcePID: Int32?

  @Argument(help: "A request, for example “Open Notes”.")
  var task: [String] = []

  func validate() throws {
    if let sourcePID, !dictation || fixture != nil || sourcePID <= 0 {
      throw ValidationError("A source process is only valid for a spoken command from Kbdcmd.")
    }
    if dictation {
      guard task.isEmpty, !doctor, !json, scenarios == nil, prompt == nil else {
        throw ValidationError("Dictation accepts a single request over Kbdcmd’s private input channel.")
      }
    } else if doctor {
      guard task.isEmpty, fixture == nil, !dryRun, !autoApprove, scenarios == nil, prompt == nil else {
        throw ValidationError("Run --doctor on its own or with --json.")
      }
    } else if scenarios != nil {
      guard task.isEmpty, fixture == nil, !dryRun else {
        throw ValidationError("A scenario file already supplies the requests and fixtures.")
      }
    } else {
      guard !task.isEmpty else { throw ValidationError("Provide a request or use --help for examples.") }
      guard !dryRun || fixture == nil else { throw ValidationError("Choose either --dry-run or --fixture.") }
    }
    if prompt != nil && planner != .apple {
      throw ValidationError("Use --planner apple with --prompt.")
    }
  }
}
