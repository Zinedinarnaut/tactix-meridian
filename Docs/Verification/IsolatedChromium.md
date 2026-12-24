# Mac browser-process isolation checks

## Regular Atlas 0.18.0 (build 29)

On 13 December 2026 in Sydney, the existing `dist/Atlas.app` was upgraded in place on an Apple M4 running macOS 26.6.2. See [process ownership and recovery](../IsolatedChromium.md).

- The old and new designated signing requirements matched. The app manifest retained the URL handlers, update settings and account service. Only the version, build and `AtlasBrowserProcess` marker changed. The installed app passed recursive, strict signature verification.
- The previous build quit normally. The installer verified both data directories and available profile preferences before the atomic exchange. The previous executable and data were retained in a private rollback directory. The development preview was archived separately and its profile was never imported.
- At first launch, the restored tabs matched the saved session in memory, including IDs, order, addresses, titles, pins and selection. All backed-up encrypted record paths were present. Verification logged only aggregate counts and the comparison result.
- `python3 -B script/isolated/install.py --check-live` confirmed that only the XPC service mapped Chromium and that the Chromium helpers belonged to it. After the owner approved Native Atlas Safe Storage, Chromium opened the existing website cookie database and the owner confirmed pages loaded. Individual site logins were not tested.

### Integration results

| Check | Result |
| --- | --- |
| `./script/atlas_swift.sh test -j 4` | 255 tests in 35 suites passed, including session recovery across profiles and windows |
| `./script/verify_isolated.sh` | 115 checks passed in the final integration run |
| `python3 -B script/isolated/verify_upgrade.py` | Generated cookies and local storage survived the switch from the old in-process bridge to XPC in two profiles. Private data remained excluded. |
| `python3 -B script/isolated/test_install.py` | Six installer checks passed, including rollback, incomplete backup and a browser reopening during installation |
| Vault, update, signing and quit tests | 15 vault checks, six update tests, five website passkey signing tests and the normal quit regression passed |
| Disposable graphics fixture | WebGL pixel readback and WebGPU compute returned the expected results on Apple M4 through Metal with no software fallback |

## Earlier development preview

Verified on an Apple M4 running macOS 26.6.2 on 13 December 2026 in Sydney. The preview used CEF 156.0.30 with Chromium 156.0.8078.96. See [build instructions and process ownership](../IsolatedChromium.md).

### Preview packaging

The optimized local build at `dist/Atlas Isolated.app` passed recursive, strict code-signature verification. Both executables were signed ad hoc. The preview has no production appcast, URL handler registration, test-run marker or mock Keychain switch. The main executable has no CEF startup, shutdown, browser host or event pump symbols.

After opening the preview alongside the daily app, the native UI and XPC host had different process IDs. The host mapped Chromium. The UI had no Chromium framework mapping. All four browser helpers observed at startup had the XPC service as their parent. Neither preview process had a file open under the daily Atlas or Chromium application support directories at the time of inspection. The daily browser kept its original PID.

In the packaged preview, I opened a private window and entered `https://example.com/` in the address bar. The tab title changed to “Example Domain” and the page rendered beneath the Atlas toolbar. Closing that private window returned to the original New Tab. A second process check confirmed that the UI still had no Chromium framework loaded and the remaining helpers still belonged to the service.

### Preview regression results

| Command | Result |
| --- | --- |
| `./script/verify_isolated.sh --repeat 3` | 345 passing checks across three rounds, including six injected host crashes in the bridge tests and three in SwiftUI |
| `./script/atlas_swift.sh test -j 4` | 254 tests in 35 suites passed in each of three consecutive runs |
| `./script/verify_chromium.sh` | 61 checks passed in the existing in-process browser |
| `./script/tests/test_atlas_browser_actions.sh` | 35 checks passed in the existing native actions fixture |
| `./script/test_encrypted_vault.sh` | 15 storage checks passed |

The checks overlap. Repeated runs are stability checks, not additional feature coverage.

### What the fixtures exercised

- A loopback server supplied generated web content. Both Metal and software modes reproduced the expected pixel colour. The Metal check read a pixel from the drawable after the final GPU blit. The initial Retina viewport measured 1360 × 920 pixels for 680 × 460 points. A window-only screen capture separately confirmed orientation and positioning in SwiftUI.
- Tests exercised mouse targeting, page and field focus, typing, a Unicode commit, scrolling, zoom, resize, navigation, find, page text, script results, popup ownership, native confirmation, context menus, saving a generated inline PNG and downloading a generated file. The file checks provided test destinations directly to the prompt adapter. They did not drive the macOS save panel.
- A command sent during navigation was rejected before evaluation. Site cookies and local storage survived a normal client and service restart. A second named profile stayed separate, and private data was absent on reopening.
- A hidden tab could sleep after inspection. An edited form was detected without returning its text. A real extensions manager supplied its inventory. Six newly created tabs were closed before their creation callbacks completed.
- Suspending only the verified disposable service for 450 ms left an AppKit timer advancing while the JavaScript request stayed pending. Stopping that host failed the pending request once. Explicit reload recovered in a different service PID in 4.20–5.50 seconds across the six final bridge runs. These are forced-crash recovery times, not launch or page-load benchmarks.
- The actual SwiftUI shell retained two tabs, their addresses and titles, and its history count after interruption. Reloading one tab left the other disconnected until selected and reloaded. The regular Quit path acknowledged cookie flush and shutdown. A separate abrupt client-exit test found no remaining service or helper processes in its test bundle.

### Issues found while repeating the tests

The service needed its own nested framework and helper layout so the normal Chromium sandbox could resolve dependencies. The windowless renderer also needed explicit focus for composition. A secondary mouse event could carry button number zero. The preview now handles those cases. The assistant cancellation test now synchronizes with delivery of the first partial response so a busy main actor cannot cause premature cancellation. Its production cancellation code was unchanged.

## Scope of verification

This local build has not been notarized or published. These checks do not establish a speed improvement or an additional operating-system sandbox. Full input-method candidate positioning, accessibility, drag and drop, printing, DevTools windows, real extensions, camera and microphone permissions and hardware passkey authentication still need separate coverage.
