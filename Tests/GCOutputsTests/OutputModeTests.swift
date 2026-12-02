import GCOutputs
import Testing

@Suite struct OutputModeTests {
  @Test func everyModeHasADisplayName() {
    #expect(OutputMode.allCases.map(\.displayName) == ["Off", "Keyboard", "Virtual Gamepad"])
  }
}
