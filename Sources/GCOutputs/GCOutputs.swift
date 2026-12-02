import GCAdapterCore

/// Which output the bridge drives.
public enum OutputMode: String, CaseIterable, Codable, Sendable {
  case off
  case keyboard
  case virtualGamepad

  /// Short label for menus and logs.
  public var displayName: String {
    switch self {
    case .off: "Off"
    case .keyboard: "Keyboard"
    case .virtualGamepad: "Virtual Gamepad"
    }
  }
}
