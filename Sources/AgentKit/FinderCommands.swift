import Foundation

/// Only macOS's well-known folder locations. Never interpret a command as a path.
public enum FinderLocation: String, Sendable {
  case downloads = "Downloads", documents = "Documents", desktop = "Desktop", home = "Home"
  case applications = "Applications", pictures = "Pictures", movies = "Movies", music = "Music"
}

public enum FinderFilter: String, Sendable {
  case pdf = "PDF", image, screenshot, spreadsheet, presentation, text, audio, video, archive

  private var extensions: [String] {
    switch self {
    case .pdf: ["pdf"]
    case .screenshot: FinderFilter.image.extensions
    case .image: ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff", "svg"]
    case .spreadsheet: ["csv", "numbers", "xlsx", "xls", "ods"]
    case .presentation: ["key", "ppt", "pptx", "odp"]
    case .text: ["txt", "rtf", "md"]
    case .audio: ["wav", "mp3", "m4a", "flac", "aiff", "aac"]
    case .video: ["mp4", "mov", "m4v", "mkv", "webm"]
    case .archive: ["zip", "tar", "gz", "7z", "rar"]
    }
  }

  func matches(_ name: String) -> Bool {
    guard extensions.contains((name as NSString).pathExtension.lowercased()) else { return false }
    if self != .screenshot { return true }
    return name.matches(#"(?:screenshot|screen shot|zrzut ekranu|bildschirmfoto|capture d’écran|captura de pantalla)[ -].+"#)
  }
}

/// A predicate over the names exposed by one Finder window. Never submit the
/// phrase to Spotlight or infer a filesystem path from a spoken file name.
public struct FinderQuery: Equatable, Sendable {
  enum Match: String, Sendable {
    case exact = "named", contains = "containing", prefix = "starting with", suffix = "ending with"

    func accepts(_ name: String, term: String) -> Bool {
      let a = name.lowercased(), b = term.lowercased()
      switch self {
      case .exact: return a == b
      case .contains: return a.contains(b)
      case .prefix: return a.hasPrefix(b)
      case .suffix: return a.hasSuffix(b)
      }
    }
  }

  let kind: FinderFilter?
  let countOnly: Bool
  var match: Match = .contains
  var term: String?
  var alphabetical = false
  var latestDownloads: Int?
  var highlight = false

  private var noun: String {
    if kind == .screenshot { return "screenshot" }
    return kind.map { $0.rawValue + " file" } ?? "item"
  }

  var preview: String {
    if highlight {
      let subject = latestDownloads != nil ? "the latest downloaded \(noun)" : "“\(term ?? "")”"
      return "Select \(subject) in Finder without opening it."
    }
    if let latestDownloads {
      return "Check download dates for visible items in Downloads and show up to \(latestDownloads) recent names."
    }
    let condition = term.map { (match == .exact ? " named" : " with names \(match.rawValue)") + " “\($0)”" } ?? ""
    let order = alphabetical ? " in alphabetical order" : ""
    return (countOnly ? "Count" : "List") + " \(noun)s\(condition) in the current Finder folder\(order)."
  }

  func result(in folder: Folder) throws -> Outcome {
    if let latestDownloads {
      let eligible = folder.items.filter { kind?.matches($0) ?? true }
      let dated = eligible.compactMap { name in folder.downloadDates[name].map { (name, $0) } }
      guard !dated.isEmpty else {
        throw AgentError(.unsupported, "No download dates were available. Say “List the files in Downloads” to see names.")
      }
      let sorted = dated.sorted { $0.1 > $1.1 }
      let recent = sorted.prefix(latestDownloads)
      let partial = folder.truncated || dated.count < eligible.count
      if highlight, partial || (sorted.count > 1 && sorted[0].1 == sorted[1].1) {
        throw AgentError(.ambiguousTarget, "Finder couldn’t identify a single latest download. Select by exact filename.")
      }
      let message = partial ? "Recent downloads with known dates. Some items couldn’t be checked." : "Recent downloads, newest first"
      return Outcome(.success, message, partial: partial, items: recent.map(\.0))
    }
    var names = folder.items.filter { name in
      (kind?.matches(name) ?? true) && (term.map { match.accepts(name, term: $0) } ?? true)
    }
    if alphabetical {
      names.sort { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    let quantity = folder.truncated ? "at least \(names.count)" : String(names.count)
    let message = "Finder shows \(quantity) \(noun)\(names.count == 1 ? "" : "s") in \(folder.name)."
    return Outcome(.success, message, partial: folder.truncated, items: countOnly ? [] : names)
  }
}

extension Command {
  public static func filterFolder(_ kind: FinderFilter) -> Self {
    .queryFolder(FinderQuery(kind: kind, countOnly: false))
  }
}

extension Planner {
  static func finderCommand(_ text: String, relative: Bool = false) -> Command? {
    var text = text.trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
    if !relative && text.matches(#"what (?:did i download (?:most recently|last)|was the last (?:thing|file) i downloaded)"#) {
      text = "Show my latest download"
    }
    if !relative, let parts = text.fields(#"(list|show(?: me)?|what (?:are|were|was|is)|select|highlight) (?:my |the )?(?:last|latest|most recent|recent)(?: (\w+))? (downloads?|[a-z]+ (?:i downloaded|in (?:my )?downloads))(?: in finder)?"#) {
      let highlight = ["select", "highlight"].contains(parts[0].lowercased())
      guard let noun = parts.last?.lowercased().split(separator: " ").first else { return nil }
      let word = noun.hasSuffix("s") ? String(noun.dropLast()) : String(noun)
      let kind = FinderFilter(rawValue: word == "pdf" ? "PDF" : word)
      guard word == "download" || word == "file" || kind != nil else { return nil }
      let limit = parts.count == 3 ? VoiceGuide.count(parts[1], maximum: 10) : (noun.hasSuffix("s") ? 5 : 1)
      guard let limit, !highlight || limit == 1 else { return nil }
      let query = FinderQuery(kind: kind, countOnly: false, latestDownloads: limit, highlight: highlight)
      return .workflow([.openFolder(.downloads), .queryFolder(query)])
    }
    let order = #" (?:in alphabetical order|alphabetically|sorted by name|from a to z)"#
    let sorted = text.fields(#"(.+)"# + order)?.first
    if let sorted { text = sorted }
    if !relative, let prefix = text.fields(#"in finder,? ((?:list|find|count|show|how many) .+)"#)?.first {
      text = prefix + " in Finder"
    }
    if !relative, sorted == nil, let parts = text.fields(#"(?:open|show(?: me)?|go to|take me to) (?:my |the )?(downloads|documents|desktop|home|applications|pictures|movies|music)( folder)?( in finder)?"#),
       let folder = FinderLocation(rawValue: parts[0].capitalized) {
      // "Open Music" is an app launch. "Open my Music folder" is a location.
      if folder == .music, parts.count == 1 { return nil }
      return .openFolder(folder)
    }
    let current = #"(?:this folder|the (?:current|open|visible|active) folder|the folder (?:i have open|i['’]m viewing))"#
    let scope = relative ? #"(?:(?:in )?here|(?:in|inside) \#(current))"# :
      #"(?:in|inside) (?:this finder (?:folder|window)|(?:the )?(?:(?:current|visible|active) )?finder(?: folder| window)?|\#(current) in finder)"#
    let question = #"(?:(?:can|could|would) you )?(?:tell me |show me )?what(?:['’]s| is) "#
    if text.matches(question + scope) { return folderContents("list items", sorted: sorted != nil) }
    if relative && text.matches(#"(?:what|which) folder am i in"#)
      || !relative && text.matches(#"(?:what|which) folder is (?:open in finder|finder showing)"#) { return .folderName }
    if let request = text.fields(#"(.+?) "# + scope)?.first {
      return folderContents(request, sorted: sorted != nil)
    }
    if !relative, let parts = text.fields(#"(.+?) (?:in|inside) (?:my |the )?([a-z]+)(?: folder)?(?: in finder)?"#),
       let folder = FinderLocation(rawValue: parts[1].capitalized), let command = folderContents(parts[0], sorted: sorted != nil) {
      return .workflow([.openFolder(folder), command])
    }
    if relative, text.matches(#".+?\b(?:files?|items?|images?|pdfs?)\b.*"#),
       !text.matches(#".*\b(?:in|inside|from|on|using) (?!the (?:file ?)?name[s]?$|their (?:file ?)?names?$).*"#) {
      return folderContents(text, sorted: sorted != nil)
    }
    return nil
  }

  private static func folderContents(_ request: String, sorted: Bool) -> Command? {
    let verb = #"(list|show(?: me)?|which|what|find|count|how many|select|highlight) (?:all )?(?:the |my |a )?"#
    let kind = #"([a-z]+?|file names)(?:s| files)?(?: are(?: there)?| do i have)?"#
    let constraint = #"(?: (called|named|containing|with|starting with|ending with|that (?:start|end) with) (.+?)(?: in (?:the|their) (?:file ?)?names?)?)?"#
    guard let parts = request.fields(verb + kind + constraint) else { return nil }
    let count = ["count", "how many"].contains(parts[0].lowercased())
    let name = parts[1].lowercased()
    let anyKind = ["file", "item", "file names", "content"].contains(name)
    let filter = FinderFilter(rawValue: name == "pdf" ? "PDF" : name)
    guard anyKind || filter != nil else { return nil }
    var query = FinderQuery(kind: filter, countOnly: count, alphabetical: sorted)
    if parts.count == 4 {
      switch parts[2].lowercased() {
      case "named", "called": query.match = .exact
      case "that start with", "starting with": query.match = .prefix
      case "that end with", "ending with": query.match = .suffix
      default: query.match = .contains
      }
      let term = parts[3].fields(#"["“]([^"“”]+)["”]"#)?.first ?? parts[3]
      guard term.matches(#"[\p{L}\d][\p{L}\p{M}\d.’'()_ -]{0,99}"#),
            !term.contains(".."), !NativeGoal.isSensitive(term),
            !term.matches(#".*\b(?:then|unless|instead|except|clipboard|selected text)\b.*"#) else { return nil }
      query.term = term
    }
    if ["select", "highlight"].contains(parts[0].lowercased()) {
      guard !sorted, query.match == .exact, query.term != nil else { return nil }
      query.highlight = true
    }
    if anyKind && !count && !sorted && query.term == nil { return .listFolder }
    return .queryFolder(query)
  }
}
