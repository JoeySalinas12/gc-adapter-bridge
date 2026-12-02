import GCAdapterCore
import GCOutputs
import Testing

let genericDesktop: UInt32 = 0x01
let buttonPage: UInt32 = 0x09

@Suite struct GamepadDescriptorTests {
  @Test func genericDescriptorIsAGamePadWithExpectedControls() throws {
    let parsed = try ParsedDescriptor(GamepadProfile.generic.descriptor)
    print(
      "generic descriptor: \(GamepadProfile.generic.descriptor.count) bytes, \(parsed.inputBits) input bits"
    )
    #expect(parsed.topUsagePage == genericDesktop)
    #expect(parsed.topUsage == 0x05)  // Game Pad
    #expect(parsed.collections.first == 0x01)  // Application
    #expect(parsed.unbalancedCollections == 0)
    #expect(parsed.reportIDs.isEmpty)
    #expect(parsed.count(onPage: buttonPage) == 12)
    #expect(parsed.usages(onPage: buttonPage) == Array(1...12))
    let axes = parsed.usages(onPage: genericDesktop).filter { $0 != 0x39 }
    #expect(axes == [0x30, 0x31, 0x32, 0x35, 0x33, 0x34])  // X Y Z Rz Rx Ry
    #expect(parsed.usages(onPage: genericDesktop).contains(0x39))  // Hat switch
    let hat = try #require(parsed.inputs.first { $0.usages == [0x39] })
    #expect(hat.flags & 0x40 != 0)  // Null state
    #expect(hat.logicalMin == 0 && hat.logicalMax == 7 && hat.bitSize == 4)
  }

  @Test(arguments: GamepadProfile.all)
  func reportSizeMatchesEncodedLength(profile: GamepadProfile) throws {
    let parsed = try ParsedDescriptor(profile.descriptor)
    let idBytes = parsed.reportIDs.isEmpty ? 0 : 1
    #expect(parsed.inputBits % 8 == 0)
    #expect(parsed.inputBits / 8 + idBytes == profile.encode(PortState()).count)
    #expect(parsed.unbalancedCollections == 0)
  }

  @Test func ds4CompatibleUsesReportIDOneAndSixtyFourBytes() throws {
    let profile = GamepadProfile.ds4Compatible
    let parsed = try ParsedDescriptor(profile.descriptor)
    #expect(parsed.reportIDs == [1])
    #expect(profile.encode(PortState()).count == 64)
    #expect(profile.vendorID == 0x054C && profile.productID == 0x09CC)
    #expect(profile.isExperimental)
    #expect(!GamepadProfile.generic.isExperimental)
  }
}

@Suite struct GamepadEncodingTests {
  let generic = GamepadProfile.generic

  @Test func neutralStateGoldenBytes() {
    #expect(generic.encode(PortState()) == [0x00, 0x80, 0, 0, 0, 0, 0, 0])
  }

  @Test func fullDeflectionGoldenBytes() {
    let state = PortState(
      connection: .wired, buttons: [.a, .start, .dUp, .dRight], stick: SIMD2(1, 1),
      cStick: SIMD2(-1, -1), l: 1, r: 0.5)
    // Buttons: A=bit0, Start=bit7, D-Up=bit8, D-Right=bit11; hat up-right=1.
    // Y is inverted (HID Y grows downward).
    #expect(generic.encode(state) == [0x81, 0x19, 0x7F, 0x81, 0x81, 0x7F, 0xFF, 0x80])
  }

  static let hatCases: [(Buttons, UInt8)] = [
    ([], 8), (.dUp, 0), ([.dUp, .dRight], 1), (.dRight, 2), ([.dDown, .dRight], 3),
    (.dDown, 4), ([.dDown, .dLeft], 5), (.dLeft, 6), ([.dUp, .dLeft], 7), ([.dUp, .dDown], 8),
    ([.dLeft, .dRight], 8),
  ]

  @Test(arguments: hatCases)
  func hatDirections(dpad: Buttons, hat: UInt8) {
    let bytes = generic.encode(PortState(connection: .wired, buttons: dpad))
    #expect(bytes[1] >> 4 == hat)
  }

  @Test func clampsOutOfRangeValues() {
    let state = PortState(stick: SIMD2(3, -3), cStick: SIMD2(.nan, 0), l: -1, r: 9)
    let bytes = generic.encode(state)
    #expect(bytes[2] == 0x7F && bytes[3] == 0x7F)
    #expect(bytes[4] == 0)
    #expect(bytes[6] == 0 && bytes[7] == 0xFF)
  }

  @Test func roundTripsWithinQuantizationError() {
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<2_000 {
      let state = PortState(
        connection: .wired, buttons: Buttons(rawValue: UInt16.random(in: 0...0x0FFF, using: &rng)),
        stick: SIMD2(Float.random(in: -1...1), Float.random(in: -1...1)),
        cStick: SIMD2(Float.random(in: -1...1), Float.random(in: -1...1)),
        l: Float.random(in: 0...1), r: Float.random(in: 0...1))
      let decoded = GamepadProfile.decodeGeneric(generic.encode(state))
      #expect(decoded.buttons == state.buttons)
      #expect(abs(decoded.stick.x - state.stick.x) <= 0.5 / 127 + 1e-6)
      #expect(abs(decoded.stick.y - state.stick.y) <= 0.5 / 127 + 1e-6)
      #expect(abs(decoded.cStick.x - state.cStick.x) <= 0.5 / 127 + 1e-6)
      #expect(abs(decoded.cStick.y - state.cStick.y) <= 0.5 / 127 + 1e-6)
      #expect(abs(decoded.l - state.l) <= 0.5 / 255 + 1e-6)
      #expect(abs(decoded.r - state.r) <= 0.5 / 255 + 1e-6)
    }
  }

  @Test func ds4GoldenBytes() {
    let state = PortState(
      connection: .wired, buttons: [.a, .b, .z, .start, .dLeft], stick: SIMD2(1, 1),
      cStick: SIMD2(-1, 0), l: 1, r: 0)
    let bytes = GamepadProfile.ds4Compatible.encode(state)
    // id, LX, LY (up = 0), RX, RY, hat west(6) | square 0x10 | cross 0x20, R1 | options, ...
    #expect(
      Array(bytes.prefix(10)) == [0x01, 0xFF, 0x00, 0x00, 0x80, 0x36, 0x22, 0x00, 0xFF, 0x00])
    #expect(bytes.dropFirst(10).allSatisfy { $0 == 0 })
  }
}
