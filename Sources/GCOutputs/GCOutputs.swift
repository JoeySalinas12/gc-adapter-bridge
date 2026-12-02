import GCAdapterCore

/// Output sinks (keyboard, virtual gamepad). Implemented in Phase 5.
public enum OutputMode: String, CaseIterable, Sendable {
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
