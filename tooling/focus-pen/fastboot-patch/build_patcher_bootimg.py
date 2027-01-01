#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
"""Pure-Python Android Boot Image v2 + FAT32 + concatenated CPIO incremental
Focus Pen fastboot patcher builder for Xiaomi Pad 8 Pro (piano).

Takes ANY upstream `piano-installer.img` as a read-only base and emits a
non-destructive RAM-bootable `piano-focus-pen-patcher.img` (`fastboot boot`,
NEVER `fastboot flash` on Android boot_a/boot_b).

When booted via `fastboot boot piano-focus-pen-patcher.img`, `/init.focuspen`
locates the tablet's existing ESP (containing `EFI/UniXNU/unixnu.toml`),
applies or reverts the Focus Pen overlay under `EFI/UniXNU/Payloads/focus-pen/`
plus a delimited `macos-focus-pen` entry in `unixnu.toml` without touching
upstream's `macos` entry or `Payloads/kernel.macho`, syncs, and reboots.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import struct
import sys

try:
    import tomllib
except ModuleNotFoundError:  # pragma: no cover
    try:
        import tomli as tomllib  # type: ignore[no-redef]
    except ModuleNotFoundError:  # pragma: no cover
        from pip._vendor import tomli as tomllib  # type: ignore[no-redef]

BOOT_MAGIC = b"ANDROID!"
BOOT_HEADER_V2_SIZE = 1660
BEGIN_MARKER = "# >>> focus-pen-overlay-begin (managed by tooling/focus-pen; do not hand-edit) >>>"
END_MARKER = "# <<< focus-pen-overlay-end <<<"
DEFAULT_LINUX_ARGS = "acpi=off console=tty0 consoleblank=0 msm.skip_gpu=1 rdinit=/init.focuspen panic=30"

CHARGER_ARGS = {
    "readonly": "piano-pen-charger=1",
    "tx": "piano-pen-charger=2 piano-pen-charger-tx=1",
}


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) // alignment * alignment


def _is_power_of_two(n: int) -> bool:
    return n > 0 and (n & (n - 1)) == 0


# ---------------------------------------------------------------------------
# Minimal read-only FAT32 reader (for extracting upstream piano-installer.img)
# ---------------------------------------------------------------------------
class Fat32Reader:
    def __init__(self, image: bytes) -> None:
        if len(image) < 512:
            raise ValueError("FAT32 image shorter than 512 bytes")
        self.img = image
        self.bps, self.spc, self.res, self.nfats = struct.unpack_from("<HBHB", image, 11)
        if not _is_power_of_two(self.bps) or self.bps < 512 or self.bps > 4096 or self.spc == 0 or not _is_power_of_two(self.spc):
            raise ValueError(f"Unsupported FAT32 BPB: bps={self.bps}, spc={self.spc}")
        self.spf = struct.unpack_from("<I", image, 36)[0]
        self.root_clus = struct.unpack_from("<I", image, 44)[0]
        self.fat_off = self.res * self.bps
        self.fat_bytes = self.spf * self.bps
        self.data_off = (self.res + self.nfats * self.spf) * self.bps
        self.clus_bytes = self.spc * self.bps
        if self.spf == 0 or self.root_clus < 2 or self.data_off >= len(image):
            raise ValueError("Corrupted FAT32 geometry")

    def _next_cluster(self, c: int) -> int:
        entry_off = self.fat_off + c * 4
        if entry_off < self.fat_off or entry_off + 4 > self.fat_off + self.fat_bytes or entry_off + 4 > len(self.img):
            raise ValueError(f"FAT32 cluster {c} out of FAT bounds")
        return struct.unpack_from("<I", self.img, entry_off)[0] & 0x0FFFFFFF

    def _read_chain(self, start_clus: int) -> bytes:
        out = bytearray()
        c = start_clus
        seen = 0
        max_clus = max(1, (len(self.img) - self.data_off) // self.clus_bytes + 2)
        while 2 <= c < 0x0FFFFFF0:
            seen += 1
            if seen > max_clus:
                raise ValueError("FAT32 cluster chain cycle detected")
            off = self.data_off + (c - 2) * self.clus_bytes
            if off < self.data_off or off + self.clus_bytes > len(self.img):
                raise ValueError(f"FAT32 cluster {c} exceeds image bounds")
            out.extend(self.img[off : off + self.clus_bytes])
            c = self._next_cluster(c)
        if 0x0FFFFFF0 <= c <= 0x0FFFFFF7:
            raise ValueError(f"FAT32 reserved/bad cluster value 0x{c:08x}")
        return bytes(out)

    def _list_dir(self, clus: int) -> list[tuple[str, int, int, int]]:
        buf = self._read_chain(clus)
        lfn_parts: list[tuple[int, str]] = []
        entries: list[tuple[str, int, int, int]] = []
        for i in range(0, len(buf), 32):
            e = buf[i : i + 32]
            if len(e) < 32 or e[0] == 0x00:
                break
            if e[0] == 0xE5:
                lfn_parts.clear()
                continue
            attr = e[11]
            if attr == 0x0F:
                if e[0] & 0x40:
                    lfn_parts.clear()
                seq = e[0] & 0x1F
                chars = e[1:11] + e[14:26] + e[28:32]
                lfn_parts.append((seq, chars.decode("utf-16le", errors="replace").rstrip("\uffff\x00")))
                continue
            if attr & 0x08:  # volume label
                lfn_parts.clear()
                continue
            if lfn_parts:
                name = "".join(part for _, part in sorted(lfn_parts))
                lfn_parts.clear()
            else:
                stem = e[:8].decode("ascii", errors="replace").rstrip(" ")
                ext = e[8:11].decode("ascii", errors="replace").rstrip(" ")
                name = f"{stem}.{ext}" if ext else stem
            if name in (".", ".."):
                continue
            first_clus = (struct.unpack_from("<H", e, 20)[0] << 16) | struct.unpack_from("<H", e, 26)[0]
            size = struct.unpack_from("<I", e, 28)[0]
            entries.append((name, attr, first_clus, size))
        return entries

    def read_file(self, path: str) -> bytes:
        parts = [p for p in path.strip("/").split("/") if p]
        clus = self.root_clus
        for idx, part in enumerate(parts):
            match = None
            for name, attr, first_clus, size in self._list_dir(clus):
                if name.lower() == part.lower():
                    match = (attr, first_clus, size)
                    break
            if match is None:
                raise FileNotFoundError(f"FAT32 path not found: {path}")
            attr, first_clus, size = match
            if idx == len(parts) - 1:
                if attr & 0x10:
                    raise IsADirectoryError(f"FAT32 path is a directory: {path}")
                if size == 0:
                    return b""
                raw = self._read_chain(first_clus)
                if len(raw) < size:
                    raise ValueError(f"FAT32 truncated cluster chain for {path}: got {len(raw)} < {size}")
                return raw[:size]
            if not (attr & 0x10):
                raise NotADirectoryError(f"Not a directory in FAT32 path: {part}")
            clus = first_clus
        raise FileNotFoundError(path)


# ---------------------------------------------------------------------------
# Pure-Python FAT32 writer (supports nested directories, multi-cluster dirs, LFN)
# ---------------------------------------------------------------------------
def _make_short_name(name: str, used: set[bytes]) -> bytes:
    clean = name.upper()
    if "." in clean:
        stem, ext = clean.rsplit(".", 1)
    else:
        stem, ext = clean, ""
    valid = lambda s: "".join(c for c in s if c.isascii() and (c.isalnum() or c in "_-"))
    s = valid(stem) or "FILE"
    e = valid(ext)[:3]
    if len(s) <= 8 and clean == (f"{s}.{e}" if e else s):
        cand = f"{s:<8}{e:<3}".encode("ascii")
        if cand not in used:
            used.add(cand)
            return cand
    for n in range(1, 9999):
        suffix = f"~{n}"
        base = s[: 8 - len(suffix)] + suffix
        sn = f"{base:<8}{e:<3}".encode("ascii")
        if sn not in used:
            used.add(sn)
            return sn
    raise RuntimeError(f"Could not allocate 8.3 short name for {name!r}")


def _lfn_checksum(short_name: bytes) -> int:
    s = 0
    for b in short_name:
        s = (((s & 1) << 7) + (s >> 1) + b) & 0xFF
    return s


def _needs_lfn(name: str, short_name: bytes) -> bool:
    stem = short_name[:8].decode("ascii").rstrip(" ")
    ext = short_name[8:11].decode("ascii").rstrip(" ")
    recon = f"{stem}.{ext}" if ext else stem
    return recon != name


def _encode_dir_entry(name: str, attr: int, first_clus: int, size: int, used: set[bytes]) -> bytes:
    sn = _make_short_name(name, used)
    out = bytearray()
    if _needs_lfn(name, sn):
        csum = _lfn_checksum(sn)
        u16 = name.encode("utf-16le") + b"\x00\x00"
        while len(u16) % 26 != 0:
            u16 += b"\xff\xff"
        chunks = [u16[i : i + 26] for i in range(0, len(u16), 26)]
        for idx in range(len(chunks) - 1, -1, -1):
            seq = (idx + 1) | (0x40 if idx == len(chunks) - 1 else 0)
            c = chunks[idx]
            out.extend(struct.pack("<B10sBBB12sH4s", seq, c[0:10], 0x0F, 0, csum, c[10:22], 0, c[22:26]))
    clus_hi = (first_clus >> 16) & 0xFFFF
    clus_lo = first_clus & 0xFFFF
    out.extend(struct.pack("<11sBBBHHHHHHHI", sn, attr, 0, 0, 0, 0x5421, 0x5421, clus_hi, 0, 0x5421, clus_lo, size))
    return bytes(out)


def build_fat32_image(
    files: dict[str, bytes],
    volume_label: str = "PIANOFOCUS",
    strict_fat32: bool = True,
) -> bytes:
    """Build a valid FAT32 disk image in memory containing `files` (`'EFI/...' -> bytes`).

    Uses spc=1 (512 B/cluster, matching upstream piano-installer.img) and, when
    strict_fat32=True, guarantees >= 65526 data clusters per Microsoft FAT32 /
    EDK2 FatPkg specification.
    """
    bps = 512
    spc = 1
    clus_bytes = bps * spc
    reserved = 32
    nfats = 2

    root: dict = {}
    for rel_path, data in sorted(files.items()):
        parts = [p for p in rel_path.strip("/").split("/") if p]
        cur = root
        for d in parts[:-1]:
            cur = cur.setdefault(d, {})
        cur[parts[-1]] = data

    fat: list[int] = [0x0FFFFFF8, 0x0FFFFFFF]
    clusters: list[bytes] = []  # index 0 corresponds to cluster 2

    def alloc_chain(data: bytes) -> int:
        if not data:
            return 0
        n_clus = align_up(len(data), clus_bytes) // clus_bytes
        first = len(fat)
        for i in range(n_clus):
            chunk = data[i * clus_bytes : (i + 1) * clus_bytes]
            if len(chunk) < clus_bytes:
                chunk += b"\x00" * (clus_bytes - len(chunk))
            clusters.append(chunk)
            fat.append(0x0FFFFFFF if i == n_clus - 1 else first + i + 1)
        return first

    def write_dir_into(first_clus: int, raw: bytes) -> None:
        n_clus = max(1, align_up(len(raw), clus_bytes) // clus_bytes)
        cur_clus = first_clus
        for i in range(n_clus):
            chunk = raw[i * clus_bytes : (i + 1) * clus_bytes]
            if len(chunk) < clus_bytes:
                chunk += b"\x00" * (clus_bytes - len(chunk))
            clusters[cur_clus - 2] = chunk
            if i + 1 < n_clus:
                nxt = len(fat)
                fat[cur_clus] = nxt
                fat.append(0x0FFFFFFF)
                clusters.append(b"\x00" * clus_bytes)
                cur_clus = nxt
            else:
                fat[cur_clus] = 0x0FFFFFFF

    fat.append(0x0FFFFFFF)
    clusters.append(b"\x00" * clus_bytes)

    def write_dir(node: dict, my_clus: int, parent_clus: int, is_root: bool) -> None:
        buf = bytearray()
        used: set[bytes] = set()
        if is_root:
            lbl = volume_label.upper()[:11].ljust(11).encode("ascii")
            buf.extend(struct.pack("<11sBBBHHHHHHHI", lbl, 0x08, 0, 0, 0, 0x5421, 0x5421, 0, 0, 0x5421, 0, 0))
        else:
            for dot_name, target_clus in ((b".          ", my_clus), (b"..         ", parent_clus)):
                buf.extend(
                    struct.pack(
                        "<11sBBBHHHHHHHI",
                        dot_name,
                        0x10,
                        0,
                        0,
                        0,
                        0x5421,
                        0x5421,
                        (target_clus >> 16) & 0xFFFF,
                        0,
                        0x5421,
                        target_clus & 0xFFFF,
                        0,
                    )
                )
        for name, val in sorted(node.items()):
            if isinstance(val, dict):
                sub_clus = len(fat)
                fat.append(0x0FFFFFFF)
                clusters.append(b"\x00" * clus_bytes)
                write_dir(val, sub_clus, 0 if is_root else my_clus, is_root=False)
                buf.extend(_encode_dir_entry(name, 0x10, sub_clus, 0, used))
            else:
                f_clus = alloc_chain(val)
                buf.extend(_encode_dir_entry(name, 0x20, f_clus, len(val), used))
        write_dir_into(my_clus, bytes(buf))

    write_dir(root, 2, 0, is_root=True)

    min_clusters = 65536 if strict_fat32 else 0
    used_clusters = len(clusters)
    data_clusters = max(used_clusters, min_clusters)
    free_clusters = data_clusters - used_clusters
    fat_entries = data_clusters + 2
    spf = align_up(fat_entries * 4, bps) // bps
    total_sectors = reserved + nfats * spf + data_clusters * spc

    bpb = bytearray(bps)
    bpb[0:3] = b"\xeb\x58\x90"
    bpb[3:11] = b"mkfs.fat"
    struct.pack_into("<HBHBHHBHHHII", bpb, 11, bps, spc, reserved, nfats, 0, 0, 0xF8, 0, 63, 255, 0, total_sectors)
    struct.pack_into("<IHHIHH", bpb, 36, spf, 0, 0, 2, 1, 6)
    bpb[64] = 0x80
    bpb[66] = 0x29
    struct.pack_into("<I", bpb, 67, 0x20270102)
    bpb[71:82] = volume_label.upper()[:11].ljust(11).encode("ascii")
    bpb[82:90] = b"FAT32   "
    bpb[510:512] = b"\x55\xaa"

    fsinfo = bytearray(bps)
    struct.pack_into("<I", fsinfo, 0, 0x41615252)
    struct.pack_into("<I", fsinfo, 484, 0x61417272)
    struct.pack_into("<II", fsinfo, 488, free_clusters, len(fat))
    fsinfo[510:512] = b"\x55\xaa"

    fat_bytes = bytearray(spf * bps)
    for idx, val in enumerate(fat):
        struct.pack_into("<I", fat_bytes, idx * 4, val)

    img = bytearray()
    img.extend(bpb)
    img.extend(fsinfo)
    img.extend(b"\x00" * (4 * bps))
    img.extend(bpb)
    img.extend(b"\x00" * ((reserved - 7) * bps))
    for _ in range(nfats):
        img.extend(fat_bytes)
    for c in clusters:
        img.extend(c)
    if free_clusters > 0:
        img.extend(b"\x00" * (free_clusters * clus_bytes))
    return bytes(img)


# ---------------------------------------------------------------------------
# SVR4 newc CPIO builder (concatenated onto upstream initrd.gz)
# ---------------------------------------------------------------------------
def build_newc_cpio_gz(entries: list[tuple[str, int, bytes]]) -> bytes:
    """Create a gzip-compressed SVR4 newc (`070701`) CPIO archive."""
    buf = bytearray()
    ino = 900001
    for name, mode, data in entries:
        clean_name = name.lstrip("/")
        name_bytes = clean_name.encode("utf-8") + b"\x00"
        hdr = (
            f"070701"
            f"{ino:08x}"
            f"{mode:08x}"
            f"{0:08x}{0:08x}"
            f"{1:08x}{0:08x}"
            f"{len(data):08x}"
            f"{0:08x}{0:08x}{0:08x}{0:08x}"
            f"{len(name_bytes):08x}"
            f"{0:08x}"
        ).encode("ascii")
        buf.extend(hdr)
        buf.extend(name_bytes)
        while len(buf) % 4 != 0:
            buf.append(0)
        buf.extend(data)
        while len(buf) % 4 != 0:
            buf.append(0)
        ino += 1
    trailer = b"TRAILER!!!\x00"
    buf.extend(
        (
            f"070701{0:08x}{0:08x}{0:08x}{0:08x}{1:08x}{0:08x}{0:08x}"
            f"{0:08x}{0:08x}{0:08x}{0:08x}{len(trailer):08x}{0:08x}"
        ).encode("ascii")
    )
    buf.extend(trailer)
    while len(buf) % 4 != 0:
        buf.append(0)

    out = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=out, mtime=0) as gz:
        gz.write(buf)
    return out.getvalue()


def generate_init_focuspen_script() -> bytes:
    """POSIX /bin/sh RAM-boot init script that safely patches or reverts ESP."""
    script = f"""#!/bin/sh
set -u
PATH=/sbin:/usr/sbin:/bin:/usr/bin
export PATH

mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true

ESP_MOUNTED=0
UX=""
TOML=""
PDIR=""

log() {{
  echo "[FocusPen-Patcher] $*"
  [ -w /dev/tty0 ] && echo "[FocusPen-Patcher] $*" > /dev/tty0 2>/dev/null || true
}}

cleanup_esp() {{
  if [ "$ESP_MOUNTED" = "1" ]; then
    [ -n "$TOML" ] && rm -f "$TOML.tmp" "$TOML.clean" "$TOML.new" 2>/dev/null || true
    [ -n "$PDIR" ] && rm -f "$PDIR"/*.tmp 2>/dev/null || true
    sync || true
    umount /mnt/esp 2>/dev/null || true
    ESP_MOUNTED=0
  fi
}}

do_reboot() {{
  cleanup_esp
  reboot -f || echo b > /proc/sysrq-trigger
  while :; do sleep 60; done
}}

fail_and_reboot() {{
  log "ERROR: $*"
  log "Cleaning up and unmounting ESP safely. Upstream partitions untouched. Rebooting in 8s..."
  cleanup_esp
  sleep 8
  do_reboot
}}

trap 'fail_and_reboot "unexpected command failure"' EXIT

[ -f /focus-pen-payload/meta.env ] || fail_and_reboot "missing /focus-pen-payload/meta.env"
. /focus-pen-payload/meta.env

log "Xiaomi Pad 8 Pro Focus Pen incremental patcher (action=$FOCUS_PEN_ACTION, mode=$FOCUS_PEN_MODE)"
log "Waiting for UFS block devices..."
sleep 2

mkdir -p /mnt/esp || fail_and_reboot "mkdir /mnt/esp failed"
ESP_DEV=""
for try in 1 2 3 4 5; do
  for dev in /dev/sd*[0-9] /dev/nvme*p[0-9]* /dev/mmcblk*p[0-9]*; do
    [ -b "$dev" ] || continue
    if mount -t vfat -o ro "$dev" /mnt/esp 2>/dev/null; then
      if [ -f /mnt/esp/EFI/UniXNU/unixnu.toml ]; then
        ESP_DEV="$dev"
        umount /mnt/esp 2>/dev/null || true
        break
      fi
      umount /mnt/esp 2>/dev/null || true
    fi
  done
  [ -n "$ESP_DEV" ] && break
  sleep 1
done

[ -n "$ESP_DEV" ] || fail_and_reboot "Could not locate ESP containing EFI/UniXNU/unixnu.toml"
log "Found ESP on $ESP_DEV"

if ! mount -t vfat -o rw,utf8 "$ESP_DEV" /mnt/esp 2>/dev/null; then
  mount -t vfat -o rw "$ESP_DEV" /mnt/esp || fail_and_reboot "Failed to mount $ESP_DEV rw"
fi
ESP_MOUNTED=1

UX=/mnt/esp/EFI/UniXNU
TOML="$UX/unixnu.toml"
PDIR="$UX/Payloads/focus-pen"
BEGIN='{BEGIN_MARKER}'
END='{END_MARKER}'

# Strip Focus Pen overlay block; normalizes CRLF and fails closed on unbalanced markers.
strip_overlay() {{
  awk -v b="$BEGIN" -v e="$END" '
    {{ sub(/\\r$/, "") }}
    $0 == b {{
      if (skip) {{ bad=1; exit 2 }}
      skip=1; nb++; next
    }}
    $0 == e {{
      if (!skip) {{ bad=1; exit 2 }}
      skip=0; ne++; next
    }}
    !skip {{ print }}
    END {{
      if (bad || skip || nb != ne) exit 2
    }}
  ' "$1" > "$2" || return 1
  [ -s "$2" ] || return 1
}}

if [ "$FOCUS_PEN_ACTION" = "revert" ]; then
  log "Reverting Focus Pen overlay (upstream macOS untouched)..."
  strip_overlay "$TOML" "$TOML.tmp" || fail_and_reboot "Unbalanced markers or empty unixnu.toml during revert"
  mv "$TOML.tmp" "$TOML" || fail_and_reboot "Failed to update unixnu.toml"
  rm -rf "$PDIR" || fail_and_reboot "Failed to remove Payloads/focus-pen"
  trap - EXIT
  log "Revert complete! Rebooting in 3 seconds..."
  cleanup_esp
  sleep 3
  do_reboot
fi

strip_overlay "$TOML" "$TOML.clean" || fail_and_reboot "Corrupted or unbalanced Focus Pen markers in unixnu.toml"
if [ ! -f "$UX/unixnu.toml.pre-focus-pen.bak" ]; then
  cp "$TOML.clean" "$UX/unixnu.toml.pre-focus-pen.bak" || fail_and_reboot "Failed to write unixnu.toml backup"
fi
mkdir -p "$PDIR" || fail_and_reboot "Failed to create $PDIR"

# Extract upstream macos entry path, initrd, and args cleanly (order-independent, handles CRLF & single/double quotes).
extract_macos_field() {{
  awk -v want="$1" '
    function flush() {{
      if (in_e && id == "macos" && val != "") {{ print val; found=1; exit }}
    }}
    function unquote(line,   q, s) {{
      sub(/^[[:space:]]*[A-Za-z0-9_]+[[:space:]]*=[[:space:]]*/, "", line)
      q = substr(line, 1, 1)
      if (q == "\\"" || q == "'"'"'") {{
        s = substr(line, 2)
        sub(q ".*$", "", s)
        return s
      }}
      return ""
    }}
    {{ sub(/\\r$/, "") }}
    /^[[:space:]]*\\[\\[entry\\]\\]/ {{ flush(); in_e=1; id=""; val=""; next }}
    /^[[:space:]]*\\[/ {{ flush(); in_e=0; next }}
    in_e && /^[[:space:]]*id[[:space:]]*=/ {{ id = unquote($0) }}
    in_e && $0 ~ ("^[[:space:]]*" want "[[:space:]]*=") {{ val = unquote($0) }}
    END {{ if (!found) flush() }}
  ' "$TOML.clean"
}}

UP_PATH="$(extract_macos_field path)"
UP_INITRD="$(extract_macos_field initrd)"
UP_ARGS="$(extract_macos_field args)"

[ -n "$UP_PATH" ] || UP_PATH="kernel.macho"
[ -n "$UP_INITRD" ] || UP_INITRD="scratch-data.img"

verify_sha256() {{
  if [ -z "$2" ]; then return 0; fi
  if ! command -v sha256sum >/dev/null 2>&1; then
    log "WARNING: sha256sum unavailable in initrd; skipping checksum for $1"
    return 0
  fi
  GOT="$(sha256sum "$1" | awk '{{print $1}}')"
  [ "$GOT" = "$2" ] || fail_and_reboot "SHA-256 mismatch for $1 (got $GOT, want $2)"
}}

USE_CUSTOM_KC=0
if [ -f /focus-pen-payload/kernel.macho ]; then
  UP_BASE=""
  if [ -f "$UX/$UP_PATH.adt" ]; then
    UP_BASE="$UX/$UP_PATH"
  elif [ -f "$UX/Payloads/$UP_PATH.adt" ]; then
    UP_BASE="$UX/Payloads/$UP_PATH"
  fi
  if [ -z "$UP_BASE" ] || [ ! -f "$UP_BASE.trustcache" ]; then
    fail_and_reboot "Cannot stage custom KC: missing upstream .adt/.trustcache beside $UP_PATH"
  fi
  log "Installing Focus Pen KC to Payloads/focus-pen/kernel.macho (upstream untouched)..."
  cp /focus-pen-payload/kernel.macho "$PDIR/kernel.macho.tmp" || fail_and_reboot "Failed to copy Focus Pen KC"
  verify_sha256 "$PDIR/kernel.macho.tmp" "${{FOCUS_PEN_KC_SHA256:-}}"
  mv "$PDIR/kernel.macho.tmp" "$PDIR/kernel.macho" || fail_and_reboot "Failed to commit Focus Pen KC"
  cp "$UP_BASE.adt" "$PDIR/kernel.macho.adt.tmp" && mv "$PDIR/kernel.macho.adt.tmp" "$PDIR/kernel.macho.adt" || fail_and_reboot "Failed to mirror .adt"
  cp "$UP_BASE.trustcache" "$PDIR/kernel.macho.trustcache.tmp" && mv "$PDIR/kernel.macho.trustcache.tmp" "$PDIR/kernel.macho.trustcache" || fail_and_reboot "Failed to mirror .trustcache"
  if [ -f "$UP_BASE.gpuaddon" ]; then
    cp "$UP_BASE.gpuaddon" "$PDIR/kernel.macho.gpuaddon.tmp" && mv "$PDIR/kernel.macho.gpuaddon.tmp" "$PDIR/kernel.macho.gpuaddon" || fail_and_reboot "Failed to mirror .gpuaddon"
  else
    rm -f "$PDIR/kernel.macho.gpuaddon"
  fi
  USE_CUSTOM_KC=1
else
  # Never pair a stale custom KC with a newly upgraded upstream ADT/trustcache.
  rm -f "$PDIR/kernel.macho" "$PDIR/kernel.macho.adt" "$PDIR/kernel.macho.trustcache" "$PDIR/kernel.macho.gpuaddon"
fi

if [ -f /focus-pen-payload/piano-focus-pen-macos-arm64.tar.gz ]; then
  log "Staging macOS Focus Pen userland bundle to Payloads/focus-pen/..."
  cp /focus-pen-payload/piano-focus-pen-macos-arm64.tar.gz "$PDIR/piano-focus-pen-macos-arm64.tar.gz.tmp" || fail_and_reboot "Failed to copy userland tar"
  verify_sha256 "$PDIR/piano-focus-pen-macos-arm64.tar.gz.tmp" "${{FOCUS_PEN_USERLAND_SHA256:-}}"
  mv "$PDIR/piano-focus-pen-macos-arm64.tar.gz.tmp" "$PDIR/piano-focus-pen-macos-arm64.tar.gz" || fail_and_reboot "Failed to commit userland tar"
fi

KC_PATH="$UP_PATH"
[ "$USE_CUSTOM_KC" = "1" ] && KC_PATH="Payloads/focus-pen/kernel.macho"

# Strip prior piano-pen-charger* tokens and keep any k27 0066 split selector (piano-boot-args=*) last.
NEW_ARGS="$(printf '%s\n' "$UP_ARGS" | awk -v add="$FOCUS_PEN_CHARGER_ARGS" '{{
  out=""; sel=""
  for (i=1; i<=NF; i++) {{
    if ($i ~ /^piano-pen-charger/) continue
    if ($i ~ /^piano-boot-args=/) {{ sel=$i; continue }}
    out = (out == "" ? $i : out " " $i)
  }}
  out = (out == "" ? add : out " " add)
  if (sel != "") out = out " " sel
  print out
}}')"

ARG_LEN="$(printf '%s' "$NEW_ARGS" | wc -c)"
[ "$ARG_LEN" -le 999 ] || fail_and_reboot "Boot args length $ARG_LEN exceeds 999-byte DarwinBoot budget"

{{
  cat "$TOML.clean"
  printf '\n%s\n' "$BEGIN"
  printf '[[entry]]\n'
  printf 'id = "macos-focus-pen"\n'
  printf 'title = "macOS (Focus Pen)"\n'
  printf 'type = "xnu"\n'
  printf 'path = "%s"\n' "$KC_PATH"
  printf 'initrd = "%s"\n' "$UP_INITRD"
  printf 'args = "%s"\n' "$NEW_ARGS"
  printf '%s\n' "$END"
}} > "$TOML.new" || fail_and_reboot "Failed to generate updated unixnu.toml"

[ -s "$TOML.new" ] || fail_and_reboot "Generated unixnu.toml is empty"
mv "$TOML.new" "$TOML" || fail_and_reboot "Failed to commit updated unixnu.toml"
rm -f "$TOML.clean"

trap - EXIT
log "Focus Pen overlay applied cleanly! Select 'macOS (Focus Pen)' in Silk2 UEFI."
log "Rebooting in 3 seconds..."
cleanup_esp
sleep 3
do_reboot
"""
    return script.encode("utf-8")


# ---------------------------------------------------------------------------
# Android Boot Image v2 unpack / repack
# ---------------------------------------------------------------------------
def parse_bootimg_v2(data: bytes) -> dict:
    if len(data) < BOOT_HEADER_V2_SIZE or data[:8] != BOOT_MAGIC:
        raise ValueError("Input is not a valid ANDROID! boot image")
    ksize, kaddr, rsize, raddr, ssize, saddr, tags, psize, hv, osver = struct.unpack_from("<10I", data, 8)
    if hv != 2:
        raise ValueError(f"Expected Android boot image header v2, got v{hv}")
    if not _is_power_of_two(psize) or psize < BOOT_HEADER_V2_SIZE or psize > len(data):
        raise ValueError(f"Invalid Android boot image page_size: {psize}")
    name = data[48:64]
    cmdline = data[64:576].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    extra_cmdline = data[608:1632].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    rec_dtbo_size, rec_dtbo_off, hdr_size = struct.unpack_from("<IQI", data, 1632)
    dtb_size, dtb_addr = struct.unpack_from("<IQ", data, 1648)

    off = psize
    needed = (
        psize
        + align_up(ksize, psize)
        + align_up(rsize, psize)
        + align_up(ssize, psize)
        + align_up(rec_dtbo_size, psize)
        + align_up(dtb_size, psize)
    )
    if needed > len(data):
        raise ValueError(f"Truncated Android boot image: header needs {needed} bytes, got {len(data)}")

    kernel = data[off : off + ksize]
    off += align_up(ksize, psize)
    ramdisk = data[off : off + rsize]
    off += align_up(rsize, psize)
    second = data[off : off + ssize]
    off += align_up(ssize, psize)
    rec_dtbo = data[off : off + rec_dtbo_size]
    off += align_up(rec_dtbo_size, psize)
    dtb = data[off : off + dtb_size]

    return {
        "kaddr": kaddr,
        "raddr": raddr,
        "saddr": saddr,
        "tags": tags,
        "psize": psize,
        "osver": osver,
        "name": name,
        "cmdline": cmdline,
        "extra_cmdline": extra_cmdline,
        "dtb_addr": dtb_addr,
        "kernel": kernel,
        "ramdisk": ramdisk,
        "second": second,
        "rec_dtbo": rec_dtbo,
        "dtb": dtb,
    }


def pack_bootimg_v2(meta: dict, new_ramdisk: bytes, new_cmdline: str) -> bytes:
    psize = meta["psize"]
    if not _is_power_of_two(psize) or psize < BOOT_HEADER_V2_SIZE:
        raise ValueError(f"Invalid boot image page_size: {psize}")
    kernel = meta["kernel"]
    second = meta["second"]
    rec_dtbo = meta["rec_dtbo"]
    dtb = meta["dtb"]

    sha = hashlib.sha1()
    for blob in (kernel, new_ramdisk, second):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    sha.update(rec_dtbo)
    sha.update(struct.pack("<I", len(rec_dtbo)))
    sha.update(dtb)
    sha.update(struct.pack("<I", len(dtb)))
    digest = sha.digest().ljust(32, b"\x00")

    cmd_bytes = new_cmdline.encode("ascii")
    if len(cmd_bytes) >= 512:
        raise ValueError("Boot image cmdline exceeds 511 bytes")

    hdr = bytearray(psize)
    hdr[0:8] = BOOT_MAGIC
    struct.pack_into(
        "<10I",
        hdr,
        8,
        len(kernel),
        meta["kaddr"],
        len(new_ramdisk),
        meta["raddr"],
        len(second),
        meta["saddr"],
        meta["tags"],
        psize,
        2,
        meta["osver"],
    )
    hdr[48:64] = meta["name"][:16].ljust(16, b"\x00")
    hdr[64 : 64 + len(cmd_bytes)] = cmd_bytes
    hdr[576:608] = digest
    rec_off = psize + align_up(len(kernel), psize) + align_up(len(new_ramdisk), psize) + align_up(len(second), psize)
    struct.pack_into("<IQI", hdr, 1632, len(rec_dtbo), rec_off if rec_dtbo else 0, BOOT_HEADER_V2_SIZE)
    struct.pack_into("<IQ", hdr, 1648, len(dtb), meta["dtb_addr"])

    out = bytearray(hdr)
    for blob in (kernel, new_ramdisk, second, rec_dtbo, dtb):
        if blob:
            out.extend(blob)
            rem = len(blob) % psize
            if rem:
                out.extend(b"\x00" * (psize - rem))
    return bytes(out)


def _derive_patcher_linux_args(upstream_toml_bytes: bytes | None, bootimg_cmdline: str) -> str:
    """Inherit upstream SoC kernel flags while swapping rdinit=/init.focuspen."""
    base = ""
    if upstream_toml_bytes:
        try:
            parsed = tomllib.loads(upstream_toml_bytes.decode("utf-8"))
            for e in parsed.get("entry", []):
                if isinstance(e, dict) and e.get("type") == "linux" and isinstance(e.get("args"), str):
                    base = e["args"]
                    break
        except Exception:
            base = ""
    if not base:
        base = bootimg_cmdline.strip() or DEFAULT_LINUX_ARGS

    tokens = []
    has_rdinit = False
    for tok in base.split():
        if tok.startswith("piano_channel_url="):
            continue
        if tok.startswith("rdinit="):
            tokens.append("rdinit=/init.focuspen")
            has_rdinit = True
        else:
            tokens.append(tok)
    if not has_rdinit:
        tokens.append("rdinit=/init.focuspen")
    return " ".join(tokens)


def build_patcher_image(
    installer_img: Path,
    output_img: Path,
    action: str = "apply",
    mode: str = "readonly",
    patched_kc: Path | None = None,
    userland_tar: Path | None = None,
) -> dict[str, object]:
    if action not in ("apply", "revert"):
        raise ValueError(f"Unsupported action: {action!r}")
    if mode not in CHARGER_ARGS:
        raise ValueError(f"Unsupported mode: {mode!r}")

    meta = parse_bootimg_v2(installer_img.read_bytes())
    fat = Fat32Reader(meta["ramdisk"])
    vmlinuz = fat.read_file("EFI/UniXNU/Installer/vmlinuz")
    dtb = fat.read_file("EFI/UniXNU/Installer/board.dtb")
    initrd_base = fat.read_file("EFI/UniXNU/Installer/initrd.gz")
    if len(initrd_base) < 2 or initrd_base[:2] != b"\x1f\x8b":
        raise ValueError(f"Upstream initrd.gz is not gzip-compressed (magic={initrd_base[:4].hex()})")

    try:
        upstream_toml = fat.read_file("EFI/UniXNU/unixnu.toml")
    except FileNotFoundError:
        upstream_toml = None
    try:
        logo = fat.read_file("EFI/UniXNU/logo.bmp")
    except FileNotFoundError:
        logo = b""

    cpio_entries: list[tuple[str, int, bytes]] = [
        ("init.focuspen", 0o100755, generate_init_focuspen_script()),
        ("focus-pen-payload", 0o040755, b""),
    ]
    meta_lines = [
        f'FOCUS_PEN_ACTION="{action}"',
        f'FOCUS_PEN_MODE="{mode}"',
        f'FOCUS_PEN_CHARGER_ARGS="{CHARGER_ARGS[mode]}"',
    ]
    kc_sha = ""
    if patched_kc is not None:
        kc_bytes = patched_kc.read_bytes()
        kc_sha = hashlib.sha256(kc_bytes).hexdigest()
        meta_lines.append(f'FOCUS_PEN_KC_SHA256="{kc_sha}"')
        cpio_entries.append(("focus-pen-payload/kernel.macho", 0o100644, kc_bytes))
    userland_sha = ""
    if userland_tar is not None:
        ul_bytes = userland_tar.read_bytes()
        userland_sha = hashlib.sha256(ul_bytes).hexdigest()
        meta_lines.append(f'FOCUS_PEN_USERLAND_SHA256="{userland_sha}"')
        cpio_entries.append(("focus-pen-payload/piano-focus-pen-macos-arm64.tar.gz", 0o100644, ul_bytes))

    cpio_entries.append(("focus-pen-payload/meta.env", 0o100644, ("\n".join(meta_lines) + "\n").encode("utf-8")))
    overlay_gz = build_newc_cpio_gz(cpio_entries)
    initrd_combined = initrd_base + overlay_gz

    linux_args = _derive_patcher_linux_args(upstream_toml, meta["cmdline"])
    safe_args = linux_args.replace("\\", "\\\\").replace('"', '\\"')
    unixnu_toml = (
        "version = 1\n\n"
        "[boot]\n"
        "timeout = 2\n"
        'default = "focus-pen-patcher"\n'
        "connect_all = true\n\n"
        "[kits]\n"
        "autoload = false\n\n"
        "[ui]\n"
        'title = "Xiaomi Pad 8 Pro - Focus Pen Patcher"\n'
        'layout = "landscape"\n'
        + ('logo = true\nlogo_bmp = "logo.bmp"\n' if logo else "")
        + "boot_splash = true\n"
        "splash_hold_ms = 0\n\n"
        "[[entry]]\n"
        'id = "focus-pen-patcher"\n'
        f'title = "Focus Pen Patcher ({action}/{mode})"\n'
        'type = "linux"\n'
        'path = "Installer/vmlinuz"\n'
        'dtb = "Installer/board.dtb"\n'
        'initrd = "Installer/initrd.gz"\n'
        f'args = "{safe_args}"\n\n'
        "[[entry]]\n"
        'id = "fastboot"\n'
        'title = "Fastboot"\n'
        'type = "action"\n'
        'action = "fastboot"\n'
    ).encode("utf-8")

    fat_files: dict[str, bytes] = {
        "EFI/UniXNU/Installer/vmlinuz": vmlinuz,
        "EFI/UniXNU/Installer/board.dtb": dtb,
        "EFI/UniXNU/Installer/initrd.gz": initrd_combined,
        "EFI/UniXNU/unixnu.toml": unixnu_toml,
    }
    if logo:
        fat_files["EFI/UniXNU/logo.bmp"] = logo

    new_ramdisk = build_fat32_image(fat_files, strict_fat32=True)
    new_boot = pack_bootimg_v2(meta, new_ramdisk, linux_args)

    output_img.parent.mkdir(parents=True, exist_ok=True)
    output_img.write_bytes(new_boot)

    # Read-back verification
    vmeta = parse_bootimg_v2(output_img.read_bytes())
    vfat = Fat32Reader(vmeta["ramdisk"])
    vtoml = vfat.read_file("EFI/UniXNU/unixnu.toml").decode("utf-8")
    if "rdinit=/init.focuspen" not in vtoml:
        raise RuntimeError("Verification failed: unixnu.toml missing rdinit=/init.focuspen")
    vinitrd = vfat.read_file("EFI/UniXNU/Installer/initrd.gz")
    if not vinitrd.endswith(overlay_gz):
        raise RuntimeError("Verification failed: concatenated Focus Pen CPIO overlay mismatch")

    return {
        "output": str(output_img),
        "size_bytes": len(new_boot),
        "sha256": hashlib.sha256(new_boot).hexdigest(),
        "action": action,
        "mode": mode,
        "linux_args": linux_args,
        "overlay_gz_bytes": len(overlay_gz),
        "kc_sha256": kc_sha,
        "userland_sha256": userland_sha,
    }


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--installer-img", type=Path, required=True, help="Upstream piano-installer.img (read-only base)")
    p.add_argument("--output", type=Path, required=True, help="Output RAM-bootable piano-focus-pen-patcher.img")
    p.add_argument("--action", choices=("apply", "revert"), default="apply")
    p.add_argument("--mode", choices=sorted(CHARGER_ARGS), default="readonly")
    p.add_argument("--patched-kc", type=Path, default=None, help="Optional Focus Pen patched kernel.macho")
    p.add_argument("--userland-tar", type=Path, default=None, help="Optional piano-focus-pen-macos-arm64.tar.gz")
    args = p.parse_args(argv)

    info = build_patcher_image(
        installer_img=args.installer_img,
        output_img=args.output,
        action=args.action,
        mode=args.mode,
        patched_kc=args.patched_kc,
        userland_tar=args.userland_tar,
    )
    print(json.dumps(info, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
