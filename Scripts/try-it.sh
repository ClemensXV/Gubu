#!/bin/bash
# Builds "Gubu Test" from the current sources and opens it, to try a change by
# hand: an app of its own beside the installed Gubu, with its own settings
# (dev.gubu.handtest, kept from one build to the next), showing a folder of
# made-up files in build/Try It. One that is still open is quit first.
#
# Usage: Scripts/try-it.sh [folder to show]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/build/Gubu Test.app"
FOLDER="${1:-$ROOT/build/Try It}"

# The same build as Scripts/ui-test.sh, so neither has to compile twice.
SCRATCH="$ROOT/.build-uitest"
swift build -c release -Xswiftc -DDEBUG --product Gubu --scratch-path "$SCRATCH" 2>&1 | tail -1

# A Gubu Test that is still open quits as with ⌘Q, so it keeps its settings
# and may refuse while files are being copied. The installed Gubu has another
# identifier and stays open.
is_running() { pgrep -f "$APP/Contents/MacOS/Gubu" >/dev/null; }
if is_running; then
    osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSRunningApplication.runningApplicationsWithBundleIdentifier("dev.gubu.handtest").js.forEach(app => app.terminate)' >/dev/null
    for _ in $(seq 50); do is_running || break; sleep 0.2; done
    if is_running; then
        echo "Gubu Test did not quit; it may be asking something." >&2
        exit 1
    fi
fi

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
open -a "$APP" "$FOLDER"
echo "Shows $FOLDER"
