# Chromium engine

The app uses the public **Chromium Embedded Framework (CEF)** distribution, not a WebKit view. Its native SwiftUI interface hosts an AppKit `NCChromiumView`; Blink rendering, V8 JavaScript, network services, and GPU composition come from Chromium.

[Meridian for Mac](IsolatedChromium.md) runs the Chromium browser process in a bundled XPC service. The native interface presents the page through Metal, while separate helper processes handle rendering, graphics and networking.

## Runtime and build

- Pinned arm64 CEF: `156.0.30+g6028375+chromium-156.0.8078.96`.
- Minimal distribution: approximately 135 MB compressed. Downloaded from the official CEF build index and verified against the pinned SHA-256 before validated, bounded extraction. The pinned archive was also cross-checked against the index's SHA-1 at acquisition time. Partial downloads and failed staging cannot replace the last verified runtime.
- Xcode command-line tools provide Clang, Swift, codesign, and the macOS SDK. If CMake is missing, the setup script installs a local copy under the ignored `.cef` cache.
- `script/setup_chromium.sh` fetches the runtime and builds CEF's C++ wrapper and helper executable. Nothing is installed system-wide.
- `script/stage_chromium.sh /absolute/path/App.app` bundles the framework, helper applications, and licenses. The framework uses the versioned directory structure recommended for Xcode 26 signing.
- The bridge loads the framework dynamically, following CEF's macOS loader requirements.
- Helper processes initialize Chromium's seatbelt sandbox before loading CEF. The runtime does not use `--no-sandbox`.
- Chromium's OS encryption uses the app-specific `Native Atlas Safe Storage` keychain service and `Native Atlas` account. It does not request the shared key of another Chromium application. These names are stable profile configuration; changing them can make previously encrypted cookies unreadable.
- The disposable smoke test alone uses Chromium's mock keychain, with generated pages and a temporary profile. Production browsing retains real keychain encryption.
- A `CefAppProtocol`-conforming `NCApplication` must be instantiated before SwiftUI starts.
- Public bridge declarations are in `Sources/ChromiumBridge/include/ChromiumBridge.h`.

Normal browsing data lives in `~/Library/Application Support/NativeChrome/Chromium`. Private tabs have separate in-memory request contexts. Test applications can set `NATIVE_CHROME_USER_DATA_DIR` to isolate their profile.

## Implemented bridge capabilities

Real Chromium navigation and history, per-tab title and address state, loading progress, isolated private browsing contexts, page text extraction, JavaScript evaluation with serializable results, script execution, find in page, zoom, focus, print, native downloads, developer tools, popup-to-new-tab routing, and native accessibility trees. Script-created blank popups can retain their opener for sign-in handoffs. Tabs retain their browser instance while switching; `close()` permanently destroys a tab's native Chromium view without closing the parent browser window.

## Writing assistance

Chromium's native context menu adds “Ask Dot about selection” and “Improve writing.” The bridge captures the focused editor and its input selection or DOM range before the menu opens. `replaceSelection(_:)` restores that captured target after focus moves to the native assistant panel, preserves the editor's undo/input behavior, and checks that the original text still matches before replacing it. Replacement text is JSON-encoded rather than interpolated as JavaScript source. Password fields are excluded from writing capture. Selected text and replacement work in their originating frame; for an unselected editor inside an iframe, select the text first to supply its content to the assistant.

## Verification

Run `./script/verify_chromium.sh` for a signed native integration test. The app uses generated loopback HTML and a temporary profile, plus explicit HTTP and HTTPS probes of a public page. It verifies two live Chromium views, actual cookie isolation between normal/private tabs, text extraction, JavaScript execution and the Chromium user agent, closing one tab without closing its window or another tab, navigation history, back navigation, JavaScript after restoration, and textarea replacement after changing focus (including quotes/newlines). It also verifies public HTTP navigation and HTTPS content extraction without bypassing certificate checks. The production application was separately verified browsing HTTPS with the real macOS keychain. The smoke log is written to `.cef/engine-smoke.log`.

This test does not establish compatibility with every website, DRM content, Chrome's proprietary services, or production distribution/notarization. CEF is a Chromium engine integration, not a packaged Google Chrome build; Chrome account sync and extension-store compatibility are not assumed.

## Primary references

- [CEF: General Usage](https://github.com/chromiumembedded/cef/blob/master/docs/general_usage.md)
- [CEF official automated builds and release index](https://cef-builds.spotifycdn.com/index.html)
- [CEF macOS application example](https://github.com/chromiumembedded/cef/blob/master/tests/cefsimple/cefsimple_mac.mm)
- The downloaded CEF `README.txt`, `include/cef_application_mac.h`, and `include/cef_life_span_handler.h` define the bundle, event-loop, and embedded-view close requirements used here.

CEF's BSD license and Chromium's third-party credits are included in the app's Resources/Licenses directory when staged.
