#!/bin/bash
# Builds "Gubu Test" from the current sources and opens it, to try a change by
# hand: an app of its own beside the installed Gubu, with its own settings
# (dev.gubu.handtest, kept from one build to the next), showing a folder of
# made-up files in build/Try It.
#
# Usage: Scripts/try-it.sh [folder to show]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/build/Gubu Test.app"
FOLDER="${1:-$ROOT/build/Try It}"

if pgrep -f "$APP/Contents/MacOS/Gubu" >/dev/null; then
    echo "Gubu Test is running; quit it first." >&2
    exit 1
fi

# The same build as Scripts/ui-test.sh, so neither has to compile twice.
SCRATCH="$ROOT/.build-uitest"
swift build -c release -Xswiftc -DDEBUG --product Gubu --scratch-path "$SCRATCH" 2>&1 | tail -1
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SCRATCH/release/Gubu" "$APP/Contents/MacOS/Gubu"
PLIST="$APP/Contents/Info.plist"
sed 's/dev\.gubu\.Gubu/dev.gubu.handtest/' "$ROOT/Resources/Info.plist" > "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Gubu Test" -c "Set :CFBundleDisplayName Gubu Test" "$PLIST"
"$ROOT/Scripts/stamp-dev-version.sh" "$PLIST"
for bundle in "$SCRATCH"/release/*.bundle; do
    [ -d "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
cp -R "$ROOT"/Resources/*.lproj "$APP/Contents/Resources/"
cp "$ROOT/Resources/Gubu.icns" "$APP/Contents/Resources/"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1

[ -d "$FOLDER" ] || python3 "$ROOT/Scripts/make-demo-folder.py" "$FOLDER" >/dev/null
# Gubu opens where it was left; the left side starts in the folder instead.
STATE="$HOME/Library/Application Support/dev.gubu.handtest/window-state.json"
if [ -f "$STATE" ]; then
    python3 - "$STATE" "$FOLDER" <<'PY'
import json, sys
path, folder = sys.argv[1:]
state = json.load(open(path))
state["left"]["path"] = folder
tabs = state.get("leftTabs") or []
if tabs:
    tabs[min(state.get("leftActiveTab", 0), len(tabs) - 1)]["path"] = folder
json.dump(state, open(path, "w"))
PY
fi
open "$APP"
echo "Shows $FOLDER"
