// SPDX-License-Identifier: BSD-2-Clause-Patent
// Hardware facts and I2C wire protocol for the Xiaomi Pad 8 Pro (piano, SM8750)
// magnetic stylus wireless charger (SouthChip SC96231), extracted directly from
// stock HyperOS OS4.0.5.0.XPYCNXM dtbo.img (/fragment@49/__overlay__/sc96231@38,
// /fragment@45/__overlay__/mca_strategy_wireless_revchg_class) and unstripped
// stock kernel modules sc96231_tx.ko & mca_wireless_revchg.ko.
//
// Wire protocol (verified in sc96231_read_block / sc96231_write_block):
//   - 7-bit I2C address: 0x38 on qupv3_se13_i2c (gpio20 SDA / gpio21 SCL)
//   - regmap_config: 16-bit big-endian register address, 8-bit values
//   - Internal 0x2000xxxx SRAM addresses are masked with & 0xFFFC (low 16 bits,
//     4-byte aligned) and transfers are rounded up to 4-byte multiples.
//   - Unaligned writes perform a 4-byte-aligned read-modify-write.
#ifndef PIANO_PEN_CHARGER_SC96231_H
#define PIANO_PEN_CHARGER_SC96231_H
#include "BitI2c.h"
#include <stddef.h>
#include <stdint.h>

namespace pianopencharger {

// QUPv3 SE13 I2C (i2c@894000, function qup2_se5) on TLMM (0x0f100000).
constexpr uint64_t kTlmmBase = 0x0f100000ULL;
constexpr uint8_t kSc96231Addr = 0x38u;
constexpr uint32_t kProjectVendor = 5u;
constexpr uint32_t kFwVersionIndex = 1u;
constexpr uint32_t kRevBoostSrc = 1u;          // external boost (gpio14 + gpio120)
constexpr uint32_t kRevBoostVoltageMv = 6500u;

constexpr unsigned kGpioI2cSda = 20u;          // qup-i2c13-data-clk-state
constexpr unsigned kGpioI2cScl = 21u;          // qup-i2c13-data-clk-state
constexpr unsigned kGpioRxInt = 78u;           // rx-int (input, pull-up, active-low IRQ)
constexpr unsigned kGpioReverseTxOn = 14u;     // reverse-txon-gpio (idle LOW, HIGH = TX enabled)
constexpr unsigned kGpioReverseBoost = 120u;   // reverse-boost-gpio (idle LOW, HIGH = boost on)
constexpr unsigned kGpioLpNen = 99u;           // lp-nen-gpio (default pull-up HIGH)

// Stylus magnetic dock Hall sensors (all input-enable, bias-pull-up, active-LOW).
constexpr unsigned kGpioHall3Int = 200u;       // hall3-int (primary dock detect)
constexpr unsigned kGpioHall3SInt = 201u;      // hall3-s-int (PPE mislocation)
constexpr unsigned kGpioHall4Int = 196u;       // hall4-int (primary dock detect)
constexpr unsigned kGpioHall4SInt = 197u;      // hall4-s-int (PPE mislocation, masked by keyboard)
constexpr unsigned kGpioHallPpeInt = 55u;      // hall-ppe-int (PPE mislocation)
constexpr unsigned kGpioHallPpeSInt = 59u;     // hall-ppe-s-int (PPE mislocation)

// Keyboard cover Hall sensors referenced on sc96231@38 (active-LOW, read-only).
// Used by stock sc96231_ppe_hall_interrupt_work to mask hall4-s when a magnetic
// keyboard folio is attached.
constexpr unsigned kGpioKeyboardFront = 80u;   // keyboard-front-gpio
constexpr unsigned kGpioKeyboardBack = 11u;    // keyboard-back-gpio

// Verified SC96231 SRAM register offsets (low 16 bits of 0x2000xxxx).
constexpr uint16_t kRegTxCmd = 0x0100u;        // 4 B W: TX command word
constexpr uint16_t kRegTxInt = 0x0108u;        // 4 B R: TX interrupt status mask
constexpr uint16_t kRegTxClrInt = 0x010cu;     // 4 B W: TX interrupt clear (write-1-to-clear)
constexpr uint16_t kRegTxVout = 0x0160u;       // 2 B R: TX output voltage (mV, LE16)
constexpr uint16_t kRegTxIout = 0x0164u;       // 2 B R: TX output current (mA, LE16)
constexpr uint16_t kRegTxTdie = 0x0178u;       // 2 B R: TX die temperature (LE16)
constexpr uint16_t kRegTxSs = 0x01a0u;         // 1 B R: TX signal strength (0..255; <=99 = place err)
constexpr uint16_t kRegI2cCheck = 0x01cfu;     // 1 B R/W: I2C health check scratch byte (0x55)
constexpr uint16_t kRegPenSoc = 0x01d0u;       // 1 B R: bit7=Full, bits6:0=SOC (0..100, >=101 invalid)
constexpr uint16_t kRegPenMacLo = 0x01deu;     // 2 B R: Pen BLE MAC bytes [0..1]
constexpr uint16_t kRegPenMacHi = 0x01e0u;     // 4 B R: Pen BLE MAC bytes [2..5]

// Verified TX command words written to kRegTxCmd (0x0100).
constexpr uint32_t kCmdEnterTx = 0x00080000u;
constexpr uint32_t kCmdExitTx = 0x00040000u;
constexpr uint8_t kI2cCheckPattern = 0x55u;

// Verified SC96231 TX interrupt status bits (tx_irq_map in sc96231_tx.ko).
constexpr uint32_t kIrqTxDetRx = 0x00004000u;      // flag 12: RX detected -> check tx_ss (> 99)
constexpr uint32_t kIrqEpt = 0x00008000u;          // flag  4: End Power Transfer
constexpr uint32_t kIrqGetRx = 0x00010000u;        // flag  2: RX active (charging state = 4)
constexpr uint32_t kIrqFod = 0x00020000u;          // flag  9: Foreign Object Detection (disable TX)
constexpr uint32_t kIrqGetTx = 0x00040000u;        // flag  6: External TX conflict (disable TX)
constexpr uint32_t kIrqCepTimeout = 0x00080000u;   // flag  3: CEP / ping timeout
constexpr uint32_t kIrqPing = 0x00200000u;         // flag  1: TX ping
constexpr uint32_t kIrqTxConfig = 0x01000000u;     // flag 13: TX config complete (start data loop)
constexpr uint32_t kIrqTxBleConnect = 0x02000000u; // flag 15: Pen ready for BLE connect (read MAC/SOC)
constexpr uint32_t kIrqTxChsUpdate = 0x08000000u;  // flag 14: Pen charge-status/SOC updated

// Stock thresholds from mca_wireless_revchg.ko.
constexpr uint8_t kTxSsMinValid = 100u;            // <= 99 triggers "pen place err: ss"
constexpr uint32_t kFullSocCutoffTicks = 18u;      // 18 consecutive ticks at 100% disables TX
constexpr uint32_t kPenDataPollMs = 2500u;         // mca_wireless_rev_pen_data_handle_work cadence

// Place-error codes matching POWER_SUPPLY_PEN_PLACE_ERR.
enum class PlaceError : uint8_t {
  None = 0,
  SignalStrength = 1,   // tx_ss <= 99 after RTX_INT_TX_DET_RX
  Hall = 2,             // PPE Hall sensor triggered or TX SS timeout
};

// Bitmask positions published in PenCharger.HallMask for live diagnostics.
constexpr uint32_t kHallBit3 = 1u << 0;
constexpr uint32_t kHallBit3S = 1u << 1;
constexpr uint32_t kHallBit4 = 1u << 2;
constexpr uint32_t kHallBit4S = 1u << 3;
constexpr uint32_t kHallBitPpe = 1u << 4;
constexpr uint32_t kHallBitPpeS = 1u << 5;
constexpr uint32_t kHallBitRxInt = 1u << 6;
constexpr uint32_t kHallBitKbFront = 1u << 7;
constexpr uint32_t kHallBitKbBack = 1u << 8;

struct HallSnapshot {
  // All fields are logical-active booleans (true = magnet detected / IRQ asserted).
  bool hall3 = false;
  bool hall3S = false;
  bool hall4 = false;
  bool hall4S = false;
  bool hallPpe = false;
  bool hallPpeS = false;
  bool rxInt = false;
  bool keyboardFront = false;
  bool keyboardBack = false;

  // Stock sc96231_hall_interrupt_work: pen is docked when hall3 OR hall4 is active (LOW).
  constexpr bool dockDetected() const { return hall3 || hall4; }

  // Stock sc96231_ppe_hall_interrupt_work:
  //   no error iff hall_ppe_s==1 && hall_ppe_n==1 && hall3_s==1 &&
  //                (hall4_s==1 || kb_front==0 || kb_back==0)
  // Translated to logical-active booleans (active == pin LOW):
  constexpr bool keyboardAttached() const { return keyboardFront || keyboardBack; }
  constexpr bool ppeError() const
  {
    return hallPpeS || hallPpe || hall3S || (hall4S && !keyboardAttached());
  }

  constexpr bool alignedAttach() const { return dockDetected() && !ppeError(); }
  constexpr bool anyActive() const { return dockDetected() || ppeError(); }

  constexpr uint32_t mask() const
  {
    return (hall3 ? kHallBit3 : 0u) |
           (hall3S ? kHallBit3S : 0u) |
           (hall4 ? kHallBit4 : 0u) |
           (hall4S ? kHallBit4S : 0u) |
           (hallPpe ? kHallBitPpe : 0u) |
           (hallPpeS ? kHallBitPpeS : 0u) |
           (rxInt ? kHallBitRxInt : 0u) |
           (keyboardFront ? kHallBitKbFront : 0u) |
           (keyboardBack ? kHallBitKbBack : 0u);
  }
};

struct PenMac {
  uint8_t bytes[6] = {};
  bool valid = false;

  bool operator==(const PenMac &o) const
  {
    if (valid != o.valid) return false;
    for (unsigned i = 0; i < 6; ++i)
      if (bytes[i] != o.bytes[i]) return false;
    return true;
  }
  bool operator!=(const PenMac &o) const { return !(*this == o); }
};

inline void formatPenMac(const PenMac &mac, char out[18])
{
  static constexpr char kHex[] = "0123456789ABCDEF";
  if (!mac.valid) {
    out[0] = '\0';
    return;
  }
  for (unsigned i = 0; i < 6; ++i) {
    out[i * 3 + 0] = kHex[(mac.bytes[i] >> 4) & 0xfu];
    out[i * 3 + 1] = kHex[mac.bytes[i] & 0xfu];
    out[i * 3 + 2] = (i < 5) ? ':' : '\0';
  }
}

struct ChargerTelemetry {
  bool valid = false;
  bool socValid = false;
  bool full = false;
  uint8_t penSoc = 0;     // 0..100 when socValid
  uint16_t voutMv = 0;
  uint16_t ioutMa = 0;
  uint16_t tdie = 0;
  uint8_t txSs = 0;
  PenMac mac{};
};

// -----------------------------------------------------------------------------
// Verified SC96231 4-byte-aligned 16-bit-BE I2C wire helpers (max 16 B slice).
// -----------------------------------------------------------------------------
namespace sc96231 {

constexpr size_t kMaxAlignedBytes = 20u;

inline uint16_t le16(const uint8_t *p) { return uint16_t(p[0] | (uint16_t(p[1]) << 8)); }
inline uint32_t le32(const uint8_t *p)
{
  return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}
inline void putLe32(uint8_t *p, uint32_t v)
{
  p[0] = uint8_t(v & 0xffu);
  p[1] = uint8_t((v >> 8) & 0xffu);
  p[2] = uint8_t((v >> 16) & 0xffu);
  p[3] = uint8_t((v >> 24) & 0xffu);
}

inline I2c readBlock(BitI2c &i2c, uint16_t reg, uint8_t *out, uint8_t len)
{
  if (!out || len == 0 || len > 16u) return I2c::badParam;
  const uint16_t alignedAddr = uint16_t(reg & 0xfffcu);
  const size_t offset = size_t(reg & 3u);
  const size_t rawLen = (offset + size_t(len) + 3u) & ~size_t(3u);
  if (rawLen == 0 || rawLen > kMaxAlignedBytes || offset + size_t(len) > rawLen) return I2c::badParam;

  uint8_t addrBuf[2] = {uint8_t(alignedAddr >> 8), uint8_t(alignedAddr & 0xffu)};
  uint8_t tmp[kMaxAlignedBytes] = {};
  const I2c rc = i2c.writeRead(kSc96231Addr, addrBuf, 2, tmp, unsigned(rawLen));
  if (rc != I2c::ok) return rc;
  for (uint8_t i = 0; i < len; ++i) out[i] = tmp[offset + i];
  return I2c::ok;
}

inline I2c writeBlock(BitI2c &i2c, uint16_t reg, const uint8_t *in, uint8_t len)
{
  if (!in || len == 0 || len > 16u) return I2c::badParam;
  const uint16_t alignedAddr = uint16_t(reg & 0xfffcu);
  const size_t offset = size_t(reg & 3u);
  const size_t rawLen = (offset + size_t(len) + 3u) & ~size_t(3u);
  if (rawLen == 0 || rawLen > kMaxAlignedBytes || offset + size_t(len) > rawLen) return I2c::badParam;

  uint8_t frame[2 + kMaxAlignedBytes] = {};
  frame[0] = uint8_t(alignedAddr >> 8);
  frame[1] = uint8_t(alignedAddr & 0xffu);

  if (offset != 0 || rawLen != size_t(len)) {
    const I2c rrc = i2c.writeRead(kSc96231Addr, frame, 2, frame + 2, unsigned(rawLen));
    if (rrc != I2c::ok) return rrc;
  }
  for (uint8_t i = 0; i < len; ++i) frame[2 + offset + i] = in[i];
  return i2c.write(kSc96231Addr, frame, unsigned(size_t(2u) + rawLen));
}

inline bool checkI2c(BitI2c &i2c, void (*delayUs)(void *, unsigned) = nullptr, void *ctx = nullptr)
{
  const uint8_t pat = kI2cCheckPattern;
  if (writeBlock(i2c, kRegI2cCheck, &pat, 1) != I2c::ok) return false;
  if (delayUs) delayUs(ctx, 1000u);
  uint8_t got = 0;
  if (readBlock(i2c, kRegI2cCheck, &got, 1) != I2c::ok) return false;
  return got == kI2cCheckPattern;
}

inline bool setTxEnable(BitI2c &i2c, bool enable)
{
  uint8_t cmd[4] = {};
  putLe32(cmd, enable ? kCmdEnterTx : kCmdExitTx);
  return writeBlock(i2c, kRegTxCmd, cmd, 4) == I2c::ok;
}

inline bool readAndClearIrq(BitI2c &i2c, uint32_t &statusOut)
{
  statusOut = 0;
  uint8_t buf[4] = {};
  if (readBlock(i2c, kRegTxInt, buf, 4) != I2c::ok) return false;
  statusOut = le32(buf);
  if (statusOut != 0) {
    // Write back the read interrupt mask to clear latched TX IRQs; propagate clear failure
    // while keeping statusOut populated so callers never miss FOD/fault bits.
    return writeBlock(i2c, kRegTxClrInt, buf, 4) == I2c::ok;
  }
  return true;
}

inline bool readTxVout(BitI2c &i2c, uint16_t &mvOut)
{
  uint8_t buf[2] = {};
  if (readBlock(i2c, kRegTxVout, buf, 2) != I2c::ok) return false;
  mvOut = le16(buf);
  return true;
}

inline bool readTxIout(BitI2c &i2c, uint16_t &maOut)
{
  uint8_t buf[2] = {};
  if (readBlock(i2c, kRegTxIout, buf, 2) != I2c::ok) return false;
  maOut = le16(buf);
  return true;
}

inline bool readTxTdie(BitI2c &i2c, uint16_t &tdieOut)
{
  uint8_t buf[2] = {};
  if (readBlock(i2c, kRegTxTdie, buf, 2) != I2c::ok) return false;
  tdieOut = le16(buf);
  return true;
}

inline bool readTxSs(BitI2c &i2c, uint8_t &ssOut)
{
  return readBlock(i2c, kRegTxSs, &ssOut, 1) == I2c::ok;
}

// Decode 0x200001d0 exactly as sc96231_tx_get_pen_soc does:
//   - raw == 0 before any RTX_INT_TX_CHS_UPDATE -> not yet updated (returns false)
//   - soc = raw & 0x7f (valid 0..100; >= 101 invalid)
//   - full = (raw >> 7) & 1
inline bool decodePenSocByte(uint8_t raw, bool chsUpdated, uint8_t &socOut, bool &fullOut)
{
  if (raw == 0 && !chsUpdated) return false;
  const uint8_t soc = uint8_t(raw & 0x7fu);
  if (soc > 100u) return false;
  socOut = soc;
  fullOut = (raw & 0x80u) != 0;
  return true;
}

inline bool readPenSoc(BitI2c &i2c, bool chsUpdated, uint8_t &socOut, bool &fullOut)
{
  uint8_t raw = 0;
  if (readBlock(i2c, kRegPenSoc, &raw, 1) != I2c::ok) return false;
  return decodePenSocByte(raw, chsUpdated, socOut, fullOut);
}

// Decode 6-byte Pen BLE MAC from 0x200001de (2 B) + 0x200001e0 (4 B) as
// sc96231_tx_get_pen_ble_mac does (valid when bytes[2..5] are not all zero).
inline bool readPenMac(BitI2c &i2c, PenMac &macOut)
{
  macOut = {};
  uint8_t lo[2] = {};
  uint8_t hi[4] = {};
  if (readBlock(i2c, kRegPenMacLo, lo, 2) != I2c::ok) return false;
  if (readBlock(i2c, kRegPenMacHi, hi, 4) != I2c::ok) return false;
  if (hi[0] == 0 && hi[1] == 0 && hi[2] == 0 && hi[3] == 0) return false;
  macOut.bytes[0] = lo[0];
  macOut.bytes[1] = lo[1];
  macOut.bytes[2] = hi[0];
  macOut.bytes[3] = hi[1];
  macOut.bytes[4] = hi[2];
  macOut.bytes[5] = hi[3];
  macOut.valid = true;
  return true;
}

}  // namespace sc96231

}  // namespace pianopencharger
#endif
