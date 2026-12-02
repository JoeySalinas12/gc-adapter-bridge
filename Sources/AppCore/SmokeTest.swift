import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Synchronization

/// `GCAdapterBridge --smoke-test`: runs the app model and engine against a scripted
/// `FakeTransport` (no hardware, no real key events) and reports what worked.
public enum SmokeTest {
  public struct Check: Codable, Equatable, Sendable {
    public var name: String
    public var passed: Bool
    public var detail: String
  }

  public struct Result: Codable, Equatable, Sendable {
    public var ok: Bool
    public var checks: [Check]
    public var reportsProcessed: Int
    public var keyEventsPosted: Int
    public var virtualGamepadsAvailable: Bool
    public var durationMs: Int

    public func write(to url: URL) throws {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(self).write(to: url, options: .atomic)
    }
  }

  /// Attach, then port 1: idle, A press and release, main stick right and back.
  public static func script() -> [FakeTransport.Step] {
    func report(buttons: UInt8 = 0, stickX: UInt8 = 128) -> FakeTransport.Step {
      .report(
        [0x21, 0x10, buttons, 0, stickX, 128, 128, 128, 0, 0]
          + [UInt8](repeating: 0, count: 27) + [0x21])
    }
    return [.attach] + Array(repeating: report(), count: 6)
      + Array(repeating: report(buttons: 0x01), count: 3) + Array(repeating: report(), count: 3)
      + Array(repeating: report(stickX: 228), count: 3) + Array(repeating: report(), count: 3)
  }

  /// Feeds the script's reports evenly over `duration`.
  @MainActor
  public static func run(duration: Duration = .seconds(3)) async -> Result {
    let started = ContinuousClock.now
    let poster = CountingPoster()
    let environment = AppEnvironment(
      keyPoster: poster, isAccessibilityTrusted: { _ in true },
      virtualGamepadsAvailable: VirtualDevices.isAvailable,
      virtualDeviceFactory: UnavailableVirtualDeviceFactory())
    let engine = BridgeEngine(
      transport: FakeTransport(script: [.attach], finishAfterScript: false))
    let model = AppModel(engine: engine, environment: environment, store: MemorySettingsStore())
    var checks: [Check] = []
    func check(_ name: String, _ passed: Bool, _ detail: String = "") {
      checks.append(Check(name: name, passed: passed, detail: detail))
    }

    do {
      try await model.start()
      check("engine starts", true)
    } catch {
      check("engine starts", false, "\(error)")
    }
    await model.select(.keyboard)
    check("keyboard mode turns on", model.mode == .keyboard, model.modeMessage ?? "")

    let reports = script().compactMap { step -> [UInt8]? in
      if case .report(let bytes) = step { return bytes }
      return nil
    }
    let gap = duration / max(reports.count, 1)
    for bytes in reports {
      await engine.process(.report(bytes, receivedAt: .now))
      try? await Task.sleep(for: gap)
    }
    await model.refresh()
    let snap = model.snapshot
    check("adapter attached", snap.isAdapterAttached)
    check("port 1 wired", snap.ports[0].connection == .wired, snap.ports[0].connection.rawValue)
    check(
      "every report processed", snap.reportsProcessed == reports.count,
      "\(snap.reportsProcessed)/\(reports.count)")
    let events = poster.events
    let sawA = events.contains { $0 == (Key.x, true) } && events.contains { $0 == (Key.x, false) }
    let sawRight =
      events.contains { $0 == (Key.rightArrow, true) }
      && events.contains { $0 == (Key.rightArrow, false) }
    check("A posts X down and up", sawA)
    check("stick right posts Right Arrow down and up", sawRight)

    await model.select(.virtualGamepad)
    if environment.virtualGamepadsAvailable {
      check("virtual gamepad mode turns on", model.mode == .virtualGamepad)
    } else {
      check(
        "virtual gamepad refused with a reason",
        model.mode == .keyboard && model.modeMessage == VirtualGamepadError.notEntitled.description,
        model.modeMessage ?? "")
    }

    await model.select(.off)
    check("off releases every key", poster.held.isEmpty, "held: \(poster.held.sorted())")
    await model.stop()
    check("stops cleanly", model.mode == .off)

    return Result(
      ok: checks.allSatisfy(\.passed), checks: checks, reportsProcessed: snap.reportsProcessed,
      keyEventsPosted: events.count, virtualGamepadsAvailable: environment.virtualGamepadsAvailable,
      durationMs: Int((ContinuousClock.now - started) / .milliseconds(1)))
  }
}

/// Records key events instead of posting them.
final class CountingPoster: KeyEventPoster {
  private let storage = Mutex<[(KeyCode, Bool)]>([])
  func post(_ key: KeyCode, down: Bool) { storage.withLock { $0.append((key, down)) } }
  var events: [(KeyCode, Bool)] { storage.withLock { $0 } }
  var held: Set<KeyCode> {
    var held = Set<KeyCode>()
    for (key, down) in events {
      if down { held.insert(key) } else { held.remove(key) }
    }
    return held
  }
}
