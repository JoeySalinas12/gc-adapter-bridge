import Foundation
import GCAdapterCore

let fixturesDirectory = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

let allFixtureNames = [
  "p1_wired_idle", "p1_buttons_each", "p1_main_stick_circle", "p1_cstick_circle",
  "p1_triggers_sweep", "ports_hotplug", "no_gray_cable_idle",
]

func loadFixture(_ name: String) throws -> [FixtureRecord] {
  try Fixture.load(fixturesDirectory.appendingPathComponent("\(name).jsonl"))
}

func state(
  buttons: Buttons = [], stick: SIMD2<Float> = .zero, cStick: SIMD2<Float> = .zero,
  l: Float = 0, r: Float = 0
) -> PortState {
  PortState(connection: .wired, buttons: buttons, stick: stick, cStick: cStick, l: l, r: r)
}
