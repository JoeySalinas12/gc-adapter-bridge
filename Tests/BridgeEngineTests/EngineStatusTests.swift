import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Testing

/// Engine state the menu-bar app shows: rumble power, live settings, snapshots.
@Suite struct EngineStatusTests {
  @Test func rumblePowerFollowsTheStatusBitAndClearsOnDetach() async throws {
    let transport = FakeTransport(
      script: [.attach, .report(reportBytes(p1Status: 0x14))], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    await engine.waitUntilProcessed(reports: 1)
    #expect(await engine.hasRumblePower)
    await engine.process(.detached)
    #expect(await engine.hasRumblePower == false)
    await engine.stop()
  }

  @Test func noGrayCableMeansNoRumblePower() async throws {
    let engine = BridgeEngine(
      transport: FakeTransport(fixture: try fixture("no_gray_cable_idle")))
    try await engine.start()
    await engine.waitUntilFinished()
    #expect(await engine.hasRumblePower == false)
  }

  @Test func updatingSettingsAppliesToLaterReportsWithoutLosingCalibration() async throws {
    // Main stick 20 units right of a 128 centre: outside the default 10 % dead zone, inside 30 %.
    func bytes(stickX: UInt8) -> [UInt8] {
      [0x21, 0x10, 0, 0, stickX, 128, 128, 128, 0, 0] + [UInt8](repeating: 0, count: 27) + [0x21]
    }
    let centred = Array(repeating: FakeTransport.Step.report(bytes(stickX: 128)), count: 6)
    let engine = BridgeEngine(
      transport: FakeTransport(script: [.attach] + centred, finishAfterScript: false))
    try await engine.start()
    await engine.waitUntilProcessed(reports: 6)

    await engine.process(.report(bytes(stickX: 148), receivedAt: .now))
    #expect(await engine.portStates[0].stick.x > 0.1)

    var wide = CalibrationSettings()
    wide.stickDeadZone = 0.3
    await engine.updateSettings(wide)
    #expect(await engine.settings == wide)
    await engine.process(.report(bytes(stickX: 148), receivedAt: .now))
    #expect(await engine.portStates[0].stick.x == 0)
    // Still connected and calibrated: no reconnect happened.
    #expect(await engine.portStates[0].connection == .wired)
    await engine.stop()
  }

  @Test func snapshotCapturesEverythingTheMenuShows() async throws {
    let engine = BridgeEngine(
      transport: FakeTransport(
        script: [.attach, .report(reportBytes(p1Status: 0x14, buttons: 0x01))],
        finishAfterScript: false))
    let before = await engine.snapshot()
    #expect(before.isAdapterAttached == false)
    #expect(before.ports.count == 4)

    try await engine.start()
    await engine.waitUntilProcessed(reports: 1)
    let snap = await engine.snapshot()
    #expect(snap.isAdapterAttached)
    #expect(snap.hasRumblePower)
    #expect(snap.ports[0].connection == .wired)
    #expect(snap.ports[0].buttons == .a)
    #expect(snap.reportsProcessed == 1)
    #expect(snap.lastError == nil)

    await engine.process(.error("boom"))
    #expect(await engine.snapshot().lastError == "boom")
    await engine.stop()
  }
}
