# GameCube Controller Adapter protocol

Reference for the Nintendo GameCube Controller Adapter (WUP-028). Sections marked
"to verify" are settled in Phase 2 and recorded under **Verified on macOS** below.

## Device
- Vendor ID `0x057E`, Product ID `0x0337`, full-speed USB (12 Mb/s).
- Black plug: data and power. Gray plug: power only, needed for rumble.
- The HID descriptor uses the **Game Controls** usage page (0x05), not Generic Desktop,
  which is why macOS and SDL ignore it.

## Start command
- Send a single byte `0x13` as an output report. Until this is sent, the adapter sends
  no input reports.

## Input report (37 bytes)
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
| 0 | status | high nibble: `0x1` = wired, `0x2` = wireless (WaveBird), `0x0` = nothing connected. Bit `0x04` is believed to mean the gray power cable is connected (**to verify**) |
| 1 | buttons 1 | A `0x01`, B `0x02`, X `0x04`, Y `0x08`, D-Left `0x10`, D-Right `0x20`, D-Down `0x40`, D-Up `0x80` |
| 2 | buttons 2 | Start `0x01`, Z `0x02`, R digital `0x04`, L digital `0x08` |
| 3 | main stick X | 0–255, center about 128 |
| 4 | main stick Y | 0–255, up = higher |
| 5 | C-stick X | 0–255 |
| 6 | C-stick Y | 0–255 |
| 7 | L analog | 0–255 |
| 8 | R analog | 0–255 |

## Rumble output report (5 bytes)
```
0x11, p1, p2, p3, p4      // each 0x00 = off, 0x01 = on
```

## macOS-specific unknowns (Phase 2)
1. Does `IOHIDDeviceSetReport` need report ID `0x13` with payload `[0x13]`, or report ID 0
   with payload `[0x13]`?
2. Does the input callback buffer include the leading `0x21` (37 bytes) or start at
   port 1 (36 bytes)?
3. Does reading require the **Input Monitoring** permission?
4. What does the status byte look like with and without the gray cable?

## Verified on macOS

Test machine: Mac14,9, macOS 27.2.1 (build 26B131), Swift 6.4.2. Adapter: official WUP-028
(serial string `15/07/2014`, version `0x0100`), black plug only, one wired controller.
Verified 2026-12-02 with `gcab probe`, `record` and `dump` (Phase 2).

| Question | Answer |
|---|---|
| Start command variant | **Not settled.** Both variants (report ID `0x13` and report ID 0, payload `[0x13]`) return `kIOReturnSuccess`, but the adapter was already streaming before either was sent, even right after a replug. The Logi Options+ agent (relaunched by launchd) holds an `IOHIDLibUserClient` on the adapter, so either the adapter streams as soon as the host polls it, or another client started it. The transport sends report ID `0x13` on every attach; it is harmless when already streaming. |
| Input buffer length / first byte | **38 bytes**, callback report ID `0x21`, byte 0 = `0x21`. Bytes 1–36 are the four 9-byte port blocks exactly as documented. Byte 37 is an extra trailing byte, always `0x21` in every capture so far. `kIOHIDMaxInputReportSizeKey` = 38. The parser must accept 38 bytes and ignore the trailer. |
| Input Monitoring needed | **No.** `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` reports *denied* for the process, yet `IOHIDDeviceOpen` succeeds (non-seized) and input reports arrive. No prompt was shown. |
| Status byte, gray cable off | `0x10` for a wired controller (bit `0x04` clear), `0x00` for an empty port. **Gray cable on: not tested** (no gray cable available), so the `0x04` rumble-power bit is still unverified. |

### Other observations

- **Report rate is 62.5 Hz** (16.0 ms interval), not the ~125 Hz often quoted. Measured over
  thousands of reports with a 0.1 ms spread.
- Device properties: usage page `0x05` / usage `0x00`, max output report 6, max feature 1,
  transport USB.
- Button bits match the table above exactly. The high nibble of buttons byte 2 stayed `0`.
- L/R digital bits set only near the end of travel: L at analog ≥ ~229, R at ≥ ~236 on
  this controller.
- Sticks at rest: main (130, 115), C (121, 109), with ±1–2 jitter. Full circles reach about
  110–112 units from rest in all 8 directions; main stick range x [25, 228], y [15, 224].
- Triggers rest at about L 22 / R 31 and reach about 234 / 239.
- Hotplug: the status byte switches between `0x10` and `0x00` within one report of
  plugging and unplugging a controller; other ports are unaffected.

### Transport (Phase 4)

- `IOKitAdapterTransport` (IOHIDManager on a dispatch queue) sees the adapter attach and
  receives the first report about 8–20 ms after the start command; no re-send has been needed.
- Unplugging and replugging the adapter during `gcab run` recovers without a restart
  (detach → attach → first report 8 ms later).
- `gcab bench` (10 s, NullSink): 62.5 Hz, interval p99 16.3 ms; processing latency
  p50 101 µs, p99 217 µs, max 542 µs.
- Rumble output reports (`0x11 …`) return `kIOReturnSuccess` without the gray plug;
  whether the motor actually spins is untested (no gray cable).

### Fixtures (`Tests/Fixtures/`)

| File | What was done |
|---|---|
| `p1_wired_idle` | Controller in port 1, hands off, 3 s |
| `p1_buttons_each` | A, B, X, Y, D-Left, D-Right, D-Down, D-Up, Start, Z, R (click), L (click), one per 2 s prompt. Contains one 80 ms D-Left + D-Up overlap while rolling between D-pad directions. |
| `p1_main_stick_circle` | Main stick slow circles against the rim, clockwise then counter-clockwise |
| `p1_cstick_circle` | Same for the C-stick |
| `p1_triggers_sweep` | L slow squeeze to click and release, then R |
| `ports_hotplug` | One controller moved port 1 → 2 → 3 → 4 → 1, unplugged between each |
| `no_gray_cable_idle` | Hands off, black plug only, 3 s |

Not recorded: `gray_cable_idle` (no gray cable), `wavebird_*` (no WaveBird).
