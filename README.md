# gc-adapter-bridge

> **🚧 Work in progress.** Nothing here is ready to install yet. This repo tracks the plan and will hold the code as it's built.

A macOS menu-bar app that makes GameCube controllers work in **every game on your Mac**, using Nintendo's USB GameCube Controller Adapter.

## The problem

macOS detects the Nintendo GameCube Controller Adapter (WUP-028, USB `057e:0337`), but no game or app sees the controllers plugged into it:

- The adapter isn't a standard gamepad. Its HID descriptor uses the *Game Controls* usage page, not *Generic Desktop*, so macOS and most game libraries ignore it.
- It sends no controller data until the host sends a start command (`0x13`).
- Older solutions (kernel extensions, GCAdapterDriver) are unmaintained or don't work on current macOS and Apple Silicon.

Emulators like Dolphin can read the adapter directly, but other games can't.

## How it will work

```
GameCube controllers -> USB adapter -> gc-adapter-bridge -> virtual HID gamepads -> any Mac game
```

1. **Read the adapter** from user space through IOKit HID: send the `0x13` start command, then read the 37-byte input reports covering all 4 ports.
2. **Parse each port:** buttons, both sticks, analog triggers, connection state (wired or WaveBird).
3. **Publish one virtual gamepad per connected controller** using Apple's CoreHID virtual device API (`com.apple.developer.hid.virtual.device`), so macOS and games see ordinary controllers.
4. **Send rumble back** from games to the adapter (rumble needs the adapter's second, gray USB plug).

No kernel extension, no DriverKit extension and no turning off System Integrity Protection: just a signed app.

## Roadmap

- [ ] Read the adapter: start command, parse reports for all 4 ports, debug view of live inputs
- [ ] Stick and trigger calibration (center the sticks where they rest when plugged in)
- [ ] Plugging and unplugging, for both the adapter and individual controllers
- [ ] Virtual HID gamepads via CoreHID (waiting on Apple's approval of the permission)
- [ ] Check compatibility across SDL-based games and emulators, Apple's Game Controller framework and Steam
- [ ] Rumble
- [ ] Menu-bar UI: per-port status, settings, launch at login
- [ ] Signed and notarized Developer ID release

## Requirements (planned)

- macOS on Apple Silicon or Intel (minimum version TBD)
- Nintendo GameCube Controller Adapter for Wii U/Switch, or a compatible clone that reports USB `057e:0337`

## Status

The project is in early development. The permission to create virtual gamepads (`com.apple.developer.hid.virtual.device`) has been requested from Apple. Work on reading the adapter is happening in the meantime.

## Related work

- [SDL](https://github.com/libsdl-org/SDL): its HIDAPI GameCube driver documents the adapter's protocol
- [Dolphin](https://dolphin-emu.org): reads the adapter directly inside the emulator
- [OpenJoystickDriver](https://github.com/xsyetopz/OpenJoystickDriver): a user-space gamepad driver for macOS
