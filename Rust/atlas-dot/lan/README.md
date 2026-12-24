# Optional LAN route for Dot

Use this only on a trusted LAN where **every route on the host’s Tailscale
Serve HTTPS listener is already public through Funnel**. The [relay](main.rs)
accepts CONNECT for one hostname and forwards to a fixed Tailscale IPv4
address on port 443. Any permitted LAN peer can reach that entire listener.
The relay cannot restrict encrypted traffic to a path or authenticate peers.
Keep private services on a separate listener.

## Setup

Reserve a static private LAN address for the server. Verify that its own
Tailscale address serves the public Meridian hostname and certificate on 443.
Restrict inbound TCP 9443 to trusted clients on the same IPv4 /24. Never
port-forward it. Copy [atlas-dot-lan.conf.example](atlas-dot-lan.conf.example)
to `/etc/atlas-dot-lan.conf` and replace all three values on the server.

From this directory on the server, build and install the [systemd unit](atlas-dot-lan.service).

```sh
rustc --edition 2021 --test main.rs -o lan-tests && ./lan-tests
rustc --edition 2021 -O main.rs -o atlas-dot-lan
sudo install -m 0755 atlas-dot-lan /usr/local/bin/
sudo install -m 0644 atlas-dot-lan.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now atlas-dot-lan.service
```

## Mac routing

[Meridian](../../../Sources/Atlas/Dot/DotBrowserLAN.swift) tries this route only
for browser streams on the default account endpoint when MEN is off and a
paired gateway’s LAN address is on-link in the same /24. With MEN enabled, the stream stays on
the Dot lane and fails closed if that lane is unavailable.

TLS runs end to end from Meridian to the server’s HTTPS listener. The public
hostname, certificate validation and WebSocket authentication stay unchanged.
If the LAN upgrade is unavailable within 850 ms, Meridian can try the usual
route before sending a desktop command. It never replays commands through
this fallback. The first frame can take longer.
