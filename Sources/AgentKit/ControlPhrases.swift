import Foundation

/// Shared syntax for requests aimed at a known app. Typed/model requests
/// supply opaque slots. In speech, the same slots bind the speaker's words
/// between fixed delimiters without lowercasing or regenerating the values.
enum ControlPhrases {
  static func command(_ words: String, in app: AgentApp, quoted: [String]? = nil,
                      submit: Bool = true) -> Command? {
    let a = quoted == nil ? #"([^"“”<>]+?)"# : "(<value1>)"
    let b = quoted == nil ? a : "(<value2>)"
    func match(_ patterns: String...) -> [String]? {
      for pattern in patterns {
        guard let fields = words.fields(pattern) else { continue }
        guard let quoted else { return fields }
        return fields.map { field in
          if field == "<value1>", let first = quoted.first { return first }
          if field == "<value2>", quoted.count == 2 { return quoted[1] }
          return field
        }
      }
      return nil
    }

    // A question about a state cannot authorize changing that state.
    let desired = #"(?:make sure|ensure|keep|leave|i (?:need|want)|i['’]d like) (?:that )?(?:the |a |my )?"#
    let insert = #"(?:put|type|enter|insert|place|paste|get|pop|leave) (?:the (?:words|text|phrase) )?\#(a) (?:in|into) "#
    if quoted == nil || quoted?.count == 0 {
      if let subject = match(
        #"(?:show|list|inspect|check|get|give)(?: me)? (?:a list of )?(?:the )?(controls|interface|ui|menus)(?: (?:available|visible))?"#,
        #"(?:what|which) (controls|menus) (?:are (?:there|visible|available)|can you see)"#)?.first {
        return subject.lowercased() == "menus" ? .listMenus(app, section: nil) : .inspectUI(app)
      }
      if let direction = match(#"scroll (?:(?:the|this) window )?(?:a (?:little|bit) )?(?:further )?(up|down)(?: a (?:bit|little))?"#)?.first {
        return .native(app, .scroll(direction.lowercased() == "up" ? .up : .down))
      }
      if let direction = match(#"scroll all the way (up|down)"#)?.first {
        return .native(app, .scroll(direction.lowercased() == "up" ? .top : .bottom))
      }
      if let direction = match(#"(?:scroll|go|jump) (?:back |all the way )?to (?:the )?(top|bottom)(?: of (?:this|the) (?:window|page|list|document))?"#)?.first {
        return .native(app, .scroll(direction.lowercased() == "top" ? .top : .bottom))
      }
      if let direction = match(#"(?:scroll (?:a|one) page|page) (up|down)"#, #"scroll (up|down) (?:a|one) page"#)?.first {
        return .native(app, .scroll(direction.lowercased() == "up" ? .pageUp : .pageDown))
      }
      let searchControl = #"(?:search|find) (?:box|bar|field)"#
      if words.matches(#"(?:show|open|reveal|bring up) (?:the )?"# + searchControl)
          || words.matches(desired + searchControl + #" (?:visible|open)"#) {
        return app == .textEdit ? .showFind : .native(app, .showSearch())
      }
    }
    if quoted == nil || quoted?.count == 1 {
      let search = #"(?:the |its |a )?search (?:box|bar|field)"#
      if let value = match(insert + search, desired + #"search for \#(a) (?:ready|prepared|filled in)"#,
                           desired + search + #" (?:set to|containing|filled (?:in )?with) \#(a)"#,
                           #"(?:fill|populate|prefill) \#(search) (?:with|using) \#(a)"#)?.first {
        return app.isBrave ? .web(app, .typeSearch(value)) : .native(app, .search(value))
      }
      let queryVerb = quoted == nil ? #"(?:search (?:this app )?for|look up|look for|find(?: me)?)"# : #"(?:search(?: for)?|look up)"#
      if !app.isBrave, let query = match(queryVerb + " " + a)?.first {
        return .native(app, .search(query, mode: submit ? .run : .fillOnly))
      }
      if let row = match(#"(?:choose|select|click|tap|press) (?:on )?(?:the )?\#(a) (?:row|list item)"#,
                         #"(?:choose|select|click|tap|press) (?:on )?(?:the )?(?:row|list item) (?:called|named) \#(a)"#)?.first {
        return .native(app, .selectRow(row))
      }
      if let label = match(#"(?:click|tap|press) (?:on )?(?:the )?(?:button (?:called|named) )?\#(a)(?: button)?"#)?.first {
        return .clickButton(app, label)
      }
      if let field = match(
        #"(?:(?:tell me )?what(?:['’]s| is) in|read|show me (?:the )?(?:text|value) of) (?:the )?\#(a) (?:text )?field"#,
        #"(?:(?:tell|show) me )?what (?:does )?(?:the )?\#(a) (?:text )?field (?:says?|contains?|shows?)"#)?.first {
        return .native(app, .read(field))
      }
      if let fields = match(#"(enable|disable|turn on|turn off|check|uncheck) (?:the )?\#(a)(?: switch| checkbox)?"#) {
        let on = ["enable", "turn on", "check"].contains(fields[0].lowercased())
        return .native(app, .toggle(fields[1], on: on))
      }
      if let fields = match(#"(?:turn|switch|set) (?:the )?\#(a)(?: switch| checkbox)? (?:to )?(on|off)"#,
                            desired + #"\#(a)(?: switch| checkbox)? (?:is |to be )?(?:switched |turned )?(on|off|enabled|disabled|checked|unchecked)"#) {
        return .native(app, .toggle(fields[0], on: ["on", "enabled", "checked"].contains(fields[1].lowercased())))
      }
    }
    if quoted == nil || quoted?.count == 2 {
      if let fields = match(#"(?:fill(?: in)?|populate|prefill|set) (?:the )?\#(a) (?:text )?field (?:with|to|using) \#(b)"#,
                            desired + #"\#(a) (?:text )?field (?:set to|containing|filled (?:in )?with) \#(b)"#) {
        return .native(app, .fill(fields[1], named: fields[0]))
      }
      if let fields = match(insert + #"(?:the )?\#(b) (?:text )?field"#) {
        return .native(app, .fill(fields[0], named: fields[1]))
      }
      if let fields = match(#"(?:choose|select|pick) \#(a) (?:in|from) (?:the )?\#(b) (?:drop[ -]?down|picker)"#) {
        return .native(app, .choose(fields[0], from: fields[1]))
      }
      if quoted == nil, let fields = match(#"(?:set|change) (?:the )?(layout|view|theme|font|font size|line spacing) to \#(b)"#) {
        return .native(app, .choose(fields[1], from: fields[0]))
      }
      if let fields = match(#"(?:set|change) (?:the )?\#(a) (?:drop[ -]?down|picker) to \#(b)"#,
                            desired + #"\#(a) (?:drop[ -]?down|picker) (?:is )?(?:set to|showing) \#(b)"#) {
        return .native(app, .choose(fields[1], from: fields[0]))
      }
    }
    if quoted?.count == 1, let option = match(#"(?:choose|select|switch to) (?:the )?\#(a)(?: option| tab)?"#)?.first {
      return .native(app, .select(option))
    }
    return nil
  }
}
