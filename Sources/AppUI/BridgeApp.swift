import AppCore
import AppKit
import BridgeEngine
import GCAdapterHID
import SwiftUI
import os

/// Owns the one `AppModel` for the running app and reacts to sleep/wake.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
  static let shared = AppController()

  let model = AppModel(
    engine: BridgeEngine(transport: IOKitAdapterTransport()), environment: .system,
    store: UserDefaultsSettingsStore())
  private let logger = Logger(subsystem: logSubsystem, category: "app")
  /// Poll rate while the menu is closed (enough for the menu-bar icon).
  static let idlePoll = Duration.seconds(1)
  /// Poll rate while the menu is open (live visualizer).
  static let livePoll = Duration.milliseconds(33)

  func applicationDidFinishLaunching(_ notification: Notification) {
    logger.notice("Launched")
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        let model = AppController.shared.model
        Task { await model.prepareForSleep() }
      }
    }
    center.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        let model = AppController.shared.model
        Task { await model.didWake() }
      }
    }
    Task {
      do {
        try await model.start()
      } catch {
        logger.error("Engine failed to start: \(String(describing: error), privacy: .public)")
      }
      model.startPolling(every: Self.idlePoll)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    logger.notice("Quitting")
    // Release keys and turn rumble off before the process exits.
    let done = DispatchSemaphore(value: 0)
    let model = self.model
    Task.detached {
      await model.stop()
      done.signal()
    }
    // Spin the run loop so MainActor work inside stop() can run.
    let deadline = Date().addingTimeInterval(2)
    while done.wait(timeout: .now()) == .timedOut, Date() < deadline {
      RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
  }
}

/// The menu-bar app: a status-bar menu and a Settings window, no Dock icon.
public struct GCAdapterBridgeApp: App {
  @NSApplicationDelegateAdaptor(AppController.self) private var delegate

  public init() {}

  public var body: some Scene {
    MenuBarExtra {
      MenuContent(model: AppController.shared.model)
    } label: {
      MenuBarIcon(model: AppController.shared.model)
    }
    .menuBarExtraStyle(.window)

    Settings {
      SettingsView(model: AppController.shared.model)
    }
  }
}

struct MenuBarIcon: View {
  let model: AppModel

  var body: some View {
    let connected = model.adapterStatus != .notFound
    let active = model.mode != .off
    Image(systemName: connected && active ? "gamecontroller.fill" : "gamecontroller")
      .opacity(connected ? 1 : 0.5)
      .accessibilityLabel("GameCube Adapter Bridge: \(model.adapterStatus.displayText)")
  }
}
