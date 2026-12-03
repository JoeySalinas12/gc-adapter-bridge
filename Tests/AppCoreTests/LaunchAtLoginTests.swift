import Foundation
import Testing

@testable import AppCore

@Suite struct LaunchAtLoginTests {
  let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

  private func availability(_ path: String) -> LaunchAtLogin.Availability {
    LaunchAtLogin.availability(bundleURL: URL(filePath: path), homeDirectory: home)
  }

  @Test func installedInApplicationsIsAvailable() {
    #expect(availability("/Applications/GCAdapterBridge.app") == .available)
  }

  @Test func installedInUserApplicationsIsAvailable() {
    #expect(availability("/Users/someone/Applications/GCAdapterBridge.app") == .available)
  }

  @Test func developmentBuildIsNotAvailable() {
    let path =
      "/Users/someone/Dev/gc-adapter-bridge/.build/xcode/Build/Products/Debug/GCAdapterBridge.app"
    guard case .unavailable(let reason) = availability(path) else {
      Issue.record("a development build must not register itself as the login item")
      return
    }
    #expect(reason.contains("Applications"))
  }

  @Test func appStillOnTheDiskImageIsNotAvailable() {
    #expect(availability("/Volumes/GameCube Adapter Bridge/GCAdapterBridge.app") != .available)
  }

  @Test func translocatedAppIsNotAvailable() {
    // Gatekeeper runs a quarantined app from a random read-only path until it is moved.
    let path = "/private/var/folders/xy/T/AppTranslocation/1234-ABCD/d/GCAdapterBridge.app"
    #expect(availability(path) != .available)
  }

  @Test func lookalikeFolderIsNotAvailable() {
    #expect(availability("/Applications-old/GCAdapterBridge.app") != .available)
    #expect(availability("/Users/someone/ApplicationsBackup/GCAdapterBridge.app") != .available)
  }

  @Test func subfolderOfApplicationsIsAvailable() {
    #expect(availability("/Applications/Games/GCAdapterBridge.app") == .available)
  }
}
