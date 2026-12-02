import Foundation

/// Normalized, calibrated state of one port.
public struct PortState: Sendable, Hashable, Codable {
  public var connection: ConnectionType
  public var buttons: Buttons
  /// Main stick, each axis -1...1, magnitude ≤ 1, x right and y up positive.
  public var stick: SIMD2<Float>
  /// C-stick, same conventions as `stick`.
  public var cStick: SIMD2<Float>
  /// Analog triggers, 0...1.
  public var l: Float
  public var r: Float

  public init(
    connection: ConnectionType = .none, buttons: Buttons = [], stick: SIMD2<Float> = .zero,
    cStick: SIMD2<Float> = .zero, l: Float = 0, r: Float = 0
  ) {
    self.connection = connection
    self.buttons = buttons
    self.stick = stick
    self.cStick = cStick
    self.l = l
    self.r = r
  }

  /// Every value forced into its valid range; non-finite values become 0.
  public func clamped() -> PortState {
    var copy = self
    copy.stick = DeadZone.clampMagnitude(stick)
    copy.cStick = DeadZone.clampMagnitude(cStick)
    copy.l = DeadZone.linear(l, deadZone: 0)
    copy.r = DeadZone.linear(r, deadZone: 0)
    return copy
  }

  public var isFiniteAndInRange: Bool {
    func stickOK(_ v: SIMD2<Float>) -> Bool {
      v.x.isFinite && v.y.isFinite && (v * v).sum() <= 1.0001
    }
    return stickOK(stick) && stickOK(cStick) && (0...1).contains(l) && (0...1).contains(r)
  }
}

/// Tunable normalization parameters. Defaults come from the Phase 2 circle and trigger
/// fixtures of an official controller (docs/PROTOCOL.md).
public struct CalibrationSettings: Sendable, Hashable, Codable {
  /// Raw units from center that count as full main-stick deflection.
  public var stickRadius: Float = 100
  /// Raw units from center that count as full C-stick deflection (smaller gate).
  public var cStickRadius: Float = 90
  /// Radial dead zone for both sticks, as a fraction of full deflection.
  public var stickDeadZone: Float = 0.10
  /// Raw trigger value that counts as fully pressed.
  public var triggerFullPress: Float = 225
  /// Trigger dead zone, as a fraction of travel from rest.
  public var triggerDeadZone: Float = 0.06
  /// Reports averaged after connect to find the resting center.
  public var centerSamples = 4

  public init() {}
}

/// Resting positions of one controller, measured when it connects.
public struct Calibration: Sendable, Hashable, Codable {
  public var stickCenter: SIMD2<Float>
  public var cStickCenter: SIMD2<Float>
  public var lRest: Float
  public var rRest: Float

  public init(stickCenter: SIMD2<Float>, cStickCenter: SIMD2<Float>, lRest: Float, rRest: Float) {
    self.stickCenter = stickCenter
    self.cStickCenter = cStickCenter
    self.lRest = lRest
    self.rRest = rRest
  }

  /// Sticks centered at 128, triggers resting at 0.
  public static let nominal = Calibration(
    stickCenter: SIMD2(128, 128), cStickCenter: SIMD2(128, 128), lRest: 0, rRest: 0)

  /// Averages resting positions over `samples`. Returns nil when there are none.
  public static func measure(_ samples: [RawPort]) -> Calibration? {
    guard !samples.isEmpty else { return nil }
    let count = Float(samples.count)
    func mean(_ value: (RawPort) -> Float) -> Float {
      samples.reduce(0) { $0 + value($1) } / count
    }
    return Calibration(
      stickCenter: SIMD2(mean { Float($0.stick.x) }, mean { Float($0.stick.y) }),
      cStickCenter: SIMD2(mean { Float($0.cStick.x) }, mean { Float($0.cStick.y) }),
      lRest: mean { Float($0.l) }, rRest: mean { Float($0.r) })
  }

  /// Applies centering, range normalization, dead zones and clamping.
  public func normalize(_ port: RawPort, settings: CalibrationSettings) -> PortState {
    func stick(_ raw: RawStick, center: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
      let offset = SIMD2(Float(raw.x), Float(raw.y)) - center
      return DeadZone.radial(offset / max(radius, 1), deadZone: settings.stickDeadZone)
    }
    func trigger(_ raw: UInt8, rest: Float) -> Float {
      let travel = max(settings.triggerFullPress - rest, 1)
      return DeadZone.linear((Float(raw) - rest) / travel, deadZone: settings.triggerDeadZone)
    }
    return PortState(
      connection: port.connection, buttons: port.buttons,
      stick: stick(port.stick, center: stickCenter, radius: settings.stickRadius),
      cStick: stick(port.cStick, center: cStickCenter, radius: settings.cStickRadius),
      l: trigger(port.l, rest: lRest), r: trigger(port.r, rest: rRest))
  }
}

/// Dead-zone functions. Both clamp to the unit range and rescale so output starts at 0 at
/// the dead-zone edge and still reaches 1 at full deflection.
public enum DeadZone {
  /// Radial dead zone for a 2D stick; preserves direction, output magnitude ≤ 1.
  public static func radial(_ v: SIMD2<Float>, deadZone: Float) -> SIMD2<Float> {
    guard v.x.isFinite, v.y.isFinite else { return .zero }
    let magnitude = (v * v).sum().squareRoot()
    let scaled = rescale(magnitude, deadZone: deadZone)
    guard scaled > 0 else { return .zero }
    return clampMagnitude(v / magnitude * scaled)
  }

  /// Limits magnitude to 1. In-range values are returned unchanged, bit for bit.
  public static func clampMagnitude(_ v: SIMD2<Float>) -> SIMD2<Float> {
    guard v.x.isFinite, v.y.isFinite else { return .zero }
    let squared = (v * v).sum()
    guard squared > 1 else { return v }
    // Scale down, then step the factor down by ulps until rounding can't push it past 1.
    var scale = 1 / squared.squareRoot()
    var out = v * scale
    while (out * out).sum() > 1 {
      scale = scale.nextDown
      out = v * scale
    }
    return out
  }

  /// One-sided dead zone for a 0...1 value such as a trigger.
  public static func linear(_ v: Float, deadZone: Float) -> Float {
    guard v.isFinite else { return 0 }
    return rescale(v, deadZone: deadZone)
  }

  private static func rescale(_ value: Float, deadZone: Float) -> Float {
    let dz = max(deadZone, 0)
    guard dz < 1, value > dz else { return 0 }
    return (min(value, 1) - dz) / (1 - dz)
  }
}
