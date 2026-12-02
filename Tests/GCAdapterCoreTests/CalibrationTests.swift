import Foundation
import GCAdapterCore
import Testing

func ports(_ name: String, port: Int = 0) throws -> [RawPort] {
  try loadFixture(name).map { try ReportParser.parse($0.bytes).ports[port] }
}

func magnitude(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }

/// Index 0...7 of the 45° sector a direction falls in (0 = right, 2 = up).
func sector(_ v: SIMD2<Float>) -> Int {
  let degrees = atan2(Double(v.y), Double(v.x)) * 180 / .pi
  return Int(
    ((degrees + 22.5).truncatingRemainder(dividingBy: 360) + 360)
      .truncatingRemainder(dividingBy: 360) / 45)
}

@Suite struct CalibrationTests {
  let settings = CalibrationSettings()

  @Test(arguments: ["p1_wired_idle", "no_gray_cable_idle"])
  func idleNormalizesToExactlyZero(name: String) throws {
    let raw = try ports(name)
    let calibration = try #require(Calibration.measure(Array(raw.prefix(settings.centerSamples))))
    for port in raw {
      let state = calibration.normalize(port, settings: settings)
      #expect(state.stick == .zero)
      #expect(state.cStick == .zero)
      #expect(state.l == 0 && state.r == 0)
      #expect(state.connection == .wired)
      #expect(state.buttons.isEmpty)
    }
  }

  @Test(arguments: [("p1_main_stick_circle", true), ("p1_cstick_circle", false)])
  func circleReachesFullRangeInAllEightDirections(name: String, mainStick: Bool) throws {
    let raw = try ports(name)
    let calibration = try #require(Calibration.measure(Array(raw.prefix(settings.centerSamples))))
    var best = [Float](repeating: 0, count: 8)
    for port in raw {
      let state = calibration.normalize(port, settings: settings)
      let v = mainStick ? state.stick : state.cStick
      let other = mainStick ? state.cStick : state.stick
      #expect(other == .zero)
      #expect(magnitude(v) <= 1.0001)
      best[sector(v)] = max(best[sector(v)], magnitude(v))
    }
    for (direction, peak) in best.enumerated() {
      #expect(peak >= 0.95, "direction \(direction * 45)° peaked at \(peak)")
    }
  }

  @Test func triggersSweepFromZeroToOne() throws {
    let raw = try ports("p1_triggers_sweep")
    let calibration = try #require(Calibration.measure(Array(raw.prefix(settings.centerSamples))))
    let states = raw.map { calibration.normalize($0, settings: settings) }
    #expect(states.first?.l == 0 && states.first?.r == 0)
    #expect(states.map(\.l).max() == 1)
    #expect(states.map(\.r).max() == 1)
    #expect(states.allSatisfy { (0...1).contains($0.l) && (0...1).contains($0.r) })
    // The digital click only happens near full travel.
    #expect(states.filter { $0.buttons.contains(.l) }.allSatisfy { $0.l > 0.95 })
    #expect(states.filter { $0.buttons.contains(.r) }.allSatisfy { $0.r > 0.95 })
  }

  /// "Applying calibration twice gives the same result as applying it once": measuring a
  /// calibration from data it already describes yields the same calibration and the same
  /// normalized output, and clamping a normalized state again changes nothing.
  @Test func calibrationIsIdempotent() throws {
    let raw = try ports("p1_main_stick_circle")
    let first = try #require(Calibration.measure(Array(raw.prefix(4))))
    let second = try #require(Calibration.measure(Array(raw.prefix(4))))
    #expect(first == second)
    for port in raw {
      let once = first.normalize(port, settings: settings)
      #expect(once == second.normalize(port, settings: settings))
      #expect(once.clamped() == once)
    }
  }

  @Test func measureAveragesSamples() throws {
    let samples = [
      RawPort(stick: RawStick(x: 120, y: 100), cStick: RawStick(x: 130, y: 140), l: 10, r: 30),
      RawPort(stick: RawStick(x: 122, y: 104), cStick: RawStick(x: 132, y: 142), l: 20, r: 40),
    ]
    let calibration = try #require(Calibration.measure(samples))
    #expect(calibration.stickCenter == SIMD2(121, 102))
    #expect(calibration.cStickCenter == SIMD2(131, 141))
    #expect(calibration.lRest == 15 && calibration.rRest == 35)
    #expect(Calibration.measure([]) == nil)
  }

  @Test func nominalCalibrationCentersAt128() {
    let state = Calibration.nominal.normalize(RawPort(status: 0x10), settings: settings)
    #expect(state.stick == .zero && state.cStick == .zero)
    #expect(state.l == 0 && state.r == 0)
  }

  @Test func yAxisUpIsPositiveAndXRightIsPositive() {
    let port = RawPort(stick: RawStick(x: 228, y: 228), cStick: RawStick(x: 28, y: 28))
    let state = Calibration.nominal.normalize(port, settings: settings)
    #expect(state.stick.x > 0.5 && state.stick.y > 0.5)
    #expect(state.cStick.x < -0.5 && state.cStick.y < -0.5)
  }

  // MARK: Dead zones

  @Test(arguments: [
    (Float(0.0), Float(0.0)), (0.05, 0), (0.0999, 0), (0.1, 0), (0.55, 0.5), (1.0, 1.0),
    (1.5, 1.0),
  ])
  func radialDeadZoneRescalesMagnitude(input: Float, expected: Float) {
    for angle in stride(from: Float(0), to: 2 * .pi, by: .pi / 4) {
      let v = SIMD2(cos(angle), sin(angle)) * input
      let out = DeadZone.radial(v, deadZone: 0.1)
      #expect(abs(magnitude(out) - expected) < 1e-5)
      if expected > 0 {
        // Direction is preserved.
        #expect(abs(atan2(out.y, out.x) - atan2(v.y, v.x)) < 1e-4)
      }
    }
  }

  @Test(arguments: [
    (Float(-0.5), Float(0)), (0, 0), (0.05, 0), (0.1, 0), (0.55, 0.5), (1, 1), (3, 1),
  ])
  func linearDeadZoneRescales(input: Float, expected: Float) {
    #expect(abs(DeadZone.linear(input, deadZone: 0.1) - expected) < 1e-5)
  }

  @Test func zeroDeadZoneOnlyClamps() {
    #expect(DeadZone.radial(SIMD2(0.3, 0), deadZone: 0) == SIMD2(0.3, 0))
    #expect(DeadZone.linear(0.3, deadZone: 0) == 0.3)
  }

  @Test func clampMagnitudeKeepsInRangeValuesExactly() {
    let inside = SIMD2<Float>(0.6, -0.7)
    #expect(DeadZone.clampMagnitude(inside) == inside)
    #expect(DeadZone.clampMagnitude(SIMD2(3, 4)) == SIMD2(0.6, 0.8))
    #expect(DeadZone.clampMagnitude(SIMD2(.infinity, 0)) == .zero)
  }

  @Test func clampedFixesOutOfRangeState() {
    let wild = PortState(stick: SIMD2(2, 0), cStick: SIMD2(.nan, 0), l: -1, r: 9)
    #expect(!wild.isFiniteAndInRange)
    let fixed = wild.clamped()
    #expect(fixed == PortState(stick: SIMD2(1, 0), cStick: .zero, l: 0, r: 1))
    #expect(fixed.isFiniteAndInRange)
  }

  @Test func nonFiniteInputsBecomeZero() {
    #expect(DeadZone.radial(SIMD2(.nan, 1), deadZone: 0.1) == .zero)
    #expect(DeadZone.linear(.infinity, deadZone: 0.1) == 0)
    #expect(DeadZone.linear(.nan, deadZone: 0.1) == 0)
  }

  @Test func degenerateSettingsStayFiniteAndInRange() {
    var bad = CalibrationSettings()
    bad.stickRadius = 0
    bad.cStickRadius = -5
    bad.triggerFullPress = 0
    bad.stickDeadZone = 1
    bad.triggerDeadZone = 2
    let port = RawPort(
      status: 0x10, stick: RawStick(x: 255, y: 0), cStick: RawStick(x: 0, y: 255), l: 255, r: 3)
    let state = Calibration.nominal.normalize(port, settings: bad)
    #expect(state.isFiniteAndInRange)
  }

  @Test func randomInputsStayFiniteAndInRange() {
    var rng = SeededGenerator(seed: 7)
    func byte() -> UInt8 { UInt8.random(in: 0...255, using: &rng) }
    for _ in 0..<5_000 {
      let calibration = Calibration(
        stickCenter: SIMD2(Float(byte()), Float(byte())),
        cStickCenter: SIMD2(Float(byte()), Float(byte())), lRest: Float(byte()),
        rRest: Float(byte()))
      let port = RawPort(
        status: byte(), buttons: Buttons(byte1: byte(), byte2: byte()),
        stick: RawStick(x: byte(), y: byte()), cStick: RawStick(x: byte(), y: byte()),
        l: byte(), r: byte())
      #expect(calibration.normalize(port, settings: settings).isFiniteAndInRange)
    }
  }

  @Test func settingsRoundTripThroughJSON() throws {
    var settings = CalibrationSettings()
    settings.stickDeadZone = 0.2
    let data = try JSONEncoder().encode(settings)
    #expect(try JSONDecoder().decode(CalibrationSettings.self, from: data) == settings)
  }
}
