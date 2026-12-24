#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:?Usage: stage_chromium.sh /absolute/path/to/App.app}"
CEF_CACHE="$ROOT/.cef"
FRAMEWORKS="$APP_BUNDLE/Contents/Frameworks"
FRAMEWORK="$FRAMEWORKS/Chromium Embedded Framework.framework"
mkdir -p "$FRAMEWORKS"
# Xcode 26's signing tools require a versioned framework layout.
if [[ ! -f "$FRAMEWORK/Versions/A/Chromium Embedded Framework" ]]; then
  rm -rf "$FRAMEWORK"
  mkdir -p "$FRAMEWORK/Versions/A"
  ditto "$CEF_CACHE/current/Release/Chromium Embedded Framework.framework" "$FRAMEWORK/Versions/A"
  ln -s A "$FRAMEWORK/Versions/Current"
  ln -s 'Versions/Current/Chromium Embedded Framework' "$FRAMEWORK/Chromium Embedded Framework"
  ln -s 'Versions/Current/Resources' "$FRAMEWORK/Resources"
  ln -s 'Versions/Current/Libraries' "$FRAMEWORK/Libraries"
fi
for SUFFIX in '' ' (Alerts)' ' (GPU)' ' (Plugin)' ' (Renderer)'; do
  rm -rf "$FRAMEWORKS/NativeChrome Helper$SUFFIX.app"
  rm -rf "$FRAMEWORKS/ctOS Helper$SUFFIX.app"
  HELPER_NAME="Meridian Helper$SUFFIX"
  HELPER_BUNDLE="$FRAMEWORKS/$HELPER_NAME.app"
  HELPER_ID_SUFFIX="$(printf '%s' "$SUFFIX" | tr -cd '[:alpha:]' | tr '[:upper:]' '[:lower:]')"
  mkdir -p "$HELPER_BUNDLE/Contents/MacOS"
  rm -f "$HELPER_BUNDLE/Contents/MacOS/$HELPER_NAME"
  cp "$CEF_CACHE/ctOS Helper" "$HELPER_BUNDLE/Contents/MacOS/$HELPER_NAME"
  cat > "$HELPER_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$HELPER_NAME</string>
<key>CFBundleIdentifier</key><string>local.nativechrome.helper${HELPER_ID_SUFFIX:+.$HELPER_ID_SUFFIX}</string>
<key>CFBundleName</key><string>$HELPER_NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
<key>LSBackgroundOnly</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  printf 'APPL????' > "$HELPER_BUNDLE/Contents/PkgInfo"
done
mkdir -p "$APP_BUNDLE/Contents/Resources/Licenses"
cp "$CEF_CACHE/current/LICENSE.txt" "$APP_BUNDLE/Contents/Resources/Licenses/CEF.txt"
cp "$CEF_CACHE/current/CREDITS.html" "$APP_BUNDLE/Contents/Resources/Licenses/Chromium.html"
