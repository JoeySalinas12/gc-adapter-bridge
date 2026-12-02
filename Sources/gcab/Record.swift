import ArgumentParser
import Foundation
import GCAdapterHID

/// Opens the adapter, sends the start command and drives the run loop.
func withAdapter(
  variant: StartCommandVariant, _ body: (RawAdapterConnection) throws -> Void
) throws {
  guard let connection = RawAdapterConnection() else {
    print("No GameCube adapter (\(GCAdapterHID.matchDescription)) found.")
    throw ExitCode(2)
  }
  let openResult = connection.open()
  guard openResult == kIOReturnSuccess else {
    print("IOHIDDeviceOpen failed: \(describeIOReturn(openResult))")
    throw ExitCode(3)
  }
  defer { connection.close() }
  let startResult = connection.sendStart(variant)
  if startResult != kIOReturnSuccess {
    print("Start command (\(variant.rawValue)) failed: \(describeIOReturn(startResult))")
  }
  try body(connection)
}

/// Streams raw reports to a `.jsonl` fixture file.
struct Record: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Record raw input reports to a .jsonl fixture.")

  @Option(help: "Seconds to record.")
  var seconds: Double = 3

  @Option(help: "Output .jsonl path, e.g. Tests/Fixtures/p1_wired_idle.jsonl.")
  var out: String

  @Option(help: "Seconds to count down before recording starts.")
  var countdown: Int = 3

  @Option(help: "Start command variant.")
  var variant: StartCommandVariant = .reportID13

  @Option(
    help: "Comma-separated prompts shown one at a time while recording, e.g. \"A,B,X\".")
  var steps: String?

  @Option(help: "Seconds per prompt when --steps is used.")
  var stepSeconds: Double = 2

  func run() throws {
    try withAdapter(variant: variant) { connection in
      var lines: [String] = []
      var firstTime: TimeInterval?
      var recording = false
      connection.onReport = { report in
        guard recording else { return }
        let start = firstTime ?? report.time
        firstTime = start
        let tMs = ((report.time - start) * 10_000).rounded() / 10
        lines.append(
          #"{"t_ms": \#(tMs), "len": \#(report.bytes.count), "hex": "\#(hex(report.bytes))"}"#)
      }
      for remaining in stride(from: countdown, to: 0, by: -1) {
        print("Starting in \(remaining)...")
        connection.run(for: 1)
      }
      let prompts = (steps ?? "").split(separator: ",").map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      let total = prompts.isEmpty ? seconds : Double(prompts.count + 1) * stepSeconds
      print("● RECORDING for \(total) s → \(out)")
      recording = true
      if prompts.isEmpty {
        connection.run(for: total)
      } else {
        connection.run(for: stepSeconds / 2)
        for (index, prompt) in prompts.enumerated() {
          print("  [\(index + 1)/\(prompts.count)] ▶ \(prompt)")
          fflush(stdout)
          connection.run(for: stepSeconds)
        }
        print("  … hands off")
        connection.run(for: stepSeconds / 2)
      }
      recording = false
      print("■ STOPPED. \(lines.count) reports.")
      let url = URL(fileURLWithPath: out)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
      print("Wrote \(url.path)")
    }
  }
}
