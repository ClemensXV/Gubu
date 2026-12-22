#!/bin/bash
# Marks an app bundle's Info.plist as a development build, so it never shows
# the same version as a release: 0.3.1-dev+ae9dd5e for a clean commit, and
# 0.3.1-dev+ae9dd5e.modified-1222-1405 (month, day, time) when the working
# tree had changes not committed yet.
#
# Usage: Scripts/stamp-dev-version.sh <path to Info.plist>
set -euo pipefail
PLIST="$1"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

BASE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
VERSION="$BASE-dev+$COMMIT"
if [ -n "$(git -C "$ROOT" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    VERSION="$VERSION.modified-$(date +%m%d-%H%M)"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
echo "Version $VERSION"
