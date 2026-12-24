# Chromium in Meridian for Mac

Meridian runs Chromium's browser process in an XPC service inside the normal Mac app. The service and the native interface have separate lifetimes.

[OpenAI’s OWL engineering article](https://openai.com/index/building-chatgpt-atlas/) describes why moving the Chromium browser process out of the app matters even when renderers already run in other processes. This implementation uses public CEF windowless rendering, macOS XPC, IOSurface and Metal. OWL’s Chromium modifications and Mojo interfaces are outside this implementation.

## Build and upgrade

The regular Run action invokes `./script/build_and_run.sh`. It builds and signs a complete `TACTIX Meridian.app` before asking the previous build to quit. `--stage` creates a verified candidate in `.private/isolated-build/ready` without disturbing the installed browser. `--install` uses the candidate, revalidates the app and service, then installs and starts the browser at `dist/TACTIX Meridian.app`. The previous separate preview commands are retired.

The installer keeps `com.ziz.native-atlas`, the existing signing identity, web and account URL handlers, the normal Sparkle feed and its update key. The app continues to read `~/Library/Application Support/NativeAtlas` and its existing encrypted vault. The service uses the existing `NativeChrome/Chromium` root, `Default` profile, named `AtlasProfile-<uuid>` directories and `Native Atlas Safe Storage` Keychain item. The first time this new executable uses that item, macOS may ask the owner to approve it. The service ignores environment-based profile overrides. The old preview's data remains separate.

### Session and rollback

Finish downloads and unsent forms and close private work before restarting. The old app freezes normal window sessions by profile and waits for account state and cookie writes. It can refuse to quit. The installer waits for all processes in the old app to exit and never force-quits them. On the initial switch to XPC or when renaming the original Atlas bundle, the installer clones and verifies both data directories and available profile preferences into a private dated folder in `~/Library/Application Support/Atlas Upgrades`. The old app is kept as `Atlas.previous` there. Both applications use the same data format. Nothing is re-encrypted, imported from a preview or merged with another profile.

The app now installs as `TACTIX Meridian.app`. The main executable inside the bundle retains the name `Atlas`. A failed post-swap signature check reverses the swap before launch. If manual recovery is needed, quit Meridian cleanly first and save a fresh copy of any data changed since the upgrade. Verify the previous signed bundle and restore just the application to its original path first. Restoring old profile files can undo more recent browsing and invalidate rotated account sessions. Only use the data snapshot after reviewing the current state and preserving it separately.

A verification launch uses `--verify-restoration`. The app compares the freshly loaded tabs against the encrypted session in memory. Its local log reports only counts and whether the IDs, order, URLs, titles, pins and selection matched. It does not record their values. Ordinary launches omit this check.

## Process ownership

| Component | Runs in | Responsibility |
| --- | --- | --- |
| SwiftUI, AppKit, Meridian stores and Rust search | Meridian | Windows, tab selection, trusted controls, user decisions and encrypted library |
| Browser proxy and frame presenter | Meridian | Nonblocking commands, document-bound requests, input and on-screen presentation |
| `AtlasHost.xpc` | Separate per-app XPC service | CEF initialization, message pump, browser handles, contexts, cookie storage and shutdown |
| Chromium helper apps | Children of the service | Renderers, network and GPU work managed by Chromium |

The UI executable links the proxy in `Sources/ChromiumIsolation`. Only the service builds `ChromiumBridge.mm` with `ATLAS_CHROMIUM_HOST` and links the CEF wrapper. The embedded Chromium framework and its helper apps live under the service’s own Frameworks directory so sandboxed helpers resolve the expected bundle. The service is a separate same-user process. Its isolation improves fault containment. It does not turn the whole browser process into an App Sandbox or a separate user account.

Meridian begins its connection to the browser service after network configuration, in parallel with creating the first window. The app delegate reuses that connection.

## Rendering and input

1. SwiftUI inserts an AppKit proxy view. It sends the tab ID, profile, visibility, bounds in points, backing scale, display refresh rate and focus state to the host. The Metal path follows the current display up to 120 Hz. Low Power Mode caps it at 60 Hz. Software rendering stays at 60 Hz.
2. The host creates a windowless Chromium browser. CEF retains ownership of its accelerated buffer and may reuse it as soon as its callback finishes. The host copies into a private IOSurface using a Metal blit and completes that copy inside the callback. This wait is confined to the service.
3. XPC transfers a right to the frame. The UI blits it into a CAMetalLayer drawable on a dedicated queue. Only after the GPU has finished reading does the UI acknowledge that frame. Software rendering copies rows and uses an independent CGImage. The path includes copies and is not zero-copy.
4. The service permits at most three outstanding frame buffers per viewport. If it reaches this limit, it asks Chromium for another paint after an acknowledgement. It retains one spare transfer surface during continuous painting and releases it when idle. Hiding the viewport stops new frames and releases the spare immediately. The compositor can use two Metal drawables per plane. Page and drop-down surfaces have separate client layers.
5. Clicks, scrolling, physical keys, composition, editor commands, context menus, downloads and file prompts use explicit message types. CEF callbacks stay in the service. User decisions have per-tab tokens and are invalidated when their tab closes.

## Interruption and recovery

Each side checks the other bundle’s code signing requirement. The service also checks the client path and effective user. Messages carry a protocol version and an opaque tab UUID. Property-list payloads are bounded to 8 MiB. Images travel outside these payloads. Page reads, evaluations, editing, site details and resource inspection use the current document identity and URL.

A lost connection discards its endpoints and fails outstanding operations once. The SwiftUI store keeps tab titles and addresses, stops loading indicators, marks active downloads interrupted and cancels affected assistant work. **Reload page** creates a fresh service when needed and navigates only the chosen tab to its saved HTTP(S) URL. The other tabs stay disconnected until selected and reloaded. Meridian never replays form input or POST bodies. In-memory JavaScript state, unsaved edits, private storage and per-tab back/forward history may be lost. macOS can throttle a replacement service for several seconds after a crash.

Normal Quit requests a cookie flush, browser closure and a second flush before the service acknowledges shutdown. The app keeps handling events while this work completes.

## Verification

Run `./script/verify_isolated.sh` from a logged-in Mac session. `--bridge-only` skips the full SwiftUI fixture. `--repeat 2` repeats the scenarios without recompiling. The suite builds fresh locally signed test bundles, uses a loopback-only fixture with generated content and keeps browser data in disposable directories. Its stop and crash tests check the exact path of the unique test host before signalling it. The installed app and its service are excluded. See [validation and remaining work](Verification/IsolatedChromium.md).

Run `python3 -B script/isolated/verify_upgrade.py` to write generated site data with the former in-process bridge and reopen it using the XPC bridge. The test verifies that Personal and a second profile retain cookies and local storage in the same directories and that private data is gone. It uses a loopback page, temporary files and a mock Keychain. `python3 -B script/isolated/test_install.py` covers the installer and rollback on generated files.
