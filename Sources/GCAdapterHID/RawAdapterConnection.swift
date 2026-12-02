import Foundation
import GCAdapterCore
import IOKit
import IOKit.hid

/// How the start command (`0x13`) is sent with `IOHIDDeviceSetReport`.
public enum StartCommandVariant: String, CaseIterable, Sendable {
  /// Report ID `0x13`, payload `[0x13]`.
  case reportID13 = "id13"
  /// Report ID `0`, payload `[0x13]`.
  case reportID0 = "id0"

  var reportID: CFIndex {
    switch self {
    case .reportID13: 0x13
    case .reportID0: 0
    }
  }
}

/// Status of the macOS Input Monitoring permission for this process.
public enum InputMonitoringAccess: String, Sendable {
  case granted, denied, unknown

  public static var current: InputMonitoringAccess {
    switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
    case kIOHIDAccessTypeGranted: .granted
    case kIOHIDAccessTypeDenied: .denied
    default: .unknown
    }
  }
}

/// Properties read from an IOHIDDevice.
public struct HIDDeviceInfo: Sendable, CustomStringConvertible {
  public var vendorID: Int?
  public var productID: Int?
  public var product: String?
  public var manufacturer: String?
  public var serialNumber: String?
  public var transport: String?
  public var primaryUsagePage: Int?
  public var primaryUsage: Int?
  public var maxInputReportSize: Int?
  public var maxOutputReportSize: Int?
  public var maxFeatureReportSize: Int?
  public var locationID: Int?
  public var versionNumber: Int?

  public var description: String {
    func hex(_ value: Int?, width: Int = 4) -> String {
      value.map { String(format: "0x%0\(width)x", $0) } ?? "-"
    }
    func num(_ value: Int?) -> String { value.map(String.init) ?? "-" }
    return """
        product          : \(product ?? "-")
        manufacturer     : \(manufacturer ?? "-")
        serial           : \(serialNumber ?? "-")
        vendor/product   : \(hex(vendorID)) / \(hex(productID))
        version          : \(hex(versionNumber))
        transport        : \(transport ?? "-")
        usage page/usage : \(hex(primaryUsagePage, width: 2)) / \(hex(primaryUsage, width: 2))
        max input report : \(num(maxInputReportSize))
        max output report: \(num(maxOutputReportSize))
        max feature rpt  : \(num(maxFeatureReportSize))
        location ID      : \(hex(locationID, width: 8))
      """
  }
}

/// One input report as delivered by IOKit.
public struct RawInputReport: Sendable {
  /// Report ID passed to the callback.
  public var reportID: UInt32
  /// The callback buffer, exactly `reportLength` bytes.
  public var bytes: [UInt8]
  /// Seconds since the connection was opened.
  public var time: TimeInterval
}

/// Formats IOReturn codes for logs.
public func describeIOReturn(_ code: IOReturn) -> String {
  let name = String(cString: mach_error_string(code))
  return String(format: "0x%08x (%@)", UInt32(bitPattern: code), name)
}

/// Minimal, run-loop driven connection to the adapter, used by the Phase 2 spike commands
/// (`gcab probe`, `record`, `dump`). Not thread-safe: create, use and drive it on one
/// thread with `run(for:)`.
public final class RawAdapterConnection {
  public let device: IOHIDDevice
  public let info: HIDDeviceInfo
  /// Called on the run-loop thread for every input report.
  public var onReport: ((RawInputReport) -> Void)?

  private let manager: IOHIDManager
  private let buffer: UnsafeMutablePointer<UInt8>
  private let bufferSize: Int
  private let openedAt = Date()
  private var isOpen = false

  /// Every attached adapter (VID/PID match).
  public static func findAdapters() -> (manager: IOHIDManager, devices: [IOHIDDevice]) {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let matching: [String: Any] = [
      kIOHIDVendorIDKey: Int(AdapterIdentity.vendorID),
      kIOHIDProductIDKey: Int(AdapterIdentity.productID),
    ]
    IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    return (manager, devices.sorted { locationID(of: $0) < locationID(of: $1) })
  }

  /// Every HID device with Nintendo's vendor ID, for diagnosing adapters in other modes.
  public static func nintendoDevices() -> [HIDDeviceInfo] {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let matching: [String: Any] = [kIOHIDVendorIDKey: Int(AdapterIdentity.vendorID)]
    IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    return devices.map(readInfo)
  }

  public static func readInfo(_ device: IOHIDDevice) -> HIDDeviceInfo {
    func int(_ key: String) -> Int? {
      (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
    }
    func str(_ key: String) -> String? {
      IOHIDDeviceGetProperty(device, key as CFString) as? String
    }
    return HIDDeviceInfo(
      vendorID: int(kIOHIDVendorIDKey),
      productID: int(kIOHIDProductIDKey),
      product: str(kIOHIDProductKey),
      manufacturer: str(kIOHIDManufacturerKey),
      serialNumber: str(kIOHIDSerialNumberKey),
      transport: str(kIOHIDTransportKey),
      primaryUsagePage: int(kIOHIDPrimaryUsagePageKey),
      primaryUsage: int(kIOHIDPrimaryUsageKey),
      maxInputReportSize: int(kIOHIDMaxInputReportSizeKey),
      maxOutputReportSize: int(kIOHIDMaxOutputReportSizeKey),
      maxFeatureReportSize: int(kIOHIDMaxFeatureReportSizeKey),
      locationID: int(kIOHIDLocationIDKey),
      versionNumber: int(kIOHIDVersionNumberKey)
    )
  }

  private static func locationID(of device: IOHIDDevice) -> Int {
    (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber)?.intValue ?? 0
  }

  /// Wraps the first matching adapter. Returns nil when none is attached.
  public init?() {
    let (manager, devices) = Self.findAdapters()
    guard let device = devices.first else { return nil }
    self.manager = manager
    self.device = device
    self.info = Self.readInfo(device)
    self.bufferSize = max(info.maxInputReportSize ?? 0, 64)
    self.buffer = .allocate(capacity: bufferSize)
    buffer.initialize(repeating: 0, count: bufferSize)
  }

  deinit {
    close()
    buffer.deallocate()
  }

  /// Opens the device, registers the input callback and schedules it on the current run loop.
  public func open(seize: Bool = false) -> IOReturn {
    let options = IOOptionBits(seize ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone)
    let result = IOHIDDeviceOpen(device, options)
    guard result == kIOReturnSuccess else { return result }
    isOpen = true
    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDDeviceRegisterInputReportCallback(
      device, buffer, bufferSize,
      { context, _, _, _, reportID, report, length in
        guard let context else { return }
        let connection = Unmanaged<RawAdapterConnection>.fromOpaque(context)
          .takeUnretainedValue()
        connection.deliver(reportID: reportID, report: report, length: length)
      }, context)
    IOHIDDeviceScheduleWithRunLoop(
      device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    return result
  }

  private func deliver(reportID: UInt32, report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
    let bytes = Array(UnsafeBufferPointer(start: report, count: max(0, length)))
    let time = Date().timeIntervalSince(openedAt)
    onReport?(RawInputReport(reportID: reportID, bytes: bytes, time: time))
  }

  /// Sends the start command (`0x13`) using the given variant.
  public func sendStart(_ variant: StartCommandVariant) -> IOReturn {
    let payload: [UInt8] = [0x13]
    return IOHIDDeviceSetReport(
      device, kIOHIDReportTypeOutput, variant.reportID, payload, payload.count)
  }

  /// Sends the rumble report `0x11, p1, p2, p3, p4`.
  public func setRumble(_ ports: [Bool]) -> IOReturn {
    let payload: [UInt8] = [0x11] + ports.prefix(4).map { $0 ? 1 : 0 }
    return IOHIDDeviceSetReport(
      device, kIOHIDReportTypeOutput, 0x11, payload, payload.count)
  }

  /// Runs the current thread's run loop so callbacks fire.
  public func run(for seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      _ = CFRunLoopRunInMode(.defaultMode, deadline.timeIntervalSinceNow, false)
    }
  }

  public func close() {
    guard isOpen else { return }
    isOpen = false
    IOHIDDeviceUnscheduleFromRunLoop(
      device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    _ = manager
  }
}
