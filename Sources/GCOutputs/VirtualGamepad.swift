import Foundation
import GCAdapterCore

/// How a virtual gamepad presents itself: USB identity, HID report descriptor and the
/// matching input report encoder.
public struct GamepadProfile: Sendable, CustomStringConvertible {
  public let name: String
  public let vendorID: UInt32
  public let productID: UInt32
  public let product: String
  public let descriptor: [UInt8]
  /// Off by default; to be decided in Phase 8 (docs/COMPATIBILITY.md).
  public let isExperimental: Bool
  private let encoder: @Sendable (PortState) -> [UInt8]

  public func encode(_ state: PortState) -> [UInt8] { encoder(state) }
  public var description: String { name }

  /// Profiles that can be selected, default first.
  public static let all: [GamepadProfile] = [.generic, .ds4Compatible]

  // MARK: - Generic

  /// Generic Desktop / Game Pad: 12 buttons, a hat switch for the D-pad, X/Y main stick,
  /// Z/Rz C-stick, Rx/Ry triggers. 8-byte reports, no report ID.
  ///
  /// Uses the pid.codes test VID/PID (0x1209:0x0001) until a real PID is registered.
  /// Buttons 1–12: A, B, X, Y, L, R, Z, Start, D-Up, D-Down, D-Left, D-Right (the D-pad is
  /// reported both as buttons 9–12 and as the hat so either style of consumer works).
  public static let generic = GamepadProfile(
    name: "generic", vendorID: 0x1209, productID: 0x0001, product: "GameCube Controller (gcab)",
    descriptor: genericDescriptor, isExperimental: false, encoder: encodeGeneric)

  static let genericDescriptor: [UInt8] = [
    0x05, 0x01,  // Usage Page (Generic Desktop)
    0x09, 0x05,  // Usage (Game Pad)
    0xA1, 0x01,  // Collection (Application)
    0x05, 0x09,  //   Usage Page (Button)
    0x19, 0x01,  //   Usage Minimum (1)
    0x29, 0x0C,  //   Usage Maximum (12)
    0x15, 0x00,  //   Logical Minimum (0)
    0x25, 0x01,  //   Logical Maximum (1)
    0x75, 0x01,  //   Report Size (1)
    0x95, 0x0C,  //   Report Count (12)
    0x81, 0x02,  //   Input (Data, Var, Abs)
    0x05, 0x01,  //   Usage Page (Generic Desktop)
    0x09, 0x39,  //   Usage (Hat Switch)
    0x15, 0x00,  //   Logical Minimum (0)
    0x25, 0x07,  //   Logical Maximum (7)
    0x35, 0x00,  //   Physical Minimum (0)
    0x46, 0x3B, 0x01,  //   Physical Maximum (315)
    0x65, 0x14,  //   Unit (Degrees)
    0x75, 0x04,  //   Report Size (4)
    0x95, 0x01,  //   Report Count (1)
    0x81, 0x42,  //   Input (Data, Var, Abs, Null State)
    0x65, 0x00,  //   Unit (None)
    0x45, 0x00,  //   Physical Maximum (0)
    0x09, 0x30,  //   Usage (X)
    0x09, 0x31,  //   Usage (Y)
    0x09, 0x32,  //   Usage (Z)
    0x09, 0x35,  //   Usage (Rz)
    0x15, 0x81,  //   Logical Minimum (-127)
    0x25, 0x7F,  //   Logical Maximum (127)
    0x75, 0x08,  //   Report Size (8)
    0x95, 0x04,  //   Report Count (4)
    0x81, 0x02,  //   Input (Data, Var, Abs)
    0x09, 0x33,  //   Usage (Rx)
    0x09, 0x34,  //   Usage (Ry)
    0x15, 0x00,  //   Logical Minimum (0)
    0x26, 0xFF, 0x00,  //   Logical Maximum (255)
    0x75, 0x08,  //   Report Size (8)
    0x95, 0x02,  //   Report Count (2)
    0x81, 0x02,  //   Input (Data, Var, Abs)
    0xC0,  // End Collection
  ]

  static let genericButtonOrder: [Buttons] = [
    .a, .b, .x, .y, .l, .r, .z, .start, .dUp, .dDown, .dLeft, .dRight,
  ]

  static func encodeGeneric(_ state: PortState) -> [UInt8] {
    var bits: UInt16 = 0
    for (index, button) in genericButtonOrder.enumerated() where state.buttons.contains(button) {
      bits |= 1 << index
    }
    let hat = hatValue(state.buttons) ?? 8
    return [
      UInt8(bits & 0xFF), UInt8(bits >> 8) | hat << 4,
      signedAxis(state.stick.x), signedAxis(-state.stick.y),
      signedAxis(state.cStick.x), signedAxis(-state.cStick.y),
      unsignedAxis(state.l), unsignedAxis(state.r),
    ]
  }

  /// Inverse of the generic encoder, for tests and diagnostics.
  public static func decodeGeneric(_ bytes: [UInt8]) -> PortState {
    guard bytes.count >= 8 else { return PortState() }
    let bits = UInt16(bytes[0]) | UInt16(bytes[1] & 0x0F) << 8
    var buttons = Buttons()
    for (index, button) in genericButtonOrder.enumerated() where bits & (1 << index) != 0 {
      buttons.insert(button)
    }
    func axis(_ byte: UInt8) -> Float { Float(Int8(bitPattern: byte)) / 127 }
    return PortState(
      connection: .wired, buttons: buttons, stick: SIMD2(axis(bytes[2]), -axis(bytes[3])),
      cStick: SIMD2(axis(bytes[4]), -axis(bytes[5])), l: Float(bytes[6]) / 255,
      r: Float(bytes[7]) / 255)
  }

  // MARK: - DualShock 4 compatible (experimental)

  /// Presents as a DualShock 4 (Sony 054C:09CC) with its 64-byte USB input report layout,
  /// for games that only recognise known controllers. Experimental and off by default
  /// because it borrows Sony's IDs; Phase 8 decides whether it ships.
  /// GC → DS4: A→Cross, B→Square, X→Circle, Y→Triangle, Z→R1, L/R→L2/R2, Start→Options.
  public static let ds4Compatible = GamepadProfile(
    name: "ds4Compatible", vendorID: 0x054C, productID: 0x09CC, product: "Wireless Controller",
    descriptor: ds4Descriptor, isExperimental: true, encoder: encodeDS4)

  static let ds4Descriptor: [UInt8] = [
    0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,  // Generic Desktop / Game Pad / Application
    0x85, 0x01,  //   Report ID (1)
    0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x35,  //   X, Y, Z, Rz
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x04, 0x81, 0x02,  //   4 x 8 bits
    0x09, 0x39, 0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x65, 0x14,  //   Hat
    0x75, 0x04, 0x95, 0x01, 0x81, 0x42,  //   4 bits, null state
    0x65, 0x00, 0x45, 0x00,  //   Unit none, physical max 0
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0E, 0x15, 0x00, 0x25, 0x01,  //   Buttons 1–14
    0x75, 0x01, 0x95, 0x0E, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x20, 0x75, 0x06, 0x95, 0x01, 0x81, 0x02,  //   6-bit counter
    0x05, 0x01, 0x09, 0x33, 0x09, 0x34, 0x15, 0x00, 0x26, 0xFF, 0x00,  //   Rx, Ry (L2, R2)
    0x75, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x21, 0x95, 0x36, 0x81, 0x02,  //   54 vendor bytes
    0xC0,
  ]

  static func encodeDS4(_ state: PortState) -> [UInt8] {
    var report = [UInt8](repeating: 0, count: 64)
    report[0] = 0x01
    report[1] = byteAxis(state.stick.x)
    report[2] = byteAxis(-state.stick.y)
    report[3] = byteAxis(state.cStick.x)
    report[4] = byteAxis(-state.cStick.y)
    let b = state.buttons
    var face = hatValue(b) ?? 8
    if b.contains(.b) { face |= 0x10 }  // Square
    if b.contains(.a) { face |= 0x20 }  // Cross
    if b.contains(.x) { face |= 0x40 }  // Circle
    if b.contains(.y) { face |= 0x80 }  // Triangle
    report[5] = face
    var shoulders: UInt8 = 0
    if b.contains(.z) { shoulders |= 0x02 }  // R1
    if b.contains(.l) { shoulders |= 0x04 }  // L2 digital
    if b.contains(.r) { shoulders |= 0x08 }  // R2 digital
    if b.contains(.start) { shoulders |= 0x20 }  // Options
    report[6] = shoulders
    report[8] = unsignedAxis(state.l)
    report[9] = unsignedAxis(state.r)
    return report
  }

  // MARK: - Helpers

  /// Hat switch value 0 (up) … 7 (up-left) clockwise, nil when centred or contradictory.
  static func hatValue(_ buttons: Buttons) -> UInt8? {
    let up = buttons.contains(.dUp) && !buttons.contains(.dDown)
    let down = buttons.contains(.dDown) && !buttons.contains(.dUp)
    let left = buttons.contains(.dLeft) && !buttons.contains(.dRight)
    let right = buttons.contains(.dRight) && !buttons.contains(.dLeft)
    switch (up, right, down, left) {
    case (true, false, _, false): return 0
    case (true, true, _, _): return 1
    case (false, true, false, _): return 2
    case (_, true, true, _): return 3
    case (_, false, true, false): return 4
    case (_, _, true, true): return 5
    case (false, _, false, true): return 6
    case (true, _, _, true): return 7
    default: return nil
    }
  }

  static func finite(_ v: Float) -> Float { v.isFinite ? v : 0 }

  /// -1…1 → -127…127 (two's complement byte).
  static func signedAxis(_ v: Float) -> UInt8 {
    UInt8(bitPattern: Int8((min(max(finite(v), -1), 1) * 127).rounded()))
  }

  /// 0…1 → 0…255.
  static func unsignedAxis(_ v: Float) -> UInt8 {
    UInt8((min(max(finite(v), 0), 1) * 255).rounded())
  }

  /// -1…1 → 0…255 with 128 at centre.
  static func byteAxis(_ v: Float) -> UInt8 {
    UInt8(((min(max(finite(v), -1), 1) + 1) / 2 * 255).rounded())
  }
}

/// One virtual HID device that accepts input reports.
public protocol VirtualGamepadDevice: Sendable {
  func send(_ report: [UInt8]) async throws
}

/// Creates and removes virtual devices (CoreHID in the app, a fake in tests).
public protocol VirtualDeviceFactory: Sendable {
  func makeDevice(port: Int, profile: GamepadProfile) async throws -> any VirtualGamepadDevice
  func removeDevice(_ device: any VirtualGamepadDevice) async
}

public enum VirtualGamepadError: Error, CustomStringConvertible, Equatable {
  case notEntitled
  case creationFailed(String)

  public var description: String {
    switch self {
    case .notEntitled: "Virtual gamepad mode needs approval."
    case .creationFailed(let reason): "creationFailed(\"\(reason)\")"
    }
  }
}

/// Used when the app is built without the HID Virtual Device entitlement.
public struct UnavailableVirtualDeviceFactory: VirtualDeviceFactory {
  public init() {}
  public func makeDevice(port: Int, profile: GamepadProfile) async throws
    -> any VirtualGamepadDevice
  {
    throw VirtualGamepadError.notEntitled
  }
  public func removeDevice(_ device: any VirtualGamepadDevice) async {}
}

/// The factory for this build: CoreHID when compiled with `-DVIRTUAL_HID_ENTITLED`,
/// otherwise one that explains the entitlement is pending.
public enum VirtualDevices {
  #if VIRTUAL_HID_ENTITLED
    public static let isAvailable = true
    public static let systemFactory: any VirtualDeviceFactory = CoreHIDVirtualDeviceFactory()
  #else
    public static let isAvailable = false
    public static let systemFactory: any VirtualDeviceFactory = UnavailableVirtualDeviceFactory()
  #endif
}

/// Virtual gamepad output mode: one virtual HID gamepad per connected port.
public actor VirtualGamepadSink: OutputSink {
  public let profile: GamepadProfile
  private let factory: any VirtualDeviceFactory
  private var devices: [Int: any VirtualGamepadDevice] = [:]
  /// Most recent problem, for the UI.
  public private(set) var lastError: String?

  public init(
    profile: GamepadProfile = .generic,
    factory: any VirtualDeviceFactory = VirtualDevices.systemFactory
  ) {
    self.profile = profile
    self.factory = factory
  }

  public var activeDeviceCount: Int { devices.count }

  public func portConnected(_ port: Int, _ type: ConnectionType) async {
    await remove(port: port)
    do {
      devices[port] = try await factory.makeDevice(port: port, profile: profile)
    } catch {
      lastError = "Could not create virtual gamepad for port \(port): \(error)"
    }
  }

  public func portDisconnected(_ port: Int) async {
    await remove(port: port)
  }

  public func update(_ port: Int, _ state: PortState) async {
    guard let device = devices[port] else { return }
    do {
      try await device.send(profile.encode(state))
    } catch {
      lastError = "Could not send report for port \(port): \(error)"
    }
  }

  public func removeAll() async {
    for port in devices.keys.sorted() { await remove(port: port) }
  }

  private func remove(port: Int) async {
    guard let device = devices.removeValue(forKey: port) else { return }
    await factory.removeDevice(device)
  }
}
