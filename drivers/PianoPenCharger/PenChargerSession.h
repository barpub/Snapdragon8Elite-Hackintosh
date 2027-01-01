// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pure, non-blocking state machine for PianoPenCharger on Xiaomi Pad 8 Pro
// (SM8750 + SouthChip SC96231 + dual stylus Hall sensors).
// Zero IOKit/OS dependencies so all attach, mislocation, debounce, TX-power
// sequencing, and suspend/resume transitions run deterministically in host tests.
//
// Publishes the exact PenCharger IOKit dictionary contract consumed by
// PianoPencilBanner and Cui-Tianfu/PencilBanner:
//   Attached, Mislocated, MislocatedCount, Charging, Full, PenSOC.
#ifndef PIANO_PEN_CHARGER_SESSION_H
#define PIANO_PEN_CHARGER_SESSION_H
#include "Sc96231.h"
#include <stdint.h>

namespace pianopencharger {

enum class Phase : uint8_t {
  Idle,
  Survey,
  Running,
  TxBoostLead,
  TxActive,
  TxCooldown,
  Suspended,
  Fault,
};

inline const char *phaseName(Phase p)
{
  switch (p) {
  case Phase::Idle: return "idle";
  case Phase::Survey: return "survey";
  case Phase::Running: return "running";
  case Phase::TxBoostLead: return "tx-boost-lead";
  case Phase::TxActive: return "tx-active";
  case Phase::TxCooldown: return "tx-cooldown";
  case Phase::Suspended: return "suspended";
  case Phase::Fault: return "fault";
  }
  return "unknown";
}

struct SessionConfig {
  bool allowTxControl = false;           // false at level 1 (read-only survey + Hall detection)
  uint32_t attachDebounceMs = 120u;      // both Hall3 & Hall4 sustained -> Attached
  uint32_t mislocatedDebounceMs = 240u;  // single-Hall/PPE sustained -> Mislocated
  uint32_t detachDebounceMs = 160u;      // all Halls clear -> Detached
  uint32_t mislocatedCooldownMs = 1500u; // suppress repeat MislocatedCount bumps during wobble
  uint32_t boostLeadMs = 20u;            // reverse-boost HIGH before reverse-txon active
  uint32_t txOffHoldMs = 10u;            // reverse-txon inactive before reverse-boost LOW
};

struct HardwareOps {
  void *ctx = nullptr;
  bool (*probeI2c)(void *ctx) = nullptr;
  bool (*readTelemetry)(void *ctx, ChargerTelemetry *out) = nullptr;
  void (*setReverseBoost)(void *ctx, bool on) = nullptr;
  void (*setReverseTxOn)(void *ctx, bool on) = nullptr; // logical ON (driver applies active-low)
  void (*setLpMode)(void *ctx, bool lowPower) = nullptr;
};

// Published directly as the IORegistry "PenCharger" dictionary.
struct PenChargerStatus {
  Phase phase = Phase::Idle;
  bool i2cAck = false;
  bool attached = false;
  bool mislocated = false;
  uint32_t mislocatedCount = 0;
  bool charging = false;
  bool full = false;
  uint8_t penSoc = 0;   // 0 = unknown, 1..100 = percentage
  uint32_t hallMask = 0;
  bool txBoostOn = false;
  bool txOn = false;
  bool lpMode = true;
  uint32_t attachTransitions = 0;
  uint32_t txEnableCount = 0;
  uint32_t txFaultCount = 0;
};

class PenChargerSession {
 public:
  void init(const HardwareOps &hw, const SessionConfig &cfg = {})
  {
    hw_ = hw;
    cfg_ = cfg;
    st_ = {};
    resetDebounce();
    lastMislocatedBumpMs_ = 0;
    txStageSinceMs_ = 0;
    txArmedForAttach_ = false;
    st_.phase = cfg_.allowTxControl ? Phase::Running : Phase::Survey;
    st_.lpMode = true;
    if (hw_.probeI2c) st_.i2cAck = hw_.probeI2c(hw_.ctx);
  }

  const PenChargerStatus &status() const { return st_; }

  // Feed a new Hall GPIO sample at monotonic time nowMs. Returns true if any
  // banner-visible PenCharger field changed.
  bool step(uint64_t nowMs, const HallSnapshot &hall)
  {
    const bool prevAttached = st_.attached;
    const bool prevMislocated = st_.mislocated;
    const uint32_t prevMisCount = st_.mislocatedCount;
    const bool prevCharging = st_.charging;
    const bool prevFull = st_.full;
    const uint8_t prevSoc = st_.penSoc;

    st_.hallMask = hall.mask();
    if (st_.phase == Phase::Suspended) return false;

    updateHallState(nowMs, hall);
    updateTxState(nowMs);
    updateTelemetry();

    return prevAttached != st_.attached ||
           prevMislocated != st_.mislocated ||
           prevMisCount != st_.mislocatedCount ||
           prevCharging != st_.charging ||
           prevFull != st_.full ||
           prevSoc != st_.penSoc;
  }

  void suspend(uint64_t nowMs)
  {
    if (st_.phase == Phase::Suspended) return;
    forceTxOffNow();
    st_.charging = false;
    st_.phase = Phase::Suspended;
    txStageSinceMs_ = nowMs;
  }

  void resume(uint64_t nowMs)
  {
    if (st_.phase != Phase::Suspended) return;
    resetDebounce();
    st_.phase = cfg_.allowTxControl ? Phase::Running : Phase::Survey;
    txStageSinceMs_ = nowMs;
    if (hw_.probeI2c) st_.i2cAck = hw_.probeI2c(hw_.ctx);
  }

  // Re-probe SC96231 ACK on demand (read-only).
  bool reprobeI2c()
  {
    if (hw_.probeI2c) st_.i2cAck = hw_.probeI2c(hw_.ctx);
    return st_.i2cAck;
  }

 private:
  void resetDebounce()
  {
    alignedSinceMs_ = 0;
    mislocatedSinceMs_ = 0;
    clearSinceMs_ = 0;
    trackingAligned_ = false;
    trackingMislocated_ = false;
    trackingClear_ = false;
  }

  void updateHallState(uint64_t nowMs, const HallSnapshot &hall)
  {
    if (hall.alignedAttach()) {
      trackingMislocated_ = false;
      trackingClear_ = false;
      if (!trackingAligned_) {
        trackingAligned_ = true;
        alignedSinceMs_ = nowMs;
      }
      if (nowMs - alignedSinceMs_ >= cfg_.attachDebounceMs) {
        if (!st_.attached) {
          st_.attached = true;
          ++st_.attachTransitions;
          txArmedForAttach_ = true;
        }
        st_.mislocated = false;
      }
      return;
    }

    if (hall.partialOrMislocated()) {
      trackingAligned_ = false;
      trackingClear_ = false;
      if (!trackingMislocated_) {
        trackingMislocated_ = true;
        mislocatedSinceMs_ = nowMs;
      }
      if (nowMs - mislocatedSinceMs_ >= cfg_.mislocatedDebounceMs) {
        const bool newlyMislocated = !st_.mislocated;
        st_.mislocated = true;
        // Stop TX immediately while misaligned.
        if (st_.attached) {
          st_.attached = false;
          st_.charging = false;
          st_.full = false;
        }
        if (newlyMislocated &&
            (lastMislocatedBumpMs_ == 0 || nowMs - lastMislocatedBumpMs_ >= cfg_.mislocatedCooldownMs)) {
          ++st_.mislocatedCount;
          lastMislocatedBumpMs_ = nowMs;
        }
      }
      return;
    }

    // All Hall sensors inactive -> debounce detach.
    trackingAligned_ = false;
    trackingMislocated_ = false;
    if (!trackingClear_) {
      trackingClear_ = true;
      clearSinceMs_ = nowMs;
    }
    if (nowMs - clearSinceMs_ >= cfg_.detachDebounceMs) {
      st_.attached = false;
      st_.mislocated = false;
      st_.charging = false;
      st_.full = false;
      st_.penSoc = 0;
      txArmedForAttach_ = false;
    }
  }

  void updateTxState(uint64_t nowMs)
  {
    if (!cfg_.allowTxControl) {
      // Level 1: never touch output GPIOs.
      st_.phase = Phase::Survey;
      return;
    }

    const bool wantTx = st_.attached && !st_.mislocated && !st_.full && st_.i2cAck && txArmedForAttach_;

    switch (st_.phase) {
    case Phase::Running:
      if (wantTx) {
        setLp(false);
        setBoost(true);
        st_.phase = Phase::TxBoostLead;
        txStageSinceMs_ = nowMs;
      }
      break;

    case Phase::TxBoostLead:
      if (!wantTx) {
        setTx(false);
        setBoost(false);
        setLp(true);
        st_.charging = false;
        st_.phase = Phase::Running;
      } else if (nowMs - txStageSinceMs_ >= cfg_.boostLeadMs) {
        setTx(true);
        ++st_.txEnableCount;
        st_.charging = true;
        st_.phase = Phase::TxActive;
        txStageSinceMs_ = nowMs;
      }
      break;

    case Phase::TxActive:
      if (!wantTx) {
        setTx(false);
        st_.charging = false;
        st_.phase = Phase::TxCooldown;
        txStageSinceMs_ = nowMs;
      }
      break;

    case Phase::TxCooldown:
      if (nowMs - txStageSinceMs_ >= cfg_.txOffHoldMs) {
        setBoost(false);
        setLp(true);
        st_.phase = Phase::Running;
      }
      break;

    case Phase::Fault:
      if (!st_.attached) {
        st_.phase = Phase::Running;
      }
      break;

    default:
      break;
    }
  }

  void updateTelemetry()
  {
    if (!st_.attached || !hw_.readTelemetry) return;
    ChargerTelemetry t{};
    if (!hw_.readTelemetry(hw_.ctx, &t) || !t.valid) return;

    if (t.fault) {
      ++st_.txFaultCount;
      txArmedForAttach_ = false;
      forceTxOffNow();
      st_.charging = false;
      if (cfg_.allowTxControl) st_.phase = Phase::Fault;
      return;
    }

    st_.penSoc = (t.penSoc >= 1 && t.penSoc <= 100) ? t.penSoc : 0;
    st_.full = t.full || (st_.penSoc == 100);
    if (st_.full) {
      st_.charging = false;
    } else {
      st_.charging = t.charging || st_.txOn;
    }
  }

  void forceTxOffNow()
  {
    if (!cfg_.allowTxControl) return;
    setTx(false);
    setBoost(false);
    setLp(true);
  }

  void setBoost(bool on)
  {
    if (st_.txBoostOn == on) return;
    st_.txBoostOn = on;
    if (hw_.setReverseBoost) hw_.setReverseBoost(hw_.ctx, on);
  }

  void setTx(bool on)
  {
    if (st_.txOn == on) return;
    st_.txOn = on;
    if (hw_.setReverseTxOn) hw_.setReverseTxOn(hw_.ctx, on);
  }

  void setLp(bool lowPower)
  {
    if (st_.lpMode == lowPower) return;
    st_.lpMode = lowPower;
    if (hw_.setLpMode) hw_.setLpMode(hw_.ctx, lowPower);
  }

  HardwareOps hw_{};
  SessionConfig cfg_{};
  PenChargerStatus st_{};

  uint64_t alignedSinceMs_ = 0;
  uint64_t mislocatedSinceMs_ = 0;
  uint64_t clearSinceMs_ = 0;
  uint64_t lastMislocatedBumpMs_ = 0;
  uint64_t txStageSinceMs_ = 0;
  bool trackingAligned_ = false;
  bool trackingMislocated_ = false;
  bool trackingClear_ = false;
  bool txArmedForAttach_ = false;
};

}  // namespace pianopencharger
#endif
