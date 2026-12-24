# Meridian API

[Account health](https://api.tactix.engineering/health) · [Dot health](https://api.tactix.engineering/v1/browser/dot/health) · [Account service](../../Docs/OnlineAccounts.md)

The production Worker gives Meridian a stable HTTPS address alongside the original service. Both addresses reach the same Rust processes. No database migration, second identity store or new inbound port is required.

```text
Native Meridian client
  │ HTTPS or WebSocket over TLS
  ▼
api.tactix.engineering   Cloudflare Worker
  │ HTTPS to one configured public upstream
  ▼
Existing Funnel
  ├── /v1/browser/dot/*  → atlas-dot       → scheduled jobs, agents and live sockets
  └── other allowed URLs → atlas-accounts  → PostgreSQL, Redis and published Mac updates
```

Cloudflare terminates TLS and can process the request body and bearer token. The second connection uses HTTPS. The Worker does not store accounts, cookies or chat history. Worker logs, traces, development URLs and preview URLs are off. Responses use `private, no-store, no-transform`. The original public endpoint remains reachable independently. If the upstream is down the gateway cannot serve account traffic.

## Contract

* [worker.js](worker.js) allows specific method and path pairs for account sessions, profile images, sync, credentials, Dot and releases. The Rust services still check credentials, permissions, quotas and body limits. Registration follows the server setting.
* Web pages cannot call the native API with an `Origin` header. The Worker drops client cookies and forwarding headers, refuses upstream redirects and never retries token rotation. Requests to the private Home API, MEN, databases and administrative paths have no route.
* Dot uses the existing authenticated HTTPS and WebSocket paths. The stream preserves `X-Atlas-Frames`. The gateway does not proxy arbitrary web browsing or change any MEN lane.
* Google sign-in is currently unconfigured. Only the status endpoint is routed. Add start, exchange and callback handling together if an OAuth deployment is approved later.

## Client compatibility

The [Mac build profile](../../Docs/Credentials.md) selects this gateway for account requests, sync and Dot Cloud independently of iOS. Rebuild and sign the Mac app after switching origins. Sign in again with the existing account on the new origin. Keep the original signed update feed until the archive URLs and feed move together.

**Passkeys.** The native client opens the verification page in a browser. Only `GET /v1/browser/passkeys/verify` without credentials redirects to that same page on the original HTTPS host. The browser carries the flow ID in the URL fragment, which stays out of the HTTP request. WebAuthn challenges and responses stay at the original relying party. Keep that hostname available until credentials have been enrolled for a new relying party.

**Updates.** The Worker streams the original signed XML and ZIP byte ranges without changing them. The signed XML still references the existing archive host. A build that uses the new account hostname must keep `ATLAS_UPDATE_FEED_URL` set to the original feed until a matching feed has been signed and staged for the new host. See [Mac releases](../../Docs/Mac-Updates.md). Never rewrite a signed enclosure URL at the edge.

## Checks

Run these commands in this directory with Node.js 24 or 26 and npm.

```sh
npm ci
npm run check
npm run smoke
```

`check` runs a local Workers runtime with a simulated origin, including binary WebSocket echo tests, then builds without uploading. `smoke` makes anonymous HTTPS and WebSocket checks against production. It verifies the feed signature with the repository's public release key and reads four bytes of the archive. It sends no saved credentials and creates no accounts.

To exercise a local Worker against the real services, set `MERIDIAN_ORIGIN` to the existing public Funnel URL and run `npm run smoke -- --local`. Running the production smoke check with the same variable also compares the two signed feeds byte for byte and checks the verification destination.

For a fully isolated account test, run `npm run integration` as a regular user with Python 3, Rust, PostgreSQL (`initdb`, `postgres`, `createdb`) and `redis-server` on the path. This uses fresh, password-protected loopback instances, runs the two database-dependent Rust tests, and sends a fictional registration, bookmark sync, refresh, logout and login through the local Worker. It removes its temporary data on exit.

## Deployment

The [configuration](cloudflare.config.ts) targets only the production custom domain `api.tactix.engineering`. Keep the origin in an encrypted production binding called `MERIDIAN_ORIGIN`. Use a lowercase, two-label Funnel host with HTTPS, without a port, path, trailing slash, user information or query. Only the existing public browser service belongs here. Never supply a LAN address, secret token or the Worker URL.

Example contents of a private JSON file **outside the checkout**, mode `0600`, with a placeholder that must be replaced before deployment.

```json
{ "MERIDIAN_ORIGIN": "https://browser.example-tailnet.ts.net" }
```

For the Cloudflare dashboard, select **Workers & Pages → tactix-meridian-api**. Configure the production secret in Settings and deploy [worker.js](worker.js) with **Edit code**. Verify that development and preview URLs are disabled and the custom domain is production only. Keep the compatibility date aligned with the configuration file.

For a CLI deployment, sign in separately with [Cloudflare's CLI](https://developers.cloudflare.com/cf/agents/). Confirm the target account and [custom domain](https://developers.cloudflare.com/workers/configuration/routing/custom-domains/) before publishing.

```sh
npx cf auth login
npm run check
npx cf deploy --secrets-file "$HOME/.config/meridian/worker.json"
npm run smoke
```

## Rollback

Under **Deployments**, roll back to the last tested API revision and repeat the smoke checks. The initial dashboard template is unsuitable for rollback. If no working API revision exists, detach only the API custom domain and leave the original HTTPS service running. This leaves current installed builds, server data and the other DNS records unchanged.
