import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Synchronization
import Testing

let fixturesDirectory = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

func fixture(_ name: String) throws -> [FixtureRecord] {
  try Fixture.load(fixturesDirectory.appendingPathComponent("\(name).jsonl"))
}

/// Records every sink call in order.
actor RecordingSink: OutputSink {
  enum Call: Equatable {
    case connected(Int, ConnectionType)
    case disconnected(Int)
    case update(Int, PortState)
  }

  private(set) var calls: [Call] = []

  func portConnected(_ port: Int, _ type: ConnectionType) { calls.append(.connected(port, type)) }
  func portDisconnected(_ port: Int) { calls.append(.disconnected(port)) }
  func update(_ port: Int, _ state: PortState) { calls.append(.update(port, state)) }

  var lifecycle: [Call] {
    calls.filter {
      if case .update = $0 { return false }
      return true
    }
  }
}

func reportBytes(p1Status: UInt8 = 0x10, buttons: UInt8 = 0) -> [UInt8] {
  [0x21, p1Status, buttons, 0, 130, 115, 121, 109, 22, 31] + [UInt8](repeating: 0, count: 27)
    + [0x21]
}

@Suite struct BridgeEngineTests {
  @Test func sinksReceiveTheTrackerEventsInOrder() async throws {
    let records = try fixture("ports_hotplug")
    let sink = RecordingSink()
    let engine = BridgeEngine(transport: FakeTransport(fixture: records), sinks: [sink])
    try await engine.start()
    await engine.waitUntilFinished()

    let expected = try FixtureReplayer().replay(records).map { timed -> RecordingSink.Call in
      switch timed.event {
      case .connected(let port, let type): .connected(port, type)
      case .disconnected(let port): .disconnected(port)
      case .changed(let port, let state): .update(port, state)
      }
    }
    #expect(await sink.calls == expected)
  }

  @Test func everySinkGetsTheSameCalls() async throws {
    let a = RecordingSink()
    let b = RecordingSink()
    let transport = FakeTransport(fixture: try fixture("p1_buttons_each"))
    let engine = BridgeEngine(transport: transport, sinks: [a, b])
    try await engine.start()
    await engine.waitUntilFinished()
    #expect(await a.calls.count > 20)
    #expect(await a.calls == b.calls)
  }

  @Test func recoversFromAdapterUnplugAndReplugMidStream() async throws {
    let sink = RecordingSink()
    let transport = FakeTransport(script: [
      .attach, .report(reportBytes()), .report(reportBytes(buttons: 0x01)),
      .detach,
      .attach, .report(reportBytes()), .report(reportBytes(buttons: 0x02)),
    ])
    let engine = BridgeEngine(transport: transport, sinks: [sink])
    try await engine.start()
    await engine.waitUntilFinished()

    #expect(
      await sink.lifecycle == [
        .connected(1, .wired), .disconnected(1), .connected(1, .wired),
      ])
    let last = await sink.calls.last
    guard case .update(1, let state) = last else {
      Issue.record("expected a final update, got \(String(describing: last))")
      return
    }
    #expect(state.buttons == .b)
    #expect(await engine.isAdapterAttached)
    #expect(await engine.portStates[0].buttons == .b)
  }

  @Test func detachDisconnectsEveryConnectedPortAndResetsState() async throws {
    let sink = RecordingSink()
    var twoPorts = reportBytes()
    twoPorts[10] = 0x20  // port 2 wireless
    let transport = FakeTransport(script: [.attach, .report(twoPorts), .detach])
    let engine = BridgeEngine(transport: transport, sinks: [sink])
    try await engine.start()
    await engine.waitUntilFinished()
    #expect(
      await sink.lifecycle == [
        .connected(1, .wired), .connected(2, .wireless), .disconnected(1), .disconnected(2),
      ])
    #expect(await engine.isAdapterAttached == false)
    #expect(await engine.portStates.allSatisfy { $0 == PortState() })
  }

  @Test func rumbleCallsReachTheTransport() async throws {
    let transport = FakeTransport(
      script: [.attach, .report(reportBytes())], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    await engine.waitUntilProcessed(reports: 1)
    try await engine.setRumble(port: 1, on: true)
    try await engine.setRumble(port: 3, on: true)
    try await engine.setRumble(port: 1, on: false)
    #expect(
      transport.rumbleCalls == [
        [true, false, false, false], [true, false, true, false], [false, false, true, false],
      ])
    #expect(await engine.rumble == [false, false, true, false])
    await engine.stop()
  }

  @Test func stopTurnsRumbleOffAndStopsTheTransport() async throws {
    let transport = FakeTransport(
      script: [.attach, .report(reportBytes())], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    await engine.waitUntilProcessed(reports: 1)
    try await engine.setRumble(port: 2, on: true)
    await engine.stop()
    #expect(transport.rumbleCalls.last == [false, false, false, false])
    #expect(transport.isStopped)
    #expect(await engine.rumble == [false, false, false, false])
  }

  @Test func portDisconnectTurnsItsRumbleOff() async throws {
    let transport = FakeTransport(
      script: [.attach, .report(reportBytes())], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    await engine.waitUntilProcessed(reports: 1)
    try await engine.setRumble(port: 1, on: true)
    await engine.process(.report(reportBytes(p1Status: 0), receivedAt: .now))
    #expect(transport.rumbleCalls.last == [false, false, false, false])
    #expect(await engine.rumble == [false, false, false, false])
    await engine.stop()
  }

  @Test func rumbleRejectsBadPortsAndMissingAdapter() async throws {
    let transport = FakeTransport(script: [], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    await #expect(throws: BridgeEngineError.invalidPort(5)) {
      try await engine.setRumble(port: 5, on: true)
    }
    await #expect(throws: TransportError.notAttached) {
      try await engine.setRumble(port: 1, on: true)
    }
    #expect(await engine.rumble == [false, false, false, false])
    await engine.stop()
  }

  @Test func badReportsAndTransportErrorsAreRecordedNotFatal() async throws {
    let sink = RecordingSink()
    let transport = FakeTransport(script: [
      .attach, .report([0x21, 0x00]), .error("usb hiccup"), .report(reportBytes()),
    ])
    let engine = BridgeEngine(transport: transport, sinks: [sink])
    try await engine.start()
    await engine.waitUntilFinished()
    #expect(await engine.errors == ["Bad report: wrongLength(2)", "usb hiccup"])
    #expect(await sink.lifecycle == [.connected(1, .wired)])
  }

  @Test func latencyObserverSeesEveryReport() async throws {
    let counter = Counter()
    let records = try fixture("p1_wired_idle")
    let engine = BridgeEngine(
      transport: FakeTransport(fixture: records), sinks: [NullSink()],
      latencyObserver: { _ in counter.increment() })
    try await engine.start()
    await engine.waitUntilFinished()
    #expect(counter.value == records.count)
    #expect(await engine.reportsProcessed == records.count)
  }

  @Test func recalibrateRemeasuresTheCenter() async throws {
    var offCenter = reportBytes()
    offCenter[4] = 160
    let transport = FakeTransport(
      script: [.attach] + Array(repeating: .report(reportBytes()), count: 4)
        + [.report(offCenter)],
      finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    await engine.waitUntilProcessed(reports: 5)
    #expect(await engine.portStates[0].stick.x > 0.2)
    await engine.recalibrate(port: 1)
    for _ in 0..<4 { await engine.process(.report(offCenter, receivedAt: .now)) }
    #expect(await engine.portStates[0].stick == .zero)
    await engine.stop()
  }

  @Test func swappingSinksHandsOverConnectedPorts() async throws {
    let old = RecordingSink()
    let new = RecordingSink()
    let transport = FakeTransport(
      script: [.attach, .report(reportBytes(buttons: 0x01))], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport, sinks: [old])
    try await engine.start()
    await engine.waitUntilProcessed(reports: 1)
    await engine.setSinks([new])
    #expect(await old.lifecycle == [.connected(1, .wired), .disconnected(1)])
    let calls = await new.calls
    #expect(calls.first == .connected(1, .wired))
    #expect(calls.count == 2)
    if case .update(1, let state) = calls.last {
      #expect(state.buttons == .a)
    } else {
      Issue.record("expected update for port 1")
    }
    await engine.stop()
    #expect(await new.lifecycle.last == .disconnected(1))
  }

  /// Regression: a sink swap must not interleave with a report still being delivered.
  @Test func sinkSwapWaitsForInFlightDelivery() async throws {
    let slow = SlowSink()
    let new = RecordingSink()
    let transport = FakeTransport(
      script: [.attach, .report(reportBytes(buttons: 0x01))], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport, sinks: [slow])
    try await engine.start()
    // Wait until delivery to the slow sink has started, then swap mid-delivery.
    while await slow.started == false { try await Task.sleep(for: .milliseconds(1)) }
    await engine.setSinks([new])
    let calls = await new.calls
    #expect(calls.first == .connected(1, .wired))
    #expect(calls.count == 2)
    await engine.stop()
  }

  @Test func stopIsIdempotentAndStartTwiceIsHarmless() async throws {
    let transport = FakeTransport(script: [.attach], finishAfterScript: false)
    let engine = BridgeEngine(transport: transport)
    try await engine.start()
    try await engine.start()
    await engine.stop()
    await engine.stop()
    #expect(transport.isStopped)
  }
}

/// Sink that suspends for 50 ms on every call.
actor SlowSink: OutputSink {
  private(set) var started = false
  func portConnected(_ port: Int, _ type: ConnectionType) async {
    started = true
    try? await Task.sleep(for: .milliseconds(50))
  }
  func portDisconnected(_ port: Int) async {}
  func update(_ port: Int, _ state: PortState) async {
    try? await Task.sleep(for: .milliseconds(50))
  }
}

final class Counter: Sendable {
  private let storage = Mutex(0)
  func increment() { storage.withLock { $0 += 1 } }
  var value: Int { storage.withLock { $0 } }
}
