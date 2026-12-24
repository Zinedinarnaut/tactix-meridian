#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRAND="$ROOT/Assets/Brand"
ASSETS="$ROOT/iOS/Resources/Assets.xcassets"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$BRAND/Meridian.iconset" "$ASSETS/AtlasMark.imageset"
# Supply the full-resolution master to the same view that renders the in-app mark.
cp "$BRAND/Meridian-Master.png" "$WORK/AtlasMark.png"
xcrun swiftc -parse-as-library "$ROOT/Sources/Atlas/Brand/AtlasBrand.swift" \
  "$ROOT/script/render_mac_icon.swift" -o "$WORK/render-icon"
"$WORK/render-icon" "$BRAND/Meridian-macOS.png"
sips -z 1024 1024 "$BRAND/Meridian-Master.png" --out "$ASSETS/AppIcon.appiconset/Atlas.png" >/dev/null
sips -z 256 256 "$BRAND/Meridian-Master.png" --out "$ASSETS/AtlasMark.imageset/AtlasMark.png" >/dev/null
for SIZE in 16 32 128 256 512; do
  sips -z "$SIZE" "$SIZE" "$BRAND/Meridian-macOS.png" --out "$BRAND/Meridian.iconset/icon_${SIZE}x${SIZE}.png" >/dev/null
  DOUBLE=$((SIZE * 2))
  sips -z "$DOUBLE" "$DOUBLE" "$BRAND/Meridian-macOS.png" --out "$BRAND/Meridian.iconset/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$BRAND/Meridian.iconset" -o "$BRAND/Meridian.icns"
echo "Prepared TACTIX Meridian app icons."
