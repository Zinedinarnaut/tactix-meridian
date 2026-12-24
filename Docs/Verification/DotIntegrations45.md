# Dot integrations for macOS

Atlas 0.45.0 · 16 December 2026

## What changed

| Component | Where it runs | Boundaries |
| --- | --- | --- |
| [MarkItDown 0.1.10](https://github.com/microsoft/markitdown) | Dot’s file picker converts Word, Excel and PowerPoint documents on this Mac. | One selected DOCX, XLSX or PPTX up to 10 MiB. The converter receives bytes over a pipe, runs with network access denied and returns a reviewable 32 KiB excerpt. Atlas keeps its existing PDF and text readers. |
| [MCP Swift SDK 0.12.1](https://github.com/modelcontextprotocol/swift-sdk) | Dot decodes tools and their results and encodes reviewed arguments with typed SDK messages. | Atlas owns HTTP and SSE, the MEN agent route, server identity, time limits and one-time approval. Resource links do not trigger downloads. Dot never retries a tool call automatically. |
| [Rig 0.47.2](https://github.com/0xPlaygrounds/rig) | The Rust core assembles approved cloud text requests, including a bounded turn of history. | Atlas retains model credentials, networking, streaming, cancellation and tool permissions. Image requests use the existing Swift encoder. |
| [Textual 0.5.0](https://github.com/gonzalezreal/textual) | A signed SwiftUI library renders eligible completed Dot replies on macOS 15 or later. | The Atlas renderer handles citations, research replies, links, attachments, fenced code and very large messages. It also covers all replies on macOS 14. |
| [Mem0 2.2.1](https://github.com/mem0ai/mem0) | A local helper combines the relevance of matching words and similar meanings. | Only vector storage and scoring use Mem0. Atlas controls saving, editing, forgetting and which profile and provider can use each note. |
| [pgvector 0.8.7](https://github.com/pgvector/pgvector) | A private PostgreSQL 17.12 worker on this Mac compares 512-dimensional sentence vectors. | A temporary table is repopulated from the current eligible notes for each question. The worker has no TCP listener and leaves existing PostgreSQL installations alone. |

## Setup

The [regular build](../../README.md#build-and-run) includes Rig, the MCP Swift SDK, the Textual library and a copy of the memory worker script. A development build outside its app bundle will use the original renderer and lexical memory matching. The Office and vector runtimes install separately for each Mac user. With Xcode command-line tools and uv on the path, run these once from the repository root.

```sh
script/markitdown/install.sh
script/memory/install.sh
```

The [Office reader](../../script/markitdown/README.md) and [memory runtime](../../script/memory/README.md) use separate environments with pinned packages. The installers require internet access. Neither requires an API key. Restart Atlas after setup. In a Dot skill choose **Read text, code, PDF or Office files…** and check the excerpt before sending. Manage connections under **Settings → Dot tools → MCP servers**.

## Memory and privacy

On eligible direct chats, Atlas selects notes for the current encrypted profile, provider and credential. Apple Natural Language creates English sentence vectors locally. The worker receives only numeric vectors and word overlap scores. Treat vectors as sensitive. The worker uses a private Unix socket, random row IDs and a temporary directory. The table is cleared after each ranking and the worker shuts down on input closure, after three idle minutes or after thirty minutes of use. An abrupt system failure can leave temporary files. The worker does not maintain a second permanent memory database or use the Mem0 cloud.

Atlas validates the returned positions against the supplied notes. A changed memory revision invalidates the pending turn. Only relevant notes can be included in the prompt, so using a cloud model can still share selected note text with that model. Page, tool and scheduled requests do not receive this personal memory prefix. No separate upload of the full memory collection is needed.

The chat waits up to 180 ms for ranking. During startup or if the optional runtime or language model is missing, Atlas uses Rust keyword matching with explicit name, city and colour recall. Unrelated recent notes no longer fill empty result slots. Similarity matching is approximate and may miss a relevant note or include an unrelated one.

## Repeatable checks

```sh
cargo test --manifest-path Rust/atlas-core/Cargo.toml --locked --offline --release
ATLAS_TEST_RECALL=1 ./script/atlas_swift.sh test -c release -j 4
python3 script/isolated/verify.py --swiftui-only
python3 -m unittest discover -s script/isolated -p test_install.py
```

The Office tests generate local samples. The recall test exercises real local embeddings, Mem0 and pgvector with synthetic notes. Transport tests use controlled responses and synthetic credentials. The signed disposable GUI fixture checks the Textual renderer in a narrow attached view, the browser and its menus without opening the daily profile.

## Checks on this Apple silicon Mac

- The release Swift suite reported 671 tests in 113 suites with no failures. This run enabled the local memory and Office suites. Optional screenshot and benchmark cases remained skipped.
- All 37 Rust core tests passed. Cargo formatting and Clippy passed. The installer, signing and update suites passed 18 tests.
- The disposable SwiftUI browser passed 77 checks including Textual layout at 290 points, command palette selection, tab recovery and a separate Chromium process. The fixture reused MCP objects built by the release suite to avoid simultaneous SwiftPM builds replacing the linker inputs.
- A synthetic music statement matched the saved jazz guitar note without shared keywords. An unrelated operating system question matched nothing. Edit, removal, bad result and stalled helper checks also passed. A warm two-note lookup took about 10 to 22 ms in sample runs. Fifty notes took 132 to 284 ms including embeddings while building, measured with an extended test deadline. The normal 180 ms cutoff can select the Rust fallback under load.
- The Office tests covered all three file types, review limits, cancellation and local sandbox rules. The MCP and Rig fixtures used synthetic responses or request comparisons. No live model call or third-party tool was necessary for these checks.
- A separate isolated Chromium run passed 275 checks across Metal, software rendering, regular and private profiles. The test observes the asynchronous rejection of a command issued during navigation separately from its check that the new document is untouched. Ad and tracker checks used disposable profiles with the filter both enabled and disabled.
