import Foundation

extension Planner {
  static func validateSpokenSearch(_ text: String) throws {
    let intent = text.replacingOccurrences(of: #""[^"]*"|“[^”]*”"#, with: "…", options: .regularExpression)
    guard intent.matches(#".*\b(?:search|find|look up|look for|google)\b.*"#) else { return }
    let negative = #"(?:don['’]?t|do not) (?:submit|send|run|press|hit|search)"#
    let without = #"without (?:actually )?(?:pressing|hitting|sending|running|submitting)"#
    let condition = #"but|until i|unless|if|or (?:open|search|go to|click|type|write)|(?:and |please |[.,] )(?:don['’]?t|do not|no|wait|stop|skip)"#
    if intent.range(of: #"(?i)\b(?:\#(without)|\#(negative)|\#(condition))\b"#, options: .regularExpression) != nil {
      throw AgentError(.invalidInput, "Say “Type coffee in the search box” to fill it, or “Search for coffee” to submit.")
    }
    if NativeGoal.isSensitive(intent), intent.matches(#".*\b(?:my|our) .+"#) {
      throw AgentError(.unsupported, "Choose a non-sensitive search phrase.")
    }
  }

  // Strip politeness only where it cannot change the contents of a search,
  // document or note. Preserve quoted phrases and refuse a second, unsupported
  // instruction before an unquoted value can absorb it as data.
  static func spokenRequest(_ speech: String, inTelegram: Bool = false) throws -> String {
    let text = speech.replacingOccurrences(
      of: #"(?i)\A(?:(?:hey|okay|ok),? )?(?:(?:can|could|would|will) you,? |i(?:['’]d like| want) (?:you )?to )?(?:please,? )?"#,
      with: "", options: .regularExpression)
      .replacingOccurrences(of: #"(?i)\Aopen up "#, with: "Open ", options: .regularExpression)
    let grammar = text.replacingOccurrences(of: #"(?i)\Atelegram, (?=send (?:this|the|my|the current) draft[.?!]?\z)"#,
                                             with: "Telegram ", options: .regularExpression)
      .replacingOccurrences(of: #""[^"]*"|“[^”]*”"#, with: "…", options: .regularExpression)
    let cancel = #"(?:cancel(?: that| it| the command)?|never ?mind|forget (?:it|that)|stop)"#
    if grammar.matches(#"(?:.*(?:[.,;!?] | and | actually,? ))?(?:(?:actually|wait),? )?\#(cancel)[.!?]?"#) {
      throw AgentError(.cancelled, "Cancelled. Nothing ran.")
    }
    // A restart in the middle of speech can leave two plausible goals.
    // Ask for one clean take before a model sees either.
    let correction = #"(?:no[, .]+wait|(?:no|sorry)[, .]+i (?:mean|meant)|on second thought|actually[, .]+(?:open|launch|select|click|type|search|turn|set|move|make|change))"#
    if grammar.matches(#".+?\b\#(correction)\b.*"#) {
      throw AgentError(.cancelled, "I heard a correction. Nothing ran. Hold the shortcut and say the final request once.")
    }
    let retract = #"(?:actually|wait|no|on second thought|sorry|please),? (?:don['’]?t|do not)(?: do (?:it|that))?"#
    if grammar.matches(#".*\b\#(retract)[.?!]?"#)
        || grammar.matches(#".+[.,;!?] (?:don['’]?t|do not)(?: do (?:it|that))?[.?!]?"#) {
      throw AgentError(.cancelled, "Cancelled. Nothing ran.")
    }
    if grammar.matches(#".*\b(?:press|tap|click|select|choose) (?:on )?(?:everything|all(?: the)? (?:buttons|links|controls|items)|every (?:button|link|control|item))(?: (?:in|on) .+)?[.?!]?"#) {
      throw AgentError(.ambiguousTarget, "Name one control or say “Show numbers” to choose a button.")
    }
    if grammar.matches(#"(?:remind me|set (?:a )?reminder)\b.*"#) {
      throw AgentError(.unsupported, "I can’t schedule reminders. For a countdown, say “Set a timer for ten minutes”.")
    }
    if grammar.matches(#"(?:sort|arrange) (?:the |my )?(?:list of )?(?:files|folders|items) (?:by name|alphabetically)[.?!]?"#) {
      throw AgentError(.unsupported, "I can list files without changing Finder’s sort order. Say “List files in Finder alphabetically”.")
    }
    if grammar.matches(#"(?:find|search for) (?:the )?(?:word|phrase|text) .+ (?:on|in) (?:this|the) (?:page|website|tab)(?: in .+)?[.?!]?"#) {
      throw AgentError(.unsupported, "Use Command-F for text on a page. For controls in Brave, say “What can I do on this page?”")
    }
    if VoiceGuide.exampleTopic(text) == nil,
       grammar.matches(#"(?:is it possible to|could i|can i|would i|show me how to|explain how to|how (?:do|can|would) i) .+"#) {
      throw AgentError(.ambiguousTarget, "Say “What can I do here?” for examples or “Preview” followed by a command to check a plan.")
    }
    if NativeGoal.isSensitive(grammar),
       grammar.matches(#".*\b(?:select|choose|click|press|tap|enter|type|write|put|fill|read|copy|show|use) (?:.* )?(?:my|our|your|their) .+"#) {
      throw AgentError(.unsupported, "Choose a non-sensitive target and say the exact text to use.")
    }
    // An indirect reference is not a literal query or replacement. Reading
    // selections is reserved for an explicit, reviewed selection edit.
    let reference = #"(?:the contents of )?(?:this|the|my|our) (?:last |previous )?(?:clipboard|selection|selected text|conversation|message)"#
    // A request for a row’s menu targets its geometry, never its text.
    let messageMenu = (inTelegram || grammar.mentions("telegram"))
      && grammar.matches(#"(?:(?:in )?telegram,? )?(?:show|open)(?: me)?(?: the)? (?:actions|options|(?:context )?menu) for (?:the )?last message(?: in telegram)?[.?!]?"#)
    if !messageMenu, grammar.matches(#".*\b(?:for|with|google|find|look up) \#(reference)[.?!]?"#), !VoiceGuide.isSelectionQuestion(text) {
      throw AgentError(.unsupported, "Say the exact words to use. I can’t substitute text from another source.")
    }
    // A comma-separated “buy coffee” is a literal list entry. Keep
    // action checks for “and buy” and for everything outside a to-do list.
    let instructions = grammar.matches(#"(?:open notes and )?(?:make|create|write|start) (?:a )?to[- ]do list .+"#)
      && (try? listNote(text)) != nil
      ? grammar.replacingOccurrences(of: #"(?i),\s*buy "#, with: ", item ", options: .regularExpression)
      : grammar
    if instructions.matches(#".*(?:\b(?:and|then|also|but|or)\b|[,;])\s*(?:save|close|quit|print|send|share|delete|run|publish|upload|export|email|post|buy|pay|install|remove|erase|execute|download)\b.*"#) {
      throw AgentError(.unsupported, "I can’t carry out the additional action. Ask for the first task separately.")
    }
    // Speech recognition often confuses "in" with "and". Only repair
    // complete, single-destination commands. "Open Notes and Safari" is
    // still a two-app workflow. Never rewrite a note, a path or a query.
    if let folder = text.fields(#"((?:open|go to|show) (?:my |the )?(?:desktop|downloads|documents|home|applications|music|pictures|movies) folder) and finder[.?!]?"#)?.first {
      return folder + " in Finder"
    }
    let website = #"(?:the website \#(URL.domainPattern)|(?:the website )?\#(URL.domainPattern)(?: slash [a-z0-9_][a-z0-9._-]*){1,8})"#
    if let parts = text.fields(#"((?:open|visit|go to) \#(website)) and (safari|brave(?: browser)?)[.?!]?"#) {
      return parts[0] + " in " + parts[1]
    }
    // Recognizers sometimes turn "agenda dot PDF" into "agenda PDF".
    // Restrict this to an unquoted, exact filename search. The only effect
    // is to list or highlight matches, never to open or rename a file.
    let type = #"(pdf|jpg|jpeg|png|heic|gif|txt|docx|xlsx|csv|zip|mov|mp[34]|wav|json)"#
    if let parts = text.fields(#"((?:find|show(?: me)?|select|highlight) (?:the |a )?file (?:named|called) [\p{L}\d][\p{L}\p{M}\d_ -]*?) (?:dot )?\#(type)( in (?:finder|this folder|(?:my |the )?(?:downloads|desktop|documents|home|pictures)(?: folder)?))?[.?!]?"#) {
      return parts[0] + "." + parts[1].lowercased() + (parts.count == 3 ? parts[2] : "")
    }
    // Drop a trailing courtesy only on requests with no text payload.
    if let action = text.fields(#"((?:open|launch|activate|focus|switch to|move|snap|tile|arrange|center|maximize|show|hide|scroll|put) [\p{L}\d -]+?)(?: for me|,? please)[.!?]?"#)?.first,
       !action.matches(#".*\b(?:and|then|write|type|search|field|box|bar|note|insert|enter)\b.*"#),
       !action.matches(#"put .+"#) || action.matches(#"put .+ (?:left|right|half|corner|side|screen|display)"#) {
      return action
    }
    return text
  }

  /// Resolve an explicitly named app first. Only an unscoped control request
  /// may borrow a previous goal or the app captured at shortcut-down.
  static func spokenAction(_ text: String, in context: AgentApp?, apps: [AgentApp]) throws -> (command: Command, implicit: Bool)? {
    let base = withoutSubmitQualifier(text)
    let submit = base == text
    if submit, let folder = finderCommand(text) { return (folder, false) }
    if submit && context == .finder, let folder = finderCommand(text, relative: true) { return (folder, true) }
    if text.matches(#"(?:in finder,? )?(?:find|show|list|count|select|highlight) (?:the |my )?(?:[a-z]+ )?(?:files?|pdfs?|images?) (?:named|called|containing|with|starting|ending|that)\b.*"#) {
      throw AgentError(.unsupported, "Use a simple, non-sensitive filename and name a Finder folder. Try “Find files containing invoice in Downloads”.")
    }
    var scope = context
    var action = base
    var implicit = true
    if let prefix = base.fields(#"(?:in|using|on) (.+?), (.+)"#)
        ?? base.fields(#"(?:in|using|on) (.+?) ((?:search|find|click|tap|press|look|type|fill|read|select|turn|scroll|show|hide)\b.+)"#) {
      guard let app = try AgentApp.resolve(prefix[0], additionalApps: apps) else { return nil }
      (scope, action, implicit) = (app, prefix[1], false)
    } else if let end = base.fields(#"(.+) (?:in|on) (.+)"#),
              !end[0].matches(#"(?:turn|switch|click|tap|press)"#),
              let app = try AgentApp.resolve(end[1], additionalApps: apps) {
      (scope, action, implicit) = (app, end[0], false)
    }
    guard let app = scope,
          let command = try relativeCommand(action, in: app, apps: apps, submit: submit) else { return nil }
    if !submit && command.route != .typeSearch { throw AgentError(.unsupported, "Name the search box to fill without submitting.") }
    return (command, implicit)
  }

  private static func relativeCommand(_ action: String, in app: AgentApp, apps: [AgentApp], submit: Bool) throws -> Command? {
    if let match = action.fields(#"((?:put|move|snap|tile|place|cent(?:er|re)|maximi[sz]e|minimi[sz]e|make|enlarge|grow|shrink)) (?:it|this|(?:this|the|my|the current|the active|the front) window)( .*)?"#) {
      let scoped = match[0] + " " + app.identifier + (match.count == 2 ? match[1] : "")
      if let command = try windowCommand(scoped, apps: apps) { return command }
    }
    if let verb = action.fields(#"(enter|go|exit|leave) full[ -]?screen(?: mode)?"#)?.first {
      return .setFullScreen(app, ["enter", "go"].contains(verb.lowercased()))
    }
    if action.matches(#"make (?:this|the|my) window fill (?:the |my )?(?:screen|desktop)"#) {
      return .arrangeWindow(app, .maximize)
    }
    if app == .finder, let folder = finderCommand(action, relative: true) { return folder }
    if app.isBrave && action.matches(#"(?:describe|inspect|show) (?:this page|the page i['’]m looking at|the current page)"#) {
      return .inspectPage(app)
    }
    if app == .finder, action.matches(#"(?:show|hide) (?:the )?sidebar"#) {
      return .setSidebar(action.lowercased().hasPrefix("show"))
    }
    if let page = action.fields(#"((?:click|press|follow|locate|look for|find|type|enter|put) .+?) (?:on|in) this page"#)?.first {
      guard app.isBrave else { throw PageAction.unsupportedBrowser }
      return try parseBrave(page + " on the page in Brave", additionalApps: apps)
    }
    if let section = action.fields(#"(?:show|list|inspect) (?:the )?([^"“”]+?) menu"#)?.first {
      return .listMenus(app, section: section)
    }
    // A named destination that did not resolve above must not become a
    // foreground query. Allow prepositions that belong to a control or verb.
    if action.matches(#"search (?!for ).+"#) { return nil }
    let structural = action.replacingOccurrences(
      of: #"(?i)\A(?:(?:turn|switch|click|press|tap) on|fill in) | in (?:the |a )?[^"“”]+? (?:field|box|bar|picker|dropdown)$"#,
      with: " ", options: .regularExpression)
    guard !structural.matches(#".+ (?:in|on|using) .+"#),
          !action.matches(#"(?:check if|check whether|find out if|find out whether|find out how) .+"#) else { return nil }
    let scoped = action + " in " + app.identifier + (submit ? "" : " without pressing Enter")
    if action.matches(#"(?:locate|where is|find menu|find (?:the )?control)\b.*"#) {
      return try parse(scoped, additionalApps: apps)
    }
    if app.isBrave, let page = try parseBrave(scoped, additionalApps: apps) { return page }
    if let candidate = ControlPhrases.command(action, in: app, submit: submit) { return candidate }
    if action.matches(#"(?:click|press) .+"#) {
      return try parse(scoped, additionalApps: apps)
    }
    return try nativeCommand(scoped, apps: apps, spoken: true)
  }
}
