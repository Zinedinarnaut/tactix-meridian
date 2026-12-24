# Online Meridian accounts

On Mac, click the avatar in the upper right and select **Sign in or register**. The separate account window uses the profile that opened it. Once signed in, manage your appearance under **Settings → Profile** and sharing under **Settings → Privacy & data**. Signing out leaves local tabs and bookmarks in place.

## Hosting

The [Meridian API gateway](../Cloudflare/meridian-api/README.md) serves `https://api.tactix.engineering` alongside the existing account origin. Both use the same Rust services and data. Installed clients keep their signed settings. The verification page for existing passkeys and the current signed update feed still depend on the original host.

The [standalone Rust service](../Rust/atlas-accounts/README.md) packages the Meridian account modules from the Pi deployment with a dedicated entry point. The private Home API and deployment credentials stay outside this project. Building the crate leaves the running server and its data untouched.

The Raspberry Pi runs the Rust service in `accounts` mode under `atlas-accounts.service`. Tailscale Funnel routes the account HTTPS origin to `127.0.0.1:8791`. The browser account, sync and update routes share this listener. The private Home service and its LAN certificate stay separate. Public registration provides a member account with the `browser:session` scope.

PostgreSQL holds the accounts, password hashes, session records and encrypted sync data. Redis handles quotas and expiring cache and revocation entries. Keep the service configuration, database credentials and encryption keys on the host. Installation of a client or a session-policy update requires no change to account IDs or passwords.

The Apple builds embed the public HTTPS origin before signing. Clients verify the server certificate and hostname, reject redirects and use explicit tokens for Meridian account requests. Changing the origin requires updated clients and a fresh sign-in. A hostname change also affects passkey enrollment.

## Session lifetime

Access tokens last at most ten minutes. Each successful refresh replaces both tokens and renews the session for up to 90 days from that refresh, with a firm limit of 180 days from the original sign-in. A still-valid 30-day session picks up this policy at its next successful renewal. Expired and revoked sessions stay invalid. The private Home policy remains unchanged.

Meridian verifies connectivity with the read-only account endpoint before rotating credentials. Concurrent browser and appearance sync requests share a single refresh. During quit the Mac client waits for submitted rotations. If a response is lost after submission, Meridian can require sign-in again to avoid reusing a one-time credential. Only token hashes are stored on the server. The Mac keeps its session and any pending sign-out in its encrypted vault.

## Passkeys and security keys

On Mac, start passkey sign-in from the account window and manage enrolled keys in Settings → Privacy & data. Sign in with a password to add a passkey or FIDO2 security key, and confirm your current password when adding or removing one. Choose a platform passkey or a security key with a PIN or biometric verification in the browser’s prompt. The password remains available for account recovery and sign-in. If you lose a key, remove it in Privacy & data. A password reset signs out existing sessions and interrupts pending verification requests.

The verification page is served from the configured Meridian HTTPS origin. The authenticator keeps the private key. Meridian receives the verified result using a short-lived, single-use request bound to a verifier held by the app. Passkey public keys are scoped to the account and hostname. Changing the hostname requires enrolling again, so registration and passkey sign-in stay disabled on Quick Tunnels. [WebAuthn relying party identifiers](https://www.w3.org/TR/webauthn-3/#relying-party-identifier)

Check `GET /v1/browser/passkeys/status` for availability. Website passkeys in Chromium use their own authentication flow.

## Operations

Use the [Pi build and test instructions](../script/pi/README.md) for the session-policy patch. Verify health at `GET /health` and an unauthenticated 401 from `GET /v1/browser/auth/me`. Keep the previous service executable available for rollback.

See [Browser sync](BrowserSync.md) for retention, encryption and deletion rules, and [Profiles](Profiles.md) for synced artwork. Meridian account sync excludes website cookies, AI chats, Groq keys, local statistics and device encryption keys. [Assistant settings](Assistant.md) explains the optional direct connection to Groq.
