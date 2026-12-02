import Foundation

/// What is plugged into a port, from the high nibble of the status byte.
public enum ConnectionType: String, CaseIterable, Sendable, Codable {
  case none, wired, wireless

  public init(status: UInt8) {
    switch status >> 4 {
    case 0x1: self = .wired
    case 0x2: self = .wireless
    default: self = .none
    }
  }
}

/// The 12 digital buttons. Bits 0–7 mirror buttons byte 1, bits 8–11 the low nibble of
/// buttons byte 2 (see docs/PROTOCOL.md).
public struct Buttons: OptionSet, Sendable, Hashable, Codable, CustomStringConvertible {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  /// Decodes the two button bytes of a port block. Undefined bits are dropped.
  public init(byte1: UInt8, byte2: UInt8) {
    self.init(rawValue: (UInt16(byte1) | UInt16(byte2) << 8) & Self.all.rawValue)
  }

  public static let a = Buttons(rawValue: 1 << 0)
  public static let b = Buttons(rawValue: 1 << 1)
  public static let x = Buttons(rawValue: 1 << 2)
  public static let y = Buttons(rawValue: 1 << 3)
  public static let dLeft = Buttons(rawValue: 1 << 4)
  public static let dRight = Buttons(rawValue: 1 << 5)
  public static let dDown = Buttons(rawValue: 1 << 6)
  public static let dUp = Buttons(rawValue: 1 << 7)
  public static let start = Buttons(rawValue: 1 << 8)
  public static let z = Buttons(rawValue: 1 << 9)
  public static let r = Buttons(rawValue: 1 << 10)
  public static let l = Buttons(rawValue: 1 << 11)
  public static let all = Buttons(rawValue: 0x0FFF)

  /// Every single button with its display name, in bit order.
  public static let named: [(Buttons, String)] = [
    (.a, "A"), (.b, "B"), (.x, "X"), (.y, "Y"), (.dLeft, "Left"), (.dRight, "Right"),
    (.dDown, "Down"), (.dUp, "Up"), (.start, "Start"), (.z, "Z"), (.r, "R"), (.l, "L"),
  ]

  public var description: String {
    let names = Self.named.filter { contains($0.0) }.map(\.1)
    return names.isEmpty ? "-" : names.joined(separator: "+")
  }
}

/// Raw 8-bit stick position, 0–255 per axis, y up = higher.
public struct RawStick: Sendable, Hashable, Codable {
  public var x: UInt8
  public var y: UInt8
  public init(x: UInt8, y: UInt8) {
    self.x = x
    self.y = y
  }
}

/// One decoded 9-byte port block, unmodified values.
public struct RawPort: Sendable, Hashable {
  public var status: UInt8
  public var buttons: Buttons
  public var stick: RawStick
  public var cStick: RawStick
  public var l: UInt8
  public var r: UInt8

  public init(
    status: UInt8 = 0, buttons: Buttons = [], stick: RawStick = RawStick(x: 128, y: 128),
    cStick: RawStick = RawStick(x: 128, y: 128), l: UInt8 = 0, r: UInt8 = 0
  ) {
    self.status = status
    self.buttons = buttons
    self.stick = stick
    self.cStick = cStick
    self.l = l
    self.r = r
  }

  /// Decodes a 9-byte port block. `block` must have at least 9 elements.
  init(block: ArraySlice<UInt8>) {
    let b = Array(block)
    self.init(
      status: b[0], buttons: Buttons(byte1: b[1], byte2: b[2]),
      stick: RawStick(x: b[3], y: b[4]), cStick: RawStick(x: b[5], y: b[6]), l: b[7], r: b[8])
  }

  public var connection: ConnectionType { ConnectionType(status: status) }

  /// Status bit 0x04, believed to mean the gray power plug is connected (unverified).
  public var hasRumblePower: Bool { status & 0x04 != 0 }
}

/// One parsed input report.
public struct AdapterReport: Sendable, Hashable {
  /// Always 4 ports; index 0 is port 1.
  public var ports: [RawPort]

  public init(ports: [RawPort]) { self.ports = ports }

  /// True when any port reports the rumble-power bit.
  public var hasRumblePower: Bool { ports.contains(where: \.hasRumblePower) }
}

public enum ReportParserError: Error, Equatable, Sendable {
  case wrongLength(Int)
  case wrongHeader(UInt8)
}

/// Turns raw input report bytes into an `AdapterReport`. Never traps.
public enum ReportParser {
  public static let header: UInt8 = 0x21
  public static let portBlockSize = 9
  public static let payloadSize = AdapterIdentity.portCount * portBlockSize

  /// Accepts 38 bytes (header, 36 payload, trailing byte as seen on macOS), 37 bytes
  /// (header + payload) or 36 bytes (payload only).
  public static func parse(_ bytes: [UInt8]) throws(ReportParserError) -> AdapterReport {
    let payloadStart: Int
    switch bytes.count {
    case payloadSize + 1, payloadSize + 2:
      guard bytes[0] == header else { throw .wrongHeader(bytes[0]) }
      payloadStart = 1
    case payloadSize:
      payloadStart = 0
    default:
      throw .wrongLength(bytes.count)
    }
    let ports = (0..<AdapterIdentity.portCount).map { index in
      let start = payloadStart + index * portBlockSize
      return RawPort(block: bytes[start..<start + portBlockSize])
    }
    return AdapterReport(ports: ports)
  }
}
