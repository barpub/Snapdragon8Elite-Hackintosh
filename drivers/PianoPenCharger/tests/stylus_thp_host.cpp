// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host unit tests for StylusThpDecoder.h (NT36532E 5192-byte stylus THP frame
// validation, centroid/tilt/parallax estimation, jitter lock, and HID Pen report).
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

  // Fill a deterministic pattern in the stylus trailer.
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
  CHECK(!validateStylusThpFrame(pkt.data(), kThpNormalBytes));  // too short for stylus

  // Corrupt one byte in stylus trailer -> checksum fails
  pkt[kThpStylusTrailerOffset + 10] ^= 0x01u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));

  // Restore, corrupt marker -> fails
  pkt[kThpStylusTrailerOffset + 10] ^= 0x01u;
  pkt[0] = 0x00u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));
  pkt[0] = 0xa5u;

  // Corrupt csum complement -> fails
  pkt[12] ^= 0x01u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));
  pkt[12] ^= 0x01u;

  // Corrupt words complement -> fails
  pkt[16] ^= 0x01u;
  CHECK(!validateStylusThpFrame(pkt.data(), pkt.size()));
  pkt[16] ^= 0x01u;

  // 32-bit overflow attack: words = 0x40000000u (words * 4 wraps to 0) -> MUST be rejected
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

  // Truncated words = 1 (would leave stylus trailer unchecksummed) -> MUST be rejected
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

  // absI32(INT32_MIN) safety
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
  CHECK(interpolateParallaxPx(9000) == 87);  // clamped
  const int32_t mid = interpolateParallaxPx(2250);
  CHECK(mid >= 39 && mid <= 40);  // midpoint between 28 and 51
}

static void testHoverContactTiltAndRelease()
{
  StylusThpDecoder dec;
  StylusRawSlice raw{};
  StylusSample s{};

  // 1. Hover: strong tip signal, pressure == 0 -> inRange=true, tipDown=false
  raw.valid = true;
  raw.rawPressure = 0;
  raw.hasRing = false;
  paintGaussian1D(raw.tipRow, kTouchRows, 19.5, 900);
  paintGaussian1D(raw.tipCol, kTouchCols, 29.5, 900);
  CHECK(dec.decode(raw, s));
  CHECK(s.inRange && !s.tipDown && s.pressure == 0);
  CHECK(absI32(int32_t(s.x) - int32_t(kPanelW / 2)) < 40);
  CHECK(absI32(int32_t(s.y) - int32_t(kPanelH / 2)) < 40);

  uint8_t report[kPenReportBytes] = {};
  encodeHidReport(s, report);
  CHECK(report[0] == kPenReportId);
  CHECK(report[1] == kFlagInRange);

  // 2. Contact + Barrel + Tilted Ring -> tipDown=true, pressure=2048, tiltX > 0, parallax applied
  raw.rawPressure = 2048;
  raw.buttons = 0x01u;  // barrel
  raw.hasRing = true;
  paintGaussian1D(raw.ringRow, kTouchRows, 22.5, 700);  // ring shifted +X -> positive tiltX
  paintGaussian1D(raw.ringCol, kTouchCols, 29.5, 700);
  const uint16_t hoverX = s.x;
  CHECK(dec.decode(raw, s));
  CHECK(s.inRange && s.tipDown && s.barrel && !s.eraser);
  CHECK(s.pressure == 2048u);
  CHECK(s.tiltX > 20 && s.tiltX <= 90);
  CHECK(s.tiltY == 0);
  CHECK(s.x < hoverX);  // parallax shifts compensated tip opposite ring direction

  encodeHidReport(s, report);
  CHECK(report[1] == (kFlagInRange | kFlagTip | kFlagBarrel));
  CHECK(uint16_t(report[6] | (report[7] << 8)) == 2048u);
  CHECK(int8_t(report[8]) == s.tiltX);

  // 3. Out-of-range release -> emits one clean release transition, then quiet
  raw.valid = false;
  CHECK(dec.decode(raw, s));
  CHECK(!s.inRange && !s.tipDown && s.pressure == 0);
  CHECK(!dec.decode(raw, s));  // already released, no redundant report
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

  // Sub-lock micro-jitter (+0.02 node ~ 1 px < kFirstJitterLockPx=3) stays locked
  paintGaussian1D(raw.tipRow, kTouchRows, 10.02, 1200);
  paintGaussian1D(raw.tipCol, kTouchCols, 20.01, 1200);
  CHECK(dec.decode(raw, tiny));
  CHECK(tiny.x == first.x && tiny.y == first.y);

  // Real stroke (+1.5 nodes ~ 80 px) moves smoothly
  paintGaussian1D(raw.tipRow, kTouchRows, 11.5, 1200);
  paintGaussian1D(raw.tipCol, kTouchCols, 21.5, 1200);
  CHECK(dec.decode(raw, moved));
  CHECK(moved.x > first.x + 50 && moved.y > first.y + 50);
}

int main()
{
  testFrameValidation();
  testParallaxTable();
  testHoverContactTiltAndRelease();
  testJitterLock();
  printf("StylusThpDecoder host tests PASS (all 4 suites passed)\n");
  return 0;
}
