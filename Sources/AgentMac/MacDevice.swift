import AppKit
import Foundation
import IOKit.ps
import AgentKit
import Core

extension MacComputer: DeviceControls {
  public var deviceControls: (any DeviceControls)? { self }

  public func report(_ question: DeviceRequest) throws -> String {
    switch question {
    case .battery:
      guard let report = Self.batteryReport() else {
        throw AgentError(.unsupported, "This Mac didn’t report an internal battery.")
      }
      return report
    case .systemVersion:
      let version = ProcessInfo.processInfo.operatingSystemVersion
      return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    case .displays: return "Active displays · \(NSScreen.screens.count)"
    default: throw AgentError.stale
    }
  }

  private static func batteryReport() -> String? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
      guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
            values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let power = values[kIOPSCurrentCapacityKey] as? Double,
            let capacity = values[kIOPSMaxCapacityKey] as? Double,
            capacity > 0, (0...capacity).contains(power) else { continue }
      let charge = Int((100 * power / capacity).rounded())
      let ac = values[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
      let status = values[kIOPSIsChargingKey] as? Bool == true ? "charging"
        : (ac ? "plugged in, not charging" : "on battery")
      return "Battery · \(charge)% · \(status)"
    }
    return nil
  }

  public func soundOutput() throws -> SoundOutput {
    guard let output = SystemOutputDevice.current else { throw AgentError.stale }
    let snapshot = SoundOutput(id: output.id, volume: output.volume, muted: output.muted)
    guard snapshot.volume != nil || snapshot.muted != nil else {
      throw AgentError(.unsupported, "The current audio output doesn’t expose its volume or mute state.")
    }
    return snapshot
  }

  public func changeOutput(from current: SoundOutput, to target: SoundOutput) throws {
    guard let output = SystemOutputDevice.current, output.id == current.id, current.id == target.id,
          try soundOutput() == current else {
      throw AgentError.stale
    }
    let applied: Bool
    if current.muted != target.muted, let mute = target.muted, current.volume == target.volume {
      applied = output.setMuted(mute)
    } else if current.volume != target.volume, let percent = target.volume, current.muted == target.muted {
      applied = output.setVolume(percent)
    } else { throw AgentError.stale }
    guard applied else {
      throw AgentError(.unsupported, "This output doesn’t allow Kbdcmd to change that setting.")
    }
  }
}
