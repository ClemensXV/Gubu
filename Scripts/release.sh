#!/bin/bash
# Builds a Gubu release: universal app, self-tests, build/Gubu.zip.
#
# Usage: Scripts/release.sh <version> [--publish]
#   <version>   e.g. 0.2.0; written to Info.plist (CFBundleShortVersionString)
#   --publish   also commit the version, tag v<version>, push main and the
#               tag, and create the GitHub release with Gubu.zip (needs gh,
#               signed in with `gh auth login`). Without it nothing leaves
#               this Mac and Info.plist is put back afterwards.
set -euo pipefail

VERSION="${1:-}"
PUBLISH="${2:-}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: Scripts/release.sh <version, e.g. 0.2.0> [--publish]" >&2
    exit 1
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
PLIST="$ROOT/Resources/Info.plist"
TAG="v$VERSION"

if [ -n "$(git status --porcelain)" ]; then
    echo "The working tree has uncommitted changes; commit them first." >&2
    exit 1
fi
if [ "$(git rev-parse --abbrev-ref HEAD)" != "main" ]; then
    echo "Releases are made from main." >&2
    exit 1
fi
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG exists already." >&2
    exit 1
fi
if [ "$PUBLISH" = "--publish" ]; then
    command -v gh >/dev/null || { echo "gh is not installed (brew install gh)." >&2; exit 1; }
    gh auth status >/dev/null 2>&1 || { echo "gh is not signed in; run: gh auth login" >&2; exit 1; }
else
    # A trial run leaves Info.plist as it was.
    trap 'git checkout -- "$PLIST"' EXIT
fi

# Version: the given one, and a build number one higher than before.
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
BUILD=$((BUILD + 1))
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"

echo "== Self-tests"
swift run -c release GubuSelfTest | tail -1

echo "== Universal app"
# Ad-hoc signed: users have no copy of a local signing certificate anyway.
GUBU_SIGN_IDENTITY="-" "$ROOT/Scripts/make-app.sh" release --universal
lipo -archs "$ROOT/build/Gubu.app/Contents/MacOS/Gubu"

ZIP="$ROOT/build/Gubu.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$ROOT/build/Gubu.app" "$ZIP"
echo "Built $ZIP ($(du -h "$ZIP" | cut -f1)), Gubu $VERSION ($BUILD)"

if [ "$PUBLISH" != "--publish" ]; then
    echo "Trial run: nothing committed, tagged or uploaded."
    exit 0
fi

echo "== Publish $TAG"
git add "$PLIST"
git commit -q -m "Gubu $VERSION"
git tag -a "$TAG" -m "Gubu $VERSION"
git push origin main "$TAG"
gh release create "$TAG" "$ZIP" --title "Gubu $VERSION" --generate-notes
echo "Published $TAG"
