import ArgumentParser

struct Options: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "kbdcmd-agent",
    abstract: "Run a verified command on this Mac, preview it or try a simulated app.",
    discussion: """
      Quick start
        kbdcmd-agent --doctor
        kbdcmd-agent --dry-run "Open Notes"
        kbdcmd-agent --fixture notes "Create a shopping list with milk and eggs"
        kbdcmd-agent --fixture textedit "Open TextEdit and write Hello world"
        kbdcmd-agent --planner apple --fixture finder --trace "Show sidebar in Finder"
        kbdcmd-agent --fixture chatgpt --trace 'Click "New Chat" in ChatGPT'
        kbdcmd-agent --fixture brave --trace 'Type "kbdcmd" into the search box in Brave'
        kbdcmd-agent --scenarios AgentDevelopment/scenarios/tasks.json

      Live commands
        List apps
        Open Calculator
        Inspect Slack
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
        Open https://www.apple.com/ in Safari
        Open https://search.brave.com/ in Brave
        Inspect page in Brave
        Locate "Search" on the page in Brave
        Type "kbdcmd" into the search box in Brave
        Type "kbdcmd" into the "Search docs" search box in Brave
        Click "More" button on the page in Brave
        Click "Documentation" link on the page in Brave

      Use the exact name or bundle ID of an app in /Applications or ~/Applications.
      A native click requires one enabled Accessibility button in a regular
      window. Specify "on the page in Brave" for website buttons and links.
      Search input targets an empty box on the active HTTPS page in Brave.
      It never presses Enter. The site may receive text as it is entered.
      Review the target and type yes before the agent acts.
      Opening third-party apps, writes and navigation also require confirmation. TextEdit
      writes go to a new unsaved document. A fixture simulates one app without
      touching the Mac. Use --planner apple to test the on-device model's
      decisions. Inspect and Locate never press controls.
      """)
  enum Planner: String, ExpressibleByArgument {
    case auto, rules, apple
  }

  @Option(help: "Use exact rules first (auto), rules only, or on-device Apple Intelligence.")
  var planner: Planner = .auto

  @Option(help: "Read a replacement Apple intent classification prompt from this file.")
  var prompt: String?

  @Option(help: "Simulate in memory using a fixture name or JSON path. Never controls the Mac.")
  var fixture: String?

  @Option(help: "Run a JSON suite on fixtures only. Uses rules unless --planner apple is selected.")
  var scenarios: String?

  @Flag(help: "Preview the command without inspecting or controlling apps.")
  var dryRun = false

  @Flag(help: "Report on-device model and Accessibility availability without requesting permission.")
  var doctor = false

  @Flag(help: "Print observed states, choices and verification steps without UI text to standard error.")
  var trace = false

  @Flag(help: "Print a machine-readable result.")
  var json = false

  @Argument(help: "A request, for example “Open Notes”.")
  var task: [String] = []

  func validate() throws {
    if doctor {
      guard task.isEmpty, fixture == nil, !dryRun, scenarios == nil, prompt == nil else {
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
