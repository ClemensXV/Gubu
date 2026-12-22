#!/bin/bash
# Tests the running app: builds it with the test bridge, starts it in test
# mode (no Dock icon, no focus taken, own settings) and checks it from
# outside. Needs no Accessibility or Automation permission.
#
# Usage: Scripts/ui-test.sh [--verbose] [--only performance|interface]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Optimized like a release, plus the test bridge that only DEBUG builds have.
SCRATCH="$ROOT/.build-uitest"
swift build -c release -Xswiftc -DDEBUG --product Gubu --scratch-path "$SCRATCH" 2>&1 | tail -1
BIN_PATH="$SCRATCH/release"

# A bundle of its own, with its own identifier, keeps the test runs away
# from the settings and saved windows of the real app.
APP="$ROOT/build/GubuUITest.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH/Gubu" "$APP/Contents/MacOS/Gubu"
sed 's/dev\.gubu\.Gubu/dev.gubu.uitest/' "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"
"$ROOT/Scripts/stamp-dev-version.sh" "$APP/Contents/Info.plist"
for bundle in "$BIN_PATH"/*.bundle; do
    [ -d "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
for lproj in "$ROOT"/Resources/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1
# Every run starts from the app's defaults: no settings, no saved windows.
# (The copy keeps its files under its own identifier, apart from the app's.)
defaults delete dev.gubu.uitest >/dev/null 2>&1 || true
rm -rf "$HOME/Library/Application Support/dev.gubu.uitest"

swift build -c release --product GubuUITest 2>&1 | grep -E "error|Compiling|Build" | tail -12
# The display stays awake so the window is really drawn.
caffeinate -d "$(swift build -c release --show-bin-path)/GubuUITest" "$APP/Contents/MacOS/Gubu" "$@"
