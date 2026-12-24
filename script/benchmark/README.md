# Local TACTIX Meridian and Chrome benchmark

The macOS test launches each browser in the foreground, one at a time. Allow about four minutes for eight pairs. Keep the Mac awake and leave test windows visible. The workload uses generated data served from a random loopback port. No websites, passwords or saved browsing are needed.

## Reproduce on the Mac

Use the release checkout with its existing `dist/TACTIX Meridian.app`, matching CEF, Swift release dependencies, Apple Silicon, the 2× display and Google Chrome in /Applications. From the project root, choose a new result filename for a new experiment.

```sh
script/benchmark/build.sh
python3 -B script/benchmark/bench.py .private/bench/trials.json --pairs 8
python3 -B script/benchmark/verify.py .private/bench/trials.json
python3 -B script/benchmark/report.py .private/bench/trials.json .private/bench/trials.html
```

A partial result file resumes on the same day, machine and versions. Each pair alternates the first browser. The launcher gives each instance a fresh profile and isolates the TACTIX Meridian library under a temporary home. It closes only the new process that macOS returned, after checking the PID and executable. The usual apps and their saved profiles remain separate. The runner waits out the other known local GPU benchmark, rejects overlaps and retries incomplete pairs. Repeated failures stop the run for investigation.

The TACTIX Meridian benchmark builds an optimized Swift interface linked to the release Chromium bridge and packages a dedicated Chromium XPC service for disposable profiles. It has a unique bundle identifier, an ephemeral vault key, and no update or account endpoint. Both browsers receive the same synthetic tab, first-run, background-network and Chromium test-keyring options. Startup therefore measures a clean test profile under warmed OS caches. The normal first-run wizard, saved session restore, personal extensions, accounts and network sign-in are outside this experiment.

## Reading the measurements

- The initial OS launch request is timed against the document’s first contentful paint. Subsequent page timings use the browser's navigation and paint entries. Load completion can precede the first visible paint.
- A twelve-image page uses generated PNG payloads, with uncached HTML and cacheable resources. The test verifies all images transferred on the first visit and all twelve were cached on each of three repeat visits. Results describe these local pages and can differ from browsing over the internet.
- The JavaScript, JSON, DOM and canvas tasks each run two warm-ups and five timed batches per launch. The program takes their medians. The scrolling test records 60 animation-frame intervals during a scripted scroll. These callback times do not measure hardware scan-out or physical input latency.
- Four same-origin child pages open in sequence. The opener measures to the child's first contentful paint. The child then closes, and the previous tab reports the next visible animation callback. The test checks that the previous page was hidden at least once. The result is a proxy for switching via tab close. Each launch reports the median of the four opens and four returns.
- Memory uses macOS `ri_phys_footprint` for the browser PID and its descendants at one and five pages. TACTIX Meridian also includes its separately launched benchmark XPC service and the descendants of that service. Three sampling attempts are made 100 ms apart, with the first about 1.6 seconds after the page reports its load. If a PID exits during the sample, that sample is skipped. Related pages can share browser processes. Unrelated system services and the regular TACTIX Meridian session are excluded.

The output contains measurements for the synthetic fixture only. Inspect each expandable row to see paired results, medians and ranges.

## Optional separate graphics-load comparison

The `--loaded` flag records a supplemental run only if the known graphics benchmark is already active. The runner does not launch, pause or terminate that workload. Each accepted pair must observe the same graphics process throughout both browser trials. Its intensity is uncontrolled. Keep this data in a second file. These commands produce a report with a results switcher and a CSV of both conditions.

```sh
python3 -B script/benchmark/bench.py .private/bench/graphics.json --loaded --pairs 8
python3 -B script/benchmark/verify.py .private/bench/graphics.json
python3 -B script/benchmark/report.py .private/bench/trials.json .private/bench/comparison.html --loaded .private/bench/graphics.json --csv .private/bench/comparison.csv
```

## Native artwork, Metal and initial tab paint

Run from the project root on an Apple silicon Mac with an unlocked Retina desktop. The native check uses a small nonactivating panel with generated graphics. It runs with hardware acceleration enabled and disabled using process arguments. The optional measurement counts main run-loop wakes and process CPU time while two synthetic animations play. The Swift tests also compare Metal output with a floating-point reference.

```sh
ATLAS_METAL_BENCHMARK=1 ./script/atlas_swift.sh test -c release --filter MetalAvatarTests
./script/benchmark/check_playback.sh --measure
./script/atlas_swift.sh build -c release --product Atlas
./script/benchmark/build.sh
python3 -B script/benchmark/metal.py
```

The isolated browser draws and reads a WebGL pixel, checks the Metal renderer name, and verifies all 256 results from a WebGPU compute pass. It expects a hardware adapter. The browser's default GPU selection and hardware fallback policy stay in place.

For a before/after comparison, preserve the previous **benchmark** app before changing the code, rebuild the optimized target and temporary app, then run the comparison. Give both runs the same screen and keep their windows visible. Use new filenames each time.

```sh
cp -cR ".private/bench/Benchmark Atlas.app" ".private/bench/Baseline.app"
# After changing the source
./script/atlas_swift.sh build -c release --product Atlas
./script/benchmark/build.sh
python3 -B script/benchmark/compare_tabs.py ".private/bench/Baseline.app" .private/bench/tabs.json --pairs 4
```

The runner checks for the benchmark bundle identifier before starting either executable. It alternates launch order, requires fresh profiles and validates visibility, asset counts and caching. It discards a pair on timeout or a change of the tracked background graphics process and records the reason. The tab measurement starts before a page calls `window.open` and ends at first contentful paint. Ordinary address-bar navigations and empty tabs are different operations.

The benchmark keeps the original `Atlas` data key to support comparisons with earlier releases. Reports use the product name recorded for each run.
