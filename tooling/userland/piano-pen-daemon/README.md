# piano-pen-daemon

Event-driven macOS companion daemon for **Xiaomi Focus Pen (`M80p`)**, **Xiaomi Focus Pen Pro (`P81c`)**, and **Xiaomi Smart Pen** on Xiaomi Pad 8 Pro (`piano`, SM8750).

## Factory-Verified Protocols (from stock HyperOS `OS4.0.5.0.XPYCNXM`)
- **Zero-idle-overhead IOKit watcher**: Subscribes to `PianoPenCharger` via `IONotificationPort` + `IOServiceAddInterestNotification` (`0.0%` idle CPU when detached; zero continuous BLE scanning) and macOS system sleep/wake via pure IOKit `IORegisterForSystemPower` (zero AppKit/GPU cost).
- **Magnetic Auto-Pair & Auto-Connect**: Reads the 6-byte `PenMAC` (`0x200001de..01e3`) and `BleConnectSeq` published by `PianoPenCharger` when a stylus magnetically snaps onto the tablet, triggering rate-limited `IOBluetoothDevice` connect/pair and a bounded (12 s max) CoreBluetooth lookup.
- **Xiaomi MiPP GATT Service (`0000FE10-AA6C-462A-964A-7F2ED5B3E512`)**:
  - Write Characteristic: `0000FE11-AA6C-462A-964A-7F2ED5B3E512`
  - Read/Notify Characteristic: `0000FE12-AA6C-462A-964A-7F2ED5B3E512`
  - Non-blocking 17-step 120 Hz radio init handshake (`0x61 -> 0x52 -> 0x00 -> 0x01 caps -> 0x02 health -> 0x03 fw -> 0x04/0x30/0x31/0x32 slots -> 0x33 unixSec -> 0x51 dock -> 0x5F double-tap`) plus full OEM Pro configuration (`0x5C` 5-level squeeze threshold, `0x5A` haptic level, `0x5F` double-tap, `0x63` slide, `0x59` write texture, `0x5B` IMU twist) and instant haptics (`0x5E` type 3/4 tick, `0x60` Find Pen buzz).
  - Handles wake/sleep sync (`56 01 00/01`, `61 01 01/00`), Hall dock state sync (`51 01 00/01`), async charger notifications (`55` / `D4`), disconnect/error ACKs (`58 -> D8 00`, `5D -> DD 00`), and gesture notifications (`DF`/`0x58` double-tap, `E3`/`0x61`/`0x5B` slide, `DC`/`0x6E` squeeze + 3 s long-squeeze -> distributed notification `org.piano.pen.gesture` + configurable macOS shortcuts + haptic feedback).
- **Dual Pen Model Auto-Detection**: Distinguishes **Focus Pen Pro (`P81c`, `0x0022:0x5081`, 0–16383)** and **Focus Pen (`M80p`, `0x0022:0x4D80`, 0–8191)** via PnP ID (`0x2A50`) and device name, publishing unified state (`PenModel`, `PressureMax`, `CapFlags`, `HealthFlags`, `RadioInitOK`) to `org.piano.pen` `UserDefaults`.
- **Attribution**: 120 Hz `FE10/FE11/FE12` radio init, haptic opcodes, and dual-model protocol references adapted from MIT-licensed [`Allenwdk/XiaomiFocusPenPro-WoA`](https://github.com/Allenwdk/XiaomiFocusPenPro-WoA) (`Copyright (c) 2026 uke-woa-repository contributors`) and `PianoPen Native contributors` (MIT).

## Build & Install (on macOS)
```bash
cd tooling/userland/piano-pen-daemon
make build
make install
```

## Diagnostics & Commands
```bash
./piano-pen-daemon --status
./piano-pen-daemon --verbose
./piano-pen-daemon --dump-gatt
./piano-pen-daemon --find-pen
./piano-pen-daemon --haptic-test short
./piano-pen-daemon --apply-config
./piano-pen-daemon --repair-ble
```
