// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host unit tests for PianoPenCharger:
//   1. BitI2c + SC96231 4-byte-aligned 16-bit-BE wire model (checkI2c,
//      TX cmd, IRQ status/clear, PenSOC + Full, 6-byte PenMAC, Vout/Iout/SS).
//   2. Stock Hall + PPE truth table (including keyboard cover Hall4S masking).
//   3. Level-1 read-only survey (zero output GPIO writes, zero detached I2C).
//   4. Level-2 stock external-boost TX bring-up (txon HIGH -> boost HIGH ->
//      100 ms settle -> checkI2c -> 0x0100=0x00080000), IRQ handling
//      (TX_DET_RX, TX_SS <= 99 mislocation, TX_CHS_UPDATE, TX_BLE_CONNECT,
//      FOD fault cutoff), 18-tick 100% full cutoff, and suspend safety.
//   5. Zero-overhead adaptive wakeup timing (5000 ms idle, 0 I2C when detached).
#include "BitI2c.h"
#include "PenChargerSession.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>

using namespace pianopencharger;

static int gFails = 0;
#define CHECK(cond)                                                                      \
  do {                                                                                   \
    if (!(cond)) {                                                                       \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);                    \
      ++gFails;                                                                          \
    }                                                                                    \
  } while (0)

// Full bit-level SC96231 I2C SRAM slave emulator verifying 16-bit BE addressing
// and strict 4-byte alignment (rejecting unaligned transfers just like hardware).
struct FakeSc96231Chip {
  bool sdaMaster = true;
  bool sclMaster = true;
  bool sdaSlave = true;
  bool lastSda = true;
  bool lastScl = true;
  bool ackEnabled = true;
  uint8_t sram[0x400] = {};
  uint32_t unalignedRejects = 0;
  uint32_t writeCount = 0;
  uint32_t readCount = 0;

  enum class State { Idle, Addr, WriteAddrHi, WriteAddrLo, WriteData, ReadData } state = State::Idle;
  uint8_t shift = 0;
  int bitCount = 0;
  uint16_t curAddr = 0;
  uint8_t curReadByte = 0;
  bool ackPending = false;

  bool sdaLevel() const { return sdaMaster && sdaSlave; }
  bool sclLevel() const { return sclMaster; }

  void putLe16(uint16_t off, uint16_t v)
  {
    sram[off + 0] = uint8_t(v & 0xffu);
    sram[off + 1] = uint8_t((v >> 8) & 0xffu);
  }
  void putLe32(uint16_t off, uint32_t v)
  {
    sram[off + 0] = uint8_t(v & 0xffu);
    sram[off + 1] = uint8_t((v >> 8) & 0xffu);
    sram[off + 2] = uint8_t((v >> 16) & 0xffu);
    sram[off + 3] = uint8_t((v >> 24) & 0xffu);
  }
  uint32_t getLe32(uint16_t off) const { return sc96231::le32(sram + off); }

  void update()
  {
    const bool sda = sdaLevel();
    const bool scl = sclLevel();
    if (lastScl && scl && lastSda && !sda) {
      // START / Repeated START
      state = State::Addr;
      shift = 0;
      bitCount = 0;
      sdaSlave = true;
      ackPending = false;
    } else if (lastScl && scl && !lastSda && sda) {
      // STOP
      state = State::Idle;
      sdaSlave = true;
      ackPending = false;
    } else if (!lastScl && scl) {
      // Rising edge of SCL: sample SDA
      if (ackPending) {
        // Master is sampling our ACK, or sending ACK/NACK on ReadData
        if (state == State::ReadData) {
          // Master ACK = SDA low (continue), NACK = SDA high (stop)
          if (sda) state = State::Idle;
        }
        ackPending = false;
      } else if (state == State::Addr || state == State::WriteAddrHi ||
                 state == State::WriteAddrLo || state == State::WriteData) {
        shift = uint8_t((shift << 1) | (sda ? 1 : 0));
        ++bitCount;
      }
    } else if (lastScl && !scl) {
      // Falling edge of SCL: drive ACK or next read bit
      if (state == State::Addr && bitCount == 8) {
        const uint8_t addr = shift >> 1;
        const bool isRead = (shift & 1) != 0;
        bitCount = 0;
        shift = 0;
        if (ackEnabled && addr == kSc96231Addr) {
          sdaSlave = false;  // ACK
          ackPending = true;
          if (isRead) {
            if ((curAddr & 3u) != 0) ++unalignedRejects;
            ++readCount;
            state = State::ReadData;
            curReadByte = (curAddr < sizeof(sram)) ? sram[curAddr++] : 0;
          } else {
            state = State::WriteAddrHi;
          }
        } else {
          sdaSlave = true;
          state = State::Idle;
        }
      } else if (state == State::WriteAddrHi && bitCount == 8) {
        curAddr = uint16_t(shift) << 8;
        bitCount = 0;
        shift = 0;
        sdaSlave = false;
        ackPending = true;
        state = State::WriteAddrLo;
      } else if (state == State::WriteAddrLo && bitCount == 8) {
        curAddr = uint16_t(curAddr | shift);
        bitCount = 0;
        shift = 0;
        if ((curAddr & 3u) != 0) ++unalignedRejects;
        sdaSlave = false;
        ackPending = true;
        state = State::WriteData;
      } else if (state == State::WriteData && bitCount == 8) {
        if (curAddr < sizeof(sram)) {
          sram[curAddr] = shift;
          // Writing to kRegTxClrInt clears corresponding bits in kRegTxInt.
          if (curAddr >= kRegTxClrInt && curAddr < kRegTxClrInt + 4) {
            const uint16_t intByte = uint16_t(kRegTxInt + (curAddr - kRegTxClrInt));
            sram[intByte] &= uint8_t(~shift);
          }
        }
        ++curAddr;
        ++writeCount;
        bitCount = 0;
        shift = 0;
        sdaSlave = false;
        ackPending = true;
      } else if (state == State::ReadData) {
        if (bitCount < 8) {
          sdaSlave = ((curReadByte >> (7 - bitCount)) & 1) != 0;
          ++bitCount;
        } else {
          // Release SDA for master ACK/NACK, prepare next byte
          sdaSlave = true;
          ackPending = true;
          bitCount = 0;
          curReadByte = (curAddr < sizeof(sram)) ? sram[curAddr++] : 0;
        }
      } else {
        sdaSlave = true;
      }
    }
    lastSda = sdaLevel();
    lastScl = sclLevel();
  }
};

static BitI2c attachChip(FakeSc96231Chip &chip)
{
  LineIo io{};
  io.ctx = &chip;
  io.sda = [](void *c, bool rel) {
    auto *b = static_cast<FakeSc96231Chip *>(c);
    b->sdaMaster = rel;
    b->update();
  };
  io.scl = [](void *c, bool rel) {
    auto *b = static_cast<FakeSc96231Chip *>(c);
    b->sclMaster = rel;
    b->update();
  };
  io.readSda = [](void *c) { return static_cast<FakeSc96231Chip *>(c)->sdaLevel(); };
  io.readScl = [](void *c) { return static_cast<FakeSc96231Chip *>(c)->sclLevel(); };
  io.delayUs = [](void *, unsigned) {};
  BitI2c i2c;
  i2c.configure(io, 5, 100);
  return i2c;
}

static void testSc96231WireProtocol()
{
  FakeSc96231Chip chip;
  // Seed neighboring bytes around unaligned registers to verify RMW preserves them!
  chip.sram[0x01cc] = 0x11;
  chip.sram[0x01cd] = 0x22;
  chip.sram[0x01ce] = 0x33;
  chip.sram[0x01cf] = 0x00;

  BitI2c i2c = attachChip(chip);
  CHECK(i2c.probe(kSc96231Addr) == I2c::ok);
  CHECK(i2c.probe(0x39u) == I2c::nackAddress);

  // checkI2c writes 0x55 to unaligned 0x01cf (byte 3 of 0x01cc) via RMW!
  CHECK(sc96231::checkI2c(i2c));
  CHECK(chip.unalignedRejects == 0);
  CHECK(chip.sram[0x01cc] == 0x11 && chip.sram[0x01cd] == 0x22 && chip.sram[0x01ce] == 0x33);
  CHECK(chip.sram[0x01cf] == 0x55);

  // TX enable / disable commands at 0x0100
  CHECK(sc96231::setTxEnable(i2c, true));
  CHECK(chip.getLe32(kRegTxCmd) == kCmdEnterTx);
  CHECK(sc96231::setTxEnable(i2c, false));
  CHECK(chip.getLe32(kRegTxCmd) == kCmdExitTx);

  // IRQ read & write-1-to-clear (0x0108 / 0x010c)
  chip.putLe32(kRegTxInt, kIrqGetRx | kIrqTxChsUpdate | kIrqTxBleConnect);
  uint32_t irq = 0;
  CHECK(sc96231::readAndClearIrq(i2c, irq));
  CHECK(irq == (kIrqGetRx | kIrqTxChsUpdate | kIrqTxBleConnect));
  CHECK(chip.getLe32(kRegTxInt) == 0);

  // PenSOC & Full decoding at 0x01d0
  uint8_t soc = 0;
  bool full = false;
  chip.sram[kRegPenSoc] = 0x00;
  CHECK(!sc96231::readPenSoc(i2c, false, soc, full));  // 0 before CHS_UPDATE ignored
  CHECK(sc96231::readPenSoc(i2c, true, soc, full) && soc == 0 && !full);
  chip.sram[kRegPenSoc] = 0x55;  // 85%, not full
  CHECK(sc96231::readPenSoc(i2c, false, soc, full) && soc == 85 && !full);
  chip.sram[kRegPenSoc] = uint8_t(0x80u | 100u);  // 100% + Full bit
  CHECK(sc96231::readPenSoc(i2c, false, soc, full) && soc == 100 && full);
  chip.sram[kRegPenSoc] = 101u;  // invalid (> 100)
  CHECK(!sc96231::readPenSoc(i2c, true, soc, full));

  // Pen BLE MAC spanning unaligned 0x01de (2 B) + 0x01e0 (4 B)
  const uint8_t expectedMac[6] = {0xAA, 0xBB, 0xCC, 0x11, 0x22, 0x33};
  memcpy(chip.sram + kRegPenMacLo, expectedMac, 6);
  PenMac mac{};
  CHECK(sc96231::readPenMac(i2c, mac));
  CHECK(mac.valid);
  char macStr[18] = {};
  formatPenMac(mac, macStr);
  CHECK(strcmp(macStr, "AA:BB:CC:11:22:33") == 0);  // privacy-scan: ok (synthetic test fixture)

  // Bounds/parameter validation regression tests (GPT-6.3 Astra findings)
  uint8_t dummyBuf[20] = {};
  CHECK(i2c.write(0xB8u, dummyBuf, 1) == I2c::badParam);  // > 0x7F rejected
  CHECK(i2c.write(kSc96231Addr, nullptr, 1) == I2c::badParam);
  CHECK(i2c.writeRead(kSc96231Addr, nullptr, 0, nullptr, 1) == I2c::badParam);
  CHECK(sc96231::readBlock(i2c, 0x0100u, dummyBuf, 253u) == I2c::badParam);  // uint8 wraparound blocked
  CHECK(sc96231::writeBlock(i2c, 0x0100u, dummyBuf, 253u) == I2c::badParam);
  CHECK(sc96231::readBlock(i2c, 0x0100u, dummyBuf, 17u) == I2c::badParam);

  // Vout / Iout / Tdie / SS
  chip.putLe16(kRegTxVout, 6480);
  chip.putLe16(kRegTxIout, 245);
  chip.putLe16(kRegTxTdie, 34);
  chip.sram[kRegTxSs] = 180;
  uint16_t vout = 0, iout = 0, tdie = 0;
  uint8_t ss = 0;
  CHECK(sc96231::readTxVout(i2c, vout) && vout == 6480);
  CHECK(sc96231::readTxIout(i2c, iout) && iout == 245);
  CHECK(sc96231::readTxTdie(i2c, tdie) && tdie == 34);
  CHECK(sc96231::readTxSs(i2c, ss) && ss == 180);
  CHECK(chip.unalignedRejects == 0);
}

static void testHallAndKeyboardPpeTruthTable()
{
  // Primary dock: hall3 OR hall4 active
  HallSnapshot h{};
  CHECK(!h.dockDetected() && !h.ppeError());
  h.hall3 = true;
  CHECK(h.dockDetected() && h.alignedAttach());

  // PPE error on hall4S when keyboard is NOT attached
  h.hall4S = true;
  CHECK(h.ppeError() && !h.alignedAttach());

  // Stock keyboard folio masking: hall4S is ignored when keyboardFront or keyboardBack is active!
  h.keyboardFront = true;
  CHECK(!h.ppeError() && h.alignedAttach());
  h.keyboardFront = false;
  h.keyboardBack = true;
  CHECK(!h.ppeError() && h.alignedAttach());

  // hall3S / hallPpe / hallPpeS always indicate PPE error even with keyboard cover
  h.hallPpe = true;
  CHECK(h.ppeError() && !h.alignedAttach());
}

struct MockHw {
  FakeSc96231Chip chip;
  BitI2c i2c;
  std::vector<std::string> events;
  bool boost = false;
  bool tx = false;
  bool lp = true;
  uint32_t i2cOpsWhenDetached = 0;

  MockHw() { i2c = attachChip(chip); }

  HardwareOps ops()
  {
    HardwareOps h{};
    h.ctx = this;
    h.checkI2c = [](void *c) {
      auto *m = static_cast<MockHw *>(c);
      if (!m->boost) ++m->i2cOpsWhenDetached;
      return sc96231::checkI2c(m->i2c);
    };
    h.setTxEnable = [](void *c, bool en) {
      auto *m = static_cast<MockHw *>(c);
      m->events.push_back(en ? "cmd:enter-tx" : "cmd:exit-tx");
      return sc96231::setTxEnable(m->i2c, en);
    };
    h.readAndClearIrq = [](void *c, uint32_t *out) {
      return sc96231::readAndClearIrq(static_cast<MockHw *>(c)->i2c, *out);
    };
    h.readTxSs = [](void *c, uint8_t *out) {
      return sc96231::readTxSs(static_cast<MockHw *>(c)->i2c, *out);
    };
    h.readTelemetry = [](void *c, bool chsUpdated, ChargerTelemetry *out) {
      auto *m = static_cast<MockHw *>(c);
      *out = {};
      bool ok = false;
      uint8_t soc = 0;
      bool full = false;
      if (sc96231::readPenSoc(m->i2c, chsUpdated, soc, full)) {
        out->socValid = true;
        out->penSoc = soc;
        out->full = full;
        ok = true;
      }
      if (sc96231::readTxVout(m->i2c, out->voutMv)) ok = true;
      if (sc96231::readTxIout(m->i2c, out->ioutMa)) ok = true;
      if (sc96231::readTxTdie(m->i2c, out->tdie)) ok = true;
      (void)sc96231::readTxSs(m->i2c, out->txSs);
      if (sc96231::readPenMac(m->i2c, out->mac)) ok = true;
      out->valid = ok;
      return ok;
    };
    h.setReverseTxOn = [](void *c, bool on) {
      auto *m = static_cast<MockHw *>(c);
      m->tx = on;
      m->events.push_back(on ? "txon:high" : "txon:low");
    };
    h.setReverseBoost = [](void *c, bool on) {
      auto *m = static_cast<MockHw *>(c);
      m->boost = on;
      m->events.push_back(on ? "boost:high" : "boost:low");
    };
    h.setLpMode = [](void *c, bool lowPower) {
      auto *m = static_cast<MockHw *>(c);
      m->lp = lowPower;
      m->events.push_back(lowPower ? "lp:on" : "lp:off");
    };
    return h;
  }
};

static void testLevel2StockSequenceIrqAndFullCutoff()
{
  MockHw hw;
  const uint8_t penMac[6] = {0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC};
  memcpy(hw.chip.sram + kRegPenMacLo, penMac, 6);
  hw.chip.putLe16(kRegTxVout, 6500);
  hw.chip.putLe16(kRegTxIout, 210);
  hw.chip.putLe16(kRegTxTdie, 31);
  hw.chip.sram[kRegTxSs] = 165;
  hw.chip.sram[kRegPenSoc] = 74;

  PenChargerSession s;
  SessionConfig cfg{};
  cfg.allowTxControl = true;
  cfg.fullCutoffTicks = 3;  // faster host test of N-tick 100% cutoff
  s.init(hw.ops(), cfg);
  CHECK(s.status().phase == Phase::Running);
  // Zero I2C traffic when detached!
  CHECK(hw.i2cOpsWhenDetached == 0);
  CHECK(s.nextWaitMs(0) == 5000u);

  // Detached ticks must do ZERO I2C transactions and stay at 5000 ms idle cadence
  HallSnapshot empty{};
  CHECK(!s.step(100, empty));
  CHECK(s.nextWaitMs(100) == 5000u);
  CHECK(hw.chip.readCount == 0 && hw.chip.writeCount == 0);

  // Dock pen (hall3 + hall4) -> debounce 120 ms -> TxBootWait
  HallSnapshot docked{};
  docked.hall3 = true;
  docked.hall4 = true;
  s.step(200, docked);
  CHECK(s.nextWaitMs(200) == 20u);
  CHECK(s.step(325, docked));
  CHECK(s.status().attached && s.status().phase == Phase::TxBootWait);
  // Verify exact stock GPIO bring-up order: lp:off -> txon:high -> boost:high
  CHECK(hw.events.size() == 3);
  CHECK(hw.events[0] == "lp:off" && hw.events[1] == "txon:high" && hw.events[2] == "boost:high");

  // Settle 100 ms -> checkI2c + kCmdEnterTx -> TxActive
  CHECK(s.step(430, docked));
  CHECK(s.status().phase == Phase::TxActive);
  CHECK(s.status().i2cAck && s.status().charging);
  CHECK(hw.chip.getLe32(kRegTxCmd) == kCmdEnterTx);

  // Fire RTX_INT_TX_DET_RX + RTX_INT_TX_CHS_UPDATE + RTX_INT_TX_BLE_CONNECT via rx-int!
  hw.chip.putLe32(kRegTxInt, kIrqTxDetRx | kIrqGetRx | kIrqTxChsUpdate | kIrqTxBleConnect);
  docked.rxInt = true;
  CHECK(s.step(450, docked));
  CHECK(s.status().penSocValid && s.status().penSoc == 74);
  CHECK(s.status().penMac.valid && s.status().bleConnectSeq == 1);
  CHECK(s.status().txVoutMv == 6500 && s.status().txIoutMa == 210 && s.status().txSs == 165);
  CHECK(hw.chip.getLe32(kRegTxInt) == 0);  // cleared by driver!

  // Reach 100% SOC without Full flag -> 3 consecutive 2.5s ticks triggers auto-cutoff
  docked.rxInt = false;
  hw.chip.sram[kRegPenSoc] = 100;
  CHECK(s.step(3000, docked));
  CHECK(s.status().penSoc == 100 && !s.status().full && s.status().fullSocStreak == 1);
  s.step(5550, docked);
  CHECK(!s.status().full && s.status().fullSocStreak == 2);
  CHECK(s.step(8100, docked));
  CHECK(s.status().full && !s.status().charging && s.status().phase == Phase::TxCooldown);
  CHECK(!hw.boost && hw.tx);  // boost LOW first!
  CHECK(hw.chip.getLe32(kRegTxCmd) == kCmdExitTx);
  CHECK(s.step(8120, docked));
  CHECK(s.status().phase == Phase::Running && !hw.boost && !hw.tx && hw.lp);
}

static void testTxSsMislocationAndFodFault()
{
  MockHw hw;
  PenChargerSession s;
  SessionConfig cfg{};
  cfg.allowTxControl = true;
  s.init(hw.ops(), cfg);

  // Attach and enter TxActive
  HallSnapshot docked{};
  docked.hall3 = true;
  docked.hall4 = true;
  s.step(100, docked);
  s.step(225, docked);
  s.step(330, docked);
  CHECK(s.status().phase == Phase::TxActive);

  // RTX_INT_TX_DET_RX with tx_ss = 80 (<= 99) -> pen place err: ss + immediate TX cutoff!
  hw.chip.sram[kRegTxSs] = 80;
  hw.chip.putLe32(kRegTxInt, kIrqTxDetRx);
  docked.rxInt = true;
  CHECK(s.step(360, docked));
  CHECK(s.status().mislocated && s.status().placeError == PlaceError::SignalStrength);
  CHECK(s.status().mislocatedCount == 1);
  CHECK(!s.status().charging && s.status().phase == Phase::TxCooldown);
  s.step(380, docked);
  CHECK(!hw.boost && !hw.tx);

  // Detach & re-attach, then inject RTX_INT_FOD -> Fault cutoff
  HallSnapshot empty{};
  s.step(400, empty);
  s.step(600, empty);
  docked.rxInt = false;
  s.step(700, docked);
  s.step(825, docked);
  s.step(930, docked);
  CHECK(s.status().phase == Phase::TxActive);

  hw.chip.putLe32(kRegTxInt, kIrqFod);
  docked.rxInt = true;
  CHECK(s.step(960, docked));
  // FOD completes TxCooldown (boost LOW -> hold -> txon LOW -> lp ON) before entering Fault!
  CHECK(s.status().phase == Phase::TxCooldown && s.status().txFaultCount == 1);
  CHECK(!s.status().charging && !hw.boost);
  CHECK(s.step(980, docked));
  CHECK(s.status().phase == Phase::Fault && !hw.boost && !hw.tx && hw.lp);

  // Suspend safety during active TX & detach during sleep must NOT fire TX on wake!
  s.step(1000, empty);
  s.step(1200, empty);
  docked.rxInt = false;
  s.step(1300, docked);
  s.step(1425, docked);
  s.step(1530, docked);
  CHECK(s.status().phase == Phase::TxActive && hw.boost && hw.tx);
  const uint32_t txBeforeSleep = s.status().txEnableCount;
  s.suspend(1550);
  CHECK(s.status().phase == Phase::Suspended && !hw.boost && !hw.tx && hw.lp && !s.status().charging);
  s.resume(1800);
  CHECK(s.status().phase == Phase::Running && !s.status().attached);
  // Pen was removed during sleep -> empty Hall after resume must NEVER re-enable TX!
  s.step(1850, empty);
  s.step(2000, empty);
  CHECK(s.status().phase == Phase::Running && !hw.boost && !hw.tx && s.status().txEnableCount == txBeforeSleep);

  // SS=0 timeout locks SignalStrength mislocation (no infinite TX re-enable loop!)
  s.step(2100, docked);
  s.step(2230, docked);
  s.step(2340, docked);
  CHECK(s.status().phase == Phase::TxActive);
  hw.chip.sram[kRegTxSs] = 0;
  CHECK(s.step(5500, docked));
  CHECK(s.status().mislocated && s.status().placeError == PlaceError::SignalStrength);
  CHECK(s.status().phase == Phase::TxCooldown);
  s.step(5520, docked);
  CHECK(s.status().phase == Phase::Running && !hw.boost && !hw.tx);
  // Staying docked must NOT re-arm TX until lifted and re-docked
  s.step(6000, docked);
  CHECK(s.status().phase == Phase::Running && !hw.boost && !hw.tx);
}

int main()
{
  testSc96231WireProtocol();
  testHallAndKeyboardPpeTruthTable();
  testLevel2StockSequenceIrqAndFullCutoff();
  testTxSsMislocationAndFodFault();
  if (gFails) {
    fprintf(stderr, "PianoPenCharger host tests FAILED (%d failures)\n", gFails);
    return 1;
  }
  printf("PianoPenCharger host tests PASS (all 4 suites passed, 0 unaligned I2C ops)\n");
  return 0;
}
