#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
python3 tools/generate_project.py
CTOS_IOS_DERIVED_DATA="${CTOS_IOS_DERIVED_DATA:-/tmp/ctos-browser-ios}"
xcodebuild -project ctOSBrowser.xcodeproj -scheme CTOSBrowser -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath "$CTOS_IOS_DERIVED_DATA" CODE_SIGNING_ALLOWED=NO build
