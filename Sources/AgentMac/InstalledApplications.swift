import Foundation
import AgentKit
import Core

/// Keep app discovery local to the two Applications directories. Never resolve
/// a user-supplied path, a nested helper, a symlink to another app or an agent.
enum InstalledApplications {
  private static let roots = [
    URL(fileURLWithPath: "/Applications", isDirectory: true),
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
  ]

  static func discover() -> [AgentApp] {
    roots.flatMap { directory in
      (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                    options: [.skipsHiddenFiles])) ?? []
    }.compactMap(application).sorted { $0.rawValue.localizedStandardCompare($1.rawValue) == .orderedAscending }
  }

  /// Replay the same validation immediately before using the installation.
  static func application(at url: URL) -> AgentApp? {
    guard url.pathExtension.lowercased() == "app",
          roots.contains(where: { $0.path == url.deletingLastPathComponent().path }),
          let canonical = ApplicationManager.resolveTargetBundle(url.path), canonical.path == url.path,
          let bundle = Bundle(url: canonical), let identifier = bundle.bundleIdentifier,
          let executable = bundle.executableURL?.resolvingSymlinksInPath(),
          executable.path.hasPrefix(canonical.path + "/Contents/MacOS/"),
          bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
          bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true,
          bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true else { return nil }
    return AgentApp.thirdParty(name: canonical.deletingPathExtension().lastPathComponent,
                               identifier: identifier, location: canonical)
  }
}
