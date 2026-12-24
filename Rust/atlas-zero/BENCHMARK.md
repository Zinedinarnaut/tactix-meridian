# Atlas Zero CPU benchmark

Run from `Rust/atlas-zero` with the locked dependencies available locally. Cargo emits a single JSON object on standard output when the checks succeed.

```sh
cargo run --quiet --offline --locked --release --no-default-features --example benchmark
cargo clippy --offline --locked --release --no-default-features --example benchmark -- -D warnings
```

For comparisons, keep the machine idle, use the same compiler and build flags, record the host and power mode, and repeat the process. To time just the executable, build it first with `cargo build --offline --locked --release --no-default-features --example benchmark`, then run `target/release/examples/benchmark` under the selected Cargo target directory.

## What the rows measure

| Operation | Workload |
| --- | --- |
| `byte_sum` | A 36-byte [program](PROGRAM.md) sums unsigned bytes, costing four fixed instructions plus five per byte. |
| `fnv1a64` | A 60-byte program computes a 64-bit FNV-1a checksum in 9 + 6 × input length instructions. |
| `route` | Both paths use the same 28-byte, seven-instruction scoring function with stream weight 1200 and loss factor 7/4. The result is RTT + 1200 × active streams + floor(7 × loss / 4), with wrapping 64-bit arithmetic before the shift. |

Each result reports the median elapsed nanoseconds per operation across seven timed batches, plus the batch size. The `image_bytes` field identifies the matching A64 fixture, including for its Rust reference. `input_bytes` applies only to byte reductions and is null for scalar and verification rows.

* `verify_vm` measures `Program::verify` and disposal of the newly verified program. Verification depends on image bytes alone. Each measured operation verifies one image, independent of the eventual input length.
* `verify_specialised` measures `RouteProgram::verify`, including its additional policy checks and evaluator comparisons.
* `vm` evaluates a previously verified program in the interpreter. `rust` performs the corresponding byte reduction directly in compiled Rust. `specialised` uses the compiled Rust implementation of a previously verified route.
* Byte workloads cycle through 16 deterministic buffers, using 64 and 4096 bytes from each. Scalar runs cycle through 256 synthetic input triples. Before timing, both reductions and both scalar evaluators must match Rust reference arithmetic. Scalar preflight additionally checks zeroes and overflowing values.

The [harness](examples/benchmark.rs) warms each case and sizes its batches independently toward 12 ms. It rotates case order and alternates direction between rounds. Each batch uses one monotonic clock interval. Inputs, verified program references and results pass through `std::hint::black_box`. Loop overhead, selection of inputs, and compiler barriers remain in the timings. Very small measurements include a substantial share of that overhead.

The timings describe hot CPU work. They exclude network transit, route selection across candidates, storage, browser activity and optimizer training. Program bytes remain data. General VM performance does not measure native execution of those bytes.
