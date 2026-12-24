#!/usr/bin/env bash
set -euo pipefail
# Disposable AppKit-only regression. No Atlas profile, CEF, Keychain, network,
# production process or user authentication window is accessed.
TASK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/atlas-termination-regression.XXXXXX")"
trap 'rm -rf "$TASK_DIR"' EXIT
cat > "$TASK_DIR/main.swift" <<'SWIFT'
import AppKit
import Foundation
import Darwin

final class TerminationDelegate: NSObject, NSApplicationDelegate {
    var signalSource: DispatchSourceSignal?
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            if CommandLine.arguments.contains("--fixed") {
                RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
                    NSApp.terminate(nil)
                }
            } else { NSApp.terminate(nil) }
        }
        source.resume(); signalSource = source
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { kill(getpid(), SIGTERM) }
        // The negative control deliberately starves its own reply. Bound only
        // this generated harness process; never signal another application.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            fputs("WATCHDOG_TIMEOUT\n", stderr)
            _exit(3)
        }
    }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        fputs("SHOULD_TERMINATE\n", stderr)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            fputs("ASYNC_REPLY\n", stderr)
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { fputs("WILL_TERMINATE\n", stderr) }
}

let app = NSApplication.shared
let delegate = TerminationDelegate()
app.delegate = delegate
app.setActivationPolicy(.prohibited)
app.run()
SWIFT
xcrun swiftc -swift-version 5 "$TASK_DIR/main.swift" -o "$TASK_DIR/TerminationHarness"
set +e
"$TASK_DIR/TerminationHarness" --negative-control > "$TASK_DIR/control.log" 2>&1
CONTROL_STATUS=$?
set -e
if [[ "$CONTROL_STATUS" != 3 ]] || ! /usr/bin/grep -q '^SHOULD_TERMINATE$' "$TASK_DIR/control.log" || /usr/bin/grep -q '^ASYNC_REPLY$' "$TASK_DIR/control.log"; then
  cat "$TASK_DIR/control.log"
  echo 'FAIL: negative control did not reproduce main-queue termination starvation.' >&2
  exit 1
fi
echo 'PASS: main-dispatch SIGTERM control reproduces a starved asynchronous termination reply.'
"$TASK_DIR/TerminationHarness" --fixed > "$TASK_DIR/fixed.log" 2>&1
if ! /usr/bin/grep -q '^ASYNC_REPLY$' "$TASK_DIR/fixed.log" || ! /usr/bin/grep -q '^WILL_TERMINATE$' "$TASK_DIR/fixed.log"; then
  cat "$TASK_DIR/fixed.log"
  echo 'FAIL: run-loop termination did not complete its asynchronous reply.' >&2
  exit 1
fi
echo 'PASS: run-loop SIGTERM termination completes its asynchronous reply and exits cleanly.'
