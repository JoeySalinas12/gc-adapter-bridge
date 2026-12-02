import ArgumentParser
import Foundation
import GCAdapterHID

/// Waits (up to `timeout`) for the transport to deliver its first report.
func waitForFirstReport(_ transport: IOKitAdapterTransport, timeout: Duration) async -> Bool {
  let deadline = Task {
    try await Task.sleep(for: timeout)
    await transport.stop()
  }
  defer { deadline.cancel() }
  for await event in transport.events {
    if case .report = event { return true }
  }
  return false
}

/// Pulses rumble on one port.
struct Rumble: AsyncParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Turn rumble on for one port briefly.")

  @Option(help: "Port 1–4.")
  var port = 1

  @Option(help: "How long to rumble, in milliseconds.")
  var ms = 500

  func validate() throws {
    guard (1...4).contains(port) else { throw ValidationError("--port must be 1–4") }
    guard (1...10_000).contains(ms) else { throw ValidationError("--ms must be 1–10000") }
  }

  func run() async throws {
    let transport = IOKitAdapterTransport()
    try await transport.start()
    guard await waitForFirstReport(transport, timeout: .seconds(3)) else {
      print("No adapter found.")
      throw ExitCode(2)
    }
    var ports = [false, false, false, false]
    ports[port - 1] = true
    try await transport.setRumble(ports)
    print("Rumble ON port \(port) for \(ms) ms (needs the gray power plug to actually vibrate)")
    try await Task.sleep(for: .milliseconds(ms))
    try await transport.setRumble([false, false, false, false])
    print("Rumble OFF")
    await transport.stop()
  }
}
