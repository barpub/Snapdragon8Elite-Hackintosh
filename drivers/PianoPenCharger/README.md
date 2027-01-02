# PianoPenCharger

Native macOS 27 IOKit driver for the **Xiaomi Pad 8 Pro (`piano`, SM8750)** magnetic stylus wireless charger and dual-Hall dock sensors (for **Xiaomi Focus Pen** / **小米焦点触控笔**).

## Hardware Facts (from stock HyperOS `OS4.0.5.0.XPYCNXM` `dtbo.img` & SM8750 DTB)

- **Wireless charger IC**: SouthChip `SC96231` (`compatible = "sc,sc96231-wireless-charger"`, 7-bit I2C address `0x38`, `project_vendor = 5`, `fw_version_index = 1`)
- **I2C Bus**: `qupv3_se13_i2c` (`i2c@894000`, `qup2_se5`, TLMM `gpio20` SDA / `gpio21` SCL), driven in open-drain software I2C (`BitI2c.h`) with exact TLMM `CTL`/`IO` save-and-restore
- **Stylus Hall sensors** (input-enable, pull-up):
  - `hall3-int` = `gpio200`, `hall3-s-int` = `gpio201`
  - `hall4-int` = `gpio196`, `hall4-s-int` = `gpio197`
  - `hall-ppe-int` = `gpio55`, `hall-ppe-s-int` = `gpio59`
- **Power / IRQ GPIOs**:
  - `rx-int` = `gpio78`
  - `reverse-txon-gpio` = `gpio14` (**active-low**, `reverse-txon-low`)
  - `reverse-boost-gpio` = `gpio120`
  - `lp-nen-gpio` = `gpio99`

## IORegistry Contract

Publishes dictionary property `PenCharger` on service `PianoPenCharger`, directly compatible with `tooling/userland/piano-pencil-banner` (`PianoPencilBanner`) and upstream `Cui-Tianfu/PencilBanner` (`--set ioServiceName PianoPenCharger`):

| Key | Type | Description |
| --- | --- | --- |
| `Attached` | `Boolean` | Both `hall3` and `hall4` active after debounce |
| `Mislocated` | `Boolean` | Single-Hall or PPE-only offset placement detected |
| `MislocatedCount` | `Number` | Monotonic counter of mislocation alerts |
| `Charging` | `Boolean` | Reverse wireless charging active |
| `Full` | `Boolean` | Stylus battery reached 100% |
| `PenSOC` | `Number` | Stylus battery `1..100` (`0` = unknown; HUD falls back to Bluetooth battery) |
| `I2cAck`, `I2cAddress`, `HallMask`, `Phase` | Diagnostics | Hardware survey & bring-up telemetry |

## Boot Arguments (default: inert)

- `piano-pen-charger=1` — Read-only survey (TLMM pins + SC96231 `0x38` I2C ACK probe + live dual-Hall attach/mislocation publishing; zero writes to output GPIOs)
- `piano-pen-charger=2 piano-pen-charger-tx=1` — Adds managed `reverse-boost` / `reverse-txon` / `lp-nen` sequencing with immediate cutoff on detach, mislocation, full, fault, or sleep
- `piano-pen-charger-poll=MS` — Polling interval (`50..1000`, default `200`)
- `piano-pen-charger-hall-active-high=1` — Invert Hall sensor polarity if needed during bring-up

## Stylus DSP & Protocol Helpers (`StylusThpDecoder.h`)

- Pure-integer, freestanding NT36532E 5192-byte THP stylus decoder (centroid, tilt, verified Xiaomi parallax LUT, jitter lock).
- Dual pen model pressure normalization (`P81c` `0x5081` `0..16383` and `M80p` `0x4D80` `0..8191`), configurable 9-knot pressure curve LUT, `ZERO_HOVER` hysteresis, optional 256-slot 54 px electrode grid periodic error compensator, and BLE HOGP Report Map repair + Report 2/5/6 parsers (protocol constants adapted from MIT-licensed `Allenwdk/XiaomiFocusPenPro-WoA` and `PianoPen Native contributors`).

## Host Tests

```bash
c++ -std=c++20 -Wall -Wextra -Werror -I drivers/PianoPenCharger \
  drivers/PianoPenCharger/tests/pen_charger_host.cpp -o /tmp/pen_charger_host && /tmp/pen_charger_host
c++ -std=c++20 -Wall -Wextra -Werror -I drivers/PianoPenCharger \
  drivers/PianoPenCharger/tests/stylus_thp_host.cpp -o /tmp/stylus_thp_host && /tmp/stylus_thp_host
```
