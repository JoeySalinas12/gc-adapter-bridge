import Foundation
import GCAdapterCore

/// Receives controller events from the engine. Calls arrive in order, one at a time.
public protocol OutputSink: Sendable {
  func portConnected(_ port: Int, _ type: ConnectionType) async
  func portDisconnected(_ port: Int) async
  func update(_ port: Int, _ state: PortState) async
}

/// Discards everything. Useful for benchmarks and tests.
public struct NullSink: OutputSink {
  public init() {}
  public func portConnected(_ port: Int, _ type: ConnectionType) async {}
  public func portDisconnected(_ port: Int) async {}
  public func update(_ port: Int, _ state: PortState) async {}
}

/// Writes one line per event, e.g. for `gcab run --sink log`.
public struct LoggingSink: OutputSink {
  private let write: @Sendable (String) -> Void

  public init(write: @escaping @Sendable (String) -> Void = { print($0) }) {
    self.write = write
  }

  public func portConnected(_ port: Int, _ type: ConnectionType) async {
    write("P\(port) connected (\(type.rawValue))")
  }

  public func portDisconnected(_ port: Int) async {
    write("P\(port) disconnected")
  }

  public func update(_ port: Int, _ state: PortState) async {
    write("P\(port) \(Self.describe(state))")
  }

  /// Compact one-line rendering of a state.
  public static func describe(_ state: PortState) -> String {
    func f(_ v: Float) -> String { String(format: "%+.2f", v) }
    func t(_ v: Float) -> String { String(format: "%.2f", v) }
    return
      "\(state.buttons) stick(\(f(state.stick.x)),\(f(state.stick.y))) "
      + "c(\(f(state.cStick.x)),\(f(state.cStick.y))) L\(t(state.l)) R\(t(state.r))"
  }
}
