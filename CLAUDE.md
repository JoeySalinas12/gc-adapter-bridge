# gc-adapter-bridge: instructions for Claude Code

## Project
macOS menu-bar app bridging the Nintendo GameCube USB adapter (057e:0337) to keyboard
and (after Apple approval) virtual HID gamepads. Plan: PLAN.md. Protocol: docs/PROTOCOL.md.
Testing strategy: docs/TESTING.md.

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

## Tooling notes
- swift-format is invoked as `swift format` (bundled with the toolchain); override with
  `make lint SWIFT_FORMAT=swift-format` if you have the standalone binary.
- `scripts/coverage.sh` handles both SwiftPM layouts (one `*PackageTests.xctest`, or one
  `.xctest` bundle per test target).

- Hardware tests and `gcab check` need the adapter attached; check `ioreg -r -c IOUSBHostDevice
  -l | grep WUP-028` first (a sleeping dock makes it vanish). In zsh `log` is a builtin, so
  call `/usr/bin/log`. Pipe-safe logs:
  `log show --last 5m --predicate 'subsystem == "GCAdapterBridge"'` (notice level).
- No gray power plug on the dev setup: run `make check CHECK_FLAGS=--skip-rumble`.
- `gcab keytest` posts real key events: the user runs it from Terminal.app (Terminal has
  Accessibility). Do not run it from Claude's own terminal, which would ask macOS to grant
  the Claude app Accessibility. Read `results/keytest.json` afterwards; `--only D-Down` reruns steps.
- Virtual gamepad code is behind `#if VIRTUAL_HID_ENTITLED`; `make build-entitled` must
  keep compiling it. Generic profile uses the pid.codes test VID/PID 0x1209:0x0001 until a
  real PID is registered.

## Commands
make build | build-entitled | test | lint | format | coverage | ci | hw-test | check | bench | app | app-smoke | app-run | release | release-dry-run
swift run gcab probe | dump | record | run | rumble | check | bench | keytest | gc-probe
