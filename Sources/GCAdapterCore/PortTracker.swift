import Foundation

/// What changed on a port. Port numbers are 1...4, matching the labels on the adapter.
public enum PortEvent: Sendable, Hashable {
  case connected(port: Int, ConnectionType)
  case disconnected(port: Int)
  case changed(port: Int, PortState)
}

/// Turns the stream of parsed reports into connect, disconnect and state-change events,
/// calibrating each controller when it connects.
public struct PortTracker: Sendable {
  public var settings: CalibrationSettings

  /// Current state of each port (index 0 is port 1). Empty ports hold `PortState()`.
  public private(set) var states: [PortState]

  private struct Slot: Sendable {
    var calibration: Calibration?
    /// Resting samples collected so far while calibrating; nil when not calibrating.
    var samples: [RawPort]?
  }

  private var slots: [Slot]

  public init(settings: CalibrationSettings = CalibrationSettings()) {
    self.settings = settings
    states = Array(repeating: PortState(), count: AdapterIdentity.portCount)
    slots = Array(repeating: Slot(), count: AdapterIdentity.portCount)
  }

  /// Calibration in use for `port` (1...4), or nil if nothing is connected there.
  public func calibration(port: Int) -> Calibration? {
    slots.indices.contains(port - 1) ? slots[port - 1].calibration : nil
  }

  /// Measures a new resting center from the next `settings.centerSamples` reports.
  public mutating func recalibrate(port: Int) {
    let index = port - 1
    guard slots.indices.contains(index), states[index].connection != .none else { return }
    slots[index].samples = []
  }

  public mutating func process(_ report: AdapterReport) -> [PortEvent] {
    var events: [PortEvent] = []
    for (index, raw) in report.ports.prefix(AdapterIdentity.portCount).enumerated() {
      let port = index + 1
      let connection = raw.connection
      let previous = states[index]

      if connection != previous.connection {
        if previous.connection != .none {
          events.append(.disconnected(port: port))
          states[index] = PortState()
          slots[index] = Slot()
        }
        if connection != .none {
          events.append(.connected(port: port, connection))
          slots[index].samples = []
        }
      }
      guard connection != .none else { continue }

      if var samples = slots[index].samples {
        samples.append(raw)
        slots[index].calibration = Calibration.measure(samples)
        slots[index].samples = samples.count >= max(settings.centerSamples, 1) ? nil : samples
      }
      let calibration = slots[index].calibration ?? .nominal
      let state = calibration.normalize(raw, settings: settings)
      let isNew = connection != previous.connection
      if isNew || state != states[index] {
        states[index] = state
        events.append(.changed(port: port, state))
      }
    }
    return events
  }
}

/// A port event with the fixture time it happened at.
public struct TimedPortEvent: Sendable, Hashable {
  public var tMs: Double
  public var event: PortEvent

  public init(tMs: Double, event: PortEvent) {
    self.tMs = tMs
    self.event = event
  }
}

/// Feeds fixture records through `ReportParser` and `PortTracker`.
public struct FixtureReplayer: Sendable {
  public var settings: CalibrationSettings

  public init(settings: CalibrationSettings = CalibrationSettings()) { self.settings = settings }

  public func replay(_ records: [FixtureRecord]) throws(ReportParserError) -> [TimedPortEvent] {
    var tracker = PortTracker(settings: settings)
    var timed: [TimedPortEvent] = []
    for record in records {
      let report = try ReportParser.parse(record.bytes)
      timed += tracker.process(report).map { TimedPortEvent(tMs: record.tMs, event: $0) }
    }
    return timed
  }
}
