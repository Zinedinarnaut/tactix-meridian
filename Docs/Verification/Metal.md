# Atlas 0.17.2 on Apple M4

Measured on 12 December 2026 on a 16 GB Apple M4 Mac with macOS 26.6.2 and a 2× display. The Mac builds used the same Chromium 156.0.8078.96 runtime and Rust search library. The tests used synthetic pages and artwork. No real profile or account was needed.

## What changed

Chromium already used the M4's Metal renderer. A WebGL 2 readback reproduced the expected color and WebGPU correctly computed all 256 test values on a hardware adapter in both builds. The renderer reported `ANGLE Metal Renderer: Apple M4`. No Chromium GPU flags or device checks changed.

The Mac interface now runs a Metal compute pass when an animated profile picture or decoration benefits from shrinking. It samples a centered square, weights partial pixels and preserves premultiplied alpha. A background queue prepares the frames in batches for the actual display scale. Core Animation plays the clip using [discrete keyframe timing](https://developer.apple.com/documentation/quartzcore/cakeyframeanimation/keytimes). The view pauses when hidden and drops the animation on replacement or teardown. Hardware acceleration off, unsupported hardware, errors and clips outside the size budget use the original decoded frames. Reduce Motion and Play Animated Images still control playback.

## Playback measurements

| Generated 60-frame clip | Playback pixels per frame | Unpadded frame bytes before → after | Median preparation | GPU time within preparation |
| --- | --- | --- | ---: | ---: |
| Decoration | 192² → 70² | 8,847,360 → 1,176,000 | 1.98 ms | 0.57 ms |
| Profile picture | 256² → 58² | 15,728,640 → 807,360 | 2.36 ms | 0.62 ms |

The optimized build ran one warmup and 15 measured preparations per clip. The times exclude first-use shader compilation, image decoding and disk access. The smaller playback frames represent 87% and 95% less pixel data respectively. The original artwork and decoded thumbnails remain available for previews. These figures do not measure total browser memory.

| Isolated animated view | Atlas 0.17.1 median | Atlas 0.17.2 median |
| --- | ---: | ---: |
| Main run-loop wakes per second | 99.74 | 0.33 |
| Test process CPU time per second | 33.46 ms | 0.18 ms |

The same AppKit harness ran each release's playback view four times in alternating pairs. It displayed a 29 pt profile picture at 20 fps and a 35 pt decoration at 60 fps. It verified that both were moving before observing the main run loop for approximately three seconds per run. The timer ending the sample accounts for one wake. The new runs ranged from 0.32 to 9.76 wakes per second. CPU time covers the view's host process and excludes work in WindowServer, the GPU and other apps. The change reflects moving playback off per-frame app timers as well as smaller frame surfaces. This test cannot predict whole-browser battery life.

## New tab timing

A separate Chromium scheduling change requests one coalesced turn after browser creation. This lets the first navigation proceed when the external event scheduler would otherwise be waiting for its next deadline. The tab fade and idle timer are unchanged.

| Metric | 0.17.1 | 0.17.2 |
| --- | ---: | ---: |
| New tab request to first contentful paint | 204.6 ms | 61.2 ms |
| Child navigation start to first response byte | 160.2 ms | 18.5 ms |
| Close to previous tab's first visible frame callback | 19.3 ms | 21.2 ms |
| Median of scrolling runs' 95th-percentile frame interval | 9.0 ms | 9.0 ms |

Each of six complete pairs opened four cached same-origin pages per version using `window.open`, giving 24 observations per version. The order alternated. Median time to first contentful paint fell by 70%. Returning to the parent took 1.9 ms longer in this sample. The scrolling interval was unchanged. The test does not establish an improvement for empty tabs, arbitrary websites, downloads or network speed.

A separate graphics workload ran throughout the accepted trials, with the same process present across both halves of each pair. Its intensity varied. Incomplete attempts and changes of workload were discarded. One otherwise complete pair was excluded because a covered window delayed a return by 15.7 seconds. Subsequent test windows were offset to remain visible. The excluded pair is retained separately in the samples.

## Verification

The Mac test suite passed, along with the five optimized Metal tests and 61 Chromium integration checks. The live AppKit test observed all three distinct frames on both the Metal and original-size paths. It also checked occlusion, hiding and resuming, accessibility settings, stale image cancellation, finite playback and cleanup. Color checks compared each channel against an independent floating-point reference within one level out of 255 on portrait, landscape and square images.

See [the test commands](../../script/benchmark/README.md#native-artwork-metal-and-initial-tab-paint) and [recorded measurements](Metal-samples.json).
