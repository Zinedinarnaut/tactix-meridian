# AArch64 programs in Zero

`atlas_zero::program::Program` verifies and interprets a small integer subset of AArch64. Programs can compute scalar functions or reduce a read-only input to a 64-bit result. For example, the [fixtures](tests/program.rs) include an FNV-1a checksum and both MEN scoring functions. A successful verification establishes the instruction and resource constraints below. The caller still needs to test whether the result is correct for its application. MEN separately restricts which routing programs it accepts.

## Try a byte sum

This 36-byte image returns the sum of all input bytes. Only the hex bytes between the offset and the comment encode the program. `Program::disassemble()` produces the same kind of view, which `atlas_zero::parse_hex` can read back.

```text
0000: 03 00 80 d2 ; movz x3, #0
0004: c1 00 00 b4 ; cbz x1, 0x001c
0008: 04 68 62 38 ; ldrb w4, [x0, x2]
000c: 63 00 04 8b ; add x3, x3, x4
0010: 42 04 00 91 ; add x2, x2, #1
0014: 5f 00 01 eb ; cmp x2, x1
0018: 83 ff ff 54 ; b.lo 0x0008
001c: e0 03 03 aa ; orr x0, xzr, x3
0020: c0 03 5f d6 ; ret
```

```rust
use atlas_zero::{parse_hex, program::Program};

let image = parse_hex(
    "030080d2 c10000b4 04686238 6300048b 42040091 5f0001eb 83ffff54 e00303aa c0035fd6",
    128,
).unwrap();
let sum = Program::verify(&image).unwrap();
assert_eq!(sum.run(&[], 4).unwrap(), 0);
assert_eq!(sum.run(&[1, 2, 255], 19).unwrap(), 258);
assert_eq!(sum.run(&[1, 2, 255], 18).unwrap_err(), "step-limit");
```

The sum costs four instructions plus five per byte. Replacing the word at byte offset 12 with `63 00 04 ca` changes the reduction to XOR. The same three bytes now yield 252.

## Machine contract

| Rule | Behaviour |
| --- | --- |
| Image | 1–32 consecutive little-endian 32-bit instructions, at most 128 bytes. Execution starts at offset zero. The only return is a final `RET X30`, which ends interpretation with the value of X0. |
| Byte entry | `run(input, max_steps)` sets X0 to the abstract input base 0, X1 to the byte length and X2 to index 0. The input limit is 4096 bytes. No host address enters the interpreter. |
| Scalar entry | `run_registers([a, b, c], max_steps)` sets X0, X1 and X2 to the supplied unsigned values. Only straight-line programs qualify. |
| Registers | X0–X15 are available. A register must be defined on all paths before use. XZR reads as zero in register operand positions that encode it. SP, nonvolatile and special registers are excluded. |
| Arithmetic | Unsigned 64-bit values wrap modulo 2⁶⁴. `UDIV` truncates and returns zero on a zero divisor. `LDRB` zero-extends one byte. |
| Budget | Every executed instruction costs one step, including both branch forms and the return. Exhaustion returns `step-limit`. Even an unlimited caller budget permits at most 122,882 instructions under these image and input caps. |

For a scalar example, `20000091c0035fd6` returns X1 in two instructions. Calling `run` on this image returns the input length. Calling `run_registers([5, 17, 2], 2)` returns 17.

## Allowed instructions and control flow

The straight-line vocabulary includes `MOVZ` and `MOVK` with 16-bit lanes, unshifted register `ADD`, `SUB`, `AND`, `ORR`, `EOR`, unshifted 12-bit immediate `ADD` and `SUB`, immediate `LSL` and `LSR` aliases of `UBFM`, `MADD` and `UDIV`. Register `MOV` and `MUL` work through `ORR` and `MADD` with XZR.

A program may use one counted loop. After an optional prefix, `CBZ X1, exit` must jump past the complete loop on empty input. The body begins immediately after that branch and contains exactly one `LDRB Wd, [X0, X2]`. The final three loop instructions must be `ADD X2, X2, #1`, `CMP X2, X1` and `B.LO` back to the first body instruction. The exit is the next instruction. The prefix and body can write only X3–X15, so the index increases exactly once per byte and the base and length remain fixed. The suffix may use only values defined even when the loop is skipped. The VM rechecks the input bounds independently on every load.

No stores, calls, other branches, system instructions or trailing data are accepted. Both [decoders](src/program/decode.rs) must agree on every instruction and all operands. The [control-flow checks](src/program/check.rs) run before any interpretation. The [safe Rust VM](src/program.rs) never maps program bytes as executable memory.

## Provenance and checks

Meridian adapts the control-flow, counted-loop and decoder cross-check approach in [Vercel Labs zerolang at 02fe899](https://github.com/vercel-labs/zerolang/tree/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc/src/verify) under [Apache 2.0](LICENSE). The A64 byte patterns, fixed three-block proof and interpreter are specific to Meridian.

Run the portable checks from the crate directory. The additional macOS test assembles fixed developer fixtures with Apple Clang and compares the resulting words with the reference images. It never executes the object.

```sh
cargo test --locked --offline --no-default-features --lib --test program
# macOS with Apple Clang and otool
cargo test --locked --offline --no-default-features --test program -- --include-ignored
```
