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
  public static let builtIns: [Self] = [.notes, .finder, .safari, .textEdit, .mail, .settings,
                                        .calculator, .calendar, .reminders, .preview]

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
      || (self == .textEdit && name.caseInsensitiveCompare("Text Edit") == .orderedSame)
      || (isBrave && name.caseInsensitiveCompare("Brave") == .orderedSame)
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
