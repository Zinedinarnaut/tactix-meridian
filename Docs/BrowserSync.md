# Meridian browser sync

When enabled, a signed-in profile syncs bookmarks, history and regular tab links through the [Meridian account service](OnlineAccounts.md) on the Raspberry Pi. Devices can sync while the Mac is off.

## Behaviour

- Bookmarks deduplicate using a stable identifier derived from their normalized HTTP(S) URL. A history visit keeps its own persistent entry UUID, so separate visits to the same site are preserved. Existing visit IDs survive the upgrade.
- Each device publishes its regular saved-tab session with persistent tab IDs. **Tabs from other devices** lists remote links and device names. Opening one creates a local tab; other devices never open or close tabs automatically.
- Private tabs, private history, page contents, form values, website cookies/passwords, AI conversations and device vault keys are not part of this sync protocol. Account pictures and banners use the separate authenticated [profile appearance sync](Profiles.md#account-appearance-sync).
- Foreground changes wait one second for further edits. Meridian also checks every 30 seconds and when returning to the foreground on Mac. Mac Settings → Privacy & data includes the automatic sharing preference. iPhone sync pauses in the background. Changes made offline retry after connectivity and account access return.
- Local history displays up to 3,000 entries. Capacity eviction is not a server deletion. Explicit removals and history clearing create durable deletion intents for the affected visits; these commit atomically with the new local library. The server keeps deletion tombstones so stale clients cannot restore old data.
- A local profile links to its first syncing account. Signing into a different account does not silently upload the previous account's local browsing data; sync pauses with an explanation. Signing out retains local data and the account's encrypted sync queue.

## Consistency

The server assigns account-local monotonic revisions. Mutations include their last observed revision. A stale update receives the current record instead of overwriting it. Deletions use permanent tombstones, and retrying an identical acknowledged mutation does not add revisions or duplicate data.

The client saves the exact pending request before sending it. A lost acknowledgement can therefore be retried safely after restart. It checks the account again before applying a response and preserves edits made while a request was in flight. Source snapshots are taken only from the normal encrypted library/session, never from private web views. Bookmark/history absence alone is not treated as deletion.

Bookmarks, history and deletion intents now share one authenticated atomic local record (`library-sites-v1` on Mac, `phone-sites-v1` on iPhone). Older encrypted records remain preserved as migration material. They are no longer authoritative after the new record exists. Profile images, account tokens and website stores keep their existing identities and paths.

## Encryption and hosting

Native requests use system-validated HTTPS and refuse redirects. Locally, the existing CryptoKit AES-GCM vault and device-specific Keychain key protect the library, queue and account state. Server-side AES-256-GCM encrypts URLs, titles and device names before PostgreSQL storage; authenticated context binds each value to its account, record, revision and device. This is encryption at rest. The account service can decrypt sync payloads. Sync does not provide end-to-end encryption.

Queryable server metadata includes account/device IDs, kind, revision, platform and timestamps. The account identity comes from the validated bearer, never a client-supplied account ID. The limited public database role can access authentication and browser-sync tables but cannot read the private Home/Roblox schemas or household invitations. The separate private Home listener has no sync route.

The original `browser-sync.key` is stored in the private Accounts runtime directory and is never regenerated when existing data is present. PostgreSQL backups now include the `browser_sync` schema and a protected copy of that key. Archive verification checks it against the database fingerprint and restores the database into a disposable target. Previous three-schema archives remain readable.

## Limits and operations

The protocol supports 200 mutations per 256 KiB request, paged response feeds, 32 devices per account, 25,000 records including tombstones and 8 MiB active payloads. The backend rejects credential/private/form fields and never follows stored URLs. The [Rust implementation](../Rust/atlas-accounts/src/browser_sync.rs) and Swift tests use a [shared request and response fixture](../Tests/AtlasTests/Fixtures/browser_sync_contract.json).

Follow the [operator instructions](../Rust/atlas-accounts/README.md) to provision the schema and enable sync. The runtime listener performs no schema creation. Preserve the original sync key and database in protected backups. Changing the public hostname requires updating the signed app origin configuration.
