import Foundation
import GCAdapterCore
import GCAdapterHID
import Testing

let hardwareEnabled = ProcessInfo.processInfo.environment["GCAB_HARDWARE"] == "1"

/// Report rate measured in Phase 2 (docs/PROTOCOL.md).
let expectedReportRate = 62.5

/// Collects transport events until `done` returns true or `duration` passes.
/// The transport is always stopped by the deadline so a missing adapter fails instead of
/// hanging; with `stopWhenDone: false` it is left running when `done` returns true first.
func collect(
  _ transport: IOKitAdapterTransport, for duration: Duration, stopWhenDone: Bool = true,
  until done: @escaping @Sendable ([TransportEvent]) -> Bool = { _ in false }
) async throws -> [(TransportEvent, Duration)] {
  let start = ContinuousClock.now
  let stopper = Task {
    try await Task.sleep(for: duration)
    await transport.stop()
  }
  try await transport.start()
  var seen: [(TransportEvent, Duration)] = []
  for await event in transport.events {
    seen.append((event, ContinuousClock.now - start))
    if done(seen.map(\.0)) { break }
  }
  stopper.cancel()
  if stopWhenDone { await transport.stop() }
  return seen
}

/// Hardware-in-the-loop tests. Run with `make hw-test` (sets GCAB_HARDWARE=1) with the
/// adapter plugged in.
@Suite(.enabled(if: hardwareEnabled), .serialized)
struct HardwareTests {
  @Test func transportTargetsTheAdapter() {
    #expect(GCAdapterHID.matchDescription == "057e:0337")
  }

  @Test(.timeLimit(.minutes(1)))
  func attachesAndFirstReportArrivesWithinTwoSeconds() async throws {
    let transport = IOKitAdapterTransport()
    let seen = try await collect(transport, for: .seconds(3)) { events in
      events.contains { if case .report = $0 { true } else { false } }
    }
    await transport.stop()
    #expect(seen.first?.0 == .attached)
    let firstReport = try #require(
      seen.first { if case .report = $0.0 { true } else { false } })
    #expect(firstReport.1 < .seconds(2), "first report after \(firstReport.1)")
    if case .report(let bytes, _) = firstReport.0 {
      #expect(throws: Never.self) { try ReportParser.parse(bytes) }
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func reportRateMatchesPhaseTwoWithinTwentyPercent() async throws {
    let transport = IOKitAdapterTransport()
    let seen = try await collect(transport, for: .seconds(5.5))
    let times = seen.compactMap { event, _ -> ContinuousClock.Instant? in
      if case .report(_, let at) = event { at } else { nil }
    }
    try #require(times.count > 10)
    // Skip the first 0.5 s, then measure over the rest.
    let measured = times.filter { $0 >= times[0] + .milliseconds(500) }
    let span = measured.last! - measured.first!
    let seconds = Double(span.components.seconds) + Double(span.components.attoseconds) / 1e18
    let rate = Double(measured.count - 1) / seconds
    #expect(
      abs(rate - expectedReportRate) <= expectedReportRate * 0.2,
      "measured \(rate) Hz, expected \(expectedReportRate) Hz ± 20%")
  }

  @Test(.timeLimit(.minutes(1)))
  func rumbleOnAndOffSucceed() async throws {
    let transport = IOKitAdapterTransport()
    let seen = try await collect(transport, for: .seconds(3), stopWhenDone: false) { events in
      events.contains { if case .report = $0 { true } else { false } }
    }
    try #require(seen.contains { if case .report = $0.0 { true } else { false } })
    try await transport.setRumble([true, false, false, false])
    try await Task.sleep(for: .milliseconds(300))
    try await transport.setRumble([false, false, false, false])
    await transport.stop()
  }

  @Test(.timeLimit(.minutes(1)))
  func stopFinishesTheEventStreamAndRejectsRumble() async throws {
    let transport = IOKitAdapterTransport()
    try await transport.start()
    await transport.stop()
    for await _ in transport.events {}
    await #expect(throws: TransportError.notAttached) {
      try await transport.setRumble([true, false, false, false])
    }
  }
}
