# gc-adapter-bridge — Implementation Plan

> Execution guide for building **gc-adapter-bridge** with Claude Code.
> Repo: https://github.com/JoeySalinas12/gc-adapter-bridge
>
> **Goal:** a signed macOS menu-bar app that reads the Nintendo GameCube Controller Adapter (WUP-028, USB `057e:0337`) and exposes each connected controller to macOS, first as keyboard input and then, after Apple approves `com.apple.developer.hid.virtual.device`, as virtual HID gamepads that work in every game.

---

## 0. How to use this plan

- Work **one phase at a time**. Each phase has: tasks, a **Claude Code prompt** to start the session, **acceptance criteria**, and **validation commands**.
- A phase is done only when every check under **Validation** passes and the result is committed.
- Steps marked **🧑 HUMAN** need you physically (pressing buttons, approving macOS permission prompts, signing in to Apple). Claude Code runs the tools and reads their output. You do the physical part when the tool prompts you.
- Steps marked **⏸ BLOCKED** need Apple's approval of the HID Virtual Device permission.
- Never paste passwords, Apple ID credentials or signing certificates into Claude Code. Store them yourself in Keychain (see Phase 7).

### Overview

| Phase | What | Needs hardware | Needs Apple approval |
|---|---|---|---|
| 1 | Repo scaffolding, tooling, CI | No | No |
| 2 | Spike: open the adapter and dump raw reports | 🧑 Yes | No |
| 3 | Core library: parsing, state, calibration (TDD) | Fixtures only | No |
| 4 | HID transport: hotplug, init, rumble | 🧑 Yes | No |
| 5 | Output layer: keyboard mode, virtual gamepad code | Partly | Gamepad run: ⏸ |
| 6 | Menu-bar app | 🧑 Yes | No |
| 7 | Signing, notarization, release pipeline | No | No |
| 8 | Virtual gamepads live, compatibility matrix | 🧑 Yes | ⏸ Yes |
| 9 | Polish, docs, v1.0 | 🧑 Yes | ⏸ Yes |

---

## 1. Technical reference (put this in `docs/PROTOCOL.md`)

### Device
- Vendor ID `0x057E`, Product ID `0x0337`, full-speed USB (12 Mb/s).
- Black plug: data and power. Gray plug: power only, needed for rumble.
- The HID descriptor uses the **Game Controls** usage page (0x05), not Generic Desktop, which is why macOS and SDL ignore it.

### Start command
- Send a single byte `0x13` as an output report. Until this is sent, the adapter sends no input reports.

### Input report (37 bytes)
```
byte 0       : 0x21 (report ID / header)
bytes 1..9   : port 1
bytes 10..18 : port 2
bytes 19..27 : port 3
bytes 28..36 : port 4
```
Each 9-byte port block:

| Offset | Field | Notes |
|---|---|---|
| 0 | status | high nibble: `0x1` = wired, `0x2` = wireless (WaveBird), `0x0` = nothing connected. Bit `0x04` is believed to mean the gray power cable is connected (**verify in Phase 2**) |
| 1 | buttons 1 | A `0x01`, B `0x02`, X `0x04`, Y `0x08`, D-Left `0x10`, D-Right `0x20`, D-Down `0x40`, D-Up `0x80` |
| 2 | buttons 2 | Start `0x01`, Z `0x02`, R digital `0x04`, L digital `0x08` |
| 3 | main stick X | 0–255, center about 128 |
| 4 | main stick Y | 0–255, up = higher |
| 5 | C-stick X | 0–255 |
| 6 | C-stick Y | 0–255 |
| 7 | L analog | 0–255 |
| 8 | R analog | 0–255 |

### Rumble output report (5 bytes)
```
0x11, p1, p2, p3, p4      // each 0x00 = off, 0x01 = on
```

### macOS-specific unknowns to settle in Phase 2
1. Does `IOHIDDeviceSetReport` need report ID `0x13` with payload `[0x13]`, or report ID 0 with payload `[0x13]`? Try both and record which works.
2. Does the input callback buffer include the leading `0x21` (37 bytes) or start at port 1 (36 bytes)? Log the length and first byte.
3. Does reading require the **Input Monitoring** permission?
4. What does the status byte look like with and without the gray cable?

Record the answers in `docs/PROTOCOL.md` under **"Verified on macOS"** along with the macOS version and Mac model.

---

## 2. Architecture

```
┌────────────────────────────────────────────────────────────┐
│ GCAdapterBridge.app (menu bar, SwiftUI)                    │
│   status, visualizer, settings, output-mode switch         │
└──────────────┬─────────────────────────────────────────────┘
               │
┌──────────────▼─────────────┐    ┌─────────────────────────────┐
│ BridgeEngine (actor)       │──▶ │ OutputSink protocol         │
│ wires transport → core →   │    │  • NullSink (tests)         │
│ sinks; owns lifecycle      │    │  • LoggingSink (CLI)        │
└──────┬──────────────┬──────┘    │  • KeyboardSink (CGEvent)   │
       │              │           │  • VirtualGamepadSink ⏸     │
┌──────▼──────┐ ┌─────▼────────┐  └─────────────────────────────┘
│ GCAdapterHID│ │ GCAdapterCore│   pure Swift, no IOKit:
│ IOKit       │ │ ReportParser │   100% unit-testable
│ transport,  │ │ PortState    │
│ hotplug,    │ │ Calibration  │
│ rumble      │ │ DeadZones    │
└─────────────┘ └──────────────┘
```

### Swift Package layout
```
gc-adapter-bridge/
├── Package.swift
├── project.yml                     # XcodeGen spec for the .app (Phase 6)
├── Makefile                        # one-word commands for Claude Code
├── CLAUDE.md                       # standing instructions for Claude Code
├── docs/
│   ├── PROTOCOL.md
│   ├── TESTING.md
│   └── COMPATIBILITY.md            # game/app test matrix (Phase 8)
├── Sources/
│   ├── GCAdapterCore/              # parsing, models, calibration (no OS deps)
│   ├── GCAdapterHID/               # IOKit transport
│   ├── GCOutputs/                  # OutputSink + implementations
│   ├── BridgeEngine/               # glue, actor
│   └── gcab/                       # CLI (swift-argument-parser)
├── App/                            # menu-bar app sources (Phase 6)
├── Tests/
│   ├── GCAdapterCoreTests/
│   ├── GCOutputsTests/
│   ├── BridgeEngineTests/
│   ├── HardwareTests/              # skipped unless GCAB_HARDWARE=1
│   └── Fixtures/                   # recorded .jsonl report captures
└── .github/workflows/ci.yml
```

### Key design rules
- **GCAdapterCore must not import IOKit, AppKit or CoreHID.** It takes `[UInt8]` in and gives value types out, so it can be tested on CI without hardware.
- Transport and sinks sit behind protocols (`AdapterTransport`, `OutputSink`) so every layer above them can be tested with fakes.
- Use Swift 6 strict concurrency, with `BridgeEngine` as an actor.
- Minimum target: **macOS 15** (CoreHID's virtual device API requires it). Confirm against your Mac's version in Phase 1.

---

## 3. Testing and validation strategy (put this in `docs/TESTING.md`)

| Layer | Tool | What Claude Code can do on its own | Needs 🧑 |
|---|---|---|---|
| Unit | **Swift Testing** (`import Testing`) via `swift test` | Write and run all of it | — |
| Fixture / golden | Recorded `.jsonl` captures replayed through the parser | Replay, diff, regenerate snapshots | Make the recordings |
| Property-based | Seeded random 37-byte reports | Fuzz the parser: no crashes, outputs in range | — |
| Lint / format | `swift-format lint --strict` | Run and fix | — |
| Static | `swift build -Xswiftc -warnings-as-errors`, strict concurrency | Run and fix | — |
| Hardware-in-the-loop | `gcab check` interactive script plus `HardwareTests` (`GCAB_HARDWARE=1`) | Launch the run, read the JSON results | Press the buttons it asks for |
| Latency | `gcab bench` | Run it and compare to budget | Adapter plugged in |
| App UI | Launch-smoke test, screenshots | Build, launch, check the log | Glance at the menu |
| Compatibility | Manual matrix in `docs/COMPATIBILITY.md` | Prepare the checklist, record results | Play each game ⏸ |
| CI | GitHub Actions `macos-15` runner | Push, read CI logs with `gh run view` | — |

### Fixture format (`Tests/Fixtures/*.jsonl`)
One line per report:
```json
{"t_ms": 12.4, "len": 37, "hex": "21 14 01 00 80 80 80 80 1a 1c 00 ..."}
```
Name files after what was done, e.g. `p1_wired_idle.jsonl`, `p1_a_b_x_y.jsonl`, `p1_full_stick_circle.jsonl`, `p2_wavebird_connect.jsonl`, `all_ports_unplug_replug.jsonl`, `p1_triggers_sweep.jsonl`.

### Coverage targets
- `GCAdapterCore`: **≥ 95%** line coverage (`swift test --enable-code-coverage`).
- `GCOutputs` mapping logic: **≥ 90%**.
- Transport and app: covered by hardware and smoke checks, not by line coverage.

### Hardware check (`gcab check`)
An interactive, scripted test Claude Code can launch for you:
```
$ gcab check --port 1 --json results/check-p1.json
[1/14] Press and hold A on port 1 ...      ✅ (A only, 180 ms)
[2/14] Press and hold B on port 1 ...      ✅
...
[12/14] Rotate the main stick a full circle ✅ range x:[22,231] y:[19,234]
[13/14] Fully press L, then release         ✅ L analog peak 231, digital click seen
[14/14] Rumble test: did port 1 vibrate? (y/n) y ✅
```
- Each step times out after 15 s (counts as a fail, not a hang).
- It writes a JSON summary. Claude Code reads the JSON to decide whether the phase passes.
- It checks that **only** the expected input changed (catches wrong bitmasks).

### Latency budget (`gcab bench`)
- Measures the time from a report arriving to the output sink being called, over 10 s.
- Budget: **p99 < 1 ms** for processing. The adapter's own interval is about 8 ms at its default 125 Hz.
- Also reports the actual report rate, to confirm the adapter is streaming at the expected interval.

---

## Phase 1 — Repo scaffolding, tooling, CI

### Tasks
1. Clone the repo locally: `git clone https://github.com/JoeySalinas12/gc-adapter-bridge`.
2. Create `Package.swift` with the targets above, plus a dependency on `swift-argument-parser`.
3. Add stub sources so everything compiles, and one passing test per test target.
4. Add `Makefile` targets:
   ```make
   build:     swift build -Xswiftc -warnings-as-errors
   test:      swift test --parallel
   coverage:  swift test --enable-code-coverage && scripts/coverage.sh
   lint:      swift-format lint --strict --recursive Sources Tests
   format:    swift-format format --in-place --recursive Sources Tests
   hw-test:   GCAB_HARDWARE=1 swift test --filter HardwareTests
   check:     swift run gcab check --port 1 --json results/check-p1.json
   ci:        lint build test
   ```
5. Add `scripts/coverage.sh`: runs `llvm-cov report` on the test binary, prints per-target coverage, and exits non-zero if `GCAdapterCore` is below 95%.
6. Add `.github/workflows/ci.yml` on `macos-15`: checkout → `make ci` → coverage. Hardware tests stay off in CI.
7. Write `CLAUDE.md` (template in Appendix A).
8. Add `.gitignore` (`.build/`, `results/`, `*.xcodeproj` if generated, `DerivedData/`).
9. Add `docs/PROTOCOL.md` and `docs/TESTING.md` from sections 1 and 3 of this plan.

### Claude Code prompt
> Read PLAN.md and CLAUDE.md. Execute Phase 1 exactly. Use Swift 6, macOS 15 minimum and Swift Testing. When done, run `make ci` and `make coverage`, show me the output, and commit with message "Phase 1: scaffolding, tooling and CI". Then push and use `gh run watch` to confirm CI passes.

### Acceptance criteria
- [ ] `make ci` passes locally with zero warnings.
- [ ] The GitHub Actions run is green (`gh run list --limit 1`).
- [ ] `CLAUDE.md`, `docs/PROTOCOL.md` and `docs/TESTING.md` are committed.

### Validation
```
make ci && make coverage && gh run list --limit 1
sw_vers                              # record the macOS version in docs/PROTOCOL.md
```

---

## Phase 2 — Spike: open the adapter and dump raw reports 🧑

Goal: answer the four macOS unknowns in section 1 with the smallest possible code. This spike is the riskiest part of the project, so do it before writing any real architecture code.

### Tasks
1. In the `gcab` CLI, add `gcab probe`:
   - Uses `IOHIDManager`, matching VID `0x057E` / PID `0x0337`.
   - Opens the device, prints its properties (usage page, usage, max input/output report sizes, transport).
   - Tries the start command in both variants (report ID `0x13` + `[0x13]`, then report ID 0 + `[0x13]`) and prints the `IOReturn` for each.
   - Registers an input report callback and prints `len`, report ID and hex for the first 20 reports.
2. Add `gcab record --seconds N --out Tests/Fixtures/<name>.jsonl`: streams reports to a fixture file.
3. Add `gcab dump`: a live, single-line-per-port readout (status, buttons, axes) for a quick look.
4. 🧑 Record these fixtures (Claude Code runs each command and tells you what to do):
   - `p1_wired_idle` (controller on port 1, hands off, 3 s)
   - `p1_buttons_each` (press each button one at a time, in a fixed order Claude Code gives you)
   - `p1_main_stick_circle`, `p1_cstick_circle`
   - `p1_triggers_sweep` (slow press to full click and release, L then R)
   - `ports_hotplug` (plug and unplug a controller in each port)
   - `no_gray_cable_idle` and `gray_cable_idle` (to identify the power bit)
   - `wavebird_*` if you have a WaveBird
5. Write the findings into `docs/PROTOCOL.md` → "Verified on macOS".

### Claude Code prompt
> Execute Phase 2 of PLAN.md. Build `gcab probe` first and run it. I have the adapter plugged in with a controller in port 1. If macOS shows a permission prompt, stop and tell me exactly what to approve. Then build `record` and `dump`, and guide me through recording each fixture in step 4 one at a time, telling me exactly what to do with the controller before you start each recording. Finally, update docs/PROTOCOL.md with the verified behaviour.

### Acceptance criteria
- [ ] `gcab probe` receives input reports after the start command (record which variant worked).
- [ ] All four unknowns are answered in `docs/PROTOCOL.md`.
- [ ] At least 7 fixture files are committed.
- [ ] `gcab dump` shows button presses on the right bits, checked by eye.

### Validation
```
swift run gcab probe | tee results/probe.txt
ls -la Tests/Fixtures/
grep -A20 "Verified on macOS" docs/PROTOCOL.md
```

**If the device can't be opened**, try these in order: (a) check System Settings → Privacy & Security → Input Monitoring; (b) try the CoreHID `HIDDeviceClient` API instead of `IOHIDManager`; (c) try seizing the device (`kIOHIDOptionsTypeSeizeDevice`). Record the outcome. Don't move on until one of them works.

---

## Phase 3 — Core library with test-driven development

Pure Swift. No hardware needed. Fixtures from Phase 2 are the ground truth.

### Tasks
1. **Models** (`GCAdapterCore`):
   ```swift
   enum ConnectionType { case none, wired, wireless }
   struct Buttons: OptionSet { a, b, x, y, start, z, l, r, dUp, dDown, dLeft, dRight }
   struct RawPort { status: UInt8; buttons: Buttons; stick, cStick: (UInt8, UInt8); l, r: UInt8 }
   struct AdapterReport { ports: [RawPort] /* count == 4 */; hasRumblePower: Bool }
   struct PortState { connection; buttons; stick, cStick: SIMD2<Float> /* -1...1 */; l, r: Float /* 0...1 */ }
   ```
2. **`ReportParser.parse(_ bytes: [UInt8]) throws -> AdapterReport`**
   - Accepts 37-byte (with `0x21`) and 36-byte buffers, based on the Phase 2 findings.
   - Throws typed errors for a wrong length or header. Never crashes.
3. **`Calibration`**
   - Records each stick's resting center when a controller connects (first N reports with sticks idle).
   - Normalizes the stick range against a configurable max radius (default about 100 units from center for official controllers; tune using the circle fixtures).
   - Uses a radial dead zone (default 0.10) for the sticks and a separate dead zone for triggers.
   - Clamps all outputs to the valid range.
4. **`PortTracker`**: watches the stream and emits events: `.connected(port, type)`, `.disconnected(port)`, `.changed(port, PortState)`. Re-calibrates when a controller reconnects.
5. **`FixtureReplayer`** (test support): loads a `.jsonl` file and feeds it through the parser and tracker.

### Tests to write first (Swift Testing)
- `ReportParserTests`
  - Parses each fixture without error.
  - In `p1_buttons_each`, exactly one expected button turns on in each segment (table-driven, one case per button).
  - Wrong lengths and headers throw the right error.
  - **Property test:** 10,000 seeded random 37-byte buffers starting with `0x21` → no crash, 4 ports, every value in range.
- `CalibrationTests`
  - The idle fixture normalizes to `|stick| < deadzone` → reported as exactly 0.
  - The circle fixture reaches magnitude ≥ 0.95 in all 8 directions.
  - Applying calibration twice gives the same result as applying it once.
- `PortTrackerTests`
  - The hotplug fixture produces the expected connect/disconnect sequence (golden snapshot).
  - No duplicate `.connected` events for a port that stays connected.
- `GoldenSnapshotTests`
  - For each fixture, serialize the resulting `PortState` stream to `Tests/Fixtures/snapshots/<name>.json` and compare. Regenerate with `GCAB_UPDATE_SNAPSHOTS=1 swift test`. Claude Code may only regenerate snapshots when a behaviour change is intended, and must say so in the commit message.

### Claude Code prompt
> Execute Phase 3 of PLAN.md using strict test-driven development: write the failing tests first, run them to show they fail, then implement. Use the fixtures from Phase 2 as ground truth. Finish when `make ci` and `make coverage` pass with GCAdapterCore at or above 95%. Commit after each of steps 2, 3 and 4.

### Acceptance criteria
- [ ] Every test listed above exists and passes.
- [ ] `GCAdapterCore` coverage ≥ 95%.
- [ ] `GCAdapterCore` has no imports other than Foundation (check with `grep -r "^import" Sources/GCAdapterCore`).

### Validation
```
make ci && make coverage
grep -rh "^import" Sources/GCAdapterCore | sort -u     # expect: import Foundation only
```

---

## Phase 4 — HID transport: hotplug, start command, rumble 🧑

### Tasks
1. Define the `AdapterTransport` protocol:
   ```swift
   protocol AdapterTransport: Sendable {
     var reports: AsyncStream<[UInt8]> { get }
     var events: AsyncStream<TransportEvent> { get }   // .attached, .detached, .error
     func start() async throws
     func setRumble(_ ports: [Bool]) async throws       // count == 4
     func stop() async
   }
   ```
2. `IOKitAdapterTransport` implements it using the method that worked in Phase 2:
   - Hotplug through `IOHIDManager` matching callbacks.
   - Sends the start command on every attach, then waits for the first report (2 s timeout; retry 3 times).
   - Turns rumble off for all ports on stop, detach and app quit.
   - Handles several adapters by choosing the first and logging the rest. Multi-adapter support isn't in scope for v1.
3. `FakeTransport` for tests: replays fixtures and records rumble calls.
4. `BridgeEngine` (actor): transport → parser → tracker → sinks. Survives adapter unplug and replug.
5. CLI: `gcab run --sink log` (prints events), `gcab rumble --port 1 --ms 500`, `gcab check` (interactive script, section 3), `gcab bench`.
6. `HardwareTests` target (skipped unless `GCAB_HARDWARE=1`):
   - The adapter attaches and the first report arrives within 2 s of `start()`.
   - The report rate stays within ±20% of the rate measured in Phase 2 over 5 s.
   - Rumble on/off returns success (vibration is confirmed in `gcab check`).

### Tests (no hardware)
- `BridgeEngineTests` with `FakeTransport`: unplug/replug mid-stream recovers; rumble calls reach the transport; sinks get events in order; `stop()` turns rumble off.

### Claude Code prompt
> Execute Phase 4 of PLAN.md. Write the BridgeEngine tests with FakeTransport first. Then implement IOKitAdapterTransport using the method verified in docs/PROTOCOL.md. When it's ready, run `make hw-test`, then `make check` and walk me through it. Finally, run `swift run gcab bench` and report p50/p99 processing time and the measured report rate.

### Acceptance criteria
- [ ] `make ci` is green, and `make hw-test` is green with the adapter plugged in.
- [ ] `results/check-p1.json` shows 14/14 passed. Repeat for each port you have controllers for.
- [ ] `gcab bench` processing p99 < 1 ms.
- [ ] 🧑 Unplugging and replugging the adapter during `gcab run` recovers with no restart.

### Validation
```
make ci && make hw-test && make check
swift run gcab bench --seconds 10 --json results/bench.json
```

---

## Phase 5 — Output layer

### 5A. Keyboard mode (usable now)
1. `OutputSink` protocol:
   ```swift
   protocol OutputSink: Sendable {
     func portConnected(_ port: Int, _ type: ConnectionType) async
     func portDisconnected(_ port: Int) async
     func update(_ port: Int, _ state: PortState) async
   }
   ```
2. `KeyboardMapping`: a pure, Codable mapping from buttons and stick directions to key codes. Sticks turn into 4- or 8-way key presses with hysteresis (press at 0.5, release at 0.35). Triggers press keys past a threshold. Profiles are stored as JSON.
3. `KeyboardSink`: computes key down/up changes from state differences and posts them with `CGEvent`. Needs the Accessibility permission (`AXIsProcessTrustedWithOptions` prompt).
4. Tests:
   - Mapping logic is fully unit-tested with a fake `KeyEventPoster`: correct key-down/up order, no stuck keys when a port disconnects, hysteresis works at the threshold edges.
   - Replay fixtures → expected key event sequence (golden snapshot).
5. 🧑 Integration: `gcab keytest` opens a small window that records the key events it receives, and checks them against the expected sequence while you press buttons.

### 5B. Virtual gamepad code (write now, run ⏸)
1. `GamepadDescriptor`: build a HID report descriptor (Generic Desktop / Game Pad) with 12 buttons, a hat switch for the D-pad, X/Y (main stick), Z/Rz (C-stick) and Rx/Ry (triggers), and a matching `encode(PortState) -> [UInt8]`.
2. `VirtualGamepadSink`: one CoreHID `HIDVirtualDevice` per connected port. Create it on connect, remove it on disconnect, send input reports on update. Wrap it behind `#if VIRTUAL_HID_ENTITLED` or a runtime check so the app still builds and runs without the permission, and shows "Virtual gamepad mode needs approval."
3. Compatibility identity profiles (an experiment for Phase 8):
   - `generic`: your own VID/PID and the descriptor above.
   - `ds4Compatible`: a DualShock 4 style descriptor and report layout. **Decide in Phase 8** whether this ships, since it borrows Sony's IDs. Keep it off by default.
4. Tests (no permission needed):
   - **Descriptor validation:** write a small HID descriptor parser in the tests and check usage page/usage, button count, axis count and that the report size in bits adds up to `encode()`'s output length.
   - Golden bytes: `encode()` output for fixed `PortState` values matches snapshots.
   - Round trip: decode(encode(state)) ≈ state within quantization error.
   - `VirtualGamepadSink` with a fake `VirtualDeviceFactory`: create/remove lifecycle follows connect/disconnect, no leaks across 100 hotplug cycles.

### Claude Code prompt
> Execute Phase 5 of PLAN.md. Start with 5A using test-driven development, then guide me through `gcab keytest`. Then do 5B. The CoreHID virtual device code must compile but stay disabled, because the entitlement isn't approved yet. Show me the descriptor validation test output.

### Acceptance criteria
- [ ] `make ci` is green, and `GCOutputs` coverage ≥ 90%.
- [ ] 🧑 `gcab keytest` passes; a keyboard-supported game is playable in keyboard mode.
- [ ] Descriptor validation and golden-byte tests pass.
- [ ] The app builds with and without the entitlement flag.

### Validation
```
make ci && make coverage
swift run gcab keytest --profile default
swift build -Xswiftc -DVIRTUAL_HID_ENTITLED     # must compile
```

---

## Phase 6 — Menu-bar app 🧑

### Tasks
1. Install XcodeGen (`brew install xcodegen`) and write `project.yml` for `GCAdapterBridge.app`: macOS 15, `LSUIElement = YES` (menu bar only, no Dock icon), Hardened Runtime on, linking the package's library targets.
2. The entitlements file starts **without** `com.apple.developer.hid.virtual.device`. A second build configuration `Release-Entitled` adds it for Phase 8.
3. SwiftUI `MenuBarExtra`:
   - Adapter status (not found / connected / rumble power present).
   - 4 port rows: connection type and a small live visualizer (sticks, triggers, pressed buttons).
   - Output mode picker: Off / Keyboard / Virtual Gamepad (disabled with a reason until entitled).
   - Settings window: dead zones, keyboard profile editor, launch at login (`SMAppService.mainApp`), "Recalibrate port N".
   - Permission helpers: buttons that open the right System Settings panes (Accessibility, Input Monitoring).
4. Logging with `os.Logger` (subsystem `com.<you>.GCAdapterBridge`), so Claude Code can read logs with `log show --predicate 'subsystem == "..."' --last 5m`.
5. Smoke test: `make app-smoke` builds the app, launches it with `--smoke-test` (runs the engine against `FakeTransport` for 3 s, writes `results/smoke.json`, exits 0), and checks the result.

### Claude Code prompt
> Execute Phase 6 of PLAN.md. Generate the Xcode project with XcodeGen and build with `xcodebuild`. Add the `--smoke-test` launch mode and the `make app-smoke` target and run it. Then launch the real app, and tell me what to check in the menu while you watch the logs with `log stream`.

### Acceptance criteria
- [ ] `make app-smoke` passes.
- [ ] 🧑 The menu shows live input from all connected ports; keyboard mode works from the app.
- [ ] The app survives sleep/wake and adapter unplug/replug (check the logs after each).
- [ ] No Dock icon; launch at login works after a reboot.

### Validation
```
xcodegen generate && xcodebuild -scheme GCAdapterBridge -configuration Debug build | xcbeautify
make app-smoke
log show --predicate 'subsystem == "com.<you>.GCAdapterBridge"' --last 10m | tail -50
```

---

## Phase 7 — Signing, notarization, release pipeline

### Tasks
1. 🧑 In Xcode → Settings → Accounts, make sure your **Developer ID Application** certificate exists. Create it if not.
2. 🧑 Store notarization credentials yourself (Claude Code must never see them):
   ```
   xcrun notarytool store-credentials "gcab-notary" --apple-id <you> --team-id 9V2999T4R5
   ```
3. `scripts/release.sh`: archive → export with Developer ID → zip → `notarytool submit --keychain-profile gcab-notary --wait` → `stapler staple` → build a DMG.
4. Release checks in the script:
   - `codesign --verify --deep --strict --verbose=2 GCAdapterBridge.app`
   - `spctl --assess --type execute --verbose GCAdapterBridge.app` → "accepted, source=Notarized Developer ID"
   - `codesign -d --entitlements - GCAdapterBridge.app` → expected entitlements only.
5. GitHub Release draft with `gh release create v0.1.0-keyboard --draft --notes-file CHANGELOG.md`.

### Claude Code prompt
> Execute Phase 7 of PLAN.md. The keychain profile "gcab-notary" already exists. Do not ask for or handle any credentials. Write scripts/release.sh, run it, and show me the output of all three checks. Create a draft GitHub release, but don't publish it.

### Acceptance criteria
- [ ] All three checks pass on the built app.
- [ ] 🧑 The DMG installs and runs on your Mac without Gatekeeper warnings.
- [ ] A **draft** release `v0.1.0-keyboard` exists. You publish it yourself.

---

## Phase 8 — Virtual gamepads live ⏸ 🧑

Start when Apple approves **HID Virtual Device** for your App ID.

### Tasks
1. 🧑 In Certificates, Identifiers & Profiles → your App ID → Capabilities, turn on HID Virtual Device and save. Regenerate the provisioning profiles.
2. Switch to the `Release-Entitled` configuration and turn on `VIRTUAL_HID_ENTITLED`.
3. Check that the system sees the devices:
   - `hidutil list | grep -i gcab` (or your product name) shows one device per connected controller.
   - `ioreg -l -w0 | grep -i -A5 "<product name>"`
4. Run the **compatibility matrix**. Fill in `docs/COMPATIBILITY.md` for both identity profiles (`generic`, `ds4Compatible`):

| Consumer | How to test | generic | ds4Compatible |
|---|---|---|---|
| Apple Game Controller framework | `gcab gc-probe` (lists `GCController.controllers()`, shows live input) | | |
| SDL3 | SDL `testcontroller` (build from source) | | |
| Browser Gamepad API | Safari/Chrome on a gamepad tester page | | |
| Dolphin | Controller config, "SDL" or "Input" device | | |
| Ryujinx | Input settings, Player 1–4 | | |
| Steam | Settings → Controller → Test | | |
| A native Mac game that uses Game Controller | play test | | |

5. Rumble from games back to the adapter (via the virtual device's output reports) for any profile that supports it.
6. Re-run `make ci`, `make hw-test`, `make check` and `gcab bench` with the gamepad sink on. Latency budget is still p99 < 1 ms.
7. Decide whether to ship `ds4Compatible` and write the decision and reasoning in `docs/COMPATIBILITY.md`.

### Claude Code prompt
> The HID Virtual Device entitlement is approved and enabled on the App ID. Execute Phase 8 of PLAN.md. Build `gcab gc-probe` first. Then guide me through every row of the compatibility matrix for both profiles, one at a time, and record results in docs/COMPATIBILITY.md.

### Acceptance criteria
- [ ] Virtual devices appear and disappear with controller connect/disconnect.
- [ ] The compatibility matrix is filled in for both profiles.
- [ ] At least SDL3 and the Game Controller framework work with one profile. If neither works, stop and reassess the approach before Phase 9.

---

## Phase 9 — Polish and v1.0 ⏸

- Per-game profiles (output mode and mapping), selected automatically by the frontmost app's bundle ID.
- An "Unsupported adapter detected" message for adapters in PC mode, with instructions.
- README: install, permissions, troubleshooting, compatibility table, demo GIF.
- `scripts/release.sh` → `v1.0.0`. Optionally a Homebrew cask.
- Final validation run: everything from Phases 3–8 on a clean macOS user account.

---

## Appendix A — `CLAUDE.md` template

```markdown
# gc-adapter-bridge: instructions for Claude Code

## Project
macOS menu-bar app bridging the Nintendo GameCube USB adapter (057e:0337) to keyboard
and (after Apple approval) virtual HID gamepads. Plan: PLAN.md. Protocol: docs/PROTOCOL.md.

## Rules
- Swift 6, strict concurrency, macOS 15+. Swift Testing for all new tests.
- GCAdapterCore must stay free of IOKit/AppKit/CoreHID imports.
- Test-driven: write or extend tests before implementation. Never delete or weaken a test to get green.
- Run `make ci` before every commit. Commit messages start with the phase, e.g. "P3: ...".
- Snapshots: only regenerate (GCAB_UPDATE_SNAPSHOTS=1) for intended behaviour changes,
  and say so in the commit message.
- Hardware steps: when a step needs the human (button presses, permission prompts),
  stop, give one clear instruction, and wait.
- Never request, read, or handle passwords, Apple ID credentials, or certificates.
  Notarization uses the keychain profile "gcab-notary".
- Never publish GitHub releases; create drafts only.
- Never add the com.apple.developer.hid.virtual.device entitlement outside the
  Release-Entitled configuration.

## Commands
make build | test | lint | format | coverage | ci | hw-test | check | app-smoke
swift run gcab probe | dump | record | run | rumble | check | bench | keytest | gc-probe
```

## Appendix B — Optional Claude Code hooks

Add to `.claude/settings.json` so tests run automatically after edits to the core library:
```json
{
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          { "type": "command", "command": "cd \"$CLAUDE_PROJECT_DIR\" && swift test --filter GCAdapterCoreTests 2>&1 | tail -15" }
        ]
      }
    ]
  }
}
```

## Appendix C — Risks and what to do

| Risk | Signal | Response |
|---|---|---|
| macOS won't let user-space code open the adapter | Phase 2 `probe` fails in all three variants | Try CoreHID `HIDDeviceClient`; last resort, a DriverKit USB driver (needs a separate entitlement for Nintendo's vendor ID, unlikely to be approved) |
| Apple denies or stalls the entitlement | No answer after about 6 weeks | Reply to the request / Developer Support; keep shipping keyboard mode; consider contributing to OpenJoystickDriver |
| Games ignore virtual devices | Phase 8 matrix mostly empty | Try `ds4Compatible`; check how JoyCon2Mac and OpenJoystickDriver present their devices |
| Clone adapters behave differently | Reports from other adapters fail parsing | Add their fixtures; make the parser tolerant; document supported adapters |
| Report rate lower than expected | `bench` shows long intervals | Acceptable for v1; overclocking needs a driver and is out of scope |
