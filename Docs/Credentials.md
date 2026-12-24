# Configuring Meridian

**For a local build**, copy [`.env.example`](../.env.example) to `.env` and run `. ./.env` in the build shell. The example sets a placeholder update feed. Browsing works without an account, database, AI key or paired gateway. The placeholder cannot deliver updates.

**For a connected build**, set `CTOS_ACCOUNT_SERVICE_URL` to the public HTTPS origin and unset `ATLAS_UPDATE_FEED_URL` to derive the Mac feed from it. For example, replace this reserved hostname with your own.

```sh
export CTOS_ACCOUNT_SERVICE_URL=https://accounts.example.invalid
unset ATLAS_UPDATE_FEED_URL
```

Alternatively, copy [account-service.json.example](Examples/account-service.json.example) to `.private/account-service.json` and edit the URL. This file supplies the shared default for both Apple clients. Use a hostname without a login, path, query or token. Rebuild after changing it.

**For a Mac-only migration**, copy [mac-account-service.json.example](Examples/mac-account-service.json.example) to `.private/mac-account-service.json` and replace the example feed with the existing Mac app’s `SUFeedURL`. This profile selects the [Meridian gateway](../Cloudflare/meridian-api/README.md) for accounts, sync and Dot Cloud. The Mac requires the signed feed and its archive URLs to share a host. Leave the feed on its original host until a replacement is signed. The phone continues to use the shared configuration.

Unset both variables above to use the Mac profile as written. Setting `CTOS_ACCOUNT_SERVICE_URL` skips the Mac profile and derives a feed from that origin. An explicit `ATLAS_UPDATE_FEED_URL` always takes precedence. After moving to a new origin, sign in once with the existing account. Session credentials stay bound to their original host.

## Server setup

Use only the rows for features you run. Copy each template to its deployment location **outside the repository**, replace the example values and restrict access to the service owner. Keep private files at mode `0600`. The files in Git use reserved hostnames, replacement markers and dummy owner IDs.

| Feature | Example | What to supply |
| --- | --- | --- |
| [Meridian API](../Cloudflare/meridian-api/README.md) | [Worker binding](../Cloudflare/meridian-api/README.md#deployment) | `MERIDIAN_ORIGIN` holds the original public HTTPS service address. Cloudflare stores it as a production secret. |
| [Accounts](../Rust/atlas-accounts/README.md#provision-a-new-installation) | [accounts.json](../Rust/atlas-accounts/examples/accounts.json.example) | Public origin, loopback listener and absolute paths to the runtime config and optional sync key. Registration starts disabled. |
| Database access | [runtime.json](../Rust/atlas-accounts/examples/runtime.json.example) · [operator.json](../Rust/atlas-accounts/examples/operator.json.example) | PostgreSQL runtime and migration roles, plus an authenticated Redis user. URL-encode the password components. Use the operator file only during initialisation. |
| Isolated database tests | [test-runtime.json](../Rust/atlas-accounts/examples/test-runtime.json.example) | Disposable test database and Redis database 15. Set `CTOS_TEST_DATA_SERVICES_CONFIG` only for these tests. |
| Google account linking | [google-oauth.json](../Rust/atlas-accounts/examples/google-oauth.json.example) | OAuth client ID and secret. Set `googleOAuthConfigFile` on the account listener to the private copy. |
| [Dot Cloud](../Rust/atlas-dot/README.md) | [atlas-dot.conf](../Rust/atlas-dot/atlas-dot.conf.example) | Account hostname and SHA-256 digests of approved account IDs. The all-zero entry is a placeholder. |
| [Dot on a trusted LAN](../Rust/atlas-dot/lan/README.md) | [atlas-dot-lan.conf](../Rust/atlas-dot/lan/atlas-dot-lan.conf.example) | Private bind address, HTTPS hostname and the server’s Tailscale address. Review the listener restrictions first. |
| [Dot mail](../Rust/atlas-dot/mail/README.md) | [mail.json](../Rust/atlas-dot/mail/mail.json.example) | Dedicated mailbox, owner address, IMAP and SMTP hosts, authentication service ID and mailbox app password. Pass the private values to the provisioner. |
| [MEN status](../Rust/atlas-status/README.md) | [data-services.json](../Rust/atlas-status/data-services.json.example) | Monitoring credentials for local PostgreSQL and Redis. The service unit and override are documented in the status guide. |

## Keys that stay private

- **Sync.** For a new installation generate 32 random bytes, store them as 64 hexadecimal characters in the file named by `syncKeyFile`, and back it up separately. Keep the existing key when upgrading a server. Replacing it makes previously encrypted data unreadable.
- **AI.** Enter a personal provider key in [Assistant settings](Assistant.md#connect-a-cloud-model). Scheduled AI summaries and the [agent worker](../Rust/atlas-dot/agent/README.md) use a separately provisioned server key. See [Dot installation](../Rust/atlas-dot/README.md#first-installation-on-a-raspberry-pi-running-meridian-accounts) for the private input and systemd credential flow.
- **MEN and Relay.** [Pair MEN](MEN.md#pair-a-cloud-gateway) to generate separate client and gateway identities. Keep each private key on its intended endpoint. The [pinned relay](MEN-Oracle.md#pin-the-exit-through-a-lan-relay) forwards packets without a copy of the exit key. The [separate Relay window](AtlasRelay.md#pairing-and-maintenance) uses its own SSH pairing.
- **Apple signing.** The optional `CTOS_SIGNING_IDENTITY` and `ATLAS_IOS_TEAM` select local signing identities. See [Mac signing](BrowserGuide.md#signing-and-verification) and [iPhone setup](../iOS/README.md). The [Sparkle verification key](../Resources/Updates/mac-ed25519.pub) is public. Its private counterpart stays in the publisher’s Keychain.

Before publishing changes, review `git diff --cached --name-status` and inspect the contents of any new configuration files. Keep backups, exported profiles, pairing folders and live credentials out of Git.
