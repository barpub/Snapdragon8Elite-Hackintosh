// SPDX-License-Identifier: BSD-2-Clause-Patent
// PianoPenCharger: Xiaomi Pad 8 Pro (piano, SM8750) magnetic stylus wireless
// charger & Hall dock detector (SouthChip SC96231 @ 0x38 on qupv3_se13_i2c
// gpio20/21 + TLMM Hall pins 200/201/196/197/55/59 + keyboard cover mask 80/11)
// for native macOS 27.
//
// Publishes the IORegistry dictionary "PenCharger" on service PianoPenCharger:
//   Attached, Mislocated, MislocatedCount, Charging, Full, PenSOC, PenMAC,
//   BleConnectSeq, PlaceErr, TxVoutMv, TxIoutMa, TxTdie, TxSS, IrqMode, Phase.
//
// Zero-overhead idle architecture:
//   - Claims TLMM summary IRQ slots (via ../common/PianoIrq.h) on hall3 (200),
//     hall4 (196), and rx-int (78) when piano-pen-charger-irq=1 (default).
//   - When detached, the worker thread sleeps until an edge IRQ wakes it
//     (with a 5 s coalesced fallback and 0 I2C bus transactions).
//   - When TX is active, rx-int wakes immediately for RTX_INT_* events and
//     telemetry refreshes at the stock 2.5 s cadence with automatic 18-tick
//     100% full-battery cutoff.
//
// Boot arguments (default: inert, does not probe):
//   piano-pen-charger=1           read-only survey (TLMM Hall detection +
//                                 one-shot SC96231 check; never writes GPIOs)
//   piano-pen-charger=2           full charger session; reverse-TX GPIOs are
//                                 only driven when piano-pen-charger-tx=1 is
//                                 also explicitly set
//   piano-pen-charger-tx=1        opt-in to external-boost TX power control
//                                 (gpio14 reverse-txon + gpio120 reverse-boost
//                                 + SC96231 0x0100 TX enable/disable)
//   piano-pen-charger-irq=0       disable TLMM summary IRQ (adaptive poll only)
//   piano-pen-charger-halfbit=US  software I2C half-bit time (default 5 us; 2..50)
//   piano-pen-charger-idle=MS     detached fallback interval (default 5000 ms; 200..30000)
//   piano-pen-charger-hall-active-high=1  invert Hall GPIO polarity (default 0: active-low)
#include <IOKit/IOService.h>
#include <IOKit/IOPlatformExpert.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOLocks.h>
#include <IOKit/IODeviceMemory.h>
#include <libkern/c++/OSBoolean.h>
#include <libkern/c++/OSDictionary.h>
#include <libkern/c++/OSNumber.h>
#include <libkern/c++/OSString.h>
#include <kern/clock.h>
#include <kern/thread.h>
#include <pexpert/pexpert.h>
#include <stdarg.h>
#include "BitI2c.h"
#include "Sc96231.h"
#include "PenChargerSession.h"
#include "../common/PianoIrq.h"

using namespace pianopencharger;

extern "C" {
volatile int32_t piano_pen_charger_stage = 0;
}

namespace {

struct Args {
  uint32_t level = 0;
  bool txOptIn = false;
  bool useIrq = true;
  uint32_t halfUs = 5;
  uint32_t idleMs = 5000;
  bool hallActiveHigh = false;
};
Args gArgs;

uint32_t bootArg(const char *name, uint32_t fallback)
{
  uint32_t v = fallback;
  return PE_parse_boot_argn(name, &v, sizeof v) ? v : fallback;
}
uint32_t clampArg(uint32_t v, uint32_t lo, uint32_t hi) { return v < lo ? lo : v > hi ? hi : v; }

void readArgs()
{
  gArgs.level = bootArg("piano-pen-charger", 0);
  gArgs.txOptIn = gArgs.level >= 2 && bootArg("piano-pen-charger-tx", 0) == 1;
  gArgs.useIrq = bootArg("piano-pen-charger-irq", 1) != 0;
  gArgs.halfUs = clampArg(bootArg("piano-pen-charger-halfbit", 5), 2, 50);
  gArgs.idleMs = clampArg(bootArg("piano-pen-charger-idle", 5000), 200, 30000);
  gArgs.hallActiveHigh = bootArg("piano-pen-charger-hall-active-high", 0) == 1;
}

void note(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void note(const char *fmt, ...)
{
  char line[384];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(line, sizeof line, fmt, ap);
  va_end(ap);
  IOLog("PianoPenCharger: %s\n", line);
}

uint64_t nowMs()
{
  uint64_t ns = 0;
  absolutetime_to_nanoseconds(mach_absolute_time(), &ns);
  return ns / 1000000ULL;
}

inline uint32_t rd32(uintptr_t a)
{
  uint32_t v;
  __asm__ volatile("ldr %w0, [%1]" : "=r"(v) : "r"(a) : "memory");
  return v;
}
inline void wr32(uintptr_t a, uint32_t v) { __asm__ volatile("str %w0, [%1]\n dsb sy" ::"r"(v), "r"(a) : "memory"); }

struct Region {
  IOMemoryMap *map = nullptr;
  uintptr_t va = 0;
};

bool mapRegion(Region &r, uint64_t pa, uint64_t bytes)
{
  if (r.va) return true;
  const uint64_t base = pa & ~0xfffULL;
  const uint64_t length = ((pa + bytes + 0xfffULL) & ~0xfffULL) - base;
  IODeviceMemory *m = IODeviceMemory::withRange(base, length);
  r.map = m ? m->map(kIOMapAnywhere | kIOMapInhibitCache) : nullptr;
  if (m) m->release();
  r.va = r.map ? uintptr_t(r.map->getVirtualAddress()) + uintptr_t(pa - base) : 0;
  return r.va != 0;
}

constexpr uint32_t kCtl = 0x0;
constexpr uint32_t kIo = 0x4;
constexpr uint32_t kPullUp = 3u;
constexpr uint32_t kFunction = 0xfu << 2;
constexpr uint32_t kOe = 1u << 9;
constexpr uint32_t kEgpioPresent = 1u << 11;
constexpr uint32_t kEgpioEnable = 1u << 12;

enum PinIndex : unsigned {
  kPinSda,
  kPinScl,
  kPinRxInt,
  kPinRevTxOn,
  kPinRevBoost,
  kPinLpNen,
  kPinHall3,
  kPinHall3S,
  kPinHall4,
  kPinHall4S,
  kPinHallPpe,
  kPinHallPpeS,
  kPinKbFront,
  kPinKbBack,
  kPinCount,
};

struct Pin {
  unsigned gpio;
  const char *name;
  Region page;
  uint32_t ctl;
  uint32_t io;
};

Pin gPins[kPinCount] = {
  {kGpioI2cSda, "qup2_se5 SDA", {}, 0, 0},
  {kGpioI2cScl, "qup2_se5 SCL", {}, 0, 0},
  {kGpioRxInt, "rx-int", {}, 0, 0},
  {kGpioReverseTxOn, "reverse-txon", {}, 0, 0},
  {kGpioReverseBoost, "reverse-boost", {}, 0, 0},
  {kGpioLpNen, "lp-nen", {}, 0, 0},
  {kGpioHall3Int, "hall3-int", {}, 0, 0},
  {kGpioHall3SInt, "hall3-s-int", {}, 0, 0},
  {kGpioHall4Int, "hall4-int", {}, 0, 0},
  {kGpioHall4SInt, "hall4-s-int", {}, 0, 0},
  {kGpioHallPpeInt, "hall-ppe-int", {}, 0, 0},
  {kGpioHallPpeSInt, "hall-ppe-s-int", {}, 0, 0},
  {kGpioKeyboardFront, "keyboard-front", {}, 0, 0},
  {kGpioKeyboardBack, "keyboard-back", {}, 0, 0},
};

bool isForeign(const Pin &p) { return (p.ctl & kEgpioPresent) && !(p.ctl & kEgpioEnable); }
uint32_t openDrainCtl(const Pin &p, bool driveLow) { return (p.ctl & ~(kFunction | kOe | 3u)) | kPullUp | (driveLow ? kOe : 0); }

bool readPinLevel(unsigned idx) { return (rd32(gPins[idx].page.va + kIo) & 1u) != 0; }
bool readHallActive(unsigned idx)
{
  const bool high = readPinLevel(idx);
  return gArgs.hallActiveHigh ? high : !high;
}

void unmapAllPins()
{
  for (unsigned i = 0; i < kPinCount; ++i) {
    if (gPins[i].page.map) {
      gPins[i].page.map->release();
      gPins[i].page.map = nullptr;
      gPins[i].page.va = 0;
    }
  }
}

bool writeGpioOutput(unsigned idx, bool high)
{
  const Pin &p = gPins[idx];
  if (!p.page.va || isForeign(p)) return false;
  wr32(p.page.va + kIo, high ? 2u : 0u);
  wr32(p.page.va + kCtl, (p.ctl & ~(kFunction | 3u)) | kOe);
  return true;
}

void lineSda(void *, bool release) { wr32(gPins[kPinSda].page.va + kCtl, openDrainCtl(gPins[kPinSda], !release)); }
void lineScl(void *, bool release) { wr32(gPins[kPinScl].page.va + kCtl, openDrainCtl(gPins[kPinScl], !release)); }
bool readSda(void *) { return readPinLevel(kPinSda); }
bool readScl(void *) { return readPinLevel(kPinScl); }
void delayUs(void *, unsigned us) { IODelay(us); }

BitI2c gI2c;
bool gI2cUsable = false;

// RAII guard that temporarily claims gpio20/21 as open-drain GPIO for a single
// bit-banged SC96231 transaction and restores their original TLMM CTL/IO state.
struct ScopedI2cPins {
  bool active = false;
  ScopedI2cPins()
  {
    if (!gI2cUsable) return;
    const unsigned idxs[2] = {kPinSda, kPinScl};
    for (unsigned idx : idxs) {
      wr32(gPins[idx].page.va + kIo, 0);
      wr32(gPins[idx].page.va + kCtl, openDrainCtl(gPins[idx], false));
    }
    IODelay(2 * gArgs.halfUs);
    active = true;
  }
  ~ScopedI2cPins()
  {
    if (!active) return;
    const unsigned idxs[2] = {kPinSda, kPinScl};
    for (unsigned idx : idxs) {
      wr32(gPins[idx].page.va + kIo, gPins[idx].io & 2u);
      wr32(gPins[idx].page.va + kCtl, gPins[idx].ctl);
    }
  }
};

bool hwCheckI2c(void *)
{
  ScopedI2cPins bus;
  if (!bus.active) return false;
  const bool ok = sc96231::checkI2c(gI2c, delayUs, nullptr);
  note("SC96231 checkI2c (0x01cf=0x55 @0x%02x): %s", kSc96231Addr, ok ? "ok" : "fail");
  return ok;
}

bool hwSetTxEnable(void *, bool enable)
{
  if (!gArgs.txOptIn) return false;
  ScopedI2cPins bus;
  if (!bus.active) return false;
  const bool ok = sc96231::setTxEnable(gI2c, enable);
  note("SC96231 setTxEnable(%u -> 0x0100=0x%08x): %s",
       enable ? 1u : 0u, enable ? kCmdEnterTx : kCmdExitTx, ok ? "ok" : "fail");
  return ok;
}

bool hwReadAndClearIrq(void *, uint32_t *statusOut)
{
  ScopedI2cPins bus;
  if (!bus.active || !statusOut) return false;
  return sc96231::readAndClearIrq(gI2c, *statusOut);
}

bool hwReadTxSs(void *, uint8_t *ssOut)
{
  ScopedI2cPins bus;
  if (!bus.active || !ssOut) return false;
  return sc96231::readTxSs(gI2c, *ssOut);
}

bool hwReadTelemetry(void *, bool chsUpdated, ChargerTelemetry *out)
{
  ScopedI2cPins bus;
  if (!bus.active || !out) return false;
  *out = {};
  bool anyOk = false;

  uint8_t soc = 0;
  bool full = false;
  if (sc96231::readPenSoc(gI2c, chsUpdated, soc, full)) {
    out->socValid = true;
    out->penSoc = soc;
    out->full = full;
    anyOk = true;
  }
  if (sc96231::readTxVout(gI2c, out->voutMv)) anyOk = true;
  if (sc96231::readTxIout(gI2c, out->ioutMa)) anyOk = true;
  if (sc96231::readTxTdie(gI2c, out->tdie)) anyOk = true;
  (void)sc96231::readTxSs(gI2c, out->txSs);
  if (sc96231::readPenMac(gI2c, out->mac)) anyOk = true;

  out->valid = anyOk;
  return anyOk;
}

void hwSetTxOn(void *, bool on)
{
  if (!gArgs.txOptIn) return;
  // Verified in sc96231_set_external_boost_enable: reverse-txon-gpio (gpio14)
  // is driven HIGH (1) to enable TX and LOW (0) when idle/disabled.
  if (writeGpioOutput(kPinRevTxOn, on)) {
    note("write reverse-txon (gpio%u) = %u", kGpioReverseTxOn, on ? 1u : 0u);
  } else {
    note("WARN: reverse-txon (gpio%u) unavailable/foreign", kGpioReverseTxOn);
  }
}

void hwSetBoost(void *, bool on)
{
  if (!gArgs.txOptIn) return;
  if (writeGpioOutput(kPinRevBoost, on)) {
    note("write reverse-boost (gpio%u) = %u", kGpioReverseBoost, on ? 1u : 0u);
  } else {
    note("WARN: reverse-boost (gpio%u) unavailable/foreign", kGpioReverseBoost);
  }
}

void hwSetLp(void *, bool lowPower)
{
  if (!gArgs.txOptIn) return;
  // lp-nen-gpio (gpio99) is default HIGH when idle.
  (void)writeGpioOutput(kPinLpNen, lowPower);
}

void hwDelayMs(void *, unsigned ms) { IOSleep(ms); }

HallSnapshot sampleHalls()
{
  HallSnapshot h{};
  h.hall3 = readHallActive(kPinHall3);
  h.hall3S = readHallActive(kPinHall3S);
  h.hall4 = readHallActive(kPinHall4);
  h.hall4S = readHallActive(kPinHall4S);
  h.hallPpe = readHallActive(kPinHallPpe);
  h.hallPpeS = readHallActive(kPinHallPpeS);
  h.rxInt = !readPinLevel(kPinRxInt);
  h.keyboardFront = !readPinLevel(kPinKbFront);
  h.keyboardBack = !readPinLevel(kPinKbBack);
  return h;
}

}  // namespace

class PianoPenCharger : public IOService {
  OSDeclareDefaultStructors(PianoPenCharger)

 public:
  bool start(IOService *provider) override;
  void stop(IOService *provider) override;
  IOReturn setPowerState(unsigned long state, IOService *whatDevice) override;

 private:
  static void workerEntry(void *arg, wait_result_t);
  void workerLoop();
  void setupIrqs();
  void disarmIrqs();
  void kickIrqWaiters();
  bool waitNext(uint32_t waitMs, bool watchRxInt);
  void publishStateLocked();

  IOLock *fLock = nullptr;
  thread_t fThread = nullptr;
  bool fStop = false;
  bool fSuspended = false;
  bool fExited = false;
  PenChargerSession fSession;
  pianoirq::tlmm::Pin fIrqHall3{};
  pianoirq::tlmm::Pin fIrqHall4{};
  pianoirq::tlmm::Pin fIrqRxInt{};
  bool fIrqActive = false;
  pianoirq::WakeStats fWakeStats{};
};

OSDefineMetaClassAndStructors(PianoPenCharger, IOService)

static IOPMPowerState gPowerStates[2] = {
  {kIOPMPowerStateVersion1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
  {kIOPMPowerStateVersion1, kIOPMDeviceUsable, kIOPMPowerOn, kIOPMPowerOn, 0, 0, 0, 0, 0, 0, 0, 0},
};

bool PianoPenCharger::start(IOService *provider)
{
  readArgs();
  if (gArgs.level == 0) return false;
  if (!IOService::start(provider)) return false;

  piano_pen_charger_stage = 1;
  bool pinsOk = true;
  for (unsigned i = 0; i < kPinCount; ++i) {
    if (!mapRegion(gPins[i].page, kTlmmBase + uint64_t(gPins[i].gpio) * 0x1000ULL, 0x1000ULL)) {
      note("failed to map TLMM gpio%u (%s)", gPins[i].gpio, gPins[i].name);
      pinsOk = false;
      break;
    }
    gPins[i].ctl = rd32(gPins[i].page.va + kCtl);
    gPins[i].io = rd32(gPins[i].page.va + kIo);
  }
  if (!pinsOk) {
    unmapAllPins();
    piano_pen_charger_stage = -1;
    return false;
  }

  gI2cUsable = !isForeign(gPins[kPinSda]) && !isForeign(gPins[kPinScl]);
  gI2c.configure({nullptr, lineSda, lineScl, readSda, readScl, delayUs}, gArgs.halfUs, 1000u);

  if (gArgs.txOptIn && (isForeign(gPins[kPinRevTxOn]) || isForeign(gPins[kPinRevBoost]))) {
    note("refusing TX control: reverse-txon/reverse-boost GPIO is foreign-owned");
    gArgs.txOptIn = false;
  }

  fLock = IOLockAlloc();
  if (!fLock) {
    unmapAllPins();
    piano_pen_charger_stage = -1;
    return false;
  }

  setupIrqs();
  fWakeStats = pianoirq::wakeStats(pianoirq::wakeLogMs());

  SessionConfig cfg{};
  cfg.allowTxControl = gArgs.txOptIn;
  cfg.idlePollMs = gArgs.idleMs;
  HardwareOps ops{};
  ops.checkI2c = hwCheckI2c;
  ops.setTxEnable = hwSetTxEnable;
  ops.readAndClearIrq = hwReadAndClearIrq;
  ops.readTxSs = hwReadTxSs;
  ops.readTelemetry = hwReadTelemetry;
  ops.setReverseTxOn = hwSetTxOn;
  ops.setReverseBoost = hwSetBoost;
  ops.setLpMode = hwSetLp;
  ops.delayMs = hwDelayMs;
  fSession.init(ops, cfg);

  note("started (level=%u, tx=%u, irq=%u, idle=%ums, i2cAck=%u, hallMask=0x%x)",
       gArgs.level, gArgs.txOptIn ? 1u : 0u, fIrqActive ? 1u : 0u, gArgs.idleMs,
       fSession.status().i2cAck ? 1u : 0u, sampleHalls().mask());

  IOLockLock(fLock);
  publishStateLocked();
  fStop = false;
  fSuspended = false;
  fExited = false;
  IOLockUnlock(fLock);

  PMinit();
  provider->joinPMtree(this);
  registerPowerDriver(this, gPowerStates, 2);

  if (kernel_thread_start(workerEntry, this, &fThread) != KERN_SUCCESS) {
    note("failed to start worker thread");
    disarmIrqs();
    PMstop();
    IOLockFree(fLock);
    fLock = nullptr;
    unmapAllPins();
    piano_pen_charger_stage = -2;
    return false;
  }
  registerService();
  piano_pen_charger_stage = 2;
  return true;
}

void PianoPenCharger::setupIrqs()
{
  fIrqActive = false;
  if (!gArgs.useIrq) return;

  char why[128] = {};
  const bool h3 = fIrqHall3.open("PianoPenCharger", kGpioHall3Int, gPins[kPinHall3].page.va,
                                 pianoirq::tlmm::Trigger::both, why, sizeof why);
  if (!h3) note("hall3 irq unavailable (%s); falling back to adaptive polling", why);

  why[0] = '\0';
  const bool h4 = fIrqHall4.open("PianoPenCharger", kGpioHall4Int, gPins[kPinHall4].page.va,
                                 pianoirq::tlmm::Trigger::both, why, sizeof why);
  if (!h4) note("hall4 irq unavailable (%s)", why);

  why[0] = '\0';
  const bool rx = fIrqRxInt.open("PianoPenCharger", kGpioRxInt, gPins[kPinRxInt].page.va,
                                 pianoirq::tlmm::Trigger::falling, why, sizeof why);
  if (!rx) note("rx-int irq unavailable (%s)", why);

  fIrqActive = h3 || h4 || rx;
}

void PianoPenCharger::disarmIrqs()
{
  if (fIrqHall3.ok) fIrqHall3.mask();
  if (fIrqHall4.ok) fIrqHall4.mask();
  if (fIrqRxInt.ok) fIrqRxInt.mask();
}

void PianoPenCharger::kickIrqWaiters()
{
  if (fIrqHall3.ok && fIrqHall3.s) pianoirq::kick(&fIrqHall3.s->gen[fIrqHall3.slot]);
  if (fIrqHall4.ok && fIrqHall4.s) pianoirq::kick(&fIrqHall4.s->gen[fIrqHall4.slot]);
  if (fIrqRxInt.ok && fIrqRxInt.s) pianoirq::kick(&fIrqRxInt.s->gen[fIrqRxInt.slot]);
}

void PianoPenCharger::stop(IOService *provider)
{
  if (fLock) {
    IOLockLock(fLock);
    fStop = true;
    disarmIrqs();
    kickIrqWaiters();
    IOLockUnlock(fLock);

    // Wait for workerLoop() to finish touching MMIO & fSession before releasing resources.
    for (unsigned waited = 0; waited < 6000u; waited += 10u) {
      IOLockLock(fLock);
      const bool done = fExited || !fThread;
      IOLockUnlock(fLock);
      if (done) break;
      kickIrqWaiters();
      IOSleep(10);
    }

    IOLockLock(fLock);
    fSession.suspend(nowMs());
    IOLockUnlock(fLock);
  } else {
    disarmIrqs();
    fSession.suspend(nowMs());
  }

  if (fThread) {
    thread_deallocate(fThread);
    fThread = nullptr;
  }
  PMstop();
  unmapAllPins();
  if (fLock) {
    IOLockFree(fLock);
    fLock = nullptr;
  }
  IOService::stop(provider);
}

IOReturn PianoPenCharger::setPowerState(unsigned long state, IOService *)
{
  if (!fLock) return kIOPMAckImplied;
  IOLockLock(fLock);
  if (state == 0) {
    fSuspended = true;
    disarmIrqs();
    kickIrqWaiters();
    fSession.suspend(nowMs());
    publishStateLocked();
  } else {
    fSession.resume(nowMs());
    fSuspended = false;
    kickIrqWaiters();
    publishStateLocked();
  }
  IOLockUnlock(fLock);
  return kIOPMAckImplied;
}

void PianoPenCharger::workerEntry(void *arg, wait_result_t)
{
  PianoPenCharger *self = static_cast<PianoPenCharger *>(arg);
  self->workerLoop();
  if (self->fLock) {
    IOLockLock(self->fLock);
    self->fExited = true;
    IOLockUnlock(self->fLock);
  } else {
    self->fExited = true;
  }
  thread_terminate(current_thread());
}

bool PianoPenCharger::waitNext(uint32_t waitMs, bool watchRxInt)
{
  // When TLMM summary IRQs are live, arm the relevant edge pins and block on
  // the primary wakeup source (rx-int while TX active, hall3 while detached).
  // Any secondary pin's edge is also checked immediately on wakeup or latch.
  const bool hall3Live = fIrqHall3.live();
  const bool hall4Live = fIrqHall4.live();
  const bool rxLive = watchRxInt && fIrqRxInt.live();

  if (hall3Live) { fIrqHall3.clear(); fIrqHall3.arm(); }
  if (hall4Live) { fIrqHall4.clear(); fIrqHall4.arm(); }
  if (rxLive) { fIrqRxInt.clear(); fIrqRxInt.arm(); }

  bool wokeByIrq = false;
  if (rxLive) {
    const uint32_t seen = fIrqRxInt.gen();
    if (fIrqRxInt.latched() || (hall3Live && fIrqHall3.latched()) || (hall4Live && fIrqHall4.latched())) {
      wokeByIrq = true;
    } else {
      wokeByIrq = fIrqRxInt.wait(seen, waitMs);
    }
  } else if (hall3Live) {
    const uint32_t seen = fIrqHall3.gen();
    if (fIrqHall3.latched() || (hall4Live && fIrqHall4.latched())) {
      wokeByIrq = true;
    } else {
      wokeByIrq = fIrqHall3.wait(seen, waitMs);
    }
  } else if (hall4Live) {
    const uint32_t seen = fIrqHall4.gen();
    wokeByIrq = fIrqHall4.latched() ? true : fIrqHall4.wait(seen, waitMs);
  } else {
    // Pure polling fallback (bounded to <= 250 ms for snappy attach without IRQ).
    const uint32_t pollMs = waitMs > 250u ? 250u : waitMs;
    IOSleep(pollMs);
  }

  if (hall3Live) { fIrqHall3.mask(); fIrqHall3.clear(); }
  if (hall4Live) { fIrqHall4.mask(); fIrqHall4.clear(); }
  if (rxLive) { fIrqRxInt.mask(); fIrqRxInt.clear(); }
  return wokeByIrq;
}

void PianoPenCharger::workerLoop()
{
  for (;;) {
    IOLockLock(fLock);
    if (fStop) {
      IOLockUnlock(fLock);
      return;
    }
    if (fSuspended) {
      disarmIrqs();
      IOLockUnlock(fLock);
      IOSleep(100);
      continue;
    }

    const uint64_t t = nowMs();
    const HallSnapshot halls = sampleHalls();
    if (fSession.step(t, halls)) {
      publishStateLocked();
    }

    pianoirq::WakeStats::Window win{};
    if (fWakeStats.due(t, &win)) {
      note("idle: %u wakeups in %u s (irq %u, timeout %u, phase=%s)",
           win.wakeups, win.seconds, win.irqs, win.timeouts, phaseName(fSession.status().phase));
    }

    const uint32_t waitMs = fSession.nextWaitMs(t);
    const bool watchRx = (fSession.status().phase == Phase::TxActive);
    const bool stopNow = fStop || fSuspended;
    IOLockUnlock(fLock);

    if (stopNow) continue;
    const bool byIrq = waitNext(waitMs, watchRx);
    IOLockLock(fLock);
    fWakeStats.count(byIrq ? pianoirq::Woke::irq : pianoirq::Woke::timeout);
    IOLockUnlock(fLock);
  }
}

void PianoPenCharger::publishStateLocked()
{
  const PenChargerStatus &s = fSession.status();
  OSDictionary *dict = OSDictionary::withCapacity(22);
  if (!dict) return;

  auto setBool = [&](const char *k, bool v) {
    dict->setObject(k, v ? kOSBooleanTrue : kOSBooleanFalse);
  };
  auto setNum = [&](const char *k, uint64_t v) {
    if (OSNumber *n = OSNumber::withNumber(v, 32)) {
      dict->setObject(k, n);
      n->release();
    }
  };
  auto setStr = [&](const char *k, const char *v) {
    if (OSString *str = OSString::withCString(v)) {
      dict->setObject(k, str);
      str->release();
    }
  };

  // Standard keys read by PianoPencilBanner & Cui-Tianfu/PencilBanner:
  setBool("Attached", s.attached);
  setBool("Mislocated", s.mislocated);
  setNum("MislocatedCount", s.mislocatedCount);
  setBool("Charging", s.charging);
  setBool("Full", s.full);
  setBool("PenSocValid", s.penSocValid);
  setNum("PenSOC", s.penSocValid ? s.penSoc : 0u);

  // Magnetic BLE auto-pair & verified SC96231 telemetry:
  char macStr[18] = {};
  formatPenMac(s.penMac, macStr);
  if (s.penMac.valid) setStr("PenMAC", macStr);
  setNum("BleConnectSeq", s.bleConnectSeq);
  setNum("PlaceErr", uint32_t(s.placeError));
  setNum("TxVoutMv", s.txVoutMv);
  setNum("TxIoutMa", s.txIoutMa);
  setNum("TxTdie", s.txTdie);
  setNum("TxSS", s.txSs);
  setNum("LastIrqMask", s.lastIrqMask);

  // Hardware & power diagnostic fields:
  setBool("I2cAck", s.i2cAck);
  setNum("I2cAddress", kSc96231Addr);
  setBool("IrqMode", fIrqActive);
  setNum("HallMask", s.hallMask);
  setBool("TxBoostOn", s.txBoostOn);
  setBool("TxOn", s.txOn);
  setStr("Phase", phaseName(s.phase));

  setProperty("PenCharger", dict);
  dict->release();
}
