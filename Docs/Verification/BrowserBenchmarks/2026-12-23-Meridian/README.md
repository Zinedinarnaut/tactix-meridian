# TACTIX Meridian 0.49.2 and Chrome on macOS 27.4

[Open the interactive report](TACTIX-Meridian-vs-Chrome.html) or download the [individual runs](TACTIX-Meridian-vs-Chrome.csv) and [before and after comparison](Then-and-now.csv).

On the 16 GB Apple M4, Meridian started 244 ms sooner than [Atlas 0.49.1](../2026-12-23/standard.json) and 46 ms sooner than Chrome. Opening a link in a new tab took 14 ms less than Chrome. Chrome returned to the parent tab 12 ms sooner and used 367 MiB less memory with five tabs.

| Median | Atlas 0.49.1 | Meridian 0.49.2 | Chrome 159.0.8154.113 |
| --- | ---: | ---: | ---: |
| Launch to first content | 775.68 ms | 532.01 ms | 578.35 ms |
| Scroll callback interval, 95th percentile | 18.85 ms | 9.80 ms | 8.75 ms |
| Link in new tab to first content | 34.75 ms | 37.03 ms | 51.30 ms |
| Return to original tab | 15.28 ms | 17.58 ms | 5.60 ms |
| One tab | 416.3 MiB | 430.4 MiB | 307.2 MiB |
| Five tabs | 851.5 MiB | 893.4 MiB | 526.7 MiB |

The Metal presenter uses two drawables, and the browser service releases spare transfer buffers while idle. The whole browser still used 4.9% more memory at the five-tab checkpoint than the previous release. In [two extra runs per browser](diagnostics.json), eight seconds later the medians were 822 MiB for Meridian and 478 MiB for Chrome. The [previous extra runs](../2026-12-23/diagnostics.json) measured 829 MiB for Atlas. The small sample cannot establish an idle memory advantage.

## Method

Eight pairs alternated launch order on battery power with Low Power Mode off. A calibration mismatch of one CSS pixel prompted a complete rerun. Both browsers used 1380 × 784 at 2× for the reported set and all 16 launches passed validation. The earlier 0.49.1 comparison used 1380 × 785 for both browsers. Each launch used a fresh profile and generated local pages, with the system file cache warm. The timed Meridian build had the same startup and rendering changes as the release. A final copy edit changed the profile banner and Private Home labels.

Scroll timing measures 60 animation callback intervals per run. It cannot measure physical display frames or input latency. Memory is the combined physical footprint of the test app, its browser service where applicable and their children. The [graphics tests](metal.json) verified WebGL output and WebGPU computation using Metal.

See the [benchmark instructions](../../../../script/benchmark/README.md). To recompute the figures, run this command from the repository root.

```sh
python3 -B script/benchmark/verify.py Docs/Verification/BrowserBenchmarks/2026-12-23-Meridian/standard.json
```

The raw event logs retain the original browser key for compatibility with earlier measurements.
