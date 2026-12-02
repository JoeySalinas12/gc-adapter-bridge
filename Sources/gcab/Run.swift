import ArgumentParser
import BridgeEngine
import Foundation
import GCAdapterHID
import GCOutputs

/// Runs the engine against the real adapter and prints events.
struct Run: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Run the bridge engine against the adapter and print events.")

  enum SinkChoice: String, ExpressibleByArgument, CaseIterable {
    case log, none
  }

  @Option(help: "Output sink: log (print events) or none.")
  var sink: SinkChoice = .log

  @Option(help: "Stop after this many seconds (default: run until Ctrl-C).")
  var seconds: Double?

  func run() async throws {
    let transport = IOKitAdapterTransport()
    let sinks: [any OutputSink] =
      switch sink {
      case .log: [LoggingSink { print(timestamp(), $0) }]
      case .none: []
      }
    let engine = BridgeEngine(transport: transport, sinks: sinks)
    let watcher = TransportWatcher()
    try await engine.start()
    print(timestamp(), "Engine started; waiting for the adapter (Ctrl-C to quit)")
    let signals = SignalStopper(engine: engine)
    if let seconds {
      try await Task.sleep(for: .seconds(seconds))
    } else {
      await signals.waitForInterrupt()
    }
    await engine.stop()
    let errors = await engine.errors
    print(timestamp(), "Stopped. Reports processed: \(await engine.reportsProcessed)")
    for error in errors { print("  error: \(error)") }
    _ = watcher
  }
}

/// Placeholder kept for symmetry with future status output.
struct TransportWatcher {}

func timestamp() -> String {
  let formatter = DateFormatter()
  formatter.dateFormat = "HH:mm:ss.SSS"
  return formatter.string(from: Date())
}

/// Waits for SIGINT so the engine can turn rumble off before exiting.
final class SignalStopper: Sendable {
  private let source: any DispatchSourceSignal
  private let stream: AsyncStream<Void>
  private let continuation: AsyncStream<Void>.Continuation

  init(engine: BridgeEngine) {
    signal(SIGINT, SIG_IGN)
    (stream, continuation) = AsyncStream.makeStream()
    source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    let continuation = continuation
    source.setEventHandler { continuation.yield() }
    source.resume()
  }

  func waitForInterrupt() async {
    for await _ in stream { return }
  }
}
