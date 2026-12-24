#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app="$PWD/dist/TACTIX Meridian.app"
case "$mode" in
  run|--verify|verify|--debug|debug|--logs|logs|--telemetry|telemetry|--build|build|--stage|--install) ;;
  # These previously launched a separate browser. Never silently restart an
  # existing session when an older script asks to run the retired preview.
  --isolated|--isolated-build) echo "TACTIX Meridian.app now includes Chromium isolation by default. Use --stage to build without restarting." >&2; exit 2 ;;
  *) echo "usage: $0 [--stage|--install|--build|--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
if [[ "$mode" != --install ]]; then
  case "$mode" in
    --debug|debug) python3 script/isolated/daily.py --debug ;;
    *) python3 script/isolated/daily.py ;;
  esac
fi
case "$mode" in
  --stage) exit 0 ;;
  --build|build) python3 script/isolated/install.py --build-only ;;
  --debug|debug) python3 script/isolated/install.py --build-only; exec lldb -- "$app/Contents/MacOS/Atlas" ;;
  --logs|logs) python3 script/isolated/install.py; exec /usr/bin/log stream --info --style compact --predicate 'process == "Atlas" OR process == "AtlasHost"' ;;
  --telemetry|telemetry) python3 script/isolated/install.py; exec /usr/bin/log stream --info --style compact --predicate 'subsystem == "com.ziz.native-atlas"' ;;
  --verify|verify|--install) python3 script/isolated/install.py --verify ;;
  *) python3 script/isolated/install.py ;;
esac
