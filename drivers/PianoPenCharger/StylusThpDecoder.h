// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pure integer, kernel-safe (no FP/NEON, no STL) NT36532E THP stylus decoder
// for Xiaomi Pad 8 Pro (piano, BOE/CSOT 40x60 TDDI) + Xiaomi Focus Pen (M80p/P81c).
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
  uint16_t x = 0;         // 0..kPanelW-1
  uint16_t y = 0;         // 0..kPanelH-1
  uint16_t pressure = 0;  // 0..4095
  int8_t tiltX = 0;       // -90..90 deg
  int8_t tiltY = 0;       // -90..90 deg
  int32_t tipPeak = 0;
  int32_t ringPeak = 0;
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
    fHasLast = false;
  }

  // Decode one stylus THP channel slice into a filtered StylusSample.
  // Returns true if the HID state changed or a valid in-range sample was produced.
  bool decode(const StylusRawSlice &raw, StylusSample &out)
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
        // Convert pixel offset to centi-degrees first to preserve sub-degree parallax precision.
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

    // Contact vs hover classification:
    // Only non-zero pressure indicates physical tip contact; hovering close to the
    // glass with zero pressure must remain hover so it never draws phantom strokes.
    const uint16_t clampedPressure = raw.rawPressure <= kPressureMax ? raw.rawPressure : kPressureMax;
    const bool tipDown = clampedPressure > 0;
    const uint16_t finalPressure = tipDown ? clampedPressure : 0u;

    // Jitter lock (verified piano_nova_boe_thp_config.ini lock radii: 3 -> 2 -> 1 px).
    // Reset stability counter when moving past the lock radius so stationary locking
    // cleanly re-engages whenever the user pauses again.
    if (fHasLast && fLast.inRange) {
      const int32_t lock = (fStableFrames < 3) ? kFirstJitterLockPx
                         : (fStableFrames < 10 ? kStableJitterLockPx : kMoveJitterLockPx);
      const int32_t mx = absI32(px - int32_t(fLast.x));
      const int32_t my = absI32(py - int32_t(fLast.y));
      if (mx <= lock && my <= lock) {
        px = int32_t(fLast.x);
        py = int32_t(fLast.y);
        if (fStableFrames < 1000u) ++fStableFrames;
      } else {
        fStableFrames = 1;
      }
    } else {
      fStableFrames = 1;
    }

    out.inRange = true;
    out.tipDown = tipDown;
    out.barrel = (raw.buttons & 0x01u) != 0;
    out.eraser = (raw.buttons & 0x02u) != 0;
    out.invert = out.eraser;
    out.x = uint16_t(px);
    out.y = uint16_t(py);
    out.pressure = finalPressure;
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
  uint32_t fStableFrames = 0;
  bool fHasLast = false;
};

}  // namespace pianopencharger::stylus

#endif  // PIANO_PEN_STYLUS_THP_DECODER_H
