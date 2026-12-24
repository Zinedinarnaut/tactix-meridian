#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/script/setup_chromium.sh"
SMOKE_BUILD_APP="$ROOT/.cef/EngineSmoke.app"
SMOKE_LAUNCH_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/native-chrome-engine-smoke.XXXXXX")"
SMOKE_SERVER_PID=''
trap 'if [[ -n "$SMOKE_SERVER_PID" ]]; then kill "$SMOKE_SERVER_PID" 2>/dev/null || true; wait "$SMOKE_SERVER_PID" 2>/dev/null || true; fi; if [[ -f "$SMOKE_LAUNCH_ROOT/engine-smoke.log" ]]; then cp "$SMOKE_LAUNCH_ROOT/engine-smoke.log" "$ROOT/.cef/engine-smoke.log"; fi; rm -rf "$SMOKE_LAUNCH_ROOT"' EXIT
python3 "$ROOT/script/cef-smoke-server.py" "$SMOKE_LAUNCH_ROOT/port" &
SMOKE_SERVER_PID=$!
for ((CHECK=0; CHECK<50; CHECK++)); do
  [[ -f "$SMOKE_LAUNCH_ROOT/port" ]] && break
  sleep 0.1
done
SMOKE_ORIGIN="http://127.0.0.1:$(cat "$SMOKE_LAUNCH_ROOT/port")"
SMOKE_EXTENSION="$SMOKE_LAUNCH_ROOT/ExtensionFixture"
python3 - "$SMOKE_EXTENSION" <<'PY'
from pathlib import Path
import json,sys
folder=Path(sys.argv[1]); folder.mkdir()
manifest={'manifest_version':3,'name':'Atlas Synthetic Extension','version':'1.0','description':'Disposable localhost-only native-engine fixture.',
          'content_scripts':[{'matches':['http://127.0.0.1/*'],'js':['content.js'],'run_at':'document_end'}]}
(folder/'manifest.json').write_text(json.dumps(manifest))
(folder/'content.js').write_text("document.documentElement.dataset.atlasExtensionFixture='active';\n")
PY
SMOKE_APP="$SMOKE_BUILD_APP"
SMOKE_LOG="$SMOKE_LAUNCH_ROOT/engine-smoke.log"
mkdir -p "$SMOKE_APP/Contents/MacOS"
rm -f "$SMOKE_APP/Contents/MacOS/EngineSmoke"
xcrun clang++ -std=c++20 -fobjc-arc -mmacosx-version-min=14.0 \
  -I "$ROOT/.cef/current" -I "$ROOT/Sources/ChromiumBridge/include" \
  "$ROOT/script/cef-smoke.mm" "$ROOT/Sources/ChromiumBridge/ChromiumBridge.mm" \
  "$ROOT/.cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a" \
  -framework Cocoa -o "$SMOKE_APP/Contents/MacOS/EngineSmoke"
cat > "$SMOKE_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>EngineSmoke</string>
<key>CFBundleIdentifier</key><string>local.nativechrome.engine-smoke</string>
<key>CFBundleName</key><string>EngineSmoke</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSPrincipalClass</key><string>NCApplication</string>
</dict></plist>
PLIST
"$ROOT/script/stage_chromium.sh" "$SMOKE_APP"
codesign --force --deep --sign - "$SMOKE_APP"
codesign --verify --deep --strict "$SMOKE_APP"
# Launch an immutable signed copy to avoid Launch Services caching the compiler's
# temporary ad-hoc signature while the executable is still being rebuilt.
SMOKE_APP="$SMOKE_LAUNCH_ROOT/EngineSmoke.app"
ditto "$SMOKE_BUILD_APP" "$SMOKE_APP"
: > "$SMOKE_LOG"
run_smoke_phase() {
  local phase="$1"
  shift
  local phase_log="$SMOKE_LAUNCH_ROOT/engine-$phase.log"
  local phase_pid="$SMOKE_LAUNCH_ROOT/process-$phase"
  : > "$phase_log"
  /usr/bin/open -n "$SMOKE_APP" --stdout "$phase_log" --stderr "$phase_log" --args \
    "--test-origin=$SMOKE_ORIGIN" "--test-profile-directory=$SMOKE_LAUNCH_ROOT/Profile" "--test-pid-path=$phase_pid" "$@"
  local max_checks=600
  [[ "${1:-}" == "--extension-picker-fixture" || "${SMOKE_PICKER_FIXTURE:-}" == 1 ]] && max_checks=6000
  for ((CHECK=0; CHECK<max_checks; CHECK++)); do
    if /usr/bin/grep -q 'ENGINE_SMOKE_' "$phase_log"; then
      cat "$phase_log" | tee -a "$SMOKE_LOG"
      /usr/bin/grep -q 'ENGINE_SMOKE_PASS' "$phase_log"
      if [[ "$*" == *"--application-quit-fixture"* ]]; then
        local fixture_pid
        fixture_pid="$(cat "$phase_pid")"
        for ((CHECK=0; CHECK<80; CHECK++)); do
          if ! kill -0 "$fixture_pid" 2>/dev/null; then
            echo 'PASS application Quit exits the real process after acknowledged shutdown' | tee -a "$SMOKE_LOG"
            return 0
          fi
          sleep 0.1
        done
        echo 'FAIL application Quit process remains alive after its shutdown reply' | tee -a "$SMOKE_LOG"
        return 1
      fi
      return $?
    fi
    sleep 0.1
  done
  cat "$phase_log" | tee -a "$SMOKE_LOG"
  echo "Chromium smoke phase $phase did not report a result." >&2
  return 1
}
if [[ "${1:-}" == "--application-quit" ]]; then
  run_smoke_phase application-quit --application-quit-fixture
  exit 0
elif [[ "${1:-}" == "--extensions-picker-fixture" ]]; then
  export SMOKE_PICKER_FIXTURE=1
  echo "EXTENSION_FIXTURE_DIRECTORY=$SMOKE_EXTENSION"
  echo "EXTENSION_FIXTURE_APP=$SMOKE_APP"
  run_smoke_phase extensions --extensions-native-probe --extension-picker-fixture
  exit 0
elif [[ "${1:-}" == "--extensions-native-probe" || "${1:-}" == "--extensions" ]]; then
  run_smoke_phase extensions --extensions-native-probe "--load-extension=$SMOKE_EXTENSION"
  exit 0
elif [[ "${1:-}" == "--extensions-embedded-probe" ]]; then
  run_smoke_phase extensions --extensions-only
  exit 0
elif [[ "${1:-}" == "--profiles" ]]; then
  run_smoke_phase main --keep-profile-fixture --profile-only
else
  run_smoke_phase main --keep-profile-fixture
fi
# The first process has completed CefShutdown before reporting success. Allow
# Launch Services to finish its exit before opening the same generated profile.
sleep 1
python3 - "$SMOKE_LAUNCH_ROOT/Profile" <<'PY' | tee -a "$SMOKE_LOG"
from pathlib import Path
import sqlite3,sys
root=Path(sys.argv[1])
for name in ('a1111111-1111-4111-8111-111111111111','b2222222-2222-4222-8222-222222222222'):
    directory=root/('AtlasProfile-'+name)
    paths=[directory/'Cookies',directory/'Network'/'Cookies']
    path=next((p for p in paths if p.is_file()),None)
    if path is None:
        print('Synthetic cookie disk witness:',name[0],False)
        continue
    with sqlite3.connect(path.as_uri()+'?mode=ro',uri=True) as db:
        count=db.execute("SELECT COUNT(*) FROM cookies WHERE name='profile_fixture' AND expires_utc>0 AND length(encrypted_value)>0").fetchone()[0]
    print('Synthetic cookie disk witness:',name[0],count==1)
PY
run_smoke_phase persistence --reopen-profile-fixture
run_smoke_phase application-quit --application-quit-fixture
