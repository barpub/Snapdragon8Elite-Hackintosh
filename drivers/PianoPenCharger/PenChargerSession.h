// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pure, non-blocking state machine for PianoPenCharger on Xiaomi Pad 8 Pro
// (SM8750 + SouthChip SC96231 + 6 stylus Hall sensors + keyboard cover mask).
//
// Models stock sc96231_tx.ko + mca_wireless_revchg.ko behavior with zero IOKit
// dependencies so every transition (dual-Hall debounce, PPE mislocation,
// keyboard-cover Hall4S masking, external-boost TX bring-up, SC96231 IRQ
// handling, TX signal-strength mislocation, 18-tick 100% full cutoff, PenMAC
// BLE connect trigger, suspend/resume safety, and adaptive zero-idle polling)
// runs deterministically in host tests.
#ifndef PIANO_PEN_CHARGER_SESSION_H
#define PIANO_PEN_CHARGER_SESSION_H
#include "Sc96231.h"
#include <stdint.h>

namespace pianopencharger {

enum class Phase : uint8_t {
  Idle,
  Survey,
  Running,
  TxBootWait,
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
  case Phase::TxBootWait: return "tx-boot-wait";
  case Phase::TxActive: return "tx-active";
  case Phase::TxCooldown: return "tx-cooldown";
  case Phase::Suspended: return "suspended";
  case Phase::Fault: return "fault";
  }
  return "unknown";
}

struct SessionConfig {
  bool allowTxControl = false;           // false at level 1 (read-only survey + Hall detection)
  uint32_t attachDebounceMs = 120u;      // hall3/hall4 sustained -> Attached
  uint32_t mislocatedDebounceMs = 240u;  // PPE Hall sustained -> Mislocated
  uint32_t detachDebounceMs = 160u;      // all Halls clear -> Detached
  uint32_t mislocatedCooldownMs = 1500u; // suppress repeat MislocatedCount bumps during wobble
  uint32_t boostSettleMs = 100u;         // mca_wireless_rev_charge_config: msleep(100) after boost
  uint32_t txOffHoldMs = 10u;            // reverse-boost LOW before reverse-txon LOW
  uint32_t dataPollMs = kPenDataPollMs;  // 2500 ms pen telemetry cadence while TX active
  uint32_t idlePollMs = 5000u;           // fallback sleep when detached (IRQ wakes immediately)
  uint32_t ssTimeoutMs = 3000u;          // stock pen_place_err_check_work timeout (~3s)
  uint32_t fullCutoffTicks = kFullSocCutoffTicks;  // 18 consecutive ticks at 100% disables TX
};

struct HardwareOps {
  void *ctx = nullptr;
  // Low-level SC96231 operations (only invoked while powered / during explicit survey probe).
  bool (*checkI2c)(void *ctx) = nullptr;
  bool (*setTxEnable)(void *ctx, bool enable) = nullptr;
  bool (*readAndClearIrq)(void *ctx, uint32_t *statusOut) = nullptr;
  bool (*readTxSs)(void *ctx, uint8_t *ssOut) = nullptr;
  bool (*readTelemetry)(void *ctx, bool chsUpdated, ChargerTelemetry *out) = nullptr;
  // Verified external-boost GPIO controls (both HIGH = enabled, LOW = disabled).
  void (*setReverseTxOn)(void *ctx, bool on) = nullptr;
  void (*setReverseBoost)(void *ctx, bool on) = nullptr;
  void (*setLpMode)(void *ctx, bool lowPower) = nullptr;
};

// Published directly as the IORegistry "PenCharger" dictionary.
struct PenChargerStatus {
  Phase phase = Phase::Idle;
  bool i2cAck = false;
  bool attached = false;
  bool mislocated = false;
  PlaceError placeError = PlaceError::None;
  uint32_t mislocatedCount = 0;
  bool charging = false;
  bool full = false;
  uint8_t penSoc = 0;          // 0 = unknown, 1..100 = percentage
  bool penSocValid = false;
  PenMac penMac{};
  uint32_t bleConnectSeq = 0;  // increments when pen MAC is ready for magnetic BLE connect
  uint16_t txVoutMv = 0;
  uint16_t txIoutMa = 0;
  uint16_t txTdie = 0;
  uint8_t txSs = 0;
  uint32_t lastIrqMask = 0;
  uint32_t hallMask = 0;
  bool txBoostOn = false;
  bool txOn = false;
  bool lpMode = true;
  uint32_t attachTransitions = 0;
  uint32_t txEnableCount = 0;
  uint32_t txFaultCount = 0;
  uint32_t fullSocStreak = 0;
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
    lastDataPollMs_ = 0;
    txArmedForAttach_ = false;
    chsUpdated_ = false;
    rxDetected_ = false;
    macAnnouncedForAttach_ = false;
    st_.phase = cfg_.allowTxControl ? Phase::Running : Phase::Survey;
    st_.lpMode = true;
    // In Survey mode (level 1), run one non-destructive I2C check if chip is already awake.
    if (!cfg_.allowTxControl && hw_.checkI2c) {
      st_.i2cAck = hw_.checkI2c(hw_.ctx);
    }
  }

  const PenChargerStatus &status() const { return st_; }

  // Recommended sleep duration before the next step() call so the worker thread
  // stays near 0 wakeups/sec at rest while keeping debounce & TX sequencing crisp.
  uint32_t nextWaitMs(uint64_t nowMs) const
  {
    if (st_.phase == Phase::Suspended) return cfg_.idlePollMs;
    if (trackingAligned_ || trackingMislocated_ || trackingClear_) return 20u;
    if (st_.phase == Phase::TxBootWait || st_.phase == Phase::TxCooldown) return 20u;
    if (st_.phase == Phase::TxActive) {
      if (lastDataPollMs_ == 0 || nowMs < lastDataPollMs_) return 50u;
      const uint64_t elapsed = nowMs - lastDataPollMs_;
      if (elapsed >= cfg_.dataPollMs) return 20u;
      const uint64_t rem = cfg_.dataPollMs - elapsed;
      return rem > 2500u ? 2500u : uint32_t(rem);
    }
    return cfg_.idlePollMs;
  }

  // Feed a new Hall GPIO sample at monotonic time nowMs. Returns true if any
  // IORegistry-visible PenCharger field changed.
  bool step(uint64_t nowMs, const HallSnapshot &hall)
  {
    const PenChargerStatus prev = st_;
    st_.hallMask = hall.mask();
    if (st_.phase == Phase::Suspended) return false;

    updateHallState(nowMs, hall);
    updateTxState(nowMs, hall);

    return prev.attached != st_.attached ||
           prev.mislocated != st_.mislocated ||
           prev.placeError != st_.placeError ||
           prev.mislocatedCount != st_.mislocatedCount ||
           prev.charging != st_.charging ||
           prev.full != st_.full ||
           prev.penSoc != st_.penSoc ||
           prev.penSocValid != st_.penSocValid ||
           prev.penMac != st_.penMac ||
           prev.bleConnectSeq != st_.bleConnectSeq ||
           prev.phase != st_.phase ||
           prev.txVoutMv != st_.txVoutMv ||
           prev.txIoutMa != st_.txIoutMa ||
           prev.txSs != st_.txSs;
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

  void triggerMislocated(uint64_t nowMs, PlaceError reason)
  {
    const bool newlyMislocated = !st_.mislocated || st_.placeError != reason;
    st_.mislocated = true;
    st_.placeError = reason;
    st_.attached = false;
    st_.charging = false;
    st_.full = false;
    txArmedForAttach_ = false;
    if (newlyMislocated &&
        (lastMislocatedBumpMs_ == 0 || nowMs - lastMislocatedBumpMs_ >= cfg_.mislocatedCooldownMs)) {
      ++st_.mislocatedCount;
      lastMislocatedBumpMs_ = nowMs;
    }
  }

  void updateHallState(uint64_t nowMs, const HallSnapshot &hall)
  {
    // PPE error takes priority over dock detection (exact stock behavior).
    if (hall.ppeError()) {
      trackingAligned_ = false;
      trackingClear_ = false;
      if (!trackingMislocated_) {
        trackingMislocated_ = true;
        mislocatedSinceMs_ = nowMs;
      }
      if (nowMs - mislocatedSinceMs_ >= cfg_.mislocatedDebounceMs) {
        triggerMislocated(nowMs, PlaceError::Hall);
      }
      return;
    }

    if (hall.dockDetected()) {
      trackingMislocated_ = false;
      trackingClear_ = false;
      // If SS-based mislocation already tripped for this placement, stay mislocated
      // until the user lifts and re-docks the pen.
      if (st_.mislocated && st_.placeError == PlaceError::SignalStrength) return;

      if (!trackingAligned_) {
        trackingAligned_ = true;
        alignedSinceMs_ = nowMs;
      }
      if (nowMs - alignedSinceMs_ >= cfg_.attachDebounceMs) {
        if (!st_.attached) {
          st_.attached = true;
          st_.mislocated = false;
          st_.placeError = PlaceError::None;
          st_.full = false;
          st_.fullSocStreak = 0;
          chsUpdated_ = false;
          rxDetected_ = false;
          macAnnouncedForAttach_ = false;
          ++st_.attachTransitions;
          txArmedForAttach_ = true;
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
      st_.placeError = PlaceError::None;
      st_.charging = false;
      st_.full = false;
      st_.penSoc = 0;
      st_.penSocValid = false;
      st_.txVoutMv = 0;
      st_.txIoutMa = 0;
      st_.txTdie = 0;
      st_.txSs = 0;
      st_.fullSocStreak = 0;
      txArmedForAttach_ = false;
      chsUpdated_ = false;
      rxDetected_ = false;
      macAnnouncedForAttach_ = false;
    }
  }

  void updateTxState(uint64_t nowMs, const HallSnapshot &hall)
  {
    if (!cfg_.allowTxControl) {
      st_.phase = Phase::Survey;
      return;
    }

    const bool wantTx = st_.attached && !st_.mislocated && !st_.full && txArmedForAttach_;

    switch (st_.phase) {
    case Phase::Running:
      if (wantTx) {
        // Stock sc96231_set_external_boost_enable(1):
        //   1) reverse-txon HIGH (gpio14)
        //   2) reverse-boost HIGH (gpio120)
        //   3) settle 100 ms before I2C access
        setLp(false);
        setTx(true);
        setBoost(true);
        st_.phase = Phase::TxBootWait;
        txStageSinceMs_ = nowMs;
      }
      break;

    case Phase::TxBootWait:
      if (!wantTx) {
        beginCooldown(nowMs);
      } else if (nowMs - txStageSinceMs_ >= cfg_.boostSettleMs) {
        // SC96231 rail is up: verify I2C health and send kCmdEnterTx (0x00080000).
        const bool i2cOk = !hw_.checkI2c || hw_.checkI2c(hw_.ctx);
        st_.i2cAck = i2cOk;
        const bool cmdOk = i2cOk && (!hw_.setTxEnable || hw_.setTxEnable(hw_.ctx, true));
        if (!cmdOk) {
          ++st_.txFaultCount;
          txArmedForAttach_ = false;
          beginCooldown(nowMs);
          st_.phase = Phase::Fault;
          break;
        }
        ++st_.txEnableCount;
        st_.charging = true;
        st_.phase = Phase::TxActive;
        txStageSinceMs_ = nowMs;
        lastDataPollMs_ = nowMs;
      }
      break;

    case Phase::TxActive:
      if (!wantTx) {
        stopTxAndCooldown(nowMs);
        break;
      }
      serviceActiveTx(nowMs, hall);
      break;

    case Phase::TxCooldown:
      // Stock sc96231_set_external_boost_enable(0): boost LOW first, then txon LOW.
      if (nowMs - txStageSinceMs_ >= cfg_.txOffHoldMs) {
        setTx(false);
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

  void serviceActiveTx(uint64_t nowMs, const HallSnapshot &hall)
  {
    bool needDataRead = false;

    // 1. Handle SC96231 TX interrupt immediately when rx-int is asserted.
    if (hall.rxInt && hw_.readAndClearIrq) {
      uint32_t irq = 0;
      if (hw_.readAndClearIrq(hw_.ctx, &irq) && irq != 0) {
        st_.lastIrqMask = irq;
        if (irq & (kIrqFod | kIrqGetTx)) {
          ++st_.txFaultCount;
          txArmedForAttach_ = false;
          stopTxAndCooldown(nowMs);
          st_.phase = Phase::Fault;
          return;
        }
        if (irq & kIrqTxDetRx) {
          rxDetected_ = true;
          uint8_t ss = 0;
          if (hw_.readTxSs && hw_.readTxSs(hw_.ctx, &ss)) {
            st_.txSs = ss;
            if (ss < kTxSsMinValid) {
              triggerMislocated(nowMs, PlaceError::SignalStrength);
              stopTxAndCooldown(nowMs);
              return;
            }
          }
        }
        if (irq & kIrqGetRx) {
          rxDetected_ = true;
          st_.charging = true;
        }
        if (irq & kIrqTxChsUpdate) {
          chsUpdated_ = true;
          needDataRead = true;
        }
        if (irq & kIrqTxBleConnect) {
          needDataRead = true;
        }
        if (irq & kIrqTxConfig) {
          needDataRead = true;
        }
      }
    }

    // 2. Stock pen_place_err_check_work: if TX has been active for ssTimeoutMs
    //    and SS is still 0 (no RX coupling), report Hall placement error.
    if (!rxDetected_ && cfg_.ssTimeoutMs > 0 && nowMs - txStageSinceMs_ >= cfg_.ssTimeoutMs) {
      uint8_t ss = 0;
      if (hw_.readTxSs && hw_.readTxSs(hw_.ctx, &ss)) {
        st_.txSs = ss;
        if (ss == 0) {
          triggerMislocated(nowMs, PlaceError::Hall);
          stopTxAndCooldown(nowMs);
          return;
        }
        rxDetected_ = true;
      }
    }

    // 3. Periodic 2.5 s pen telemetry read (or immediate on CHS_UPDATE / BLE_CONNECT).
    if (!needDataRead && nowMs - lastDataPollMs_ >= cfg_.dataPollMs) {
      needDataRead = true;
    }
    if (!needDataRead || !hw_.readTelemetry) return;

    lastDataPollMs_ = nowMs;
    ChargerTelemetry t{};
    if (!hw_.readTelemetry(hw_.ctx, chsUpdated_, &t) || !t.valid) return;

    st_.txVoutMv = t.voutMv;
    st_.txIoutMa = t.ioutMa;
    st_.txTdie = t.tdie;
    if (t.txSs > 0) st_.txSs = t.txSs;

    if (t.mac.valid) {
      const bool macChanged = (st_.penMac != t.mac);
      st_.penMac = t.mac;
      if (macChanged || !macAnnouncedForAttach_) {
        macAnnouncedForAttach_ = true;
        ++st_.bleConnectSeq;
      }
    }

    if (t.socValid) {
      st_.penSoc = t.penSoc;
      st_.penSocValid = true;
    }

    // Stock mca_wireless_rev_pen_data_handle_work full-battery cutoff:
    //   - immediate cutoff when SC96231 Full bit (0x01d0 bit 7) is set
    //   - OR when pen_soc == 100 for 18 consecutive ticks
    bool shouldCutoffFull = t.full;
    if (!shouldCutoffFull) {
      if (t.socValid && t.penSoc == 100u) {
        ++st_.fullSocStreak;
        if (st_.fullSocStreak >= cfg_.fullCutoffTicks) {
          shouldCutoffFull = true;
        }
      } else {
        st_.fullSocStreak = 0;
      }
    }

    if (shouldCutoffFull) {
      st_.full = true;
      st_.charging = false;
      st_.fullSocStreak = 0;
      txArmedForAttach_ = false;
      stopTxAndCooldown(nowMs);
    }
  }

  void stopTxAndCooldown(uint64_t nowMs)
  {
    if (hw_.setTxEnable && st_.i2cAck) {
      (void)hw_.setTxEnable(hw_.ctx, false);
    }
    st_.charging = false;
    beginCooldown(nowMs);
  }

  void beginCooldown(uint64_t nowMs)
  {
    // Stock teardown order: reverse-boost LOW first, hold, then reverse-txon LOW.
    setBoost(false);
    st_.phase = Phase::TxCooldown;
    txStageSinceMs_ = nowMs;
  }

  void forceTxOffNow()
  {
    if (!cfg_.allowTxControl) return;
    if (st_.phase == Phase::TxActive && hw_.setTxEnable && st_.i2cAck) {
      (void)hw_.setTxEnable(hw_.ctx, false);
    }
    setBoost(false);
    setTx(false);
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
  uint64_t lastDataPollMs_ = 0;
  bool trackingAligned_ = false;
  bool trackingMislocated_ = false;
  bool trackingClear_ = false;
  bool txArmedForAttach_ = false;
  bool chsUpdated_ = false;
  bool rxDetected_ = false;
  bool macAnnouncedForAttach_ = false;
};

}  // namespace pianopencharger
#endif
