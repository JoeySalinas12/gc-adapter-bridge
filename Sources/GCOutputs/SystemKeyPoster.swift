import ApplicationServices
import CoreGraphics
import Foundation

/// Posts real key events to the system with CGEvent. Needs the Accessibility permission
/// (System Settings → Privacy & Security → Accessibility).
public struct CGEventKeyPoster: KeyEventPoster {
  public init() {}

  public func post(_ key: KeyCode, down: Bool) {
    let source = CGEventSource(stateID: .hidSystemState)
    CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)?.post(tap: .cghidEventTap)
  }
}

/// The Accessibility permission that keyboard mode needs to post key events.
public enum AccessibilityPermission {
  /// Whether this process may post events. With `prompt`, macOS shows its permission
  /// dialog (once) when it is not yet granted.
  public static func isTrusted(prompt: Bool = false) -> Bool {
    let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
  }

  /// Deep link to the Accessibility pane in System Settings.
  public static let settingsURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}
