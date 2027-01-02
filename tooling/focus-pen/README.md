# Xiaomi Focus Pen Zero-Conflict Overlay & Fastboot Incremental Patcher

This directory keeps all Xiaomi Focus Pen (`M80p` / `P81c` Pro) integration strictly additive so your fork never conflicts with upstream `mccding/Snapdragon8Elite-Hackintosh` updates.

## Why Zero Upstream Conflicts?
1. **Git level**: Zero upstream files are modified (`git diff --diff-filter=MD origin/main...HEAD` is empty). `tooling/focus-pen/build-focus-pen-kc.sh` hooks into upstream's `build-native-image.sh` via `PIANO_EXTRA_KEXTS` and temporarily applies additive overlay patches from `tooling/focus-pen/patches/*.patch` during KC/image builds (automatically reverted on exit via `trap` so `git status` stays clean).
   - Included overlay patch: `tooling/focus-pen/patches/0001-piano-power-mipps-0xa475-3600mv-6000ma-obj6.patch` — unlocks Xiaomi MiPPS `0xA475` (120W / 3.6–11 V 6.0 A, RDO object #6 `0x6301f460`) fast charging & SC8541 charge-pump budget without modifying upstream `drivers/PianoPower/` in Git (pass `--no-patches` to `build-focus-pen-kc.sh` if upstream merges #50 later).
2. **Tablet ESP level**: Upstream's `EFI/UniXNU/Payloads/kernel.macho` and `[[entry]] id = "macos"` are **never overwritten**. Focus Pen files live exclusively in `EFI/UniXNU/Payloads/focus-pen/` plus a delimited `macos-focus-pen` entry in `EFI/UniXNU/unixnu.toml`.
3. **Fastboot level**: Uses `fastboot boot` (RAM-only, **never** `fastboot flash` on Android `boot_a`/`boot_b`).

## Local Windows Fastboot Incremental Patching

Connect Xiaomi Pad 8 Pro in Fastboot mode to your Windows PC:

### 1. Stage / Apply Focus Pen Overlay (Read-Only Safe First Run)
```powershell
.\tooling\focus-pen\fastboot-patch\apply-focus-pen-fastboot.ps1 `
  -InstallerImg "F:\刷机\mipad8pro\macos\v1.0.1-rc\piano-installer.img" `
  -UserlandTar ".\piano-focus-pen-macos-arm64.tar.gz" `
  -ChargerMode readonly
```
- Pass `-DryRun` first to generate & verify `piano-focus-pen-apply-readonly.img` without booting the device.
- Once read-only probing (`ioreg -r -c PianoPenCharger`) is verified, upgrade to wireless charging + magnetic auto-connect:
```powershell
.\tooling\focus-pen\fastboot-patch\apply-focus-pen-fastboot.ps1 `
  -InstallerImg "F:\刷机\mipad8pro\macos\v1.0.1-rc\piano-installer.img" `
  -UserlandTar ".\piano-focus-pen-macos-arm64.tar.gz" `
  -ChargerMode tx
```
- If you also built a Focus Pen KC (`kernel.macho`), pass `-PatchedKc path\to\kernel.macho`.

### 2. Clean Revert Before or After Upstream Updates
```powershell
.\tooling\focus-pen\fastboot-patch\apply-focus-pen-fastboot.ps1 `
  -InstallerImg "F:\刷机\mipad8pro\macos\v1.0.1-rc\piano-installer.img" `
  -Action revert
```
After any future upstream OTA or `piano-installer.img` upgrade, simply re-run step 1 with the new `piano-installer.img` — the patcher automatically inherits all new upstream boot arguments.
