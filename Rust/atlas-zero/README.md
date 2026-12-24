# Zero

Zero is a Rust port of the Zerolang edit and verification workflow for a bounded subset of ARM64. It runs on macOS and Linux. The standalone tool lets you inspect a program, edit its bytes, check it against examples, and restore earlier revisions. MEN uses a smaller profile to score eligible routes.

## Try it

Run from this directory. Meridian also ships the CLI in `TACTIX Meridian.app/Contents/Helpers/atlas-zero`.

```sh
cargo build --release --locked
zero=./target/release/atlas-zero
"$zero" route 150 6 | "$zero" verify
"$zero" route 150 6 | "$zero" scalar 2000 6 101
```

The second pipeline prints `3051`. Six active streams add 900 µs. The loss penalty of 101 µs is scaled by 6/4 and rounded down to 151 µs. These commands leave the running browser alone.

- [Programming guide](PROGRAM.md) covers the instructions, input limits, byte sum and checksum examples.
- [Project guide](PROJECTS.md) covers public, regression and held-out suites, authenticated history, concurrent edits and rollback.
- [CPU benchmark](BENCHMARK.md) explains how to compare the interpreter and compiled Rust evaluators.

## Execution and routing

The interpreter accepts 1–32 little-endian A64 instructions. Two decoders must agree. Scalar programs use three unsigned input registers. A counted loop can read up to 4 KiB of input. The CLI allows up to 65,536 steps. The interpreter has no system calls, writes to host memory or executable mappings for user bytes. Upstream x86-64 images, ELF loading and native guest execution are outside this ARM64 profile.

MEN accepts exactly seven instructions. Only the immediates of the two `MOVZ` words at byte offsets 0 and 8 may vary. Load is 1–6000 µs per stream. Loss is 2–8 quarters, initially 4. MEN narrows load to a range for each lane. The verifier checks the fixed bytes, decodes the whole program and compares the interpreter with the compiled scoring function before use. Requests use the compiled function.

```text
score = rtt + active_streams * load + ((loss_penalty * loss_quarters) >> 2)
```

Arithmetic wraps at 64 bits. The lower score wins among eligible routes. A verified program can still make poor choices. [MEN](../../Docs/MEN.md) tests proposed changes against separate data. A standalone project cannot install a routing program. The legacy 16-byte `Leaf` API and CLI commands remain available for compatibility.

## Port provenance

Adapted under [Apache 2.0](LICENSE) from [Vercel Labs zerolang, commit 02fe89970ffa63fda55ab255afe9c7d84c7cb7dc](https://github.com/vercel-labs/zerolang/tree/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc). [NOTICE](NOTICE) records the changes.

| Upstream source | Rust implementation |
| --- | --- |
| [parse-hex.ts](https://github.com/vercel-labs/zerolang/blob/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc/src/verify/parse-hex.ts) and [bytes.ts](https://github.com/vercel-labs/zerolang/blob/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc/src/verify/bytes.ts) | [src/hex.rs](src/hex.rs) ports hex parsing, comment stripping, decorative offsets and hex rendering. Program views are capped at 64 KiB of text and 128 bytes of instructions. Legacy views accept 4 KiB of text for one 16-byte leaf. |
| [commands.ts, editCommand](https://github.com/vercel-labs/zerolang/blob/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc/src/cli/commands.ts#L668-L731) | [Leaf::replace](src/lib.rs) ports the stale base, capacity, expected byte, outside-span and complete re-verification checks. Base comparison uses all image bytes. |
| [verify.test.ts](https://github.com/vercel-labs/zerolang/blob/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc/test/verify.test.ts#L608-L629) | [tests/leaf.rs](tests/leaf.rs) ports parser examples for the A64 profile. |

The [project store](src/project.rs) and [storage code](src/project/storage.rs) adapt the upstream workflow to a local evaluator. See [the trust boundary](PROJECTS.md#editing-and-storage). The ARM64 verifier, interpreter and MEN scorer are specific to Meridian.

## Verify locally

Run from this directory.

```sh
cargo test --locked --offline
cargo clippy --locked --offline --all-targets -- -D warnings
# On macOS with Apple Clang and otool, run the assembler comparison too.
cargo test --locked --offline -- --include-ignored
```

The legacy leaf suite exhausts all 65,536 immediate values, including the 6,000 accepted weights, and checks all 112 single-bit changes outside the immediate. It compares arithmetic with an independent wide-integer calculation. The optional test assembles ten static cases, including MEN's initial lane weights and field boundaries. It compares the resulting text section with `Leaf::new` and never executes an object.
