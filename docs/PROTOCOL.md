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

Test machine: Mac14,9, macOS 27.2.1 (build 26B131), Swift 6.4.2.

| Question | Answer |
|---|---|
| Start command variant | _pending (Phase 2)_ |
| Input buffer length / first byte | _pending (Phase 2)_ |
| Input Monitoring needed | _pending (Phase 2)_ |
| Status byte, gray cable on / off | _pending (Phase 2)_ |
