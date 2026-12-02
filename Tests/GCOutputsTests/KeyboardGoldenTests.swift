import Foundation
import GCAdapterCore
import GCOutputs
import Testing

/// Replays every fixture through PortTracker → KeyboardSink (default profile, all ports) and
/// compares the key events with `Tests/Fixtures/snapshots/keyboard/<name>.json`.
/// Regenerate with `GCAB_UPDATE_SNAPSHOTS=1 swift test` only for intended changes.
@Suite struct KeyboardGoldenTests {
  @Test(arguments: allFixtureNames)
  func keyEventsMatchSnapshot(name: String) async throws {
    let poster = TimedPoster()
    let sink = KeyboardSink(
      mappings: [1: .default, 2: .default, 3: .default, 4: .default], poster: poster)
    var tracker = PortTracker()
    for record in try loadFixture(name) {
      poster.now = record.tMs
      for event in tracker.process(try ReportParser.parse(record.bytes)) {
        switch event {
        case .connected(let port, let type): await sink.portConnected(port, type)
        case .disconnected(let port): await sink.portDisconnected(port)
        case .changed(let port, let state): await sink.update(port, state)
        }
      }
    }
    let actual = "[\n" + poster.lines.joined(separator: ",\n") + "\n]\n"
    let url = fixturesDirectory.appendingPathComponent("snapshots/keyboard/\(name).json")
    if ProcessInfo.processInfo.environment["GCAB_UPDATE_SNAPSHOTS"] == "1" {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try actual.write(to: url, atomically: true, encoding: .utf8)
      return
    }
    let expected = try #require(
      try? String(contentsOf: url, encoding: .utf8),
      "Missing snapshot; run GCAB_UPDATE_SNAPSHOTS=1 swift test")
    #expect(actual == expected)
  }
}

final class TimedPoster: KeyEventPoster, @unchecked Sendable {
  var now: Double = 0
  var lines: [String] = []
  func post(_ key: KeyCode, down: Bool) {
    lines.append(#"{"t_ms": \#(String(format: "%.1f", now)), "key": \#(key), "down": \#(down)}"#)
  }
}
