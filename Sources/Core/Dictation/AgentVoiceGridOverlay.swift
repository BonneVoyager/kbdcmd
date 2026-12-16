import AppKit
import SwiftUI

/// A temporary, click-through guide. It neither takes focus nor reads pixels.
/// Like DictationOverlayController, it lives on the key listener's main queue.
final class AgentVoiceGridOverlay {
  private var presentation: (grid: AgentVoiceGrid, source: AgentPromptSource, panel: NSPanel, numbered: Bool)?
  private var expiry: Task<Void, Never>?

  var isVisible: Bool { presentation != nil }

  var isNumbered: Bool { presentation?.numbered == true }

  func hideNumbers() {
    if isNumbered { hide() }
  }

  @MainActor func showNumbers(_ frames: [CGRect?], source: AgentPromptSource) {
    hide()
    guard let window = source.telegramFrame, let grid = AgentVoiceGrid(window: window) else { return }
    let numbers = grid.badges(for: frames)
    if !numbers.isEmpty { show(grid, source: source, badges: numbers) }
  }

  func hide() {
    expiry?.cancel()
    expiry = nil
    presentation?.panel.orderOut(nil)
    presentation = nil
  }

  /// Only a choice goes to the helper. Zoom and dismissal remain local.
  @MainActor func handle(_ command: AgentVoiceGrid.Command, source: AgentPromptSource?) throws -> AgentVoiceGrid? {
    if command == .hide { hide(); return nil }
    guard let source, let frame = source.telegramFrame else {
      hide()
      throw AgentRoutineError("Open Telegram for macOS and say “Show grid” in its main window.")
    }
    let next: AgentVoiceGrid?
    if command == .show {
      next = AgentVoiceGrid(window: frame)
    } else {
      guard let current = presentation, !current.numbered,
            current.source.isSameWindow(as: source), current.grid.window == frame else {
        hide()
        throw AgentRoutineError("Say “Show grid” in this Telegram window first.")
      }
      switch command {
      case .select(_, let action):
        if action == .press || action == .menu { hide() }
        return current.grid
      case .zoom(let number): next = current.grid.zoomed(into: number)
      case .out: next = current.grid.parent ?? current.grid
      default: return nil
      }
    }
    guard let next else { throw AgentRoutineError("At the closest zoom. Say “Click cell” and a number.") }
    show(next, source: source)
    return nil
  }

  @MainActor private func show(
    _ grid: AgentVoiceGrid, source: AgentPromptSource, badges: [AgentVoiceGrid.Badge] = []
  ) {
    hide()
    guard let primary = NSScreen.screens.first else { return }
    let bounds = CGRect(x: grid.region.minX, y: primary.frame.maxY - grid.region.maxY,
                        width: grid.region.width, height: grid.region.height)
    let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.hasShadow = false
    panel.level = .floating
    panel.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
    if badges.isEmpty {
      panel.contentView = NSHostingView(rootView: AgentVoiceGridView())
    } else {
      panel.contentView = NSHostingView(rootView: AgentVoiceNumbersView(badges: badges))
    }
    panel.setFrame(bounds, display: true)
    presentation = (grid, source, panel, !badges.isEmpty)
    panel.orderFrontRegardless()
    expiry = Task { @MainActor [weak self] in
      let deadline = ContinuousClock.now.advanced(by: .seconds(badges.isEmpty ? 45 : AgentButtonOffer.lifetime))
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        guard !Task.isCancelled else { return }
        guard .now < deadline, source.isSameWindow(as: AgentPromptSource.capture()), source.telegramFrame == grid.window else {
          self?.hide()
          return
        }
      }
    }
  }
}

private extension AgentPromptSource {
  var telegramFrame: CGRect? {
    guard NSRunningApplication(processIdentifier: processID)?.bundleIdentifier == "ru.keepcoder.Telegram",
          let window, window.get(Ax.roleAttr) == kAXWindowRole, window.get(Ax.modalAttr) != true,
          window.get(Ax.minimizedAttr) != true, let origin = window.get(Ax.topLeftCornerAttr),
          let size = window.get(Ax.sizeAttr) else { return nil }
    return CGRect(origin: origin, size: size)
  }
}

struct AgentVoiceNumbersView: View {
  let badges: [AgentVoiceGrid.Badge]

  var body: some View {
    GeometryReader { _ in
      ForEach(badges, id: \.number) { badge in
        Text(verbatim: String(badge.number))
          .font(.system(size: 12, weight: .bold, design: .rounded))
          .frame(width: 21, height: 21)
          .foregroundStyle(.white)
          .background(Color(red: 0.04, green: 0.29, blue: 0.69), in: Circle())
          .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
          .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
          .position(badge.center)
      }
    }
    .accessibilityHidden(true)
  }
}

struct AgentVoiceGridView: View {
  var body: some View {
    GeometryReader { bounds in
      let width = bounds.size.width / 3, height = bounds.size.height / 3
      let compact = min(width, height) < 58
      let tiny = min(width, height) < 30
      let badge: CGFloat = tiny ? 9 : compact ? 14 : 23
      ZStack(alignment: .topLeading) {
        ForEach(0..<9, id: \.self) { i in
          ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(.black.opacity(0.55), lineWidth: 1.5)
            Rectangle().strokeBorder(.white.opacity(0.9), lineWidth: 0.7)
            Text(verbatim: String(i + 1))
              .font(.system(size: tiny ? 7 : compact ? 10 : 14, weight: .semibold, design: .rounded))
              .frame(width: badge, height: badge)
              .foregroundStyle(.white)
              .background(Color(red: 0.04, green: 0.29, blue: 0.69), in: Circle())
              .overlay(Circle().strokeBorder(.white, lineWidth: tiny ? 0.5 : 1))
              .padding(tiny ? 0 : compact ? 1 : 7)
            Circle().fill(.white).overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
              .frame(width: tiny ? 4 : compact ? 5 : 8, height: tiny ? 4 : compact ? 5 : 8)
              .position(x: width / 2, y: height / 2)
          }
          .frame(width: width, height: height)
          .offset(x: CGFloat(i % 3) * width, y: CGFloat(i / 3) * height)
        }
        if bounds.size.width > 410 && bounds.size.height > 180 {
          Text("⌃⇧Space   ·   Zoom five   ·   Click cell five   ·   Hide grid")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(0.82), in: Capsule())
            .position(x: bounds.size.width / 2, y: bounds.size.height - 21)
        }
      }
      .frame(width: bounds.size.width, height: bounds.size.height, alignment: .topLeading)
    }
    .accessibilityHidden(true)
  }
}
