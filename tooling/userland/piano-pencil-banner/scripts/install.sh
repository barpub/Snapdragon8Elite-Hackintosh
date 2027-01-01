#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="$ROOT/build/PianoPencilBanner.app"
DST_APP="/Applications/PianoPencilBanner.app"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_DST="$PLIST_DIR/org.piano.pencilbanner.plist"

if [ ! -d "$SRC_APP" ]; then
  "$ROOT/scripts/build.sh"
fi

launchctl bootout "gui/$(id -u)/org.piano.pencilbanner" 2>/dev/null || true
pkill -x PianoPencilBanner 2>/dev/null || true

rm -rf "$DST_APP"
cp -R "$SRC_APP" "$DST_APP"

mkdir -p "$PLIST_DIR"
cp "$ROOT/launchd/org.piano.pencilbanner.plist.template" "$PLIST_DST"
launchctl bootstrap "gui/$(id -u)" "$PLIST_DST"

echo "Installed & started: $DST_APP"
echo "Run '$DST_APP/Contents/MacOS/PianoPencilBanner --demo --once' to preview."
