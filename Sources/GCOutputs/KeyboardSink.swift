import Foundation
import GCAdapterCore

/// Something that can post key events (CGEvent in the app, a recorder in tests).
public protocol KeyEventPoster: Sendable {
  func post(_ key: KeyCode, down: Bool)
}

/// Keyboard output mode: turns each port's state into key down/up events.
///
/// - Only ports with a mapping produce keys.
/// - Within one update, releases are posted before presses, each in key-code order.
/// - Keys shared between ports are reference-counted, so one port releasing a key does not
///   cut off another port still holding it.
/// - Disconnecting a port (or `releaseAll()`) releases everything it held: no stuck keys.
public actor KeyboardSink: OutputSink {
  private let poster: any KeyEventPoster
  private var mappers: [Int: KeyboardMapper]
  private var pressedByPort: [Int: Set<KeyCode>] = [:]
  private var holdCount: [KeyCode: Int] = [:]

  public init(mappings: [Int: KeyboardMapping], poster: any KeyEventPoster) {
    self.poster = poster
    self.mappers = mappings.mapValues(KeyboardMapper.init)
  }

  /// Keys currently held down by this sink.
  public var heldKeys: Set<KeyCode> { Set(holdCount.keys) }

  public func portConnected(_ port: Int, _ type: ConnectionType) {
    release(port: port)
  }

  public func portDisconnected(_ port: Int) {
    release(port: port)
  }

  public func update(_ port: Int, _ state: PortState) {
    guard var mapper = mappers[port] else { return }
    let desired = mapper.keys(for: state)
    mappers[port] = mapper
    apply(desired, port: port)
  }

  public func releaseAll() {
    for port in pressedByPort.keys.sorted() { release(port: port) }
  }

  private func release(port: Int) {
    mappers[port]?.reset()
    apply([], port: port)
  }

  private func apply(_ desired: Set<KeyCode>, port: Int) {
    let pressed = pressedByPort[port] ?? []
    for key in pressed.subtracting(desired).sorted() {
      let count = (holdCount[key] ?? 1) - 1
      holdCount[key] = count > 0 ? count : nil
      if count <= 0 { poster.post(key, down: false) }
    }
    for key in desired.subtracting(pressed).sorted() {
      let count = (holdCount[key] ?? 0) + 1
      holdCount[key] = count
      if count == 1 { poster.post(key, down: true) }
    }
    pressedByPort[port] = desired.isEmpty ? nil : desired
  }
}
