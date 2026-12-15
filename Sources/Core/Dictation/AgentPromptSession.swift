import Darwin
import Foundation

/// One local helper per utterance. Only fixed options go in the process list.
/// The app and helper exchange bounded, newline-delimited JSON over private pipes.
@MainActor public final class AgentPromptSession {
  public enum Event: Codable, Equatable, Sendable {
    case approval(target: String, preview: String)
    case choose(target: String, labels: [String])
    case finished(status: String, message: String, details: [String])
  }

  public enum Answer: Codable, Sendable {
    case approve(Bool)
    case select(Int?)
  }

  public static var installedExecutable: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin/kbdcmd-agent")
  }

  private let process = Process()
  private let channel: AgentPromptChannel
  private var pending: Event?
  private var cancelling = false
  private var finished = false
  private let deadline = ContinuousClock.now.advanced(by: .seconds(130))

  public convenience init(prompt: String, autoApprove: Bool = false) async throws {
    try await self.init(prompt: prompt, executable: Self.installedExecutable, autoApprove: autoApprove)
  }

  init(prompt: String, executable: URL, fixture: String? = nil, autoApprove: Bool = false) async throws {
    let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty, request.utf8.count <= 2_048, !request.contains(where: \.isNewline),
      request.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw Failure.invalidPrompt }
    try Task.checkCancellation()
    let input = Pipe()
    let output = Pipe()
    channel = AgentPromptChannel(reader: output.fileHandleForReading, writer: input.fileHandleForWriting)
    process.executableURL = executable
    var arguments = ["--dictation"]
    if autoApprove { arguments.append("--auto-approve") }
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
      try channel.send(request)
    } catch {
      stop()
      try Task.checkCancellation()
      throw Failure.unavailable
    }
  }

  public func next() async throws -> Event {
    while true {
      let event = try await channel.receive(Event.self, until: deadline)
      if case .finished = event { finished = true }
      if cancelling && !finished { continue }
      pending = event
      return event
    }
  }

  public func answer(_ reply: Answer) throws {
    switch (pending, reply) {
    case (.approval, .approve), (.choose, .select(nil)): break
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
    case invalidPrompt, unavailable, interrupted
    var errorDescription: String? {
      switch self {
      case .invalidPrompt: "Speak one command on a single line, up to 2,048 bytes."
      case .unavailable: "Run make agent-install in the Kbdcmd project to install or update the agent."
      case .interrupted: "Lost contact with kbdcmd-agent. Check the result before retrying. Run make agent-install to update the helper."
      }
    }
  }
}

@MainActor package final class AgentPromptChannel {
  package static let version = "kbdcmd-agent/dictation/1"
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
