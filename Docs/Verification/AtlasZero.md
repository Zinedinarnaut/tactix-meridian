# Atlas Zero routing benchmark

This report covers the original load-only tuner. See [Atlas Zero in 0.43.0](AtlasZero43.md) for the ARM64 interpreter and packet loss results.

Atlas 0.42.0 · 15 December 2026 · Rust 1.98.0 release builds · ARM64 macOS and Linux

## How much extra delay did MEN choose?

In the deterministic three-route simulation, the mean time above the fastest available route fell by **19.9%**. This is a reduction of 144 µs in avoidable delay per decision in this particular workload. The largest improvement came from the agent lane. The two ARM machines made the same choices about which windows to update and returned the same aggregate delays.

| Traffic | Default excess delay | Adaptive excess delay | Changes accepted |
| --- | ---: | ---: | ---: |
| Browser | 469.12 µs | 469.12 µs | 0 of 8 |
| Dot | 1,232.80 µs | 1,232.80 µs | 0 of 8 |
| Agents | 489.56 µs | 96.79 µs | 5 of 8 |
| Services | 692.60 µs | 510.73 µs | 2 of 8 |
| **Equally weighted mean** | **721.02 µs** | **577.36 µs** | **7 of 32** |

The [replay generator](../../Rust/atlas-men/src/benchmark.rs) gives each lane eight queueing conditions. Each starts from the default weight. The [optimiser](../../Rust/atlas-men/src/optimizer.rs) fits on 40 observations, validates on the next 20, then faces 256 unseen cases. The table covers only those 8,192 test cases. For each case we subtract the best of the three simulated times from the time of the selected route. The generator uses a linear congestion cost plus loss and jitter. Real networks can have different behaviour, particularly if a small probe predicts page load time poorly.

## Time per operation

| ARM64 host | Default selection | Adaptive selection | Candidate search and verification per window |
| --- | ---: | ---: | ---: |
| Apple M4 | 1.04 ns | 0.96 ns | 1.22 µs |
| Raspberry Pi 4 Model B | 12.41 ns | 11.22 ns | 14.28 µs |

Values are medians of five runs per host. Each selection run takes the median of 11 trials alternating the order of the two implementations. Each trial traverses the test cases 32 times. These are throughput timings for scoring three precomputed metric tuples and selecting the lowest. The two implementations look up weights differently. The small timing differences can vary with compiler and system load. Gathering metrics, locking, publication, DNS, QUIC and web requests are outside the timed selection loop. The last column measures the mean proposal cost across 32 windows per run.

## Live check through the paired gateway

| Gateway | Mac client | HTTPS successes | Median | 95th percentile |
| --- | --- | ---: | ---: | ---: |
| Original | Atlas 0.41.0 | 20/20 | 180.79 ms | 264.24 ms |
| Original | Atlas 0.42.0 candidate | 20/20 | 176.41 ms | 288.70 ms |
| Updated | Atlas 0.41.0 | 20/20 | 127.54 ms | 218.64 ms |
| Updated | Atlas 0.42.0 final helper | 20/20 | 131.67 ms | 284.39 ms |

Two temporary clients used the same single gateway and the Atlas health endpoint on the services lane. Each round started with two warm-ups per client, then alternated which version went first over 20 pairs. Every fresh curl request completed CONNECT, validated TLS and returned HTTP 200. The time is curl's total transfer time. The 95th percentile uses nearest rank.

Compare clients within a round. Network conditions and machine load varied between rounds. The second round used the final saturation check and an updated gateway. The new client was faster in 11 of 20 pairs in the first round and 7 of 20 in the second. Its 95th percentile was higher in both. This small sample provides **no evidence of a consistent live speedup**. There was only one possible path, so the optimiser could not switch routes. The daily MEN preference stayed off.

## Repeat the offline comparison

Send `/men benchmark` in Dot or run these commands at the repository root. The standalone replay needs no pairing, model key or network traffic once Cargo dependencies are available.

```sh
cargo test --locked --release --manifest-path Rust/atlas-zero/Cargo.toml
cargo test --locked --release --manifest-path Rust/atlas-men/Cargo.toml
cargo build --locked --release --manifest-path Rust/atlas-men/Cargo.toml
for run in 1 2 3 4 5
do
  Rust/atlas-men/target/release/atlas-men benchmark
done
```

On macOS, add `-- --include-ignored` to the first test command to compare the four instruction words with Apple's assembler. The [port notes](../../Rust/atlas-zero/README.md) describe the upstream code and the exact ARM64 subset. [MEN setup](../MEN.md) covers live tuning and reset.
