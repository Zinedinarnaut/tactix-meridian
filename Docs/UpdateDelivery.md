# Meridian release delivery

Meridian uses separate native delivery paths. Mac uses Sparkle with signed Ed25519 feeds and packages. iPhone uses Apple's TestFlight/App Store channel. None of these feeds carries account tokens, browser profiles or signing keys.

The account service exposes only public release files beneath `/v1/browser/updates/`. Its existing authentication, sync, profile artwork and private Home boundaries stay separate. Files are streamed with bounded concurrency and single-range support. Metadata is revalidated rather than cached indefinitely; immutable archives may be cached without transformation. The listener checks its configured host and rejects browser Origin requests. Release publishers sign before files reach this directory.

## Security maintenance, 16 November 2026

The account service now resolves `ctutils 0.4.4` for [RUSTSEC-2026-0385](https://rustsec.org/advisories/RUSTSEC-2026-0385.html), and `rusqlite 0.41.0` / `libsqlite3-sys 0.39.1` (SQLite 3.54.1) for [RUSTSEC-2026-0459](https://rustsec.org/advisories/RUSTSEC-2026-0459.html). The latter required narrow SQLite value/column API adaptations and a declared Rust minimum of 1.89. The fresh advisory check reported no known vulnerabilities or warnings in this locked Rust dependency set; that is not a claim about every installed application or future advisories. The account listener was replaced separately from private Home services.

CEF acquisition now pins SHA-256, validates bounded archive contents, stages downloads/extraction separately and preserves the last verified runtime on failure. Its wrapper/helper cache follows the engine version. The pinned engine itself was already the current stable release.

## Account server

Set `updatesDirectory` in the [account listener configuration](../Rust/atlas-accounts/README.md#optional-listener-settings) to an absolute path containing only the public release tree. Restrict writes to the publisher. Keep backend configuration, private keys, database backups and profiles outside that directory.

## Changing the release host

Installed clients keep the HTTPS origin embedded at build time. Publish a bridge release using the old feed while it is still available. Build it with the new origin and the same update verification key. Keep the old feed available while users switch. After the old feed goes offline, clients still using it need a manual installation. Release the iPhone build through Apple separately.

See [Mac updates](Mac-Updates.md) and [iPhone updates](iPhone-Updates.md) for packaging and distribution.
