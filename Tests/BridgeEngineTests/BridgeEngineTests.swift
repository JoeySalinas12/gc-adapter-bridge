import BridgeEngine
import GCOutputs
import Testing

@Suite struct BridgeEngineTests {
  @Test func startsOffAndSwitchesMode() async {
    let engine = BridgeEngine()
    #expect(await engine.outputMode == .off)
    await engine.setOutputMode(.keyboard)
    #expect(await engine.outputMode == .keyboard)
  }
}
