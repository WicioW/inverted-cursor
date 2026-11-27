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

if [ "$2" = "--publish" ]; then
    gh release create "v$VERSION" "dist/$DMG" "dist/$DMG.sha256" "dist/$ZIP" "dist/$ZIP.sha256" --title "InvertedCursor $VERSION" --generate-notes
fi
