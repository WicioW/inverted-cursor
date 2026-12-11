#!/bin/sh
# Builds InvertedCursor.app (universal: Apple Silicon + Intel), a menu bar app with no Dock icon.
#   tools/make-app.sh              installs into ~/Applications and replaces the running app
#   IC_OUT=<folder> IC_VERSION=<x.y.z> tools/make-app.sh    used by tools/release.sh
# Ad-hoc signature unless IC_SIGN names a certificate (tools/release.sh: Developer ID, Hardened
# Runtime, timestamp). The app needs no privacy permission, so no grant is lost on rebuild.
set -e
cd "$(dirname "$0")/.."
OUT="${IC_OUT:-$HOME/Applications}"
VERSION="${IC_VERSION:-0.0.0}"
mkdir -p .build "$OUT"
for arch in arm64 x86_64; do
    # macOS 14: NSScreen.displayLink(target:selector:)
    swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" InvertedCursor/main.swift -o ".build/InvertedCursor-$arch"
done
lipo -create -output .build/InvertedCursor .build/InvertedCursor-arm64 .build/InvertedCursor-x86_64

APP="$OUT/InvertedCursor.app"
# SIGTERM: the app gives the real cursor back before it exits.
[ "$OUT" = "$HOME/Applications" ] && { pkill -f "InvertedCursor.app/Contents/MacOS/InvertedCursor" || true; }
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/InvertedCursor "$APP/Contents/MacOS/InvertedCursor"
mkdir -p "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/"   # drawn by tools/make-icon.sh
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.github.wiciow.invertedcursor</string>
    <key>CFBundleName</key><string>InvertedCursor</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleExecutable</key><string>InvertedCursor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
# No entitlements: the private frameworks are Apple's own, which the Hardened Runtime lets load.
codesign --force -s "${IC_SIGN:--}" ${IC_SIGN:+--options runtime --timestamp} "$APP"
echo "Done: $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/InvertedCursor"))"
