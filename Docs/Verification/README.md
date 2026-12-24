# Testing TACTIX Meridian

Reports preserve the names, versions and measurements used when each test ran. Earlier releases appear as Atlas or ctOS.

The checks below use generated data. Run them from the repository root. Personal screenshots, local deployment records and signing settings stay outside this repository.

| Area | What to check |
| --- | --- |
| [Meridian 0.49.2 vs Chrome](BrowserBenchmarks/2026-12-23-Meridian/README.md) | Compare startup, scroll timing, tab switching, and physical memory before and after the update. |
| [Address bar search](RustSearch.md) | Compare complete ordered suggestions across Swift and Rust implementations before comparing lookup times. |
| [Shields and browser registration](AtlasIntegrations.md) | Check URL and file handlers, request blocking, cookie handling, page layout and all four MEN listeners. |
| [Zero and MEN](AtlasZero43.md) | Verify the ARM64 programs, reversible edits and route choices. Compare simulated delay and CPU cost separately. |
| [Chromium isolation](IsolatedChromium.md) | Verify the browser service, frame presentation, crash recovery and profile separation using disposable profiles. |
| [Metal](Metal.md) | Measure avatar processing and cached tab navigation separately. |
| [Research tools](AskAtlasResearch.md) | Check source handling, cancellation and model behavior. |
| [Workspace](AtlasWorkspace.md) | Test notebook persistence, comparisons and UI layout. |

## Quick checks

The search crate has no third-party dependencies. Use a Rust toolchain with Cargo and edition 2024 support.

```sh
cargo test --locked --offline --manifest-path Rust/atlas-search/Cargo.toml
```

For Zero and MEN, use Rust 1.89 or later after the [initial dependency fetch](../../README.md#build-and-run). The local transport tests use temporary pairings. On macOS, append `-- --include-ignored` to the first command to include the Apple assembler checks.

```sh
cargo test --release --locked --offline --manifest-path Rust/atlas-zero/Cargo.toml
cargo test --release --locked --offline --manifest-path Rust/atlas-men/Cargo.toml
```

On an Apple silicon Mac with Xcode, the following checks exercise the iPhone core and a disposable Chromium host. The first Chromium run can download the pinned runtime.

```sh
python3 -B iOS/tools/test_core.py
./script/verify_isolated.sh --bridge-only
```

The reports describe specific builds and devices. Reproduce a measurement before using it to characterize a different release.
