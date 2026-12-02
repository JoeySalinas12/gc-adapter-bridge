import Foundation

/// One recorded report from a `.jsonl` fixture.
public struct FixtureRecord: Sendable, Hashable {
  /// Milliseconds since the first report of the recording.
  public var tMs: Double
  public var bytes: [UInt8]

  public init(tMs: Double, bytes: [UInt8]) {
    self.tMs = tMs
    self.bytes = bytes
  }
}

public enum FixtureError: Error, Equatable, Sendable {
  case malformedLine(String)
}

/// Reads fixture files written by `gcab record`:
/// `{"t_ms": 12.4, "len": 38, "hex": "21 10 00 ..."}` per line.
public enum Fixture {
  private struct Line: Decodable {
    var tMs: Double
    var len: Int
    var hex: String

    enum CodingKeys: String, CodingKey {
      case tMs = "t_ms"
      case len, hex
    }
  }

  public static func load(_ url: URL) throws -> [FixtureRecord] {
    try parse(String(contentsOf: url, encoding: .utf8))
  }

  public static func parse(_ text: String) throws -> [FixtureRecord] {
    try text.split(whereSeparator: \.isNewline)
      .filter { !$0.allSatisfy(\.isWhitespace) }
      .map { try parseLine(String($0)) }
  }

  public static func parseLine(_ line: String) throws -> FixtureRecord {
    guard let decoded = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)),
      let bytes = decodeHex(decoded.hex), bytes.count == decoded.len
    else { throw FixtureError.malformedLine(line) }
    return FixtureRecord(tMs: decoded.tMs, bytes: bytes)
  }

  /// Space-separated two-digit hex bytes.
  static func decodeHex(_ hex: String) -> [UInt8]? {
    var bytes: [UInt8] = []
    for token in hex.split(separator: " ") {
      guard token.count == 2, let byte = UInt8(token, radix: 16) else { return nil }
      bytes.append(byte)
    }
    return bytes
  }
}
