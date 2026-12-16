import AppKit
import ApplicationServices
import AgentKit
import Core

extension ApplicationView {
  func setFullScreen(_ enabled: Bool) throws -> PreparedStep {
    let target = try window()
    guard !process.isHidden, target.get(Ax.subroleAttr) == kAXStandardWindowSubrole,
          let original = target.get(Ax.isFullscreenAttr),
          original == enabled || target.writable("AXFullScreen") else {
      throw AgentError(.unsupported, "This window doesn’t expose a full screen control. Try “Maximize this window”.")
    }
    return PreparedStep(target: app.approvalName) {
      try recheck(target, frontmost: false)
      guard !process.isHidden, target.get(Ax.isFullscreenAttr) == original else { throw AgentError.stale }
      if original == enabled { return }
      guard target.writable("AXFullScreen"), target.set(Ax.isFullscreenAttr, enabled) else {
        throw AgentError(.verificationFailed, "The window didn’t accept the full screen request.")
      }
    } check: {
      try Task.checkCancellation()
      try MacComputer.requireAccessibility()
      guard !process.isTerminated, target.belongs(to: process.processIdentifier) else { throw AgentError.stale }
      return target.get(Ax.isFullscreenAttr) == enabled ? .verified : .pending
    }
  }

  func setMinimized(_ minimized: Bool) throws -> PreparedStep {
    func checkApp() throws {
      try Task.checkCancellation()
      try MacComputer.requireAccessibility()
      guard !process.isHidden, !process.isTerminated, try app.running(at: app.bundle()) == process else {
        throw AgentError.stale
      }
    }

    func resolve() throws -> AXUIElement {
      try checkApp()
      if minimized { return try window() }
      let windows = try root.uniqueElements(kAXWindowsAttribute, limit: 64, unavailable: "Couldn’t check every window.")
      var candidates: [AXUIElement] = []
      for item in windows {
        guard item.belongs(to: process.processIdentifier), item.get(Ax.roleAttr) == kAXWindowRole,
              item.get(Ax.modalAttr) != true, let kind = item.get(Ax.subroleAttr),
              kind != kAXDialogSubrole, kind != kAXSystemDialogSubrole else { throw AgentError.stale }
        guard kind == kAXStandardWindowSubrole else { continue }
        guard let value = item.get(Ax.minimizedAttr) else { throw AgentError.stale }
        if value { candidates.append(item) }
      }
      guard let target = candidates.first else { throw AgentError(.unsupported, "No minimized \(app.rawValue) window found.") }
      guard candidates.count == 1 else {
        throw AgentError(.ambiguousTarget, "\(app.rawValue) has several minimized windows. Restore the one you want from the Dock.")
      }
      return target
    }

    let target = try resolve()
    func eligible() -> Bool {
      target.get(Ax.subroleAttr) == kAXStandardWindowSubrole && target.get(Ax.isFullscreenAttr) != true
        && target.get(Ax.minimizedAttr) == !minimized && target.writable(kAXMinimizedAttribute)
    }
    guard eligible() else { throw AgentError(.unsupported, "Choose a regular window outside full screen.") }
    return PreparedStep(target: app.approvalName) {
      guard try resolve() == target, eligible() else { throw AgentError.stale }
      guard target.set(Ax.minimizedAttr, minimized) else {
        throw AgentError(.verificationFailed, "The window did not accept the requested change.")
      }
    } check: {
      // The focused window may have changed as a result of minimizing.
      try checkApp()
      guard target.belongs(to: process.processIdentifier) else { throw AgentError.stale }
      return target.get(Ax.minimizedAttr) == minimized ? .verified : .pending
    }
  }

  func arrangeWindow(_ layout: WindowLayout, mainDisplay: Bool) throws -> PreparedStep {
    let target = try window()
    guard !process.isHidden, target.get(Ax.isFullscreenAttr) != true,
          let original = target.windowFrame else {
      throw AgentError(.unsupported, "Show a regular window in \(app.rawValue) and exit full screen first.")
    }
    let screens = NSScreen.screens
    guard let primary = screens.first else { throw AgentError.stale }
    // AppKit measures up from the bottom. AX measures down from the top of display one.
    func visibleArea(_ screen: NSScreen) -> CGRect {
      let rect = screen.visibleFrame
      return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    let areas = screens.map(visibleArea)
    let goal = try layout.frame(in: areas, current: original, mainDisplay: mainDisplay)
    guard !goal.isEmpty,
          target.writable(kAXPositionAttribute), original.size == goal.size || target.writable(kAXSizeAttribute)
    else { throw AgentError(.unsupported, "This \(app.rawValue) window does not support that layout.") }

    func revalidate() throws {
      try recheck(target, frontmost: false)
      guard !process.isHidden, target.get(Ax.isFullscreenAttr) != true,
            NSScreen.screens == screens, screens.map(visibleArea) == areas else { throw AgentError.stale }
    }

    return PreparedStep(target: app.approvalName) {
      try revalidate()
      guard target.windowFrame == original else { throw AgentError.stale }
      // Shrink before moving towards an edge, enlarge only after moving away.
      let smaller = CGSize(width: min(original.width, goal.width), height: min(original.height, goal.height))
      let failure = AgentError(.verificationFailed, "The window did not accept the requested layout.")
      if original.size != smaller {
        guard target.set(Ax.sizeAttr, smaller) else { throw failure }
      }
      if target.get(Ax.topLeftCornerAttr) != goal.origin {
        try revalidate()
        guard target.set(Ax.topLeftCornerAttr, goal.origin) else { throw failure }
      }
      if goal.size != smaller {
        try revalidate()
        guard target.set(Ax.sizeAttr, goal.size) else { throw failure }
      }
    } check: {
      try revalidate()
      guard let actual = target.windowFrame else { throw AgentError.stale }
      // Rounding to backing pixels can change an edge by a point.
      return abs(actual.minX - goal.minX) <= 1 && abs(actual.minY - goal.minY) <= 1
        && abs(actual.maxX - goal.maxX) <= 1 && abs(actual.maxY - goal.maxY) <= 1 ? .verified : .pending
    }
  }
}

private extension AXUIElement {
  var windowFrame: CGRect? {
    guard let origin = get(Ax.topLeftCornerAttr), let size = get(Ax.sizeAttr),
          size.width > 0, size.height > 0, origin.x.isFinite, origin.y.isFinite,
          size.width.isFinite, size.height.isFinite else { return nil }
    return CGRect(origin: origin, size: size)
  }
}
