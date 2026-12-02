import Foundation
import GCAdapterCore
import GCOutputs
import Synchronization

/// Everything the user can change in the app. Saved as JSON in UserDefaults.
public struct AppSettings: Codable, Equatable, Sendable {
  public var calibration: CalibrationSettings
  /// The mode the user last chose. Restored at launch when it is still possible.
  public var outputMode: OutputMode
  public var keyboardProfile: KeyboardMapping
  /// Ports (1–4) that keyboard mode drives. Default: port 1 only, so two controllers never
  /// fight over the same keys.
  public var keyboardPorts: [Int]

  public init(
    calibration: CalibrationSettings = CalibrationSettings(), outputMode: OutputMode = .off,
    keyboardProfile: KeyboardMapping = .default, keyboardPorts: [Int] = [1]
  ) {
    self.calibration = calibration
    self.outputMode = outputMode
    self.keyboardProfile = keyboardProfile
    self.keyboardPorts = keyboardPorts
  }

  public static let `default` = AppSettings()

  /// Missing keys fall back to defaults, so older saved settings still load.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = AppSettings.default
    calibration =
      try c.decodeIfPresent(CalibrationSettings.self, forKey: .calibration)
      ?? d.calibration
    outputMode = try c.decodeIfPresent(OutputMode.self, forKey: .outputMode) ?? d.outputMode
    keyboardProfile =
      try c.decodeIfPresent(KeyboardMapping.self, forKey: .keyboardProfile)
      ?? d.keyboardProfile
    keyboardPorts = try c.decodeIfPresent([Int].self, forKey: .keyboardPorts) ?? d.keyboardPorts
  }
}

public protocol SettingsStore: Sendable {
  func load() -> AppSettings
  func save(_ settings: AppSettings)
}

/// The app's real store.
public final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
  public static let key = "settings.v1"
  // UserDefaults is thread-safe.
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public func load() -> AppSettings {
    guard let data = defaults.data(forKey: Self.key),
      let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
    else { return .default }
    return settings
  }

  public func save(_ settings: AppSettings) {
    guard let data = try? JSONEncoder().encode(settings) else { return }
    defaults.set(data, forKey: Self.key)
  }
}

/// In-memory store for tests and the smoke test.
public final class MemorySettingsStore: SettingsStore {
  private let value: Mutex<AppSettings>
  public init(_ settings: AppSettings = .default) { value = Mutex(settings) }
  public func load() -> AppSettings { value.withLock { $0 } }
  public func save(_ settings: AppSettings) { value.withLock { $0 = settings } }
}
