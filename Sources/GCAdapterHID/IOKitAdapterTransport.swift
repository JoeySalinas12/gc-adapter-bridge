import Foundation
import GCAdapterCore
import IOKit.hid
import os

/// Logging subsystem shared by the library and app (`log stream --predicate
/// 'subsystem == "GCAdapterBridge"'`).
public let logSubsystem = "GCAdapterBridge"

/// Real transport: `IOHIDManager` scheduled on a private serial queue.
///
/// - Hotplug through matching/removal callbacks; the first adapter found is used and any
///   others are logged and ignored (multi-adapter support is out of scope for v1).
/// - Sends the start command on every attach, then waits for the first report, re-sending
///   up to `maxStartAttempts` times.
/// - Turns rumble off on stop.
///
/// All mutable state is confined to `queue`, which is why the class is `@unchecked Sendable`.
public final class IOKitAdapterTransport: AdapterTransport, @unchecked Sendable {
  public let events: AsyncStream<TransportEvent>
  private let continuation: AsyncStream<TransportEvent>.Continuation

  private let queue = DispatchQueue(label: "GCAdapterBridge.hid", qos: .userInteractive)
  private let manager: IOHIDManager
  private let logger = Logger(subsystem: logSubsystem, category: "transport")
  private let startVariant: StartCommandVariant
  private let firstReportTimeout: DispatchTimeInterval
  private let maxStartAttempts: Int

  // Queue-confined state.
  private var current: IOHIDDevice?
  private var gotFirstReport = false
  private var startAttempts = 0
  private var watchdog: DispatchWorkItem?
  private var started = false
  private var stopped = false

  public init(
    startVariant: StartCommandVariant = .reportID13,
    firstReportTimeout: DispatchTimeInterval = .seconds(2), maxStartAttempts: Int = 3
  ) {
    (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1024))
    manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    self.startVariant = startVariant
    self.firstReportTimeout = firstReportTimeout
    self.maxStartAttempts = max(maxStartAttempts, 1)
  }

  public func start() async throws {
    try await onQueue { try self.startOnQueue() }
  }

  public func setRumble(_ ports: [Bool]) async throws {
    try await onQueue {
      guard let device = self.current else { throw TransportError.notAttached }
      try Self.check(Self.sendRumble(ports, to: device))
    }
  }

  public func stop() async {
    try? await onQueue { self.stopOnQueue() }
  }

  // MARK: - Queue-confined implementation

  private func startOnQueue() throws {
    guard !started, !stopped else { return }
    started = true
    let matching: [String: Any] = [
      kIOHIDVendorIDKey: Int(AdapterIdentity.vendorID),
      kIOHIDProductIDKey: Int(AdapterIdentity.productID),
    ]
    IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

    // Retained for the manager's lifetime; released in the cancel handler.
    let context = Unmanaged.passRetained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(
      manager,
      { context, _, _, device in
        IOKitAdapterTransport.from(context)?.deviceMatched(device)
      }, context)
    IOHIDManagerRegisterDeviceRemovalCallback(
      manager,
      { context, _, _, device in
        IOKitAdapterTransport.from(context)?.deviceRemoved(device)
      }, context)
    IOHIDManagerRegisterInputReportCallback(
      manager,
      { context, _, sender, _, _, report, length in
        guard let sender else { return }
        let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
        let bytes = Array(UnsafeBufferPointer(start: report, count: max(0, length)))
        IOKitAdapterTransport.from(context)?.inputReport(bytes, from: device)
      }, context)
    IOHIDManagerSetDispatchQueue(manager, queue)
    IOHIDManagerSetCancelHandler(manager) {
      Unmanaged<IOKitAdapterTransport>.fromOpaque(context).release()
    }

    let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    if result != kIOReturnSuccess {
      // Not fatal: the adapter may not be plugged in yet.
      logger.notice("IOHIDManagerOpen: \(describeIOReturn(result), privacy: .public)")
    }
    IOHIDManagerActivate(manager)
    logger.notice("Transport started, matching \(GCAdapterHID.matchDescription, privacy: .public)")
  }

  private func stopOnQueue() {
    guard !stopped else { return }
    stopped = true
    watchdog?.cancel()
    if let device = current {
      _ = Self.sendRumble([false, false, false, false], to: device)
    }
    current = nil
    if started {
      IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
      IOHIDManagerCancel(manager)
    }
    continuation.finish()
    logger.notice("Transport stopped")
  }

  private func deviceMatched(_ device: IOHIDDevice) {
    guard !stopped else { return }
    guard current == nil else {
      logger.notice("Ignoring an additional GameCube adapter; only one is supported")
      return
    }
    current = device
    gotFirstReport = false
    startAttempts = 0
    logger.notice("Adapter attached")
    continuation.yield(.attached)
    sendStartCommand()
  }

  private func deviceRemoved(_ device: IOHIDDevice) {
    guard device === current else { return }
    current = nil
    watchdog?.cancel()
    logger.notice("Adapter detached")
    continuation.yield(.detached)
    // Fall back to another adapter that is still plugged in, if any.
    let remaining = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    if let other = remaining.first(where: { $0 !== device }) {
      deviceMatched(other)
    }
  }

  private func inputReport(_ bytes: [UInt8], from device: IOHIDDevice) {
    guard device === current, !stopped else { return }
    if !gotFirstReport {
      gotFirstReport = true
      watchdog?.cancel()
      logger.notice("First report after \(self.startAttempts) start command(s)")
    }
    continuation.yield(.report(bytes, receivedAt: .now))
  }

  private func sendStartCommand() {
    guard let device = current else { return }
    startAttempts += 1
    let payload: [UInt8] = [0x13]
    let reportID: CFIndex = startVariant == .reportID13 ? 0x13 : 0
    let result = IOHIDDeviceSetReport(
      device, kIOHIDReportTypeOutput, reportID, payload, payload.count)
    if result != kIOReturnSuccess {
      logger.error("Start command failed: \(describeIOReturn(result), privacy: .public)")
    }
    let item = DispatchWorkItem { [weak self] in self?.firstReportTimedOut() }
    watchdog = item
    queue.asyncAfter(deadline: .now() + firstReportTimeout, execute: item)
  }

  private func firstReportTimedOut() {
    guard current != nil, !gotFirstReport, !stopped else { return }
    if startAttempts < maxStartAttempts {
      logger.notice("No report yet; re-sending start command (attempt \(self.startAttempts + 1))")
      sendStartCommand()
    } else {
      let message = "No input reports after \(startAttempts) start commands"
      logger.error("\(message, privacy: .public)")
      continuation.yield(.error(message))
    }
  }

  // MARK: - Helpers

  private static func from(_ context: UnsafeMutableRawPointer?) -> IOKitAdapterTransport? {
    context.map { Unmanaged<IOKitAdapterTransport>.fromOpaque($0).takeUnretainedValue() }
  }

  private static func sendRumble(_ ports: [Bool], to device: IOHIDDevice) -> IOReturn {
    let flags = (0..<AdapterIdentity.portCount).map { $0 < ports.count && ports[$0] ? UInt8(1) : 0 }
    let payload: [UInt8] = [0x11] + flags
    return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x11, payload, payload.count)
  }

  private static func check(_ result: IOReturn) throws {
    guard result == kIOReturnSuccess else {
      throw TransportError.ioError(result, describeIOReturn(result))
    }
  }

  private func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        continuation.resume(with: Result { try body() })
      }
    }
  }
}
