# Changelog

## v0.1.0-keyboard

First release: play games with a GameCube controller through the official Nintendo
adapter (WUP-028, USB 057e:0337) or a compatible one, with the controller sending
keyboard keys.

### What works
- Menu-bar app (no Dock icon) showing the adapter's status and live input for all four
  ports: sticks, triggers and buttons.
- **Keyboard mode**: each controller input presses a key, with emulator-style defaults
  (A/B/X/Y → X/Z/C/S, Z → D, Start → Return, D-pad → T/F/G/H, main stick → arrow keys,
  C-stick → I/J/K/L, L/R → Q/W). Every key can be changed in Settings → Keyboard, and you
  choose which ports send keys (port 1 by default).
- Dead-zone and stick-range settings, and per-port recalibration.
- Survives unplugging and replugging the adapter and Mac sleep/wake; keys are released
  before sleep so nothing gets stuck.
- Launch at login.

### Needs
- macOS 15 or later, Apple silicon or Intel.
- The **Accessibility** permission for keyboard mode (System Settings → Privacy &
  Security → Accessibility → GCAdapterBridge). Keyboard mode turns on by itself once it is
  allowed.

### Not yet
- **Virtual gamepad mode** (games see a real controller) is built but switched off until
  Apple approves the HID virtual device entitlement.
- Rumble works in the command-line tool but is untested with the gray power plug, and the
  app has no rumble controls yet.
- One adapter at a time.
