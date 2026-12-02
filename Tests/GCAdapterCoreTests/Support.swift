import Foundation
import GCAdapterCore

/// Location of the recorded fixtures (`Tests/Fixtures`).
let fixturesDirectory = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appendingPathComponent("Fixtures")

/// Every recorded fixture name, without extension.
let allFixtureNames = [
  "p1_wired_idle", "p1_buttons_each", "p1_main_stick_circle", "p1_cstick_circle",
  "p1_triggers_sweep", "ports_hotplug", "no_gray_cable_idle",
]

func fixtureURL(_ name: String) -> URL {
  fixturesDirectory.appendingPathComponent("\(name).jsonl")
}

func loadFixture(_ name: String) throws -> [FixtureRecord] {
  try Fixture.load(fixtureURL(name))
}

/// Deterministic generator for property tests (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
