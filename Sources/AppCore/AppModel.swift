import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Observation
import os

/// What the app needs from the system, injectable for tests and the smoke test.
public struct AppEnvironment: Sendable {
  public var keyPoster: any KeyEventPoster
  /// Whether keyboard mode may post keys. With `prompt`, macOS may show its dialog.
  public var isAccessibilityTrusted: @Sendable (_ prompt: Bool) -> Bool
  public var virtualGamepadsAvailable: Bool
  public var virtualDeviceFactory: any VirtualDeviceFactory

  public init(
    keyPoster: any KeyEventPoster, isAccessibilityTrusted: @escaping @Sendable (Bool) -> Bool,
    virtualGamepadsAvailable: Bool, virtualDeviceFactory: any VirtualDeviceFactory
  ) {
    self.keyPoster = keyPoster
    self.isAccessibilityTrusted = isAccessibilityTrusted
    self.virtualGamepadsAvailable = virtualGamepadsAvailable
    self.virtualDeviceFactory = virtualDeviceFactory
  }

  /// Real CGEvent posting, real Accessibility check, CoreHID only in entitled builds.
  public static let system = AppEnvironment(
    keyPoster: CGEventKeyPoster(),
    isAccessibilityTrusted: { AccessibilityPermission.isTrusted(prompt: $0) },
    virtualGamepadsAvailable: VirtualDevices.isAvailable,
    virtualDeviceFactory: VirtualDevices.systemFactory)
}

public enum AdapterStatus: Equatable, Sendable {
  case notFound
  case connected(rumblePower: Bool)

  public var displayText: String {
    switch self {
    case .notFound: "Adapter not found"
    case .connected(let power):
      power ? "Adapter connected · rumble power" : "Adapter connected · no rumble power"
    }
  }
}

public struct ModeAvailability: Equatable, Sendable {
  public var isAvailable: Bool
  /// Why the mode cannot be chosen, when it cannot.
  public var reason: String?
}

/// The menu-bar app's state and actions. Views read it; it owns the engine's sinks.
@MainActor
@Observable
public final class AppModel {
  public private(set) var snapshot = EngineSnapshot()
  /// The output that is actually running.
  public private(set) var mode: OutputMode = .off
  /// Why the last mode change did not happen, or other user-facing notes.
  public private(set) var modeMessage: String?
  public private(set) var settings: AppSettings

  public var adapterStatus: AdapterStatus {
    snapshot.isAdapterAttached ? .connected(rumblePower: snapshot.hasRumblePower) : .notFound
  }

  @ObservationIgnored private let engine: BridgeEngine
  @ObservationIgnored private let environment: AppEnvironment
  @ObservationIgnored private let store: any SettingsStore
  @ObservationIgnored private var keyboardSink: KeyboardSink?
  @ObservationIgnored private var gamepadSink: VirtualGamepadSink?
  @ObservationIgnored private var polling: Task<Void, Never>?
  @ObservationIgnored private let logger = Logger(subsystem: logSubsystem, category: "app")

  public init(engine: BridgeEngine, environment: AppEnvironment, store: any SettingsStore) {
    self.engine = engine
    self.environment = environment
    self.store = store
    self.settings = store.load()
  }

  /// Starts the engine and restores the saved mode without showing permission prompts.
  public func start() async throws {
    await engine.updateSettings(settings.calibration)
    try await engine.start()
    logger.notice(
      "App engine started; saved mode \(self.settings.outputMode.rawValue, privacy: .public)")
    if settings.outputMode != .off {
      await activate(settings.outputMode, prompt: false)
    }
    await refresh()
  }

  public func stop() async {
    stopPolling()
    await engine.setSinks([])
    await releaseSinks()
    mode = .off
    await engine.stop()
    logger.notice("App engine stopped")
  }

  public func availability(of mode: OutputMode) -> ModeAvailability {
    switch mode {
    case .off, .keyboard: ModeAvailability(isAvailable: true)
    case .virtualGamepad:
      environment.virtualGamepadsAvailable
        ? ModeAvailability(isAvailable: true)
        : ModeAvailability(
          isAvailable: false, reason: VirtualGamepadError.notEntitled.description)
    }
  }

  /// The user picked a mode in the menu.
  public func select(_ newMode: OutputMode) async {
    let available = availability(of: newMode)
    guard available.isAvailable else {
      modeMessage = available.reason
      return
    }
    var saved = settings
    saved.outputMode = newMode
    persist(saved)
    await activate(newMode, prompt: true)
  }

  /// Saves new settings and applies them to the running engine and outputs.
  public func update(_ newSettings: AppSettings) async {
    let old = settings
    persist(newSettings)
    if newSettings.calibration != old.calibration {
      await engine.updateSettings(newSettings.calibration)
    }
    let keyboardChanged =
      newSettings.keyboardProfile != old.keyboardProfile
      || newSettings.keyboardPorts != old.keyboardPorts
    if mode == .keyboard, keyboardChanged {
      await activate(.keyboard, prompt: false)
    }
  }

  public func recalibrate(port: Int) async {
    await engine.recalibrate(port: port)
    logger.notice("Recalibrating port \(port)")
  }

  /// Takes a fresh snapshot. Also turns on a saved keyboard mode once Accessibility has
  /// been granted.
  public func refresh() async {
    let new = await engine.snapshot()
    if new != snapshot { snapshot = new }
    if settings.outputMode == .keyboard, mode != .keyboard,
      environment.isAccessibilityTrusted(false)
    {
      await activate(.keyboard, prompt: false)
    }
  }

  /// Polls the engine until `stopPolling()`; faster while the menu is open.
  public func startPolling(every interval: Duration) {
    polling?.cancel()
    polling = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refresh()
        try? await Task.sleep(for: interval)
      }
    }
  }

  public func stopPolling() {
    polling?.cancel()
    polling = nil
  }

  /// Releases every output so nothing stays pressed while the Mac sleeps.
  public func prepareForSleep() async {
    logger.notice("Will sleep: releasing outputs")
    await engine.setSinks([])
    await releaseSinks()
  }

  public func didWake() async {
    logger.notice("Did wake: restoring \(self.mode.rawValue, privacy: .public)")
    if mode != .off { await activate(mode, prompt: false) }
    await refresh()
  }

  // MARK: - Private

  private func persist(_ newSettings: AppSettings) {
    settings = newSettings
    store.save(newSettings)
  }

  private func activate(_ newMode: OutputMode, prompt: Bool) async {
    switch newMode {
    case .off:
      await engine.setSinks([])
      await releaseSinks()
      modeMessage = nil
    case .keyboard:
      guard environment.isAccessibilityTrusted(prompt) else {
        modeMessage =
          "Keyboard mode needs Accessibility. Allow GCAdapterBridge in System Settings → "
          + "Privacy & Security → Accessibility; it turns on by itself once allowed."
        logger.notice("Keyboard mode waiting for Accessibility")
        return
      }
      let mappings = Dictionary(
        uniqueKeysWithValues: settings.keyboardPorts.filter { (1...4).contains($0) }.map {
          ($0, settings.keyboardProfile)
        })
      let sink = KeyboardSink(mappings: mappings, poster: environment.keyPoster)
      await engine.setSinks([sink])
      await releaseSinks()
      keyboardSink = sink
      modeMessage = nil
    case .virtualGamepad:
      let sink = VirtualGamepadSink(factory: environment.virtualDeviceFactory)
      await engine.setSinks([sink])
      await releaseSinks()
      gamepadSink = sink
      modeMessage = nil
    }
    mode = newMode
    logger.notice("Output mode: \(newMode.rawValue, privacy: .public)")
  }

  /// Drops references to sinks the engine no longer uses, releasing anything they held.
  private func releaseSinks() async {
    // setSinks already told the old sinks every port disconnected; this is a backstop.
    if let sink = keyboardSink { await sink.releaseAll() }
    if let sink = gamepadSink { await sink.removeAll() }
    keyboardSink = nil
    gamepadSink = nil
  }
}
