# Retired local relay experiment

For real HTTPS browsing in the new Relay window, see [Relay](AtlasRelay.md). This page describes the archived lab only.

Meridian no longer bundles a relay helper or exposes a Circuit panel. The [old Swift sources and tests](../Research/RetiredCircuit) are archived outside the application and test targets. Existing browser traffic, account sync and updates use their usual connections.

The standalone lab runs a gateway, three Rust relay processes and a generated page on one Mac. It tests layered encryption and an interrupted route. **It provides no anonymity.** The disposable Chromium probe can only be built in isolation-test mode. Application packaging rejects both the old helper and the test proxy.

## Optional dashboard

Double-click [AtlasCircuit.command](../script/AtlasCircuit.command) in Finder. Keep Terminal open. The launcher builds the workers, starts them and opens a temporary dashboard in Meridian. A first build may download the locked Cargo dependencies. Opening the dashboard in a regular tab may put its temporary local address in history. To choose a private tab instead, run `./script/atlas_circuit.sh --serve` and paste the printed address there.

| In the dashboard | Expected result | Page hits for that test |
| --- | --- | ---: |
| Send test | The generated page returns the expected content | 1 |
| Stop middle, then Send test | The gateway rejects the request | 0 |
| Rebuild, then Send test | New workers and keys deliver the page again | 1 |

Each test checks the response and counts accepted TCP connections and page requests at the destination. Elapsed time includes the local handshakes and request. It excludes the short observation period used to check that a blocked request never arrived. It cannot predict internet performance.

Press **Control-C** in Terminal to stop. The controller also stops after 15 minutes of inactivity. Closing the tab alone leaves the workers running until that timeout.

## How the route works

```text
Mac panel, dashboard client or disposable Meridian Chromium
  │ SOCKS5 on loopback
  ▼
Gateway ── 3 TLS layers ──► Entry ── 2 layers ──► Middle ── 1 layer ──► Exit
                                                                        │ HTTP on loopback
                                                                        ▼
                                                                 Generated page
```

The [gateway](../Rust/atlas-circuit/src/main.rs) opens a TLS 1.3 connection to the entry, establishes another inside it to the middle and then a third to the exit. The entry and middle forward the remaining encrypted bytes. Replies pass through the same layers in reverse. Each relay has one fixed downstream port. The only allowed SOCKS destination is `atlas-circuit.invalid` at the generated page's port. There is no internet exit. All sockets in the worker network bind or connect to IPv4 loopback.

The Rust controller and [dashboard controller](../script/circuit/network.py) pass public certificates over process pipes. Each relay generates an Ed25519 key in memory and the gateway generates a different client key for each hop. [Both sides](../Rust/atlas-circuit/src/identity.rs) verify the TLS peer and exact pinned certificate. A relay acknowledges the request only after verification and connection to its next hop. The gateway waits for all acknowledgments before reporting success. Workers limit concurrent streams to 24 and stream lifetime to 60 seconds. Closing the controller pipes stops the workers.

## Scope and limitations

The design borrows the layered idea from [Tor's relay protocol](https://spec.torproject.org/tor-spec/routing-relay-cells.html). It uses nested TLS streams and cannot join the Tor network. One machine and one controller can observe the whole path. The local SOCKS and final HTTP segments are plaintext. Other software on the same machine could observe or interfere with the experiment. Timing and traffic volume are visible. There is no distributed relay directory, independent operator selection, padding or browser fingerprint protection.

The dashboard itself loads directly from loopback. **Send test** triggers the controller's own request. The separate browser check below runs traffic through the real Meridian Chromium bridge in a temporary test profile. The release build excludes the Chromium test proxy configuration. No system proxy, certificate trust store, Raspberry Pi or phone changes are required.

## Repeat the checks

From the repository root on an Apple silicon Mac with Python 3.9+, a current Rust toolchain, Cargo and Xcode command-line tools, run

```sh
./script/atlas_circuit.sh --test
./script/atlas_circuit.sh --browser
```

The browser checks use the project's pinned CEF runtime and disposable, ad-hoc signed bundles. The first run can download CEF. The [probe](../script/circuit/check_browser.py) requires a real page load or a corresponding network error with its Chromium service still connected. It checks the destination's connection count independently. On a successful load, Chromium can open an extra idle socket. The test requires exactly one HTTP request and one valid page hit. During outages and direct navigation checks, even an idle connection fails the test.

On 13 December 2026, all 6 Rust and 15 Python tests passed on the development Mac. The tests covered incorrect identities in both directions on every hop, single-byte corruption on each encrypted link, loss of a relay during transfer, 24 requests with six concurrent clients, dashboard controls, key rotation and packaging restrictions.

| Chromium check | Additional destination connections | Result |
| --- | ---: | --- |
| Generated page on the intact circuit | 1 or more | One HTTP request, expected URL and title |
| Direct numerical loopback address | 0 | Chromium error −120 |
| Middle relay stopped | 0 | Chromium error −120 |
| Numerical address with the gateway stopped | 0 | Chromium error −130 |

These cases only cover the tested navigations. The existing Metal and software Chromium checks also passed. Before any everyday browsing, the next milestones are a private trial across separately controlled hosts, independent review of identity and route management, and browser-wide tests for DNS, WebRTC, background requests, extensions and storage isolation. The [Tor Project's guidance on other browsers](https://support.torproject.org/tor-browser/security/using-tor-with-other-browsers/) explains why routing alone is insufficient.
