import Foundation

/// Device commands are whole utterances. No model or window text can supply
/// an audio device, a property selector, or the requested level.
public enum DeviceRequest: Equatable, Sendable {
  case battery, systemVersion, displays, output
  case mute(Bool), setVolume(Int), changeVolume(Int)

  static func parse(_ speech: String) throws -> Self? {
    let text = speech.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
    let what = #"(?:what(?:['’]s| is)|tell me|check|show(?: me)?)"#
    if text.matches(#"(?:\#(what) (?:my |the )?(?:mac |macbook )?battery(?: (?:level|percentage|status|charge))?|how much (?:battery|charge) (?:do i have|is) left|is (?:my |the )?(?:mac|macbook|battery) charging)(?: right now)?"#) {
      return .battery
    }
    if text.matches(#"(?:(?:what|which) (?:version of mac ?os|mac ?os version) (?:am i (?:using|running)|do i have)|\#(what) (?:my |the )?mac ?os version)"#) {
      return .systemVersion
    }
    if text.matches(#"how many (?:displays|monitors|screens) (?:are connected|do i have(?: connected)?)"#) {
      return .displays
    }
    if text.matches(#"(?:\#(what) (?:the |my )?(?:current |system |output )?volume(?: level)?|is (?:my |the )?(?:mac|sound|audio|output) muted)"#) {
      return .output
    }
    if let verb = text.fields(#"(mute|unmute) (?:my |the )?(?:mac|macbook|system audio|speakers|sound|audio|output)"#)?.first {
      return .mute(verb == "mute")
    }

    let level = #"(?:my |the )?(?:system |output )?(?:volume|sound)"#
    if let direction = text.fields(#"make \#(level) (?:a (?:little|bit) )?(quieter|louder)"#)?.first {
      return .changeVolume(direction == "quieter" ? -10 : 10)
    }
    let percent = #"(?: ?%| per ?cent)"#
    if let value = text.fields(#"(?:set|turn) \#(level) to (.+?)\#(percent)?"#)?.first {
      guard let number = SpokenNumber.value(value), (0...100).contains(number), number.rounded() == number else {
        throw AgentError(.invalidInput, "Say a whole percentage from zero to one hundred.")
      }
      return .setVolume(Int(number))
    }
    if let parts = text.fields(#"turn (up|down) \#(level)(?: by (.+?)\#(percent)?)?"#)
        ?? text.fields(#"turn \#(level) (up|down)(?: by (.+?)\#(percent)?)?"#)
        ?? text.fields(#"(raise|increase|lower|decrease) \#(level)(?: by (.+?)\#(percent)?)?"#) {
      let amount = parts.count == 1 ? 10 : SpokenNumber.count(parts[1], upTo: 100)
      guard let amount else {
        throw AgentError(.invalidInput, "Say how much to change the volume, such as “Turn down the volume by ten percent”.")
      }
      return .changeVolume(["up", "raise", "increase"].contains(parts[0]) ? amount : -amount)
    }
    return nil
  }

  var changesOutput: Bool {
    switch self {
    case .setVolume, .changeVolume, .mute: true
    default: false
    }
  }

  var preview: String {
    switch self {
    case .battery: "Check battery charge and power source on this Mac."
    case .systemVersion: "Check the version of macOS."
    case .displays: "Count the active displays on this Mac."
    case .output: "Check this Mac’s output volume and mute state."
    case .mute(let value): "\(value ? "Mute" : "Unmute") this Mac’s sound output."
    case .setVolume(let value): "Set the output volume to \(value)%. Leave mute unchanged."
    case .changeVolume(let value): "Turn the volume \(value > 0 ? "up" : "down") by \(value.magnitude) percentage points."
    }
  }
}

public struct SoundOutput: Decodable, Equatable, Sendable {
  public let id: UInt32
  public let volume: Int?
  public let muted: Bool?

  public init(id: UInt32, volume: Int?, muted: Bool?) {
    self.id = id
    self.volume = volume
    self.muted = muted
  }

  var description: String {
    let level = volume.map { "\($0)%" } ?? "volume unavailable"
    let mute = muted.map { $0 ? "muted" : "unmuted" } ?? "mute state unavailable"
    return "Sound output · \(level) · \(mute)"
  }

  func applying(_ request: DeviceRequest) throws -> Self {
    switch request {
    case .mute(let muted) where self.muted != nil:
      return Self(id: id, volume: volume, muted: muted)
    case .changeVolume(let delta) where (-100...100).contains(delta):
      if let volume, (0...100).contains(volume) {
        return try applying(.setVolume(min(max(volume + delta, 0), 100)))
      }
    case .setVolume(let level) where volume != nil && (0...100).contains(level):
      return Self(id: id, volume: level, muted: muted)
    default: break
    }
    throw AgentError(.unsupported, "The current audio output doesn’t support this change.")
  }
}

/// Compare the device and both settings after approval. Repeated verification
/// observes the output only, so a delayed device cannot receive two adjustments.
@MainActor public protocol DeviceControls: AnyObject {
  func report(_ question: DeviceRequest) throws -> String
  func soundOutput() throws -> SoundOutput
  func changeOutput(from current: SoundOutput, to target: SoundOutput) throws
}

extension DeviceControls {
  func prepareOutput(from current: SoundOutput, to target: SoundOutput) -> PreparedStep {
    PreparedStep(target: "Mac sound output", execute: {
      try self.changeOutput(from: current, to: target)
    }, check: {
      let observed = try self.soundOutput()
      guard observed.id == current.id else { throw AgentError.stale }
      return observed == target ? .verified : .pending
    })
  }
}
