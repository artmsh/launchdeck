#!/bin/bash
# Wraps the SwiftPM binary in a real .app. A bare Mach-O copied to a path ending in
# ".app" does not launch from Finder — it needs Contents/MacOS and an Info.plist.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP="$ROOT/LaunchDeck.app"

cd "$ROOT"
swift build -c "$CONFIG"
BINARY="$(swift build -c "$CONFIG" --show-bin-path)/LaunchDeck"
[ -x "$BINARY" ] || { echo "no binary at $BINARY" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/LaunchDeck"
cp "$ROOT/packaging/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/packaging/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature: enough to run locally, not enough to distribute.
codesign --force --sign - "$APP"

echo "built $APP"
