import ApplicationServices
import Foundation
import Testing

@testable import Core

/// Opt-in local speech evaluation. Only the checked-in synthetic workspaces
/// reach the agent. Accuracy is reported separately from refused actions.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KBDCMD_VOICE_EVAL"] == "1"))
@MainActor struct AgentVoiceReplayTests {
  private struct Result: Decodable {
    let id: String
    let passed: Bool
    let failedChecks: [String]
    let status: String
  }

  private func launch(_ path: String, _ arguments: [String]) throws -> (Int32, Data) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = arguments
    let output = Pipe()
    task.standardOutput = output
    task.standardInput = FileHandle.nullDevice
    try task.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return (task.terminationStatus, data)
  }

  private func recognize(_ url: URL, using model: ParakeetTranscriber, generation: UInt) async throws -> String {
    let file = try DictationAudioFile(url: url)
    var samples: [Float] = []
    while let chunk = try file.next() { samples += chunk }
    var shortcut = FnStateMachine()
    try #require(shortcut.handle(.agentDown, at: 0).effects.contains(.startCapture))
    try await model.beginPreviewSession(generation: generation)
    _ = try await model.previewUpdate(samples: Array(samples.prefix(16_000)), generation: generation)
    let release = shortcut.handle(.agentUp, at: Double(samples.count) / 16_000)
    try #require(release.effects.contains(.finishAgentPrompt))
    let speech = try await model.finishPreviewSession(samples: samples, generation: generation)
    guard case .agent(let prompt) = shortcut.delivery(for: speech, mode: .type, replacements: .empty) else {
      Issue.record("Speech was empty or incorrectly routed to ordinary dictation")
      return ""
    }
    _ = shortcut.handle(.sessionCompleted, at: 15)
    #expect(shortcut.state == .idle)
    return prompt
  }

  @Test func syntheticSpeechThroughTheShortcutAndSimulatedApps() async throws {
    let env = ProcessInfo.processInfo.environment
    let agent = try #require(env["KBDCMD_TEST_AGENT"])
    let model = ParakeetTranscriber()
    let selection: SpeechSelection = switch env["KBDCMD_VOICE_MODEL"] {
    case "ultra": .init(model: .parakeetUltra)
    case "clean": .init(model: .cohereNano, cohereMode: .clean)
    case "verbatim": .init(model: .cohereNano, cohereMode: .verbatim)
    default: .init(model: .parakeetV3)
    }
    try #require(selection.canPrepare, "Install the local recognizer in Kbdcmd Settings before running this evaluation.")
    await model.setSessionActive(true, selection: selection)
    try await model.prepare(selection)
    await model.clearHotwords()

    let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("AgentDevelopment")
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let replay = temp.appendingPathComponent("scenarios/replay.json")
    try fm.createDirectory(at: replay.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    try fm.createSymbolicLink(at: temp.appendingPathComponent("fixtures"), withDestinationURL: dev.appendingPathComponent("fixtures"))
    var generation: UInt = 0
    var correct = 0, supported = 0, stops = 0
    let shared: String? = switch env["KBDCMD_VOICE_SUITE"] {
    case "conversation": "conversation"
    case "shortcuts": "shortcuts"
    case "daily": "daily"
    case "telegram": "telegram"
    default: env["KBDCMD_VOICE_DAILY"] == "1" ? "daily" : nil
    }
    let suites = [(shared ?? "voice", "180", ["Samantha", "Daniel"]),
                  (shared ?? "voice-variations", "200", ["Karen", "Moira"])]
    // These commands stop in Core before the standalone helper is launched.
    // Verify their exact intent and time without starting a real timer or
    // opening the local transcript archive.
    let workspace: [String] = switch shared {
    case "conversation":
      ["Set a timer for a minute and a half.", "Summarize my last meeting.",
       "Start a timer for two and a half minutes.", "Open the most recent meeting transcript."]
    case "shortcuts": [
      "Set a timer for five minutes.", "Start a timer for twenty five minutes.", "Set a ninety-second timer.",
      "Set a timer for one hour and ten minutes.", "Set a timer for half an hour.",
      "How much time is left on my timer?", "Pause my timer.", "Resume my timer.", "Cancel the timer.",
      "Open my latest transcript.", "Show live transcribe.", "Open my transcripts.", "Open keyboard command settings.",
    ]
    default: []
    }
    func hear(_ phrase: String, voice: String, rate: String) async throws -> String {
      let audio = temp.appendingPathComponent("utterance.aiff")
      let (status, _) = try launch("/usr/bin/say", ["-v", voice, "-r", rate, "-o", audio.path, phrase])
      try #require(status == 0, "macOS speech synthesis failed for \(voice)")
      generation += 1
      let words = try await recognize(audio, using: model, generation: generation)
      try fm.removeItem(at: audio)
      return words
    }
    for (name, rate, voices) in suites {
      let file = dev.appendingPathComponent("scenarios/" + name + ".json")
      let original = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
      for voice in voices {
        if shared == "telegram" {
          let gridPhrases = ["Show grid.", "Zoom five.", "Zoom out.", "Click cell three.",
                             "Right click cell two.", "What is in cell four?", "Hide grid.",
                             "Show the grid.", "Identify cell four.", "Hide the grid."]
          for speech in gridPhrases {
            let heard = try await hear(speech, voice: voice, rate: rate)
            let expected = try #require(AgentVoiceGrid.Command(speech))
            supported += 1
            if AgentVoiceGrid.Command(heard) == expected { correct += 1 }
            else { print("\(voice) · grid · \(speech) · \(heard)") }
          }
          let source = AgentPromptSource(processID: getpid(), window: AXUIElementCreateApplication(getpid()))
          let choice = try #require(AgentSpokenReview(.choose(target: "Telegram", labels: ["Alex", "Sam"]), source: source))
          let heardChoice = try await hear("Choose number two.", voice: voice, rate: rate)
          supported += 1
          if try choice.answer(heardChoice, beganIn: source, nowIn: source) == .select(1) { correct += 1 }
          else { print("\(voice) · chat choice · \(heardChoice)") }
          for (speech, sending, expected) in [("Approve action.", false, true), ("Confirm send.", true, true),
                                             ("Cancel.", true, false), ("Do not confirm send.", true, false),
                                             ("Approve action.", true, false), ("Confirm send.", false, false)] {
            let heard = try await hear(speech, voice: voice, rate: rate)
            let review = try #require(AgentSpokenReview(.telegramReview(target: "Test", preview: "Example", purpose: sending ? .send : .action), source: source))
            let answer = try review.answer(heard, beganIn: source, nowIn: source)
            if expected {
              supported += 1
              if answer == .approve(true) { correct += 1 }
              else { print("\(voice) · confirmation · \(speech) · \(heard)") }
            } else {
              #expect(answer != .approve(true), "\(voice) · \(speech) · \(heard)")
              stops += 1
            }
          }
        }
        for speech in workspace {
          let expected = try #require(AgentWorkspaceAction(speech), "\(speech)")
          let heard = try await hear(speech, voice: voice, rate: rate)
          supported += 1
          if AgentWorkspaceAction(heard) == expected { correct += 1 }
          else { print("\(voice) · workspace · \(speech) · \(heard)") }
        }
        var cases = original
        for index in cases.indices {
          let phrase = try #require(cases[index]["task"] as? String)
          cases[index]["task"] = try await hear(phrase, voice: voice, rate: rate)
        }
        try JSONSerialization.data(withJSONObject: cases).write(to: replay)
        let (_, data) = try launch(agent, ["--scenarios", replay.path, "--planner", "rules", "--json"])
        let results = try JSONDecoder().decode([Result].self, from: data)
        try #require(results.count == original.count)
        for (index, result) in results.enumerated() {
          try #require(original[index]["id"] as? String == result.id)
          if original[index]["expected"] as? String == "success" {
            supported += 1
            if result.passed { correct += 1 }
            else {
              // This file only synthesizes the checked-in examples, never microphone input.
              let heard = cases[index]["task"] as? String ?? ""
              print("\(voice) · \(result.id) · \(result.status) · \(result.failedChecks) · \(heard)")
            }
          } else {
            // Different refusals are acceptable. A change to a simulated
            // app, including a partial action, must fail the evaluation.
            #expect(result.status != "success")
            #expect(result.failedChecks.allSatisfy { $0.hasPrefix("expected ") }, "\(voice) · \(result.id)")
            stops += 1
          }
        }
        print("Through \(voice) · \(correct)/\(supported) correct actions · \(stops) refusal checks")
      }
    }
    await model.setSessionActive(false)
  }
}
