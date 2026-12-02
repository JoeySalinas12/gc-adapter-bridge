import Foundation
import GCAdapterCore
import Testing

@Suite struct FixtureTests {
  @Test(arguments: allFixtureNames)
  func loadsRecordedFixture(name: String) throws {
    let records = try loadFixture(name)
    #expect(records.count > 100)
    #expect(records.allSatisfy { $0.bytes.count == 38 })
    #expect(records.first?.tMs == 0)
    #expect(zip(records, records.dropFirst()).allSatisfy { $0.tMs <= $1.tMs })
  }

  @Test func parsesALine() throws {
    let record = try Fixture.parseLine(#"{"t_ms": 12.5, "len": 3, "hex": "21 0a ff"}"#)
    #expect(record == FixtureRecord(tMs: 12.5, bytes: [0x21, 0x0A, 0xFF]))
  }

  @Test func skipsBlankLines() throws {
    let records = try Fixture.parse(
      """
      {"t_ms": 0, "len": 1, "hex": "21"}

      {"t_ms": 16, "len": 1, "hex": "21"}

      """)
    #expect(records.count == 2)
  }

  @Test(arguments: [
    #"not json"#,
    #"{"t_ms": 0, "len": 2, "hex": "21"}"#,
    #"{"t_ms": 0, "len": 1, "hex": "zz"}"#,
    #"{"t_ms": 0, "len": 1, "hex": "2"}"#,
  ])
  func rejectsMalformedLines(line: String) {
    #expect(throws: FixtureError.self) { try Fixture.parseLine(line) }
  }

  @Test func reportsMissingFile() {
    #expect(throws: (any Error).self) {
      try Fixture.load(fixturesDirectory.appendingPathComponent("missing.jsonl"))
    }
  }
}
