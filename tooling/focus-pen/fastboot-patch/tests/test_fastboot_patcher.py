#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
"""Unit tests for the zero-conflict Focus Pen ESP overlay & Fastboot patcher."""
from __future__ import annotations

import gzip
import io
from pathlib import Path
import struct
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(HERE))

import build_patcher_bootimg as bpb  # noqa: E402
import patch_esp_focus_pen as pef  # noqa: E402

SAMPLE_TOML = """version = 1

[boot]
timeout = 5
default = "macos"
connect_all = true

[kits]
autoload = false

[[entry]]
id = "macos"
title = "macOS"
type = "xnu"
path = "kernel.macho"
initrd = "scratch-data.img"
args = "native-ufs-root-part=macos piano-touch=2 piano-bt=4 data-persist=2"

[[entry]]
id = "android"
title = "HyperOS"
type = "android"
"""


def make_synthetic_installer_img(dst: Path, linux_args: str = "acpi=off console=tty0 msm.skip_gpu=1 rdinit=/init piano_custom_flag=42") -> Path:
    base_cpio = bpb.build_newc_cpio_gz([("init", 0o100755, b"#!/bin/sh\necho base\n")])
    toml_bytes = (
        "version = 1\n[boot]\ndefault = \"linux\"\n\n[[entry]]\nid = \"linux\"\ntype = \"linux\"\n"
        f'args = "{linux_args}"\n'
    ).encode("utf-8")
    fat = bpb.build_fat32_image(
        {
            "EFI/UniXNU/Installer/vmlinuz": b"FAKE_LINUX_KERNEL_" * 128,
            "EFI/UniXNU/Installer/board.dtb": b"\xd0\x0d\xfe\xed" + b"\x00" * 508,
            "EFI/UniXNU/Installer/initrd.gz": base_cpio,
            "EFI/UniXNU/logo.bmp": b"BM" + b"\x00" * 62,
            "EFI/UniXNU/unixnu.toml": toml_bytes,
        },
        strict_fat32=False,
    )
    meta = {
        "kaddr": 0x00008000,
        "raddr": 0x01000000,
        "saddr": 0x00F00000,
        "tags": 0x00000100,
        "psize": 4096,
        "osver": 0,
        "name": b"piano-test".ljust(16, b"\x00"),
        "dtb_addr": 0x01F00000,
        "kernel": b"UEFI_FD_STUB____" * 64,
        "second": b"",
        "rec_dtbo": b"",
        "dtb": b"\xd0\x0d\xfe\xed" + b"\x00" * 252,
    }
    raw = bpb.pack_bootimg_v2(meta, fat, linux_args)
    dst.write_bytes(raw)
    return dst


def list_cpio_names_from_concatenated_gz(gz_bytes: bytes) -> dict[str, bytes]:
    out: dict[str, bytes] = {}
    with gzip.GzipFile(fileobj=io.BytesIO(gz_bytes), mode="rb") as gz:
        dec = gz.read()
    pos = 0
    while pos + 110 <= len(dec) and dec[pos : pos + 6] == b"070701":
        namesize = int(dec[pos + 94 : pos + 102], 16)
        filesize = int(dec[pos + 54 : pos + 62], 16)
        name = dec[pos + 110 : pos + 110 + namesize - 1].decode("utf-8")
        data_start = (pos + 110 + namesize + 3) & ~3
        data = dec[data_start : data_start + filesize]
        pos = (data_start + filesize + 3) & ~3
        if name == "TRAILER!!!":
            while pos < len(dec) and dec[pos : pos + 6] != b"070701":
                pos += 1
            continue
        out[name] = data
    return out


class TestEspOverlay(unittest.TestCase):
    def test_apply_idempotent_upstream_update_gpuaddon_and_revert(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            esp = Path(td) / "esp"
            ux = esp / "EFI" / "UniXNU"
            (ux / "Payloads").mkdir(parents=True)
            upstream_kc = ux / "Payloads" / "kernel.macho"
            upstream_kc.write_bytes(b"UPSTREAM_KC_V1")
            (ux / "Payloads" / "kernel.macho.adt").write_bytes(b"ADT_V1")
            (ux / "Payloads" / "kernel.macho.trustcache").write_bytes(b"TRUST_V1")
            (ux / "Payloads" / "kernel.macho.gpuaddon").write_bytes(b"GPU_V1")
            toml = ux / "unixnu.toml"
            # Test CRLF input too
            toml.write_text(SAMPLE_TOML.replace("\n", "\r\n"), encoding="utf-8", newline="")

            fake_kc = Path(td) / "focus_kc.bin"
            fake_kc.write_bytes(b"FOCUS_PEN_KC_BYTES")
            fake_ul = Path(td) / "userland.tar.gz"
            fake_ul.write_bytes(b"USERLAND_TAR_BYTES")

            # 1. Apply in readonly mode with custom KC -> mirrors .adt, .trustcache, .gpuaddon
            res1 = pef.apply_overlay(esp, mode="readonly", patched_kc=fake_kc, userland_tar=fake_ul)
            self.assertTrue(res1["use_custom_kc"])
            self.assertEqual(upstream_kc.read_bytes(), b"UPSTREAM_KC_V1")
            self.assertEqual((ux / "Payloads" / "focus-pen" / "kernel.macho.adt").read_bytes(), b"ADT_V1")
            self.assertEqual((ux / "Payloads" / "focus-pen" / "kernel.macho.trustcache").read_bytes(), b"TRUST_V1")
            self.assertEqual((ux / "Payloads" / "focus-pen" / "kernel.macho.gpuaddon").read_bytes(), b"GPU_V1")
            text1 = toml.read_text(encoding="utf-8")
            self.assertIn('id = "macos-focus-pen"', text1)
            self.assertIn("piano-pen-charger=1", text1)
            self.assertEqual(text1.count(pef.BEGIN_MARKER), 1)

            # 2. If upstream drops .gpuaddon and we re-apply with custom KC, stale .gpuaddon is removed
            (ux / "Payloads" / "kernel.macho.gpuaddon").unlink()
            pef.apply_overlay(esp, mode="tx", patched_kc=fake_kc)
            self.assertFalse((ux / "Payloads" / "focus-pen" / "kernel.macho.gpuaddon").exists())
            text2 = toml.read_text(encoding="utf-8")
            self.assertEqual(text2.count(pef.BEGIN_MARKER), 1)
            self.assertIn("piano-pen-charger=2 piano-pen-charger-tx=1", text2)
            self.assertNotIn("piano-pen-charger=1", text2)

            # 3. Simulate upstream OTA overwriting unixnu.toml + kernel.macho; re-apply WITHOUT --patched-kc
            # MUST NOT reuse stale custom KC (avoids pairing old KC with new upstream ADT)
            upstream_v2_toml = SAMPLE_TOML.replace("piano-bt=4", "piano-bt=5 piano-new-flag=1")
            toml.write_text(upstream_v2_toml, encoding="utf-8", newline="\n")
            upstream_kc.write_bytes(b"UPSTREAM_KC_V2")

            res3 = pef.apply_overlay(esp, mode="readonly")
            self.assertFalse(res3["use_custom_kc"])
            self.assertFalse((ux / "Payloads" / "focus-pen" / "kernel.macho").exists())
            text3 = toml.read_text(encoding="utf-8")
            self.assertIn('path = "kernel.macho"', text3)
            self.assertIn("piano-bt=5 piano-new-flag=1 data-persist=2 piano-pen-charger=1", text3)

            # 4. Revert restores exact upstream v2 unixnu.toml & cleans Payloads/focus-pen
            rev = pef.revert_overlay(esp)
            self.assertTrue(rev["removed_block"])
            self.assertTrue(rev["removed_payload_dir"])
            self.assertEqual(toml.read_text(encoding="utf-8"), upstream_v2_toml)
            self.assertFalse((ux / "Payloads" / "focus-pen").exists())

    def test_unbalanced_markers_fail_closed(self) -> None:
        corrupted = SAMPLE_TOML + "\n" + pef.BEGIN_MARKER + "\n[[entry]]\nid = \"macos-focus-pen\"\n"
        with self.assertRaises(ValueError):
            pef.strip_overlay_block(corrupted)

    def test_split_boot_args_kept_last_and_budget_enforced(self) -> None:
        joined, warnings = pef.build_focus_pen_args(
            "native-ufs-root-part=macos piano-touch=2 piano-boot-args=ram",
            mode="readonly",
        )
        self.assertTrue(joined.endswith("piano-pen-charger=1 piano-boot-args=ram"))
        self.assertEqual(len(warnings), 1)
        with self.assertRaises(ValueError):
            pef.build_focus_pen_args("a=" + ("x" * 990), mode="readonly")
        with self.assertRaises(ValueError):
            pef.build_focus_pen_args("a=1", mode="readonly", extra_args=['bad"quote=1'])

    def test_missing_upstream_siblings_refused_for_custom_kc(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            esp = Path(td) / "esp"
            ux = esp / "EFI" / "UniXNU"
            ux.mkdir(parents=True)
            (ux / "unixnu.toml").write_text(SAMPLE_TOML, encoding="utf-8")
            fake_kc = Path(td) / "kc.bin"
            fake_kc.write_bytes(b"KC")
            with self.assertRaises(FileNotFoundError):
                pef.apply_overlay(esp, mode="readonly", patched_kc=fake_kc)


class TestFastbootPatcherBootImg(unittest.TestCase):
    def test_repack_apply_and_revert_bootimg_v2(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = make_synthetic_installer_img(Path(td) / "piano-installer.img")
            ul = Path(td) / "piano-focus-pen-macos-arm64.tar.gz"
            ul.write_bytes(b"FAKE_TAR_GZ_DATA_12345")
            out_apply = Path(td) / "patcher-apply.img"

            info = bpb.build_patcher_image(
                installer_img=base,
                output_img=out_apply,
                action="apply",
                mode="tx",
                userland_tar=ul,
            )
            self.assertTrue(out_apply.is_file())
            self.assertEqual(info["action"], "apply")
            self.assertEqual(info["mode"], "tx")
            # Inherited upstream SoC flag preserved while rdinit swapped
            self.assertIn("piano_custom_flag=42", str(info["linux_args"]))
            self.assertIn("rdinit=/init.focuspen", str(info["linux_args"]))

            meta = bpb.parse_bootimg_v2(out_apply.read_bytes())
            self.assertEqual(meta["psize"], 4096)

            fat = bpb.Fat32Reader(meta["ramdisk"])
            total_sec = struct.unpack_from("<I", meta["ramdisk"], 32)[0]
            data_clusters = (total_sec - fat.res - fat.nfats * fat.spf) // fat.spc
            self.assertGreaterEqual(data_clusters, 65525)
            toml = fat.read_file("EFI/UniXNU/unixnu.toml").decode("utf-8")
            self.assertIn('id = "focus-pen-patcher"', toml)
            self.assertIn("piano_custom_flag=42", toml)

            initrd = fat.read_file("EFI/UniXNU/Installer/initrd.gz")
            entries = list_cpio_names_from_concatenated_gz(initrd)
            self.assertIn("init", entries)
            self.assertIn("init.focuspen", entries)
            self.assertEqual(entries["focus-pen-payload/piano-focus-pen-macos-arm64.tar.gz"], ul.read_bytes())

            # Revert image build
            out_rev = Path(td) / "patcher-revert.img"
            info_rev = bpb.build_patcher_image(installer_img=base, output_img=out_rev, action="revert", mode="readonly")
            self.assertEqual(info_rev["action"], "revert")
            rmeta = bpb.parse_bootimg_v2(out_rev.read_bytes())
            rentries = list_cpio_names_from_concatenated_gz(bpb.Fat32Reader(rmeta["ramdisk"]).read_file("EFI/UniXNU/Installer/initrd.gz"))
            self.assertIn('FOCUS_PEN_ACTION="revert"', rentries["focus-pen-payload/meta.env"].decode("utf-8"))

    def test_unicode_short_name_and_header_validation(self) -> None:
        used: set[bytes] = set()
        sn = bpb._make_short_name("小米触控笔_café.txt", used)
        self.assertEqual(len(sn), 11)
        sn.decode("ascii")  # must be pure ASCII

        with self.assertRaises(ValueError):
            bpb.parse_bootimg_v2(b"ANDROID!" + b"\x00" * 2048)  # invalid hv/psize

        # Refuses in-place overwrite of --installer-img
        with tempfile.TemporaryDirectory() as td:
            base = make_synthetic_installer_img(Path(td) / "piano-installer.img")
            with self.assertRaises(ValueError):
                bpb.build_patcher_image(installer_img=base, output_img=base, action="apply", mode="readonly")

        # Case-insensitive duplicate path collision rejected in FAT32 writer
        with self.assertRaises(ValueError):
            bpb.build_fat32_image({"EFI/a.txt": b"1", "efi/A.TXT": b"2"}, strict_fat32=False)


if __name__ == "__main__":
    unittest.main()
