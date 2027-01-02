// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pure integer, kernel-safe (no FP/NEON, no STL) NT36532E THP stylus decoder
// and BLE HOGP protocol helpers for Xiaomi Pad 8 Pro (piano, BOE/CSOT 40x60 TDDI)
// + Xiaomi Focus Pen Pro (P81c, 0x0022:0x5081) / Focus Pen (M80p, 0x0022:0x4D80).
//
// Hardware constants verified against stock OS4.0.5.0.XPYCNXM
// odm_a/etc/piano_nova_boe_thp_config.ini and nt36532_touch.ko:
//   - Touch grid: 40 rows x 60 cols -> 2136 x 3200 portrait panel pixels
//   - Stylus THP channels: col1=12 x row1=40, col2=60 x row2=8 (5192-byte frame)
//   - TX frequencies: tx1={28571,23529,40000,20000}, tx2={17391,14285,11428,8695} Hz
//   - Thresholds: up=200, hover=1500, ring=200, tilt_factor=1500
//   - Parallax LUT: angle={0,1500,3000,4500,6000,7000} (0.01 deg),
//                   coor_diff={0,28,51,67,81,87} px
//   - Wire HID Pen report: 10 bytes matching drivers/PianoTouch/StylusHidModel.h
//
// Dual pen model pressure ranges, P81c Report Map repair sequence, BLE Report 2/5/6
// field layouts, ZERO_HOVER hysteresis, 9-knot pressure tuning LUT, and 256-slot
// 54 px electrode grid compensation model adapted from MIT-licensed:
//   - Allenwdk/XiaomiFocusPenPro-WoA (Copyright (c) 2026 uke-woa-repository contributors)
//   - PianoPen Native contributors (Copyright (c) 2026 PianoPen Native contributors)
#ifndef PIANO_PEN_STYLUS_THP_DECODER_H
#define PIANO_PEN_STYLUS_THP_DECODER_H

#include <stddef.h>
#include <stdint.h>

namespace pianopencharger::stylus {

// Panel and NT36532E THP stylus geometry (OS4.0.5.0.XPYCNXM verified).
constexpr uint32_t kPanelW = 2136;
constexpr uint32_t kPanelH = 3200;
constexpr uint32_t kTouchRows = 40;
constexpr uint32_t kTouchCols = 60;
constexpr uint32_t kStylusCol1 = 12;
constexpr uint32_t kStylusRow1 = 40;
constexpr uint32_t kStylusCol2 = 60;
constexpr uint32_t kStylusRow2 = 8;

constexpr uint32_t kThpNormalBytes = 4896;
constexpr uint32_t kThpStylusBytes = 5192;
constexpr uint32_t kThpStylusTrailerOffset = 4896;  // 296-byte stylus trailer in 5192-byte packet
constexpr uint32_t kThpStylusTrailerBytes = kThpStylusBytes - kThpStylusTrailerOffset;

// Verified Xiaomi MiPP / NT36532E uplink/downlink stylus TX frequency table (Hz).
constexpr uint32_t kStylusFreqTx1[4] = {28571u, 23529u, 40000u, 20000u};
constexpr uint32_t kStylusFreqTx2[4] = {17391u, 14285u, 11428u, 8695u};

// Verified thresholds & jitter locks from piano_nova_boe_thp_config.ini.
constexpr int32_t kStylusUpThreshold = 200;
constexpr int32_t kStylusHoverThreshold = 1500;
constexpr int32_t kStylusRingThreshold = 200;
constexpr int32_t kStylusTiltFactor = 1500;
constexpr int32_t kFirstJitterLockPx = 3;
constexpr int32_t kStableJitterLockPx = 2;
constexpr int32_t kMoveJitterLockPx = 1;

// Tilt parallax lookup table (0.01 deg -> panel pixels of tip/ring compensation).
constexpr size_t kParallaxTableLen = 6;
constexpr int32_t kParallaxAngleCentiDeg[kParallaxTableLen] = {0, 1500, 3000, 4500, 6000, 7000};
constexpr int32_t kParallaxCoorDiffPx[kParallaxTableLen] = {0, 28, 51, 67, 81, 87};

// HID Pen flags & report layout (wire-identical to drivers/PianoTouch/StylusHidModel.h).
constexpr uint8_t kFlagTip = 1u << 0;
constexpr uint8_t kFlagBarrel = 1u << 1;
constexpr uint8_t kFlagEraser = 1u << 2;
constexpr uint8_t kFlagInvert = 1u << 3;
constexpr uint8_t kFlagInRange = 1u << 4;
constexpr uint8_t kPenReportId = 1u;
constexpr size_t kPenReportBytes = 10u;
constexpr uint16_t kPressureMax = 4095u;
constexpr int8_t kTiltMaxDeg = 90;

// Verified Xiaomi Focus Pen dual-model BLE HID constants (MIT: XiaomiFocusPenPro-WoA).
enum class PenModel : uint8_t {
  Unknown = 0,
  P81c = 1,  // Xiaomi Focus Pen Pro (VID 0x0022 / PID 0x5081, raw 0..16383, IMU Report 6)
  M80p = 2,  // Xiaomi Focus Pen     (VID 0x0022 / PID 0x4D80, raw 0..8191, no Report 6)
};

constexpr uint16_t kPenVidXiaomi = 0x0022u;
constexpr uint16_t kPenPidP81c = 0x5081u;
constexpr uint16_t kPenPidM80p = 0x4D80u;
constexpr uint16_t kHidPressureMax14 = 16383u;
constexpr uint16_t kP81cRawPressureMax = 16383u;
constexpr uint16_t kM80pRawPressureMax = 8191u;
constexpr uint16_t kZeroHoverHysteresis = 6u;

// Verified Xiaomi Pad 8 Pro electrode grid period (Q8 fixed-point pixels: 54.30 / 54.03 px).
constexpr uint32_t kDefaultGridPeriodXQ8 = 13901u;  // round(54.30 * 256)
constexpr uint32_t kDefaultGridPeriodYQ8 = 13832u;  // round(54.03 * 256)

// BLE HOGP report IDs and body lengths (after report ID byte).
constexpr uint8_t kBleReportIdBody = 2u;
constexpr uint8_t kBleReportIdPressure = 5u;
constexpr uint8_t kBleReportIdMotion = 6u;
constexpr size_t kBleMinReportMapLen = 137u;

struct StylusTuningConfig {
  bool enabled = false;  // Default false so callers without explicit tuning keep exact linear path.
  bool zeroHover = true;
  uint16_t pressMinRaw = 164u;     // Pad 8 Pro Focus Pen Pro baseline start threshold (14-bit scale)
  uint16_t pressMaxRaw = 12943u;   // Pad 8 Pro Focus Pen Pro baseline full-scale threshold
  uint8_t smoothPct = 20u;         // 0..95 integer IIR pressure smoothing percent
  uint8_t jitterLevel = 0u;        // 0..10 coordinate stabilizer strength
  uint16_t curve[9] = {0u, 2048u, 4096u, 6144u, 8192u, 10240u, 12288u, 14336u, 16383u};
};

struct GridCompTable {
  bool enabled = false;
  uint32_t periodXQ8 = kDefaultGridPeriodXQ8;
  uint32_t periodYQ8 = kDefaultGridPeriodYQ8;
  // Signed additive correction in Q8 panel pixels across one electrode period (256 slots).
  int16_t corrXQ8[256] = {};
  int16_t corrYQ8[256] = {};
};

struct BlePressurePacket {
  uint16_t rawPressure = 0;
  uint16_t pressure14 = 0;  // Normalized 0..16383 by pen model
  uint16_t tx1Freq = 0;
  uint16_t tx2Freq = 0;
  uint32_t serial = 0;
  bool valid = false;
};

enum class PenBodyGesture : uint8_t {
  None = 0,
  Release = 1,
  Squeeze = 2,
  DoubleTap = 3,
  SwipeUp = 4,
  SwipeDown = 5,
  M80pFocus = 6,
  M80pScreenshot = 7,
  M80pWrite = 8,
};

struct StylusRawSlice {
  int16_t tipRow[kTouchRows] = {};   // 40-channel tip projection along X/row axis
  int16_t tipCol[kTouchCols] = {};   // 60-channel tip projection along Y/col axis
  int16_t ringRow[kTouchRows] = {};  // 40-channel ring projection along X/row axis
  int16_t ringCol[kTouchCols] = {};  // 60-channel ring projection along Y/col axis
  uint16_t rawPressure = 0;          // 0..4095 from stylus FSK/ASK pressure payload
  uint8_t buttons = 0;               // bit0=barrel, bit1=eraser/secondary
  uint8_t freqIdx = 0;               // 0..3 index into kStylusFreqTx1/2
  bool hasRing = false;
  bool valid = false;
};

struct StylusSample {
  bool inRange = false;
  bool tipDown = false;
  bool barrel = false;
  bool eraser = false;
  bool invert = false;
  uint16_t x = 0;           // 0..kPanelW-1
  uint16_t y = 0;           // 0..kPanelH-1
  uint16_t pressure = 0;    // 0..4095 (12-bit wire HID report scale)
  int8_t tiltX = 0;         // -90..90 deg
  int8_t tiltY = 0;         // -90..90 deg
  int32_t tipPeak = 0;
  int32_t ringPeak = 0;
  uint16_t pressure14 = 0;  // 0..16383 (full 14-bit normalized/tuned pressure)
  uint16_t twistDeg = 0;    // 0..359 deg (optional IMU twist)
};

inline int32_t clampI32(int32_t v, int32_t lo, int32_t hi)
{
  return v < lo ? lo : (v > hi ? hi : v);
}

inline int32_t absI32(int32_t v)
{
  if (v == (-2147483647 - 1)) return 2147483647;
  return v < 0 ? -v : v;
}

// Integer square root (floor(sqrt(x))), kernel-safe.
inline uint32_t isqrtU64(uint64_t x)
{
  uint64_t op = x;
  uint64_t res = 0;
  uint64_t one = 1ULL << 62;
  while (one > op) one >>= 2;
  while (one != 0) {
    if (op >= res + one) {
      op -= res + one;
      res = (res >> 1) + one;
    } else {
      res >>= 1;
    }
    one >>= 2;
  }
  return uint32_t(res);
}

// Normalize BLE raw pressure to 14-bit HID scale [0..16383] according to pen model.
// M80p reports 0..8191 (must scale x2); P81c reports 0..16383.
inline uint16_t normalizeBlePressure14(uint16_t raw, PenModel model)
{
  if (raw == 0u) return 0u;
  const uint16_t rawMax = (model == PenModel::M80p) ? kM80pRawPressureMax : kP81cRawPressureMax;
  if (raw >= rawMax) return kHidPressureMax14;
  const uint32_t scaled = (uint32_t(raw) * uint32_t(kHidPressureMax14) + uint32_t(rawMax / 2u)) / uint32_t(rawMax);
  return uint16_t(scaled > kHidPressureMax14 ? kHidPressureMax14 : scaled);
}

// Convert 12-bit panel raw pressure [0..4095] to 14-bit internal scale [0..16383].
inline uint16_t pressure12To14(uint16_t p12)
{
  if (p12 == 0u) return 0u;
  if (p12 >= kPressureMax) return kHidPressureMax14;
  const uint32_t scaled = (uint32_t(p12) * uint32_t(kHidPressureMax14) + uint32_t(kPressureMax / 2u)) / uint32_t(kPressureMax);
  return uint16_t(scaled > kHidPressureMax14 ? kHidPressureMax14 : scaled);
}

// Convert 14-bit pressure [0..16383] to 12-bit HID Pen wire scale [0..4095].
// Preserves non-zero contact (>0 never silently rounds down to 0).
inline uint16_t pressure14ToHid12(uint16_t p14)
{
  if (p14 == 0u) return 0u;
  if (p14 >= kHidPressureMax14) return kPressureMax;
  const uint32_t scaled = (uint32_t(p14) * uint32_t(kPressureMax) + uint32_t(kHidPressureMax14 / 2u)) / uint32_t(kHidPressureMax14);
  if (scaled == 0u) return 1u;
  return uint16_t(scaled > kPressureMax ? kPressureMax : scaled);
}

// Apply 9-knot piecewise-linear pressure curve + min/max raw thresholds + ZERO_HOVER hysteresis.
inline uint16_t applyPressureCurve14(uint16_t raw14, const StylusTuningConfig &cfg, bool wasTipDown)
{
  const uint16_t clampedIn = raw14 <= kHidPressureMax14 ? raw14 : kHidPressureMax14;
  if (!cfg.enabled) return clampedIn;

  const uint16_t minRaw = cfg.pressMinRaw < kHidPressureMax14 ? cfg.pressMinRaw : uint16_t(kHidPressureMax14 - 1u);
  const uint16_t maxRaw = (cfg.pressMaxRaw > minRaw)
                              ? (cfg.pressMaxRaw <= kHidPressureMax14 ? cfg.pressMaxRaw : kHidPressureMax14)
                              : uint16_t(minRaw + 1u);

  uint16_t enterThreshold = minRaw;
  if (cfg.zeroHover && !wasTipDown) {
    const uint32_t hyst = uint32_t(minRaw) + uint32_t(kZeroHoverHysteresis);
    enterThreshold = hyst < uint32_t(maxRaw) ? uint16_t(hyst) : minRaw;
  }
  const uint16_t activeMin = wasTipDown ? minRaw : enterThreshold;
  if (clampedIn == 0u || clampedIn < activeMin) return 0u;

  const uint16_t bounded = clampedIn > maxRaw ? maxRaw : clampedIn;
  const uint32_t span = uint32_t(maxRaw - minRaw);
  const uint32_t tQ12 = (uint32_t(bounded - minRaw) * 8u * 4096u) / span;  // [0 .. 8*4096]
  const uint32_t seg = tQ12 >> 12;
  if (seg >= 8u) {
    return cfg.curve[8] <= kHidPressureMax14 ? cfg.curve[8] : kHidPressureMax14;
  }
  const uint32_t frac = tQ12 & 4095u;
  const int32_t y0 = int32_t(cfg.curve[seg] <= kHidPressureMax14 ? cfg.curve[seg] : kHidPressureMax14);
  const int32_t y1 = int32_t(cfg.curve[seg + 1u] <= kHidPressureMax14 ? cfg.curve[seg + 1u] : kHidPressureMax14);
  const int32_t diff = y1 - y0;
  const int32_t roundBias = diff >= 0 ? 2048 : -2048;
  int32_t out = clampI32(y0 + (diff * int32_t(frac) + roundBias) / 4096, 0, int32_t(kHidPressureMax14));
  // Release strictly below minRaw while touching so exact minRaw preserves contact hysteresis.
  if (wasTipDown && clampedIn >= minRaw && out == 0) out = 1;
  return uint16_t(out);
}

// Pure-integer 256-slot electrode grid periodic error compensator.
inline void applyGridCompensation(int32_t px, int32_t py, const GridCompTable &tbl,
                                  int32_t &outX, int32_t &outY)
{
  outX = clampI32(px, 0, int32_t(kPanelW - 1));
  outY = clampI32(py, 0, int32_t(kPanelH - 1));
  if (!tbl.enabled) return;

  auto evalAxis = [](int32_t coordPx, uint32_t periodQ8, const int16_t corrQ8[256]) -> int32_t {
    if (periodQ8 < 256u) return 0;
    const uint64_t posQ8 = uint64_t(coordPx > 0 ? coordPx : 0) << 8;
    const uint64_t rem = posQ8 % uint64_t(periodQ8);
    const uint64_t phaseQ8 = (rem * 65536ULL) / uint64_t(periodQ8);  // [0 .. 65535]
    const uint32_t idx0 = uint32_t((phaseQ8 >> 8) & 0xffu);
    const uint32_t idx1 = (idx0 + 1u) & 0xffu;
    const int32_t frac = int32_t(phaseQ8 & 0xffu);
    const int32_t c0 = int32_t(corrQ8[idx0]);
    const int32_t c1 = int32_t(corrQ8[idx1]);
    const int32_t valQ8 = c0 + ((c1 - c0) * frac) / 256;
    return (valQ8 >= 0 ? (valQ8 + 128) : (valQ8 - 128)) / 256;
  };

  outX = clampI32(outX + evalAxis(outX, tbl.periodXQ8, tbl.corrXQ8), 0, int32_t(kPanelW - 1));
  outY = clampI32(outY + evalAxis(outY, tbl.periodYQ8, tbl.corrYQ8), 0, int32_t(kPanelH - 1));
}

// Patch Focus Pen Pro (P81c) malformed 137-byte GATT HID Report Map in-place:
//   05 20 09 20 [09 03] [A1 01] 85 06 -> 05 20 09 20 [A1 01] [09 03] 85 06
inline bool patchP81cReportMap(uint8_t *buf, size_t len)
{
  static constexpr uint8_t kBadSeq[10] = {
      0x05u, 0x20u, 0x09u, 0x20u, 0x09u, 0x03u, 0xA1u, 0x01u, 0x85u, 0x06u};
  static constexpr uint8_t kFixedSeq[10] = {
      0x05u, 0x20u, 0x09u, 0x20u, 0xA1u, 0x01u, 0x09u, 0x03u, 0x85u, 0x06u};
  if (!buf || len < kBleMinReportMapLen || len > 1024u) return false;
  for (size_t i = 0; i + sizeof(kBadSeq) <= len; ++i) {
    if (buf[i] != 0x05u) continue;
    bool match = true;
    for (size_t k = 1; k < sizeof(kBadSeq); ++k) {
      if (buf[i + k] != kBadSeq[k]) {
        match = false;
        break;
      }
    }
    if (match) {
      for (size_t k = 0; k < sizeof(kFixedSeq); ++k) buf[i + k] = kFixedSeq[k];
      return true;
    }
  }
  return false;
}

// Decode BLE HOGP Report 5 body (tip pressure + TX frequencies + serial).
inline bool decodeBlePressureReport(const uint8_t *body, size_t len, PenModel model,
                                    BlePressurePacket &out)
{
  out = {};
  if (!body || len < 12u) return false;
  out.rawPressure = uint16_t(uint16_t(body[0]) | (uint16_t(body[1]) << 8));
  out.pressure14 = normalizeBlePressure14(out.rawPressure, model);
  out.tx1Freq = uint16_t(uint16_t(body[4]) | (uint16_t(body[5]) << 8));
  out.tx2Freq = uint16_t(uint16_t(body[6]) | (uint16_t(body[7]) << 8));
  out.serial = uint32_t(body[8]) | (uint32_t(body[9]) << 8) |
               (uint32_t(body[10]) << 16) | (uint32_t(body[11]) << 24);
  out.valid = true;
  return true;
}

// Decode BLE HOGP Report 2 body gesture byte (retail P81c, M80p legacy keys, Pad 7 compat).
inline PenBodyGesture decodeBleBodyGesture(uint8_t code, PenModel model)
{
  if (code == 0x00u) return PenBodyGesture::Release;
  if (model == PenModel::M80p) {
    switch (code) {
      case 0x6Eu: return PenBodyGesture::M80pFocus;
      case 0x4Bu: return PenBodyGesture::M80pScreenshot;
      case 0x4Eu: return PenBodyGesture::M80pWrite;
      default: break;
    }
  }
  switch (code) {
    case 0x6Eu:
    case 0x01u:
      return PenBodyGesture::Squeeze;
    case 0x58u:
    case 0x02u:
      return PenBodyGesture::DoubleTap;
    case 0x61u:
    case 0x03u:
      return PenBodyGesture::SwipeUp;
    case 0x5Bu:
    case 0x04u:
      return PenBodyGesture::SwipeDown;
    case 0x4Bu:
      return PenBodyGesture::M80pScreenshot;
    case 0x4Eu:
      return PenBodyGesture::M80pWrite;
    default:
      return PenBodyGesture::None;
  }
}

// Decode BLE HOGP Report 6 motion axes into 0..359 deg integer IMU twist angle.
// Uses a 17-point atan(k/16) centi-degree LUT (<0.1 deg error, zero FP).
inline bool decodeBleMotionTwistDeg(const uint8_t *body, size_t len, uint16_t &outDeg)
{
  static constexpr uint16_t kAtanCdeg[17] = {
      0u, 358u, 713u, 1062u, 1404u, 1735u, 2056u, 2363u,
      2657u, 2936u, 3201u, 3451u, 3687u, 3909u, 4119u, 4315u, 4500u};
  if (!body || len < 4u) return false;
  const int32_t x = int16_t(uint16_t(body[0]) | (uint16_t(body[1]) << 8));
  const int32_t y = int16_t(uint16_t(body[2]) | (uint16_t(body[3]) << 8));
  const uint32_t ax = uint32_t(absI32(x));
  const uint32_t ay = uint32_t(absI32(y));
  const uint32_t maxA = ax > ay ? ax : ay;
  const uint32_t minA = ax > ay ? ay : ax;
  if (maxA < 32u) return false;

  // ratioQ8 in [0 .. 16*256]
  const uint32_t ratioQ8 = (minA * 4096u) / maxA;
  const uint32_t idx = ratioQ8 >> 8;
  uint32_t baseCdeg = 4500u;
  if (idx < 16u) {
    const uint32_t frac = ratioQ8 & 0xffu;
    const uint32_t a0 = kAtanCdeg[idx];
    const uint32_t a1 = kAtanCdeg[idx + 1u];
    baseCdeg = a0 + ((a1 - a0) * frac + 128u) / 256u;
  }

  uint32_t octantCdeg = (ay > ax) ? (9000u - baseCdeg) : baseCdeg;  // [0 .. 9000] in Q1
  uint32_t fullCdeg = 0u;
  if (x >= 0 && y >= 0) {
    fullCdeg = octantCdeg;
  } else if (x < 0 && y >= 0) {
    fullCdeg = 18000u - octantCdeg;
  } else if (x < 0 && y < 0) {
    fullCdeg = 18000u + octantCdeg;
  } else {
    fullCdeg = 36000u - octantCdeg;
  }
  uint32_t deg = (fullCdeg + 50u) / 100u;
  if (deg >= 360u) deg -= 360u;
  outDeg = uint16_t(deg);
  return true;
}

// Piecewise-linear parallax offset (panel pixels) for a tilt angle in centi-degrees.
inline int32_t interpolateParallaxPx(int32_t tiltCentiDeg)
{
  const int32_t a = clampI32(absI32(tiltCentiDeg), 0, kParallaxAngleCentiDeg[kParallaxTableLen - 1]);
  for (size_t i = 0; i + 1 < kParallaxTableLen; ++i) {
    const int32_t a0 = kParallaxAngleCentiDeg[i];
    const int32_t a1 = kParallaxAngleCentiDeg[i + 1];
    if (a <= a1) {
      const int32_t d0 = kParallaxCoorDiffPx[i];
      const int32_t d1 = kParallaxCoorDiffPx[i + 1];
      const int32_t span = a1 - a0;
      return d0 + ((d1 - d0) * (a - a0) + span / 2) / span;
    }
  }
  return kParallaxCoorDiffPx[kParallaxTableLen - 1];
}

// Weighted 3-tap sub-node centroid in Q8 fixed-point (index * 256).
// Returns false if no channel reaches peakThreshold.
inline bool decodeCentroidQ8(const int16_t *sig, uint32_t count, int32_t peakThreshold,
                             int32_t &outPeak, int32_t &outPosQ8)
{
  if (!sig || count == 0) return false;
  int32_t bestVal = -32768;
  uint32_t bestIdx = 0;
  for (uint32_t i = 0; i < count; ++i) {
    if (int32_t(sig[i]) > bestVal) {
      bestVal = int32_t(sig[i]);
      bestIdx = i;
    }
  }
  outPeak = bestVal;
  if (bestVal < peakThreshold) return false;

  int64_t weighted = 0;
  int64_t sum = 0;
  const uint32_t lo = bestIdx > 0 ? bestIdx - 1 : 0;
  const uint32_t hi = bestIdx + 1 < count ? bestIdx + 1 : count - 1;
  for (uint32_t i = lo; i <= hi; ++i) {
    const int32_t w = int32_t(sig[i]) > 0 ? int32_t(sig[i]) : 0;
    weighted += int64_t(w) * int64_t(i) * 256;
    sum += w;
  }
  if (sum <= 0) return false;
  outPosQ8 = int32_t(weighted / sum);
  return true;
}

// Convert Q8 node coordinate [0 .. (count-1)*256] into panel pixel coordinate [0 .. panelSpan-1].
inline int32_t nodeQ8ToPanelPx(int32_t posQ8, uint32_t nodeCount, uint32_t panelSpan)
{
  if (nodeCount <= 1 || panelSpan <= 1) return 0;
  const int64_t num = int64_t(posQ8) * int64_t(panelSpan - 1);
  const int64_t den = int64_t(nodeCount - 1) * 256;
  const int32_t px = int32_t((num + den / 2) / den);
  return clampI32(px, 0, int32_t(panelSpan - 1));
}

// Verify NT36532E 5192-byte stylus THP frame framing and extract the 296-byte
// stylus trailer header metadata (checksum validated over all 16-bit THP words
// covering at least the full 5192-byte stylus frame, with zero 32-bit overflow).
inline bool validateStylusThpFrame(const uint8_t *payload, size_t payloadLen)
{
  if (!payload || payloadLen < kThpStylusBytes) return false;
  if (payload[0] != 0xa5u) return false;
  const uint16_t csum = uint16_t(payload[4] | (payload[5] << 8));
  const uint16_t csumComp = uint16_t(payload[12] | (payload[13] << 8));
  if (uint16_t(csum ^ csumComp) != 0xffffu) return false;
  const uint32_t words = uint32_t(payload[8]) | (uint32_t(payload[9]) << 8) |
                         (uint32_t(payload[10]) << 16) | (uint32_t(payload[11]) << 24);
  const uint32_t wordsComp = uint32_t(payload[16]) | (uint32_t(payload[17]) << 8) |
                             (uint32_t(payload[18]) << 16) | (uint32_t(payload[19]) << 24);
  if ((words ^ wordsComp) != 0xffffffffu) return false;

  // Overflow-safe bounds check: must cover the full 5192-byte stylus packet (1293 words)
  // and must never exceed payloadLen.
  constexpr size_t kMinStylusWords = (kThpStylusBytes - 20u) / 4u;  // 1293 words
  const size_t maxWords = (payloadLen - 20u) / 4u;
  if (size_t(words) < kMinStylusWords || size_t(words) > maxWords) return false;

  uint16_t sum = 0;
  const size_t n16 = size_t(words) * 2u;
  for (size_t i = 0; i < n16; ++i) {
    const size_t off = 20u + i * 2u;
    sum = uint16_t(sum + uint16_t(payload[off] | (payload[off + 1] << 8)));
  }
  return uint16_t(sum + csum) == 0u;
}

// Pack a StylusSample into the 10-byte wire HID Pen Input Report.
inline void encodeHidReport(const StylusSample &s, uint8_t out[kPenReportBytes])
{
  uint8_t flags = 0;
  if (s.inRange) flags |= kFlagInRange;
  if (s.tipDown) flags |= kFlagTip;
  if (s.barrel) flags |= kFlagBarrel;
  if (s.eraser) flags |= kFlagEraser;
  if (s.invert) flags |= kFlagInvert;

  const uint16_t x = s.x < kPanelW ? s.x : uint16_t(kPanelW - 1);
  const uint16_t y = s.y < kPanelH ? s.y : uint16_t(kPanelH - 1);
  const uint16_t p = s.pressure <= kPressureMax ? s.pressure : kPressureMax;
  const int8_t tx = int8_t(clampI32(s.tiltX, -kTiltMaxDeg, kTiltMaxDeg));
  const int8_t ty = int8_t(clampI32(s.tiltY, -kTiltMaxDeg, kTiltMaxDeg));

  out[0] = kPenReportId;
  out[1] = flags;
  out[2] = uint8_t(x & 0xffu);
  out[3] = uint8_t((x >> 8) & 0xffu);
  out[4] = uint8_t(y & 0xffu);
  out[5] = uint8_t((y >> 8) & 0xffu);
  out[6] = uint8_t(p & 0xffu);
  out[7] = uint8_t((p >> 8) & 0xffu);
  out[8] = uint8_t(tx);
  out[9] = uint8_t(ty);
}

class StylusThpDecoder {
 public:
  void reset()
  {
    fLast = {};
    fStableFrames = 0;
    fSmoothPressure14 = 0;
    fSmoothXQ8 = 0;
    fSmoothYQ8 = 0;
    fHasLast = false;
  }

  void setPenModel(PenModel model) { fModel = model; }
  PenModel penModel() const { return fModel; }

  void setTuning(const StylusTuningConfig &cfg)
  {
    const bool wasEnabled = fTuning.enabled;
    fTuning = cfg;
    if (fTuning.smoothPct > 95u) fTuning.smoothPct = 95u;
    if (fTuning.jitterLevel > 10u) fTuning.jitterLevel = 10u;
    if (!wasEnabled && fTuning.enabled && fHasLast && fLast.tipDown) {
      fSmoothPressure14 = fLast.pressure14;
    }
  }
  const StylusTuningConfig &tuning() const { return fTuning; }

  void setGridComp(const GridCompTable &tbl) { fGridComp = tbl; }
  const GridCompTable &gridComp() const { return fGridComp; }

  // Backward-compatible panel-only decode entrypoint.
  bool decode(const StylusRawSlice &raw, StylusSample &out)
  {
    return decodeWithBlePressure(raw, false, 0u, 0u, out);
  }

  // Decode one stylus THP channel slice, optionally fusing BLE Report 5 14-bit
  // pressure (normalized for P81c/M80p) and Report 6 IMU twist.
  bool decodeWithBlePressure(const StylusRawSlice &raw, bool hasBlePressure,
                             uint16_t blePressure14, uint16_t twistDeg, StylusSample &out)
  {
    out = {};
    if (!raw.valid) {
      const bool wasInRange = fHasLast && fLast.inRange;
      reset();
      return wasInRange;
    }

    int32_t tipPeakX = 0, tipPosXQ8 = 0;
    int32_t tipPeakY = 0, tipPosYQ8 = 0;
    const bool okX = decodeCentroidQ8(raw.tipRow, kTouchRows, kStylusUpThreshold, tipPeakX, tipPosXQ8);
    const bool okY = decodeCentroidQ8(raw.tipCol, kTouchCols, kStylusUpThreshold, tipPeakY, tipPosYQ8);
    if (!okX || !okY) {
      const bool wasInRange = fHasLast && fLast.inRange;
      reset();
      return wasInRange;
    }

    int32_t px = nodeQ8ToPanelPx(tipPosXQ8, kTouchRows, kPanelW);
    int32_t py = nodeQ8ToPanelPx(tipPosYQ8, kTouchCols, kPanelH);
    const int32_t tipPeak = (tipPeakX + tipPeakY) / 2;

    // Optional 256-slot electrode grid periodic error compensation (54.30 / 54.03 px).
    if (fGridComp.enabled) {
      int32_t compX = px;
      int32_t compY = py;
      applyGridCompensation(px, py, fGridComp, compX, compY);
      px = compX;
      py = compY;
    }

    // Tilt estimation from tip-vs-ring centroid displacement (scaled by kStylusTiltFactor).
    int32_t tiltXDeg = 0;
    int32_t tiltYDeg = 0;
    int32_t ringPeak = 0;
    if (raw.hasRing) {
      int32_t ringPeakX = 0, ringPosXQ8 = 0;
      int32_t ringPeakY = 0, ringPosYQ8 = 0;
      const bool rOkX = decodeCentroidQ8(raw.ringRow, kTouchRows, kStylusRingThreshold, ringPeakX, ringPosXQ8);
      const bool rOkY = decodeCentroidQ8(raw.ringCol, kTouchCols, kStylusRingThreshold, ringPeakY, ringPosYQ8);
      if (rOkX && rOkY) {
        ringPeak = (ringPeakX + ringPeakY) / 2;
        const int32_t rx = nodeQ8ToPanelPx(ringPosXQ8, kTouchRows, kPanelW);
        const int32_t ry = nodeQ8ToPanelPx(ringPosYQ8, kTouchCols, kPanelH);
        const int32_t dx = rx - px;
        const int32_t dy = ry - py;
        const int32_t tiltXCdeg = clampI32((dx * 45000) / kStylusTiltFactor, -kTiltMaxDeg * 100, kTiltMaxDeg * 100);
        const int32_t tiltYCdeg = clampI32((dy * 45000) / kStylusTiltFactor, -kTiltMaxDeg * 100, kTiltMaxDeg * 100);
        tiltXDeg = (tiltXCdeg >= 0 ? (tiltXCdeg + 50) : (tiltXCdeg - 50)) / 100;
        tiltYDeg = (tiltYCdeg >= 0 ? (tiltYCdeg + 50) : (tiltYCdeg - 50)) / 100;

        // Apply verified Xiaomi tilt parallax correction along the tilt vector.
        const uint32_t tiltMagCentiDeg = isqrtU64(
            uint64_t(int64_t(tiltXCdeg) * int64_t(tiltXCdeg) + int64_t(tiltYCdeg) * int64_t(tiltYCdeg)));
        const uint32_t dMag = isqrtU64(uint64_t(int64_t(dx) * int64_t(dx) + int64_t(dy) * int64_t(dy)));
        if (dMag > 0 && tiltMagCentiDeg > 0) {
          const int32_t corrPx = interpolateParallaxPx(int32_t(tiltMagCentiDeg));
          px = clampI32(px - (dx * corrPx) / int32_t(dMag), 0, int32_t(kPanelW - 1));
          py = clampI32(py - (dy * corrPx) / int32_t(dMag), 0, int32_t(kPanelH - 1));
        }
      }
    }

    // Contact vs hover classification with optional 9-knot tuning + IIR + ZERO_HOVER.
    const bool wasTipDown = fHasLast && fLast.tipDown;
    uint16_t raw14 = hasBlePressure
                         ? (blePressure14 <= kHidPressureMax14 ? blePressure14 : kHidPressureMax14)
                         : pressure12To14(raw.rawPressure <= kPressureMax ? raw.rawPressure : kPressureMax);
    uint16_t finalP14 = 0u;
    uint16_t finalP12 = 0u;
    bool tipDown = false;

    if (fTuning.enabled) {
      const uint16_t curved14 = applyPressureCurve14(raw14, fTuning, wasTipDown);
      if (curved14 == 0u) {
        fSmoothPressure14 = 0u;
        finalP14 = 0u;
        finalP12 = 0u;
        tipDown = false;
      } else {
        if (!wasTipDown || fTuning.smoothPct == 0u) {
          fSmoothPressure14 = curved14;
        } else {
          const uint32_t keep = uint32_t(fTuning.smoothPct);
          const uint32_t blend = (uint32_t(fSmoothPressure14) * keep +
                                  uint32_t(curved14) * (100u - keep) + 50u) /
                                 100u;
          fSmoothPressure14 = uint16_t(blend > kHidPressureMax14 ? kHidPressureMax14 : blend);
        }
        finalP14 = fSmoothPressure14;
        finalP12 = pressure14ToHid12(finalP14);
        tipDown = finalP14 > 0u;
      }
    } else {
      fSmoothPressure14 = 0u;
      if (hasBlePressure) {
        finalP14 = raw14;
        finalP12 = pressure14ToHid12(finalP14);
        tipDown = finalP14 > 0u;
      } else {
        finalP12 = raw.rawPressure <= kPressureMax ? raw.rawPressure : kPressureMax;
        finalP14 = pressure12To14(finalP12);
        tipDown = finalP12 > 0u;
      }
    }

    // Coordinate stabilization:
    // - Default path (jitterLevel == 0): verified piano_nova_boe_thp_config.ini jitter lock (3 -> 2 -> 1 px).
    // - Tuned stabilizer path (tuning.enabled && jitterLevel > 0): adaptive Q8 EMA without raw lock deadband stall.
    if (fHasLast && fLast.inRange) {
      const int32_t mx = absI32(px - int32_t(fLast.x));
      const int32_t my = absI32(py - int32_t(fLast.y));
      if (fTuning.enabled && fTuning.jitterLevel > 0u) {
        const int32_t dist = mx + my;
        const int32_t maxKeep = int32_t(fTuning.jitterLevel) * 7;  // up to 70%
        const int32_t keep = dist > 48 ? (maxKeep / 3) : maxKeep;
        fSmoothXQ8 = (fSmoothXQ8 * keep + (px << 8) * (100 - keep) + 50) / 100;
        fSmoothYQ8 = (fSmoothYQ8 * keep + (py << 8) * (100 - keep) + 50) / 100;
        px = clampI32((fSmoothXQ8 + 128) >> 8, 0, int32_t(kPanelW - 1));
        py = clampI32((fSmoothYQ8 + 128) >> 8, 0, int32_t(kPanelH - 1));
        fStableFrames = (dist <= 2) ? (fStableFrames < 1000u ? fStableFrames + 1u : 1000u) : 1u;
      } else {
        const int32_t lock = (fStableFrames < 3) ? kFirstJitterLockPx
                           : (fStableFrames < 10 ? kStableJitterLockPx : kMoveJitterLockPx);
        if (mx <= lock && my <= lock) {
          px = int32_t(fLast.x);
          py = int32_t(fLast.y);
          if (fStableFrames < 1000u) ++fStableFrames;
        } else {
          fStableFrames = 1;
        }
        fSmoothXQ8 = px << 8;
        fSmoothYQ8 = py << 8;
      }
    } else {
      fStableFrames = 1;
      fSmoothXQ8 = px << 8;
      fSmoothYQ8 = py << 8;
    }

    out.inRange = true;
    out.tipDown = tipDown;
    out.barrel = (raw.buttons & 0x01u) != 0;
    out.eraser = (raw.buttons & 0x02u) != 0;
    out.invert = out.eraser;
    out.x = uint16_t(px);
    out.y = uint16_t(py);
    out.pressure = finalP12;
    out.pressure14 = finalP14;
    out.twistDeg = twistDeg < 360u ? twistDeg : 0u;
    out.tiltX = int8_t(tiltXDeg);
    out.tiltY = int8_t(tiltYDeg);
    out.tipPeak = tipPeak;
    out.ringPeak = ringPeak;

    fLast = out;
    fHasLast = true;
    return true;
  }

  const StylusSample &last() const { return fLast; }

 private:
  StylusSample fLast{};
  PenModel fModel = PenModel::Unknown;
  StylusTuningConfig fTuning{};
  GridCompTable fGridComp{};
  uint32_t fStableFrames = 0;
  uint16_t fSmoothPressure14 = 0;
  int32_t fSmoothXQ8 = 0;
  int32_t fSmoothYQ8 = 0;
  bool fHasLast = false;
};

}  // namespace pianopencharger::stylus

#endif  // PIANO_PEN_STYLUS_THP_DECODER_H
