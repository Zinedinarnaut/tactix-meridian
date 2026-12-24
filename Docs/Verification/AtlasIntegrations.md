# Atlas integration review

16 December 2026 · Atlas for macOS 0.44.0

The review below records the 0.44.0 decisions. [Dot integrations in 0.45.0](DotIntegrations45.md) covers the six follow-up additions.

## What shipped

[Brave adblock-rust](https://github.com/brave/adblock-rust) is the one dependency added from this review. The [Atlas adapter](../../Rust/atlas-shields) pins 0.13.7 and runs inside the isolated Chromium service. The service knows the document, resource type, method and full URL. That lets it distinguish an ad script from a regular download on the same host, apply exceptions across both lists and hide matching page elements. The local MEN proxy sees less information, so it rejects only a small set of dedicated ad and measurement hosts. [See the boundary and checks](../MEN.md#ads-and-trackers).

## Verification on Apple silicon

| Check | Result on the 0.44.0 build |
| --- | --- |
| macOS registration | Launch Services listed the installed Atlas bundle for HTTP, HTTPS, HTML and XHTML. The four previous defaults stayed unchanged. The system confirmation to change defaults was left untouched. |
| Chromium rendering | The generated article loaded in regular and private profiles. With filtering off, the test scripts ran. With filtering on, both Metal and software rendering hid the ad and reported three blocked resources including the redirected tracker. The count reset on navigation. |
| Cookie and referrer handling | With filtering active the same-site script received a referrer, the cross-site script received neither that referrer nor the test cookie, and the original cookie survived the attempted cross-site write. Both scripts received the privacy signal. |
| Paired gateway | A disposable Chromium client used the signed MEN helper with the fixture override disabled. It loaded Example Domain, verified HTTPS, hid a dynamically inserted ad element and blocked two synthetic script paths. This tests activation on a live page. It does not measure ad coverage across the web. |
| Installed helper | After restart each of the four listeners returned 403 for CONNECT requests to the dedicated test ad and analytics hosts, and 200 for a normal HTTPS health check with successful TLS verification. |

The [repeatable checks](../MEN.md#ads-and-trackers) use disposable data. The Swift suite passed with optional suites and benchmarks skipped. All 43 Rust tests across the two affected crates and 13 packaging and installer tests passed.

## Where Dot would benefit next

The other eight projects were reviewed against Atlas source and their upstream documentation. The recommendations below are design proposals. No additional services, language runtimes or databases were installed for the review.

| Priority | Project | Fit and first experiment |
| --- | --- | --- |
| 1 | [Microsoft MarkItDown](https://github.com/microsoft/markitdown) | Extend [Dot’s file picker](../../Sources/Atlas/Dot/DotSkillFiles.swift) to Word, PowerPoint and Excel files. Convert only a selected local stream in a restricted helper with network access disabled, plugins off, bounded expansion, a timeout and the existing 32 KiB preview. Compare headings, sheet names and table cells against hand-checked examples. A document must never be able to grant a tool permission. |
| 2 | [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) | Expand [Dot’s MCP client](../../Sources/Atlas/Dot/DotMCPClient.swift) with read-only resources and reusable prompts. Start with a compatibility test against [the transport](../../Sources/Atlas/Dot/DotMCPTransport.swift) for routing through MEN, timeouts, schema checks and one approval per tool call. [Current main](https://github.com/modelcontextprotocol/swift-sdk/blob/main/Package.swift) targets macOS 15. [Release 0.11.0](https://github.com/modelcontextprotocol/swift-sdk/blob/0.11.0/Package.swift) declares macOS 13. Audit protocol support and maintenance before pinning an older release for Atlas’s macOS 14 target. |
| 3 | [Mem0](https://github.com/mem0ai/mem0) | Adapt fact deduplication and correction handling inside [Dot memory learning](../../Sources/Atlas/Dot/DotMemoryLearning.swift). A revised preference should replace the old preference, an unrelated question should retrieve neither and a forgotten fact must stay forgotten. Test those three cases with synthetic conversations. Keep the encrypted profile as the only store. |
| 4 | [Rig](https://github.com/0xPlaygrounds/rig) | A good candidate for moving more of [DotRunner](../../Sources/Atlas/Dot/DotRunner.swift) to Rust. Trial one read-only tool with a mock provider. Measure first-token latency, cancellation, duplicate calls and failure recovery. Keep budgets, user approval, credentials and routing under Atlas control. |
| 5 | [Textual](https://github.com/gonzalezreal/textual) | Try selectable responses and wide tables in a separate UI benchmark. Its [manifest](https://github.com/gonzalezreal/textual/blob/main/Package.swift) requires macOS 15. Keep [PreparedMarkdown](../../Sources/Atlas/Models/PreparedMarkdown.swift) for macOS 14. Compare long streaming replies, narrow sidebars, safe links, copying and inline citations before changing renderers. |
| 6 | [browser-use](https://github.com/browser-use/browser-use) | Study the page observation and action loop for [Dot’s browser skill](../../Sources/Atlas/Dot/DotSkillBrowser.swift). Prototype stable element references, invalidate them on navigation and stop immediately when the user takes control. Keep the existing [remote browser broker](../../Rust/atlas-dot/browser/README.md) in charge of network policy and isolation. A general code execution console would grant far more access than this skill needs. |
| 7 | [GRDB.swift](https://github.com/groue/GRDB.swift) | Useful for SQLite migrations, transactions and observation if the app needs a new persistent local store. Atlas already has Rust indexes and [read-only browser imports](../../Sources/Atlas/Import/InstalledBrowserSQLite.swift). Benchmark an isolated, rebuildable index against current lookup time and memory before introducing another copy of private history. |
| 8 | [pgvector](https://github.com/pgvector/pgvector) | Consider for opt-in search over a large shared corpus if Atlas later needs server-side semantic retrieval. The [account service](../../Rust/atlas-accounts/Cargo.toml) uses Postgres. Start with public synthetic content and compare relevance against keyword search. Define tenant isolation, retention, embedding cost and deletion first. Small personal memories should stay local. |

The ranking reflects new capability for Atlas, compatibility with its deployment target, and the amount of private data or privileged code a change would introduce. If the next milestone is a Rust migration, move the Rig experiment ahead of document conversion.
