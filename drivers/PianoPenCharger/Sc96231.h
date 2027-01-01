// SPDX-License-Identifier: BSD-2-Clause-Patent
// Hardware facts for the Xiaomi Pad 8 Pro (piano, SM8750) magnetic stylus
// wireless charger (SouthChip SC96231) extracted directly from stock HyperOS
// OS4.0.5.0.XPYCNXM dtbo.img (/fragment@49/__overlay__/sc96231@38) and
// SM8750 base DTB (/soc@0/geniqup@8c0000/i2c@894000 -> qup2_se5).
//
// Important: SC96231 internal firmware I2C register offsets are proprietary
// and remain unverified until dumped from a live piano unit; level 1 performs
// only a read-only I2C ACK probe and reads the verified TLMM Hall GPIOs.
#ifndef PIANO_PEN_CHARGER_SC96231_H
#define PIANO_PEN_CHARGER_SC96231_H
#include <stdint.h>

namespace pianopencharger {

// QUPv3 SE13 I2C (i2c@894000, function qup2_se5) on TLMM (0x0f100000).
constexpr uint64_t kTlmmBase = 0x0f100000ULL;
constexpr uint8_t kSc96231Addr = 0x38u;
constexpr uint32_t kProjectVendor = 5u;
constexpr uint32_t kFwVersionIndex = 1u;

constexpr unsigned kGpioI2cSda = 20u;          // qup-i2c13-data-clk-state
constexpr unsigned kGpioI2cScl = 21u;          // qup-i2c13-data-clk-state
constexpr unsigned kGpioRxInt = 78u;           // rx-int (input, pull-up)
constexpr unsigned kGpioReverseTxOn = 14u;     // reverse-txon-gpio (active-low: reverse-txon-low)
constexpr unsigned kGpioReverseBoost = 120u;   // reverse-boost-gpio (output, default low)
constexpr unsigned kGpioLpNen = 99u;           // lp-nen-gpio (output, default high)

// Stylus magnetic dock Hall sensors (all input-enable, bias-pull-up in DTBO).
constexpr unsigned kGpioHall3Int = 200u;       // hall3-int
constexpr unsigned kGpioHall3SInt = 201u;      // hall3-s-int
constexpr unsigned kGpioHall4Int = 196u;       // hall4-int
constexpr unsigned kGpioHall4SInt = 197u;      // hall4-s-int
constexpr unsigned kGpioHallPpeInt = 55u;      // hall-ppe-int
constexpr unsigned kGpioHallPpeSInt = 59u;     // hall-ppe-s-int

// Cover Hall pins referenced on the same DTBO node (read-only telemetry).
constexpr unsigned kGpioKeyboardFront = 80u;   // keyboard-front-gpio
constexpr unsigned kGpioKeyboardBack = 11u;    // keyboard-back-gpio

constexpr bool kReverseTxOnActiveLow = true;

// Bitmask positions published in PenCharger.HallMask for live diagnostics.
constexpr uint32_t kHallBit3 = 1u << 0;
constexpr uint32_t kHallBit3S = 1u << 1;
constexpr uint32_t kHallBit4 = 1u << 2;
constexpr uint32_t kHallBit4S = 1u << 3;
constexpr uint32_t kHallBitPpe = 1u << 4;
constexpr uint32_t kHallBitPpeS = 1u << 5;
constexpr uint32_t kHallBitRxInt = 1u << 6;

struct HallSnapshot {
  bool hall3 = false;
  bool hall3S = false;
  bool hall4 = false;
  bool hall4S = false;
  bool hallPpe = false;
  bool hallPpeS = false;
  bool rxInt = false;

  // Dual-pole dock presence: primary stylus magnets span hall3 and hall4.
  constexpr bool hall3Active() const { return hall3 || hall3S; }
  constexpr bool hall4Active() const { return hall4 || hall4S; }
  constexpr bool ppeActive() const { return hallPpe || hallPpeS; }

  constexpr bool alignedAttach() const { return hall3Active() && hall4Active(); }
  constexpr bool partialOrMislocated() const
  {
    const bool h3 = hall3Active();
    const bool h4 = hall4Active();
    // Single-end magnet detection or PPE-only trigger indicates an offset/mislocated pen.
    return (h3 != h4) || (!h3 && !h4 && ppeActive());
  }
  constexpr bool anyActive() const { return hall3Active() || hall4Active() || ppeActive(); }

  constexpr uint32_t mask() const
  {
    return (hall3 ? kHallBit3 : 0u) |
           (hall3S ? kHallBit3S : 0u) |
           (hall4 ? kHallBit4 : 0u) |
           (hall4S ? kHallBit4S : 0u) |
           (hallPpe ? kHallBitPpe : 0u) |
           (hallPpeS ? kHallBitPpeS : 0u) |
           (rxInt ? kHallBitRxInt : 0u);
  }
};

// Optional I2C telemetry reported by an SC96231 firmware reader when available.
// A zero penSoc means the wireless charger did not report SOC (HUD falls back to Bluetooth).
struct ChargerTelemetry {
  bool valid = false;
  bool charging = false;
  bool full = false;
  bool fault = false;
  uint8_t penSoc = 0;       // 0 = unknown, 1..100 = percentage
  uint16_t vrectMv = 0;
  uint16_t ioutMa = 0;
};

}  // namespace pianopencharger
#endif
