# Testing and validation

| Layer | Tool | What Claude Code can do on its own | Needs a human |
|---|---|---|---|
| Unit | **Swift Testing** (`import Testing`) via `swift test` | Write and run all of it | — |
| Fixture / golden | Recorded `.jsonl` captures replayed through the parser | Replay, diff, regenerate snapshots | Make the recordings |
| Property-based | Seeded random 37-byte reports | Fuzz the parser: no crashes, outputs in range | — |
| Lint / format | `swift format lint --strict` | Run and fix | — |
| Static | `swift build -Xswiftc -warnings-as-errors`, strict concurrency | Run and fix | — |
| Hardware-in-the-loop | `gcab check` interactive script plus `HardwareTests` (`GCAB_HARDWARE=1`) | Launch the run, read the JSON results | Press the buttons it asks for |
| Latency | `gcab bench` | Run it and compare to budget | Adapter plugged in |
| App UI | Launch-smoke test, screenshots | Build, launch, check the log | Glance at the menu |
| Compatibility | Manual matrix in `docs/COMPATIBILITY.md` | Prepare the checklist, record results | Play each game |
| CI | GitHub Actions `macos-15` runner | Push, read CI logs with `gh run view` | — |

## Commands

```
make ci         # lint + build (warnings as errors) + test
make coverage   # tests with coverage, then per-target thresholds
make hw-test    # HardwareTests with GCAB_HARDWARE=1 (adapter plugged in)
make check      # interactive hardware check on port 1 (CHECK_FLAGS=--skip-rumble without gray plug)
make bench      # 10 s latency / report-rate benchmark → results/bench.json
```

## Fixture format (`Tests/Fixtures/*.jsonl`)

One line per report:

```json
{"t_ms": 12.4, "len": 37, "hex": "21 14 01 00 80 80 80 80 1a 1c 00 ..."}
```

Name files after what was done, e.g. `p1_wired_idle.jsonl`, `p1_a_b_x_y.jsonl`,
`p1_full_stick_circle.jsonl`, `p2_wavebird_connect.jsonl`, `all_ports_unplug_replug.jsonl`,
`p1_triggers_sweep.jsonl`.

Golden snapshots live in `Tests/Fixtures/snapshots/`. Regenerate with
`GCAB_UPDATE_SNAPSHOTS=1 swift test`, only for intended behaviour changes, and say so in
the commit message.

## Keyboard mode (`gcab keytest`)

Drives adapter → engine → KeyboardSink → CGEvent and checks which keys a focused window
receives: 12 buttons plus 4 directions on each stick (20 steps with the default profile).
Needs the Accessibility permission for the app that launches it (run from Terminal.app).
Keys are only posted while the keytest window is focused. Results go to
`results/keytest.json` after every step; `--only "D-Down,Z"` reruns selected steps.

Last run (2026-12-02, default profile, port 1): 19/20 on the full pass, the one failure
being D-Down receiving D-Left's key (a thumb roll on the D-pad, not a mapping fault);
`--only D-Down` then passed. `gcab run --sink keyboard` was also tried in a real game
with no stuck or laggy inputs reported.

Key-event golden snapshots for every fixture live in `Tests/Fixtures/snapshots/keyboard/`.

## Virtual gamepad (Phase 5B, runs in Phase 8)

Without the entitlement the CoreHID code is compiled out; `make build-entitled` (part of
`make ci`) compiles it with `-DVIRTUAL_HID_ENTITLED`. Tests cover the HID report descriptor
(parsed by a small descriptor parser in the tests), golden report bytes, encode/decode
round trips and the sink's create/remove lifecycle across 100 hotplug cycles.

## Menu-bar app (`make app-smoke`)

The app's logic lives in `AppCore` (observable `AppModel`, settings, smoke test) and is
unit-tested with `FakeTransport` and a recording key poster: mode switching, the
Accessibility and entitlement gates, saved settings, sleep/wake key release and live
settings changes. SwiftUI views live in `AppUI`; the Xcode project (generated from
`project.yml`, not checked in) only adds `main.swift`.

`make app-smoke` generates the project, builds the Debug app, runs
`GCAdapterBridge --smoke-test --smoke-output results/smoke.json` (fake transport for 3 s,
keyboard mode with a recording poster, no real key events) and then checks that
`ok` is true, that `LSUIElement` is set (no Dock icon) and that the binary is signed with the
hardened runtime. `make app-run` builds and opens the real app. Local builds are signed ad
hoc, so macOS treats each rebuild as a new app for Accessibility: re-allow it after
rebuilding if keyboard mode stops.

Hands-on check (2026-12-02, port 1, no gray cable): live input in the menu; adapter
unplug/replug recovered (detached → attached in 8 s, no restart); keyboard mode from the app
typed into TextEdit and turned itself on once Accessibility was allowed; sleep/wake released
keys before sleep and restored keyboard mode on wake; launch at login brought the app back
after a restart with the adapter attached and keyboard mode on.

## Coverage targets

Enforced by `scripts/coverage.sh`:

- `GCAdapterCore`: **≥ 95%** line coverage.
- `GCOutputs` mapping logic: **≥ 90%**.
- Transport (`GCAdapterHID`) and app: reported only; covered by hardware and smoke checks.

## Hardware check (`gcab check`)

An interactive, scripted test of 15 steps: A, B, X, Y, Start, Z, D-Up, D-Down, D-Left,
D-Right, R (full click), L (full click), main stick circle, C-stick circle, rumble. It waits
for Enter before step 1 (`--no-wait` to skip) and lets the controller settle between steps.
`--skip-rumble` marks the rumble step as skipped instead of asking. Example output:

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
- It writes a JSON summary that decides whether the phase passes.
- It checks that **only** the expected input changed (catches wrong bitmasks).

## Latency budget (`gcab bench`)

- Measures the time from a report arriving to the output sink being called, over 10 s.
- Budget: **p99 < 1 ms** for processing. The adapter's own interval is about 8 ms at its
  default 125 Hz.
- Also reports the actual report rate, to confirm the adapter streams at the expected
  interval.

## Release (`make release`, Phase 7)

Run `make release` from Terminal.app: macOS must be able to ask before codesign uses the
signing key (from a background process it fails with `errSecInternalComponent`).
`make release-dry-run` needs no credentials and uses its own folders, so it is safe to
run while a real release waits on Apple.

v0.1.0 (3 December 2026), `results/release-checks.txt`:

```
[pass] codesign --verify --deep --strict     valid on disk, satisfies its Designated Requirement
[pass] spctl --assess (app)                  accepted, source=Notarized Developer ID
[pass] entitlements and hardened runtime     com.apple.security.device.usb; flags=0x10000(runtime)
[pass] spctl --assess DMG                    accepted, source=Notarized Developer ID
```

- The account's first notarization took about 16 hours; the DMG, right after, took minutes.
- The DMG was signed by hand from Terminal.app after the unattended run hit
  `errSecInternalComponent` at that step. The script now says what to do when that happens.
