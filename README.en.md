<p align="center">
  <img src="docs/assets/header.webp" alt="Snapdragon8Elite-Hackintosh" width="100%">
</p>

<h1 align="center">Snapdragon8Elite-Hackintosh</h1>

<p align="center">
  <b>v1.0.1-rc · Dual-Boot Self-Heal & Full-ROM Video Decode</b><br>
  <b>We Own The Game.</b> Bare-metal native macOS 27.3 (26C5035r) on Xiaomi Pad 8 Pro<br>
  SM8750 · 8-core Oryon · 144 Hz TurnipMetal · Pure-Linux One-Click Graphical Installer
</p>

<p align="center">
  <a href="https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest"><img src="https://img.shields.io/badge/Download-v1.0.1--rc-0f766e?style=flat-square" alt="Download v1.0.1-rc"></a>
  <img src="https://img.shields.io/badge/SoC-SM8750%20Snapdragon%208%20Elite-111827?style=flat-square" alt="SM8750">
  <img src="https://img.shields.io/badge/GPU-144%20Hz%20TurnipMetal-b45309?style=flat-square" alt="144 Hz TurnipMetal">
  <img src="https://img.shields.io/badge/macOS-27.3%20(26C5035r)-1f2937?style=flat-square" alt="macOS 27.3">
  <img src="https://img.shields.io/badge/License-MIT-374151?style=flat-square" alt="MIT License">
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <b>English</b>
</p>

<p align="center">
  <a href="https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest"><b>Download Latest</b></a> ·
  <a href="docs/zh-CN/restore-android.md">Restore Stock Android (ZH, no 9008)</a> ·
  <a href="docs/zh-CN/troubleshooting.md">Troubleshooting (ZH)</a> ·
  <a href="docs/zh-CN/benchmarks.md">Benchmarks</a> ·
  <a href="docs/">Developer Docs</a>
</p>

> [!CAUTION]
> **Mandatory HyperOS Version Requirement: ONLY HyperOS `OS4.0.5.0.XPYCNXM` (4.0.5) is supported. All other versions are NOT supported.** Do not install or flash on any other HyperOS build, or the tablet may fail to boot or behave abnormally.

> [!IMPORTANT]
> The public mainline code branch is currently frozen for PRs; mainline native zero-translation Metal (Native Metal V2) is temporarily on hold and remains under active development.

---

## We Own The Game

> [!IMPORTANT]
> **Installation prerequisite**: Before installing, you must restore stock Android (**HyperOS**) with a **clean single stock partition layout**. If your tablet previously ran another project (with a modified partition table or leftover partitions/boot entries), installation will fail — flash stock firmware first to restore the single stock partition layout (see [Restore Stock Android (ZH)](docs/zh-CN/restore-android.md)), then run the one-click installer.

> **You only need to do one thing: `fastboot boot piano-installer.img`.**
> The tablet handles everything else — non-destructive slider partitioning, Wi-Fi, verified downloads, live Dynamic Island / camera / fast-charge / Touch ID patching, UEFI boot setup, and booting straight into a 144 Hz macOS desktop.

```bash
fastboot boot piano-installer.img
```

1. Download **`piano-installer.img`** from [**GitHub Releases**](https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest).
2. Boot the tablet into Fastboot mode, connect USB, and run the single command above.
3. On the tablet screen, **drag the capacity slider, join Wi-Fi, and tap Start** — full touch and pogo keyboard support, zero further host steps, straight into **144 Hz macOS 27.3**.

> [!TIP]
> Researchers and contributors looking for manual build instructions, reproducible-build manifests, and historical snapshots (previous public tag `v0.7.6.1`) can browse [`docs/`](docs/) and the [Build Guide](docs/BUILD-GUIDE.md). To return cleanly to stock single-Android partitioning, see [Restore Stock Android (ZH)](docs/zh-CN/restore-android.md).

> [!WARNING]
> This is experimental, independent open-source community work provided as is, with no official affiliation with Apple, Qualcomm, or Xiaomi. Partitioning and flashing carry data-loss risk — back up first. This repository contains no Apple system files, private keys, or proprietary Qualcomm/Xiaomi firmware.

---

## Why Spinning Earth

| One-Click Graphical Installer | Full Native Experience | Safe Dual-Boot & OTA |
| --- | --- | --- |
| Pure-Linux graphical installer with touch & pogo keyboard, non-destructive dynamic slider, Ed25519 signature verification, and automatic mirror selection | Bare-metal native macOS 27.3 (not a VM, not cloud streaming): 144 Hz TurnipMetal, on-demand Dynamic Island, dual cameras, Face ID & Touch ID, 67W fast charging | 60 FPS Silk2 UEFI boot menu, 2-strike automatic BootGuard rollback, one-tap switch back to stock HyperOS, and host-free online OTA updates |

---

## Hardware Support & Roadmap

| Subsystem / Feature | Status | Notes |
| --- | :---: | --- |
| **OS** · Bare-metal native macOS 27.3 | ✅ | Runs directly on SM8750 hardware (no VM, no cloud PC) with persistent native APFS storage |
| **Devices** · All Xiaomi Pad 8 Pro SKUs | ✅ | Supports 256 / 512 / 1024 GB storage and automatic 8 / 12 / 16 / 24 GB RAM detection |
| **Installer** · Pure-Linux graphical one-click | ✅ | Touch + pogo keyboard, non-destructive dynamic slider, Ed25519 verification, 60 FPS Silk2 UEFI, 2-strike BootGuard rollback, and online OTA |
| **Boot** · Lossless dual-boot switching | ✅ | One-tap switching between macOS and stock HyperOS while preserving factory boot-verification layout |
| **GPU** · 144 Hz TurnipMetal | ✅ | Full GPU acceleration with 120 / 144 Hz refresh, native HiDPI scaling, Night Shift, and auto-brightness |
| **Desktop** · Native Dynamic Island | ✅ | On-demand display with no permanent black pill |
| **Imaging** · Dual native cameras (CMIO) | ✅ | Front & rear 1080p30 + rear autofocus, automatically configured during installation for system apps |
| **Biometrics** · Face ID | ✅ | Preinstalls [RecognizeMe-piano](https://github.com/mccding/RecognizeMe-piano) (GPL-3.0) + standalone Face ID Dynamic Island add-on; grant permissions and enroll on first boot, with a desktop uninstall script included |
| **Biometrics** · Side Touch ID | ✅ | Side power-button fingerprint unlock (lock screen & `sudo`), automatically extracted from your own device during install |
| **Power** · 67W Xiaomi MiPPS fast charge | ✅ | Automatically extracted and enabled MiPPS / PPS charging protocol with 80% charge limit |
| **Power** · Deep sleep | ✅ | Hardware sleep, panel cold wake, and low-power deep sleep |
| **Network** · Wi-Fi 7 (WCN7860) | ✅ | Fixed `en0` with auto-connect and automatic reconnect |
| **Wireless** · Bluetooth & AirDrop | ✅ | Keyboards, mice, Bluetooth audio, phone pairing, AirDrop, and Handoff |
| **Audio** · Quad speakers / mic | ✅ | Stock Dolby quad speakers and built-in microphone |
| **Input** · Touch / pogo keyboard / buttons | ✅ | Multi-touch gestures, magnetic keyboard & trackpad, power and volume buttons enabled out of the box |
| **Media** · Hardware video codec | ✅ | H.264 / HEVC / VP9 / AV1 hardware decode, H.264 / HEVC encode, native browser WebGL 2 / WebGPU |
| **NPU / ANE** · Hexagon V79 | ✅ | Live Text and Copy Subject support |
| **Storage** · UFS 4.0 / APFS | ✅ | Native high-speed UFS 4.0 I/O with dynamic APFS sizing |
| **Peripherals** · USB-C 10 Gbps / OTG | ✅ | High-speed external storage and standard USB peripherals |
| **Telemetry** · `PianoStatus` | ✅ | Menu bar monitor for charging protocol, system power draw, and hardware status |
| **Display** · External display (USB-C DP) | ⏳ | Driver complete; pending live acceptance |
| **Input** · Auto-rotation | 🔧 | Sensor data working; rotation tuning in progress |
| **Imaging** · FaceTime | ⏳ | Pending live verification |

✅ Verified on real hardware · 🔧 In debugging · ⏳ To be verified

---

## License & Credits

Original code is released under the [MIT License](LICENSE); per-file `SPDX-License-Identifier` headers (e.g. `BSD-2-Clause-Patent` / `GPL-2.0-or-later`) take precedence over the root [LICENSE](LICENSE). Third-party notices live in [NOTICE](NOTICE). Full pinned reference index: [`refs/INDEX.md`](refs/INDEX.md). Issues and feedback: [GitHub Issues](https://github.com/mccding/Snapdragon8Elite-Hackintosh/issues).

| Area | Projects |
| --- | --- |
| **Kernel, boot & toolchain** | [apple-oss-distributions/xnu](https://github.com/apple-oss-distributions/xnu) · [Droid-VM/macOS-DroidVM](https://github.com/Droid-VM/macOS-DroidVM) · [Project-Silicium/Mu-Silicium](https://github.com/Project-Silicium/Mu-Silicium) · [UniXNU](https://github.com/UniXNU/UniXNU) · [AFK-surf/xnulinux](https://github.com/AFK-surf/xnulinux) · [mccding/UniXNU-sheng](https://github.com/mccding/UniXNU-sheng) · [torvalds/linux](https://github.com/torvalds/linux) |
| **GPU & Metal pipeline** | [gdsjzh/SnapMetal](https://github.com/gdsjzh/SnapMetal) · [mesa/mesa](https://gitlab.freedesktop.org/mesa/mesa) · [Snapintosh/air2ir3](https://github.com/Snapintosh/air2ir3) · [Snapintosh/SnapAdreno](https://github.com/Snapintosh/SnapAdreno) · [ry-diffusion/Crimson](https://github.com/ry-diffusion/Crimson) |
| **Device & wireless / ecosystem** | [lenzhang/UniXNU-xiaomipad8pro](https://github.com/lenzhang/UniXNU-xiaomipad8pro) (initial device driver baseline) · [counhopig/xiaomipad-8pro-macos-linux](https://github.com/counhopig/xiaomipad-8pro-macos-linux) (camera ISP) · [yzddmr6/onepluspad-2pro-macos](https://github.com/yzddmr6/onepluspad-2pro-macos) · [IssacL04/UniXNU-sm8750-common](https://github.com/IssacL04/UniXNU-sm8750-common) · [yzddmr6/xiaomipad-8pro-mainline](https://github.com/yzddmr6/xiaomipad-8pro-mainline) · [u0er/Unixnu-WCN7860-WiFiDriver](https://github.com/u0er/Unixnu-WCN7860-WiFiDriver) · [zheznanohana/nekodrop](https://github.com/zheznanohana/nekodrop) · [slwyts/Project-SunUEFI](https://github.com/slwyts/Project-SunUEFI) |
| **Community & Face ID** | [sqlsec/Snapdragon-Hackintosh](https://github.com/sqlsec/Snapdragon-Hackintosh) · [mccding/RecognizeMe-piano](https://github.com/mccding/RecognizeMe-piano) (GPL-3.0) |

## Support

If this project helps you, consider buying the author a coffee:

<p align="center">
  <img src="docs/assets/wechat-donate.png" width="200" alt="WeChat Pay"><br>
  WeChat Pay
</p>

### Token Sponsors

Listed in no particular order — thank you to everyone who sponsored development and AI Token compute for this project! (38 sponsors)

<p align="center">
  <code>陀螺</code> · <code>wosdkdhbwjs</code> · <code>Elwis.</code> · <code>Zzzz丶</code> · <code>liuxiaoming</code> · <code>interP</code> · <code>汐シャドー°（wx哪鹕不鹈鹈哪鹕）</code> · <code>兴起</code> · <code>轻舟已过万重山</code> · <code>Pleasure API</code> · <code>小豪</code> · <code>Archy</code> · <code>seiyou</code> · <code>花开、若夕</code> · <code>Sky.Zhu</code> · <code>ctby</code> · <code>MX</code> · <code>知与君同</code> · <code>泽日一番</code> · <code>╰ 靖﹎℡</code> · <code>程先明</code> · <code>薄雾</code> · <code>cheinrhaeguo</code> · <code>bakuman</code> · <code>满冬</code> · <code>Yuan-Hao</code> · <code>大低谷纪念碑</code> · <code>向国庆</code> · <code>Yosemite（aliez）</code> · <code>cotton_pro</code> · <code>かん先森</code> · <code>陈</code> · <code>wandayu3306</code> · <code>雨落人</code> · <code>周先生</code> · <code>大马</code> · <code>Daniel兔兔</code> · <code>Accelerator</code>
</p>
