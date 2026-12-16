import Core
import SwiftUI
import VoiceExamples

struct AgentRoutineSettings: View {
  @ObservedObject var store: AgentRoutineStore
  var shortcutEnabled = true
  let onBack: () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @ViewState private var sample = ""
  @ViewState private var topic: VoiceTopic?
  @ViewState private var draft = AgentRoutine()
  @ViewState private var original: AgentRoutine?
  @ViewState private var discarding = false
  @ViewState private var checking: String?
  @ViewState private var plan: String?
  @ViewState private var error: String?
  @ViewState private var deleting = false

  private var palette: DesktopWindowPalette { DesktopWindowPalette(colorScheme: colorScheme) }
  private var editing: Bool { original != nil }
  private var saved: AgentRoutine? { store.routines.first { $0.id == draft.id } }
  private let inset = WorkspaceDocumentStyle.cardContentInset

  private static let starters = [
    "What can I do here?", "Show numbers", "Open Notes and TextEdit side by side",
    "Start a timer for 20 minutes", "How much time is left on my timer?",
    "Take a note that we need more coffee", "Open the latest transcript", "Summarize my last meeting",
    "Show live transcribe", "Open Kbdcmd settings",
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        WorkspaceBackButton(title: editing ? "Voice commands" : "Settings", destination: editing ? "Voice commands" : "Settings") {
          if let original {
            if draft == original { leaveEditor() } else { discarding = true }
          } else {
            onBack()
          }
        }
        Divider().frame(height: 18)
        Text(editing ? (saved == nil ? "New routine" : "Edit routine") : "Voice commands")
          .font(.title2.weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if !editing {
          Button { edit(AgentRoutine(command: sample)) } label: { Label("New routine", systemImage: "plus") }
        }
      }
      ScrollViewReader { reader in
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            if editing { editor } else { library(reader) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.bottom, 24)
          .id("top")
        }
        .id(editing)
      }
    }
    .padding(.vertical, 12)
    .alert("Discard changes to this routine?", isPresented: $discarding) {
      Button("Discard", role: .destructive) { leaveEditor() }
      Button("Keep editing", role: .cancel) {}
    }
    .alert("Delete “\(saved?.name ?? "")”?", isPresented: $deleting) {
      Button("Delete", role: .destructive) {
        do { if let saved { try store.delete(saved) }; leaveEditor() }
        catch { self.error = error.localizedDescription }
      }
      Button("Cancel", role: .cancel) {}
    }
    .task(id: checking) {
      guard let checking else { return }
      do {
        let result = try await AgentPromptSession.preview(checking, routines: store.routines)
        guard !Task.isCancelled, self.checking == checking else { return }
        plan = result
      } catch {
        guard !Task.isCancelled, self.checking == checking else { return }
        self.error = error.localizedDescription
      }
      self.checking = nil
    }
  }

  @ViewBuilder private func library(_ reader: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if shortcutEnabled {
        Text("Hold \(TranscribeShortcut.agentPrompt.label) and ask “What can I do here?”").fontWeight(.semibold)
      } else {
        Text("Enable “Dictate agent commands” under Dictation to use \(TranscribeShortcut.agentPrompt.label).").fontWeight(.semibold)
      }
      Text("Say “Preview” before a command to check it first, or type it below. Nothing runs in a preview.")
        .foregroundStyle(palette.secondaryText)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, inset)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        WorkspaceTextField("Try a command or “Run” followed by a routine name",
          text: Binding(get: { sample }, set: { sample = $0; clearPreview() }))
          .accessibilityLabel("Try a command")
          .onSubmit { previewSample() }
        if checking != nil { ProgressView().controlSize(.small) }
        Button("Preview") { previewSample() }
          .disabled(checking != nil || sample.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      previewResult
    }
    .padding(.horizontal, inset)
    if !store.routines.isEmpty {
      group("My routines") {
        ForEach(store.routines) { routine in
          if routine != store.routines.first { WorkspaceDocumentStyle.rowDivider }
          row("Run " + routine.name, detail: routine.command, action: "Edit…") { edit(routine) }
        }
      }
    }
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        WorkspaceDocumentStyle.groupHeading(Text("Try saying"))
        Spacer()
        Picker("Examples", selection: $topic) {
          Text("Everyday").tag(VoiceTopic?.none)
          ForEach(VoiceTopic.allCases, id: \.self) { item in
            Text(item.title).tag(Optional(item))
          }
        }
        .labelsHidden()
        .fixedSize()
      }
      .padding(.trailing, inset)
      Text(topic?.hint ?? "After “Show numbers”, hold the shortcut again and say “Click number two”.")
        .font(.subheadline)
        .foregroundStyle(palette.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, inset)
      let examples = topic?.examples ?? Self.starters
      VStack(alignment: .leading, spacing: 0) {
        ForEach(examples, id: \.self) { task in
          if task != examples.first { WorkspaceDocumentStyle.rowDivider }
          row(task, action: "Try") {
            clearPreview()
            sample = task
            previewSample()
            reader.scrollTo("top", anchor: .top)
          }
        }
      }
      .background(palette.insetFill, in: RoundedRectangle(cornerRadius: 12))
    }
  }

  private func previewSample() {
    guard checking == nil, !sample.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    clearPreview()
    checking = sample
  }

  @ViewBuilder private var previewResult: some View {
    if let plan {
      WorkspaceDivider()
      Text("Preview · Nothing ran").fontWeight(.semibold)
      Text(verbatim: plan).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    if let error {
      Text(verbatim: error).foregroundStyle(palette.destructiveText).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var editor: some View {
    group("What you say") {
      HStack(spacing: 8) {
        Text("Run").fontWeight(.semibold)
        WorkspaceTextField("Writing setup", text: $draft.name).accessibilityLabel("Routine name")
      }
      .padding(inset)
    }
    group("What Kbdcmd does") {
      VStack(alignment: .leading, spacing: 10) {
        TextField("Open Notes and TextEdit side by side", text: $draft.command, axis: .vertical)
          .lineLimit(2...5)
          .autocorrectionDisabled()
          .accessibilityLabel("Command")
          .onChange(of: draft.command) { clearPreview() }
        Text("Name the apps in your command. Kbdcmd saves this text on your Mac and checks each step again when you run it.")
          .font(.subheadline)
          .foregroundStyle(palette.secondaryText)
        previewResult
        if !draft.name.isEmpty, !draft.command.isEmpty, let issue = draft.issue(in: store.routines) {
          Text(verbatim: issue).foregroundStyle(palette.destructiveText)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(inset)
    }
    HStack {
      if saved != nil {
        Button("Delete…", role: .destructive) { deleting = true }
      }
      Spacer()
      if checking != nil { ProgressView().controlSize(.small) }
      Button("Preview") { clearPreview(); checking = draft.command }
        .disabled(checking != nil || draft.command.trimmingCharacters(in: .whitespaces).isEmpty)
      Button("Save") {
        do { try store.save(draft); leaveEditor() }
        catch { self.error = error.localizedDescription }
      }
      .disabled(draft == saved || draft.issue(in: store.routines) != nil)
      .buttonStyle(.borderedProminent)
    }
    .padding(.horizontal, inset)
  }

  private func row(_ title: String, detail: String? = nil, action: String, perform: @escaping () -> Void) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: title).fontWeight(.medium)
        if let detail { Text(verbatim: detail).font(.subheadline).foregroundStyle(palette.secondaryText).lineLimit(2) }
      }
      Spacer()
      Button(action, action: perform).fixedSize().accessibilityLabel(action + " " + title)
    }
    .padding(.horizontal, inset)
    .padding(.vertical, 9)
  }

  private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      WorkspaceDocumentStyle.groupHeading(Text(verbatim: title))
      VStack(alignment: .leading, spacing: 0, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.insetFill, in: RoundedRectangle(cornerRadius: 12))
    }
  }

  private func edit(_ entry: AgentRoutine) {
    clearPreview()
    draft = entry
    original = entry
  }

  private func clearPreview() {
    checking = nil
    plan = nil
    error = nil
  }

  private func leaveEditor() {
    clearPreview()
    draft = AgentRoutine()
    original = nil
  }
}
