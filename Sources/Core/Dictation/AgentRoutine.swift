import Combine
import Foundation

/// A manually saved request, expanded once before normal planning. Never
/// capture or persist spoken history, model output or previously approved steps.
public struct AgentRoutine: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var command: String

  public init(id: UUID = UUID(), name: String = "", command: String = "") {
    self.id = id
    self.name = name
    self.command = command
  }

  var normalized: Self {
    Self(id: id, name: name.split(whereSeparator: \.isWhitespace).joined(separator: " "),
         command: command.trimmingCharacters(in: .whitespaces))
  }

  public func issue(in routines: [Self]) -> String? {
    let entry = normalized
    guard entry.name.range(of: #"\A[\p{L}\d][\p{L}\p{M}\d '-]{0,47}\z"#, options: .regularExpression) != nil else {
      return "Use a short name with letters, numbers, spaces, apostrophes or hyphens."
    }
    guard !routines.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(entry.name) == .orderedSame }) else {
      return "Choose a name you haven’t used yet."
    }
    guard !entry.command.isEmpty, entry.command.utf8.count <= 2_048,
          entry.command.rangeOfCharacter(from: .controlCharacters) == nil,
          !entry.command.contains(where: \.isNewline) else { return "Enter one command on a single line, up to 2,048 bytes." }
    guard entry.command.range(of: #"(?i)\A(?:(?:run|preview)\b|start .+ routine[.?!]?\z)"#, options: .regularExpression) == nil else {
      return "Enter a direct command. Routines can’t call other routines or previews."
    }
    return nil
  }
}

struct AgentRoutineError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

public final class AgentRoutineStore: ObservableObject {
  public static let shared = AgentRoutineStore(defaults: .standard)
  private static let key = "dictation.agentRoutines"
  private let defaults: UserDefaults
  @Published public private(set) var routines: [AgentRoutine]

  init(defaults: UserDefaults) {
    self.defaults = defaults
    routines = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([AgentRoutine].self, from: $0) } ?? []
  }

  public func save(_ entry: AgentRoutine) throws {
    if let issue = entry.issue(in: routines) { throw AgentRoutineError(issue) }
    var next = routines.filter { $0.id != entry.id }
    next.append(entry.normalized)
    try save(next.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
  }

  public func delete(_ entry: AgentRoutine) throws { try save(routines.filter { $0.id != entry.id }) }

  private func save(_ next: [AgentRoutine]) throws {
    defaults.set(try JSONEncoder().encode(next), forKey: Self.key)
    routines = next
  }
}

enum AgentUtterance: Equatable {
  case task(String, preview: Bool)
  case routines([String])

  init(_ speech: String, routines: [AgentRoutine]) throws {
    let text = speech.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"(?i)\A(?:(?:can|could|would) you,? )?(?:please,? )?(?=(?:preview|run|list|show|start|what)\b)"#,
                            with: "", options: .regularExpression)
    if text.range(of: #"(?i)\A(?:(?:list|show)(?: me)?(?: my)? (?:voice )?routines|what (?:voice )?routines do i have)[.?!]?\z"#, options: .regularExpression) != nil {
      self = .routines(routines.map { "Run " + $0.name })
      return
    }
    // A recognizer can punctuate a pause after "Preview". Never let the
    // remainder of that request reach a planner as an executable command.
    let preview = text.range(of: #"(?i)\Apreview[,:.?!]?(?:\s+|\z)"#, options: .regularExpression)
    let request = preview.map { String(text[$0.upperBound...]) } ?? text
    guard !request.isEmpty else { throw AgentRoutineError("Say “Preview” followed by the command you want to check.") }
    guard let run = request.range(of: #"(?i)\A(?:run[,:]?|start(?= .+ routine[.?!]?\z))\s+"#, options: .regularExpression) else {
      self = .task(request, preview: preview != nil)
      return
    }
    let name = request[run.upperBound...].split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
    // A routine's exact name takes precedence over optional surrounding
    // words. Never expand substrings or recurse into another routine.
    let literal = routines.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    let matches = literal.isEmpty ? routines.filter { item in
      let escaped = NSRegularExpression.escapedPattern(for: item.name)
      return name.range(of: #"(?i)\A(?:my |the )?\#(escaped)(?: routine)?\z"#, options: .regularExpression) != nil
    } : literal
    guard matches.count == 1, let match = matches.first, match.issue(in: routines) == nil else {
      throw AgentRoutineError("I couldn’t match “\(name)”. Say “List my routines” to see the saved names.")
    }
    self = .task(match.command, preview: preview != nil)
  }
}
