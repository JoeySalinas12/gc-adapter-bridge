import GCAdapterCore
import GCOutputs
import Synchronization
import Testing

final class Lines: Sendable {
  let lines = Mutex<[String]>([])
  func append(_ line: String) { lines.withLock { $0.append(line) } }
  var all: [String] { lines.withLock { $0 } }
}

@Suite struct SinkTests {
  @Test func loggingSinkWritesOneLinePerEvent() async {
    let lines = Lines()
    let sink = LoggingSink(write: lines.append)
    await sink.portConnected(1, .wired)
    await sink.update(
      1, PortState(connection: .wired, buttons: [.a, .z], stick: SIMD2(0.5, -1), l: 0.25))
    await sink.portDisconnected(1)
    #expect(
      lines.all == [
        "P1 connected (wired)",
        "P1 A+Z stick(+0.50,-1.00) c(+0.00,+0.00) L0.25 R0.00",
        "P1 disconnected",
      ])
  }

  @Test func nullSinkAcceptsEverything() async {
    let sink = NullSink()
    await sink.portConnected(2, .wireless)
    await sink.update(2, PortState())
    await sink.portDisconnected(2)
  }
}
