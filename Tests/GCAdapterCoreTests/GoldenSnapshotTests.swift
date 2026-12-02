import Foundation
import GCAdapterCore
import Testing

/// Serializes the replayed event stream of every fixture and compares it with
/// `Tests/Fixtures/snapshots/<name>.json`. Regenerate with `GCAB_UPDATE_SNAPSHOTS=1 swift test`
/// only for intended behaviour changes, and say so in the commit message.
@Suite struct GoldenSnapshotTests {
  static let updating = ProcessInfo.processInfo.environment["GCAB_UPDATE_SNAPSHOTS"] == "1"

  static func format(_ value: Float) -> String {
    let text = String(format: "%.4f", value)
    return text == "-0.0000" ? "0.0000" : text
  }

  static func line(_ timed: TimedPortEvent) -> String {
    let t = String(format: "%.1f", timed.tMs)
    switch timed.event {
    case .connected(let port, let type):
      return
        #"{"t_ms": \#(t), "event": "connected", "port": \#(port), "type": "\#(type.rawValue)"}"#
    case .disconnected(let port):
      return #"{"t_ms": \#(t), "event": "disconnected", "port": \#(port)}"#
    case .changed(let port, let s):
      let stick = "[\(format(s.stick.x)), \(format(s.stick.y))]"
      let cStick = "[\(format(s.cStick.x)), \(format(s.cStick.y))]"
      return
        #"{"t_ms": \#(t), "event": "changed", "port": \#(port), "buttons": "\#(s.buttons)", "stick": \#(stick), "c": \#(cStick), "l": \#(format(s.l)), "r": \#(format(s.r))}"#
    }
  }

  static func render(_ events: [TimedPortEvent]) -> String {
    "[\n" + events.map(line).joined(separator: ",\n") + "\n]\n"
  }

  @Test(arguments: allFixtureNames)
  func matchesSnapshot(name: String) throws {
    let actual = Self.render(try FixtureReplayer().replay(loadFixture(name)))
    let url = fixturesDirectory.appendingPathComponent("snapshots/\(name).json")
    if Self.updating {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try actual.write(to: url, atomically: true, encoding: .utf8)
      return
    }
    let expected = try #require(
      try? String(contentsOf: url, encoding: .utf8),
      "Missing snapshot \(url.lastPathComponent); run GCAB_UPDATE_SNAPSHOTS=1 swift test")
    if actual != expected {
      let a = actual.split(separator: "\n")
      let e = expected.split(separator: "\n")
      let index = Array(zip(a, e)).firstIndex { $0 != $1 } ?? min(a.count, e.count)
      Issue.record(
        """
        Snapshot \(name) differs at line \(index + 1) (\(e.count) expected, \(a.count) actual lines)
          expected: \(index < e.count ? String(e[index]) : "<end>")
          actual:   \(index < a.count ? String(a[index]) : "<end>")
        """)
    }
  }
}
