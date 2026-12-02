import ArgumentParser
import BridgeEngine
import GCAdapterHID

@main
struct GCAB: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "gcab",
    abstract: "GameCube adapter bridge command-line tool.",
    version: "0.0.1",
    subcommands: [Info.self],
    defaultSubcommand: Info.self
  )
}

struct Info: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Print what this tool looks for.")

  func run() async throws {
    print("gcab: looking for GameCube adapter \(GCAdapterHID.matchDescription)")
  }
}
