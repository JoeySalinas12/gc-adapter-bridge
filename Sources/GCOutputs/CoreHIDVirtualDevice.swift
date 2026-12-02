// Compiled only with -DVIRTUAL_HID_ENTITLED, once Apple has approved
// com.apple.developer.hid.virtual.device for the App ID (Phase 8).
#if VIRTUAL_HID_ENTITLED
  import CoreHID
  import Foundation

  /// A CoreHID virtual device for one port. The device disappears when this is released.
  final class CoreHIDGamepad: VirtualGamepadDevice {
    let device: HIDVirtualDevice

    init(device: HIDVirtualDevice) { self.device = device }

    func send(_ report: [UInt8]) async throws {
      try await device.dispatchInputReport(data: Data(report), timestamp: .now)
    }
  }

  /// Ignores host requests for now; Phase 8 forwards output reports (rumble) to the adapter.
  struct GamepadDeviceDelegate: HIDVirtualDeviceDelegate {
    func hidVirtualDevice(
      _ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType,
      id: HIDReportID?, data: Data
    ) async throws {}

    func hidVirtualDevice(
      _ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType,
      id: HIDReportID?, maxSize: Int
    ) async throws -> Data {
      Data()
    }
  }

  public struct CoreHIDVirtualDeviceFactory: VirtualDeviceFactory {
    public init() {}

    public func makeDevice(port: Int, profile: GamepadProfile) async throws
      -> any VirtualGamepadDevice
    {
      let properties = HIDVirtualDevice.Properties(
        descriptor: Data(profile.descriptor), vendorID: profile.vendorID,
        productID: profile.productID, product: "\(profile.product) P\(port)",
        manufacturer: "gc-adapter-bridge", serialNumber: "gcab-\(profile.name)-port\(port)")
      guard let device = HIDVirtualDevice(properties: properties) else {
        throw VirtualGamepadError.creationFailed("HIDVirtualDevice init returned nil")
      }
      await device.activate(delegate: GamepadDeviceDelegate())
      return CoreHIDGamepad(device: device)
    }

    public func removeDevice(_ device: any VirtualGamepadDevice) async {
      // Releasing the last reference removes the virtual device.
    }
  }
#endif
