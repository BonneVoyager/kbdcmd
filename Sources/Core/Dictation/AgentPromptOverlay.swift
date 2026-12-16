import SwiftUI

struct AgentPromptOverlay: View {
  enum State: Equatable {
    case running(String)
    case response(AgentPromptSession.Event)
  }

  let state: State
  let recognizedText: String
  let cancel: @MainActor () -> Void
  let answer: (@MainActor (AgentPromptSession.Answer) -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch state {
      case .running(let prompt):
        HStack {
          ProgressView().controlSize(.small)
          Text("Running command…").fontWeight(.semibold)
          Spacer()
          Button("Cancel", action: cancel)
        }
        Text(verbatim: prompt).foregroundStyle(.secondary).lineLimit(2)
      case .response(.readAloud(let title, let lines)):
        HStack {
          Label(title, systemImage: "speaker.wave.2").fontWeight(.semibold).lineLimit(1)
          Spacer()
          Button("Stop", action: cancel)
        }
        boundedContent { Text(verbatim: lines.joined(separator: "\n")) }
      case .response(.buttons(let title, let labels, _)):
        HStack {
          Text(verbatim: title).fontWeight(.semibold).lineLimit(1)
          Spacer()
          Button("Dismiss", action: cancel)
        }
        boundedContent {
          ForEach(labels.indices, id: \.self) { index in
            HStack(spacing: 10) {
              Text(verbatim: "\(index + 1)").font(.body.monospacedDigit().weight(.medium))
                .foregroundStyle(Color.accentColor).frame(width: 24)
              Text(verbatim: labels[index])
            }
          }
        }
        Text("Hold ⌃⇧Space and say “Click number one”.").foregroundStyle(.secondary)
      case .response(.approval(let target, let preview)):
        Label("Review agent action", systemImage: "hand.raised").fontWeight(.semibold)
        boundedContent {
          if !recognizedText.isEmpty {
            Text(verbatim: "I heard “\(recognizedText)”").foregroundStyle(.secondary)
          }
          Text(verbatim: TerminalText.escapeControls(target)).fontWeight(.medium)
          Text(verbatim: TerminalText.escapeControls(preview, preservingLayout: true))
        }
        reviewActions
      case .response(.telegramReview(let target, let preview, let purpose)):
        let title = switch purpose {
        case .launch: "Open Telegram?"
        case .action: "Review Telegram action"
        case .send: "Send Telegram message?"
        }
        Label(title, systemImage: purpose == .send ? "paperplane" : "hand.raised")
          .fontWeight(.semibold)
        // Keep the destination outside the scrolling message, even for
        // a long draft or a retake with a different recognition result.
        Text(verbatim: TerminalText.escapeControls(target)).fontWeight(.medium)
          .fixedSize(horizontal: false, vertical: true)
        boundedContent(maxHeight: 136) {
          Text(verbatim: TerminalText.escapeControls(preview, preservingLayout: true))
        }
        reviewActions
      case .response(.choose(let target, let labels)):
        Text(target.hasPrefix("Telegram · ") ? "Which chat should I open?" : "Which search box should I use?")
          .fontWeight(.semibold)
        boundedContent {
          Text(verbatim: TerminalText.escapeControls(target)).foregroundStyle(.secondary)
          ForEach(labels.indices, id: \.self) { index in
            Button { answer?(.select(index)) } label: {
              HStack(spacing: 8) {
                Text(verbatim: "\(index + 1)").foregroundStyle(.secondary).monospacedDigit()
                Text(verbatim: TerminalText.escapeControls(labels[index])).frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }
        }
        HStack {
          retryHint
          Spacer()
          Button("Cancel") { answer?(.select(nil)) }
        }
      case .response(.finished(let status, let message, let details)):
        HStack {
          Text(status == "preview" ? "Preview · Nothing ran" : (status == "success" ? "Agent result" : "Agent stopped"))
            .fontWeight(.semibold)
          Spacer()
          Button("Dismiss", action: cancel)
        }
        boundedContent {
          Text(verbatim: message)
          if !recognizedText.isEmpty {
            Text(verbatim: "“\(recognizedText)”").foregroundStyle(.secondary).lineLimit(2)
          }
          if !details.isEmpty {
            Text(verbatim: details.joined(separator: "\n")).foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var isSending: Bool {
    if case .response(.telegramReview(_, _, .send)) = state { return true }
    return false
  }

  private var reviewActions: some View {
    HStack {
      retryHint
      Spacer()
      Button("Cancel") { answer?(.approve(false)) }
      Button(isSending ? "Send" : "Approve") { answer?(.approve(true)) }.buttonStyle(.borderedProminent)
    }
  }

  private var retryHint: some View {
    let hint = switch state {
    case .response(.telegramReview): isSending ? "Say “Confirm send”" : "Say “Approve action”"
    case .response(.choose): "Say “Choose one”"
    default: "Say it again"
    }
    return Text(verbatim: "⌃⇧Space · " + hint)
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func boundedContent<Content: View>(maxHeight: CGFloat = 180, @ViewBuilder _ content: () -> Content) -> some View {
    let rows = VStack(alignment: .leading, spacing: 6, content: content)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
    return ViewThatFits(in: .vertical) {
      rows
      ScrollView { rows }
    }
    .frame(maxHeight: maxHeight)
  }
}
