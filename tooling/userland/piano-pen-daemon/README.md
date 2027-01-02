# piano-pen-daemon

Event-driven macOS companion daemon for **Xiaomi Focus Pen (`M80p`)**, **Xiaomi Focus Pen Pro (`P81c`)**, and **Xiaomi Smart Pen** on Xiaomi Pad 8 Pro (`piano`, SM8750).

## Factory-Verified Protocols (from stock HyperOS `OS4.0.5.0.XPYCNXM`)
- **Zero-idle-overhead IOKit watcher**: Subscribes to `PianoPenCharger` via `IONotificationPort` + `IOServiceAddInterestNotification` (`0.0%` idle CPU when detached; zero continuous BLE scanning) and macOS system sleep/wake via pure IOKit `IORegisterForSystemPower` (zero AppKit/GPU cost).
- **Magnetic Auto-Pair & Auto-Connect**: Reads the 6-byte `PenMAC` (`0x200001de..01e3`) and `BleConnectSeq` published by `PianoPenCharger` when a stylus magnetically snaps onto the tablet, triggering rate-limited `IOBluetoothDevice` connect/pair and a bounded (12 s max) CoreBluetooth lookup.
- **Xiaomi MiPP GATT Service (`0000FE10-AA6C-462A-964A-7F2ED5B3E512`)**:
  - Write Characteristic: `0000FE11-AA6C-462A-964A-7F2ED5B3E512`
  - Read/Notify Characteristic: `0000FE12-AA6C-462A-964A-7F2ED5B3E512`
  - Handles wake/sleep sync (`56 01 00/01`, `61 01 01/00`), Hall dock state sync (`51 01 00/01`), pen feature & charger state queries (`01 00`, `54 00`), async charger notifications (`55` / `D4`), disconnect/error ACKs (`58 -> D8 00`, `5D -> DD 00`), and gesture notifications (`DF` double-tap, `E3` slide, `DC` pinch -> distributed notification `org.piano.pen.gesture`).
- **Standard BLE Battery (`0x180F` / `0x2A19`) + Device Info (`0x180A` / `0x2A28` FW Rev, `0x2A50` PnP ID)**: Writes unified state to `org.piano.pen` `UserDefaults` for `PianoPencilBanner`.

## Build & Install (on macOS)
```bash
cd tooling/userland/piano-pen-daemon
make build
make install
```

## Diagnostics
```bash
./piano-pen-daemon --status
./piano-pen-daemon --verbose
./piano-pen-daemon --dump-gatt
```
