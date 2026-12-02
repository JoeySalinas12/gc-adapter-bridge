import Foundation
import GCAdapterCore
import GCOutputs
import Testing

typealias K = KeyCode

@Suite struct KeyboardMappingTests {
  @Test func defaultProfileMapsEveryButton() {
    let mapping = KeyboardMapping.default
    #expect(Set(mapping.buttons.keys) == Set(ButtonName.allCases))
    #expect(mapping.buttons[.a] == Key.x)
    #expect(mapping.buttons[.start] == Key.returnKey)
    #expect(mapping.mainStick?.up == Key.upArrow)
    #expect(mapping.mainStick?.mode == .eightWay)
    #expect(mapping.cStick?.mode == .fourWay)
    #expect(mapping.lTrigger?.key == mapping.buttons[.l])
  }

  @Test func roundTripsThroughJSON() throws {
    let data = try JSONEncoder().encode(KeyboardMapping.default)
    #expect(try JSONDecoder().decode(KeyboardMapping.self, from: data) == .default)
  }

  @Test func decodesAHandWrittenProfileWithDefaults() throws {
    let json = #"""
      {"name": "minimal", "buttons": {"a": 49, "start": 36},
       "mainStick": {"up": 13, "down": 1, "left": 0, "right": 2, "mode": "fourWay"}}
      """#
    let mapping = try JSONDecoder().decode(KeyboardMapping.self, from: Data(json.utf8))
    #expect(mapping.name == "minimal")
    #expect(mapping.buttons == [.a: 49, .start: 36])
    #expect(mapping.mainStick?.mode == .fourWay)
    #expect(mapping.cStick == nil && mapping.lTrigger == nil)
    #expect(mapping.stickPress == 0.5 && mapping.stickRelease == 0.35)
  }

  @Test func buttonNamesCoverEveryButtonBit() {
    #expect(ButtonName.allCases.reduce(Buttons()) { $0.union($1.button) } == Buttons.all)
  }
}

@Suite struct KeyboardMapperTests {
  var mapper = KeyboardMapper(mapping: .default)
  let arrows = KeyboardMapping.default.mainStick!

  @Test mutating func mapsButtonsToKeys() {
    #expect(
      mapper.keys(for: state(buttons: [.a, .start, .dLeft])) == [Key.x, Key.returnKey, Key.f])
    #expect(mapper.keys(for: state()).isEmpty)
  }

  @Test mutating func ignoresUnmappedButtons() {
    var mapping = KeyboardMapping.default
    mapping.buttons[.b] = nil
    var m = KeyboardMapper(mapping: mapping)
    #expect(m.keys(for: state(buttons: .b)).isEmpty)
  }

  // Hysteresis: press at 0.5, release below 0.35.
  @Test(arguments: [
    ([Float(0.49)], false), ([0.5], true), ([0.5, 0.36], true), ([0.5, 0.35], true),
    ([0.5, 0.34], false), ([0.5, 0.34, 0.49], false), ([0.5, 0.34, 0.5], true),
  ])
  mutating func stickHysteresis(sequence: [Float], heldAtEnd: Bool) {
    var keys: Set<K> = []
    for x in sequence { keys = mapper.keys(for: state(stick: SIMD2(x, 0))) }
    #expect(keys.contains(arrows.right) == heldAtEnd)
    #expect(keys.subtracting([arrows.right]).isEmpty)
  }

  @Test mutating func negativeDirections() {
    #expect(mapper.keys(for: state(stick: SIMD2(-0.8, 0))) == [arrows.left])
    #expect(mapper.keys(for: state(stick: SIMD2(0, -0.8))) == [arrows.down])
    #expect(mapper.keys(for: state(stick: SIMD2(0, 0.8))) == [arrows.up])
  }

  @Test mutating func eightWayPressesDiagonals() {
    let d = Float(0.7071)
    #expect(mapper.keys(for: state(stick: SIMD2(d, d))) == [arrows.up, arrows.right])
    #expect(mapper.keys(for: state(stick: SIMD2(-d, -d))) == [arrows.down, arrows.left])
  }

  @Test mutating func fourWayPicksOneDirection() {
    let c = KeyboardMapping.default.cStick!
    #expect(mapper.keys(for: state(cStick: SIMD2(0.7, 0.6))) == [c.right])
    // Held direction sticks until another clearly dominates and passes the press threshold.
    #expect(mapper.keys(for: state(cStick: SIMD2(0.6, 0.65))) == [c.up])
    #expect(mapper.keys(for: state(cStick: SIMD2(0.45, 0.4))) == [c.up])
    #expect(mapper.keys(for: state(cStick: SIMD2(0.45, 0.3))) == [])
    #expect(mapper.keys(for: state(cStick: SIMD2(0.45, 0.3))) == [])
    #expect(mapper.keys(for: state(cStick: SIMD2(0.51, 0.3))) == [c.right])
  }

  @Test mutating func fourWayKeepsHeldDirectionWhenOtherIsBelowPress() {
    let c = KeyboardMapping.default.cStick!
    _ = mapper.keys(for: state(cStick: SIMD2(0.6, 0)))
    #expect(mapper.keys(for: state(cStick: SIMD2(0.4, 0.45))) == [c.right])
  }

  @Test(arguments: [
    ([Float(0.49)], false), ([0.5], true), ([0.5, 0.36], true), ([0.5, 0.34], false),
  ])
  mutating func triggerThresholdWithHysteresis(sequence: [Float], heldAtEnd: Bool) {
    var keys: Set<K> = []
    for l in sequence { keys = mapper.keys(for: state(l: l)) }
    #expect(keys.contains(Key.q) == heldAtEnd)
  }

  @Test mutating func triggerAndDigitalShareAKeyWithoutDuplicates() {
    #expect(mapper.keys(for: state(buttons: .r, r: 1)) == [Key.w])
  }

  @Test mutating func resetForgetsHeldDirections() {
    _ = mapper.keys(for: state(stick: SIMD2(0.6, 0)))
    #expect(mapper.keys(for: state(stick: SIMD2(0.4, 0))) == [arrows.right])
    mapper.reset()
    #expect(mapper.keys(for: state(stick: SIMD2(0.4, 0))).isEmpty)
  }

  @Test func noStickOrTriggerMappingMeansNoKeys() {
    var mapping = KeyboardMapping.default
    mapping.mainStick = nil
    mapping.cStick = nil
    mapping.lTrigger = nil
    mapping.rTrigger = nil
    mapping.buttons = [:]
    var m = KeyboardMapper(mapping: mapping)
    #expect(m.keys(for: state(stick: SIMD2(1, 0), cStick: SIMD2(0, 1), l: 1, r: 1)).isEmpty)
  }
}
