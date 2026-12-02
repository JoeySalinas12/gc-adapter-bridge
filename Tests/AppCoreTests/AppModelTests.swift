import AppCore
import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Synchronization
import Testing

/// Records posted key events.
final class RecordingPoster: KeyEventPoster {
  struct Event: Equatable {
    var key: KeyCode
    var down: Bool
  }
  private let storage = Mutex<[Event]>([])
  func post(_ key: KeyCode, down: Bool) {
    storage.withLock { $0.append(Event(key: key, down: down)) }
  }
  var events: [Event] { storage.withLock { $0 } }
  /// Keys whose last event was a press.
  var held: Set<KeyCode> {
    var held = Set<KeyCode>()
    for event in events {
      if event.down { held.insert(event.key) } else { held.remove(event.key) }
    }
    return held
  }
}

func environment(
  poster: RecordingPoster = RecordingPoster(), trusted: Bool = true, gamepads: Bool = false
) -> AppEnvironment {
  AppEnvironment(
    keyPoster: poster, isAccessibilityTrusted: { _ in trusted },
    virtualGamepadsAvailable: gamepads, virtualDeviceFactory: UnavailableVirtualDeviceFactory())
}

/// Port 1 wired, centred sticks, the given low button byte.
func report(buttons: UInt8 = 0, status: UInt8 = 0x10) -> [UInt8] {
  [0x21, status, buttons, 0, 128, 128, 128, 128, 0, 0] + [UInt8](repeating: 0, count: 27) + [0x21]
}

func liveTransport(_ steps: [FakeTransport.Step]) -> FakeTransport {
  FakeTransport(script: steps, finishAfterScript: false)
}

let idle = Array(repeating: FakeTransport.Step.report(report()), count: 6)

@MainActor
@Suite struct AppModelTests {
  @Test func startsOffAndMirrorsTheEngine() async throws {
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let model = AppModel(engine: engine, environment: environment(), store: MemorySettingsStore())
    #expect(model.mode == .off)
    #expect(model.adapterStatus == .notFound)
    try await model.start()
    await engine.waitUntilProcessed(reports: 6)
    await model.refresh()
    #expect(model.adapterStatus == .connected(rumblePower: false))
    #expect(model.snapshot.ports[0].connection == .wired)
    await model.stop()
  }

  @Test func rumblePowerShowsInTheStatus() async throws {
    let engine = BridgeEngine(transport: liveTransport([.attach, .report(report(status: 0x14))]))
    let model = AppModel(engine: engine, environment: environment(), store: MemorySettingsStore())
    try await model.start()
    await engine.waitUntilProcessed(reports: 1)
    await model.refresh()
    #expect(model.adapterStatus == .connected(rumblePower: true))
    await model.stop()
  }

  @Test func keyboardModePostsKeysAndOffReleasesThem() async throws {
    let poster = RecordingPoster()
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let model = AppModel(
      engine: engine, environment: environment(poster: poster), store: MemorySettingsStore())
    try await model.start()
    await engine.waitUntilProcessed(reports: 6)
    await model.select(.keyboard)
    #expect(model.mode == .keyboard)
    #expect(model.modeMessage == nil)

    await engine.process(.report(report(buttons: 0x01), receivedAt: .now))  // A
    #expect(poster.held == [Key.x])
    await model.select(.off)
    #expect(model.mode == .off)
    #expect(poster.held.isEmpty)
    await model.stop()
  }

  @Test func keyboardModeNeedsAccessibility() async throws {
    let engine = BridgeEngine(transport: liveTransport([.attach]))
    let model = AppModel(
      engine: engine, environment: environment(trusted: false), store: MemorySettingsStore())
    try await model.start()
    await model.select(.keyboard)
    #expect(model.mode == .off)
    #expect(model.modeMessage?.contains("Accessibility") == true)
    #expect(model.availability(of: .keyboard).isAvailable)
    await model.stop()
  }

  @Test func virtualGamepadIsDisabledWithAReasonUntilEntitled() async throws {
    let engine = BridgeEngine(transport: liveTransport([.attach]))
    let model = AppModel(engine: engine, environment: environment(), store: MemorySettingsStore())
    let availability = model.availability(of: .virtualGamepad)
    #expect(availability.isAvailable == false)
    #expect(availability.reason == VirtualGamepadError.notEntitled.description)
    try await model.start()
    await model.select(.virtualGamepad)
    #expect(model.mode == .off)
    #expect(model.modeMessage == VirtualGamepadError.notEntitled.description)
    #expect(model.availability(of: .off).isAvailable)
    await model.stop()
  }

  @Test func chosenModeIsSavedAndRestoredAtLaunch() async throws {
    let store = MemorySettingsStore()
    let first = AppModel(
      engine: BridgeEngine(transport: liveTransport([.attach])), environment: environment(),
      store: store)
    try await first.start()
    await first.select(.keyboard)
    await first.stop()
    #expect(store.load().outputMode == .keyboard)

    let second = AppModel(
      engine: BridgeEngine(transport: liveTransport([.attach])), environment: environment(),
      store: store)
    try await second.start()
    #expect(second.mode == .keyboard)
    await second.stop()
  }

  @Test func restoringKeyboardModeAtLaunchDoesNotPromptAndFallsBackToOff() async throws {
    let store = MemorySettingsStore()
    var saved = AppSettings.default
    saved.outputMode = .keyboard
    store.save(saved)
    let prompted = Mutex(false)
    let env = AppEnvironment(
      keyPoster: RecordingPoster(),
      isAccessibilityTrusted: { prompt in
        if prompt { prompted.withLock { $0 = true } }
        return false
      }, virtualGamepadsAvailable: false, virtualDeviceFactory: UnavailableVirtualDeviceFactory())
    let model = AppModel(
      engine: BridgeEngine(transport: liveTransport([.attach])), environment: env, store: store)
    try await model.start()
    #expect(model.mode == .off)
    #expect(model.modeMessage?.contains("Accessibility") == true)
    #expect(prompted.withLock { $0 } == false)
    // The saved choice is kept so it comes back once permission is granted.
    #expect(store.load().outputMode == .keyboard)
    await model.stop()
  }

  @Test func settingsChangesReachTheEngineAndAreSaved() async throws {
    let store = MemorySettingsStore()
    let engine = BridgeEngine(transport: liveTransport([.attach]))
    let model = AppModel(engine: engine, environment: environment(), store: store)
    try await model.start()
    var settings = model.settings
    settings.calibration.stickDeadZone = 0.25
    await model.update(settings)
    #expect(model.settings.calibration.stickDeadZone == 0.25)
    #expect(await engine.settings.stickDeadZone == 0.25)
    #expect(store.load().calibration.stickDeadZone == 0.25)
    await model.stop()
  }

  @Test func changingTheKeyboardProfileWhileActiveUsesTheNewKeys() async throws {
    let poster = RecordingPoster()
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let model = AppModel(
      engine: engine, environment: environment(poster: poster), store: MemorySettingsStore())
    try await model.start()
    await engine.waitUntilProcessed(reports: 6)
    await model.select(.keyboard)
    var settings = model.settings
    settings.keyboardProfile.buttons[.a] = Key.space
    await model.update(settings)
    await engine.process(.report(report(buttons: 0x01), receivedAt: .now))
    #expect(poster.held == [Key.space])
    await model.stop()
    #expect(poster.held.isEmpty)
  }

  @Test func keyboardOnlyDrivesTheChosenPorts() async throws {
    let poster = RecordingPoster()
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let store = MemorySettingsStore()
    var settings = AppSettings.default
    settings.keyboardPorts = [2]
    store.save(settings)
    let model = AppModel(engine: engine, environment: environment(poster: poster), store: store)
    try await model.start()
    await engine.waitUntilProcessed(reports: 6)
    await model.select(.keyboard)
    await engine.process(.report(report(buttons: 0x01), receivedAt: .now))
    #expect(poster.events.isEmpty)
    await model.stop()
  }

  @Test func sleepReleasesKeysAndWakeRestoresTheMode() async throws {
    let poster = RecordingPoster()
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let model = AppModel(
      engine: engine, environment: environment(poster: poster), store: MemorySettingsStore())
    try await model.start()
    await engine.waitUntilProcessed(reports: 6)
    await model.select(.keyboard)
    await engine.process(.report(report(buttons: 0x01), receivedAt: .now))
    #expect(poster.held == [Key.x])

    await model.prepareForSleep()
    #expect(poster.held.isEmpty)
    #expect(model.mode == .keyboard)

    await model.didWake()
    await engine.process(.report(report(buttons: 0x02), receivedAt: .now))  // B
    #expect(poster.held == [Key.z])
    await model.stop()
  }

  @Test func recalibrateReachesTheEngine() async throws {
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let model = AppModel(engine: engine, environment: environment(), store: MemorySettingsStore())
    try await model.start()
    await engine.waitUntilProcessed(reports: 6)
    await model.recalibrate(port: 1)
    // A recalibrating port measures a new centre: an off-centre report now reads as centred.
    for _ in 0..<4 {
      await engine.process(
        .report(
          [0x21, 0x10, 0, 0, 160, 128, 128, 128, 0, 0] + [UInt8](repeating: 0, count: 27) + [0x21],
          receivedAt: .now))
    }
    await model.refresh()
    #expect(model.snapshot.ports[0].stick == .zero)
    await model.stop()
  }

  @Test func pollingRefreshesTheSnapshot() async throws {
    let engine = BridgeEngine(transport: liveTransport([.attach] + idle))
    let model = AppModel(engine: engine, environment: environment(), store: MemorySettingsStore())
    try await model.start()
    model.startPolling(every: .milliseconds(5))
    let deadline = ContinuousClock.now + .seconds(2)
    while model.snapshot.reportsProcessed < 6, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.snapshot.reportsProcessed == 6)
    model.stopPolling()
    await model.stop()
  }
}

@Suite struct AppSettingsTests {
  @Test func roundTripsThroughUserDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "gcab-tests-\(UUID().uuidString)"))
    let store = UserDefaultsSettingsStore(defaults: defaults)
    #expect(store.load() == .default)
    var settings = AppSettings.default
    settings.outputMode = .keyboard
    settings.calibration.triggerDeadZone = 0.2
    settings.keyboardPorts = [1, 3]
    settings.keyboardProfile.buttons[.start] = Key.space
    store.save(settings)
    #expect(UserDefaultsSettingsStore(defaults: defaults).load() == settings)
  }

  @Test func missingOrCorruptSettingsFallBackToDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "gcab-tests-\(UUID().uuidString)"))
    defaults.set(Data("not json".utf8), forKey: UserDefaultsSettingsStore.key)
    #expect(UserDefaultsSettingsStore(defaults: defaults).load() == .default)
    defaults.set(Data(#"{"outputMode":"keyboard"}"#.utf8), forKey: UserDefaultsSettingsStore.key)
    let partial = UserDefaultsSettingsStore(defaults: defaults).load()
    #expect(partial.outputMode == .keyboard)
    #expect(partial.keyboardProfile == .default)
    #expect(partial.keyboardPorts == [1])
  }

  @Test func defaultsDriveOnlyPortOneWithTheDefaultProfile() {
    #expect(AppSettings.default.keyboardPorts == [1])
    #expect(AppSettings.default.keyboardProfile == .default)
    #expect(AppSettings.default.outputMode == .off)
    #expect(AppSettings.default.calibration == CalibrationSettings())
  }
}

@Suite struct SmokeTestTests {
  @Test func smokeRunPassesEveryCheck() async throws {
    let result = await SmokeTest.run(duration: .milliseconds(300))
    #expect(result.ok, "\(result.checks.filter { !$0.passed })")
    #expect(result.checks.count >= 5)
    #expect(result.reportsProcessed == SmokeTest.script().count - 1)
  }

  @Test func smokeResultIsWrittenAsJSON() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("gcab-smoke-\(UUID().uuidString).json")
    let result = await SmokeTest.run(duration: .milliseconds(100))
    try result.write(to: url)
    let decoded = try JSONDecoder().decode(
      SmokeTest.Result.self, from: Data(contentsOf: url))
    #expect(decoded == result)
    try? FileManager.default.removeItem(at: url)
  }
}
