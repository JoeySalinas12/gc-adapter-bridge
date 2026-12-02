import Foundation
import GCAdapterCore

/// macOS virtual key code (`kVK_*` in Carbon's Events.h).
public typealias KeyCode = UInt16

/// Virtual key codes used by the built-in profiles (ANSI layout positions).
public enum Key {
  public static let a: KeyCode = 0
  public static let s: KeyCode = 1
  public static let d: KeyCode = 2
  public static let f: KeyCode = 3
  public static let h: KeyCode = 4
  public static let g: KeyCode = 5
  public static let z: KeyCode = 6
  public static let x: KeyCode = 7
  public static let c: KeyCode = 8
  public static let q: KeyCode = 12
  public static let w: KeyCode = 13
  public static let t: KeyCode = 17
  public static let i: KeyCode = 34
  public static let l: KeyCode = 37
  public static let j: KeyCode = 38
  public static let k: KeyCode = 40
  public static let returnKey: KeyCode = 36
  public static let space: KeyCode = 49
  public static let leftArrow: KeyCode = 123
  public static let rightArrow: KeyCode = 124
  public static let downArrow: KeyCode = 125
  public static let upArrow: KeyCode = 126
}

/// Button names as used in profile JSON.
public enum ButtonName: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
  case a, b, x, y, start, z, l, r, dUp, dDown, dLeft, dRight

  public var button: Buttons {
    switch self {
    case .a: .a
    case .b: .b
    case .x: .x
    case .y: .y
    case .start: .start
    case .z: .z
    case .l: .l
    case .r: .r
    case .dUp: .dUp
    case .dDown: .dDown
    case .dLeft: .dLeft
    case .dRight: .dRight
    }
  }
}

/// Keys for the four directions of a stick.
public struct StickMapping: Codable, Hashable, Sendable {
  public enum Mode: String, Codable, Sendable {
    /// One direction at a time (menus, tile movement).
    case fourWay
    /// Each axis independently, so diagonals press two keys.
    case eightWay
  }

  public var up: KeyCode
  public var down: KeyCode
  public var left: KeyCode
  public var right: KeyCode
  public var mode: Mode

  public init(up: KeyCode, down: KeyCode, left: KeyCode, right: KeyCode, mode: Mode) {
    self.up = up
    self.down = down
    self.left = left
    self.right = right
    self.mode = mode
  }
}

/// Key pressed when an analog trigger passes `threshold` (released below 70% of it).
public struct TriggerMapping: Codable, Hashable, Sendable {
  public var key: KeyCode
  public var threshold: Float

  public init(key: KeyCode, threshold: Float = 0.5) {
    self.key = key
    self.threshold = threshold
  }
}

/// A keyboard profile: which keys each input presses. Stored as JSON.
public struct KeyboardMapping: Codable, Hashable, Sendable {
  public var name: String
  public var buttons: [ButtonName: KeyCode]
  public var mainStick: StickMapping?
  public var cStick: StickMapping?
  public var lTrigger: TriggerMapping?
  public var rTrigger: TriggerMapping?
  /// Stick component at which a direction key goes down.
  public var stickPress: Float
  /// Stick component below which a held direction key goes up (hysteresis).
  public var stickRelease: Float

  public init(
    name: String, buttons: [ButtonName: KeyCode], mainStick: StickMapping? = nil,
    cStick: StickMapping? = nil, lTrigger: TriggerMapping? = nil,
    rTrigger: TriggerMapping? = nil, stickPress: Float = 0.5, stickRelease: Float = 0.35
  ) {
    self.name = name
    self.buttons = buttons
    self.mainStick = mainStick
    self.cStick = cStick
    self.lTrigger = lTrigger
    self.rTrigger = rTrigger
    self.stickPress = stickPress
    self.stickRelease = stickRelease
  }

  private enum CodingKeys: String, CodingKey {
    case name, buttons, mainStick, cStick, lTrigger, rTrigger, stickPress, stickRelease
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      name: try c.decode(String.self, forKey: .name),
      buttons: try c.decodeIfPresent([ButtonName: KeyCode].self, forKey: .buttons) ?? [:],
      mainStick: try c.decodeIfPresent(StickMapping.self, forKey: .mainStick),
      cStick: try c.decodeIfPresent(StickMapping.self, forKey: .cStick),
      lTrigger: try c.decodeIfPresent(TriggerMapping.self, forKey: .lTrigger),
      rTrigger: try c.decodeIfPresent(TriggerMapping.self, forKey: .rTrigger),
      stickPress: try c.decodeIfPresent(Float.self, forKey: .stickPress) ?? 0.5,
      stickRelease: try c.decodeIfPresent(Float.self, forKey: .stickRelease) ?? 0.35)
  }

  /// Emulator-style defaults: face buttons on X/Z/C/S, D-pad on TFGH, main stick on the
  /// arrow keys (8-way), C-stick on IJKL (4-way), L/R on Q/W (digital or half-pressed).
  public static let `default` = KeyboardMapping(
    name: "default",
    buttons: [
      .a: Key.x, .b: Key.z, .x: Key.c, .y: Key.s, .z: Key.d, .start: Key.returnKey,
      .l: Key.q, .r: Key.w, .dUp: Key.t, .dDown: Key.g, .dLeft: Key.f, .dRight: Key.h,
    ],
    mainStick: StickMapping(
      up: Key.upArrow, down: Key.downArrow, left: Key.leftArrow, right: Key.rightArrow,
      mode: .eightWay),
    cStick: StickMapping(up: Key.i, down: Key.k, left: Key.j, right: Key.l, mode: .fourWay),
    lTrigger: TriggerMapping(key: Key.q), rTrigger: TriggerMapping(key: Key.w))
}

/// Turns port states into the set of keys that should be held, with hysteresis.
public struct KeyboardMapper: Sendable {
  public let mapping: KeyboardMapping

  enum Direction: CaseIterable, Sendable { case up, down, left, right }

  private var mainHeld: Set<Direction> = []
  private var cHeld: Set<Direction> = []
  private var lHeld = false
  private var rHeld = false

  public init(mapping: KeyboardMapping) { self.mapping = mapping }

  public mutating func reset() {
    mainHeld = []
    cHeld = []
    lHeld = false
    rHeld = false
  }

  public mutating func keys(for state: PortState) -> Set<KeyCode> {
    var keys = Set<KeyCode>()
    for (name, key) in mapping.buttons where state.buttons.contains(name.button) {
      keys.insert(key)
    }
    if let stick = mapping.mainStick {
      mainHeld = directions(state.stick, held: mainHeld, mode: stick.mode)
      keys.formUnion(mainHeld.map { stick.key(for: $0) })
    }
    if let stick = mapping.cStick {
      cHeld = directions(state.cStick, held: cHeld, mode: stick.mode)
      keys.formUnion(cHeld.map { stick.key(for: $0) })
    }
    if let trigger = mapping.lTrigger {
      lHeld = Self.triggerHeld(state.l, wasHeld: lHeld, trigger)
      if lHeld { keys.insert(trigger.key) }
    }
    if let trigger = mapping.rTrigger {
      rHeld = Self.triggerHeld(state.r, wasHeld: rHeld, trigger)
      if rHeld { keys.insert(trigger.key) }
    }
    return keys
  }

  private static func triggerHeld(_ value: Float, wasHeld: Bool, _ t: TriggerMapping) -> Bool {
    value >= (wasHeld ? t.threshold * 0.7 : t.threshold)
  }

  private func directions(
    _ v: SIMD2<Float>, held: Set<Direction>, mode: StickMapping.Mode
  ) -> Set<Direction> {
    func component(_ d: Direction) -> Float {
      switch d {
      case .up: v.y
      case .down: -v.y
      case .left: -v.x
      case .right: v.x
      }
    }
    /// Picks at most one direction among `candidates`, keeping the held one until it drops
    /// below `stickRelease` or another one passes `stickPress` and exceeds it.
    func choose(_ candidates: [Direction]) -> Direction? {
      let current = candidates.first { held.contains($0) }
      if let current, component(current) >= mapping.stickRelease {
        let challenger = candidates.filter { $0 != current }.max { component($0) < component($1) }
        if let challenger, component(challenger) >= mapping.stickPress,
          component(challenger) > component(current)
        {
          return challenger
        }
        return current
      }
      let best = candidates.max { component($0) < component($1) }
      return best.flatMap { component($0) >= mapping.stickPress ? $0 : nil }
    }
    switch mode {
    case .fourWay:
      return Set([choose(Direction.allCases)].compactMap { $0 })
    case .eightWay:
      return Set([choose([.left, .right]), choose([.up, .down])].compactMap { $0 })
    }
  }
}

extension StickMapping {
  func key(for direction: KeyboardMapper.Direction) -> KeyCode {
    switch direction {
    case .up: up
    case .down: down
    case .left: left
    case .right: right
    }
  }
}
