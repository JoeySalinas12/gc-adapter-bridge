import GCOutputs

/// One editable key in a keyboard profile, for the settings editor.
public enum KeyBindingSlot: Hashable, Sendable {
  public enum Direction: String, CaseIterable, Sendable {
    case up, down, left, right
  }

  case button(ButtonName)
  case trigger(left: Bool)
  case stick(main: Bool, Direction)

  public static let all: [KeyBindingSlot] =
    [.button(.a), .button(.b), .button(.x), .button(.y), .button(.z), .button(.start)]
    + [.trigger(left: true), .trigger(left: false)]
    + [.button(.dUp), .button(.dDown), .button(.dLeft), .button(.dRight)]
    + Direction.allCases.map { .stick(main: true, $0) }
    + Direction.allCases.map { .stick(main: false, $0) }

  public var label: String {
    switch self {
    case .button(let name):
      switch name {
      case .dUp: "D-Up"
      case .dDown: "D-Down"
      case .dLeft: "D-Left"
      case .dRight: "D-Right"
      case .start: "Start"
      default: "\(name.rawValue.uppercased()) button"
      }
    case .trigger(let left): left ? "L trigger" : "R trigger"
    case .stick(let main, let direction):
      "\(main ? "Stick" : "C-stick") \(direction.rawValue)"
    }
  }

  /// Stick directions always have a key once the stick exists, so clearing keeps it.
  public var isStick: Bool {
    if case .stick = self { return true }
    return false
  }

  public func key(in mapping: KeyboardMapping) -> KeyCode? {
    switch self {
    case .button(let name):
      return mapping.buttons[name]
    case .trigger(let left):
      return (left ? mapping.lTrigger : mapping.rTrigger)?.key ?? mapping.buttons[left ? .l : .r]
    case .stick(let main, let direction):
      guard let stick = main ? mapping.mainStick : mapping.cStick else { return nil }
      switch direction {
      case .up: return stick.up
      case .down: return stick.down
      case .left: return stick.left
      case .right: return stick.right
      }
    }
  }

  /// Sets (or with `nil`, removes) the key. Removing one stick direction leaves the stick.
  public func set(_ key: KeyCode?, in mapping: inout KeyboardMapping) {
    switch self {
    case .button(let name):
      mapping.buttons[name] = key
    case .trigger(let left):
      // The analog press and the digital click share one key.
      mapping.buttons[left ? .l : .r] = key
      let existing = left ? mapping.lTrigger : mapping.rTrigger
      let new = key.map { TriggerMapping(key: $0, threshold: existing?.threshold ?? 0.5) }
      if left { mapping.lTrigger = new } else { mapping.rTrigger = new }
    case .stick(let main, let direction):
      guard let key else { return }
      var stick =
        (main ? mapping.mainStick : mapping.cStick)
        ?? StickMapping(up: key, down: key, left: key, right: key, mode: .fourWay)
      switch direction {
      case .up: stick.up = key
      case .down: stick.down = key
      case .left: stick.left = key
      case .right: stick.right = key
      }
      if main { mapping.mainStick = stick } else { mapping.cStick = stick }
    }
  }
}

/// Human names for macOS virtual key codes (US layout).
public enum KeyNames {
  private static let names: [KeyCode: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
    12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
    22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
    32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K",
    41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
    50: "`", 51: "Delete", 53: "Esc", 56: "Shift", 57: "Caps Lock", 58: "Option",
    59: "Control", 60: "Right Shift", 61: "Right Option", 62: "Right Control", 55: "Command",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
    101: "F9", 109: "F10", 103: "F11", 111: "F12", 123: "←", 124: "→", 125: "↓", 126: "↑",
  ]

  public static func name(for key: KeyCode) -> String { names[key] ?? "Key \(key)" }
}
