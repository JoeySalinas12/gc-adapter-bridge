// swift-tools-version: 6.0
import PackageDescription

let strictSettings: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny")
]

let package = Package(
  name: "gc-adapter-bridge",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "GCAdapterCore", targets: ["GCAdapterCore"]),
    .library(name: "GCAdapterHID", targets: ["GCAdapterHID"]),
    .library(name: "GCOutputs", targets: ["GCOutputs"]),
    .library(name: "BridgeEngine", targets: ["BridgeEngine"]),
    .library(name: "AppCore", targets: ["AppCore"]),
    .library(name: "AppUI", targets: ["AppUI"]),
    .executable(name: "gcab", targets: ["gcab"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")
  ],
  targets: [
    // Pure Swift: parsing, models, calibration. Must not import IOKit, AppKit or CoreHID.
    .target(name: "GCAdapterCore", swiftSettings: strictSettings),
    // IOKit transport, hotplug, rumble.
    .target(name: "GCAdapterHID", dependencies: ["GCAdapterCore"], swiftSettings: strictSettings),
    // OutputSink protocol and implementations.
    .target(name: "GCOutputs", dependencies: ["GCAdapterCore"], swiftSettings: strictSettings),
    // Glue: transport -> core -> sinks.
    .target(
      name: "BridgeEngine",
      dependencies: ["GCAdapterCore", "GCAdapterHID", "GCOutputs"],
      swiftSettings: strictSettings
    ),
    // Menu-bar app logic: observable model, settings, smoke test. No SwiftUI.
    .target(
      name: "AppCore",
      dependencies: ["BridgeEngine", "GCAdapterCore", "GCAdapterHID", "GCOutputs"],
      swiftSettings: strictSettings
    ),
    // Menu-bar app SwiftUI views and scene. The Xcode project in App/ only adds @main.
    .target(name: "AppUI", dependencies: ["AppCore"], swiftSettings: strictSettings),
    // Command-line tool.
    .executableTarget(
      name: "gcab",
      dependencies: [
        "BridgeEngine",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "GCAdapterCoreTests",
      dependencies: ["GCAdapterCore"],
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "GCOutputsTests",
      dependencies: ["GCOutputs", "GCAdapterCore"],
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "BridgeEngineTests",
      dependencies: ["BridgeEngine", "GCAdapterCore", "GCAdapterHID", "GCOutputs"],
      swiftSettings: strictSettings
    ),
    .testTarget(
      name: "AppCoreTests",
      dependencies: ["AppCore", "BridgeEngine", "GCAdapterCore", "GCAdapterHID", "GCOutputs"],
      swiftSettings: strictSettings
    ),
    // Skipped unless GCAB_HARDWARE=1.
    .testTarget(
      name: "HardwareTests",
      dependencies: ["GCAdapterHID", "GCAdapterCore"],
      swiftSettings: strictSettings
    ),
  ]
)
