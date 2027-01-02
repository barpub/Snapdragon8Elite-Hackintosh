#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Zero-conflict wrapper to build PianoPenCharger, apply optional additive overlay
# patches under tooling/focus-pen/patches/*.patch (e.g. MiPPS 0xA475 6.0A fast
# charging) temporarily during KC/image builds, and link alongside upstream's
# k27/k273 native kext list via PIANO_EXTRA_KEXTS without leaving upstream files
# modified in Git.
#
# Usage:
#   tooling/focus-pen/build-focus-pen-kc.sh [--kext-only | --kc-only | --image] [--no-patches]
set -euo pipefail

D="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$D"

MODE="kext-only"
APPLY_PATCHES=1
while [ $# -gt 0 ]; do
  case "$1" in
    --kext-only)  MODE="kext-only"; shift ;;
    --kc-only)    MODE="kc-only"; shift ;;
    --image)      MODE="image"; shift ;;
    --no-patches) APPLY_PATCHES=0; shift ;;
    -h|--help)
      sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

APPLIED_PATCHES=()
cleanup_patches() {
  local i
  for (( i=${#APPLIED_PATCHES[@]}-1; i>=0; i-- )); do
    local p="${APPLIED_PATCHES[$i]}"
    echo "Reverting temporary overlay patch: $(basename "$p")"
    git -C "$D" apply --reverse "$p" || echo "WARNING: failed to revert $p" >&2
  done
}
trap cleanup_patches EXIT

apply_overlay_patches() {
  local patch_dir="$D/tooling/focus-pen/patches"
  [ -d "$patch_dir" ] || return 0
  shopt -s nullglob
  local patches=( "$patch_dir"/*.patch )
  shopt -u nullglob
  for p in "${patches[@]}"; do
    if git -C "$D" apply --reverse --check "$p" >/dev/null 2>&1; then
      echo "Overlay patch already present (skipping): $(basename "$p")"
      continue
    fi
    git -C "$D" apply --check "$p"
    git -C "$D" apply "$p"
    APPLIED_PATCHES+=( "$p" )
    echo "Applied temporary overlay patch: $(basename "$p")"
  done
}

DESC="$(bash "$D/tooling/k27/build-native-piano-pen-charger.sh" | tail -1)"
[ -f "$DESC" ] || { echo "Error: PianoPenCharger descriptor not generated: $DESC" >&2; exit 1; }
echo "Focus Pen kext ready: $DESC"

if [ "$MODE" = "kext-only" ]; then
  exit 0
fi

if [ "$APPLY_PATCHES" -eq 1 ]; then
  apply_overlay_patches
fi

if [ -n "${PIANO_EXTRA_KEXTS:-}" ]; then
  export PIANO_EXTRA_KEXTS="${PIANO_EXTRA_KEXTS}
${DESC}"
else
  export PIANO_EXTRA_KEXTS="${DESC}"
fi

if [ "$MODE" = "kc-only" ]; then
  export PIANO_KC_ONLY=1
else
  unset PIANO_KC_ONLY
fi

# Do not use exec so the EXIT trap always restores temporary overlay patches.
bash "$D/tooling/k27/build-native-image.sh"
