#!/bin/bash
# Run after script/verify_chromium.sh prepares the disposable helper bundle.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d /tmp/atlas-browser-actions.XXXXXXXX)"
server=''
cleanup() {
  if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
  [[ "$work" == /tmp/atlas-browser-actions.* ]] && rm -r "$work"
}
trap cleanup EXIT
test -d .cef/EngineSmoke.app/Contents/Frameworks
app="$work/EngineSmoke.app"
cp -cR .cef/EngineSmoke.app "$app"
mkdir "$work/Sample" "$work/public" "$work/received"
echo '{"manifest_version":3,"name":"Atlas disposable sample","version":"1.0","description":"Test only."}' > "$work/Sample/manifest.json"
# Serve only generated fixtures. Browser data and download destinations stay outside public/.
python3 - "$work" <<'PY' &
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from functools import partial
from pathlib import Path
import sys, time
root = Path(sys.argv[1])

class Handler(SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/complete.txt", "/cancel.txt"):
            return super().do_GET()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Disposition", f'attachment; filename="{self.path[1:]}"')
        self.send_header("Content-Length", str(128 * 16384))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            for i in range(128):
                self.wfile.write(bytes([65 + i % 26]) * 16384)
                self.wfile.flush()
                time.sleep(0.025)
        except (BrokenPipeError, ConnectionResetError):
            pass  # Expected on cancellation.

server = ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root/"public"))
(root/"origin").write_text("http://127.0.0.1:%d" % server.server_port)
server.serve_forever()
PY
server=$!
exe="$app/Contents/MacOS/EngineSmoke"
rm "$exe"
xcrun clang++ -std=c++20 -fobjc-arc -mmacosx-version-min=14.0 -I .cef/current -I Sources/ChromiumBridge/include \
  script/tests/atlas_browser_actions.mm .cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a -framework Cocoa -o "$exe"
export NATIVE_CHROME_TESTING=1 NATIVE_CHROME_USER_DATA_DIR="$work/Profile" ATLAS_FIXTURE_ROOT="$work"
ATLAS_FIXTURE_SOFTWARE=1 "$exe" -Atlas.hardwareAcceleration NO
"$exe" "--load-extension=$work/Sample"
