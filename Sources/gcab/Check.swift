import ArgumentParser
import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Synchronization

/// Sink that keeps a log of everything for one port so the check script can poll it.
final class PortRecorder: OutputSink {
  enum Entry: Sendable {
    case connected(ConnectionType)
    case disconnected
    case state(PortState)
  }

  let port: Int
  private let log = Mutex<[Entry]>([])

  init(port: Int) { self.port = port }

  func portConnected(_ port: Int, _ type: ConnectionType) async {
    if port == self.port { log.withLock { $0.append(.connected(type)) } }
  }
  func portDisconnected(_ port: Int) async {
    if port == self.port { log.withLock { $0.append(.disconnected) } }
  }
  func update(_ port: Int, _ state: PortState) async {
    if port == self.port { log.withLock { $0.append(.state(state)) } }
  }

  var count: Int { log.withLock { $0.count } }
  func entries(from index: Int) -> [Entry] {
    log.withLock { Array($0[min(index, $0.count)...]) }
  }
  var connected: Bool {
    log.withLock { log in
      for entry in log.reversed() {
        switch entry {
        case .connected, .state: return true
        case .disconnected: return false
        }
      }
      return false
    }
  }
}

/// Interactive hardware check: asks for each input in turn, verifies that only that input
/// changed, and writes a JSON summary.
struct Check: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Interactive hardware check of every input (and rumble) on one port.")

  @Option(help: "Port 1–4 to check.")
  var port = 1

  @Option(help: "Write a JSON summary here.")
  var json: String?

  @Option(help: "Seconds allowed per step before it counts as a fail.")
  var timeout: Double = 15

  @Flag(help: "Skip the rumble step (e.g. no gray power plug).")
  var skipRumble = false

  @Flag(help: "Start immediately instead of waiting for Enter.")
  var noWait = false

  func validate() throws {
    guard (1...4).contains(port) else { throw ValidationError("--port must be 1–4") }
  }

  enum Step {
    case button(Buttons, String)
    case trigger(Buttons, String)
    case stick(main: Bool)
    case rumble

    var title: String {
      switch self {
      case .button(_, let name): "Press and release \(name)"
      case .trigger(_, let name): "Press \(name) all the way to the click, then release"
      case .stick(let main): "Rotate the \(main ? "main stick" : "C-stick") in full circles"
      case .rumble: "Rumble test"
      }
    }

    var name: String {
      switch self {
      case .button(_, let name), .trigger(_, let name): name
      case .stick(let main): main ? "main stick" : "C-stick"
      case .rumble: "rumble"
      }
    }
  }

  static let steps: [Step] = [
    .button(.a, "A"), .button(.b, "B"), .button(.x, "X"), .button(.y, "Y"),
    .button(.start, "Start"), .button(.z, "Z"), .button(.dUp, "D-Up"),
    .button(.dDown, "D-Down"), .button(.dLeft, "D-Left"), .button(.dRight, "D-Right"),
    .trigger(.r, "R"), .trigger(.l, "L"), .stick(main: true), .stick(main: false), .rumble,
  ]

  struct StepResult: Codable {
    var index: Int
    var name: String
    var result: String  // pass | fail | skip
    var detail: String
    var durationMs: Int
  }

  struct Summary: Codable {
    var port: Int
    var total: Int
    var passed: Int
    var failed: Int
    var skipped: Int
    var steps: [StepResult]
  }

  func run() async throws {
    let recorder = PortRecorder(port: port)
    let engine = BridgeEngine(transport: IOKitAdapterTransport(), sinks: [recorder])
    try await engine.start()

    say("Waiting for a controller in port \(port) ...")
    guard await poll(timeout: timeout, { recorder.connected }) else {
      say("No controller in port \(port) after \(Int(timeout)) s.")
      await engine.stop()
      throw ExitCode(2)
    }
    say("Controller found. Hands off the controller between steps.")
    if !noWait {
      say("Press Enter to begin ...", newline: false)
      _ = readLine()
    }
    say("")

    var results: [StepResult] = []
    for (offset, step) in Self.steps.enumerated() {
      let index = offset + 1
      let label = "[\(index)/\(Self.steps.count)] \(step.title) on port \(port)"
      if case .rumble = step, skipRumble {
        say("\(label) ... ⏭  skipped (--skip-rumble)")
        results.append(
          StepResult(
            index: index, name: step.name, result: "skip", detail: "skipped", durationMs: 0))
        continue
      }
      // Let the previous step's input settle before starting.
      _ = await poll(timeout: 3) { Self.isIdle(recorder) }
      say("\(label) ...", newline: false)
      let started = ContinuousClock.now
      let (passed, detail) = await run(step, recorder: recorder, engine: engine)
      let ms = Int((ContinuousClock.now - started).microseconds / 1000)
      say(" \(passed ? "✅" : "❌") \(detail)")
      results.append(
        StepResult(
          index: index, name: step.name, result: passed ? "pass" : "fail", detail: detail,
          durationMs: ms))
    }
    await engine.stop()

    let summary = Summary(
      port: port, total: results.count,
      passed: results.filter { $0.result == "pass" }.count,
      failed: results.filter { $0.result == "fail" }.count,
      skipped: results.filter { $0.result == "skip" }.count, steps: results)
    say(
      "\nResult: \(summary.passed)/\(summary.total) passed, \(summary.failed) failed, "
        + "\(summary.skipped) skipped")
    if let json { try writeJSON(summary, to: json) }
    if summary.failed > 0 { throw ExitCode(1) }
  }

  // MARK: - Steps

  private func run(_ step: Step, recorder: PortRecorder, engine: BridgeEngine) async -> (
    Bool, String
  ) {
    switch step {
    case .button(let button, let name):
      return await checkButton(button, name: name, recorder: recorder)
    case .trigger(let button, let name):
      return await checkTrigger(button, name: name, recorder: recorder)
    case .stick(let main):
      return await checkStick(main: main, recorder: recorder)
    case .rumble:
      return await checkRumble(engine: engine)
    }
  }

  /// Watches new states until `update` returns a verdict or the step times out.
  private func watch(
    _ recorder: PortRecorder, _ update: (PortState) -> (Bool, String)?
  ) async -> (Bool, String) {
    var cursor = recorder.count
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
      for entry in recorder.entries(from: cursor) {
        cursor += 1
        switch entry {
        case .disconnected: return (false, "controller disconnected")
        case .connected: continue
        case .state(let state):
          if let verdict = update(state) { return verdict }
        }
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return (false, "timed out after \(Int(timeout)) s")
  }

  /// Describes any input other than `allowedButtons`, the allowed stick and trigger.
  static func foreign(
    _ s: PortState, allowedButtons: Buttons, mainStick: Bool = false, cStick: Bool = false,
    l: Bool = false, r: Bool = false
  ) -> String? {
    var found: [String] = []
    let extra = s.buttons.subtracting(allowedButtons)
    if !extra.isEmpty { found.append("\(extra)") }
    if !mainStick, magnitude(s.stick) > 0.3 { found.append("main stick") }
    if !cStick, magnitude(s.cStick) > 0.3 { found.append("C-stick") }
    if !l, s.l > 0.3 { found.append("L analog") }
    if !r, s.r > 0.3 { found.append("R analog") }
    return found.isEmpty ? nil : found.joined(separator: ", ")
  }

  private func checkButton(_ button: Buttons, name: String, recorder: PortRecorder) async -> (
    Bool, String
  ) {
    var pressedAt: ContinuousClock.Instant?
    return await watch(recorder) { state in
      if let other = Self.foreign(state, allowedButtons: button) {
        return (false, "unexpected input: \(other)")
      }
      if state.buttons.contains(button) {
        if pressedAt == nil { pressedAt = .now }
      } else if let pressedAt {
        let held = Int((ContinuousClock.now - pressedAt).microseconds / 1000)
        return (true, "(\(name) only, \(held) ms)")
      }
      return nil
    }
  }

  private func checkTrigger(_ button: Buttons, name: String, recorder: PortRecorder) async -> (
    Bool, String
  ) {
    let isL = button == .l
    var peak: Float = 0
    var clicked = false
    return await watch(recorder) { state in
      let analog = isL ? state.l : state.r
      if let other = Self.foreign(state, allowedButtons: button, l: isL, r: !isL) {
        return (false, "unexpected input: \(other)")
      }
      peak = max(peak, analog)
      if state.buttons.contains(button) { clicked = true }
      if peak >= 0.95, clicked, analog < 0.1, !state.buttons.contains(button) {
        return (true, String(format: "%@ analog peak %.2f, digital click seen", name, peak))
      }
      return nil
    }
  }

  private func checkStick(main: Bool, recorder: PortRecorder) async -> (Bool, String) {
    var peaks = [Float](repeating: 0, count: 8)
    return await watch(recorder) { state in
      let v = main ? state.stick : state.cStick
      if let other = Self.foreign(state, allowedButtons: [], mainStick: main, cStick: !main) {
        return (false, "unexpected input: \(other)")
      }
      let m = magnitude(v)
      if m > 0.5 {
        let degrees = atan2(Double(v.y), Double(v.x)) * 180 / .pi
        let sector = Int(((degrees + 22.5 + 360).truncatingRemainder(dividingBy: 360)) / 45)
        peaks[sector] = max(peaks[sector], m)
      }
      if peaks.allSatisfy({ $0 >= 0.9 }) {
        return (true, String(format: "all 8 directions ≥ 0.90 (weakest %.2f)", peaks.min()!))
      }
      return nil
    }
  }

  private func checkRumble(engine: BridgeEngine) async -> (Bool, String) {
    do {
      try await engine.setRumble(port: port, on: true)
      try await Task.sleep(for: .seconds(1))
      try await engine.setRumble(port: port, on: false)
    } catch {
      return (false, "rumble command failed: \(error)")
    }
    say(" did port \(port) vibrate? (y/n) ", newline: false)
    let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    return answer.hasPrefix("y") ? (true, "vibration confirmed") : (false, "no vibration reported")
  }

  // MARK: - Helpers

  static func isIdle(_ recorder: PortRecorder) -> Bool {
    for entry in recorder.entries(from: max(0, recorder.count - 1)) {
      if case .state(let s) = entry {
        return s.buttons.isEmpty && magnitude(s.stick) < 0.2 && magnitude(s.cStick) < 0.2
          && s.l < 0.1 && s.r < 0.1
      }
    }
    return true
  }

  private func poll(timeout: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

func magnitude(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }

func say(_ text: String, newline: Bool = true) {
  print(text, terminator: newline ? "\n" : "")
  fflush(stdout)
}
