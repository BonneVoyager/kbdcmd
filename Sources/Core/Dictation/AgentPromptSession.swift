import AppKit
import Darwin
import Foundation

/// Keep only a window reference, never its title, selection or contents.
package struct AgentPromptSource: Equatable {
  package let processID: pid_t
  let window: AXUIElement?

  package func isSameWindow(as other: Self?) -> Bool {
    window != nil && self == other
  }

  // A named Telegram command can intentionally switch apps. When it
  // starts inside Telegram, a different window must not inherit the list.
  func acceptsTelegramOffer(from source: Self?) -> Bool {
    guard window != nil else { return false }
    return source?.processID != processID || isSameWindow(as: source)
  }

  package static func capture() -> Self? {
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
    let app = AXUIElementCreateApplication(pid)
    let window = AXUIElementSetMessagingTimeout(app, 0.02) == .success ? app.get(Ax.focusedWindowAttr) : nil
    return Self(processID: pid, window: window)
  }
}

/// Never retain a list of visited apps. The source must still be the last
/// observed foreground application when the shortcut is pressed.
struct AgentRecentApps<App: Equatable> {
  private var last: App?
  private var current: App?

  mutating func activated(_ app: App) {
    guard app != current else { return }
    last = current
    current = app
  }

  func previous(before app: App) -> App? { current == app ? last : nil }
  mutating func clear() { self = Self() }
}

struct AgentButtonOffer {
  let source: AgentPromptSource
  let labels: [String]
  var shownAt: ContinuousClock.Instant = .now
  static let lifetime: Int = 30

  func buttons(in current: AgentPromptSource?, at now: ContinuousClock.Instant = .now) -> [String] {
    guard source.isSameWindow(as: current), now < shownAt.advanced(by: .seconds(Self.lifetime)) else { return [] }
    return labels
  }
}

/// One local helper per utterance. Only fixed options go in the process list.
/// The app and helper exchange bounded, newline-delimited JSON over private pipes.
@MainActor public final class AgentPromptSession {
  public enum TelegramReview: String, Codable, Sendable { case launch, action, send }

  public enum Event: Codable, Equatable, Sendable {
    case buttons(title: String, labels: [String], telegramFrames: [CGRect?]? = nil)
    case readAloud(title: String, lines: [String])
    case approval(target: String, preview: String)
    case telegramReview(target: String, preview: String, purpose: TelegramReview)
    case choose(target: String, labels: [String])
    case finished(status: String, message: String, details: [String])
  }

  public enum Answer: Codable, Sendable, Equatable {
    case approve(Bool)
    case select(Int?)
  }

  public static var installedExecutable: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin/kbdcmd-agent")
  }

  let spokenText: String
  private var reviewID = 0
  private let process = Process()
  private let channel: AgentPromptChannel
  private var pending: Event?
  private var cancelling = false
  private var finished = false
  private let deadline = ContinuousClock.now.advanced(by: .seconds(130))

  public convenience init(prompt: String, autoApprove: Bool = false) async throws {
    try await self.init(prompt: prompt, executable: Self.installedExecutable, autoApprove: autoApprove)
  }

  public static func preview(_ speech: String, routines: [AgentRoutine] = []) async throws -> String {
    let command: String
    switch try AgentUtterance(speech, routines: routines) {
    case .routines(let names): return names.isEmpty ? "No routines saved yet." : names.joined(separator: "\n")
    case .task(let action, _): command = action
    }
    if let grid = AgentVoiceGrid.Command(command) { return grid.preview }
    if let action = AgentWorkspaceAction(command) { return action.preview }
    let session = try await AgentPromptSession(prompt: command, executable: installedExecutable, previewOnly: true)
    defer { session.stop() }
    guard case .finished(let status, let message, _) = try await session.next() else { throw Failure.unavailable }
    guard status == "preview" else { throw AgentRoutineError(message) }
    return message
  }

  init(prompt: String, executable: URL, fixture: String? = nil, autoApprove: Bool = false,
       source: AgentPromptSource? = nil, numberedButtons: [String] = [], previousPID: pid_t? = nil,
       previewOnly: Bool = false, grid: AgentVoiceGrid? = nil) async throws {
    let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty, request.utf8.count <= 2_048, !request.contains(where: \.isNewline),
      request.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw Failure.invalidPrompt }
    try Task.checkCancellation()
    spokenText = request
    let input = Pipe()
    let output = Pipe()
    channel = AgentPromptChannel(reader: output.fileHandleForReading, writer: input.fileHandleForWriting)
    process.executableURL = executable
    var arguments = ["--dictation"]
    if let source { arguments += ["--source-pid", String(source.processID)] }
    if previewOnly { arguments.append("--dry-run") }
    else if autoApprove { arguments.append("--auto-approve") }
    if let fixture { arguments += ["--planner", "rules", "--fixture", fixture] }
    process.arguments = arguments
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      // Older installations do not understand the speech and approval protocol.
      let version = try await channel.receive(String.self, until: .now.advanced(by: .seconds(5)))
      guard version == AgentPromptChannel.version, .now < deadline else { throw Failure.unavailable }
      try Task.checkCancellation()
      // The helper has pinned its own AX window before sending the greeting.
      // Recheck the window from shortcut-down before handing it the request.
      if let source, !source.isSameWindow(as: AgentPromptSource.capture()) { throw Failure.windowChanged }
      let payload = AgentPromptChannel.Request(prompt: request, buttons: numberedButtons, previousPID: previousPID, grid: grid)
      if numberedButtons.isEmpty && payload.previousPID == nil && grid == nil { try channel.send(request) }
      else { try channel.send(payload) }
    } catch {
      stop()
      try Task.checkCancellation()
      if case Failure.windowChanged = error { throw Failure.windowChanged }
      throw Failure.unavailable
    }
  }

  public func next() async throws -> Event {
    while true {
      let event = try await channel.receive(Event.self, until: deadline)
      if case .buttons = event { finished = true }
      if case .readAloud = event { finished = true }
      if case .finished(let status, let message, let details) = event {
        finished = true
        // Keep the recognized phrase in this overlay. Do not copy it into
        // diagnostics, process arguments or the helper's error responses.
        if ["unsupported", "invalid_input", "ambiguous_target"].contains(status) {
          pending = nil
          let reason = message.replacingOccurrences(of: #" (?:See|Use) --help .+$"#, with: "", options: .regularExpression)
          return .finished(status: status, message: reason, details: details + [
            "I heard “\(spokenText)”", "Try “What can I say?” or “What can I click here?”"
          ])
        }
      }
      if cancelling && !finished { continue }
      reviewID &+= 1
      pending = event
      return event
    }
  }

  func spokenReview(for event: Event, source: AgentPromptSource?) -> SpokenReply? {
    guard pending == event, let review = AgentSpokenReview(event, source: source) else { return nil }
    return SpokenReply(session: self, review: review, id: reviewID)
  }

  struct SpokenReply {
    let session: AgentPromptSession
    let review: AgentSpokenReview
    let id: Int

    @MainActor func reply(_ speech: String, beganIn: AgentPromptSource?, nowIn: AgentPromptSource?) throws -> Bool {
      guard id == session.reviewID else { throw Failure.interrupted }
      guard let answer = try review.answer(speech, beganIn: beganIn, nowIn: nowIn) else { return false }
      try session.answer(answer)
      return true
    }
  }

  public func answer(_ reply: Answer) throws {
    switch (pending, reply) {
    case (.telegramReview, .approve), (.approval, .approve), (.choose, .select(nil)): break
    case (.choose(_, let labels), .select(let index?)) where labels.indices.contains(index): break
    default: throw Failure.interrupted
    }
    pending = nil
    try channel.send(reply)
  }

  /// Notify the helper immediately, including when Kbdcmd is quitting. A
  /// foreground cancellation can still receive the final, possibly partial result.
  public func cancel() {
    guard !cancelling, !finished else { return }
    cancelling = true
    pending = nil
    if process.isRunning {
      process.interrupt()
      DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
        if process.isRunning { process.terminate() }
      }
    }
  }

  public func stop() {
    cancel()
    try? channel.writer.close()
    try? channel.reader.close()
  }

  enum Failure: LocalizedError {
    case invalidPrompt, unavailable, interrupted, windowChanged
    var errorDescription: String? {
      switch self {
      case .invalidPrompt: "Speak one command on a single line, up to 2,048 bytes."
      case .windowChanged: "The active window changed. Try again with the same window in front."
      case .unavailable: "Run make agent-install in the Kbdcmd project to install or update the agent."
      case .interrupted: "Lost contact with kbdcmd-agent. Check the result before retrying. Run make agent-install to update the helper."
      }
    }
  }
}

@MainActor package final class AgentPromptChannel {
  /// Older callers send a plain string. Only the next shortcut after a
  /// numbered list supplies labels, kept separate from the spoken text.
  package struct Request: Codable, Sendable {
    package let prompt: String
    package let buttons: [String]
    package let grid: AgentVoiceGrid?

    package let previousPID: pid_t?

    init(prompt: String, buttons: [String], previousPID: pid_t? = nil, grid: AgentVoiceGrid? = nil) {
      self.grid = grid
      // Only a switch-back request needs this optional context. The helper
      // identifies the app independently and never interprets a PID as text.
      let back = #"(?i)\A(?:(?:hey|okay|ok),? )?(?:(?:can|could|would|will) you,? |i(?:['’]d like| want) (?:you )?to )?(?:please,? )?(?:(?:switch|go|take me) (?:back )?to (?:the |my )?(?:last|previous) (?:app|application)|switch back)[.?!]?\z"#
      self.previousPID = prompt.range(of: back, options: .regularExpression) == nil ? nil : previousPID
      self.prompt = prompt
      self.buttons = buttons
    }

    package init(from decoder: Decoder) throws {
      if let text = try? decoder.singleValueContainer().decode(String.self) {
        self.init(prompt: text, buttons: [])
      } else {
        let payload = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(prompt: payload.decode(String.self, forKey: .prompt),
                      buttons: payload.decode([String].self, forKey: .buttons),
                      previousPID: payload.decodeIfPresent(pid_t.self, forKey: .previousPID),
                      grid: payload.decodeIfPresent(AgentVoiceGrid.self, forKey: .grid))
      }
    }
  }

  package static let version = "kbdcmd-agent/dictation/2"
  fileprivate let reader: FileHandle
  fileprivate let writer: FileHandle
  private var buffer = Data()
  private static let limit = 512 * 1_024

  package init(reader: FileHandle, writer: FileHandle) {
    self.reader = reader
    self.writer = writer
    // A cancelled or outdated peer can close its end before a write.
    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
  }

  package func send(_ value: some Encodable) throws {
    var bytes = try JSONEncoder().encode(value)
    guard bytes.count <= Self.limit else { throw AgentPromptSession.Failure.interrupted }
    bytes.append(0x0A)
    do { try writer.write(contentsOf: bytes) }
    catch { throw AgentPromptSession.Failure.interrupted }
  }

  package func receive<T: Decodable>(_ type: T.Type, until deadline: ContinuousClock.Instant) async throws -> T {
    var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
    while true {
      try Task.checkCancellation()
      if let end = buffer.firstIndex(of: 0x0A) {
        let data = buffer[..<end]
        guard end - buffer.startIndex <= Self.limit, let value = try? JSONDecoder().decode(type, from: data)
        else { break }
        buffer.removeSubrange(...end)
        return value
      }
      guard buffer.count <= Self.limit else { break }
      // Never block the key listener or the agent's cancellation timer waiting for the peer.
      if poll(&descriptor, 1, 0) == 0 {
        // The reply may have arrived while our task was waiting to be scheduled.
        // Expire only if we still need to wait for bytes.
        guard .now < deadline else { break }
        try await Task.sleep(for: .milliseconds(30))
        continue
      }
      guard descriptor.revents & Int16(POLLIN) != 0 else { break }
      // FileHandle.read(upToCount:) on macOS can wait for the full count or EOF.
      // A single read returns the available bytes while the other end stays open.
      var bytes = [UInt8](repeating: 0, count: 8192)
      let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
      guard count > 0 else { break }
      buffer.append(contentsOf: bytes.prefix(count))
    }
    throw AgentPromptSession.Failure.interrupted
  }
}
