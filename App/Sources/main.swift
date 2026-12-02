import AppCore
import AppUI
import Foundation

// `GCAdapterBridge --smoke-test [--smoke-output PATH]` runs the engine against a fake
// transport for about 3 s, writes a JSON result and exits (0 when every check passed).
let arguments = CommandLine.arguments
if arguments.contains("--smoke-test") {
  let output: String =
    arguments.firstIndex(of: "--smoke-output").flatMap { index in
      arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
    } ?? "results/smoke.json"
  Task { @MainActor in
    let result = await SmokeTest.run()
    do {
      try result.write(to: URL(fileURLWithPath: output))
    } catch {
      FileHandle.standardError.write(Data("Could not write \(output): \(error)\n".utf8))
      exit(2)
    }
    for check in result.checks {
      print("\(check.passed ? "✅" : "❌") \(check.name) \(check.detail)")
    }
    print(result.ok ? "Smoke test passed → \(output)" : "Smoke test FAILED → \(output)")
    exit(result.ok ? 0 : 1)
  }
  dispatchMain()
} else {
  GCAdapterBridgeApp.main()
}
