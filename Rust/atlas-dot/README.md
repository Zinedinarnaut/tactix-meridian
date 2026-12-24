# Dot on Raspberry Pi

This Rust service runs scheduled reminders and read-only public lookups when Meridian is closed. Results wait in the account until a Meridian client requests them. The optional [hosted Chromium service](browser/README.md) streams interactive Chromium desktops over the same authenticated connection path.

- [Agent tasks](agent/README.md) run NVIDIA NOCA's planner, executor and assessor with a fresh, offline terminal per approved task. The deployment is optional.
- The separate [mail worker](mail/README.md) requires a dedicated mailbox. Its timer stays disabled until explicitly provisioned and enabled.
- A reminder produces its exact message at the scheduled time.
- GitHub checks the latest five commits for an explicit `owner/repository`. Other keywords search repositories.
- Wikipedia looks up English articles and supplies excerpts.
- Each research run returns up to five public sources. An optional Groq summary can replace the plain digest when both the server operator and the user have enabled it. Only the public result text goes to Groq. The user's private task title, account, local notes, browser and chat are excluded.
- Scheduled jobs cannot submit forms, edit a repository or send messages. Interactive Chromium runs web scripts and accepts manual input after takeover.

## First installation on a Raspberry Pi running Meridian accounts

After building and testing the release binary, run `./install-pi.sh USERNAME FUNNEL_HOSTNAME` as the deployment user. This helper targets the existing local `atlas_accounts` PostgreSQL database, checks that the named account is active with browser scope, and creates a dedicated owner-only configuration. It stops if it finds an existing installation. Verify the root Funnel route still targets the account service before adding `sudo tailscale funnel --bg --set-path=/v1/browser/dot http://127.0.0.1:8793`. Check both health endpoints and require HTTP 401 from both unauthenticated private endpoints.

On hosts with systemd encrypted credentials, `enable-groq.py` accepts one dedicated Groq key on a private pipe as root. It verifies model availability, encrypts the credential with the host key, installs a systemd override and restarts only Dot. It refuses an existing credential. Keep the model key out of the command line and logs. No model key is required to run reminders and source checks.

The service uses a private runtime directory under `/run` for the readable credential. The host key and the encrypted credential live on the Pi. Anyone who controls the host or has a copy of both files can recover the key. Protect disk images and backups accordingly. If a source lookup succeeds but Groq is unavailable, Meridian still shows the public results and links.

## Build and install

Run in this directory on the Pi. Use a current Rust toolchain, `/usr/bin/curl` and the operating system's CA certificates. The account service must be available at `127.0.0.1:8791`. Never package the state directory or a key with the executable.

```sh
cargo test --locked
cargo build --locked --release -j 2
sudo install -m 0755 target/release/atlas-dot /usr/local/bin/atlas-dot
sudo install -m 0644 atlas-dot.service /etc/systemd/system/atlas-dot.service
sudoedit /etc/atlas-dot.conf
```

For manual setup, use [atlas-dot.conf.example](atlas-dot.conf.example) as the template for `/etc/atlas-dot.conf`. Keep the file owned by root with mode `0600`. Replace the host and the all-zero placeholder in that private file.

- `ATLAS_ACCOUNT_HOST` must match the public accounts hostname without a port or HTTPS scheme.
- `ATLAS_DOT_OWNERS` must contain 1–64 comma-separated, distinct lowercase SHA-256 hex digests. Hash the exact UTF-8 bytes of each approved account’s `user.id` value without a newline. In PostgreSQL the expression is `encode(sha256(convert_to(id, 'UTF8')), 'hex')` over approved rows of `auth.users`. Keep the resulting values in the private configuration file. The service refuses to start on missing, malformed or duplicate entries.

Leave `DOT_GROQ_KEY_FILE` unset for deterministic reports. The service never needs a Meridian user credential in its configuration. See the separate examples for the optional [LAN relay](lan/README.md#setup) and [mail worker](mail/README.md#install-and-opt-in).

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now atlas-dot
curl --fail http://127.0.0.1:8793/health
```

Route only `/v1/browser/dot/` at the account HTTPS origin to `127.0.0.1:8793`, preserving the public Host header. The proxy may strip that prefix. Leave every other path on the accounts service. The plain health check reports liveness only. Verify `/state` returns 401 without credentials and perform a signed-in, short-lived reminder test with a disposable account before relying on a deployment.

For an isolated HTTP test on a development machine where both loopback ports are free, run `cargo build --locked` then `python3 tests/smoke.py`. This starts a temporary account fixture and Dot process, exercises the authenticated reminder flow and removes the test directory on exit. It uses no real tokens or external requests.

## Storage and controls

The systemd unit uses a non-root dynamic user, private state directory and bounded resources. The first start generates a random 32-byte key in `/var/lib/atlas-dot/dot.key`. Each account has an AES-256-GCM record with independent nonces. The authenticated data binds ciphertext to the hash of the identity returned by the account service. Writes replace the encrypted file atomically. Missing keys with existing records, unexpected file permissions and damaged records fail closed. The service operator can access the local key, so this is encryption at rest. Back up the directory and key securely and restore them together. An isolated test can set `DOT_STATE_DIR` to an empty owner-only directory with mode 0700.

Each protected request validates the access token against the loopback `GET /v1/browser/auth/me` endpoint and requires the `browser:session` scope. Only accounts on the configured allowlist can use these routes. A signed-in account outside the list receives HTTP 403. The token travels to that endpoint only. No refresh token, cookies or bearer token go into a job. The scheduler uses fixed provider destinations and rejects redirects. The API rejects requests with an Origin header. The interactive browser has a separate public HTTPS egress policy. Curl reads its config on stdin with user configuration disabled. Logs omit credentials and task contents.

Scheduled work belongs to the account. Closing Meridian, disconnecting a client or signing out leaves jobs running. Pause or delete unwanted jobs before removing account access. To withdraw access, remove the account digest from the allowlist and restart the service. The worker skips those records at load and at job dispatch. If no approved account remains, stop the service. An authorization change made only to the accounts database will not stop previously scheduled jobs on the Pi. Unlisted accounts’ sealed records remain on disk, and their tasks can resume if the account is listed again. To permanently erase a removed account’s Pi data, delete its matching sealed record while the service is stopped. Deleting a task through Meridian removes its outputs. Already dispatched network requests may finish, but their late results are discarded.

## Optional server summaries

A separate operator-owned Groq key can be supplied with a systemd override. Keep the source file owner-only and use a dedicated organization with appropriate spend controls. Client-side token meters do not count this server key. Users must separately opt in for each task, and successful model output is labelled. Unavailable service, rate limits and invalid summaries fall back to public search results.

```ini
[Service]
LoadCredential=groq:/etc/atlas-dot/groq.key
RuntimeDirectory=atlas-dot
RuntimeDirectoryMode=0700
ExecStartPre=/usr/bin/install -m 0400 %d/groq %t/atlas-dot/groq
Environment=DOT_GROQ_KEY_FILE=%t/atlas-dot/groq
```

Never put the key itself in the unit, environment, arguments or browser data. All allowlisted accounts can opt in to server summaries. Keep this feature disabled unless every listed account is trusted.

## JSON API

Use `Authorization: Bearer …` for all private routes and JSON for POST requests. All routes below are relative to `/v1/browser/dot`. Timestamps use Unix seconds. Each scheduler success returns `jobs`, `outputs` and `canSummarize`.

| Method and path | Purpose |
| --- | --- |
| GET /state | Read the account's current tasks and results |
| POST /jobs | Provide UUID `id`, `kind` (reminder, github, wikipedia), `prompt`, `keywords`, `cadence` (once, hourly, daily, weekly), `nextRun` and optional `summarize` |
| POST /jobs/{id}/pause | Set `paused` to true or false |
| POST /jobs/{id}/run | Queue one run using `requestID`, a stable UUID for retries |
| DELETE /jobs/{id} | Delete a job and all of its outputs |
| GET /events | Upgrade to an authenticated WebSocket for live read receipts and reactions |
| GET /browser/stream | Upgrade to an authenticated [Chromium desktop stream](browser/README.md#desktop-stream) |
| POST /browser | Close a desktop or dispatch a legacy read-only viewport command |

The event socket sends a message UUID and one of `read`, `viewed`, `like`, `love`, `laugh`, `wow`, `celebrate` or `support`. Each event reaches connected devices for the same account, including the sender. The Pi keeps no event log or offline queue. The Mac uses a returned `read` only to confirm relay delivery. Dot's read time comes from the first actual reply, and peers can mark a matching Pi task result as viewed. Disable **Live receipts** in Pi options to keep this status on the Mac. Chat with history off sends no message events.

The event service has four slots separate from the Chromium streams. It shares their handshake limit, bearer authentication and 60-second owner revalidation. Each account can send 180 events per minute. The service rejects unknown fields and limits each message to 256 bytes.

The scheduler durably claims jobs before networking, skips duplicate missed intervals and flags interrupted runs for manual retry. Recurring jobs use fixed elapsed intervals. Local clock time can shift at daylight saving changes. A completed one-off is paused. Each account retains the latest 48 outputs, 24 jobs, 96 manual request IDs and 96 deletion markers. Public lookup limits are 40 per hour per account and at least 20 seconds between manual public runs of the same task. Bearer shape validation precedes the account lookup budget. The scheduler permits eight simultaneous requests, 72 account lookups per rolling minute and 36 requests per minute per account. Browser POSTs have three slots and 76 account lookups per minute across accounts. Streams have four slots and 20 handshake attempts per minute. Each open stream revalidates its owner every 60 seconds. GitHub and Wikipedia can impose lower limits. Reminders use no model or external query.
