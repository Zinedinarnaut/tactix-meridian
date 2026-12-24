# Local search performance on Mac

Measured 12 December 2026 on an Apple M4 Mac with 16 GB of memory, macOS 26.6.2, Swift 6.4.2 and Rust 1.98.0.

## Results

The address bar looked up 24 queries in a history of 3,000 synthetic visits. Times are medians in milliseconds over 12 measured rounds. The total is the median of complete runs.

| Implementation | Build index | 24 lookups | Total |
| --- | ---: | ---: | ---: |
| Atlas 0.17.0 | 3.33 | 36.93 | 40.36 |
| Single Swift scan with early exit | 3.36 | 17.09 | 20.43 |
| Single scan with Rust filter | 3.67 | 4.26 | 7.92 |

The filter added about 0.34 ms to initial preparation versus 0.17.0. The lookup batch took 88% less time than the original and 75% less time than the single Swift scan. The two changes together reduced total time by 80%. These measurements cover in-process address matching. They do not measure SwiftUI painting, direct input latency, sidebar speed, Chromium page loads or opening tabs.

Each implementation used the same input, including 600 search URLs, both common and rare matches, typos, complete misses, multiword queries, accents and Japanese text. After two warmup rounds, each of six possible execution orders ran twice. The test checked full arrays of suggestion IDs, titles, destinations and ordering after every round. All matched, with checksum 2675327557382477171. A separate graphics workload was active on this Mac, so exact times will vary.

## Implementation

Swift still parses and validates URLs, decodes searches, removes duplicates, orders results and enforces profile and private browsing rules. It stops as soon as enough verified results are available. It keeps up to seven suggestions with room for two history pages, as before.

The dependency-free Rust library builds a 32-byte bit mask for each row in sections of at least 64 entries. Each mask describes which one-, two- and three-byte sequences might appear in the lowercased text. A query can rule out a row if a required bit is absent. Hash collisions only allow extra candidates. Foundation verifies every candidate with the original localized comparison. Non-ASCII and control characters take the conservative path, so these rows and queries can have smaller speedups.

The C boundary borrows Swift-owned storage only for the duration of a call. Nothing is written to disk or sent to a service by the filter. Address bar indexes follow the focused history snapshot. The sidebar retains separate per-library history and bookmark masks in memory, resets them on replacement or storage failure, and stops after 300 verified matches. Existing encrypted file formats are unchanged.

## Reproduce

Run from the repository root after normal Chromium setup. The benchmark uses synthetic data and requires no sign-in.

```sh
cargo test --locked --offline --manifest-path Rust/atlas-search/Cargo.toml --target-dir .build/rust
./script/atlas_swift.sh test -c release
ATLAS_SEARCH_BENCHMARK=1 ./script/atlas_swift.sh test -c release --skip-build --filter AddressSearchBenchmarks
./script/test_encrypted_vault.sh
```

The timing test is opt-in. Plain SwiftPM without the wrapper measures the fallback and labels it accordingly. The separate vault harness also exercises the Swift-only compilation path.
