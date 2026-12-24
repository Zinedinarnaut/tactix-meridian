# Atlas Zero on ARM64

Atlas 0.43.0 · 15 December 2026 · Apple M4 on macOS and Raspberry Pi 4 on Linux · Rust 1.98.0 release builds

## What changes for MEN

The original replay produced the same route choices in aggregate as [0.42.0](AtlasZero.md). The new loss test measures when the second parameter makes a difference. In both replays the Mac and Pi reported identical excess delays and accepted the same number of updates. Each table entry measures **extra time above the fastest of three simulated routes**. These percentages apply only to that extra delay. One eligible gateway gives the live client no choice between routes.

| Replay | Default delay above best | Tuned delay above best | Reduction | Changes accepted |
| --- | ---: | ---: | ---: | ---: |
| Original load replay | 721.02 µs | 577.36 µs | 19.9% | 7 of 32 |
| Equal load with varying packet loss | 146.45 µs | 87.29 µs | 40.4% | 6 of 32 |

The [deterministic generator](../../Rust/atlas-men/src/benchmark.rs) starts each window at the lane default. Each replay uses four lanes with eight scenarios per lane. The [optimiser](../../Rust/atlas-men/src/optimizer.rs) fits on 40 observations, checks the winner on 20 more and then scores 256 fresh cases. This produces 8,192 unseen cases per replay. In the original replay only the agent and services lanes improved. The second replay fixes stream count across routes within each decision. Varying the cost of packet loss across scenarios lets the new policy adjust where the old stream weight alone cannot change the ranking.

## Runtime cost

| ARM64 host | Default choice (ns) | Adaptive choice (ns) | Fit and verify a window (µs) |
| --- | ---: | ---: | ---: |
| Apple M4 | 1.42 | 1.46 | 9.50 |
| Raspberry Pi 4 | 17.20 | 19.64 | 65.79 |

These are medians of five invocations per machine. Each selection time is based on 11 trials, with 32 passes through the original replay per trial. It covers scoring three precomputed metric sets and choosing a route. The final column averages proposal time over 32 windows within each invocation. It runs separately from the request path.

A second M4 comparison used six alternating pairs of the signed helpers on the original workload. The more general verification and larger search have a measurable cost. Time per selection stayed close to one nanosecond on this machine. Scheduling, clock frequency and compiler optimisations can affect these very small numbers.

| Mac release | Adaptive choice | Fit and verify a window |
| --- | ---: | ---: |
| 0.42.0 | 0.94 ns | 1.14 µs |
| 0.43.0 | 1.12 ns | 6.83 µs |

## Interpreter and compiled evaluator

The [program benchmark](../../Rust/atlas-zero/BENCHMARK.md) checks both implementations against reference arithmetic before timing them. Each value is the median of seven warm trials. The specialised Rust evaluator handles live scoring once Atlas verifies a route program. The interpreter supports general edits and independent comparisons during verification.

| Operation | M4 | Pi 4 |
| --- | ---: | ---: |
| Verify seven instructions | 139.40 ns | 763.01 ns |
| Verify MEN policy including evaluator checks | 188.95 ns | 1,200.49 ns |
| Interpret one score | 7.77 ns | 105.99 ns |
| Compute one score in compiled Rust | 1.05 ns | 12.14 ns |
| Interpret sum of 64 bytes | 505.33 ns | 2,920.19 ns |
| Interpret sum of 4,096 bytes | 31,304.96 ns | 180,123.79 ns |
| Interpret FNV-1a over 4,096 bytes | 33,123.29 ns | 212,679.65 ns |

These CPU timings exclude network transit, DNS, encryption, page rendering, disk I/O and browser startup. They cannot establish a browsing speedup.

## Repeat locally

From the repository root, with the locked dependencies cached, run

```sh
(cd Rust/atlas-men && cargo run --quiet --release --offline --locked -- benchmark)
(cd Rust/atlas-zero && cargo run --quiet --release --offline --locked --no-default-features --example benchmark)
```

The first comparison is also available in Dot with `/men benchmark`. Both benchmarks work offline and leave the live policy unchanged.
