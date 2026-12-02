import Foundation

/// Something that happened on the transport, in the order it happened.
public enum TransportEvent: Sendable, Equatable {
  /// An adapter was found and opened, and the start command was sent.
  case attached
  /// The adapter in use went away.
  case detached
  /// One raw input report and when it arrived.
  case report([UInt8], receivedAt: ContinuousClock.Instant)
  /// A recoverable problem, for logs and the UI.
  case error(String)
}

public enum TransportError: Error, Equatable, Sendable {
  case notAttached
  case ioError(Int32, String)
  case noReports
}

/// Delivers raw reports from the adapter and accepts rumble commands.
///
/// The plan sketched separate `reports` and `events` streams; a single ordered stream is
/// used instead so a consumer can never see a report from an adapter before its `.attached`
/// or after its `.detached`.
public protocol AdapterTransport: Sendable {
  /// Single-consumer stream of everything the transport observes. Finishes after `stop()`.
  var events: AsyncStream<TransportEvent> { get }
  /// Begins matching adapters. Throws only if the transport cannot start at all; a missing
  /// adapter is not an error (it may be plugged in later).
  func start() async throws
  /// Sets rumble for ports 1–4. `ports.count` must be 4.
  func setRumble(_ ports: [Bool]) async throws
  /// Turns rumble off, releases the adapter and finishes `events`.
  func stop() async
}
