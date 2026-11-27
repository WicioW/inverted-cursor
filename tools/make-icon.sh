#!/bin/sh
# Draws the app icon (tools/icon.swift) and writes assets/AppIcon.icns, which is kept in git.
# Run again only after changing the drawing.
set -e
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p .build assets "$WORK/AppIcon.iconset"
swiftc -O tools/icon.swift -o .build/icon
.build/icon "$WORK/icon.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o assets/AppIcon.icns
cp "$WORK/icon.png" assets/AppIcon-1024.png   # for the README
echo "Done: assets/AppIcon.icns"
