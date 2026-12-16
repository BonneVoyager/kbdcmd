import Foundation

/// A target comes from a pinned system identity, the Mac's installation
/// inventory, or a single simulation. No prompt supplies a bundle path.
public struct AgentApp: Equatable, Sendable {
  public let rawValue: String
  public let identifier: String
  package let location: URL?

  private init(_ name: String, _ identifier: String, location: URL? = nil) {
    self.rawValue = name
    self.identifier = identifier
    self.location = location
  }

  public static let notes = Self("Notes", "com.apple.Notes")
  public static let finder = Self("Finder", "com.apple.finder")
  public static let safari = Self("Safari", "com.apple.Safari")
  public static let textEdit = Self("TextEdit", "com.apple.TextEdit")
  public static let mail = Self("Mail", "com.apple.mail")
  public static let settings = Self("System Settings", "com.apple.systempreferences")
  public static let calculator = Self("Calculator", "com.apple.calculator")
  public static let calendar = Self("Calendar", "com.apple.iCal")
  public static let reminders = Self("Reminders", "com.apple.reminders")
  public static let preview = Self("Preview", "com.apple.Preview")
  // Pinned names and bundle identifiers are checked against the system copy on
  // every use. Do not treat arbitrary com.apple.* identifiers as system apps.
  private static let communicationApps = [
    Self("Contacts", "com.apple.AddressBook"), Self("Messages", "com.apple.MobileSMS"),
    Self("FaceTime", "com.apple.FaceTime"), Self("VoiceMemos", "com.apple.VoiceMemos"),
  ]
  public static let builtIns: [Self] = [
    .notes, .finder, .safari, .textEdit, .mail, .settings, .calculator, .calendar, .reminders, .preview,
    Self("Books", "com.apple.iBooksX"), Self("Clock", "com.apple.clock"),
    Self("Dictionary", "com.apple.Dictionary"), Self("Freeform", "com.apple.freeform"),
    Self("Maps", "com.apple.Maps"), Self("Music", "com.apple.Music"), Self("News", "com.apple.news"),
    Self("Photos", "com.apple.Photos"), Self("Podcasts", "com.apple.podcasts"),
    Self("QuickTime Player", "com.apple.QuickTimePlayerX"), Self("Stickies", "com.apple.Stickies"),
    Self("Stocks", "com.apple.stocks"), Self("TV", "com.apple.TV"), Self("Weather", "com.apple.weather"),
  ] + communicationApps

  var limitsInteraction: Bool { self == .settings || Self.communicationApps.contains(self) }

  public var isThirdParty: Bool { !identifier.hasPrefix("com.apple.") }
  package static let braveIdentifier = "com.brave.Browser"
  package var isBrave: Bool { identifier == Self.braveIdentifier }
  var plannerName: String { isThirdParty ? "a third-party app" : rawValue }
  package var approvalName: String { isThirdParty ? "\(rawValue) (\(identifier))" : rawValue }

  package static func thirdParty(name: String, identifier: String, location: URL? = nil) -> Self? {
    guard !name.isEmpty, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
          name.utf8.count <= 128, name.rangeOfCharacter(from: .controlCharacters) == nil,
          !name.contains(where: { "/\\:".contains($0) || $0.isNewline }),
          !builtIns.contains(where: { $0.matches(name) }),
          identifier.utf8.count <= 255, !identifier.lowercased().hasPrefix("com.apple."),
          identifier.range(of: #"\A[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil
    else { return nil }
    return Self(name, identifier, location: location)
  }

  private func matches(_ name: String) -> Bool {
    rawValue.caseInsensitiveCompare(name) == .orderedSame || identifier.caseInsensitiveCompare(name) == .orderedSame
      || matchesSpacing(of: name)
      || (isBrave && name.caseInsensitiveCompare("Brave") == .orderedSame)
  }

  // Dictation can split a compound name such as ChatGPT. Only ignore spaces
  // in names, never in bundle identifiers. Resolution still requires uniqueness.
  private func matchesSpacing(of name: String) -> Bool {
    guard !rawValue.contains("."), !name.contains("."), rawValue.count >= 4 else { return false }
    let joined = rawValue.replacingOccurrences(of: " ", with: "")
    return joined.caseInsensitiveCompare(name.replacingOccurrences(of: " ", with: "")) == .orderedSame
  }

  static func resolve(_ name: String, additionalApps: [Self]) throws -> Self? {
    if let system = builtIns.first(where: { $0.matches(name) }) { return system }
    let candidates = additionalApps.filter { $0.matches(name) }
    guard candidates.count <= 1 else {
      throw AgentError(.ambiguousTarget, "More than one app matches. Specify its unique bundle identifier.")
    }
    guard let app = candidates.first else { return nil }
    guard additionalApps.filter({ $0.identifier == app.identifier }).count == 1 else {
      throw AgentError(.ambiguousTarget, "Multiple copies of that app are installed.")
    }
    return app
  }
}
