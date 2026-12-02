import ArgumentParser
import Foundation
import GCAdapterHID

/// Quick spike decoding of one 9-byte port block. The tested parser lands in GCAdapterCore
/// (Phase 3); this exists only to eyeball the bit layout.
struct SpikePort: Equatable {
  var block: [UInt8]

  static let buttonNames: [(byte: Int, mask: UInt8, name: String)] = [
    (1, 0x01, "A"), (1, 0x02, "B"), (1, 0x04, "X"), (1, 0x08, "Y"),
    (1, 0x10, "←"), (1, 0x20, "→"), (1, 0x40, "↓"), (1, 0x80, "↑"),
    (2, 0x01, "Start"), (2, 0x02, "Z"), (2, 0x04, "R"), (2, 0x08, "L"),
  ]

  var line: String {
    let status = block[0]
    let kind: String =
      switch status >> 4 {
      case 0x1: "wired"
      case 0x2: "wireless"
      case 0x0: "empty"
      default: "?"
      }
    let pressed = Self.buttonNames.filter { block[$0.byte] & $0.mask != 0 }.map(\.name)
    let unknown2 = block[2] & 0xF0
    var text = String(
      format: "st=0x%02x %-8@ stick(%3d,%3d) c(%3d,%3d) L%3d R%3d  ", status, kind, block[3],
      block[4], block[5], block[6], block[7], block[8])
    text += pressed.isEmpty ? "-" : pressed.joined(separator: " ")
    if unknown2 != 0 { text += String(format: "  [b2 high bits 0x%02x]", unknown2) }
    return text
  }
}

/// Splits a raw report into its four port blocks, skipping the 0x21 header.
func portBlocks(_ bytes: [UInt8]) -> [SpikePort] {
  let offset = bytes.first == 0x21 ? 1 : 0
  return (0..<4).compactMap { port in
    let start = offset + port * 9
    guard start + 9 <= bytes.count else { return nil }
    return SpikePort(block: Array(bytes[start..<start + 9]))
  }
}

/// Live readout, one line per port.
struct Dump: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Live single-line-per-port readout of status, buttons and axes.")

  @Option(help: "Stop after this many seconds (default: run until Ctrl-C).")
  var seconds: Double?

  @Flag(help: "Print a new block only when something changes (good for logs).")
  var changes = false

  @Option(help: "Start command variant.")
  var variant: StartCommandVariant = .reportID13

  func run() throws {
    let live = isatty(STDOUT_FILENO) == 1 && !changes
    try withAdapter(variant: variant) { connection in
      var last: [SpikePort] = []
      var drawn = false
      connection.onReport = { report in
        let ports = portBlocks(report.bytes)
        guard ports != last else { return }
        last = ports
        if live {
          if drawn { print("\u{1B}[4A", terminator: "") }
          for (i, port) in ports.enumerated() {
            print("\u{1B}[2KP\(i + 1) \(port.line)")
          }
          drawn = true
        } else {
          print(String(format: "t=%8.1fms", report.time * 1000))
          for (i, port) in ports.enumerated() {
            print("  P\(i + 1) \(port.line)")
          }
        }
        fflush(stdout)
      }
      if let seconds {
        connection.run(for: seconds)
      } else {
        while true { connection.run(for: 3600) }
      }
    }
  }
}
