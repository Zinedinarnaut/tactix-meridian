# Google sign-in for Meridian accounts

> This historical setup describes the optional server integration. Current Mac and iPhone releases use the [Meridian account flow](OnlineAccounts.md) without a dedicated Google button.

Backend configured 15 November 2026 with a registered Google Web OAuth client after user approval. **A complete Google user authorization is not verified yet.** The signed account service is healthy and reports Google configured over the public HTTPS address. The native component checks that availability; Meridian username/password sign-in continues independently. The active client secret remains in the private server configuration and was never printed or embedded in the native apps. An initial unused client was revoked with user approval after its secret appeared in a Console copy-button label; the replacement was exported without displaying its secret, staged with mode 0600 and removed from Downloads.

## Three separate account features

- **Google websites:** open Google, Gmail, Drive or YouTube in the chosen browser profile and sign in there yourself. Those website cookies belong to that profile. Google may reject an embedded/unsupported browser; this app does not bypass that decision or copy cookies from another browser.
- **Meridian identity:** “Sign in with Google” uses Apple's system authentication session to authenticate to the Meridian account service. “Link Google account” requires an already signed-in Meridian account. It does not sign websites in, import passwords, or enable Chrome Sync.
- **Google Chrome Sync:** private Google Chrome services are not made available simply by embedding Chromium. See [Google's Chromium announcement](https://blog.chromium.org/2021/01/limiting-private-api-availability-in.html).

The native flow uses an ephemeral `ASWebAuthenticationSession` and Google account chooser. It never embeds Google's OAuth screen in WKWebView/CEF. Google documents embedded-user-agent restrictions in its [native-app OAuth guide](https://developers.google.com/identity/protocols/oauth2/native-app); Apple's [authentication-session API](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession) owns the external authentication window.

## Required Google Cloud setup

An operator must register **one OAuth 2.0 Web application** in their own Google Cloud project, configure the consent/branding screen, and obtain its client ID and confidential client secret. This is a real external registration requirement, described in [Google's OIDC setup guide](https://developers.google.com/identity/openid-connect/openid-connect). A client ID cannot be invented, and the native application must never contain the client secret.

1. Choose the actual stable public HTTPS account-service origin. The currently used Cloudflare Quick Tunnel is temporary; a changed hostname requires changing the Google Console redirect and signed app account origin. Google may require verified authorized domains/branding for production. The Console accepted the current temporary-tunnel callback registration. A complete user authorization remains unverified; a permanent production origin and any required Google branding/domain verification remain separate work.
2. Register this exact authorized redirect URI, replacing the example host:

   `https://accounts.example.com/v1/browser/auth/google/callback`

3. Configure the consent screen for the intended audience. When the Google application is in testing, add the intended Google test users. Request only `openid email profile`; no Gmail, Drive, Chrome Sync or offline-access permission is requested.
4. Store this **private, owner-only** server JSON at an absolute path, outside the source repository. Use the real values only on the server:

   ```json
   {"version":1,"clientID":"REGISTERED_ID.apps.googleusercontent.com","clientSecret":"REGISTERED_SECRET"}
   ```

5. Back up PostgreSQL before running the explicit operator migration:

   ```sh
   rbos --config /absolute/private/operator-data-services.json google-auth-init
   ```

   The public runtime never runs DDL. Its existing authentication grants remain; add only:

   ```sql
   GRANT SELECT, INSERT ON auth.google_identities TO your_accounts_runtime_role;
   ```

6. Add `"googleOAuthConfigFile":"/absolute/private/google-oauth.json"` to the accounts-only listener configuration. Preserve its loopback bind, configured public origin and restricted PostgreSQL/Redis credentials. Restart only through the existing operator deployment/backup procedure. Omitting the option leaves Google sign-in unavailable.
7. Both native app bundles register the `atlas-auth` URL scheme. The only accepted callback is `atlas-auth://google` with an exact client state and an opaque one-use ticket. The HTTPS callback above is the URI registered with Google; the custom app scheme is **not** Google's redirect URI.
8. Build/sign the native apps with the real account origin, then perform a deliberate user-driven Google sign-in and link verification. Never paste a client secret, password, authorization code or token into chat/logs.

The implementation follows Google's [confidential web-server OAuth flow](https://developers.google.com/identity/protocols/oauth2/web-server). The client was created in Google Console; production consent/branding requirements and a complete user-driven OAuth exchange remain separate acceptance steps.

## Current developer registration

The user approved Google's API Services User Data Policy and the identity-only OAuth registration. The dedicated Atlas Browser project has one active Web client with the exact current HTTPS account callback. Google lists the consent application as **Testing**, with the user's selected Google account added as its test user. This is not a published Google application for arbitrary users. No Gmail/Drive API permission, Chrome Sync access or Google refresh token is requested.

## Wire contract

Only the isolated public account listener mounts these routes. Private Home/router/owner routes remain absent.

| Route | Request | Response |
| --- | --- | --- |
| `GET /v1/browser/auth/google/status` | No credentials required | `{"configured":false}` or `true`; no client ID/secret returned |
| `POST /v1/browser/auth/google/start` | JSON `{mode:"signIn"\|"link", codeChallenge, clientState}`; link requires Meridian bearer | `{authorizationURL}` at the fixed Google authorization endpoint |
| `GET /v1/browser/auth/google/callback` | Google's HTTPS redirect with state and code/error | Redirect to `atlas-auth://google?state=...&code=...` or `error=canceled`; contains no Google code/token |
| `POST /v1/browser/auth/google/exchange` | JSON `{code,codeVerifier,deviceName}`; link requires the same Meridian principal | Existing `{user,session}` Meridian authentication response |

Native PKCE uses 32 random bytes, S256, and an independent 32-byte client state. Google state/nonce and one-use tickets live in bounded RAM for five minutes; restart/expiry requires a new sign-in. There are at most 128 pending flows. Proof failures do not consume a valid ticket; a valid exchange consumes it before contacting Google. Failed or ambiguous exchanges must be restarted, not automatically replayed. The shared account helper may refresh an expired Meridian bearer before a protected request; it does not persist Google credentials.

The backend uses fixed Google HTTPS endpoints, normal CA verification, bounded bodies/timeouts, no redirects/proxy, and an RS256-only JWT verifier. It validates Google issuer, configured audience, expiry, issued-at, nonce, authorized-party (when present), signature and bounded subject against a cached fixed-origin Google JWKS. Unknown key IDs trigger bounded refresh; failures close sign-in. Google access/refresh tokens and email are discarded. Flow/code material is not logged or stored in PostgreSQL/Redis.

## Account identity and linking

The database key is the verified Google **issuer + subject**. Google specifically advises using the stable subject rather than email as the identifier in its [ID-token guidance](https://developers.google.com/identity/openid-connect/openid-connect#an-id-tokens-payload). Email is never an automatic merge key.

An unlinked Google identity can create a separate `member` account with only `browser:session` when public registration is enabled. It receives a generated username. No existing account is selected by display name or email. To keep an existing Meridian account and synced data, sign into that Meridian account first, then choose **Link Google account**. Linking requires the same authenticated Meridian user at start and exchange, refuses a Google identity owned by another user, and preserves the Meridian user ID, password hash, role, scopes and existing display name. Disabled or browser-ineligible accounts cannot link or sign in.

Native acceptance checks the account generation and expected user before/after unlocking encrypted storage. Wrong-principal, canceled or stale successful responses are queued for revocation instead of overwriting a newer session. If a known signed-out/expired principal is displayed, Google must return that same account; sign out explicitly before switching identities.

Unlink/delete-provider and Google-only account password/recovery UI are not included in this first implementation. A working linked Meridian password remains usable. Do not describe this as a complete account recovery system.

## Validation scope

Synthetic native tests cover the RFC PKCE vector, fresh proof generation, exact callback route/state/duplicate-field rejection, Google authorization-host allowlisting, verifier exclusion from URLs, bearer exclusion from bodies, and honest unconfigured handling. Backend tests cover real synthetic RSA signatures, audience/issuer/expiry/nonce/subject/algorithm rejection, ticket/state replay, expiry/capacity, link-principal binding and disabled routes. The synthetic RSA fixture is deliberately public test material, never a production signing key.

An opt-in test uses **only** `CTOS_TEST_DATA_SERVICES_CONFIG` whose PostgreSQL database starts `ctos_test_` and Redis database is 15. It checks existing user/hash preservation, two different Google subjects staying separate, browser-only new accounts, conflicting links, and disabled registration. It does not call Google. Executed on 15 November 2026: isolated native Mac build passed; 6 Google native tests passed; 8 Google backend unit tests passed; the guarded disposable PostgreSQL/Redis identity fixture passed. The final full Rust regression suite passed 106 tests (six opt-in database/runtime tests are ignored by default; the Google database fixture was also run explicitly). The release binary built successfully. Synthetic tests used no real Google credentials or user authorization. Source/tests and a configured endpoint are not complete Google authentication acceptance.


## Live backend preparation and deployment

The Google identity table and index were initialized explicitly through the operator command after a restore-verified database backup. The runtime role has SELECT/INSERT on that table, with UPDATE, DELETE and schema CREATE verified absent. Existing account IDs, display names, roles, scopes and password hashes were unchanged.

The first restart caught an acronym mismatch between the documented `googleOAuthConfigFile` setting and automatic serde naming. The accounts service was restored with Google temporarily disabled, then the parser received an explicit rename and regression test. The corrected signed release was deployed without reinitializing sync. Unsigned release SHA-256: `deae8ba2470b5876d0e28dc6640cbcabd8e5b423812ae6eac78584e19202f9fb`.

Loopback and public HTTPS checks both passed for service health and `configured:true`. Home, Router, MM2, Roblox and Watch paths returned 404 on both surfaces. The private Home process and Cloudflare tunnel process retained their PIDs. Existing sync record ciphertext, the original sync key and its database identity remained unchanged. During the final deployment snapshot, counts before/after matched: 1 user, 4 session rows, 19 refresh-token rows, 1 sync account, 2 devices, 95 sync records and 0 Google identities. These are point-in-time backend checks, not proof of a completed Google login or user acceptance.


A later preflight found that Rust form-encodes scope spaces as raw `+`, while Foundation's `URLComponents.queryItems` only percent-decodes them. The new native wire fixture reproduced the rejection before the fix. Validation now normalizes raw `+` to `%20` on a copy of `percentEncodedQuery` before decoding; encoded literal `%2B` remains a literal plus and is rejected as a scope separator. The original authorization URL is returned unchanged. All six focused native tests passed, including this regression and literal-plus rejection. A standalone build of the actual `GoogleAuthClient` then accepted a synthetic sign-in start from the live public HTTPS service, preserving the original Rust URL and keeping the verifier out of it. These probes used no user bearer or browser authorization and did not print URLs, state or tokens; they still do not establish a complete Google login.
