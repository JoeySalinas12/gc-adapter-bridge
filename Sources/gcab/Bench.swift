import ArgumentParser
import BridgeEngine
import Foundation
import GCAdapterHID
import GCOutputs
import Synchronization

/// Measures report-to-sink processing latency and the adapter's report rate.
struct Bench: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Measure processing latency (report arrival → sinks done) and report rate.")

  @Option(help: "Seconds to measure.")
  var seconds: Double = 10

  @Option(help: "Write a JSON summary here.")
  var json: String?

  /// Processing budget from PLAN.md: p99 < 1 ms.
  static let budgetMicroseconds = 1000.0

  struct Summary: Codable {
    var seconds: Double
    var reports: Int
    var reportRateHz: Double
    var intervalMsMean: Double
    var intervalMsP99: Double
    var latencyUsP50: Double
    var latencyUsP99: Double
    var latencyUsMax: Double
    var budgetUsP99: Double
    var pass: Bool
  }

  func run() async throws {
    let samples = Mutex<[(at: ContinuousClock.Instant, latency: Duration)]>([])
    let engine = BridgeEngine(
      transport: IOKitAdapterTransport(), sinks: [NullSink()],
      latencyObserver: { latency in
        samples.withLock { $0.append((.now, latency)) }
      })
    try await engine.start()
    print("Measuring for \(seconds) s ...")
    try await Task.sleep(for: .seconds(seconds))
    await engine.stop()

    let collected = samples.withLock { $0 }
    guard collected.count > 2 else {
      print("Only \(collected.count) reports received. Is the adapter plugged in?")
      throw ExitCode(2)
    }
    let latencies = collected.map { $0.latency.microseconds }.sorted()
    let intervals = zip(collected, collected.dropFirst())
      .map { ($1.at - $0.at).microseconds / 1000 }.sorted()
    let span = (collected.last!.at - collected.first!.at).microseconds / 1_000_000
    let p99 = percentile(latencies, 0.99)
    let summary = Summary(
      seconds: seconds, reports: collected.count,
      reportRateHz: Double(collected.count - 1) / span,
      intervalMsMean: intervals.reduce(0, +) / Double(intervals.count),
      intervalMsP99: percentile(intervals, 0.99),
      latencyUsP50: percentile(latencies, 0.5), latencyUsP99: p99,
      latencyUsMax: latencies.last!, budgetUsP99: Self.budgetMicroseconds,
      pass: p99 < Self.budgetMicroseconds)

    print(
      String(
        format: """
          Reports: %d over %.1f s → %.1f Hz (interval mean %.2f ms, p99 %.2f ms)
          Processing latency: p50 %.1f µs, p99 %.1f µs, max %.1f µs  (budget p99 < %.0f µs) %@
          """, summary.reports, span, summary.reportRateHz, summary.intervalMsMean,
        summary.intervalMsP99, summary.latencyUsP50, summary.latencyUsP99,
        summary.latencyUsMax, Self.budgetMicroseconds, summary.pass ? "✅" : "❌"))
    if let json {
      try writeJSON(summary, to: json)
    }
    if !summary.pass { throw ExitCode(1) }
  }
}

func percentile(_ sorted: [Double], _ p: Double) -> Double {
  guard !sorted.isEmpty else { return 0 }
  let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded(.up)))
  return sorted[index]
}

func writeJSON<T: Encodable>(_ value: T, to path: String, quiet: Bool = false) throws {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  encoder.keyEncodingStrategy = .convertToSnakeCase
  let url = URL(fileURLWithPath: path)
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try encoder.encode(value).write(to: url)
  if !quiet { print("Wrote \(url.path)") }
}

extension Duration {
  var microseconds: Double {
    Double(components.seconds) * 1e6 + Double(components.attoseconds) / 1e12
  }
}
