#!/usr/bin/env bash
set -euo pipefail

PLIST="$HOME/Library/LaunchAgents/org.piano.pencilbanner.plist"
launchctl bootout "gui/$(id -u)/org.piano.pencilbanner" 2>/dev/null || true
pkill -x PianoPencilBanner 2>/dev/null || true
rm -f "$PLIST"
rm -rf /Applications/PianoPencilBanner.app

echo "Uninstalled PianoPencilBanner."
