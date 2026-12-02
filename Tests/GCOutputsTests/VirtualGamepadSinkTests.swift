import GCAdapterCore
import GCOutputs
import Synchronization
import Testing

final class FakeFactory: VirtualDeviceFactory {
  final class Device: VirtualGamepadDevice {
    let port: Int
    let reports = Mutex<[[UInt8]]>([])
    init(port: Int) { self.port = port }
    func send(_ report: [UInt8]) async throws { reports.withLock { $0.append(report) } }
  }

  private let state = Mutex((created: 0, removed: 0, live: [Int: Device](), failNext: false))

  func makeDevice(port: Int, profile: GamepadProfile) async throws -> any VirtualGamepadDevice {
    try state.withLock {
      if $0.failNext {
        $0.failNext = false
        throw VirtualGamepadError.creationFailed("fake")
      }
      let device = Device(port: port)
      $0.created += 1
      $0.live[port] = device
      return device
    }
  }

  func removeDevice(_ device: any VirtualGamepadDevice) async {
    state.withLock {
      $0.removed += 1
      if let d = device as? Device { $0.live[d.port] = nil }
    }
  }

  func failNextCreate() { state.withLock { $0.failNext = true } }
  var created: Int { state.withLock { $0.created } }
  var removed: Int { state.withLock { $0.removed } }
  func live(_ port: Int) -> Device? { state.withLock { $0.live[port] } }
  var liveCount: Int { state.withLock { $0.live.count } }
}

@Suite struct VirtualGamepadSinkTests {
  let factory = FakeFactory()

  @Test func createsOnConnectSendsOnUpdateRemovesOnDisconnect() async throws {
    let sink = VirtualGamepadSink(profile: .generic, factory: factory)
    await sink.portConnected(2, .wired)
    #expect(factory.liveCount == 1)
    let s = PortState(connection: .wired, buttons: .a)
    await sink.update(2, s)
    let device = try #require(factory.live(2))
    #expect(device.reports.withLock { $0 } == [GamepadProfile.generic.encode(s)])
    await sink.portDisconnected(2)
    #expect(factory.liveCount == 0)
    #expect(await sink.activeDeviceCount == 0)
  }

  @Test func updatesForUnknownPortsAreIgnored() async {
    let sink = VirtualGamepadSink(profile: .generic, factory: factory)
    await sink.update(1, PortState())
    await sink.portDisconnected(1)
    #expect(factory.created == 0 && factory.removed == 0)
  }

  @Test func reconnectReplacesTheDevice() async {
    let sink = VirtualGamepadSink(profile: .generic, factory: factory)
    await sink.portConnected(1, .wired)
    await sink.portConnected(1, .wireless)
    #expect(factory.created == 2 && factory.removed == 1 && factory.liveCount == 1)
  }

  @Test func noLeaksAcrossOneHundredHotplugCycles() async {
    let sink = VirtualGamepadSink(profile: .generic, factory: factory)
    for cycle in 0..<100 {
      let port = cycle % 4 + 1
      await sink.portConnected(port, .wired)
      await sink.update(port, PortState(connection: .wired))
      await sink.portDisconnected(port)
    }
    #expect(factory.created == 100 && factory.removed == 100)
    #expect(factory.liveCount == 0)
    #expect(await sink.activeDeviceCount == 0)
  }

  @Test func creationFailureIsRecordedNotFatal() async {
    factory.failNextCreate()
    let sink = VirtualGamepadSink(profile: .generic, factory: factory)
    await sink.portConnected(1, .wired)
    await sink.update(1, PortState())
    #expect(
      await sink.lastError
        == "Could not create virtual gamepad for port 1: creationFailed(\"fake\")")
    #expect(await sink.activeDeviceCount == 0)
  }

  @Test func removeAllRemovesEveryDevice() async {
    let sink = VirtualGamepadSink(profile: .generic, factory: factory)
    for port in 1...4 { await sink.portConnected(port, .wired) }
    await sink.removeAll()
    #expect(factory.liveCount == 0 && factory.removed == 4)
  }

  @Test func unavailableFactoryExplainsWhy() async {
    let sink = VirtualGamepadSink(profile: .generic, factory: UnavailableVirtualDeviceFactory())
    await sink.portConnected(1, .wired)
    #expect(await sink.lastError?.contains("Virtual gamepad mode needs approval.") == true)
    #expect(VirtualGamepadError.notEntitled.description == "Virtual gamepad mode needs approval.")
  }

  @Test func systemFactoryMatchesBuildFlag() {
    #if VIRTUAL_HID_ENTITLED
      #expect(VirtualDevices.isAvailable)
    #else
      #expect(!VirtualDevices.isAvailable)
      #expect(VirtualDevices.systemFactory is UnavailableVirtualDeviceFactory)
    #endif
  }
}
