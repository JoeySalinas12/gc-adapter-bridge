import Foundation
import GCAdapterCore
import Synchronization

/// Scripted transport for tests and the app's smoke-test mode. Replays steps when started
/// and records every rumble command.
public final class FakeTransport: AdapterTransport {
  public enum Step: Sendable, Equatable {
    case attach
    case detach
    case report([UInt8])
    case error(String)
  }

  public let events: AsyncStream<TransportEvent>
  private let continuation: AsyncStream<TransportEvent>.Continuation
  private let script: [Step]
  private let finishAfterScript: Bool
  private let state = Mutex(State())

  private struct State {
    var attached = false
    var started = false
    var stopped = false
    var rumbleCalls: [[Bool]] = []
    var failRumble = false
  }

  /// - Parameters:
  ///   - script: steps replayed in order by `start()`.
  ///   - finishAfterScript: finish `events` after the last step (tests); otherwise stay open
  ///     until `stop()`.
  public init(script: [Step], finishAfterScript: Bool = true) {
    (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    self.script = script
    self.finishAfterScript = finishAfterScript
  }

  /// Attach, then replay every fixture record as a report.
  public convenience init(fixture: [FixtureRecord], finishAfterScript: Bool = true) {
    self.init(
      script: [.attach] + fixture.map { .report($0.bytes) }, finishAfterScript: finishAfterScript)
  }

  /// Every rumble command received, oldest first.
  public var rumbleCalls: [[Bool]] { state.withLock { $0.rumbleCalls } }
  public var isStopped: Bool { state.withLock { $0.stopped } }

  /// Make subsequent `setRumble` calls throw.
  public func failRumble(_ fail: Bool) { state.withLock { $0.failRumble = fail } }

  public func start() async throws {
    let alreadyStarted = state.withLock { state in
      defer { state.started = true }
      return state.started
    }
    guard !alreadyStarted else { return }
    for step in script {
      switch step {
      case .attach:
        state.withLock { $0.attached = true }
        continuation.yield(.attached)
      case .detach:
        state.withLock { $0.attached = false }
        continuation.yield(.detached)
      case .report(let bytes):
        continuation.yield(.report(bytes, receivedAt: .now))
      case .error(let message):
        continuation.yield(.error(message))
      }
    }
    if finishAfterScript { continuation.finish() }
  }

  public func setRumble(_ ports: [Bool]) async throws {
    try state.withLock { state in
      guard state.attached, !state.stopped else { throw TransportError.notAttached }
      guard !state.failRumble else { throw TransportError.ioError(-1, "fake failure") }
      state.rumbleCalls.append(ports)
    }
  }

  public func stop() async {
    state.withLock {
      $0.stopped = true
      $0.attached = false
    }
    continuation.finish()
  }
}
