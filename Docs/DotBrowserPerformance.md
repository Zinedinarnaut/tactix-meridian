# Dot Cloud browser measurements

## NOCA Lite on the Pi · 21 December 2026

Dot now uses the [browser portion of NOCA Lite](../Rust/atlas-dot/browser/README.md#nvidia-noca-lite) in the hosted worker. Dot still selects the action. Live navigation verifies a new Chromium page target, and research discards an excerpt if the document or URL changes during the read. The change adds no model calls.

Measured on one Raspberry Pi 4 running ARM64 Chromium 156.0.8078.149 and Python 3.13.5. All trials used disposable identities and profiles. The [raw timings](Verification/BrowserBenchmarks/2026-12-21/noca-pi.json) include individual observations and warm-ups.

| Workload | Samples per version | Original | With NOCA Lite |
| --- | ---: | ---: | ---: |
| Open site to changed frame with expected title | 16 | 911 ms | 1,008 ms |
| Open, settle and read a public page | 12 | 634 ms | 578 ms |
| Read step alone | 12 | 152 ms | 135 ms |
| Manual tab switch | 28 | 159 ms | 153 ms |
| Tab switch after 64 pointer moves | 20 | 127 ms | 155 ms |
| CSS animation | 2 × 5 seconds | 22.6 fps | 27.3 fps |
| Wheel scrolling | 2 × 5 seconds | 13.0 fps | 13.0 fps |

Timings are pooled medians after warm-up. Frame rates are arithmetic means. The public tests alternate Example Domain and IANA's Example Domains page. Each run warmed both pages before measurement. The original worker ran before installation, with a second original research run in an isolated unit using the verified backup. The updated worker ran twice after installation. The later fix for URL fragments was verified separately with a direct section link and the full browser smoke tests. None of the timed URLs contained fragments.

### Cost of tab verification

The [paired test](../Rust/atlas-dot/browser/controller_smoke.py) compared direct tab creation with Dot's controller on the same isolated desktop. It alternated which operation ran first over ten pairs, checked that each added exactly one page, then closed only that page. All 11 NOCA actions including warm-up had successful Lite receipts. Median command acknowledgement was 162 ms directly and 205 ms through the controller. The median of the ten individual paired differences was +76 ms. An earlier build that activated the foreground tab a second time measured +125 ms on the same paired statistic.

The main trade-off is an extra verification step on live tab creation. The [navigation test](../Rust/atlas-dot/browser/navigation_smoke.py) saw about 96 ms higher median latency. The [research test](../Rust/atlas-dot/browser/research_smoke.py) saw about 56 ms lower median latency. Site responses, browser caches and host load vary. These short runs do not establish a general speedup. The input and frame delivery paths were unchanged. Measurements end at the worker and exclude model inference, the Mac connection, display latency and time to full page load.

## Atlas 0.46.0

Measured on 16 December 2026 with one 1024 × 768 Chromium desktop on the four-core Raspberry Pi 4. The new worker targets up to 60 frames per second while the page changes. It adjusts capture timing and preview quality using encoder time, the delay between sending a frame and receiving its decode acknowledgement, and the amount of data still in flight. Mac Atlas sends the latest decoded image straight to the visible layer. The browser can use up to 3.6 cores with a lower scheduling weight of 25 so other services take priority under contention.

### Frame delivery on the worker

[The benchmark](../Rust/atlas-dot/browser/fps_smoke.py) runs a CSS animation and then sends 60 wheel events per second in a temporary Chromium profile. Each workload gets one warm-up second followed by five measured seconds. The receiver validates each complete JPEG and acknowledges frames during page setup as well as measurement. Early trials that held acknowledgements during clipboard paste are excluded. One run used the previous worker in an isolated unit with its original CPU quota. Two runs used the installed update.

| Worker | Animation FPS | Animation p95 gap | Scroll FPS | Scroll p95 gap |
| --- | ---: | ---: | ---: | ---: |
| Previous | 20.6 | 76.7 ms | 11.0 | 156.2 ms |
| Installed, run 1 | 24.8 | 68.8 ms | 13.2 | 104.2 ms |
| Installed, run 2 | 21.8 | 82.6 ms | 13.4 | 120.7 ms |

The two installed runs averaged 23.3 FPS for animation and 13.3 FPS for scrolling. The scrolling gaps shortened on both runs. Animation timing varied. The benchmark ends at the worker socket, before WebSocket transport, Mac decoding and display. The [synthetic pacing test](../Rust/atlas-dot/browser/cadence_smoke.py) reached 60 FPS with simulated 3 ms capture and 9 ms acknowledgement delay. Real Chromium rendering and JPEG compression remain limiting factors.

The [tab switch test](../Rust/atlas-dot/browser/latency_smoke.py) measured 182.9 ms before and 139.1 ms after for the median of 14 ordinary switches. After bursts of 64 pointer moves, the median of ten switches rose from 101.5 to 138.6 ms. Cold start was 2.30 seconds before and 2.24 seconds after. These short samples show mixed results.

### Local routing

The [optional LAN route](../Rust/atlas-dot/lan/README.md) keeps the same TLS hostname and account authentication. It applies to the Dot browser stream on a paired Mac with MEN off. The connection uses MEN’s Dot lane when MEN is enabled.

For 40 pairs of HTTPS health checks, the Mac kept both connections open and alternated which route it queried first. The LAN median was 14.3 ms, compared with 19.65 ms on the public route. LAN was quicker in 27 pairs. The 95th percentile was 123.7 ms on LAN and 116.4 ms on the public route. These request timings include the service response. They do not predict input-to-display latency.

With the relay stopped, the Mac probe tried LAN and then public. With the relay available it used only LAN. Both probes used a dummy token and received the expected denial. The worker separately verified real Chromium navigation, manual takeover, native tab creation, typing and return of control. No personal session was used to measure an authenticated end-to-end stream.

## Atlas 0.39.0

Measured on 15 December 2026 with one 1024 × 768 Chromium desktop on the hosted four-core ARM worker. These timings stop at the worker. Network transit, the WebSocket gateway, Mac decoding and display time add to the delay you see.

### What changed

- Mac trackpad gestures accumulate into scroll steps. Pointer updates can merge while clicks and keyboard input keep their order.
- The worker samples again soon after a missed paint. It limits unacknowledged frames using measured delivery time and size.
- The worker checks immutable pixel buffers for changes and compresses BGRX directly with libturbojpeg when available. Pillow remains available on older installations.

### Results

| Measurement | Previous | Updated |
| --- | ---: | ---: |
| Mean changed-frame processing, synthetic solid colour | 35.04 ms | 21.13 ms |
| Median shortcut to changed frame, empty queue | 215 ms | 195 ms |
| Median shortcut after 64 pointer moves | 132 ms | 127 ms |
| First complete frame | 2.23 s | 2.19–2.59 s |

For the first row, 60 iterations on each path compared CRC, RGB conversion and JPEG encoding to a changed-buffer comparison and direct encoding at preview quality. The synthetic image tests compression overhead. It does not measure live scrolling.

For the browser rows, [latency_smoke.py](../Rust/atlas-dot/browser/latency_smoke.py) opened History and New Tab in a fresh temporary profile, then switched between them. Each sample ends on a changed JPEG carrying the destination title. One baseline run and three updated runs supplied 14 ordinary switches and 10 burst switches each. The table pools each set before taking its median. Cold start still takes seconds, and individual switches varied substantially. The first updated run was slower than the baseline for ordinary switches. These small samples do not establish a consistent end-to-end speedup.

| Run | First frame | Ordinary median | Burst median |
| --- | ---: | ---: | ---: |
| Previous | 2228 ms | 215 ms | 132 ms |
| Updated 1 | 2560 ms | 227 ms | 130 ms |
| Updated 2 | 2194 ms | 184 ms | 111 ms |
| Updated 3 | 2594 ms | 187 ms | 136 ms |

<details>
<summary>Individual switch times in milliseconds</summary>

```text
Previous
ordinary  1464.7 702.1 456.6 276 142.2 220.4 140.4 173.3 259.6 210 147.8 260.1 161.5 173.2
burst     127.2 84.4 133.1 130.7 119.7 146.8 185.8 130.8 136.5 193.8

Updated 1
ordinary  296.4 814 216.8 343.7 203.2 471.8 238.1 297.4 195.8 180.8 100 193.9 160.7 256.2
burst     288.7 127.8 158.2 92.2 170.8 122.7 131.3 98.1 152.6 116.1

Updated 2
ordinary  360.1 363.7 313.4 171.5 143.6 251.2 209.5 163 188.4 139 108.6 265.9 180.5 149.7
burst     103.9 156.8 171.1 106.2 106.9 130.2 153.4 115.5 94.4 97.9

Updated 3
ordinary  658.2 164.8 140.7 203.1 177.5 290.6 143 191.6 212.3 81.8 195.1 182.1 216.7 146.3
burst     95.3 77.8 146.3 198.8 66.7 171.8 125.7 56.3 152.4 165.2
```
</details>

The worker’s live desktop test also verified navigation to a public site, user takeover, keyboard entry in a native tab and return of control.
