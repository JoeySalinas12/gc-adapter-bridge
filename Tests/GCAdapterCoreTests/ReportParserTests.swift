import GCAdapterCore
import Testing

/// One 9-byte port block.
func block(
  status: UInt8 = 0x10, b1: UInt8 = 0, b2: UInt8 = 0, sx: UInt8 = 128, sy: UInt8 = 128,
  cx: UInt8 = 128, cy: UInt8 = 128, l: UInt8 = 0, r: UInt8 = 0
) -> [UInt8] {
  [status, b1, b2, sx, sy, cx, cy, l, r]
}

let emptyBlock = [UInt8](repeating: 0, count: 9)

func report(_ ports: [[UInt8]], header: Bool = true, trailer: Bool = false) -> [UInt8] {
  (header ? [0x21] : []) + ports.flatMap { $0 } + (trailer ? [0x21] : [])
}

@Suite struct ReportParserTests {
  @Test(arguments: allFixtureNames)
  func parsesEveryFixtureReport(name: String) throws {
    for record in try loadFixture(name) {
      let parsed = try ReportParser.parse(record.bytes)
      #expect(parsed.ports.count == 4)
    }
  }

  @Test func decodesAllFields() throws {
    let bytes = report([
      block(status: 0x14, b1: 0x81, b2: 0x0A, sx: 1, sy: 2, cx: 3, cy: 4, l: 5, r: 6),
      block(status: 0x20), emptyBlock, emptyBlock,
    ])
    let parsed = try ReportParser.parse(bytes)
    let p1 = parsed.ports[0]
    #expect(p1.status == 0x14)
    #expect(p1.connection == .wired)
    #expect(p1.hasRumblePower)
    #expect(p1.buttons == [.a, .dUp, .z, .l])
    #expect(p1.stick == RawStick(x: 1, y: 2))
    #expect(p1.cStick == RawStick(x: 3, y: 4))
    #expect(p1.l == 5 && p1.r == 6)
    #expect(parsed.ports[1].connection == .wireless)
    #expect(parsed.ports[1].hasRumblePower == false)
    #expect(parsed.ports[2].connection == .none)
    #expect(parsed.hasRumblePower)
  }

  @Test func acceptsAllObservedLengths() throws {
    let ports = [block(b1: 0x01), emptyBlock, emptyBlock, emptyBlock]
    let with38 = try ReportParser.parse(report(ports, trailer: true))
    let with37 = try ReportParser.parse(report(ports))
    let with36 = try ReportParser.parse(report(ports, header: false))
    #expect(with38 == with37)
    #expect(with37 == with36)
    #expect(with38.ports[0].buttons == .a)
  }

  @Test(arguments: [0, 1, 9, 35, 39, 64])
  func rejectsWrongLengths(length: Int) {
    let bytes = [UInt8](repeating: 0x21, count: length)
    #expect(throws: ReportParserError.wrongLength(length)) { try ReportParser.parse(bytes) }
  }

  @Test(arguments: [37, 38])
  func rejectsWrongHeader(length: Int) {
    var bytes = [UInt8](repeating: 0, count: length)
    bytes[0] = 0x22
    #expect(throws: ReportParserError.wrongHeader(0x22)) { try ReportParser.parse(bytes) }
  }

  @Test(arguments: [
    (UInt8(0x00), ConnectionType.none), (0x10, .wired), (0x14, .wired),
    (0x20, .wireless), (0x24, .wireless), (0x30, .none), (0xF0, .none),
  ])
  func mapsStatusToConnection(status: UInt8, expected: ConnectionType) {
    #expect(ConnectionType(status: status) == expected)
  }

  @Test func ignoresUndefinedButtonBits() throws {
    let bytes = report([block(b2: 0xF0), emptyBlock, emptyBlock, emptyBlock])
    #expect(try ReportParser.parse(bytes).ports[0].buttons.isEmpty)
  }

  @Test func noRumblePowerWhenNoPortHasTheBit() throws {
    let parsed = try ReportParser.parse(
      report([block(status: 0x10), emptyBlock, emptyBlock, emptyBlock]))
    #expect(parsed.hasRumblePower == false)
  }

  // MARK: Button fixture

  static let expectedButtonOrder: [Buttons] = [
    .a, .b, .x, .y, .dLeft, .dRight, .dDown, .dUp, .start, .z, .r, .l,
  ]

  /// Contiguous runs of reports with any port-1 button held.
  static func pressSegments() throws -> [[Buttons]] {
    var segments: [[Buttons]] = []
    var current: [Buttons] = []
    for record in try loadFixture("p1_buttons_each") {
      let buttons = try ReportParser.parse(record.bytes).ports[0].buttons
      if buttons.isEmpty {
        if !current.isEmpty { segments.append(current) }
        current = []
      } else {
        current.append(buttons)
      }
    }
    if !current.isEmpty { segments.append(current) }
    return segments
  }

  @Test func buttonFixtureHasOneSegmentPerButton() throws {
    #expect(try Self.pressSegments().count == Self.expectedButtonOrder.count)
  }

  /// In each press segment the expected button is held for the whole segment and is the
  /// only button held for most of it. The D-Up segment contains a real 80 ms D-Left
  /// overlap from rolling the thumb across the D-pad (see docs/PROTOCOL.md).
  @Test(arguments: Array(expectedButtonOrder.enumerated()))
  func buttonSegmentMatchesExpectedBit(index: Int, expected: Buttons) throws {
    let segments = try Self.pressSegments()
    try #require(index < segments.count)
    let segment = segments[index]
    #expect(segment.allSatisfy { $0.contains(expected) })
    let alone = segment.filter { $0 == expected }.count
    #expect(alone * 2 > segment.count, "\(expected) alone in \(alone)/\(segment.count)")
  }

  // MARK: Property test

  @Test func randomReportsNeverCrashAndStayInRange() throws {
    var rng = SeededGenerator(seed: 0x6C0B_E028)
    for _ in 0..<10_000 {
      var bytes = (0..<37).map { _ in UInt8.random(in: 0...255, using: &rng) }
      bytes[0] = 0x21
      let parsed = try ReportParser.parse(bytes)
      #expect(parsed.ports.count == 4)
      for (index, port) in parsed.ports.enumerated() {
        #expect(Buttons.all.isSuperset(of: port.buttons))
        #expect(port.status == bytes[1 + index * 9])
        #expect(ConnectionType.allCases.contains(port.connection))
      }
    }
  }

  @Test func randomGarbageOnlyThrowsTypedErrors() {
    var rng = SeededGenerator(seed: 42)
    for _ in 0..<2_000 {
      let length = Int.random(in: 0...64, using: &rng)
      let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &rng) }
      do {
        _ = try ReportParser.parse(bytes)
      } catch {
        #expect(error == .wrongLength(length) || error == .wrongHeader(bytes.first ?? 0))
      }
    }
  }
}
