#!/bin/bash
# Builds Hippo and assembles a runnable .app bundle.
#
# Usage: Scripts/make-app.sh [debug|release]
set -euo pipefail

CONFIG="${1:-debug}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

swift build -c "$CONFIG"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
APP="$ROOT/build/Hippo.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH/Hippo" "$APP/Contents/MacOS/Hippo"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/Hippo.icns" ]; then
    cp "$ROOT/Resources/Hippo.icns" "$APP/Contents/Resources/Hippo.icns"
fi

# Translations: one <language>.lproj folder per language.
for lproj in "$ROOT"/Resources/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done

# Ad-hoc signature is enough for local development.
codesign --force --sign - --timestamp=none "$APP" >/dev/null

echo "Built $APP"
