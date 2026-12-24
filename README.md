<img align="right" src="Assets/Brand/Meridian.iconset/icon_128x128@2x.png" alt="" width="94">

# TACTIX Meridian

Meridian is a web browser for macOS and iPhone, built by [TACTIX Engineering](Assets/Brand/README.md). You can browse on either device without an account.

[Browser guide](Docs/BrowserGuide.md) · [Build and run](#build-and-run) · [Configuration](Docs/Credentials.md) · [Tests and benchmarks](Docs/Verification/README.md)

## Reading and research on Mac

Select a passage, press **⇧⌘C** and choose **Notebook**. The clip keeps a link to the page it came from. Already closed the tab? Open **Smart History** with **⌥⇧⌘H** and try `site:github.com last Thursday`.

Use **⌥⌘S** to compare up to four pages side by side. You can pin clips to a [corkboard](Docs/BrowserGuide.md#workspace-on-mac) or mark them up on the [whiteboard](Docs/BrowserGuide.md#whiteboard-on-mac). Notes and boards stay in your local profile.

[Dot](Docs/Dot.md), Meridian’s assistant, opens beside the page. Ask about a selection or edit a draft together in Canvas. If you set up [hosted browsing](Rust/atlas-dot/browser/README.md), Dot gets its own Chromium session. You can take over and hand it back at any point.

## Build and run

### macOS

You’ll need an Apple silicon Mac running macOS 14 or later, Xcode with its command line tools, Python 3, CMake and Rust 1.89 or later. The first build downloads the pinned Chromium runtime.

Run these commands from the root of a fresh checkout. The example configuration uses a placeholder update address and needs no credentials.

```sh
. ./.env.example
swift package --package-path Modules/AtlasTextual resolve
for crate in atlas-core atlas-men atlas-zero atlas-shields; do
  cargo fetch --locked --manifest-path "Rust/$crate/Cargo.toml"
done
./script/build_and_run.sh --stage
```

Staging builds and verifies the app while your browser stays open. The next command quits any running copy of Meridian and launches `dist/TACTIX Meridian.app`. Save unfinished work and close private tabs first.

```sh
./script/build_and_run.sh --install
```

If you’re upgrading from Atlas, the [bundle identifier, profile paths and Keychain entries](Docs/IsolatedChromium.md#build-and-upgrade) are unchanged. That’s why the executable and several source directories still use the Atlas name.

### iPhone

Run `./iOS/build_ios.sh` with Xcode and the iOS 26 SDK for an unsigned device build. The [iPhone guide](iOS/README.md) covers signing and installation.

## Source guide

| Component | Implementation |
| --- | --- |
| [Mac browser](Sources/Atlas) | SwiftUI and AppKit own the window. [Chromium runs in an XPC service](Docs/IsolatedChromium.md) and shares frames with the app through IOSurface and Metal. |
| [iPhone browser](iOS) | SwiftUI and WebKit, with separate regular and private browsing sessions. |
| [Browser core](Rust/atlas-core) | Rust handles [history and bookmark search](Rust/atlas-search), tab management, downloads and session storage on Mac. |
| [Accounts and sync](Rust/atlas-accounts) | The [API gateway](Cloudflare/meridian-api) forwards requests to Rust services backed by PostgreSQL and Redis. [Sync](Docs/BrowserSync.md) covers bookmarks, history and open tabs. |
| [Dot](Sources/Atlas/Dot) | The Mac client manages conversations and [tools](Docs/DotTools.md). [Dot Cloud](Rust/atlas-dot) runs scheduled tasks while the browser is closed. |
| [Mesh Encrypted Network](Docs/MEN-Overview.md) | Optional Mac routing through paired gateways. Browser, Dot, agent and service traffic use separate connections. [Shields](Rust/atlas-shields) filters ads and trackers when MEN is on. |

For a self-hosted setup, start with the [configuration examples](Docs/Credentials.md). The [routing diagram](Docs/MEN-Route.svg) shows which connections pass through a gateway and where HTTPS terminates.

## Testing

```sh
./script/atlas_swift.sh test
python3 -B -m unittest discover -s script/isolated
python3 -B iOS/tools/test_core.py
```

The [test guide](Docs/Verification/README.md) covers the Rust services and isolated browser tests. The [Mac comparison with Chrome](Docs/Verification/BrowserBenchmarks/2026-12-23-Meridian/README.md) includes the individual runs, test conditions and memory measurements for Meridian 0.49.2.

---

<a href="Assets/Brand/README.md"><img src="Assets/Brand/PublisherCredit.png" width="156" alt="TACTIX Engineering"></a>

The Mac app bundles third-party notices in `Contents/Resources/Licenses`.
