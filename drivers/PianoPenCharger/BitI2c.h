// SPDX-License-Identifier: BSD-2-Clause-Patent
// Software open-drain I2C master on two SM8750 TLMM pins (SDA/SCL), adapted in
// the pianopencharger namespace from drivers/PianoBacklight/BitI2c.h (same repo,
// BSD-2-Clause-Patent). Drives lines low or releases them to pull-ups, never
// actively drives high, and honors clock stretching.
#ifndef PIANO_PEN_CHARGER_BIT_I2C_H
#define PIANO_PEN_CHARGER_BIT_I2C_H
#include <stdint.h>

namespace pianopencharger {

struct LineIo {
  void *ctx;
  void (*sda)(void *ctx, bool release);
  void (*scl)(void *ctx, bool release);
  bool (*readSda)(void *ctx);
  bool (*readScl)(void *ctx);
  void (*delayUs)(void *ctx, unsigned us);
};

enum class I2c : uint8_t { ok, nackAddress, nackData, busBusy, stretchTimeout, badParam };

inline const char *i2cName(I2c r)
{
  switch (r) {
  case I2c::ok: return "ok";
  case I2c::nackAddress: return "no ack (address)";
  case I2c::nackData: return "no ack (data)";
  case I2c::busBusy: return "bus held low";
  case I2c::stretchTimeout: return "clock stretch timeout";
  case I2c::badParam: return "invalid parameter";
  }
  return "?";
}

class BitI2c {
 public:
  void configure(const LineIo &io, unsigned halfUs, unsigned stretchUs)
  {
    io_ = io;
    half_ = halfUs;
    stretch_ = stretchUs;
  }
  unsigned failedByte = 0;

  bool recover()
  {
    io_.sda(io_.ctx, true);
    for (unsigned i = 0; i < 9 && !io_.readSda(io_.ctx); ++i) {
      io_.scl(io_.ctx, false);
      wait();
      if (!sclHigh()) return false;
      wait();
    }
    return stop() == I2c::ok;
  }

  // Read-only address probe: START, address+R, reads 1 byte with NACK, STOP.
  I2c probe(uint8_t address)
  {
    uint8_t dummy = 0;
    return run(address, nullptr, 0, &dummy, 1);
  }

  I2c write(uint8_t address, const uint8_t *bytes, unsigned n) { return run(address, bytes, n, nullptr, 0); }
  I2c writeRead(uint8_t address, const uint8_t *w, unsigned wn, uint8_t *r, unsigned rn)
  {
    return run(address, w, wn, r, rn);
  }

 private:
  I2c run(uint8_t address, const uint8_t *w, unsigned wn, uint8_t *r, unsigned rn)
  {
    failedByte = 0;
    if (address > 0x7fu) return I2c::badParam;
    if ((wn > 0 && !w) || (rn > 0 && !r)) return I2c::badParam;
    if (!io_.sda || !io_.scl || !io_.readSda || !io_.readScl || !io_.delayUs) return I2c::badParam;
    if ((!io_.readSda(io_.ctx) || !io_.readScl(io_.ctx)) && !recover()) return I2c::busBusy;
    const I2c result = transfer(address, w, wn, r, rn);
    const I2c end = stop();
    io_.delayUs(io_.ctx, 2 * half_ + 4);
    return result == I2c::ok ? end : result;
  }

  I2c transfer(uint8_t address, const uint8_t *w, unsigned wn, uint8_t *r, unsigned rn)
  {
    I2c e = I2c::ok;
    if (wn || !rn) {
      if (!start()) return I2c::busBusy;
      if (!writeByte(uint8_t(address << 1), &e)) return e != I2c::ok ? e : I2c::nackAddress;
      for (unsigned i = 0; i < wn; ++i)
        if (!writeByte(w[i], &e)) {
          failedByte = i + 1;
          return e != I2c::ok ? e : I2c::nackData;
        }
    }
    if (!rn) return I2c::ok;
    if (!start()) return I2c::busBusy;
    if (!writeByte(uint8_t(address << 1 | 1), &e)) return e != I2c::ok ? e : I2c::nackAddress;
    for (unsigned i = 0; i < rn; ++i)
      if (!readByte(&r[i], i + 1 < rn, &e)) return e;
    return I2c::ok;
  }

  void wait() { io_.delayUs(io_.ctx, half_); }

  bool sclHigh()
  {
    io_.scl(io_.ctx, true);
    for (unsigned waited = 0; !io_.readScl(io_.ctx); waited += 5) {
      if (waited >= stretch_) return false;
      io_.delayUs(io_.ctx, 5);
    }
    return true;
  }

  bool start()
  {
    io_.sda(io_.ctx, true);
    wait();
    if (!sclHigh()) return false;
    wait();
    if (!io_.readSda(io_.ctx)) return false;
    io_.sda(io_.ctx, false);
    wait();
    io_.scl(io_.ctx, false);
    wait();
    return true;
  }

  I2c stop()
  {
    io_.scl(io_.ctx, false);
    wait();
    io_.sda(io_.ctx, false);
    wait();
    const bool clock = sclHigh();
    wait();
    io_.sda(io_.ctx, true);
    wait();
    if (!clock) return I2c::stretchTimeout;
    return io_.readSda(io_.ctx) ? I2c::ok : I2c::busBusy;
  }

  bool bit(bool release, I2c *e)
  {
    io_.sda(io_.ctx, release);
    wait();
    if (!sclHigh()) {
      *e = I2c::stretchTimeout;
      return false;
    }
    wait();
    const bool level = io_.readSda(io_.ctx);
    io_.scl(io_.ctx, false);
    return level;
  }

  bool writeByte(uint8_t byte, I2c *e)
  {
    for (int i = 7; i >= 0; --i) {
      bit((byte >> i) & 1, e);
      if (*e != I2c::ok) return false;
    }
    const bool nack = bit(true, e);
    return *e == I2c::ok && !nack;
  }

  bool readByte(uint8_t *byte, bool ack, I2c *e)
  {
    uint8_t v = 0;
    for (int i = 0; i < 8; ++i) {
      v = uint8_t(v << 1 | (bit(true, e) ? 1 : 0));
      if (*e != I2c::ok) return false;
    }
    bit(!ack, e);
    *byte = v;
    return *e == I2c::ok;
  }

  LineIo io_{};
  unsigned half_ = 5;
  unsigned stretch_ = 1000;
};

}  // namespace pianopencharger
#endif
