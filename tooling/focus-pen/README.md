# Xiaomi Focus Pen Zero-Conflict Overlay & Fastboot Incremental Patcher

This directory keeps all Xiaomi Focus Pen (`M80p` / `P81c` Pro) integration strictly additive so your fork never conflicts with upstream `mccding/Snapdragon8Elite-Hackintosh` updates.

## Why Zero Upstream Conflicts?
1. **Git level**: Zero upstream files are modified (`git diff --diff-filter=MD origin/main...HEAD` is empty). `tooling/focus-pen/build-focus-pen-kc.sh` hooks into upstream's `build-native-image.sh` via `PIANO_EXTRA_KEXTS`.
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
