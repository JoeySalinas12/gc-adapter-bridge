import ArgumentParser
import BridgeEngine
import GCAdapterHID

@main
struct GCAB: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "gcab",
    abstract: "GameCube adapter bridge command-line tool.",
    version: "0.0.1",
    subcommands: [
      Info.self, Probe.self, Record.self, Dump.self, Run.self, Rumble.self, Check.self, Bench.self,
      Keytest.self,
    ],
    defaultSubcommand: Info.self
  )
}

struct Info: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Print what this tool looks for.")

  func run() throws {
    print("gcab: looking for GameCube adapter \(GCAdapterHID.matchDescription)")
  }
}

extension StartCommandVariant: ExpressibleByArgument {}

/// Hex dump helper shared by the spike commands.
func hex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
}
