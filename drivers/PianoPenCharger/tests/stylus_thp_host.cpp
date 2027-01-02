// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host unit tests for StylusThpDecoder.h (NT36532E 5192-byte stylus THP frame
// validation, centroid/tilt/parallax estimation, jitter lock, dual-model P81c/M80p
// pressure normalization, 9-knot tuning LUT + ZERO_HOVER, 256-slot grid comp,
// P81c Report Map repair, BLE Report 2/5/6 decoding, and HID Pen report).
#include "StylusThpDecoder.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>

using namespace pianopencharger::stylus;

#define CHECK(cond)                                                              \
  do {                                                                           \
    if (!(cond)) {                                                               \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);            \
      exit(1);                                                                   \
    }                                                                            \
  } while (0)

static void paintGaussian1D(int16_t *arr, uint32_t count, double center, int32_t amp)
{
  memset(arr, 0, count * sizeof(int16_t));
  for (uint32_t i = 0; i < count; ++i) {
    const double d = double(i) - center;
    const double w = (d * d < 9.0) ? (1.0 / (1.0 + d * d)) : 0.0;
    arr[i] = int16_t(double(amp) * w);
  }
}

static std::vector<uint8_t> makeValidStylusThpPacket()
{
  std::vector<uint8_t> p(kThpStylusBytes, 0);
  p[0] = 0xa5u;
  const uint32_t words = 1293u;  // 20 + 1293*4 = 5192 bytes
  p[8] = uint8_t(words & 0xffu);
  p[9] = uint8_t((words >> 8) & 0xffu);
  p[10] = uint8_t((words >> 16) & 0xffu);
  p[11] = uint8_t((words >> 24) & 0xffu);
  const uint32_t wordsComp = ~words;
  p[16] = uint8_t(wordsComp & 0xffu);
  p[17] = uint8_t((wordsComp >> 8) & 0xffu);
  p[18] = uint8_t((wordsComp >> 16) & 0xffu);
  p[19] = uint8_t((wordsComp >> 24) & 0xffu);

  p[kThpStylusTrailerOffset] = 0x5au;
  p[kThpStylusTrailerOffset + 1] = 0xa5u;

  uint16_t sum = 0;
  for (size_t i = 0; i < size_t(words) * 2u; ++i) {
    const size_t off = 20u + i * 2u;
    sum = uint16_t(sum + uint16_t(p[off] | (p[off + 1] << 8)));
  }
  const uint16_t csum = uint16_t(0u - sum);
  const uint16_t csumComp = uint16_t(~csum);
  p[4] = uint8_t(csum & 0xffu);
  p[5] = uint8_t((csum >> 8) & 0xffu);
  p[12] = uint8_t(csumComp & 0xffu);
  p[13] = uint8_t((csumComp >> 8) & 0xffu);
  return p;
}

static void testFrameValidation()
{
  auto pkt = makeValidStylusThpPacket();
  CHECK(validateStylusThpFrame(pkt.data(), pkt.size()));
  CHECK(!validateStylusThpFrame(nullptr, pkt.size()));
  CHECK(!validateStylusThpFrame(pkt.data(), 0));
  CHECK(!validateStylusThpFrame(pkt.data(), kThpNormalBytes));

  pkt[kThpStylusTrailerOffset + 10] ^= 0x01u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));

  pkt[kThpStylusTrailerOffset + 10] ^= 0x01u;
  pkt[0] = 0x00u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));
  pkt[0] = 0xa5u;

  pkt[12] ^= 0x01u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));
  pkt[12] ^= 0x01u;

  pkt[16] ^= 0x01u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));
  pkt[16] ^= 0x01u;

  auto ovf = pkt;
  const uint32_t badWords = 0x40000000u;
  const uint32_t badWordsComp = ~badWords;
  ovf[8] = uint8_t(badWords & 0xffu);
  ovf[9] = uint8_t((badWords >> 8) & 0xffu);
  ovf[10] = uint8_t((badWords >> 16) & 0xffu);
  ovf[11] = uint8_t((badWords >> 24) & 0xffu);
  ovf[16] = uint8_t(badWordsComp & 0xffu);
  ovf[17] = uint8_t((badWordsComp >> 8) & 0xffu);
  ovf[18] = uint8_t((badWordsComp >> 16) & 0xffu);
  ovf[19] = uint8_t((badWordsComp >> 24) & 0xffu);
  CHECK(!validateStylusThpFrame(ovf.data(), ovf.size()));

  auto tiny = pkt;
  const uint32_t tinyWords = 1u;
  const uint32_t tinyComp = ~tinyWords;
  tiny[8] = uint8_t(tinyWords);
  tiny[9] = tiny[10] = tiny[11] = 0;
  tiny[16] = uint8_t(tinyComp & 0xffu);
  tiny[17] = uint8_t((tinyComp >> 8) & 0xffu);
  tiny[18] = uint8_t((tinyComp >> 16) & 0xffu);
  tiny[19] = uint8_t((tinyComp >> 24) & 0xffu);
  CHECK(!validateStylusThpFrame(tiny.data(), tiny.size()));

  CHECK(absI32(-2147483647 - 1) == 2147483647);
}

static void testParallaxTable()
{
  CHECK(interpolateParallaxPx(0) == 0);
  CHECK(interpolateParallaxPx(1500) == 28);
  CHECK(interpolateParallaxPx(3000) == 51);
  CHECK(interpolateParallaxPx(4500) == 67);
  CHECK(interpolateParallaxPx(6000) == 81);
  CHECK(interpolateParallaxPx(7000) == 87);
  CHECK(interpolateParallaxPx(9000) == 87);
  const int32_t mid = interpolateParallaxPx(2250);
  CHECK(mid >= 39 && mid <= 40);
}

static void testHoverContactTiltAndRelease()
{
  StylusThpDecoder dec;
  StylusRawSlice raw{};
  StylusSample s{};

  raw.valid = true;
  raw.rawPressure = 0;
  raw.hasRing = false;
  paintGaussian1D(raw.tipRow, kTouchRows, 19.5, 900);
  paintGaussian1D(raw.tipCol, kTouchCols, 29.5, 900);
  CHECK(dec.decode(raw, s));
  CHECK(s.inRange && !s.tipDown && s.pressure == 0 && s.pressure14 == 0);
  CHECK(absI32(int32_t(s.x) - int32_t(kPanelW / 2)) < 40);
  CHECK(absI32(int32_t(s.y) - int32_t(kPanelH / 2)) < 40);

  uint8_t report[kPenReportBytes] = {};
  encodeHidReport(s, report);
  CHECK(report[0] == kPenReportId);
  CHECK(report[1] == kFlagInRange);

  raw.rawPressure = 2048;
  raw.buttons = 0x01u;
  raw.hasRing = true;
  paintGaussian1D(raw.ringRow, kTouchRows, 22.5, 700);
  paintGaussian1D(raw.ringCol, kTouchCols, 29.5, 700);
  const uint16_t hoverX = s.x;
  CHECK(dec.decode(raw, s));
  CHECK(s.inRange && s.tipDown && s.barrel && !s.eraser);
  CHECK(s.pressure == 2048u);
  CHECK(s.pressure14 >= 8190u && s.pressure14 <= 8195u);
  CHECK(s.tiltX > 20 && s.tiltX <= 90);
  CHECK(s.tiltY == 0);
  CHECK(s.x < hoverX);

  encodeHidReport(s, report);
  CHECK(report[1] == (kFlagInRange | kFlagTip | kFlagBarrel));
  CHECK(uint16_t(report[6] | (report[7] << 8)) == 2048u);
  CHECK(int8_t(report[8]) == s.tiltX);

  raw.valid = false;
  CHECK(dec.decode(raw, s));
  CHECK(!s.inRange && !s.tipDown && s.pressure == 0);
  CHECK(!dec.decode(raw, s));
}

static void testJitterLock()
{
  StylusThpDecoder dec;
  StylusRawSlice raw{};
  StylusSample first{}, tiny{}, moved{};

  raw.valid = true;
  raw.rawPressure = 1000;
  paintGaussian1D(raw.tipRow, kTouchRows, 10.0, 1200);
  paintGaussian1D(raw.tipCol, kTouchCols, 20.0, 1200);
  CHECK(dec.decode(raw, first));

  paintGaussian1D(raw.tipRow, kTouchRows, 10.02, 1200);
  paintGaussian1D(raw.tipCol, kTouchCols, 20.01, 1200);
  CHECK(dec.decode(raw, tiny));
  CHECK(tiny.x == first.x && tiny.y == first.y);

  paintGaussian1D(raw.tipRow, kTouchRows, 11.5, 1200);
  paintGaussian1D(raw.tipCol, kTouchCols, 21.5, 1200);
  CHECK(dec.decode(raw, moved));
  CHECK(moved.x > first.x + 50 && moved.y > first.y + 50);
}

static void testDualModelPressureAndTuning()
{
  // M80p 0..8191 scales cleanly to full 0..16383
  CHECK(normalizeBlePressure14(0u, PenModel::M80p) == 0u);
  CHECK(normalizeBlePressure14(8191u, PenModel::M80p) == 16383u);
  CHECK(normalizeBlePressure14(4096u, PenModel::M80p) >= 8191u &&
        normalizeBlePressure14(4096u, PenModel::M80p) <= 8193u);
  // P81c 0..16383 stays 1:1
  CHECK(normalizeBlePressure14(16383u, PenModel::P81c) == 16383u);
  CHECK(normalizeBlePressure14(8192u, PenModel::P81c) == 8192u);
  // 14-bit to 12-bit preserves non-zero tip contact
  CHECK(pressure14ToHid12(0u) == 0u);
  CHECK(pressure14ToHid12(1u) == 1u);
  CHECK(pressure14ToHid12(16383u) == 4095u);

  // ZERO_HOVER hysteresis + 9-knot tuning + IIR
  StylusThpDecoder dec;
  StylusTuningConfig cfg{};
  cfg.enabled = true;
  cfg.zeroHover = true;
  cfg.pressMinRaw = 164u;
  cfg.pressMaxRaw = 12943u;
  cfg.smoothPct = 50u;
  cfg.jitterLevel = 5u;
  dec.setPenModel(PenModel::P81c);
  dec.setTuning(cfg);

  StylusRawSlice raw{};
  raw.valid = true;
  paintGaussian1D(raw.tipRow, kTouchRows, 15.0, 1000);
  paintGaussian1D(raw.tipCol, kTouchCols, 25.0, 1000);

  StylusSample s{};
  // Below minRaw + hysteresis (164 + 6 = 170) stays hover (no phantom ink)
  CHECK(dec.decodeWithBlePressure(raw, true, 168u, 0u, s));
  CHECK(s.inRange && !s.tipDown && s.pressure == 0u && s.pressure14 == 0u);

  // Crossing above 170 enters contact immediately
  CHECK(dec.decodeWithBlePressure(raw, true, 6554u, 90u, s));
  CHECK(s.inRange && s.tipDown && s.pressure14 > 7500u && s.pressure > 1800u && s.twistDeg == 90u);

  // While already touching, pressure at exact minRaw (164) stays in contact (strict < minRaw release)
  CHECK(dec.decodeWithBlePressure(raw, true, 164u, 90u, s));
  CHECK(s.inRange && s.tipDown && s.pressure14 > 0u);

  // Dropping below minRaw (160) returns cleanly to hover
  CHECK(dec.decodeWithBlePressure(raw, true, 160u, 90u, s));
  CHECK(s.inRange && !s.tipDown && s.pressure == 0u && s.pressure14 == 0u);
}

static void testGridCompensation()
{
  // Verify default period is ~54.30 px (not 543 px): half-period (~27 px) must invert sign,
  // full-period (~54 px) must return to same sign.
  GridCompTable tbl{};
  tbl.enabled = true;
  for (int i = 0; i < 256; ++i) {
    tbl.corrXQ8[i] = (i < 128) ? int16_t(768) : int16_t(-768);   // +3 px first half, -3 px second half
    tbl.corrYQ8[i] = (i < 128) ? int16_t(-512) : int16_t(512);   // -2 px first half, +2 px second half
  }
  int32_t ox0 = 0, oy0 = 0, oxHalf = 0, oyHalf = 0, oxFull = 0, oyFull = 0;
  applyGridCompensation(10, 10, tbl, ox0, oy0);            // phase ~ 10/54.3 = 0.18 -> +3 / -2
  applyGridCompensation(37, 37, tbl, oxHalf, oyHalf);      // phase ~ 37/54.3 = 0.68 -> -3 / +2
  applyGridCompensation(64, 64, tbl, oxFull, oyFull);      // phase ~ 64/54.3 = 1.18 -> +3 / -2
  CHECK(ox0 == 13 && oy0 == 8);
  CHECK(oxHalf == 34 && oyHalf == 39);
  CHECK(oxFull == 67 && oyFull == 62);

  // Zero period safety (must not divide by zero)
  tbl.periodXQ8 = 0u;
  tbl.periodYQ8 = 0u;
  applyGridCompensation(1000, 1500, tbl, ox0, oy0);
  CHECK(ox0 == 1000 && oy0 == 1500);
}

static void testBleProtocolHelpers()
{
  // 1. P81c Report Map repair
  std::vector<uint8_t> rmap(137u, 0x00u);
  const uint8_t bad[10] = {0x05u, 0x20u, 0x09u, 0x20u, 0x09u, 0x03u, 0xA1u, 0x01u, 0x85u, 0x06u};
  memcpy(rmap.data() + 100, bad, sizeof(bad));
  CHECK(patchP81cReportMap(rmap.data(), rmap.size()));
  CHECK(rmap[104] == 0xA1u && rmap[105] == 0x01u && rmap[106] == 0x09u && rmap[107] == 0x03u);
  // Idempotent: second patch returns false
  CHECK(!patchP81cReportMap(rmap.data(), rmap.size()));

  // 2. BLE Report 5 pressure decode (M80p full scale 8191 -> 16383)
  const uint8_t rep5[12] = {0xFFu, 0x1Fu, 0x00u, 0x00u, 0x9Bu, 0x6Fu, 0xE7u, 0x43u, 0x01u, 0x02u, 0x03u, 0x04u};
  BlePressurePacket pkt{};
  CHECK(decodeBlePressureReport(rep5, sizeof(rep5), PenModel::M80p, pkt));
  CHECK(pkt.valid && pkt.rawPressure == 8191u && pkt.pressure14 == 16383u);
  CHECK(pkt.tx1Freq == 0x6F9Bu && pkt.tx2Freq == 0x43E7u && pkt.serial == 0x04030201u);

  // 3. BLE Report 2 retail P81c & M80p gesture codes
  CHECK(decodeBleBodyGesture(0x58u, PenModel::P81c) == PenBodyGesture::DoubleTap);
  CHECK(decodeBleBodyGesture(0x61u, PenModel::P81c) == PenBodyGesture::SwipeUp);
  CHECK(decodeBleBodyGesture(0x5Bu, PenModel::P81c) == PenBodyGesture::SwipeDown);
  CHECK(decodeBleBodyGesture(0x6Eu, PenModel::P81c) == PenBodyGesture::Squeeze);
  CHECK(decodeBleBodyGesture(0x00u, PenModel::P81c) == PenBodyGesture::Release);
  CHECK(decodeBleBodyGesture(0x6Eu, PenModel::M80p) == PenBodyGesture::M80pFocus);
  CHECK(decodeBleBodyGesture(0x4Bu, PenModel::M80p) == PenBodyGesture::M80pScreenshot);
  CHECK(decodeBleBodyGesture(0x4Eu, PenModel::M80p) == PenBodyGesture::M80pWrite);

  // 4. BLE Report 6 integer IMU twist (0, 90, 180, 270, 45 deg)
  uint16_t deg = 0;
  const uint8_t m0[4]   = {0x00u, 0x04u, 0x00u, 0x00u};  // (+1024, 0) -> 0 deg
  const uint8_t m90[4]  = {0x00u, 0x00u, 0x00u, 0x04u};  // (0, +1024) -> 90 deg
  const uint8_t m180[4] = {0x00u, 0xFCu, 0x00u, 0x00u};  // (-1024, 0) -> 180 deg
  const uint8_t m270[4] = {0x00u, 0x00u, 0x00u, 0xFCu};  // (0, -1024) -> 270 deg
  const uint8_t m45[4]  = {0x00u, 0x04u, 0x00u, 0x04u};  // (+1024, +1024) -> 45 deg
  const uint8_t mLow[4] = {0x05u, 0x00u, 0x05u, 0x00u};  // below noise floor -> false
  CHECK(decodeBleMotionTwistDeg(m0, sizeof(m0), deg) && deg == 0u);
  CHECK(decodeBleMotionTwistDeg(m90, sizeof(m90), deg) && deg == 90u);
  CHECK(decodeBleMotionTwistDeg(m180, sizeof(m180), deg) && deg == 180u);
  CHECK(decodeBleMotionTwistDeg(m270, sizeof(m270), deg) && deg == 270u);
  CHECK(decodeBleMotionTwistDeg(m45, sizeof(m45), deg) && deg == 45u);
  CHECK(!decodeBleMotionTwistDeg(mLow, sizeof(mLow), deg));
}

int main()
{
  testFrameValidation();
  testParallaxTable();
  testHoverContactTiltAndRelease();
  testJitterLock();
  testDualModelPressureAndTuning();
  testGridCompensation();
  testBleProtocolHelpers();
  printf("StylusThpDecoder host tests PASS (all 7 suites passed)\n");
  return 0;
}
