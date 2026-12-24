# Mesh Encrypted Network

[How MEN works](MEN-Overview.md) follows one page load through the [four-lane routing diagram](MEN-Route.svg).

MEN is an optional transport for the Mac version of Meridian. The client and the gateway share one [Rust crate](../Rust/atlas-men). The Mac app supplies startup preferences, supervises the signed helper and hands its local ports to native clients and Chromium.

## Use

Go to **Settings → Browsing → Private network → Mesh Encrypted Network**. The switch starts off. After changing it, quit and reopen Meridian. The setting applies to the entire Mac app, including private Chromium windows. With the switch off, Meridian starts no routing service and leaves its usual network settings in place.

A pairing is a set of credentials and routes on disk. It does not guarantee that the gateway is reachable. When the switch is on, a failed connection to every permitted gateway blocks routed traffic. The helper reconnects automatically. If the helper itself exits, restart Meridian. To resume direct access, turn the switch off and restart.

For a fixed **Mac → Pi → Sydney → website** path, use the [pinned relay setup](MEN-Oracle.md#pin-the-exit-through-a-lan-relay). All four Mac lanes share one path. The Mac authenticates Sydney through the Pi, which forwards encrypted datagrams without holding any exit keys. There is no alternate route for the optimiser to select. A separate hosted browser or scheduled job that originates on the Pi uses its own network settings.

## Status

**Settings → Status** checks the paired Raspberry Pi → Sydney1 route on demand and every 30 seconds while the page is visible. The Mesh badge reflects the current launch. Changing the preference takes effect at the next launch. Checks work with Mesh off. They do not open a proxy, fetch a website, modify the route or feed the optimiser.

Hover over Browser, Dot, Agents or Services to trace that lane. Solid lines indicate a reply. Amber dashes show where the check stopped and grey dashes mark unknown reachability. If the Pi answers but the exit does not, the fault can be anywhere along the relay or exit path. The moving highlights illustrate reachable lanes when routing is on. They do not represent packet capture or throughput. Reduce Motion keeps them still.

* **Raspberry Pi** measures a services-lane round trip to the original paired LAN gateway. This is independent of the forwarding service.
* **Sydney1** shows the median of the responding lanes. Each lane measures an authenticated ping through the Pi after the handshake. These connections use the single private relay on ports 48524–48527 and the `oracle-syd` identity. The probe never selects a direct alternative. These checks establish reachability to the exit, not internet access beyond it.
* **Redis** and **PostgreSQL** report the execution round trips of `PING` and `SELECT 1` from the Pi after connecting. The probe uses the Pi's existing paired services connection. If the Pi cannot supply measurements, Meridian shows **Unavailable**. If a check ran without a successful response, Meridian shows **No reply**.

To enable data checks on a paired Linux LAN gateway with the Meridian account stack, build and test both [atlas-men](../Rust/atlas-men) and [atlas-status](../Rust/atlas-status) in release mode with their lockfiles. From the repository root on that machine run `sudo bash script/men/install-status.sh Rust/atlas-men Rust/atlas-status` once. This updates the LAN gateway binary and adds a local systemd socket. The forwarding service and cloud gateway remain independent. The worker reads the existing `/etc/atlas-accounts/data-services.json` via systemd credentials and only connects to loopback. The gateway receives two timings or nulls. It cannot select a command, SQL statement or database address.

## Ads and trackers

When MEN is on, regular and private Mac tabs use [Shields](../Rust/atlas-shields/README.md) automatically. Open the site information button beside the address to see the number of distinct blocked resource URLs on the current page. A Chromium retry normally counts once. The counter starts over on navigation, keeps at most 16,384 URL hashes in memory and counts subsequent blocks individually. It excludes hidden elements, cookie decisions, worker requests without a tab and proxy-only rejections.

* The [Chromium host](../Sources/ChromiumBridge/AtlasShields.inc) evaluates HTTP and HTTPS subrequests and redirect destinations against [EasyList and EasyPrivacy](https://easylist.to/). It leaves top-level navigation to the browser and applies eligible hiding rules in HTML documents. Scriptlets and substitute resources are disabled.
* For eligible web requests, the host sends the [Global Privacy Control](https://globalprivacycontrol.org/) request header. It limits cross-site subresource referrers and prevents cross-site cookies from being sent or saved. Some embeds and sign-in widgets may need the first-party site opened in a tab.
* All four local MEN listeners reject [dedicated ad and analytics domains](../Rust/atlas-men/src/shields.rs) before a gateway connection is requested. HTTPS stays encrypted to the destination. The proxy cannot filter paths inside a TLS tunnel. Pages fetched independently by Dot’s hosted browser have their own network path.

The app loads signed snapshots of the lists with each release. It does not send visited URLs to a list provider. The current snapshot is dated 15 December 2026. The bundled [notice](../Resources/Shields/NOTICE) links to the originals and their licence. For a release refresh, replace both lists with the unmodified upstream files, review their version and licence headers, regenerate SHA256SUMS with `shasum -a 256 easylist.txt easyprivacy.txt > SHA256SUMS` in Resources/Shields, then run the checks below before signing.

Blocking known resources cannot prevent all first-party measurement, fingerprinting or ads embedded in the same media stream. A gateway on your home connection still uses that connection’s public IP. To return to direct browsing and disable these protections, turn off MEN and restart.

Run `cargo test --locked --release --manifest-path Rust/atlas-shields/Cargo.toml` and `python3 script/isolated/verify.py --bridge-only`. The Chromium test uses disposable regular and private profiles, Metal with filtering off and on, and software rendering with filtering on. A generated article must stay visible while an ad script, a tracker and a redirected tracker are blocked. The suite exercises privacy headers, cookie handling, navigation reset and HTML files opened from disk. The test override belongs only to disposable builds.

## Adaptive routing with Dot

In a regular Dot chat, use `/men status` to check the paired gateway count and current weights. `/men benchmark` runs a repeatable offline comparison, including when MEN is off. Neither command changes a route. The settings switch remains the only way to turn on the transport.

When MEN runs, the Mac helper compares gateways only within lanes that have at least two eligible peers. Four lanes on one gateway still give each lane just one path. Every 15 seconds the helper compares concurrent empty authenticated probes. A missing comparison clears the affected window. The measurements stay in memory and contain no browsing destinations or prompts.

Each lane scores round-trip time plus a cost per active stream and a scaled packet loss penalty. One trial can change either the load weight (half to twice the lane default) or the loss scale (0.5× to 2× in 0.25× steps). The initial scale is 1×. Earlier routing records use this scale and remain readable without rewriting them. The [Zero verifier](../Rust/atlas-zero/README.md) checks the proposed ARM64 instructions and the helper evaluates their meaning in Rust. Dot cannot edit a destination, pairing, traffic class, cryptographic setting or executable memory.

After 60 complete comparisons (about 15 minutes), the local optimiser tests candidate weights using the oldest 40 and validates the winner on the newest 20. It requires repeated wins, a reduction in mean excess delay of at least 10% and 50 µs, and no larger worst observed error. It can return to defaults when they perform better. Approved weights apply to new streams only. Meridian records the weights, their parent revision and an evidence digest in a locally authenticated record bound to the route configuration. Software running as the same user can access the local key. Restoring an entire older backup can also restore older weights.

- `/men inspect` shows the seven ARM64 instructions for each lane. The first and third instructions set the two weights.
- `/men history` lists up to eight locally verified revisions, newest first.
- Type `/men rollback` exactly to restore the previous policy as a fresh revision. Automatic tuning pauses for the rest of the session unless you resume it. Repeating the command walks further back.
- `/men optimise` (or `/men optimize`) resumes tuning and checks any lane with at least 45 fresh comparisons. The final third stays separate for validation.
- `/men reset` restores the defaults and pauses automatic tuning for the rest of this launch, unless you explicitly resume it.

See the [ARM64 benchmarks](Verification/AtlasZero43.md) for what the replay measures and how to repeat it.

## Design

```mermaid
flowchart LR
    Browser[Chromium and downloads] --> B[Browser]
    Dot[Dot inference and cloud] --> D[Dot]
    Tools[Search and remote MCP] --> A[Agent]
    Atlas[Accounts and sync] --> S[Services]
    subgraph Mac [Local Rust client]
      B & D & A & S --> R[Choose a paired route per new stream]
    end
    R -->|Mutually authenticated QUIC| G[Home gateway]
    R -. Optional second pairing .-> H[Additional gateway]
    G & H -->|Public DNS and pinned TCP address| W[Website or API]
```

Each gateway has four UDP listeners. The client maintains a separate connection per permitted lane and gateway with distinct Ed25519 identities on each end. [QUIC with TLS 1.3](https://www.rfc-editor.org/rfc/rfc9001.html) protects the Mac-to-gateway hop. No TLS early data is enabled. Each stream starts with a host and port inside the encrypted connection. A reserved empty target checks the peer without contacting a website.

| Lane | Port offset | What uses it |
| --- | ---: | --- |
| browser | 0 | Chromium page requests, subresources and downloads |
| dot | 1 | Dot model calls, cloud requests and WebSocket connections |
| agent | 2 | Web search and remote MCP clients |
| services | 3 | Sign-in, sync, profile assets and service API calls |

[Mesh](../Rust/atlas-men/src/mesh.rs) ranks only connected, permitted gateways each time a new flow starts. It uses measured round-trip time, the connection's lost-to-sent packet ratio and a count of open streams. The browser spreads load earlier. Dot favours low latency. Stream capacity is reserved for health checks. If opening a stream fails before the target is sent, another eligible route can be tried. After sending a target, MEN never retries that request. A failed probe withdraws that route for new work. Active streams keep their existing transport and can still fail if their gateway goes offline. There is no live migration of a TCP connection.

The diagram above describes independent gateways. Choosing a home gateway as an exit exposes the home IP to websites. In pinned relay mode the only configured address belongs to the relay and the only accepted certificate belongs to the cloud exit. The relay and the exit do not discover or choose other peers. Sydney sees the source IP of the home connection and resolves the destination. Websites see Sydney's public IP. This provides no protection against identification by cookies, account sign-ins or browser fingerprinting.

## Boundaries

- The helper listens on four random IPv4 loopback ports. These local HTTP proxy sockets have no client authentication. Only use MEN on a Mac where local software and users are trusted. Lane keys authenticate a paired client at the gateway. They do not prove which application, browser profile or individual agent opened the local socket.
- The gateway resolves hostnames and connects only to vetted public addresses. A mixed private and public result is rejected. HTTPS and secure WebSockets use CONNECT on port 443. Website TLS still runs between Meridian and the origin. The gateway sees destinations, timing and volume. Its system DNS resolver can see lookups. Browser HTTP GET and HEAD on port 80 can be read on the gateway and beyond it. Other ports, arbitrary UDP and private destinations are unsupported. A stream with no traffic for two minutes can expire.
- Local MCP servers, private Home services, the separate WebKit Relay window, the updater, OS traffic, external apps and onward browsing inside Dot's remote browser are outside this transport. No system proxy or VPN configuration is installed. Browser-side QUIC and unproxied WebRTC UDP are disabled while MEN is selected.
- Native and Chromium requests have separate adapters. The Chromium configuration applies before XPC startup. A disconnected lane returns an error without falling back to the direct network. Tunnel credentials belong outside the source tree and outside synced browser profiles.

## Pair a cloud gateway

Use the [Oracle Linux setup](MEN-Oracle.md) to add one gateway at a time without a separate VPN. A direct pairing gives the Mac a public IPv4 destination. The server still listens on its private interface. Limit incoming UDP to the Mac's public address at both firewalls. The four lanes use the same mutual authentication as a local pairing.

## Pair a private gateway

For two additional Australian gateways, see the [Sydney and Melbourne setup](MEN-Vultr.md). It prepares the source bundle offline and keeps new pairings separate until each gateway has been tested.

Build the locked crate for each machine. Keep `Rust/atlas-men` and `Rust/atlas-zero` beside each other for Cargo. On the Mac the daily build places the helper in `TACTIX Meridian.app/Contents/Helpers/atlas-men`. Keep the four consecutive UDP ports on a trusted private interface. Choose a stable address and permit only the intended client network. Do not configure router port forwarding.

Run the following once on the Mac using a new private folder. Substitute your gateway's private IP and base port. The pairing operation refuses to overwrite an existing pair.

```sh
umask 077
root="$HOME/Library/Application Support/Atlas MEN"
mkdir -m 700 "$root" &&
  "dist/TACTIX Meridian.app/Contents/Helpers/atlas-men" pair --dir "$root" --address 192.168.1.10 --port 48520
```

1. Leave `client/` on the Mac. Transfer only `gateway/` to the Linux machine using an authenticated, host-verified channel. Keep directories at mode 0700 and files at 0600.
2. Build with `cargo build --release --locked` on the gateway. Install the binary at `/usr/local/bin/atlas-men`, the 12 gateway credential files under a root-owned `/etc/atlas-men/` and the [unit](../Rust/atlas-men/atlas-men.service) at `/etc/systemd/system/atlas-men.service`. Use a root-only `/etc/atlas-men/gateway.conf` with `MEN_ADDRESS=192.168.1.10` and `MEN_PORT=48520` on separate lines. The unit uses systemd credentials with a private volatile runtime directory.
3. Reload systemd, start the unit and verify its four bound addresses. Check each connection before enabling the unit at boot. Compare installed credentials to the originals, then remove the temporary transfer copies on both machines. Never share the keys in diagnostics.
4. If the gateway moves, update both the gateway configuration and `client/routes.json` with its new private IP. Restart the service and Meridian. To revoke a Mac, stop its gateway service and remove its trust material. Rotate by generating and installing a fresh pair at both ends.

For an additional gateway, provision a distinct pair in a new private directory. Put that pair's client folder under the first client directory with a simple name such as `second`. Point the added peer to that name. Use at most eight gateways and keep at least one eligible peer per lane. Each gateway instance currently accepts one client pairing. Additional devices require their own service instance and distinct port range.

```json
{
  "peers": [
    {"address":"192.168.1.10","base_port":48520},
    {"address":"192.168.1.11","base_port":48520,"pair":"second","lanes":["dot","agent"]}
  ]
}
```

## Verification

Run `cargo test --locked --manifest-path Rust/atlas-men/Cargo.toml` on both architectures. The two-peer test uses disposable identities and loopback endpoints to check load, failure, refusal, lease cleanup and an uninterrupted existing stream. The Mac adapter tests run with `./script/atlas_swift.sh test -c release`. For deployment, verify an HTTPS response, site certificate validation, blocked local requests, a disconnected gateway and recovery on a disposable client before using the everyday profile.
