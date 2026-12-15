import SwiftUI

struct AgentPromptOverlay: View {
  enum State: Equatable {
    case running(String)
    case response(AgentPromptSession.Event)
  }

  let state: State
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
      case .response(.approval(let target, let preview)):
        Label("Review agent action", systemImage: "hand.raised").fontWeight(.semibold)
        boundedContent {
          Text(verbatim: TerminalText.escapeControls(target)).fontWeight(.medium)
          Text(verbatim: TerminalText.escapeControls(preview, preservingLayout: true))
        }
        HStack {
          Spacer()
          Button("Cancel") { answer?(.approve(false)) }
          Button("Approve") { answer?(.approve(true)) }.buttonStyle(.borderedProminent)
        }
      case .response(.choose(let target, let labels)):
        Text("Which search box should I use?").fontWeight(.semibold)
        boundedContent {
          Text(verbatim: TerminalText.escapeControls(target)).foregroundStyle(.secondary)
          ForEach(labels.indices, id: \.self) { index in
            Button { answer?(.select(index)) } label: {
              Text(verbatim: TerminalText.escapeControls(labels[index])).frame(maxWidth: .infinity)
            }
          }
        }
        HStack {
          Spacer()
          Button("Cancel") { answer?(.select(nil)) }
        }
      case .response(.finished(let status, let message, let details)):
        HStack {
          Text(status == "success" ? "Agent result" : "Agent stopped").fontWeight(.semibold)
          Spacer()
          Button("Dismiss", action: cancel)
        }
        boundedContent {
          Text(verbatim: message)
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

  private func boundedContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    let rows = VStack(alignment: .leading, spacing: 6, content: content)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
    return ViewThatFits(in: .vertical) {
      rows
      ScrollView { rows }
    }
    .frame(maxHeight: 180)
  }
}
