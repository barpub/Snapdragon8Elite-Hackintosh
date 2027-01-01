#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/PianoPencilBanner.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Building PianoPencilBanner (arm64-apple-macosx14.0)..."
swiftc -O -target arm64-apple-macosx14.0 \
  -framework AppKit -framework IOKit -framework QuartzCore -framework SceneKit -framework Metal \
  "$ROOT/Sources/"*.swift \
  -o "$APP/Contents/MacOS/PianoPencilBanner"

cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
if [ -d "$ROOT/Resources" ] && [ -n "$(ls -A "$ROOT/Resources" 2>/dev/null || true)" ]; then
  cp -R "$ROOT/Resources/"* "$APP/Contents/Resources/"
fi
if [ -f "$ROOT/docs/AI_STYLUS_PROMPT.md" ]; then
  cp "$ROOT/docs/AI_STYLUS_PROMPT.md" "$APP/Contents/Resources/AI_STYLUS_PROMPT.md"
fi

codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP"

echo "Built & signed: $APP"
