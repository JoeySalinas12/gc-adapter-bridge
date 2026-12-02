import ArgumentParser
import Foundation
import GCAdapterHID

/// Phase 2 spike: open the adapter, try the start command and print raw reports.
struct Probe: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Open the adapter, try the start command variants and print raw input reports.")

  enum VariantChoice: String, ExpressibleByArgument, CaseIterable {
    case both, id13, id0
  }

  @Option(help: "Start command variant to try: both (id13 then id0), id13 or id0.")
  var variant: VariantChoice = .both

  @Flag(help: "Open with kIOHIDOptionsTypeSeizeDevice.")
  var seize = false

  @Option(help: "Number of reports to print.")
  var reports = 20

  @Option(help: "Seconds to wait after each start command.")
  var wait: Double = 1.5

  func run() throws {
    print("== gcab probe ==")
    print("Input Monitoring access: \(InputMonitoringAccess.current.rawValue)")

    let found = RawAdapterConnection.findAdapters().devices
    print("Matching adapters (\(GCAdapterHID.matchDescription)): \(found.count)")
    guard let connection = RawAdapterConnection() else {
      let nintendo = RawAdapterConnection.nintendoDevices()
      print("No adapter found. Other Nintendo (0x057e) HID devices: \(nintendo.count)")
      for info in nintendo { print(info) }
      throw ExitCode(2)
    }
    print("Device properties:")
    print(connection.info)

    let openResult = connection.open(seize: seize)
    print("IOHIDDeviceOpen(seize: \(seize)) -> \(describeIOReturn(openResult))")
    guard openResult == kIOReturnSuccess else {
      print("Input Monitoring access after open: \(InputMonitoringAccess.current.rawValue)")
      throw ExitCode(3)
    }

    var all: [RawInputReport] = []
    connection.onReport = { report in
      all.append(report)
      if all.count <= reports {
        print(
          String(
            format: "  #%02d t=%7.1fms id=0x%02x len=%2d  %@", all.count, report.time * 1000,
            report.reportID, report.bytes.count, hex(report.bytes)))
      }
    }

    print("Listening 1.0 s before sending anything...")
    connection.run(for: 1.0)
    let preStart = all.count
    print("Reports before start command: \(preStart)")

    let variants: [StartCommandVariant] =
      switch variant {
      case .both: [.reportID13, .reportID0]
      case .id13: [.reportID13]
      case .id0: [.reportID0]
      }
    var outcomes: [(StartCommandVariant, IOReturn, Int)] = []
    for v in variants {
      let before = all.count
      let result = connection.sendStart(v)
      print("SetReport start \(v.rawValue) -> \(describeIOReturn(result))")
      connection.run(for: wait)
      let received = all.count - before
      print("Reports in \(wait) s after \(v.rawValue): \(received)")
      outcomes.append((v, result, received))
    }
    connection.close()

    print("\n== Summary ==")
    print("Input Monitoring access: \(InputMonitoringAccess.current.rawValue)")
    print("Reports before start: \(preStart)")
    for (v, result, received) in outcomes {
      print("  \(v.rawValue): IOReturn \(describeIOReturn(result)), reports after: \(received)")
    }
    if preStart > 0 {
      print("  NOTE: adapter was already streaming; replug it to test variants independently.")
    }
    guard let last = all.last else {
      print("No input reports received.")
      throw ExitCode(4)
    }
    let lengths = Set(all.map(\.bytes.count)).sorted()
    let firstBytes = Set(all.compactMap(\.bytes.first)).sorted().map {
      String(format: "0x%02x", $0)
    }
    let ids = Set(all.map(\.reportID)).sorted().map { String(format: "0x%02x", $0) }
    print(
      "Total reports: \(all.count); lengths: \(lengths); first bytes: \(firstBytes); report IDs: \(ids)"
    )
    let streaming = all.dropFirst(preStart)
    if let first = streaming.first, streaming.count > 1 {
      let span = last.time - first.time
      let rate = Double(streaming.count - 1) / span
      print(
        String(
          format: "Report rate: %.1f Hz (mean interval %.2f ms)", rate,
          span * 1000 / Double(streaming.count - 1)))
    }
    let offset = last.bytes.first == 0x21 ? 1 : 0
    if last.bytes.count > offset + 36 {
      print("Trailing bytes after port 4: \(hex(Array(last.bytes[(offset + 36)...])))")
    }
    for port in 0..<4 {
      let start = offset + port * 9
      guard start + 9 <= last.bytes.count else { break }
      let block = Array(last.bytes[start..<start + 9])
      print(String(format: "Port %d status 0x%02x  block: %@", port + 1, block[0], hex(block)))
    }
  }
}
