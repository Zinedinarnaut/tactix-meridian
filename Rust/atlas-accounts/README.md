# Meridian accounts

This crate runs the Rust HTTP service used by the Meridian browser clients. It serves accounts, browser sync, profile artwork, passkeys, optional Google sign-in and staged app updates. It has no device control or relay endpoints.

## Build and test

Run these commands from this directory with Rust 1.89 or later, Cargo, a C toolchain and CMake installed.

```sh
cargo build --locked --release
cargo test --locked
```

The default tests use temporary files, in-memory HTTP requests and a disposable RSA key generated in memory. The sync contract test uses the [same JSON fixture as the Swift client](../../Tests/AtlasTests/Fixtures/browser_sync_contract.json). Two additional tests for WebAuthn and Google account linking are ignored by default. They write records and require an isolated PostgreSQL database named `ctos_test_*` and Redis database 15. Set `CTOS_TEST_DATA_SERVICES_CONFIG` to the absolute path of a private copy of [test-runtime.json.example](examples/test-runtime.json.example) configured for these disposable services. Keep them away from live data.

## How a request works

* [The listener](src/public_accounts.rs) binds to loopback. It checks the host, method, route, origin and credentials before dispatch. Configure a local TLS reverse proxy to preserve the public Host header and HTTPS origin. Keep the databases private. Avoid logging authorization headers, bodies and OAuth callback parameters.
* [Authentication](src/auth.rs) verifies Argon2id password hashes. PostgreSQL stores accounts and token hashes. Redis holds expiring session, revocation and rate-limit data. Access tokens last ten minutes. Refresh tokens rotate on use with a 90-day sliding window and a 180-day upper limit.
* [Browser sync](src/browser_sync.rs) exchanges revisions, deletions and conflicts for bookmarks, history and tabs. [Profile media](src/profile_media.rs) uses separate revisions and mutation receipts. The server encrypts record payloads, device names and media at rest using AES-256-GCM. The server has the key and can decrypt the data. Record identifiers, revisions and timestamps remain readable.
* [Passkeys](src/passkeys.rs) use WebAuthn at the account origin. This covers Meridian sign-in. Passkeys for other websites are handled by the browser engine.
* [Update delivery](src/browser_updates.rs) serves already staged feeds and archives. Release signing happens separately. Keep signing keys out of the service and its update directory.

Some API fields, token prefixes, Redis keys and encryption context strings still use the original `ctos` identifier for compatibility.

## Provision a new installation

Use a Unix service account, a dedicated PostgreSQL database, a migration role that owns the schemas, a separate runtime role and an authenticated Redis ACL user. Create configuration files outside the checkout. Keep their directories private and use mode `0600` for files. Use absolute paths and regular files. The names, hosts and values below are examples.

### 1. Configure the data services

Copy [runtime.json.example](examples/runtime.json.example) to `/etc/atlas/runtime.json` and [operator.json.example](examples/operator.json.example) to `/etc/atlas/operator.json`. Edit only the private copies. Replace each `REPLACE_*` value with a URL-encoded password and use the same database name in both. The service connects to loopback PostgreSQL and Redis.

Restrict the operator file to the PostgreSQL migration operator. The initializer validates both URLs and connects only to PostgreSQL, so leave `UNUSED_BY_INIT` in place. For Redis, allow the runtime user to access `ctos:auth:*` and to run `PING`, `GET`, `SETEX`, `EXISTS`, `DEL`, `EVAL`, `INCR` and `EXPIRE`. The client may also need connection setup commands for its Redis version and selected database.

### 2. Initialize the schema

For a **new** sync deployment, generate a 32-byte random key as 64 hexadecimal characters in an owner-only file. Back it up separately from PostgreSQL. On an existing deployment use the **original key**. The initializer compares a stored fingerprint before committing the sync schema. A different key cannot decrypt existing data.

```sh
./target/release/atlas-accounts --config /etc/atlas/operator.json init --sync-key /etc/atlas/sync.key
```

The first transaction creates the account, passkey and Google identity tables. The optional second transaction provisions sync and profile media. Omit `--sync-key` for an account-only installation. Review the [auth](src/auth_schema.sql), [passkey](src/passkey_schema.sql), [Google](src/google_oidc_schema.sql), [sync](src/browser_sync_schema.sql) and [media](src/profile_media_schema.sql) migrations before applying them to an existing database.

Grant the runtime role access to the installed tables as their owner. This example includes optional features. Omit the corresponding grants for disabled features. The Google linking flow uses a row lock on the user and needs update permission on at least one column. The listener never needs a password-update grant or schema ownership.

```sql
GRANT USAGE ON SCHEMA auth TO atlas_runtime;
GRANT SELECT, INSERT ON auth.users TO atlas_runtime;
GRANT SELECT, INSERT, UPDATE ON auth.sessions, auth.refresh_tokens TO atlas_runtime;
-- Optional passkeys
GRANT SELECT, INSERT, UPDATE ON auth.passkeys TO atlas_runtime;
-- Optional Google account linking
GRANT SELECT, INSERT ON auth.google_identities TO atlas_runtime;
GRANT UPDATE (display_name) ON auth.users TO atlas_runtime;
-- Optional browser sync and profile media
GRANT USAGE ON SCHEMA browser_sync TO atlas_runtime;
GRANT SELECT ON browser_sync.metadata TO atlas_runtime;
GRANT SELECT, INSERT, UPDATE ON browser_sync.accounts, browser_sync.devices,
  browser_sync.records, browser_sync.profile_media TO atlas_runtime;
GRANT SELECT, INSERT ON browser_sync.profile_media_receipts TO atlas_runtime;
```

### 3. Start the listener

Copy [accounts.json.example](examples/accounts.json.example) to `/etc/atlas/accounts.json`. Replace the example origin with a stable public HTTPS origin you control. Omit `syncKeyFile` if you skipped sync setup. Start with registration disabled. For a fresh database, deliberately enable `allowRegistration` while onboarding users and restart the process after changes.

```sh
./target/release/atlas-accounts --config /etc/atlas/accounts.json accounts
```

The listener checks the required databases and schemas before binding. From the host, check liveness with `curl --fail http://127.0.0.1:8791/health`. A successful health response verifies the listener only. Use a disposable deployment for end-to-end sign-in and sync checks.

### Optional listener settings

| Field | Operator-provided content |
| --- | --- |
| `googleOAuthConfigFile` | Set to the absolute path of a private copy of [google-oauth.json.example](examples/google-oauth.json.example). Replace the entire `clientID` and `clientSecret` values and register `/v1/browser/auth/google/callback` under the public origin. |
| `decorationAssetsDirectory` | [Decoration catalog](src/avatar_decorations.rs) with `catalog.json` version 1, entries containing `id`, `byteCount` and `sha256`, and matching `<id>.png` files. Requires sync. |
| `updatesDirectory` | Operator-owned release tree with `macos/appcast.xml` and `Atlas-*.zip` files under `artifacts/` or `macos/`. Use the same owner on all files and disallow group or world writes. |

WebAuthn and Google authorization flows keep pending requests in process memory. Route a flow to the same listener until it completes. A restart requires starting an unfinished flow again.
