// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host unit tests for PianoPenCharger (BitI2c, Sc96231 hardware model, and
// PenChargerSession dual-Hall attach/mislocation/TX-power/suspend state machine).
#include "BitI2c.h"
#include "PenChargerSession.h"
#include <stdio.h>
#include <stdlib.h>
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

// Synthetic bit-level I2C target matching SouthChip SC96231 at 0x38.
struct FakeI2cBus {
  bool sdaMaster = true;
  bool sclMaster = true;
  bool sdaSlave = true;
  bool lastSda = true;
  bool lastScl = true;
  uint8_t targetAddr = kSc96231Addr;
  bool ackEnabled = true;

  enum class State { Idle, Addr, DataRead, Ack } state = State::Idle;
  uint8_t shift = 0;
  int bitCount = 0;
  uint8_t readByteVal = 0x5A;

  bool sdaLevel() const { return sdaMaster && sdaSlave; }
  bool sclLevel() const { return sclMaster; }

  void update()
  {
    const bool sda = sdaLevel();
    const bool scl = sclLevel();
    // START: SDA falls while SCL is high
    if (lastScl && scl && lastSda && !sda) {
      state = State::Addr;
      shift = 0;
      bitCount = 0;
      sdaSlave = true;
    } else if (lastScl && scl && !lastSda && sda) {
      // STOP: SDA rises while SCL is high
      state = State::Idle;
      sdaSlave = true;
    } else if (!lastScl && scl) {
      // Rising edge of SCL: sample SDA
      if (state == State::Addr) {
        if (bitCount < 8) {
          shift = uint8_t((shift << 1) | (sda ? 1 : 0));
          ++bitCount;
        }
      }
    } else if (lastScl && !scl) {
      // Falling edge of SCL: drive ACK or data
      if (state == State::Addr && bitCount == 8) {
        const uint8_t addr = shift >> 1;
        const bool isRead = (shift & 1) != 0;
        if (ackEnabled && addr == targetAddr) {
          sdaSlave = false;  // ACK
          state = isRead ? State::DataRead : State::Ack;
          bitCount = 0;
        } else {
          sdaSlave = true;
          state = State::Idle;
        }
      } else if (state == State::DataRead) {
        if (bitCount == 0) {
          sdaSlave = ((readByteVal >> 7) & 1) != 0;
          ++bitCount;
        } else if (bitCount < 8) {
          sdaSlave = ((readByteVal >> (7 - bitCount)) & 1) != 0;
          ++bitCount;
        } else {
          sdaSlave = true;  // release for master NACK
          state = State::Idle;
        }
      } else {
        sdaSlave = true;
      }
    }
    lastSda = sdaLevel();
    lastScl = sclLevel();
  }
};

static void testBitI2cProbe()
{
  FakeI2cBus bus;
  LineIo io{};
  io.ctx = &bus;
  io.sda = [](void *c, bool rel) {
    auto *b = static_cast<FakeI2cBus *>(c);
    b->sdaMaster = rel;
    b->update();
  };
  io.scl = [](void *c, bool rel) {
    auto *b = static_cast<FakeI2cBus *>(c);
    b->sclMaster = rel;
    b->update();
  };
  io.readSda = [](void *c) { return static_cast<FakeI2cBus *>(c)->sdaLevel(); };
  io.readScl = [](void *c) { return static_cast<FakeI2cBus *>(c)->sclLevel(); };
  io.delayUs = [](void *, unsigned) {};

  BitI2c i2c;
  i2c.configure(io, 5, 100);
  CHECK(i2c.probe(kSc96231Addr) == I2c::ok);
  CHECK(i2c.probe(0x39u) == I2c::nackAddress);

  bus.ackEnabled = false;
  CHECK(i2c.probe(kSc96231Addr) == I2c::nackAddress);
}

struct MockHw {
  bool i2cAck = true;
  ChargerTelemetry telemetry{};
  std::vector<std::string> events;
  bool boost = false;
  bool tx = false;
  bool lp = true;

  HardwareOps ops()
  {
    HardwareOps h{};
    h.ctx = this;
    h.probeI2c = [](void *c) { return static_cast<MockHw *>(c)->i2cAck; };
    h.readTelemetry = [](void *c, ChargerTelemetry *out) {
      *out = static_cast<MockHw *>(c)->telemetry;
      return out->valid;
    };
    h.setReverseBoost = [](void *c, bool on) {
      auto *m = static_cast<MockHw *>(c);
      m->boost = on;
      m->events.push_back(on ? "boost:on" : "boost:off");
    };
    h.setReverseTxOn = [](void *c, bool on) {
      auto *m = static_cast<MockHw *>(c);
      m->tx = on;
      m->events.push_back(on ? "tx:on" : "tx:off");
    };
    h.setLpMode = [](void *c, bool lowPower) {
      auto *m = static_cast<MockHw *>(c);
      m->lp = lowPower;
      m->events.push_back(lowPower ? "lp:on" : "lp:off");
    };
    return h;
  }
};

static void testLevel1SurveyAndHallAttachMislocated()
{
  MockHw hw;
  PenChargerSession s;
  SessionConfig cfg{};
  cfg.allowTxControl = false;  // Level 1: read-only
  s.init(hw.ops(), cfg);
  CHECK(s.status().phase == Phase::Survey);
  CHECK(s.status().i2cAck);
  CHECK(!s.status().attached);

  // Brief 50 ms glitch must not trigger attach
  HallSnapshot aligned{};
  aligned.hall3 = true;
  aligned.hall4 = true;
  CHECK(!s.step(100, aligned));
  CHECK(!s.step(150, aligned));
  CHECK(!s.status().attached);

  // Sustained >= 120 ms triggers attached
  CHECK(s.step(225, aligned));
  CHECK(s.status().attached);
  CHECK(!s.status().mislocated);
  CHECK(s.status().attachTransitions == 1);
  // Zero output GPIO writes at level 1!
  CHECK(hw.events.empty());

  // Shift to single-Hall -> mislocated after 240 ms debounce
  HallSnapshot offset{};
  offset.hall3 = true;
  CHECK(!s.step(300, offset));
  CHECK(!s.step(500, offset));
  CHECK(s.step(550, offset));
  CHECK(!s.status().attached);
  CHECK(s.status().mislocated);
  CHECK(s.status().mislocatedCount == 1);
  CHECK(hw.events.empty());

  // Re-align -> clears mislocated and attaches cleanly
  CHECK(!s.step(600, aligned));
  CHECK(s.step(730, aligned));
  CHECK(s.status().attached);
  CHECK(!s.status().mislocated);
  CHECK(s.status().attachTransitions == 2);

  // Clean detach after 160 ms
  HallSnapshot empty{};
  CHECK(!s.step(800, empty));
  CHECK(s.step(970, empty));
  CHECK(!s.status().attached);
  CHECK(!s.status().mislocated);
  CHECK(hw.events.empty());
}

static void testLevel2TxSequencingAndSuspendSafety()
{
  MockHw hw;
  PenChargerSession s;
  SessionConfig cfg{};
  cfg.allowTxControl = true;
  s.init(hw.ops(), cfg);
  CHECK(s.status().phase == Phase::Running);

  HallSnapshot aligned{};
  aligned.hall3 = true;
  aligned.hall4 = true;

  // Attach at t=100..220 -> enters TxBoostLead (lp off, boost on, tx still off!)
  s.step(100, aligned);
  CHECK(s.step(220, aligned));
  CHECK(s.status().attached);
  CHECK(s.status().phase == Phase::TxBoostLead);
  CHECK(hw.boost && !hw.tx && !hw.lp);

  // After boostLeadMs (20 ms) -> tx turns on, charging=true
  CHECK(s.step(245, aligned));
  CHECK(s.status().phase == Phase::TxActive);
  CHECK(hw.boost && hw.tx && s.status().charging);
  CHECK(s.status().txEnableCount == 1);
  CHECK(hw.events.size() == 3);
  CHECK(hw.events[0] == "lp:off" && hw.events[1] == "boost:on" && hw.events[2] == "tx:on");

  // Telemetry reports 78% SOC
  hw.telemetry = {true, true, false, false, 78, 5200, 320};
  CHECK(s.step(300, aligned));
  CHECK(s.status().penSoc == 78 && s.status().charging && !s.status().full);

  // Telemetry reaches 100% -> Full=true, stops TX cleanly (tx off -> cooldown -> boost off -> lp on)
  hw.telemetry.penSoc = 100;
  hw.telemetry.full = true;
  CHECK(s.step(400, aligned));
  CHECK(s.status().full && !s.status().charging);
  s.step(405, aligned);
  CHECK(s.status().phase == Phase::TxCooldown);
  CHECK(!hw.tx && hw.boost);
  s.step(420, aligned);
  CHECK(s.status().phase == Phase::Running);
  CHECK(!hw.tx && !hw.boost && hw.lp);

  // Re-attach while not full, then suspend -> immediate safe cutoff
  hw.telemetry = {true, true, false, false, 50, 5200, 300};
  HallSnapshot empty{};
  s.step(500, empty);
  s.step(700, empty);
  s.step(800, aligned);
  s.step(925, aligned);
  s.step(950, aligned);
  CHECK(hw.tx && hw.boost);
  s.suspend(960);
  CHECK(s.status().phase == Phase::Suspended);
  CHECK(!hw.tx && !hw.boost && hw.lp && !s.status().charging);

  s.resume(1200);
  CHECK(s.status().phase == Phase::Running);
}

static void testFaultCutoff()
{
  MockHw hw;
  PenChargerSession s;
  SessionConfig cfg{};
  cfg.allowTxControl = true;
  s.init(hw.ops(), cfg);

  HallSnapshot aligned{};
  aligned.hall3 = true;
  aligned.hall4 = true;
  s.step(100, aligned);
  s.step(225, aligned);
  s.step(250, aligned);
  CHECK(hw.tx && hw.boost);

  hw.telemetry = {true, false, false, true, 0, 0, 0};
  CHECK(s.step(280, aligned));
  CHECK(s.status().phase == Phase::Fault);
  CHECK(!hw.tx && !hw.boost && hw.lp && !s.status().charging);
  CHECK(s.status().txFaultCount == 1);
}

int main()
{
  testBitI2cProbe();
  testLevel1SurveyAndHallAttachMislocated();
  testLevel2TxSequencingAndSuspendSafety();
  testFaultCutoff();
  if (gFails) {
    fprintf(stderr, "PianoPenCharger host tests FAILED (%d failures)\n", gFails);
    return 1;
  }
  printf("PianoPenCharger host tests PASS (all suites passed)\n");
  return 0;
}
