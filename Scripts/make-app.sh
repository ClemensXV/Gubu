#!/bin/bash
# Builds Gubu and assembles a runnable .app bundle.
#
# Usage: Scripts/make-app.sh [debug|release] [--universal]
#   The version shows as <version>-dev+<commit> unless GUBU_RELEASE=1.
#   --universal  one app for Apple silicon and Intel Macs (arm64 + x86_64)
set -euo pipefail

CONFIG="${1:-debug}"
UNIVERSAL="${2:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

swift build -c "$CONFIG"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
APP="$ROOT/build/Gubu.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "$UNIVERSAL" = "--universal" ]; then
    # The minimum macOS comes from Package.swift (.macOS(.v14)).
    # Each architecture gets its own build folder; sharing one confuses SwiftPM.
    for arch in arm64 x86_64; do
        swift build -c "$CONFIG" --triple "$arch-apple-macosx14.0" --product Gubu --scratch-path "$ROOT/.build-$arch"
    done
    lipo -create \
        "$ROOT/.build-arm64/$CONFIG/Gubu" \
        "$ROOT/.build-x86_64/$CONFIG/Gubu" \
        -output "$APP/Contents/MacOS/Gubu"
else
    cp "$BIN_PATH/Gubu" "$APP/Contents/MacOS/Gubu"
fi
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
# Only a release carries the plain version; every other build says it is
# a development build and from which commit (Scripts/release.sh sets this).
if [ "${GUBU_RELEASE:-}" != "1" ]; then
    "$ROOT/Scripts/stamp-dev-version.sh" "$APP/Contents/Info.plist"
fi
if [ -f "$ROOT/Resources/Gubu.icns" ]; then
    cp "$ROOT/Resources/Gubu.icns" "$APP/Contents/Resources/Gubu.icns"
fi

# Resource bundles of Swift packages (Highlightr's highlight.js and themes).
for bundle in "$BIN_PATH"/*.bundle; do
    [ -d "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
# The licenses of the third-party code shipped in the app.
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$ROOT/LICENSE" "$APP/Contents/Resources/"

# Translations: one <language>.lproj folder per language.
for lproj in "$ROOT"/Resources/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done

# Sign with a fixed local certificate when there is one, so macOS keeps the
# permissions granted to Gubu (Downloads, Photos, …) across rebuilds; an
# ad-hoc signature changes with every build and macOS asks again.
# Set GUBU_SIGN_IDENTITY to use another identity, or "-" for ad-hoc.
IDENTITY="${GUBU_SIGN_IDENTITY:-Gubu Local Signing}"
if [ "$IDENTITY" != "-" ] && security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" --timestamp=none "$APP" >/dev/null 2>&1 \
        || { echo "Signing with \"$IDENTITY\" failed; signing ad-hoc" >&2; codesign --force --sign - --timestamp=none "$APP" >/dev/null; }
else
    codesign --force --sign - --timestamp=none "$APP" >/dev/null
fi

echo "Built $APP"
