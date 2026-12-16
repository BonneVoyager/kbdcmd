import AppKit
import Core
import SwiftUI

/// The deadline lives in the menu app, so the short-lived helper can exit.
/// Only wake at the deadline. The menu shows the end time without polling.
@MainActor final class AgentTimer: ObservableObject {
  @Published private(set) var countdown = AgentCountdown()
  private var wakeup: Task<Void, Never>?
  private let meeting: MeetingTranscription

  init(meeting: MeetingTranscription) { self.meeting = meeting }

  @discardableResult func perform(_ command: AgentTimerCommand) throws -> String {
    let previous = countdown.deadline
    let response = try countdown.perform(command, at: .now)
    if previous != countdown.deadline {
      wakeup?.cancel()
      if let end = countdown.deadline {
        wakeup = Task { [weak self] in
          do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
          guard let self, self.countdown.deadline == end, self.countdown.finishIfDue(at: .now) else { return }
          if self.meeting.phase == .idle && !DictationController.shared.isEngaged { NSSound.beep() }
        }
      }
    }
    return response
  }
}

struct AgentTimerMenu: View {
  @ObservedObject var timer: AgentTimer

  var body: some View {
    if timer.countdown.state != .idle {
      Divider()
      switch timer.countdown.state {
      case .running(let deadline):
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let date = Date().addingTimeInterval(Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
        Text("Timer ends at \(date.formatted(date: .omitted, time: .standard))")
        Button("Pause Timer") { _ = try? timer.perform(.pause) }
      case .paused(let remaining):
        Text("Timer paused · \(AgentCountdown.label(remaining))")
        Button("Resume Timer") { _ = try? timer.perform(.resume) }
      case .finished: Text("Time’s up")
      case .idle: EmptyView()
      }
      Button(timer.countdown.state == .finished ? "Dismiss Timer" : "Cancel Timer") { _ = try? timer.perform(.cancel) }
    }
  }
}
