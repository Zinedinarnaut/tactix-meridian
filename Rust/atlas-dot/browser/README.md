# Hosted research browser

For paired Macs on the same network, see the [optional LAN route](../lan/README.md).

Meridian for Mac streams a complete 1024 × 768 Chromium window from the Pi over authenticated WSS. Each of the four available desktops gets a private Xvfb display and temporary profile. Chromium's native tabs within a window share that profile. With frame acknowledgements, the worker targets 30 samples per second during input and 24 during sustained animation. These are sampling limits, and actual frame rates depend on the host, page and connection. On a missed paint it can retry after 13 ms. It settles to 80 ms for ordinary changes and 550 ms when idle. The worker skips duplicate frames. Scroll and pointer movement use smaller JPEGs followed by a single sharper refresh when motion stops. The stream carries no audio. Closing an outer tab requests cleanup. Ten minutes without input or navigation expires a desktop even if still attached. The compatibility POST endpoint serves the 0.28 read-only client.

## Trust boundary

1. The Rust service checks the account token, browser scope and allowlist before upgrading a stream, then rechecks the identity every minute. A Unix socket restricted to the service group receives the validated owner digest and tab UUID. Only one client can attach to a desktop at a time. No account tokens reach Chromium.
2. The broker runs as a dedicated non-login user in a read-only Debian root filesystem. Temporary profiles and private display cookies use a memory-backed filesystem. DevTools messages use inherited pipes. No debugging port or desktop server is published. The worker shares a Unix identity across tabs, so this deployment is intended for a trusted personal server.
3. The worker refuses to start outside a loopback-only Linux network namespace. Its host resolver file is inaccessible and managed Chromium disables DNS over HTTPS. These restrictions replace the [Chromium switch that triggers a startup warning](https://raw.githubusercontent.com/chromium/chromium/main/chrome/browser/ui/startup/bad_flags_prompt.cc). The in-namespace listener forwards CONNECT requests through a second Unix socket to the egress process. That process resolves absolute DNS names, accepts only public IPv4 destinations on port 443 and connects to a checked numeric address. The browser checks certificates. The host runs the outbound connector under a different identity. The browser has no access to Dot’s job directory or model key.
4. Chat can request a new public HTTPS destination. Manual mode accepts pointer, scroll, keyboard and pasted text events. Chromium runs JavaScript and can submit forms. Managed policies disable downloads, file pickers, extensions, browser sync, microphone and camera access. Keep credentials and sensitive work on the Mac. The Pi operator can observe the desktop. Private Meridian windows cannot run Dot.

## NVIDIA NOCA Lite

Dot selects browser actions. The worker embeds the browser subset of [NOCA Lite](https://github.com/NVIDIA/NOCA/blob/v0.0.1/agent/docs/guides/lite.md) and a synchronous port of [BrowserUseUtil.create_new_tab](https://github.com/NVIDIA/NOCA/blob/v0.0.1/controllers/browser_controller/services/browser_controller.py#L1168-L1240). It uses the existing Chromium process for each desktop. No second model, HTTP server, desktop automation service or terminal is required.

- On live navigation, the controller checks the public destination, collects existing page IDs, creates one foreground tab and checks that the returned ID is a new page. The browser can still be loading. An uncertain command returns an error without a retry or cleanup of other tabs. Takeover keeps Dot out of the input path.
- The research browser uses Lite routes for navigation, reading, scrolling, back and reload. Reading requires the same top-level Chromium document and URL throughout extraction. The worker discards the excerpt if either changes. Existing request interception, script restrictions, capture limits, link checks and client approval still apply.
- Each temporary browser has its own Lite SQLite store inside its memory-backed directory. It retains the last 128 action receipts with random local session IDs, route, timing and outcome. It stores no request bodies, URLs, model inputs, page content, screenshots or account IDs. The directory is removed on close or expiry.

The [extraction script](vendor_noca.py) checks the upstream source digest before generating [lite.py](noca/lite.py). To reproduce it, check out NVIDIA/NOCA at `9f8e5467dd15b950cb00017c225e88d0e4275787` and run `python3 vendor_noca.py /path/to/NOCA`. The private pipe adapter in [noca/__init__.py](noca/__init__.py) is maintained separately. See [LICENSE](noca/LICENSE) and [NOTICE](noca/NOTICE).

## Install on the Raspberry Pi

The reference target is an Ubuntu 24.04 arm64 Pi with systemd, AppArmor and a working Meridian account and [Dot service](../README.md). The service uses the existing HTTPS path. Leave the Funnel routes as they are. Check disk and memory first. The browser service has a 2,600 MiB memory limit, a 360% CPU quota with a 10 ms quota period and a lower scheduling weight of 25 and an 840-task cap. An exhausted service can lose temporary tabs.

From this directory, review the units and scripts before running them as root. The first step downloads a Debian trixie userspace using the distro signing keyring. The AppArmor profile is applied explicitly to the browser service so Chromium can start its user namespace sandbox.

```sh
sudo apt-get install --no-install-recommends debootstrap debian-archive-keyring
sudo sh prepare.sh
python3 -B -m unittest
sudo sh install.sh
sudo python3 -B smoke.py
sudo -u nobody -g atlas-dot-access /usr/bin/python3 -I -B - < desktop_smoke.py
```

Install the matching release of the Rust service and restart only `atlas-dot.service` so it gets the supplementary socket group. Check `systemctl is-active atlas-dot atlas-dot-browser.socket atlas-dot-egress.socket`. The worker and connector start on demand. Verify that unauthenticated POSTs to `/v1/browser/dot/browser` return 401, then open a test page in Dot using an allowed account. The socket tests use disposable owner and tab IDs. The desktop check verifies handoff, a real new tab and keyboard input against public example pages. These checks bypass account authentication. Also verify the live browser in a signed-in Meridian profile.

For maintenance, let existing sessions finish, stop the browser socket and service, then run `sudo sh prepare.sh` to update the selected Chromium packages and `sudo chroot /opt/atlas-dot-browser apt-get upgrade` to apply remaining Debian updates. Restart the socket and repeat the checks. The Debian root is separate from the host's Ubuntu updates. To disable hosting, stop and disable the browser socket, stop both browser services and the egress socket, remove the `browser.conf` drop-in and reload systemd. Keep the other Dot drop-ins, tasks and credentials intact.

## Desktop stream

Upgrade `GET /v1/browser/dot/browser/stream` with the existing Meridian bearer in the Authorization header. Send a text message like `{"op":"stream","session":"<random nonzero UUID>"}` within five seconds. The UUID is scoped to the authenticated owner. All subsequent input uses that same socket without repeating the UUID. The default reply carries the session UUID plus a base64 JPEG and optional title, or an error. Clients requesting `X-Atlas-Frames: jpeg-v1` can also receive binary JPEG frames. These start with the four bytes `ATF1`, a four-byte unsigned big-endian length, up to 16 KiB of JSON metadata including the session UUID, and the original JPEG bytes. Errors and text replies stay in JSON. Clients check the session and image geometry in either format. Never log frames, keys or addresses.

- The connection starts in Clare mode. Send `navigate` with a public HTTPS `url` to create a native Chromium tab.
- Send `takeover` before manual input. Send `return` to give control back. The broker rejects chat navigation during manual control and rejects manual input while Clare has control.
- The [command schema](../src/stream.rs) defines pointer phases, buttons, coordinates, keyboard modifiers, text and scroll limits. The client does not replay unsent input on reconnect.
- After validating and decoding each frame, Meridian for Mac sends `{"op":"activity"}`. This acknowledges delivery without extending the session lifetime or changing control. Once the worker receives feedback, it starts with a two-frame window. After four samples it can allow up to four frames on stable, high-latency connections. Queue growth or a pending payload of 320 KiB or more reduces the window to two. At capacity, it pauses capture while continuing to handle input, then samples the newest screen as capacity returns. Missing feedback for 12 seconds while stalled ends the attachment so the client can reconnect. Older workers ignore the acknowledgement and older clients retain the original timing.
- A disconnected desktop can reconnect with the same ID until idle expiry. Send `close` for immediate teardown. An authenticated POST close can also end a hidden desktop.

## Measuring responsiveness

For the NOCA comparison, use [navigation_smoke.py](navigation_smoke.py) and [research_smoke.py](research_smoke.py) from this directory as a member of `atlas-dot-access`. Each accepts an optional `--socket` for a test worker, visits two public example sites under a random identity and closes its own profile. [controller_smoke.py](controller_smoke.py) runs directly beside the staged worker code in a separate unit with the same private network, memory-backed temporary directory, restricted service identity and root filesystem. It compares raw tab creation and NOCA on the same disposable desktop. See the [measurements](../../../Docs/DotBrowserPerformance.md).

See the [measured worker frame rates and network timings](../../../Docs/DotBrowserPerformance.md) for the deployed build.

With frame acknowledgements, the worker targets up to 60 FPS during interaction and sustained animation. Each session measures capture, encoding and local drain time, reserves 10% headroom on stable links and 20% under congestion, and slows down when acknowledgement delays grow or become erratic. Under pressure it compresses transient previews more aggressively. Once motion settles it sends a sharper frame and resumes idle sampling. A click or navigation can trigger one fresh sample during encoding. Continuing to type leaves pending frames intact. While preview frames are changing, titles update at most once per 120 ms. The sharper final frame refreshes the title immediately.

Run `python3 -B -m unittest discover` and `python3 -B cadence_smoke.py` in this directory for local checks. The synthetic benchmark uses the real broker loop with simulated encoding and ordered acknowledgement delays. It reports frame rate, median and 95th percentile frame spacing, peak outstanding frames and compact preview counts. It excludes actual X11 capture, JPEG compression, network transit and Mac presentation.

Run this on the Pi host, where the local worker socket is available. The check uses a fresh temporary profile and local Chromium pages, with no account credentials or external websites.

```sh
sudo -u nobody -g atlas-dot-access /usr/bin/python3 -I -B - < fps_smoke.py
sudo -u nobody -g atlas-dot-access /usr/bin/python3 -I -B - < latency_smoke.py
```

The first script measures changed Chromium frames for a CSS animation and a 60 Hz wheel stream on locally generated HTML documents. Each run has one warm-up second and five measured seconds. It validates complete JPEGs and sends the same `activity` acknowledgements as the desktop client.

The second script measures time until the first complete JPEG. The next two runs switch between History and New Tab, first with an empty input queue and then with 64 pointer moves ahead of each shortcut. Each sample ends once the broker receives a changed frame with the expected tab title. These numbers exclude network transit, the Rust WebSocket relay and Mac rendering. Repeat on a similarly loaded Pi and compare medians alongside the slower samples.

Capture and keyboard input use distinct X11 connections inside one temporary desktop. The service launches Xvfb with its [framebuffer directory option](https://manpages.debian.org/trixie/xvfb/Xvfb.1.en.html), opens the framebuffer read-only on private memory-backed storage and unlinks the filename before Chromium starts. Unsupported framebuffer layouts use the ordinary X11 image request. The broker limits outstanding captures to one, coalesces adjacent pointer moves and compatible wheel deltas, and preserves button and key order. The Mac keeps only the newest complete frame while the UI catches up.

The worker compares one immutable display buffer per desktop and sends changed frames directly from BGRX to libturbojpeg. Run `prepare.sh` for the optional Debian `libturbojpeg0` package. Existing workers can use Pillow as a fallback. Each session releases its previous buffer when the desktop closes. No frames are written to chat history.

## Compatibility reader

Send JSON to `POST /v1/browser/dot/browser`. Use a fresh random UUID per tab. Only `navigate` creates a missing tab. The response echoes the session and may include `url`, `title`, `jpeg` (standard Base64), `canGoBack`, `canGoForward`, `loading`, and up to 3,600 bytes of `text` for a read. A session problem returns `error` with `blocked`, `busy`, `failed` or `expired`. Each message uses the existing authenticated transport. Avoid logging addresses, excerpts or responses.

| Operation | Additional input |
| --- | --- |
| navigate | `url` with a public HTTPS DNS name |
| click | integer `x` from 0–1023 and `y` from 0–767 |
| scroll | integer `dy` from −1500 to 1500, positive down |
| snapshot, back, forward, reload, stop, read, close | none |
