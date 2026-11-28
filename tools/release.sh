#!/bin/sh
# Builds a release in dist/: InvertedCursor.app, InvertedCursor-<version>.dmg (drag to Applications,
# first-launch steps in the window) and .zip, each with its SHA-256 sum.
#   tools/release.sh 0.1.0             build only
#   tools/release.sh 0.1.0 --publish   also create GitHub release v0.1.0 with gh (public!)
# gh tags the HEAD of the default branch on GitHub, not the local one: push first.
set -e
cd "$(dirname "$0")/.."
VERSION="$1"
[ -n "$VERSION" ] || { echo "Usage: tools/release.sh <version> [--publish]"; exit 1; }

rm -rf dist
IC_OUT="$PWD/dist" IC_VERSION="$VERSION" tools/make-app.sh
codesign --verify --strict dist/InvertedCursor.app
ZIP="InvertedCursor-$VERSION.zip"
(cd dist && ditto -c -k --keepParent InvertedCursor.app "$ZIP" && shasum -a 256 "$ZIP" > "$ZIP.sha256" && cat "$ZIP.sha256")   # ditto keeps the signature intact
DMG="InvertedCursor-$VERSION.dmg"
tools/make-dmg.sh dist/InvertedCursor.app "dist/$DMG" "InvertedCursor $VERSION"
(cd dist && shasum -a 256 "$DMG" > "$DMG.sha256" && cat "$DMG.sha256")
cp "dist/$DMG" dist/InvertedCursor.dmg   # same name in every release: .../releases/latest/download/InvertedCursor.dmg

if [ "$2" = "--publish" ]; then
    # The zip and its .sha256 are what the app's "Install Update" downloads: keep their names.
    NOTES="**Install:** download \`InvertedCursor.dmg\`, open it and drag InvertedCursor to Applications.
macOS blocks the first launch (the app is not notarized): System Settings → Privacy & Security → scroll to the bottom → **Open Anyway**.
**Update:** from 0.1.6 on, choose **Install Update** in the app's menu.
Requires macOS 14 or later. Details: https://github.com/WicioW/inverted-cursor#install"
    gh release create "v$VERSION" "dist/$DMG" dist/InvertedCursor.dmg "dist/$DMG.sha256" "dist/$ZIP" "dist/$ZIP.sha256" \
        --title "InvertedCursor $VERSION" --notes "$NOTES" --generate-notes
fi
