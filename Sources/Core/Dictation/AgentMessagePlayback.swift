import AVFoundation
import NaturalLanguage

/// One explicitly approved message read. A new recording, dismissal, or
/// change of foreground application releases the synthesizer and its text.
/// Like DictationOverlayController, all state belongs to the main queue.
/// A delegate completion can come from another queue and must hop back.
final class AgentMessagePlayback: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
  private let synthesizer = AVSpeechSynthesizer()
  private var onEnd: (() -> Void)?

  func play(_ lines: [String], onEnd: @escaping () -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    self.onEnd = onEnd
    let text = lines.joined(separator: "\n")
    let speech = AVSpeechUtterance(string: text)
    if let language = NLLanguageRecognizer.dominantLanguage(for: text) {
      speech.voice = AVSpeechSynthesisVoice(language: language.rawValue)
    }
    synthesizer.delegate = self
    synthesizer.speak(speech)
  }

  func stop() {
    dispatchPrecondition(condition: .onQueue(.main))
    onEnd = nil
    synthesizer.delegate = nil
    synthesizer.stopSpeaking(at: .immediate)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    DispatchQueue.main.async { [weak self] in self?.onEnd?() }
  }
}
