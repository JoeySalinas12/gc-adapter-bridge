import GCAdapterCore
import Testing

func adapterReport(_ ports: [RawPort]) -> AdapterReport {
  AdapterReport(ports: ports + Array(repeating: RawPort(status: 0), count: 4 - ports.count))
}

let wired = RawPort(
  status: 0x10, stick: RawStick(x: 130, y: 115), cStick: RawStick(x: 121, y: 109), l: 22,
  r: 31)

func connections(_ events: [PortEvent]) -> [PortEvent] {
  events.filter {
    if case .changed = $0 { return false }
    return true
  }
}

@Suite struct PortTrackerTests {
  @Test func hotplugFixtureProducesExpectedConnectSequence() throws {
    let events = try FixtureReplayer().replay(loadFixture("ports_hotplug")).map(\.event)
    #expect(
      connections(events) == [
        .connected(port: 1, .wired), .disconnected(port: 1),
        .connected(port: 2, .wired), .disconnected(port: 2),
        .connected(port: 3, .wired), .disconnected(port: 3),
        .connected(port: 4, .wired), .disconnected(port: 4),
        .connected(port: 1, .wired),
      ])
  }

  @Test(arguments: ["p1_wired_idle", "no_gray_cable_idle"])
  func idleFixtureConnectsOnceAndReportsOneState(name: String) throws {
    let events = try FixtureReplayer().replay(loadFixture(name)).map(\.event)
    #expect(
      events == [.connected(port: 1, .wired), .changed(port: 1, PortState(connection: .wired))])
  }

  @Test(arguments: allFixtureNames)
  func neverEmitsDuplicateConnects(name: String) throws {
    var connected = Set<Int>()
    for event in try FixtureReplayer().replay(loadFixture(name)).map(\.event) {
      switch event {
      case .connected(let port, _):
        #expect(!connected.contains(port))
        connected.insert(port)
      case .disconnected(let port):
        #expect(connected.remove(port) != nil)
      case .changed(let port, let state):
        #expect(connected.contains(port))
        #expect(state.isFiniteAndInRange)
      }
    }
  }

  @Test func emitsChangedOnlyWhenStateChanges() {
    var tracker = PortTracker()
    #expect(tracker.process(adapterReport([wired])).count == 2)
    #expect(tracker.process(adapterReport([wired])).isEmpty)
    var pressed = wired
    pressed.buttons = .a
    let events = tracker.process(adapterReport([pressed]))
    #expect(events == [.changed(port: 1, PortState(connection: .wired, buttons: .a))])
    #expect(tracker.states[0].buttons == .a)
  }

  @Test func emptyPortsProduceNoEvents() {
    var tracker = PortTracker()
    #expect(tracker.process(adapterReport([])).isEmpty)
    #expect(tracker.states.allSatisfy { $0 == PortState() })
  }

  @Test func connectionTypeChangeIsDisconnectThenConnect() {
    var tracker = PortTracker()
    _ = tracker.process(adapterReport([wired]))
    var wireless = wired
    wireless.status = 0x20
    let events = tracker.process(adapterReport([wireless]))
    #expect(Array(events.prefix(2)) == [.disconnected(port: 1), .connected(port: 1, .wireless)])
    #expect(tracker.states[0].connection == .wireless)
  }

  @Test func disconnectResetsState() {
    var tracker = PortTracker()
    _ = tracker.process(adapterReport([wired]))
    #expect(tracker.process(adapterReport([])) == [.disconnected(port: 1)])
    #expect(tracker.states[0] == PortState())
    #expect(tracker.calibration(port: 1) == nil)
  }

  @Test func recalibratesWhenAControllerReconnects() {
    var tracker = PortTracker()
    _ = tracker.process(adapterReport([wired]))
    _ = tracker.process(adapterReport([]))
    // A different controller resting off-center by 20 units.
    var other = wired
    other.stick = RawStick(x: 150, y: 95)
    for _ in 0..<5 { _ = tracker.process(adapterReport([other])) }
    #expect(tracker.states[0].stick == .zero)
    #expect(tracker.calibration(port: 1)?.stickCenter == SIMD2(150, 95))
  }

  @Test func centerIsAveragedOverTheFirstSamples() {
    var tracker = PortTracker()
    let xs: [UInt8] = [128, 130, 132, 134, 200]
    for x in xs {
      var port = wired
      port.stick = RawStick(x: x, y: 128)
      _ = tracker.process(adapterReport([port]))
    }
    // Only the first `centerSamples` (4) reports count; the 5th is a real deflection.
    #expect(tracker.calibration(port: 1)?.stickCenter.x == 131)
    #expect(tracker.states[0].stick.x > 0.5)
  }

  @Test func manualRecalibrationUsesTheNextReports() {
    var tracker = PortTracker()
    for _ in 0..<4 { _ = tracker.process(adapterReport([wired])) }
    var drifted = wired
    drifted.stick = RawStick(x: 145, y: 115)
    _ = tracker.process(adapterReport([drifted]))
    #expect(tracker.states[0].stick.x > 0)
    tracker.recalibrate(port: 1)
    for _ in 0..<4 { _ = tracker.process(adapterReport([drifted])) }
    #expect(tracker.states[0].stick == .zero)
    #expect(tracker.calibration(port: 1)?.stickCenter.x == 145)
  }

  @Test func recalibratingAnEmptyOrInvalidPortIsHarmless() {
    var tracker = PortTracker()
    tracker.recalibrate(port: 0)
    tracker.recalibrate(port: 5)
    tracker.recalibrate(port: 2)
    #expect(tracker.process(adapterReport([])).isEmpty)
    #expect(tracker.calibration(port: 9) == nil)
  }

  @Test func replayerKeepsTimestampsAndSkipsNothing() throws {
    let records = [
      FixtureRecord(
        tMs: 0,
        bytes: [0x21] + [0x10, 0, 0, 128, 128, 128, 128, 0, 0] + .init(repeating: 0, count: 27)),
      FixtureRecord(tMs: 16, bytes: [0x21] + [0x00] + .init(repeating: 0, count: 35)),
    ]
    let timed = try FixtureReplayer().replay(records)
    #expect(timed.map(\.tMs) == [0, 0, 16])
    #expect(timed.last?.event == .disconnected(port: 1))
  }

  @Test func replayerPropagatesParseErrors() {
    #expect(throws: ReportParserError.wrongLength(2)) {
      try FixtureReplayer().replay([FixtureRecord(tMs: 0, bytes: [0x21, 0])])
    }
  }
}
