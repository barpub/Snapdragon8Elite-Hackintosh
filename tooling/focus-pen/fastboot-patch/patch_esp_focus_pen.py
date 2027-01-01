#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
"""Idempotent, reversible Focus Pen overlay manager for Xiaomi Pad 8 Pro ESP.

Never modifies or deletes upstream's EFI/UniXNU/Payloads/kernel.macho or
upstream's `macos` entry in EFI/UniXNU/unixnu.toml. Instead, installs Focus Pen
payloads under EFI/UniXNU/Payloads/focus-pen/ and manages a clearly delimited
`macos-focus-pen` entry block in unixnu.toml so upstream updates never conflict.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys

try:
    import tomllib
except ModuleNotFoundError:  # pragma: no cover
    try:
        import tomli as tomllib  # type: ignore[no-redef]
    except ModuleNotFoundError:  # pragma: no cover
        from pip._vendor import tomli as tomllib  # type: ignore[no-redef]

BEGIN_MARKER = "# >>> focus-pen-overlay-begin (managed by tooling/focus-pen; do not hand-edit) >>>"
END_MARKER = "# <<< focus-pen-overlay-end <<<"
# Match DarwinBoot's strict boot-args line budget (tooling/adt/boot_args.py LINE_MAX=999).
MAX_BOOT_ARGS_BYTES = 999

CHARGER_MODES = {
    "readonly": ["piano-pen-charger=1"],
    "tx": ["piano-pen-charger=2", "piano-pen-charger-tx=1"],
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def atomic_copy_verified(src: Path, dst: Path) -> str:
    want = sha256_file(src)
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_name(dst.name + ".tmp")
    shutil.copyfile(src, tmp)
    got = sha256_file(tmp)
    if got != want:
        tmp.unlink(missing_ok=True)
        raise RuntimeError(f"SHA-256 mismatch copying {src} -> {dst}: {got} != {want}")
    os.replace(tmp, dst)
    return got


def strip_overlay_block(toml_text: str) -> tuple[str, bool]:
    """Remove delimited Focus Pen overlay blocks; fail closed if markers are unbalanced."""
    norm = toml_text.replace("\r\n", "\n").replace("\r", "\n")
    n_begin = norm.count(BEGIN_MARKER)
    n_end = norm.count(END_MARKER)
    if n_begin != n_end:
        raise ValueError(
            f"Corrupted unixnu.toml: unbalanced Focus Pen markers "
            f"(begin={n_begin}, end={n_end}); refusing to modify"
        )
    if n_begin == 0:
        return norm, False
    pattern = re.compile(
        r"\n?" + re.escape(BEGIN_MARKER) + r".*?" + re.escape(END_MARKER) + r"\n?",
        re.DOTALL,
    )
    cleaned, count = pattern.subn("\n", norm)
    if count != n_begin or BEGIN_MARKER in cleaned or END_MARKER in cleaned:
        raise ValueError("Corrupted unixnu.toml: overlapping or inverted Focus Pen markers")
    cleaned = cleaned.rstrip("\n") + "\n"
    return cleaned, True


def parse_upstream_macos_entry(toml_text: str) -> dict[str, str]:
    """Extract fields of the upstream [[entry]] block with id = 'macos' via tomllib."""
    parsed = tomllib.loads(toml_text)
    for entry in parsed.get("entry", []):
        if isinstance(entry, dict) and entry.get("id") == "macos":
            return {k: str(v) for k, v in entry.items() if isinstance(v, str)}
    raise ValueError('Could not find upstream [[entry]] with id = "macos" in unixnu.toml')


def _toml_escape(value: str) -> str:
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value):
        raise ValueError(f"Control character not permitted in TOML value: {value!r}")
    return value.replace("\\", "\\\\").replace('"', '\\"')


def build_focus_pen_args(base_args: str, mode: str, extra_args: list[str] | None = None) -> tuple[str, list[str]]:
    if mode not in CHARGER_MODES:
        raise ValueError(f"Unsupported charger mode: {mode!r} (expected one of {sorted(CHARGER_MODES)})")
    warnings: list[str] = []
    raw_tokens = base_args.split()
    tokens: list[str] = []
    split_selector: str | None = None
    for t in raw_tokens:
        if t.startswith("piano-pen-charger"):
            continue
        if t.startswith("piano-boot-args="):
            # Keep k27 0066 split boot-args selector as the trailing token after our args,
            # and warn that ADT tail tokens (if any) are appended after the loader line.
            split_selector = t
            warnings.append(
                f"Upstream entry uses split boot-args ({t}); ensure ADT tail does not override piano-pen-charger."
            )
            continue
        tokens.append(t)

    tokens.extend(CHARGER_MODES[mode])
    if extra_args:
        for tok in extra_args:
            tok = tok.strip()
            if not tok:
                continue
            if any(ch in tok for ch in ('"', "\\", "\n", "\r", "\t", " ")):
                raise ValueError(f"Invalid boot-arg token (quotes/whitespace/backslash forbidden): {tok!r}")
            tokens.append(tok)
    if split_selector is not None:
        tokens.append(split_selector)

    joined = " ".join(tokens)
    if len(joined.encode("utf-8")) > MAX_BOOT_ARGS_BYTES:
        raise ValueError(
            f"Combined boot args length {len(joined.encode('utf-8'))} exceeds DarwinBoot "
            f"{MAX_BOOT_ARGS_BYTES}-byte limit"
        )
    return joined, warnings


def render_overlay_block(
    base_entry: dict[str, str],
    args_line: str,
    use_custom_kc: bool,
    entry_id: str = "macos-focus-pen",
    title: str = "macOS (Focus Pen)",
) -> str:
    kc_path = "Payloads/focus-pen/kernel.macho" if use_custom_kc else base_entry.get("path", "kernel.macho")
    initrd = base_entry.get("initrd", "scratch-data.img")
    lines = [
        BEGIN_MARKER,
        "[[entry]]",
        f'id = "{_toml_escape(entry_id)}"',
        f'title = "{_toml_escape(title)}"',
        'type = "xnu"',
        f'path = "{_toml_escape(kc_path)}"',
        f'initrd = "{_toml_escape(initrd)}"',
        f'args = "{_toml_escape(args_line)}"',
        END_MARKER,
    ]
    return "\n".join(lines) + "\n"


def _resolve_upstream_kc_base(unixnu_dir: Path, up_rel: str) -> Path | None:
    for cand in (unixnu_dir / up_rel, unixnu_dir / "Payloads" / up_rel):
        if cand.with_name(cand.name + ".adt").is_file():
            return cand
    return None


def apply_overlay(
    esp_root: Path,
    mode: str = "readonly",
    patched_kc: Path | None = None,
    keep_existing_custom_kc: bool = False,
    userland_tar: Path | None = None,
    extra_args: list[str] | None = None,
    dry_run: bool = False,
) -> dict[str, object]:
    unixnu_dir = esp_root / "EFI" / "UniXNU"
    toml_path = unixnu_dir / "unixnu.toml"
    if not toml_path.is_file():
        raise FileNotFoundError(f"Missing upstream ESP config: {toml_path}")

    original = toml_path.read_text(encoding="utf-8")
    stripped, had_existing = strip_overlay_block(original)
    base_entry = parse_upstream_macos_entry(stripped)
    args_line, warnings = build_focus_pen_args(base_entry.get("args", ""), mode=mode, extra_args=extra_args)

    payload_dir = unixnu_dir / "Payloads" / "focus-pen"
    # Never silently pair a stale Payloads/focus-pen/kernel.macho with a newly
    # upgraded upstream ADT/trustcache unless caller explicitly supplies --patched-kc
    # or opts into --keep-existing-custom-kc.
    use_custom_kc = patched_kc is not None or (keep_existing_custom_kc and (payload_dir / "kernel.macho").is_file())

    up_base: Path | None = None
    if use_custom_kc:
        up_rel = base_entry.get("path", "kernel.macho")
        up_base = _resolve_upstream_kc_base(unixnu_dir, up_rel)
        if up_base is None or not up_base.with_name(up_base.name + ".trustcache").is_file():
            raise FileNotFoundError(
                f"Cannot stage custom Focus Pen KC without matching upstream .adt and .trustcache "
                f"for path {up_rel!r} under {unixnu_dir}"
            )

    block = render_overlay_block(base_entry, args_line, use_custom_kc=use_custom_kc)
    updated = stripped.rstrip("\n") + "\n\n" + block
    # Validate resulting TOML parses cleanly before writing a single byte.
    tomllib.loads(updated)

    result: dict[str, object] = {
        "toml": str(toml_path),
        "had_existing_overlay": had_existing,
        "mode": mode,
        "use_custom_kc": use_custom_kc,
        "args_bytes": len(args_line.encode("utf-8")),
        "warnings": warnings,
        "dry_run": dry_run,
        "copied": {},
    }

    if dry_run:
        result["preview_block"] = block
        return result

    backup = unixnu_dir / "unixnu.toml.pre-focus-pen.bak"
    if not backup.exists():
        backup.write_text(stripped, encoding="utf-8", newline="\n")

    copied: dict[str, str] = {}
    if patched_kc is not None:
        copied["kernel.macho"] = atomic_copy_verified(patched_kc, payload_dir / "kernel.macho")

    if use_custom_kc and up_base is not None:
        # DarwinBoot enforces /chosen/memory-map/GpuAddon <=> kernel.macho.gpuaddon:
        # mirror present siblings AND remove stale optional siblings when upstream drops them.
        for suffix in (".adt", ".trustcache", ".gpuaddon"):
            sib = up_base.with_name(up_base.name + suffix)
            dst_name = "kernel.macho" + suffix
            dst_path = payload_dir / dst_name
            if sib.is_file():
                copied[dst_name] = atomic_copy_verified(sib, dst_path)
            elif suffix == ".gpuaddon" and dst_path.exists():
                dst_path.unlink()
    elif not use_custom_kc:
        # Remove any stale custom KC & siblings so we never leave mismatched binaries behind.
        for stale in ("kernel.macho", "kernel.macho.adt", "kernel.macho.trustcache", "kernel.macho.gpuaddon"):
            p = payload_dir / stale
            if p.exists():
                p.unlink()

    if userland_tar is not None:
        copied["piano-focus-pen-macos-arm64.tar.gz"] = atomic_copy_verified(
            userland_tar, payload_dir / "piano-focus-pen-macos-arm64.tar.gz"
        )
    result["copied"] = copied

    tmp_toml = toml_path.with_name("unixnu.toml.focus-pen.tmp")
    tmp_toml.write_text(updated, encoding="utf-8", newline="\n")
    os.replace(tmp_toml, toml_path)
    return result


def revert_overlay(esp_root: Path, dry_run: bool = False) -> dict[str, object]:
    unixnu_dir = esp_root / "EFI" / "UniXNU"
    toml_path = unixnu_dir / "unixnu.toml"
    if not toml_path.is_file():
        raise FileNotFoundError(f"Missing ESP config: {toml_path}")

    original = toml_path.read_text(encoding="utf-8")
    cleaned, removed_block = strip_overlay_block(original)
    if removed_block:
        tomllib.loads(cleaned)
    payload_dir = unixnu_dir / "Payloads" / "focus-pen"
    had_payload_dir = payload_dir.exists()

    if not dry_run:
        if removed_block:
            tmp_toml = toml_path.with_name("unixnu.toml.focus-pen.tmp")
            tmp_toml.write_text(cleaned, encoding="utf-8", newline="\n")
            os.replace(tmp_toml, toml_path)
        if had_payload_dir:
            shutil.rmtree(payload_dir)

    return {
        "toml": str(toml_path),
        "removed_block": removed_block,
        "removed_payload_dir": had_payload_dir,
        "dry_run": dry_run,
    }


def status_overlay(esp_root: Path) -> dict[str, object]:
    unixnu_dir = esp_root / "EFI" / "UniXNU"
    toml_path = unixnu_dir / "unixnu.toml"
    if not toml_path.is_file():
        return {"present": False, "error": f"Missing {toml_path}"}
    text = toml_path.read_text(encoding="utf-8")
    has_block = BEGIN_MARKER in text and END_MARKER in text
    payload_dir = unixnu_dir / "Payloads" / "focus-pen"
    files = {}
    if payload_dir.is_dir():
        for p in sorted(payload_dir.iterdir()):
            if p.is_file():
                files[p.name] = {"size": p.stat().st_size, "sha256": sha256_file(p)}
    upstream_ok = False
    try:
        parse_upstream_macos_entry(text)
        upstream_ok = True
    except Exception:
        upstream_ok = False
    return {
        "present": has_block,
        "upstream_macos_entry_intact": upstream_ok,
        "backup_exists": (unixnu_dir / "unixnu.toml.pre-focus-pen.bak").is_file(),
        "payload_files": files,
    }


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--esp", type=Path, required=True, help="Mounted ESP root containing EFI/UniXNU/unixnu.toml")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--apply", action="store_true", help="Install or update the Focus Pen overlay")
    g.add_argument("--revert", action="store_true", help="Remove the Focus Pen overlay cleanly")
    g.add_argument("--status", action="store_true", help="Print overlay status")
    p.add_argument("--mode", choices=sorted(CHARGER_MODES), default="readonly", help="Charger boot-arg mode")
    p.add_argument("--patched-kc", type=Path, default=None, help="Optional Focus Pen patched kernel.macho")
    p.add_argument(
        "--keep-existing-custom-kc",
        action="store_true",
        help="Reuse existing Payloads/focus-pen/kernel.macho (only safe when upstream KC did not change)",
    )
    p.add_argument("--userland-tar", type=Path, default=None, help="Optional piano-focus-pen-macos-arm64.tar.gz")
    p.add_argument("--extra-arg", action="append", default=[], help="Additional boot-arg token")
    p.add_argument("--dry-run", action="store_true", help="Validate and preview without modifying files")
    args = p.parse_args(argv)

    if args.status:
        print(json.dumps(status_overlay(args.esp), indent=2))
        return 0
    if args.revert:
        print(json.dumps(revert_overlay(args.esp, dry_run=args.dry_run), indent=2))
        return 0
    res = apply_overlay(
        args.esp,
        mode=args.mode,
        patched_kc=args.patched_kc,
        keep_existing_custom_kc=args.keep_existing_custom_kc,
        userland_tar=args.userland_tar,
        extra_args=args.extra_arg,
        dry_run=args.dry_run,
    )
    print(json.dumps(res, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
