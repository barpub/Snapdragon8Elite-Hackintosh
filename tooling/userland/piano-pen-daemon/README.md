# piano-pen-daemon

Event-driven macOS companion daemon for **Xiaomi Focus Pen** (小米焦点触控笔) and **Xiaomi Smart Pen** on Xiaomi Pad 8 Pro (`piano`, SM8750).

## What It Does
- **Zero-idle-overhead IOKit watcher**: Subscribes to `PianoPenCharger` via `IONotificationPort` + `IOServiceAddInterestNotification` (`0.0%` idle CPU when detached; zero continuous BLE scanning).
- **Magnetic Auto-Pair & Auto-Connect**: Reads the 6-byte `PenMAC` (`0x200001de..01e3`) and `BleConnectSeq` published by `PianoPenCharger` when a stylus magnetically snaps onto the tablet, then triggers a rate-limited `IOBluetoothDevice` connect/pair and a bounded (12 s max) CoreBluetooth lookup.
- **Push-driven BLE Battery & Device Info**: Subscribes to standard GATT Battery Service (`0x180F` / `0x2A19`) notifications and reads Device Info (`0x180A`), writing unified state to `org.piano.pen` `UserDefaults` (`Name`, `MAC`, `SOC`, `Connected`, `Attached`, `Charging`, `Full`, `Firmware`) for `PianoPencilBanner`.
- **Live HOGP Diagnostic Capture**: Run `./piano-pen-daemon --dump-gatt` with a physical Xiaomi Focus Pen to dump all vendor GATT services/characteristics and HOGP Report Map handles needed to finalize live `PianoTouch` (`StylusHidModel.h` + `piano-touch-stylus=1`) pen input fusion.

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
