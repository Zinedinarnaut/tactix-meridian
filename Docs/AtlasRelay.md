# Browse through Relay on a paired Raspberry Pi

Choose **File → New Relay Window**, or open **Profile → More tools → New Relay Window** on a paired Mac. Wait for the green light, then enter an HTTPS address or search terms. A search in this window goes to DuckDuckGo via the Pi. Use **⌘L** to edit the address. Click **Relay → End session** to close it.

## What travels through the Pi

Each Relay window has an ephemeral WebKit store with a dedicated HTTP CONNECT proxy and direct failover disabled. A loopback listener on the Mac passes each connection to a channel in a pinned OpenSSH session. A dedicated key on the Pi is restricted to a Unix socket. The exit accepts public HTTPS hostnames on port 443, resolves the name on the Pi, rejects private results and connects to a checked IPv4 address. Website TLS terminates in WebKit. Relay runs in its own systemd service and has no public proxy port.

The Pi can observe destinations and traffic timing. Websites see the Pi’s public IP, which may be the same as the Mac’s. One exit provides no independent hops, no onion services, and no anonymity guarantee. This feature does not implement [Tor Browser’s fingerprinting protections](https://support.torproject.org/tor-browser/security/using-tor-with-other-browsers/). Other local processes may access the loopback listener while a window is open. Use a trusted Mac and Pi.

Regular Meridian Chromium tabs, account traffic and Dot search keep their own connections. Dot’s cloud browser is a separate Chromium session rendered on the Pi. The Relay window has a separate cookie store and does not save session tabs. It restricts external navigation and page resources to HTTPS. Private addresses, plain HTTP and downloads are unavailable. Each connection is bounded to 24 MiB per direction and 90 seconds by the exit. Large media and sites that depend on peer-to-peer connections may fail.

## Pairing and maintenance

Use an independently verified SSH server host key. Keep the local pairing directory `~/Library/Application Support/Atlas Relay` private. It contains a dedicated Ed25519 SSH key named `identity`, a `known_hosts` file using the alias `atlas-exit`, and a single DNS name in `host`. The key and pin files must have owner-only permissions. Keep all pairing material outside the project and its distribution. An unpaired installation stays disconnected.

The first-install script [install.sh](../script/relay/install.sh) expects both units from the same folder, the public half of the dedicated key as `relay.pub`, and [egress.py](../Rust/atlas-dot/browser/egress.py) under `browser/`. It requires Linux with systemd, Python 3.11 or newer, OpenSSH and OpenBSD netcat. The script creates the restricted `atlas-route` account and enables the socket. It refuses to replace an existing account or unit. It does not change the SSH daemon configuration or any Meridian account. To disable the exit, stop and disable `atlas-route.socket` and stop `atlas-route.service`. Revoke a pairing by removing the corresponding public key from the root-owned `/var/lib/atlas-route/.ssh/authorized_keys` on the Pi and closing existing sessions.

## Verification

Run `ATLAS_RELAY_PROBE=1 ./script/atlas_swift.sh test -c release --filter AtlasRelayTests` on a paired Mac. It checks address handling, host pinning options, temporary browsing storage, a live example.com navigation and an unavailable proxy. A successful test only covers these requests. The [archived Circuit lab](AtlasCircuit.md) is unrelated to this route.
