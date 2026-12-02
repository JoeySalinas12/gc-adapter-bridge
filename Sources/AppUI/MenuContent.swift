import AppCore
import GCAdapterCore
import GCOutputs
import SwiftUI

struct MenuContent: View {
  let model: AppModel
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Circle()
          .fill(model.adapterStatus == .notFound ? Color.secondary : Color.green)
          .frame(width: 8, height: 8)
        Text(model.adapterStatus.displayText).font(.headline)
      }

      VStack(spacing: 6) {
        ForEach(0..<4, id: \.self) { index in
          PortRow(port: index + 1, state: model.snapshot.ports[index])
        }
      }

      Divider()

      Text("Output").font(.subheadline).foregroundStyle(.secondary)
      Picker("Output", selection: modeBinding) {
        ForEach(OutputMode.allCases, id: \.self) { mode in
          Text(mode.displayName)
            .tag(mode)
            .selectionDisabled(!model.availability(of: mode).isAvailable)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      if let reason = model.availability(of: .virtualGamepad).reason {
        Text("Virtual Gamepad: \(reason)").font(.caption).foregroundStyle(.secondary)
      }
      if let message = model.modeMessage {
        Text(message).font(.caption).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let error = model.snapshot.lastError {
        Text("Last problem: \(error)").font(.caption).foregroundStyle(.secondary)
          .lineLimit(2)
      }

      Divider()

      HStack {
        Button("Settings…") {
          NSApp.activate()
          openSettings()
        }
        Spacer()
        Button("Quit") { NSApp.terminate(nil) }
      }
    }
    .padding(14)
    .frame(width: 340)
    .onAppear { model.startPolling(every: AppController.livePoll) }
    .onDisappear { model.startPolling(every: AppController.idlePoll) }
  }

  private var modeBinding: Binding<OutputMode> {
    Binding(
      get: { model.mode },
      set: { newMode in Task { await model.select(newMode) } })
  }
}

struct PortRow: View {
  let port: Int
  let state: PortState

  var body: some View {
    HStack(spacing: 10) {
      Text("P\(port)").font(.system(.body, design: .monospaced)).frame(width: 24)
      if state.connection == .none {
        Text("Empty").foregroundStyle(.secondary)
        Spacer()
      } else {
        Text(state.connection == .wireless ? "WaveBird" : "Wired")
          .font(.caption).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
        StickView(value: state.stick, color: .primary)
        StickView(value: state.cStick, color: .yellow)
        TriggerBar(label: "L", value: state.l, clicked: state.buttons.contains(.l))
        TriggerBar(label: "R", value: state.r, clicked: state.buttons.contains(.r))
        ButtonsView(buttons: state.buttons)
        Spacer(minLength: 0)
      }
    }
    .frame(height: 30)
    .accessibilityElement(children: .combine)
  }
}

struct StickView: View {
  let value: SIMD2<Float>
  let color: Color

  var body: some View {
    Canvas { context, size in
      let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
      context.stroke(Path(ellipseIn: rect), with: .color(.secondary.opacity(0.6)))
      let r = rect.width / 2
      let center = CGPoint(x: rect.midX, y: rect.midY)
      let dot = CGPoint(
        x: center.x + CGFloat(value.x) * (r - 3), y: center.y - CGFloat(value.y) * (r - 3))
      context.fill(
        Path(ellipseIn: CGRect(x: dot.x - 3, y: dot.y - 3, width: 6, height: 6)),
        with: .color(color))
    }
    .frame(width: 26, height: 26)
  }
}

struct TriggerBar: View {
  let label: String
  let value: Float
  let clicked: Bool

  var body: some View {
    VStack(spacing: 1) {
      GeometryReader { geo in
        ZStack(alignment: .bottom) {
          RoundedRectangle(cornerRadius: 2).stroke(.secondary.opacity(0.6))
          RoundedRectangle(cornerRadius: 2)
            .fill(clicked ? Color.accentColor : Color.secondary)
            .frame(height: geo.size.height * CGFloat(min(max(value, 0), 1)))
        }
      }
      .frame(width: 8, height: 18)
      Text(label).font(.system(size: 8))
    }
  }
}

struct ButtonsView: View {
  let buttons: Buttons
  private static let shown: [(Buttons, String)] = [
    (.a, "A"), (.b, "B"), (.x, "X"), (.y, "Y"), (.z, "Z"), (.start, "S"),
    (.dUp, "↑"), (.dDown, "↓"), (.dLeft, "←"), (.dRight, "→"),
  ]

  var body: some View {
    HStack(spacing: 2) {
      ForEach(Self.shown, id: \.1) { button, name in
        Text(name)
          .font(.system(size: 9, weight: .semibold, design: .rounded))
          .frame(width: 11)
          .foregroundStyle(buttons.contains(button) ? Color.accentColor : .secondary.opacity(0.4))
      }
    }
  }
}
