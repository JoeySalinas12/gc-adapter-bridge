import Foundation

/// Decides whether this copy of the app may register itself as the login item.
///
/// Every build shares one bundle identifier, so whichever copy turns on "Launch at login"
/// becomes the one macOS starts. Only an installed copy (in /Applications or
/// ~/Applications) may do that; a development build, the copy on the disk image or a
/// translocated copy would otherwise take over the login item.
public enum LaunchAtLogin {
  public enum Availability: Equatable, Sendable {
    case available
    case unavailable(reason: String)
  }

  public static let notInstalledReason =
    "Available once GCAdapterBridge is in the Applications folder. This copy runs from "
    + "somewhere else (a development build or the disk image), so it leaves the login "
    + "item alone."

  public static func availability(
    bundleURL: URL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> Availability {
    let app = bundleURL.standardizedFileURL.pathComponents
    let folders = [
      ["/", "Applications"],
      homeDirectory.standardizedFileURL.pathComponents + ["Applications"],
    ]
    let installed = folders.contains { folder in
      app.count > folder.count && Array(app.prefix(folder.count)) == folder
    }
    return installed ? .available : .unavailable(reason: notInstalledReason)
  }

  /// This running copy.
  public static var current: Availability { availability(bundleURL: Bundle.main.bundleURL) }
}
