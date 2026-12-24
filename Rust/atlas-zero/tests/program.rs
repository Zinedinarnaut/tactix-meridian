// SPDX-License-Identifier: Apache-2.0
use atlas_zero::{Leaf, parse_hex, program::Program};

const RET: u32 = 0xd65f03c0;
const SUM: [u32; 9] = [
    0xd2800003, 0xb40000c1, 0x38626804, 0x8b040063, 0x91000442, 0xeb01005f, 0x54ffff83, 0xaa0303e0,
    RET,
];
const FNV1A: [u32; 15] = [
    0xd28464a3, 0xf2b08443, 0xf2d39c83, 0xf2f97e43, 0xd2803665, 0xf2c02005, 0xb40000e1, 0x38626804,
    0xca040063, 0x9b057c63, 0x91000442, 0xeb01005f, 0x54ffff63, 0xaa0303e0, RET,
];
const POLICY: [u32; 7] = [
    0xd2809603, 0x9b030020, 0xd2800084, 0x9b047c42, 0xd342fc42, 0x8b020000, RET,
];
const ALU: [u32; 12] = [
    0xd2ffffef, 0xf2a01fef, 0x8a0f000c, 0xaa02002d, 0xca0d018e, 0xd13ffdc0, 0x913ffc00, 0xcb020000,
    0xd37be800, 0xd343fc00, 0x9ac10800, RET,
];

fn bytes(words: &[u32]) -> Vec<u8> {
    words.iter().flat_map(|w| w.to_le_bytes()).collect()
}

fn verify(words: &[u32]) -> Result<Program, String> {
    Program::verify(&bytes(words))
}

#[test]
fn checksum_folds_have_exact_bounded_cost_and_zero_case() {
    let sum = verify(&SUM).unwrap();
    let mut xor = SUM;
    xor[3] = 0xca040063; // eor x3, x3, x4
    let xor = verify(&xor).unwrap();
    for n in [0, 1, 2, 3, 127, 256, 4095, 4096] {
        let input: Vec<u8> = (0..n).map(|i| (i * 71 + 237) as u8).collect();
        let steps = 4 + n * 5;
        let expected = input.iter().map(|&b| u64::from(b)).sum::<u64>();
        assert_eq!(sum.run(&input, steps).unwrap(), expected);
        assert_eq!(sum.run(&input, steps - 1).unwrap_err(), "step-limit");
        assert_eq!(
            xor.run(&input, u64::MAX).unwrap(),
            u64::from(input.iter().fold(0u8, |acc, b| acc ^ b))
        );
    }
    assert_eq!(
        sum.run(&[0; 4097], u64::MAX).unwrap_err(),
        "input-too-large"
    );
    assert_eq!(
        sum.run_registers([0; 3], u64::MAX).unwrap_err(),
        "byte-input-required"
    );
}

#[test]
fn fnv1a_uses_wide_constants_and_wrapping_loop_arithmetic() {
    let hash = verify(&FNV1A).unwrap();
    for (input, expected) in [
        (&b""[..], 0xcbf29ce484222325),
        (b"a", 0xaf63dc4c8601ec8c),
        (b"foobar", 0x85944171f73967e8),
    ] {
        let steps = 9 + 6 * input.len() as u64;
        assert_eq!(hash.run(input, steps).unwrap(), expected);
        assert_eq!(hash.run(input, steps - 1).unwrap_err(), "step-limit");
    }
}

#[test]
fn scalar_entry_points_match_both_routing_profiles() {
    let trial = verify(&POLICY).unwrap();
    assert_eq!(trial.run_registers([0; 3], 6).unwrap_err(), "step-limit");
    for [rtt, active, loss] in [[0, 0, 0], [713, 17, 19], [16384, 55, 1024], [u64::MAX; 3]] {
        let args = [rtt, active, loss];
        for weight in [1, 1200, 6000] {
            let leaf = Leaf::new(weight).unwrap();
            let prog = Program::verify(leaf.bytes()).unwrap();
            assert_eq!(
                prog.run_registers(args, 4).unwrap(),
                leaf.evaluate(rtt, active, loss)
            );
        }
        for q in 2..=8u64 {
            let mut policy = POLICY;
            policy[2] = 0xd2800004 | ((q as u32) << 5);
            let result = verify(&policy).unwrap().run_registers(args, 7).unwrap();
            assert_eq!(
                result,
                rtt.wrapping_add(active.wrapping_mul(1200))
                    .wrapping_add(loss.wrapping_mul(q) >> 2)
            );
        }
    }
}

#[test]
fn data_processing_and_disassembly_round_trip() {
    let program = verify(&ALU).unwrap();
    for [a, b, c] in [
        [u64::MAX, 3, 7],
        [10, 0, 21],
        [0, 1, 2],
        [0, 2, 3],
        [0x0000_0000_00ff_1111, 9, 16],
    ] {
        let v = (a & 0xffff_0000_00ff_0000) ^ (b | c);
        let expected = ((v.wrapping_sub(c) << 5) >> 3).checked_div(b).unwrap_or(0);
        assert_eq!(program.run_registers([a, b, c], 12).unwrap(), expected);
    }
    for image in [&SUM[..], &ALU[..], &POLICY[..]] {
        let listing = verify(image).unwrap().disassemble();
        assert_eq!(parse_hex(&listing, 128).unwrap(), bytes(image));
    }
    let listing = verify(&SUM).unwrap().disassemble();
    assert!(listing.contains("cbz x1, 0x001c"));
    assert!(listing.contains("b.lo 0x0008"));
}

#[test]
fn checks_all_words_and_enforces_size_and_budget() {
    for n in 0..8 {
        if n != 4 {
            assert!(Program::verify(&bytes(&[RET, RET])[..n]).is_err());
        }
    }
    let ret = verify(&[RET]).unwrap();
    assert_eq!(ret.run_registers([19, 22, 0], 1).unwrap(), 19);
    assert_eq!(ret.run(&[], 0).unwrap_err(), "step-limit");
    let mut max = vec![0x91000400; 31]; // add x0,x0,#1
    max.push(RET);
    assert_eq!(verify(&max).unwrap().run(&[], 32).unwrap(), 31);
    max.insert(0, 0x91000400);
    assert_eq!(verify(&max).unwrap_err(), "bad-length");
    assert!(verify(&[RET, 0x91000400, RET]).is_err());
    assert!(verify(&[RET, 0x00000000, RET]).is_err());
    assert!(verify(&SUM[..8]).is_err());
    for image in ["20000091c0035fd6", "e00301aac0035fd6"] {
        let program = Program::verify(&parse_hex(image, 128).unwrap()).unwrap();
        assert_eq!(program.run(b"input", 2).unwrap(), 5);
    }
}

#[test]
fn rejects_control_memory_and_undefined_or_reserved_registers() {
    for bad in [
        0xd4000001, // svc
        0x94000000, // bl
        0xd61f0000, // br
        0xd65f0000, // ret x0
        0x14000000, // b
        0x38626804, // unguarded ldrb
        0x39000000, // strb
        0xf9400000, // ldr
        0x910003e0, // add x0,sp,#0
        0x9100001f, // add sp,x0,#0
        0xd2800010, // movz x16,#0
        0xf2800003, // movk reads undefined x3
        0xaa0303e0, // mov x0,x3
        0xaa1e03e0, // mov x0,x30
        0x8b010400, // register add with shift
        0x9b038020, // msub
    ] {
        assert!(verify(&[bad, RET]).is_err(), "accepted {bad:08x}");
    }
}

#[test]
fn rejects_unbounded_reads_and_invalid_control_joins() {
    for (i, bad) in [
        (0, 0xd2800000),
        (0, 0xd2800001),
        (0, 0xd2800002), // tamper with loop inputs
        (0, 0xd2800005), // x3 missing on first iteration
        (1, 0xb4ffffe1),
        (1, 0xb40000a1),
        (1, 0xb4000101), // wrong zero-case targets
        (2, 0x38626802), // overwrite index
        (2, 0x38636804), // different index
        (2, 0xd2800004), // no byte load
        (3, 0x38626804), // two byte loads
        (3, 0x8b040061), // overwrite length
        (4, 0x91000842), // step by 2
        (5, 0xeb02003f), // reverse compare
        (6, 0x54ffff63),
        (6, 0x54ffffa3),
        (6, 0x54ffff82), // targets or condition
        (7, 0xaa0403e0), // undefined on empty input
        (7, 0x38626804), // unguarded load after loop
    ] {
        let mut invalid = SUM;
        invalid[i] = bad;
        assert!(verify(&invalid).is_err(), "accepted {bad:08x} at {i}");
    }
}

// Only assemble these fixed, developer-supplied test fixtures. The object is
// never linked, loaded or run, and no incoming program goes to the assembler.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires Apple Clang and otool"]
fn apple_assembler_matches_all_instruction_families() {
    use std::io::Write;
    use std::process::{Command, Stdio};
    const ASM: &str = r#".text
movz x3,#0
cbz x1,2f
1: ldrb w4,[x0,x2]
add x3,x3,x4
add x2,x2,#1
cmp x2,x1
b.lo 1b
2: mov x0,x3
ret
movz x3,#1200
madd x0,x1,x3,x0
movz x4,#4
mul x2,x2,x4
lsr x2,x2,#2
add x0,x0,x2
ret
movz x15,#65535,lsl #48
movk x15,#255,lsl #16
and x12,x0,x15
orr x13,x1,x2
eor x14,x12,x13
sub x0,x14,#4095
add x0,x0,#4095
sub x0,x0,x2
lsl x0,x0,#5
lsr x0,x0,#3
udiv x0,x0,x1
ret
movz x3,#0x2325
movk x3,#0x8422,lsl #16
movk x3,#0x9ce4,lsl #32
movk x3,#0xcbf2,lsl #48
movz x5,#435
movk x5,#256,lsl #32
cbz x1,2f
1: ldrb w4,[x0,x2]
eor x3,x3,x4
mul x3,x3,x5
add x2,x2,#1
cmp x2,x1
b.lo 1b
2: mov x0,x3
ret
"#;
    let tmp = tempfile::tempdir().unwrap();
    let object = tmp.path().join("profile.o");
    let mut child = Command::new("/usr/bin/clang")
        .args([
            "-c",
            "-x",
            "assembler",
            "-target",
            "arm64-apple-macos14",
            "-o",
        ])
        .arg(&object)
        .arg("-")
        .stdin(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(ASM.as_bytes())
        .unwrap();
    assert!(child.wait().unwrap().success());
    let output = Command::new("/usr/bin/otool")
        .arg("-t")
        .arg(&object)
        .output()
        .unwrap();
    assert!(output.status.success());
    let image: Vec<u32> = String::from_utf8(output.stdout)
        .unwrap()
        .lines()
        .skip(2)
        .flat_map(|line| line.split_whitespace().skip(1))
        .map(|s| u32::from_str_radix(s, 16).unwrap())
        .collect();
    assert_eq!(
        image,
        [&SUM[..], &POLICY[..], &ALU[..], &FNV1A[..]].concat()
    );
}
