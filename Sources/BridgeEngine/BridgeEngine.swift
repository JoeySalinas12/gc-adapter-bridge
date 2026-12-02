import GCAdapterCore
import GCAdapterHID
import GCOutputs

/// Wires transport -> core -> sinks. Implemented in Phase 4.
public actor BridgeEngine {
  public private(set) var outputMode: OutputMode

  public init(outputMode: OutputMode = .off) {
    self.outputMode = outputMode
  }

  public func setOutputMode(_ mode: OutputMode) {
    outputMode = mode
  }
}
