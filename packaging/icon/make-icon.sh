#!/bin/bash
# Regenerates packaging/AppIcon.icns from Sources/LaunchDeckIcon.
#
# ORDERING HAZARD: run this BEFORE packaging/bundle.sh. bundle.sh copies AppIcon.icns into
# LaunchDeck.app/Contents/Resources and then runs `codesign --force --sign -`. Replacing the icns
# inside an already-signed bundle invalidates the ad-hoc signature and the app is killed on launch
# on some configurations.
#
# ICON CACHE GOTCHA: after rebuilding the bundle, Finder and the Dock keep serving the previous
# artwork. `touch LaunchDeck.app && killall Dock` before concluding this did not work.
#
#   make-icon.sh            regenerate packaging/AppIcon.icns in place
#   make-icon.sh --check    regenerate into a temp dir and fail if the committed file differs
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET="$ROOT/packaging/AppIcon.icns"

# Refuse to write anywhere but this repository.
if [ ! -f "$ROOT/Package.swift" ] || ! grep -q 'name: "LaunchDeck"' "$ROOT/Package.swift"; then
    echo "make-icon.sh: $ROOT is not the LaunchDeck repository root" >&2
    exit 1
fi

MODE="write"
if [ "${1:-}" = "--check" ]; then
    MODE="check"
elif [ "$#" -gt 0 ]; then
    echo "make-icon.sh: unknown argument '$1' (expected --check or nothing)" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The library sources are compiled directly rather than via SwiftPM so there is exactly one
# definition of the artwork and no second executable target. This is also why LaunchDeckIcon must
# not import AppKit, SwiftUI or LaunchDeckCore.
swiftc -O "$ROOT"/Sources/LaunchDeckIcon/*.swift "$ROOT/packaging/icon/main.swift" \
    -o "$TMP/icongen"

"$TMP/icongen" "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$TMP/AppIcon.icns"

# Verify the PACKED artifact, not the iconset we just wrote: iconutil is the step that decides
# which representations actually reach the file, and the icns this replaces was missing ic10
# (512x512@2x) despite a complete-looking build.
iconutil -c iconset "$TMP/AppIcon.icns" -o "$TMP/verify.iconset"
missing=""
for name in icon_16x16.png icon_16x16@2x.png icon_32x32.png icon_32x32@2x.png \
            icon_128x128.png icon_128x128@2x.png icon_256x256.png icon_256x256@2x.png \
            icon_512x512.png icon_512x512@2x.png; do
    [ -f "$TMP/verify.iconset/$name" ] || missing="$missing $name"
done
if [ -n "$missing" ]; then
    echo "make-icon.sh: AppIcon.icns is missing slots:$missing" >&2
    exit 1
fi

width="$(sips -g pixelWidth "$TMP/verify.iconset/icon_512x512@2x.png" | awk '/pixelWidth/ {print $2}')"
if [ "$width" != "1024" ]; then
    echo "make-icon.sh: icon_512x512@2x.png is ${width}px, expected 1024" >&2
    exit 1
fi

if [ "$MODE" = "check" ]; then
    if cmp -s "$TMP/AppIcon.icns" "$TARGET"; then
        echo "AppIcon.icns is up to date"
        exit 0
    fi
    echo "make-icon.sh: $TARGET is stale. Per-slot sha256:" >&2
    rm -rf "$TMP/committed.iconset"
    iconutil -c iconset "$TARGET" -o "$TMP/committed.iconset" 2>/dev/null || true
    for name in $(ls "$TMP/verify.iconset"); do
        fresh="$(shasum -a 256 "$TMP/verify.iconset/$name" | cut -d' ' -f1)"
        old="absent"
        [ -f "$TMP/committed.iconset/$name" ] \
            && old="$(shasum -a 256 "$TMP/committed.iconset/$name" | cut -d' ' -f1)"
        if [ "$fresh" != "$old" ]; then echo "  $name: committed=$old fresh=$fresh" >&2; fi
    done
    exit 1
fi

cp "$TMP/AppIcon.icns" "$TARGET"
echo "wrote $TARGET"
