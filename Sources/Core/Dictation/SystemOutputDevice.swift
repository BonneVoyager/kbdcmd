import AudioToolbox
import CoreAudio
import Foundation

/// A snapshot of the device identity. A Bluetooth switch must never redirect
/// a pending mute, restore or volume operation to the new output.
package struct SystemOutputDevice {
  package let id: AudioDeviceID

  package static var current: Self? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
          id != kAudioObjectUnknown else { return nil }
    return Self(id: id)
  }

  package var muted: Bool? {
    read(kAudioDevicePropertyMute, into: UInt32.zero).map { $0 != 0 }
  }

  package var volume: Int? {
    guard let level = read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, into: Float32.zero),
          (0...1).contains(level) else { return nil }
    return Int((level * 100).rounded())
  }

  package func setMuted(_ muted: Bool) -> Bool {
    write(kAudioDevicePropertyMute, value: UInt32(muted ? 1 : 0))
  }

  package func setVolume(_ percent: Int) -> Bool {
    (0...100).contains(percent) && write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, value: Float32(percent) / 100)
  }

  private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                               mElement: kAudioObjectPropertyElementMain)
  }

  private func read<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, into initial: Value) -> Value? {
    var address = address(selector)
    guard AudioObjectHasProperty(id, &address) else { return nil }
    var value = initial
    var size = UInt32(MemoryLayout<Value>.size)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
          size == MemoryLayout<Value>.size else { return nil }
    return value
  }

  private func write<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, value: Value) -> Bool {
    var address = address(selector)
    var settable = DarwinBoolean(false)
    guard AudioObjectHasProperty(id, &address), AudioObjectIsPropertySettable(id, &address, &settable) == noErr,
          settable.boolValue else { return false }
    var value = value
    return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value) == noErr
  }
}
