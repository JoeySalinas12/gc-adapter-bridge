import Foundation
import GCAdapterHID
import Testing

/// Hardware-in-the-loop tests. Run with `make hw-test` (sets GCAB_HARDWARE=1).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GCAB_HARDWARE"] == "1"))
struct HardwareTests {
  @Test func transportTargetsTheAdapter() {
    #expect(GCAdapterHID.matchDescription == "057e:0337")
  }
}
