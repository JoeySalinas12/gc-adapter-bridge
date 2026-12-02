import AppKit
import ArgumentParser
import BridgeEngine
import Foundation
import GCAdapterCore
import GCAdapterHID
import GCOutputs
import Synchronization

/// Shared state between the AppKit window (main thread) and the step runner (background).
final class KeytestState: Sendable {
  struct KeyEvent: Sendable {
    var key: KeyCode
    var down: Bool
  }

  private let events = Mutex<[KeyEvent]>([])
  private let windowIsKey = Mutex(false)

  func record(_ key: KeyCode, down: Bool) {
    events.withLock { $0.append(KeyEvent(key: key, down: down)) }
  }
  var count: Int { events.withLock { $0.count } }
  func events(from index: Int) -> [KeyEvent] {
    events.withLock { Array($0[min(index, $0.count)...]) }
  }
  var isKey: Bool {
    get { windowIsKey.withLock { $0 } }
    set { windowIsKey.withLock { $0 = newValue } }
  }
}

/// Step results shared between the step runner and the main run loop. A class rather than
/// a captured local `Mutex`, which Swift 6.1 (CI) refuses to send across isolation.
final class StepLog: Sendable {
  private let results = Mutex<[Keytest.StepResult]>([])
  /// Appends and returns everything so far.
  func append(_ result: Keytest.StepResult) -> [Keytest.StepResult] {
    results.withLock {
      $0.append(result)
      return $0
    }
  }
  var all: [Keytest.StepResult] { results.withLock { $0 } }
}

/// Only posts while the keytest window is focused, so keys never land in another app.
struct WindowGatedPoster: KeyEventPoster {
  let state: KeytestState
  let inner: any KeyEventPoster
  func post(_ key: KeyCode, down: Bool) {
    // Always allow releases so nothing gets stuck.
    if state.isKey || !down { inner.post(key, down: down) }
  }
}

@MainActor
final class KeyCaptureView: NSView {
  var state: KeytestState?
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) {
    if !event.isARepeat { state?.record(event.keyCode, down: true) }
  }
  override func keyUp(with event: NSEvent) {
    state?.record(event.keyCode, down: false)
  }
}

@MainActor
final class KeytestWindow: NSObject, NSWindowDelegate {
  let window: NSWindow
  let prompt = NSTextField(labelWithString: "Starting…")
  let detail = NSTextField(labelWithString: "")
  let state: KeytestState

  init(state: KeytestState) {
    self.state = state
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 320),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
      defer: false)
    super.init()
    window.title = "gcab keytest — keep this window focused"
    window.minSize = NSSize(width: 480, height: 240)
    let view = KeyCaptureView(frame: window.contentRect(forFrameRect: window.frame))
    view.state = state
    for label in [prompt, detail] {
      label.lineBreakMode = .byWordWrapping
      label.maximumNumberOfLines = 0
      label.cell?.wraps = true
      label.cell?.isScrollable = false
      label.translatesAutoresizingMaskIntoConstraints = false
    }
    prompt.font = .systemFont(ofSize: 28, weight: .semibold)
    detail.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    detail.textColor = .secondaryLabelColor
    let stack = NSStackView(views: [prompt, detail])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      prompt.widthAnchor.constraint(equalTo: stack.widthAnchor),
      detail.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
    window.contentView = view
    window.delegate = self
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
  }

  func windowDidBecomeKey(_ notification: Notification) { state.isKey = true }
  func windowDidResignKey(_ notification: Notification) { state.isKey = false }
  func windowWillClose(_ notification: Notification) { NSApp.stop(nil) }

  func show(_ text: String, _ sub: String = "") {
    prompt.stringValue = text
    detail.stringValue = sub
  }
}

/// Runs `body` on the main thread through the main run loop. `NSApp.run()` here is nested
/// inside the async main's main-queue job, so main-queue (MainActor) hops would never be
/// drained; run-loop blocks are.
func onMainRunLoop(_ body: @escaping @Sendable @MainActor () -> Void) {
  CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
    MainActor.assumeIsolated { body() }
  }
  CFRunLoopWakeUp(CFRunLoopGetMain())
}

/// Keyboard-mode integration test: drives the real adapter → engine → KeyboardSink → CGEvent
/// path and checks the key events that reach a window.
struct Keytest: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Check keyboard mode end to end: press each input and verify the key that arrives.")

  @Option(help: "Keyboard profile: 'default' or a path to a profile JSON file.")
  var profile = "default"

  @Option(help: "Controller port to test.")
  var port = 1

  @Option(help: "Write a JSON summary here.")
  var json: String?

  @Option(help: "Seconds allowed per step.")
  var timeout: Double = 15

  @Option(
    help:
      "Only run steps whose prompt contains one of these comma-separated words, e.g. \"D-Down\".")
  var only: String?

  struct Expectation: Sendable {
    var label: String
    var key: KeyCode
  }

  struct StepResult: Codable, Sendable {
    var name: String
    var key: Int
    var result: String
    var detail: String
  }

  struct Summary: Codable {
    var profile: String
    var port: Int
    var total: Int
    var passed: Int
    var failed: Int
    var steps: [StepResult]
  }

  func loadProfile() throws -> KeyboardMapping {
    if profile == "default" { return .default }
    let data = try Data(contentsOf: URL(fileURLWithPath: profile))
    return try JSONDecoder().decode(KeyboardMapping.self, from: data)
  }

  static func expectations(for mapping: KeyboardMapping) -> [Expectation] {
    let names: [(ButtonName, String)] = [
      (.a, "Press A"), (.b, "Press B"), (.x, "Press X"), (.y, "Press Y"), (.z, "Press Z"),
      (.start, "Press Start"), (.dUp, "Press D-Up"), (.dDown, "Press D-Down"),
      (.dLeft, "Press D-Left"), (.dRight, "Press D-Right"),
      (.l, "Press L to the click"), (.r, "Press R to the click"),
    ]
    var list = names.compactMap { name, label in
      mapping.buttons[name].map { Expectation(label: label, key: $0) }
    }
    for (stick, title) in [(mapping.mainStick, "main stick"), (mapping.cStick, "C-stick")] {
      guard let stick else { continue }
      list += [
        Expectation(label: "\(title.capitalized): push straight UP", key: stick.up),
        Expectation(label: "\(title.capitalized): push straight DOWN", key: stick.down),
        Expectation(label: "\(title.capitalized): push straight LEFT", key: stick.left),
        Expectation(label: "\(title.capitalized): push straight RIGHT", key: stick.right),
      ]
    }
    return list
  }

  func run() async throws {
    let mapping = try loadProfile()
    guard AccessibilityPermission.isTrusted(prompt: true) else {
      print(
        """
        Keyboard mode needs the Accessibility permission to post key events.
        macOS should have shown a dialog. Allow the app that launched gcab in
        System Settings → Privacy & Security → Accessibility, then run keytest again.
        """)
      throw ExitCode(3)
    }
    let filters = (only ?? "").split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespaces).lowercased()
    }
    let steps = Self.expectations(for: mapping).filter { step in
      filters.isEmpty || filters.contains { step.label.lowercased().contains($0) }
    }
    guard !steps.isEmpty else { throw ValidationError("--only matched no steps") }
    let state = KeytestState()
    let results = StepLog()
    let port = self.port
    let timeout = self.timeout
    let json = self.json

    // AppKit must run on the main thread; async commands start on the global executor.
    await MainActor.run {
      let app = NSApplication.shared
      app.setActivationPolicy(.regular)
      let ui = KeytestWindow(state: state)
      app.activate()

      Task.detached {
        let sink = KeyboardSink(
          mappings: [port: mapping],
          poster: WindowGatedPoster(state: state, inner: CGEventKeyPoster()))
        let engine = BridgeEngine(transport: IOKitAdapterTransport(), sinks: [sink])
        do {
          try await engine.start()
        } catch {
          onMainRunLoop { ui.show("Could not start: \(error)") }
          return
        }
        try? await Task.sleep(for: .seconds(1))
        for (index, step) in steps.enumerated() {
          onMainRunLoop {
            ui.show(
              "Step \(index + 1) of \(steps.count)\n\(step.label)",
              "Expecting key code \(step.key). Press once, then let go. 15 s per step.")
          }
          let result = await Self.runStep(step, state: state, timeout: timeout)
          print(
            "[\(index + 1)/\(steps.count)] \(step.label): \(result.result == "pass" ? "✅" : "❌") \(result.detail)"
          )
          let soFar = results.append(result)
          if let json {
            try? writeJSON(
              Self.summarize(soFar, mapping: mapping, port: port, total: steps.count), to: json,
              quiet: true)
          }
          try? await Task.sleep(for: .milliseconds(300))
        }
        await engine.stop()
        await sink.releaseAll()
        onMainRunLoop {
          let all = results.all
          let passed = all.filter { $0.result == "pass" }.count
          ui.show("Done: \(passed) of \(steps.count) passed", "Results are in Terminal.")
          NSApp.stop(nil)
          // Wake the run loop so stop takes effect.
          NSApp.postEvent(
            NSEvent.otherEvent(
              with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
      }
      app.run()
      _ = ui
    }

    let summary = Self.summarize(
      results.all, mapping: mapping, port: port, total: steps.count)
    print("\nResult: \(summary.passed)/\(summary.total) passed")
    if let json { try writeJSON(summary, to: json) }
    if summary.failed > 0 { throw ExitCode(1) }
  }

  static func summarize(
    _ all: [StepResult], mapping: KeyboardMapping, port: Int, total: Int
  ) -> Summary {
    let passed = all.filter { $0.result == "pass" }.count
    return Summary(
      profile: mapping.name, port: port, total: total, passed: passed, failed: total - passed,
      steps: all)
  }

  /// Passes when the expected key goes down and up again and no other key arrives.
  static func runStep(_ step: Expectation, state: KeytestState, timeout: Double) async -> StepResult
  {
    var cursor = state.count
    var sawDown = false
    let deadline = ContinuousClock.now + .seconds(timeout)
    func result(_ ok: Bool, _ detail: String) -> StepResult {
      StepResult(name: step.label, key: Int(step.key), result: ok ? "pass" : "fail", detail: detail)
    }
    while ContinuousClock.now < deadline {
      for event in state.events(from: cursor) {
        cursor += 1
        if event.key != step.key {
          if event.down { return result(false, "unexpected key \(event.key)") }
          continue
        }
        if event.down {
          sawDown = true
        } else if sawDown {
          return result(true, "key \(step.key) down and up")
        }
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return result(false, sawDown ? "key never released" : "timed out (is the window focused?)")
  }
}
