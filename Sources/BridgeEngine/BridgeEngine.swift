import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs

public enum BridgeEngineError: Error, Equatable, Sendable {
  case invalidPort(Int)
}

/// Everything a UI needs to draw the engine's state, taken in one actor hop.
public struct EngineSnapshot: Sendable, Equatable {
  public var isAdapterAttached: Bool
  public var hasRumblePower: Bool
  public var ports: [PortState]
  public var rumble: [Bool]
  public var reportsProcessed: Int
  public var lastError: String?

  public init(
    isAdapterAttached: Bool = false, hasRumblePower: Bool = false,
    ports: [PortState] = Array(repeating: PortState(), count: AdapterIdentity.portCount),
    rumble: [Bool] = Array(repeating: false, count: AdapterIdentity.portCount),
    reportsProcessed: Int = 0, lastError: String? = nil
  ) {
    self.isAdapterAttached = isAdapterAttached
    self.hasRumblePower = hasRumblePower
    self.ports = ports
    self.rumble = rumble
    self.reportsProcessed = reportsProcessed
    self.lastError = lastError
  }
}

/// Wires transport → parser → tracker → sinks and owns the adapter's lifecycle.
/// Survives the adapter being unplugged and replugged.
public actor BridgeEngine {
  public private(set) var isAdapterAttached = false
  /// The adapter reports the gray power plug (status bit 0x04; unverified on hardware).
  public private(set) var hasRumblePower = false
  /// Current state of ports 1–4 (index 0 is port 1).
  public private(set) var portStates: [PortState]
  /// Rumble currently requested for ports 1–4.
  public private(set) var rumble: [Bool]
  /// Recent recoverable problems (bad reports, transport errors), oldest first.
  public private(set) var errors: [String] = []
  /// Reports successfully parsed since start.
  public private(set) var reportsProcessed = 0

  private let transport: any AdapterTransport
  private var sinks: [any OutputSink]
  private var tracker: PortTracker
  /// Calibration and dead-zone settings currently applied.
  public var settings: CalibrationSettings { tracker.settings }
  private let latencyObserver: (@Sendable (Duration) -> Void)?
  private var consumer: Task<Void, Never>?
  private var started = false
  private var stopped = false
  /// FIFO lock so a report's delivery to every sink, a sink swap and a stop never
  /// interleave at suspension points (actor reentrancy).
  private var busy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  private static let portCount = AdapterIdentity.portCount
  private static let maxErrors = 50

  /// - Parameter latencyObserver: called after each report with the time from its arrival
  ///   to the last sink returning (used by `gcab bench`).
  public init(
    transport: any AdapterTransport, sinks: [any OutputSink] = [],
    settings: CalibrationSettings = CalibrationSettings(),
    latencyObserver: (@Sendable (Duration) -> Void)? = nil
  ) {
    self.transport = transport
    self.sinks = sinks
    self.tracker = PortTracker(settings: settings)
    self.latencyObserver = latencyObserver
    self.portStates = Array(repeating: PortState(), count: Self.portCount)
    self.rumble = Array(repeating: false, count: Self.portCount)
  }

  /// Starts the transport and begins processing its events. Calling it again does nothing.
  public func start() async throws {
    guard !started else { return }
    started = true
    let events = transport.events
    consumer = Task {
      for await event in events {
        await self.process(event)
      }
    }
    try await transport.start()
  }

  /// Turns rumble off, tells sinks every port disconnected, and stops the transport.
  public func stop() async {
    guard started, !stopped else { return }
    stopped = true
    if isAdapterAttached {
      try? await transport.setRumble(Array(repeating: false, count: Self.portCount))
    }
    rumble = Array(repeating: false, count: Self.portCount)
    await acquire()
    await disconnectAllPorts()
    release()
    await transport.stop()
    await consumer?.value
  }

  /// Waits until the transport's event stream finishes.
  public func waitUntilFinished() async {
    await consumer?.value
  }

  /// Waits (up to `timeout`) until at least `reports` reports have been processed.
  public func waitUntilProcessed(reports: Int, timeout: Duration = .seconds(2)) async {
    let deadline = ContinuousClock.now + timeout
    while reportsProcessed < reports, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(1))
    }
  }

  /// Replaces the output sinks. Old sinks are told every connected port went away and new
  /// sinks are told about every connected port and its current state.
  public func setSinks(_ newSinks: [any OutputSink]) async {
    await acquire()
    defer { release() }
    await disconnectAllPorts(keepingState: true)
    sinks = newSinks
    for (index, state) in portStates.enumerated() where state.connection != .none {
      for sink in sinks {
        await sink.portConnected(index + 1, state.connection)
        await sink.update(index + 1, state)
      }
    }
  }

  /// Handles one transport event. Normally called by the engine's own consumer task.
  public func process(_ event: TransportEvent) async {
    await acquire()
    defer { release() }
    switch event {
    case .attached:
      if isAdapterAttached { await detach() }
      isAdapterAttached = true
      tracker = PortTracker(settings: tracker.settings)
    case .detached:
      await detach()
    case .error(let message):
      record(message)
    case .report(let bytes, let receivedAt):
      let report: AdapterReport
      do {
        report = try ReportParser.parse(bytes)
      } catch {
        record("Bad report: \(error)")
        return
      }
      hasRumblePower = report.hasRumblePower
      for portEvent in tracker.process(report) {
        await deliver(portEvent)
      }
      portStates = tracker.states
      reportsProcessed += 1
      latencyObserver?(ContinuousClock.now - receivedAt)
    }
  }

  /// Turns rumble on or off for `port` (1–4).
  public func setRumble(port: Int, on: Bool) async throws {
    guard (1...Self.portCount).contains(port) else { throw BridgeEngineError.invalidPort(port) }
    var requested = rumble
    requested[port - 1] = on
    try await transport.setRumble(requested)
    rumble = requested
  }

  /// Applies new dead-zone and calibration settings to later reports. Existing port
  /// calibrations are kept.
  public func updateSettings(_ settings: CalibrationSettings) {
    tracker.settings = settings
  }

  /// The current state in one value, for UIs that poll.
  public func snapshot() -> EngineSnapshot {
    EngineSnapshot(
      isAdapterAttached: isAdapterAttached, hasRumblePower: hasRumblePower, ports: portStates,
      rumble: rumble, reportsProcessed: reportsProcessed, lastError: errors.last)
  }

  /// Measures a new resting center for `port` from the next few reports.
  public func recalibrate(port: Int) {
    tracker.recalibrate(port: port)
  }

  // MARK: - Private

  private func deliver(_ event: PortEvent) async {
    switch event {
    case .connected(let port, let type):
      for sink in sinks { await sink.portConnected(port, type) }
    case .disconnected(let port):
      for sink in sinks { await sink.portDisconnected(port) }
      if rumble[port - 1] {
        try? await setRumble(port: port, on: false)
      }
    case .changed(let port, let state):
      for sink in sinks { await sink.update(port, state) }
    }
  }

  private func detach() async {
    isAdapterAttached = false
    hasRumblePower = false
    rumble = Array(repeating: false, count: Self.portCount)
    await disconnectAllPorts()
  }

  /// Tells sinks every connected port went away. Unless `keepingState`, also resets the
  /// tracker and port states.
  private func disconnectAllPorts(keepingState: Bool = false) async {
    for (index, state) in portStates.enumerated() where state.connection != .none {
      for sink in sinks { await sink.portDisconnected(index + 1) }
    }
    guard !keepingState else { return }
    tracker = PortTracker(settings: tracker.settings)
    portStates = tracker.states
  }

  private func acquire() async {
    if busy {
      await withCheckedContinuation { waiters.append($0) }
    } else {
      busy = true
    }
  }

  /// Hands the lock to the next waiter (it stays held) or frees it.
  private func release() {
    if waiters.isEmpty {
      busy = false
    } else {
      waiters.removeFirst().resume()
    }
  }

  private func record(_ message: String) {
    errors.append(message)
    if errors.count > Self.maxErrors { errors.removeFirst(errors.count - Self.maxErrors) }
  }
}
