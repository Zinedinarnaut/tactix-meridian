# Meridian client core

Meridian links one static Rust library into the Mac client. It exports the existing [search functions](../atlas-search) and [C interfaces for Dot and the browser](include). The client loads no extra process and sends no chat data to the Pi for a local save.

## What runs where

| Operation | Rust core | Mac client |
| --- | --- | --- |
| Task dispatch | Select the next eligible task, check provider and credential match flags, decide whether to pause or advance | Check the actual key, calculate calendar dates across DST, save the claim before dispatch, call the provider |
| Saved notes | Rank distinct matching words and break ties by recency | Filter by credential, scope and sensitivity, normalize Unicode, enforce the prompt budget |
| Request planning | Select chat, voice, research, calculator, skill, excerpt or scheduled handling, determine effort and prompt limits | Check permissions, credential ownership, sensitive input and provider availability, then dispatch |
| Cloud text requests | Validate and encode a streaming completion with Rig | Select permitted context and reviewed tool results, limit excerpts and history, authorize and route each request through the existing session |
| Cloud replies | Parse streaming JSON, enforce a single visible answer and a 65,536-byte reply limit, validate termination, account for cached tokens | Manage network access, cancellation, final authorization and throttled UI updates |
| Chat archive | Verify the previous encrypted bytes, write and check a private temporary file, atomically replace the record | Choose eligible turns, serialize on a per-vault worker, authenticate with CryptoKit and verify the final read |
| Sidebar and address suggestions | Produce candidate rows | Confirm results using Foundation collation |
| Smart History | Index byte pairs and triples in memory, verify exact matches and bounded typos | Parse the query, handle Unicode, domains and local calendar rules, group results |
| Outbound sync | Select and order changes, explicit deletions and observed local tab closures | Compare payloads, apply the packet limit, persist pending requests, validate replies and resolve conflicts |
| Inbound sync | Merge history by visit ID and timestamp, preserving stable ties and the 3,000-visit limit after each change | Validate every payload, apply bookmark changes, commit the library and deletion intents together |
| Tab management | Partition pins stably and find time-eligible tabs in strip order | Own tab objects and renderers, check identity and activity before sleeping a tab, restore sessions |
| Bookmarks | Index URL hashes and search text for each snapshot | Verify exact URLs, resolve hash collisions and apply Foundation matching to candidates |
| Downloads | Map Chromium transfer IDs to rows and track active transfers in order | Hold paths and file metadata, route controls and handle disconnects |
| Session saves | Encode the existing JSON schema, compare the prior envelope and atomically commit changed ciphertext | Combine regular windows, exclude internal and private tabs, encrypt, verify and restore |

Request planning takes flags and counts. Rust borrows normalized words, timing metadata, encrypted records and individual response lines for the duration of each call. The decoder retains the visible answer, completion state and latest valid usage count until the request finishes. A noncopyable Swift owner frees the decoder on success, cancellation and error. The Keychain, keys, browser session, Chromium cookies, UI and provider clients stay with their existing owners. The Pi service is a separate crate. The iPhone app uses its own client.

## Cloud request encoding

The Mac build uses [Rig 0.47.2](https://github.com/0xPlaygrounds/rig/tree/681638ff4d5d9dc84b115568947da9396a055a5c)
for chat, voice transcripts, skills, searches and Swarm requests to the cloud
model. The [bridge](include/atlas_dot_rig.h) borrows only the approved system
text, prompt, optional previous pair, effort and token cap. Rig builds a
typed completion and encodes it with the provider's streaming wire. Rust
returns only the JSON body. Swift keeps the API key, URL, headers, MEN route,
tool approvals, cancellation and model fallback. The image and on-device
paths keep their existing encoders.

Rig's optional network transports are disabled. Request tracing is compiled
out. No agent loop or tool handles are created. The tests compare the encoded
fields with the reference Swift payload and exercise invalid buffers and
limits. Rig requires Rust 1.97.1 or newer. After a lockfile change, run
`python3 -B Rust/atlas-core/notices.py` from the repository root to regenerate
[the dependency licenses](LICENSE.rig) from the fetched sources.

## History, sync and tabs

Smart History keeps its index in the search view’s worker, outside the UI thread. It builds lazily for text queries over at least 64 visits. The worker checks the entire snapshot for changes before reuse, including replacements with the same number of rows. The index is discarded when the view closes. The existing encrypted library remains the only persistent record.

For a typical 3,000-visit snapshot, the bitmap table uses about 1.47 MiB. The index stores up to 8 MiB of printable folded text. Unindexed rows, Unicode outside the fast path and unsupported queries use the original Swift matching rules. The host supplies the same site matching, local time zone and daylight-saving rules for both paths.

Sync and tab helpers operate on temporary metadata. Rust cannot issue network requests, edit a vault, or close a tab through these interfaces. The sync planner preserves the three wire phases, and a failed plan falls back to the Swift implementation. A missing local history entry alone never generates a deletion. The tab manager validates the entire pin permutation before applying it. If a tab moves during an activity check, Meridian rechecks its UUID and object identity. The browser retains its form, media, download, visibility, split-pane and agent safeguards.

## Saving browser sessions

The Mac client loads the existing encrypted record and keeps its authenticated bytes for comparison. The encoder borrows ordered tab IDs, URL and title bytes, pin flags and an optional selection. The existing Swift decoder handles restoration, including any duplicate-ID repair. Unexpectedly large sessions use the original encoder without truncation.

The save is synchronous. A repeated snapshot verifies the on-disk bytes before skipping the write. For a change, Rust checks the sealed temporary file and the previous envelope before replacement. Swift reads back and authenticates the new file before publishing it to sync. The two commit entry points use fixed filenames. A process mutex keeps a background Dot save and a simultaneous browser save from competing for the same directory lock. A stale or corrupt record stops the save. A failed final save gives the user a chance to cancel quitting.

## Saving chat

Opening an existing profile authenticates its current archive and keeps the exact ciphertext as the baseline. Opening alone never converts a file. The next completed turn queues a snapshot of the same Codable array used by 0.31. There is one running write and at most one newer pending snapshot per vault. Later snapshots include the previous turns, subject to the same 80-turn history limit. Force quitting before a queued write finishes can lose the newest change.

Before committing, Rust checks the existing file against that baseline under an advisory directory lock. An empty baseline requires an absent archive. A failed check stops writes and keeps an unsaved warning visible. Retry uses the same baseline. If another writer changed the archive, copy the unsaved text before closing. The lock serializes cooperating writers only.

Disabling or clearing history discards pending work and waits for an in-flight write before removing the authenticated file. Profile shutdown drains writes. Browser quit stops new Dot work before draining every cached profile. If an archive failed, Meridian offers to cancel quitting. Older Meridian builds can read successful writes with the original key and profile scope.

## Build and verify

Use the repository wrapper from the root. It links one digest-specific archive for the app and Swift tests. Plain SwiftPM builds omit the Rust flags and use the original Swift storage path and reference policies.

```sh
cargo fetch --locked --manifest-path Rust/atlas-core/Cargo.toml
cargo test --locked --offline --manifest-path Rust/atlas-core/Cargo.toml
cargo test --locked --offline --manifest-path Rust/atlas-search/Cargo.toml
./script/atlas_swift.sh test --filter Dot
ATLAS_DOT_ARCHIVE_BENCHMARK=1 ./script/atlas_swift.sh test --filter compareSavePaths
./script/test_encrypted_vault.sh
./script/benchmark/dot_stream.sh
./script/benchmark/browser_core.sh
```

The archive benchmark compares 30 writes per path of the same synthetic 80-turn archive. It measures the previous synchronous vault write, time to enqueue and time through verified completion. It excludes generation, UI rendering and network time. The benchmark waits for every write, so pending snapshots cannot coalesce during this comparison.

The stream benchmark compiles both decoders with optimizations and compares 41 runs per path in alternating order. Each run processes 2,048 synthetic multilingual text chunks, a terminal event, usage and a completion marker. Every run must match the reference output bytes and token count. Median times exclude network access, model generation and display rendering.

The [browser core benchmarks](../../Docs/Verification/BrowserCore.md) use identical synthetic inputs and include the Swift bridge. Run the release tests separately from other performance workloads.

## Next migrations

Keep the C interface small and test each new Rust implementation against the current reader before switching another store. Candidates include Dot research orchestration, snapshot construction and inbound conflict handling. Keep platform-specific permissions and encryption keys with the native clients. Session restoration needs independent cold-start, rollback and interrupted-quit tests before any change to the tab store.
