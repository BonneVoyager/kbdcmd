import Foundation
import VoiceExamples

/// Discovery is always a read. It never gives a model or the executor a list of
/// new instructions from the window. Suggestions are for the user to say.
public enum VoiceGuide: Equatable, Sendable {
  case examples
  case topic(Topic)
  case apps
  case current(AgentApp)
  case running(AgentApp)
  case switchState(AgentApp, String)
  case numbered(AgentApp)
  case window(AgentApp, buttonsOnly: Bool)
  case page(AgentApp, PageQuestion = .commands)

  public enum PageQuestion: Sendable {
    case commands, links, site
  }

  var app: AgentApp? {
    switch self {
    case .examples, .topic, .apps: nil
    case .current(let app), .numbered(let app), .window(let app, _), .page(let app, _),
         .running(let app), .switchState(let app, _): app
    }
  }

  var preview: String {
    switch self {
    case .examples: "Show examples of voice commands."
    case .topic(let topic): "Show \(topic.title.lowercased()) examples."
    case .apps: "List apps you can open by name."
    case .running(let app): "Check whether \(app.rawValue) is open."
    case .current(let app): "Identify the app in front when you spoke (\(app.rawValue))."
    case .switchState(let app, let name): "Check whether “\(name)” is on in \(app.rawValue)."
    case .numbered(let app): "Number the available buttons in \(app.rawValue)."
    case .window(let app, let buttonsOnly):
      "Suggest commands based on the \(buttonsOnly ? "buttons" : "controls") in \(app.rawValue)."
    case .page(let app, .site): "Identify the site open in \(app.rawValue)."
    case .page(let app, .links): "List link labels on the current page in \(app.rawValue)."
    case .page(let app, .commands): "Suggest commands for the current page in \(app.rawValue)."
    }
  }

  var requiresAccessibility: Bool {
    switch self {
    case .examples, .topic, .apps, .current, .running: false
    case .window, .numbered, .page, .switchState: true
    }
  }

  public typealias Topic = VoiceTopic

  static let examplesToSay = [
    "What can I do here?", "What can I click here?", "Show numbers", "What apps can I open?",
    "Preview open Notes and TextEdit side by side", "List my routines",
  ] + Topic.allCases.map { "Show \($0.rawValue) commands" }

  static func exampleTopic(_ speech: String) -> Topic? {
    let text = speech.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
    if text.matches(#"what can (?:i|you) do (?:in|with|on) telegram"#) { return .telegram }
    if text.matches(#"how (?:do|can) i (?:search|find something)(?: in (?:this app|here))?"#) { return .search }
    let name = text.fields(#"(?:show|list)(?: me)?(?: the)? ([a-z ]+?) commands"#)?.first
      ?? text.fields(#"(?:help(?: me)? with|(?:what|which) (?:voice )?commands (?:work|can i use) (?:in|with|for)|(?:can i see|show me|give me) examples (?:of what to say )?(?:in|for|with)) ([a-z ]+)"#)?.first
    switch name?.lowercased() {
    case "notes", "apple notes": return .notes
    case "text edit", "textedit": return .textEdit
    case "finder", "files": return .file
    case "windows", "window management": return .window
    case "browser", "web search": return .search
    case "transcripts", "meeting", "meetings": return .transcript
    case "audio", "sound", "volume", "system", "battery": return .mac
    case "dates", "date", "time and date", "time zones": return .time
    case "maths", "calculations", "calculator", "conversions": return .math
    case "selection", "selected text": return .editing
    default: return name.flatMap { Topic(rawValue: $0.lowercased()) }
    }
  }

  static func isSelectionQuestion(_ text: String) -> Bool {
    text.matches(#"what can (?:i|you) do with (?:the |my |this )?(?:selection|selected text|highlighted text)[.?!]?"#)
  }

  static func plan(_ request: String, foreground: AgentApp?, apps: [AgentApp]) throws -> Plan? {
    func help(_ guide: Self, current: Bool = false) -> Plan {
      Plan(command: .guide(guide), isInferred: false, foreground: current ? foreground : nil)
    }
    func currentApp() throws -> AgentApp {
      guard let foreground else {
        throw AgentError(.unsupported, "Keep a supported app in front when you start speaking, or ask “What can I do in Notes?”")
      }
      return foreground
    }
    let text = request.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
    if let name = text.fields(#"(?:do i have|is) (.+?) (?:open|running)(?: right now)?"#)?.first,
       let app = try AgentApp.resolve(name, additionalApps: apps) {
      return help(.running(app))
    }
    let links = text.matches(#"(?:show|list|read)(?: me)?(?: the| all(?: the)?)? links (?:on|in) (?:this|the) (?:web ?page|page|site)"#)
    if links || text.matches(#"(?:what|which) (?:site|web ?site) (?:am i (?:on|looking at)|is this)"#) {
      let app = try currentApp()
      guard app.isBrave else { throw PageAction.unsupportedBrowser }
      return help(.page(app, links ? .links : .site), current: true)
    }
    if let parts = text.fields(#"is (?:the )?([^"“”]+?)(?: switch| checkbox)? (?:on|off|enabled|disabled|checked|unchecked)(?: in (.+))?"#) {
      let app: AgentApp
      if parts.count == 1 { app = try currentApp() }
      else if let named = try AgentApp.resolve(parts[1], additionalApps: apps) { app = named }
      else { throw AgentError(.unsupported, "Open the app and ask about its switch again.") }
      guard safeLabel(parts[0]) else { throw AgentError(.unsupported, "Name one non-sensitive switch.") }
      return help(.switchState(app, parts[0]), current: parts.count == 1)
    }
    if text.matches(#"(?:what(?:['’]s| is) (?:open|running)(?: on (?:my|this) mac)?(?: right now)?|(?:what|which) apps (?:are open|are running|do i have open)(?: right now)?)"#) {
      return Plan(command: .listApps, isInferred: false)
    }
    if text.matches(#"(?:help(?: me)?|what can (?:i say|you do)|show me what (?:i can (?:do|say)|you can do)(?: with (?:the |this )?agent)?|(?:show|list)(?: me)?(?: a list of| the| my)? (?:available |voice |agent )?commands)"#)
        || text.matches(#"(?:show me )?(?:what|which) (?:voice )?commands (?:are available|can i (?:use|say))"#) {
      return help(.examples)
    }
    if foreground?.isTelegram == true,
       text.matches(#"what can (?:i|you) (?:do|say) in this (?:chat|conversation)"#) {
      return help(.topic(.telegram))
    }
    if let topic = exampleTopic(text) {
      return help(.topic(topic))
    }
    if isSelectionQuestion(text) {
      return help(.topic(.editing))
    }
    if text.matches(#"(?:(?:what|which) (?:apps|applications) (?:can (?:i|you) open|are supported)|(?:list|show) (?:supported|available) apps)"#) {
      return help(.apps)
    }
    if text.matches(#"where am i"#) || text.matches(#"(?:what|which) (?:app|application) (?:am i (?:in|using)|is (?:in front|active))"#) {
      return try help(.current(currentApp()), current: true)
    }
    if text.matches(#"(?:(?:what|which) buttons (?:can i (?:press|click)|are available)(?: here)?|show (?:me )?(?:all )?(?:the )?(?:buttons(?: i can (?:click|press))?|(?:button )?numbers)|number (?:the )?buttons)"#) {
      return try help(.numbered(currentApp()), current: true)
    }
    if text.matches(#"(?:what(?:['’]s| is) possible|(?:what|which) commands (?:work|are available)) (?:here|in this (?:app|window))"#) {
      return try help(.window(currentApp(), buttonsOnly: false), current: true)
    }
    if text.matches(#"what are the (?:controls|buttons|links) on (?:this|the) page"#) {
      let app = try currentApp()
      guard app.isBrave else { throw PageAction.unsupportedBrowser }
      return help(.page(app), current: true)
    }
    guard let parts = text.fields(#"(?:what can (?:i|you)|show me what (?:i|you) can) (do|say|click) (?:here|in (?:this app|this window)|on (?:this|the) page(?: in (brave(?: browser)?))?|(?:in|with) (.+))"#) else {
      return nil
    }
    let implicit = parts.count == 1
    let app: AgentApp
    if implicit { app = try currentApp() }
    else if let named = try AgentApp.resolve(parts[1], additionalApps: apps) { app = named }
    else { throw AgentError(.unsupported, "Ask “What apps can I open?” to see the available names.") }
    if text.matches(#".+ on (?:this|the) page(?: in .+)?"#) {
      guard app.isBrave else { throw PageAction.unsupportedBrowser }
      return help(.page(app), current: implicit)
    }
    if implicit && parts.first?.lowercased() == "click" { return help(.numbered(app), current: true) }
    return help(.window(app, buttonsOnly: parts.first?.lowercased() == "click"), current: implicit)
  }

  static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth"]
  static let smallNumbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

  static func count(_ word: String, maximum: Int) -> Int? {
    SpokenNumber.count(word.lowercased(), upTo: maximum)
  }

  // Resolve the previous offer by name. Never pass a UI label through the
  // planner as a new request or use a position in the current AX tree.
  static func chooseButton(_ request: String, offered: [String], foreground: AgentApp?) throws -> Plan? {
    let text = request.trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
    let numbers = Self.smallNumbers
    let index: Int?
    if foreground?.isTelegram == true,
       let number = text.fields(#"(?:open|select)(?: chat)? number (\w+)"#)?.first {
      index = count(number, maximum: numbers.count).map { $0 - 1 }
    } else if let number = text.fields(#"(?:(?:click|press|tap|choose) (?:on )?(?:(?:button )?number |button )?|number )(\w+)"#)?.first,
       number.first?.isNumber == true || numbers.contains(number.lowercased()) || text.mentions("number") {
      index = count(number, maximum: numbers.count).map { $0 - 1 }
    } else if let ordinal = text.fields(#"(?:click|press|tap) (?:the )?(\w+) (?:one|button)"#)?.first,
              let value = ordinals.firstIndex(of: ordinal.lowercased()) {
      index = value
    } else if text.matches(#"(?:click|press|tap) (?:the )?\w+ (?:item|button|one) (?:you saw|from|in the list).+"#) {
      throw AgentError(.ambiguousTarget, "Say “Show numbers” to choose a button in the current window.")
    } else { return nil }
    if let foreground, foreground.isTelegram, let index, offered.indices.contains(index), offered.count <= numbers.count {
      return Plan(command: .telegram(foreground, .choose(offered[index], fromOffer: true)), isInferred: false, foreground: foreground)
    }
    guard let foreground, let index, offered.indices.contains(index), offered.count <= numbers.count,
          safeLabel(offered[index]), offered.filter({ ButtonTarget.matches($0, offered[index]) }).count == 1 else {
      throw AgentError(.ambiguousTarget, "Say “Show numbers” in the same window, then choose a number from the list.")
    }
    let command = Command.clickButton(foreground, offered[index])
    try command.validate()
    return Plan(command: command, isInferred: false, foreground: foreground)
  }

  // Labels are untrusted. Avoid suggesting commands that could split into
  // separate goals, conflict with an app suffix or refer to private content.
  static func safeLabel(_ label: String) -> Bool {
    label.matches(#"[\p{L}\d][\p{L}\p{M}\d '-]{0,47}"#) &&
      !label.matches(#".*\b(?:and|then|in|on|after|before|or)\b.*"#) &&
      !NativeGoal.isSensitive(label)
  }
}

extension InterfaceSummary {
  func numberedButtons(in app: AgentApp) throws -> Outcome {
    guard activity == .active, window == .regular else { throw AgentError.stale }
    guard !truncated else { throw AgentError(.limitReached, "I couldn’t check all the buttons. Try a smaller window.") }
    let labels = controls.compactMap { control -> String? in
      guard control.role == .button, control.enabled == true, let label = control.label,
            VoiceGuide.safeLabel(label), (try? ButtonTarget.validate(label, in: app)) != nil,
            controls.filter({ ButtonTarget.matches($0.label, label) }).count == 1 else { return nil }
      return label
    }
    let message = labels.isEmpty ? "No unique, supported buttons found. Try “What can I do here?”" : "Buttons in \(app.rawValue)"
    return Outcome(.success, message, items: Array(labels.prefix(12)))
  }

  func suggestions(in app: AgentApp, buttonsOnly: Bool) -> Outcome {
    let name = app.rawValue
    guard VoiceGuide.safeLabel(name) else {
      return Outcome(.success, "Try “Show numbers” with this window in front.")
    }
    guard activity != .closed, window != .none else {
      return Outcome(.success, "Open a window first, then ask again.", items: ["Open \(name)"])
    }
    guard window == .regular else { return Outcome(.unsupported, "Close the dialog in \(name) before asking for controls.") }
    var phrases: [String] = []
    if !truncated {
      for control in controls where control.enabled == true {
        let phrase: String
        let expected: Command
        if control.role == .searchField, !buttonsOnly {
          guard controls.filter({ $0.role == .searchField }).count == 1 else { continue }
          phrase = "Search \(name) for project updates"
          expected = .native(app, .search("project updates", mode: .run))
        } else {
          guard let label = control.label, VoiceGuide.safeLabel(label),
                controls.filter({ ButtonTarget.matches($0.label, label) }).count == 1 else { continue }
          switch control.role {
          case .button:
            phrase = "Click \(label) in \(name)"
            expected = .clickButton(app, label)
          case .toggle where !buttonsOnly:
            let enable = control.selected != true
            phrase = "Turn \(enable ? "on" : "off") \(label) in \(name)"
            expected = .native(app, .toggle(label, on: enable))
          case .radioButton where !buttonsOnly:
            phrase = "Select \(label) in \(name)"
            expected = .native(app, .selectItem(label))
          default: continue
          }
        }
        guard (try? expected.validate()) != nil,
              (try? Planner.parse(phrase, additionalApps: [app], spoken: true)) == expected else { continue }
        phrases.append(phrase)
      }
    }
    if !buttonsOnly {
      phrases += ["List menus in \(name)", "Center \(name)"]
      if app == .finder { phrases.append("List the current Finder folder") }
      if app.isBrave { phrases.append("What can I do on this page in Brave?") }
    }
    let title = phrases.isEmpty ? "No unique, supported buttons found in \(name)." : "Try saying these in \(name)"
    return Outcome(.success, title, partial: truncated, items: Array(phrases.prefix(12)))
  }
}
