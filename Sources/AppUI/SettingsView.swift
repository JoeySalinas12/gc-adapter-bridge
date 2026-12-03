import AppCore
import AppKit
import GCAdapterCore
import GCOutputs
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  let model: AppModel

  var body: some View {
    TabView {
      GeneralSettings(model: model).tabItem { Label("General", systemImage: "gearshape") }
      DeadZoneSettings(model: model).tabItem { Label("Sticks", systemImage: "circle.dotted") }
      KeyboardSettings(model: model).tabItem { Label("Keyboard", systemImage: "keyboard") }
    }
    .frame(width: 520, height: 560)
  }
}

// MARK: - General

struct GeneralSettings: View {
  let model: AppModel
  @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
  @State private var loginMessage: String?
  private let loginUnavailableReason: String? = {
    if case .unavailable(let reason) = LaunchAtLogin.current { return reason }
    return nil
  }()

  var body: some View {
    Form {
      Section("Startup") {
        Toggle("Launch at login", isOn: $launchAtLogin)
          .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
          .disabled(loginUnavailableReason != nil)
        if let loginUnavailableReason {
          Text(loginUnavailableReason).font(.caption).foregroundStyle(.secondary)
        } else if let loginMessage {
          Text(loginMessage).font(.caption).foregroundStyle(.secondary)
        }
      }
      Section("Permissions") {
        LabeledContent("Accessibility") {
          Button("Open Settings") { open(AccessibilityPermission.settingsURL) }
        }
        Text("Needed for keyboard mode. Allow GCAdapterBridge, then pick Keyboard again.")
          .font(.caption).foregroundStyle(.secondary)
        LabeledContent("Input Monitoring") {
          Button("Open Settings") { open(Self.inputMonitoringURL) }
        }
        Text("Not needed on the Macs tested so far; open it if the adapter shows no input.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Calibration") {
        Text("Leave the sticks and triggers untouched, then recalibrate.")
          .font(.caption).foregroundStyle(.secondary)
        HStack {
          ForEach(1...4, id: \.self) { port in
            Button("Port \(port)") { Task { await model.recalibrate(port: port) } }
              .disabled(model.snapshot.ports[port - 1].connection == .none)
          }
        }
      }
    }
    .formStyle(.grouped)
  }

  static let inputMonitoringURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!

  private func open(_ url: URL) { NSWorkspace.shared.open(url) }

  private func setLaunchAtLogin(_ on: Bool) {
    guard loginUnavailableReason == nil else { return }
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      loginMessage = nil
    } catch {
      loginMessage = "Could not change: \(error.localizedDescription)"
    }
    if SMAppService.mainApp.status == .requiresApproval {
      loginMessage = "Approve GCAdapterBridge in System Settings → General → Login Items."
      SMAppService.openSystemSettingsLoginItems()
    }
    launchAtLogin = SMAppService.mainApp.status == .enabled
  }
}

// MARK: - Dead zones

struct DeadZoneSettings: View {
  let model: AppModel

  var body: some View {
    Form {
      Section("Dead zones") {
        slider("Sticks", \.stickDeadZone, 0...0.4)
        slider("Triggers", \.triggerDeadZone, 0...0.3)
      }
      Section("Range") {
        slider("Main stick radius", \.stickRadius, 60...127, percent: false)
        slider("C-stick radius", \.cStickRadius, 60...127, percent: false)
        slider("Trigger full press", \.triggerFullPress, 150...255, percent: false)
      }
      Section {
        Button("Restore defaults") {
          var settings = model.settings
          settings.calibration = CalibrationSettings()
          Task { await model.update(settings) }
        }
      }
      Section("Live (port 1)") {
        HStack(spacing: 16) {
          StickView(value: model.snapshot.ports[0].stick, color: .primary)
            .frame(width: 60, height: 60).scaleEffect(2.2).frame(width: 60, height: 60)
          StickView(value: model.snapshot.ports[0].cStick, color: .yellow)
            .scaleEffect(2.2).frame(width: 60, height: 60)
          TriggerBar(label: "L", value: model.snapshot.ports[0].l, clicked: false)
          TriggerBar(label: "R", value: model.snapshot.ports[0].r, clicked: false)
        }
      }
    }
    .formStyle(.grouped)
    .onAppear { model.startPolling(every: AppController.livePoll) }
    .onDisappear { model.startPolling(every: AppController.idlePoll) }
  }

  private func slider(
    _ title: String, _ key: WritableKeyPath<CalibrationSettings, Float>,
    _ range: ClosedRange<Float>, percent: Bool = true
  ) -> some View {
    let value = model.settings.calibration[keyPath: key]
    return LabeledContent(title) {
      HStack {
        Slider(
          value: Binding(
            get: { value },
            set: { new in
              var settings = model.settings
              settings.calibration[keyPath: key] = new
              Task { await model.update(settings) }
            }), in: range)
        Text(percent ? "\(Int((value * 100).rounded())) %" : "\(Int(value.rounded()))")
          .monospacedDigit().frame(width: 44, alignment: .trailing)
      }
    }
  }
}

// MARK: - Keyboard profile

struct KeyboardSettings: View {
  let model: AppModel
  @State private var capturing: KeyBindingSlot?
  @State private var monitor: Any?

  var body: some View {
    Form {
      Section("Ports") {
        HStack {
          ForEach(1...4, id: \.self) { port in
            Toggle("Port \(port)", isOn: portBinding(port))
          }
        }
        Text("Ports that send keys. Two ports on the same keys will press the same keys.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("Keys") {
        ForEach(KeyBindingSlot.all, id: \.self) { slot in
          LabeledContent(slot.label) {
            HStack {
              Button(buttonTitle(slot)) { startCapture(slot) }
                .frame(minWidth: 120)
              Button {
                var settings = model.settings
                slot.set(nil, in: &settings.keyboardProfile)
                Task { await model.update(settings) }
              } label: {
                Image(systemName: "xmark.circle")
              }
              .buttonStyle(.borderless)
              .disabled(slot.isStick || slot.key(in: model.settings.keyboardProfile) == nil)
              .help("Unassign")
            }
          }
        }
      }
      Section {
        Button("Restore default keys") {
          var settings = model.settings
          settings.keyboardProfile = .default
          Task { await model.update(settings) }
        }
      }
    }
    .formStyle(.grouped)
    .onDisappear { stopCapture() }
  }

  private func buttonTitle(_ slot: KeyBindingSlot) -> String {
    if capturing == slot { return "Press a key…" }
    return slot.key(in: model.settings.keyboardProfile).map(KeyNames.name(for:)) ?? "—"
  }

  private func portBinding(_ port: Int) -> Binding<Bool> {
    Binding(
      get: { model.settings.keyboardPorts.contains(port) },
      set: { on in
        var settings = model.settings
        var ports = Set(settings.keyboardPorts)
        if on { ports.insert(port) } else { ports.remove(port) }
        settings.keyboardPorts = ports.sorted()
        Task { await model.update(settings) }
      })
  }

  private func startCapture(_ slot: KeyBindingSlot) {
    stopCapture()
    capturing = slot
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
      let isKeyDown = event.type == .keyDown
      let keyCode = event.keyCode
      let modifierReleased =
        event.type == .flagsChanged
        && event.modifierFlags.isDisjoint(with: .deviceIndependentFlagsMask)
      MainActor.assumeIsolated {
        if modifierReleased { return }
        if !(isKeyDown && keyCode == 53) {  // Esc cancels
          var settings = model.settings
          slot.set(keyCode, in: &settings.keyboardProfile)
          Task { await model.update(settings) }
        }
        stopCapture()
      }
      return nil  // swallow the key while capturing
    }
  }

  private func stopCapture() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    capturing = nil
  }
}
