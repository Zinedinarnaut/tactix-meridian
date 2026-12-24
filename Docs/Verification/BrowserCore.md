# Mac browser core performance

Run `./script/benchmark/browser_core.sh` from the repository root on an otherwise idle Mac. The script builds an optimized Swift test target against the release Rust library and runs the seven suites serially. It uses synthetic visits, bookmarks, transfers, devices and tabs. Session tests use temporary vaults with in-memory test keys. It never opens a daily profile, signs in or sends a sync packet.

## Bookmarks, downloads and session saves in 0.35.0

Measured on 15 December 2026 on Apple M4, arm64, Swift 6.4.2 and Rust 1.98.0. These are median milliseconds per named batch or individual save. The ratio divides the 0.34.0 time by the 0.35.0 time. Values below 1 mean the new path took longer. The tests include native preparation, calls into Rust and result conversion. They compare identical inputs and alternate the order of the implementations after two warmup rounds.

### Bookmarks

| Work over 3,000 entries | Previous cold | New cold | Ratio | Previous warm | New warm | Ratio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 128 address bar bookmark checks | 0.87629 | 0.14025 | 6.25× | 0.86008 | 0.00500 | 172.02× |
| 10 sidebar searches | 3.37008 | 2.22758 | 1.51× | 2.71233 | 1.69617 | 1.60× |
| 10 command palette searches | 52.35875 | 2.25325 | 23.24× | 52.61867 | 1.68521 | 31.22× |

Cold batches include building each index. Warm batches repeat the requests against the same snapshot. The membership workload has 64 hits and 64 misses. The sidebar previously used a Rust prefilter. The command palette scanned bookmarks with Foundation matching. Both respect the original ordered caps of 300 and five respectively. Each of 11 samples compares all returned results. The large lookup gain reflects the switch from scanning to a hash index.

### Downloads and encrypted saves

| Operation | Previous (ms) | New (ms) | Ratio |
| --- | ---: | ---: | ---: |
| Progress only, 8 rows | 0.03854 | 0.03433 | 1.12× |
| Progress and active list, 8 rows | 0.14175 | 0.14492 | 0.98× |
| Progress only, 512 rows | 0.08021 | 0.04858 | 1.65× |
| Progress and active list, 512 rows | 0.29221 | 0.14767 | 1.98× |
| Changed session, 8 tabs | 0.31433 | 0.22946 | 1.37× |
| Repeated session, 8 tabs | 0.31229 | 0.02654 | 11.77× |
| Changed session, 512 tabs | 1.10696 | 0.41667 | 2.66× |
| Repeated session, 512 tabs | 1.10213 | 0.14454 | 7.62× |

With eight rows, refreshing the active list took about 0.003 ms longer across 512 callbacks. With 512 rows, the same work took about half as long.

Each download sample delivers 512 callbacks across four active transfers in an already populated window. The active-list variant also checks for ongoing transfers and reads progress from the newest active row. The test compares every final row and the accumulated progress. The timers exclude connection speed, file I/O and drawing. Rust tracks active transfer IDs for every list size. For fewer than 64 rows, Swift updates progress locally when the active state stays the same and filters the short list directly.

Session timings include serialization, encryption, comparison and verified file operations on temporary storage. A changed save alternates which tab is selected. Repeated saves verify the old ciphertext and skip rewriting identical content. The earlier implementation always rewrote the record. Separate readers decode both results outside the timed region and compare IDs, order, exact title and URL bytes, pins and selection. Both download and session tests use 21 samples.

## History, sync and tab management in 0.34.0

Atlas 0.34.0 on Apple M4, arm64, Swift 6.4.2 and Rust 1.98.0. Each column shows median milliseconds per operation or named batch. The planner, merge and history timings use 21, 11 and 11 samples respectively. Tab timings use 20 samples, each averaged over 256 iterations at 8 tabs or 8 iterations at 512 tabs.

| Operation | Previous Swift (ms) | Rust-backed (ms) | Speedup |
| --- | ---: | ---: | ---: |
| Smart History, ten queries including index build | 140.29 | 39.51 | 3.55× |
| Smart History, ten repeat queries | 140.29 | 37.14 | 3.78× |
| Outbound sync, 3,420 source records, 486 mutations | 23.119 | 1.818 | 12.71× |
| Incoming history, one change | 0.1687 | 0.0401 | 4.21× |
| Incoming history, 100 changes | 24.0515 | 0.1845 | 130.36× |
| Pin ordering, 8 tabs | 0.000434 | 0.000362 | 1.20× |
| Pin ordering, 512 tabs | 0.02443 | 0.01139 | 2.14× |
| Idle tab planning and lookup, 8 tabs | 0.000521 | 0.000467 | 1.12× |
| Idle tab planning and lookup, 512 tabs | 0.26667 | 0.01591 | 16.77× |

With validated slot hints in Swift, idle planning dropped to 0.02517 ms for 512 tabs. The corresponding Rust path took 0.01591 ms, a further 1.58× improvement. At eight tabs the Swift variant with hints took 0.000583 ms. These small absolute differences are sensitive to noise.

The comparison includes algorithm changes. In particular, the old history merge re-sorted the entire collection after each incoming change. The speedups apply to local work only. They do not measure sync round-trip time, browser startup or page load speed.

#### What each test measures

- **Smart History** runs ten queries over the same 3,000 visits, including time and host filters, a quoted phrase, typos, accented text, Japanese and a miss. The old Swift scan and the new path both group matching entries by local day and order them newest first. The first batch includes building the in-memory index. The repeat batch reuses it. Query parsing and UI debounce are outside the timer. Compare the resulting dates and every entry, including IDs and order.
- **Outgoing sync** selects and orders mutations from a synthetic set of 3,000 visits, 300 bookmarks and 120 tabs. Some values are deliberately absent, unchanged, remotely owned, deleted or edited. Check every mutation’s kind, ID, payload, deletion flag and base revision before recording its timing. The new path filters before sorting and orders by binary UUID. Snapshot creation, disk operations, network requests and the sync server are outside the timer.
- **Incoming history** starts with 3,000 visits. One or 100 validated changes are applied in feed order. The new path sorts source offsets once, inserts each change before ties, and trims after every operation. Both paths construct actual Swift results. The test excludes payload validation and the final encrypted save.
- **Tabs** measures stable pin ordering and a Resource Saver pass across 8 and 512 observable tab objects. The latter includes the first identity lookup per eligible candidate. All three paths use the same time and inactivity preference. The extra Swift comparison uses the same validated slot hints as Rust to separate the algorithm change from the language change. Renderer inspection, page loading, sleeping and session writes are outside the timer.

All measurements include Swift-to-Rust data preparation and result conversion where applicable. The tests use median elapsed times, check equivalent output and avoid machine-specific timing assertions. Clock, load and compiler changes can affect absolute values.

## Safety checks

```sh
cargo test --locked --offline --release --manifest-path Rust/atlas-core/Cargo.toml
./script/atlas_swift.sh test
./script/test_encrypted_vault.sh
PYTHONPATH=script/isolated python3 -m unittest script/isolated/test_install.py
python3 script/isolated/verify.py --swiftui-only
```

These exercise cache replacement, byte and Unicode matching, equal timestamps, duplicate visit IDs, capacity eviction, deletion intents, rejected batches, packet boundaries, remote ownership, stale tab slots, failed writes, conflicting session writers, stale retries, corrupted encrypted records, per-window transfer ordering, bookmark index replacement and renderer recovery. The existing encrypted record formats and sync protocol are unchanged.
