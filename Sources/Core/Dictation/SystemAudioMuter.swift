import CoreAudio
import Foundation

/// Temporarily mutes the default system output and restores the mute state that
/// was in effect before dictation began.
final class SystemAudioMuter {
  static let shared = SystemAudioMuter()

  private struct SavedState {
    let device: SystemOutputDevice
    let wasMuted: Bool
  }

  private var savedState: SavedState?
  private var lock = os_unfair_lock_s()

  private init() {}

  /// Returns true when the output is muted (including when it was already
  /// muted), and false when the current output device does not support mute.
  @discardableResult
  func mute() -> Bool {
    os_unfair_lock_lock(&lock)
    defer { os_unfair_lock_unlock(&lock) }

    if savedState != nil {
      return true
    }

    guard let device = SystemOutputDevice.current, let wasMuted = device.muted else {
      return false
    }

    if !wasMuted, !device.setMuted(true) {
      return false
    }
    savedState = SavedState(device: device, wasMuted: wasMuted)
    return true
  }

  func restore() {
    os_unfair_lock_lock(&lock)
    defer { os_unfair_lock_unlock(&lock) }

    guard let savedState else { return }
    self.savedState = nil
    _ = savedState.device.setMuted(savedState.wasMuted)
  }
}
