#!/bin/sh
# Builds a release in dist/: InvertedCursor.app, InvertedCursor-<version>.dmg (drag to Applications,
# install steps in the window) and .zip, each with its SHA-256 sum. Signed with Developer ID
# and notarized: the app and the DMG go to Apple and come back with a stapled ticket.
#   tools/release.sh 0.1.0             build only
#   tools/release.sh 0.1.0 --publish   also create GitHub release v0.1.0 with gh (public!)
# gh tags the HEAD of the default branch on GitHub, not the local one: push first.
set -e
cd "$(dirname "$0")/.."
VERSION="$1"
[ -n "$VERSION" ] || { echo "Usage: tools/release.sh <version> [--publish]"; exit 1; }

# Any certificate whose name contains this; the notarytool profile is made once with
# xcrun notarytool store-credentials (the password stays in the keychain).
SIGN="${IC_SIGN:-Developer ID Application}"
PROFILE="${IC_NOTARY:-notary}"
[ "$SIGN" != "-" ] || { echo "A release is not signed ad hoc: Apple does not notarize it"; exit 1; }
grep -q "\"$VERSION\": \[" InvertedCursor/main.swift || echo "Note: no What's New entry for $VERSION (main.swift, WhatsNew.all): the app shows none"

# Sends a zip or DMG to Apple and waits. Prints Apple's log when the answer is not "Accepted".
notarize() {
    RESULT="$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1)" || true
    echo "$RESULT"
    echo "$RESULT" | grep -q "status: Accepted" && return 0
    ID="$(echo "$RESULT" | awk '/^ *id:/ { print $2; exit }')"
    [ -n "$ID" ] && xcrun notarytool log "$ID" --keychain-profile "$PROFILE"
    exit 1
}

rm -rf dist
IC_OUT="$PWD/dist" IC_VERSION="$VERSION" IC_SIGN="$SIGN" tools/make-app.sh
codesign --verify --strict dist/InvertedCursor.app
# The app first, on its own: the stapled ticket then travels in the zip ("Install Update") and in
# the DMG, so the first launch needs no network.
ZIP="InvertedCursor-$VERSION.zip"
(cd dist && ditto -c -k --keepParent InvertedCursor.app "$ZIP")   # ditto keeps the signature intact
notarize "dist/$ZIP"
xcrun stapler staple dist/InvertedCursor.app
(cd dist && rm "$ZIP" && ditto -c -k --keepParent InvertedCursor.app "$ZIP" && shasum -a 256 "$ZIP" > "$ZIP.sha256" && cat "$ZIP.sha256")
DMG="InvertedCursor-$VERSION.dmg"
tools/make-dmg.sh dist/InvertedCursor.app "dist/$DMG" "InvertedCursor $VERSION"
codesign --force -s "$SIGN" --timestamp "dist/$DMG"
notarize "dist/$DMG"
xcrun stapler staple "dist/$DMG"
# Expected in both: source=Notarized Developer ID
spctl -a -vvv -t install "dist/$DMG"
spctl -a -vvv dist/InvertedCursor.app
(cd dist && shasum -a 256 "$DMG" > "$DMG.sha256" && cat "$DMG.sha256")   # after stapling: it changes the file
cp "dist/$DMG" dist/InvertedCursor.dmg   # same name in every release: .../releases/latest/download/InvertedCursor.dmg

if [ "$2" = "--publish" ]; then
    # The zip and its .sha256 are what the app's "Install Update" downloads: keep their names.
    NOTES="**Install:** download \`InvertedCursor.dmg\`, open it and drag InvertedCursor to Applications.
Signed and notarized: macOS opens it without a warning.
**Update:** from 0.1.6 on, choose **Install Update** in the app's menu.
Requires macOS 14 or later. Details: https://github.com/WicioW/inverted-cursor#install"
    gh release create "v$VERSION" "dist/$DMG" dist/InvertedCursor.dmg "dist/$DMG.sha256" "dist/$ZIP" "dist/$ZIP.sha256" \
        --title "InvertedCursor $VERSION" --notes "$NOTES" --generate-notes
fi
