#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Zero-conflict wrapper to build PianoPenCharger and link it alongside upstream's
# k27/k273 native kext list via PIANO_EXTRA_KEXTS (never modifies upstream files).
#
# Usage:
#   tooling/focus-pen/build-focus-pen-kc.sh [--kext-only | --kc-only | --image]
set -euo pipefail

D="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$D"

MODE="kext-only"
while [ $# -gt 0 ]; do
  case "$1" in
    --kext-only) MODE="kext-only"; shift ;;
    --kc-only)   MODE="kc-only"; shift ;;
    --image)     MODE="image"; shift ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

DESC="$(bash "$D/tooling/k27/build-native-piano-pen-charger.sh" | tail -1)"
[ -f "$DESC" ] || { echo "Error: PianoPenCharger descriptor not generated: $DESC" >&2; exit 1; }
echo "Focus Pen kext ready: $DESC"

if [ "$MODE" = "kext-only" ]; then
  exit 0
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

exec bash "$D/tooling/k27/build-native-image.sh"
