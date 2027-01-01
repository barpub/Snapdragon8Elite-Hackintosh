// SPDX-License-Identifier: BSD-2-Clause-Patent
// PianoPenCharger: Xiaomi Pad 8 Pro (piano, SM8750) magnetic stylus wireless
// charger & dual-Hall dock detector (SouthChip SC96231 @ 0x38 on qupv3_se13_i2c
// gpio20/21 + TLMM Hall pins 200/201/196/197/55/59) for native macOS 27.
//
// Publishes the IORegistry dictionary "PenCharger" on service PianoPenCharger
// with keys compatible with PianoPencilBanner and Cui-Tianfu/PencilBanner:
//   Attached, Mislocated, MislocatedCount, Charging, Full, PenSOC.
//
// Boot arguments (default: inert, does not probe):
//   piano-pen-charger=1           read-only survey (TLMM pins + SC96231 0x38
//                                 I2C ACK probe + live Hall attach/mislocated
//                                 detection; writes nothing to output GPIOs)
//   piano-pen-charger=2           enables session control; reverse-TX GPIOs are
//                                 only driven when piano-pen-charger-tx=1 is
//                                 also explicitly set
//   piano-pen-charger-tx=1        opt-in to driving reverse-boost (gpio120),
//                                 reverse-txon (gpio14, active-low), and
//                                 lp-nen (gpio99) during aligned attach
//   piano-pen-charger-halfbit=US  software I2C half-bit time (default 5 us; 2..50)
//   piano-pen-charger-poll=MS     Hall polling interval (default 200 ms; 50..1000)
//   piano-pen-charger-hall-active-high=1  invert Hall GPIO polarity (default 0: active-low)
#include <IOKit/IOService.h>
#include <IOKit/IOPlatformExpert.h>
#include <IOKit/IOLib.h>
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

using namespace pianopencharger;

extern "C" {
volatile int32_t piano_pen_charger_stage = 0;
}

namespace {

struct Args {
  uint32_t level = 0;
  bool txOptIn = false;
  uint32_t halfUs = 5;
  uint32_t pollMs = 200;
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
  gArgs.halfUs = clampArg(bootArg("piano-pen-charger-halfbit", 5), 2, 50);
  gArgs.pollMs = clampArg(bootArg("piano-pen-charger-poll", 200), 50, 1000);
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
};

bool isForeign(const Pin &p) { return (p.ctl & kEgpioPresent) && !(p.ctl & kEgpioEnable); }
uint32_t openDrainCtl(const Pin &p, bool driveLow) { return (p.ctl & ~(kFunction | kOe | 3u)) | kPullUp | (driveLow ? kOe : 0); }

bool readPinLevel(unsigned idx) { return (rd32(gPins[idx].page.va + kIo) & 1u) != 0; }
bool readHallActive(unsigned idx)
{
  const bool high = readPinLevel(idx);
  return gArgs.hallActiveHigh ? high : !high;
}

void writeGpioOutput(unsigned idx, bool high)
{
  const Pin &p = gPins[idx];
  if (!p.page.va || isForeign(p)) return;
  wr32(p.page.va + kIo, high ? 2u : 0u);
  wr32(p.page.va + kCtl, (p.ctl & ~(kFunction | 3u)) | kOe);
}

void lineSda(void *, bool release) { wr32(gPins[kPinSda].page.va + kCtl, openDrainCtl(gPins[kPinSda], !release)); }
void lineScl(void *, bool release) { wr32(gPins[kPinScl].page.va + kCtl, openDrainCtl(gPins[kPinScl], !release)); }
bool readSda(void *) { return readPinLevel(kPinSda); }
bool readScl(void *) { return readPinLevel(kPinScl); }
void delayUs(void *, unsigned us) { IODelay(us); }

BitI2c gI2c;
bool gI2cUsable = false;

bool probeSc96231(void *)
{
  if (!gI2cUsable) return false;
  const unsigned idxs[2] = {kPinSda, kPinScl};
  for (unsigned idx : idxs) {
    wr32(gPins[idx].page.va + kIo, 0);
    wr32(gPins[idx].page.va + kCtl, openDrainCtl(gPins[idx], false));
  }
  IODelay(2 * gArgs.halfUs);
  const I2c res = gI2c.probe(kSc96231Addr);
  for (unsigned idx : idxs) {
    wr32(gPins[idx].page.va + kIo, gPins[idx].io & 2u);
    wr32(gPins[idx].page.va + kCtl, gPins[idx].ctl);
  }
  note("SC96231 I2C probe @0x%02x (gpio%u/gpio%u): %s", kSc96231Addr, kGpioI2cSda, kGpioI2cScl, i2cName(res));
  return res == I2c::ok;
}

void hwSetBoost(void *, bool on)
{
  if (!gArgs.txOptIn) return;
  writeGpioOutput(kPinRevBoost, on);
  note("write reverse-boost (gpio%u) = %u", kGpioReverseBoost, on ? 1u : 0u);
}

void hwSetTxOn(void *, bool on)
{
  if (!gArgs.txOptIn) return;
  const bool level = kReverseTxOnActiveLow ? !on : on;
  writeGpioOutput(kPinRevTxOn, level);
  note("write reverse-txon (gpio%u, active-low) = %u (logical %u)", kGpioReverseTxOn, level ? 1u : 0u, on ? 1u : 0u);
}

void hwSetLp(void *, bool lowPower)
{
  if (!gArgs.txOptIn) return;
  // lp-nen-gpio is active-low in DTBO (default output-high when idle).
  writeGpioOutput(kPinLpNen, lowPower);
}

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
  void publishState();

  thread_t fThread = nullptr;
  volatile bool fStop = false;
  volatile bool fSuspended = false;
  PenChargerSession fSession;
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
    piano_pen_charger_stage = -1;
    return false;
  }

  gI2cUsable = !isForeign(gPins[kPinSda]) && !isForeign(gPins[kPinScl]);
  gI2c.configure({nullptr, lineSda, lineScl, readSda, readScl, delayUs}, gArgs.halfUs, 1000u);

  SessionConfig cfg{};
  cfg.allowTxControl = gArgs.txOptIn;
  HardwareOps ops{};
  ops.probeI2c = probeSc96231;
  ops.setReverseBoost = hwSetBoost;
  ops.setReverseTxOn = hwSetTxOn;
  ops.setLpMode = hwSetLp;
  fSession.init(ops, cfg);

  note("started (level=%u, tx=%u, poll=%ums, i2cAck=%u, hallMask=0x%x)",
       gArgs.level, gArgs.txOptIn ? 1u : 0u, gArgs.pollMs,
       fSession.status().i2cAck ? 1u : 0u, sampleHalls().mask());

  publishState();
  PMinit();
  provider->joinPMtree(this);
  registerPowerDriver(this, gPowerStates, 2);
  registerService();

  if (kernel_thread_start(workerEntry, this, &fThread) != KERN_SUCCESS) {
    note("failed to start polling thread");
    piano_pen_charger_stage = -2;
    return false;
  }
  piano_pen_charger_stage = 2;
  return true;
}

void PianoPenCharger::stop(IOService *provider)
{
  fStop = true;
  if (fThread) {
    thread_deallocate(fThread);
    fThread = nullptr;
  }
  fSession.suspend(nowMs());
  PMstop();
  for (unsigned i = 0; i < kPinCount; ++i) {
    if (gPins[i].page.map) {
      gPins[i].page.map->release();
      gPins[i].page.map = nullptr;
      gPins[i].page.va = 0;
    }
  }
  IOService::stop(provider);
}

IOReturn PianoPenCharger::setPowerState(unsigned long state, IOService *)
{
  if (state == 0) {
    fSuspended = true;
    fSession.suspend(nowMs());
    publishState();
  } else {
    fSuspended = false;
    fSession.resume(nowMs());
    publishState();
  }
  return kIOPMAckImplied;
}

void PianoPenCharger::workerEntry(void *arg, wait_result_t)
{
  static_cast<PianoPenCharger *>(arg)->workerLoop();
  thread_terminate(current_thread());
}

void PianoPenCharger::workerLoop()
{
  while (!fStop) {
    if (!fSuspended) {
      const HallSnapshot halls = sampleHalls();
      if (fSession.step(nowMs(), halls)) {
        publishState();
      }
    }
    IOSleep(gArgs.pollMs);
  }
}

void PianoPenCharger::publishState()
{
  const PenChargerStatus &s = fSession.status();
  OSDictionary *dict = OSDictionary::withCapacity(12);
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
  setNum("PenSOC", s.penSoc);

  // Hardware diagnostic fields:
  setBool("I2cAck", s.i2cAck);
  setNum("I2cAddress", kSc96231Addr);
  setNum("HallMask", s.hallMask);
  setBool("TxBoostOn", s.txBoostOn);
  setBool("TxOn", s.txOn);
  setStr("Phase", phaseName(s.phase));

  setProperty("PenCharger", dict);
  dict->release();
}
