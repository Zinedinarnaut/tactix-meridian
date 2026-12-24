// SPDX-License-Identifier: Apache-2.0
use atlas_zero::Leaf;

// clang -target arm64-apple-macos14, movz x3,#1200 / madd x0,x1,x3,x0 / add x0,x0,x2 / ret.
const REFERENCE: [u8; 16] = [
    0x03, 0x96, 0x80, 0xd2, 0x20, 0x00, 0x03, 0x9b, 0x00, 0x00, 0x02, 0x8b, 0xc0, 0x03, 0x5f, 0xd6,
];

#[test]
fn every_immediate_is_checked_before_use() {
    let base = Leaf::verify(&REFERENCE).unwrap();
    assert_eq!(base.weight(), 1200);
    for weight in 0..=u16::MAX {
        let leaf = base.edit(weight);
        if !(1..=6000).contains(&weight) {
            assert_eq!(leaf.unwrap_err(), "weight-out-of-range");
            continue;
        }
        let leaf = leaf.unwrap();
        assert_eq!(leaf.weight(), weight);
        assert_eq!(leaf, Leaf::new(weight).unwrap());
        assert_eq!(leaf, Leaf::from_hex(&leaf.to_hex()).unwrap());
        for (rtt, active, loss) in [
            (0, 0, 0),
            (1537, 5, 91),
            (10_000_000, 1024, u64::MAX / 64),
            (u64::MAX, u64::MAX, u64::MAX),
        ] {
            let exact =
                u128::from(rtt) + u128::from(active) * u128::from(weight) + u128::from(loss);
            assert_eq!(leaf.evaluate(rtt, active, loss), exact as u64);
        }
    }
}

#[test]
fn no_mutable_instruction_bits_outside_the_immediate() {
    for bit in 0..128 {
        if (5..21).contains(&bit) {
            continue;
        }
        let mut bytes = REFERENCE;
        bytes[bit / 8] ^= 1 << (bit % 8);
        assert!(Leaf::verify(&bytes).is_err(), "accepted bit {bit}");
    }
    assert!(Leaf::verify(&REFERENCE[..15]).is_err());
    assert!(Leaf::verify(&[REFERENCE, REFERENCE].concat()).is_err());
}

#[test]
fn edits_compare_the_entire_base_and_preserve_immutable_words() {
    let base = Leaf::new(1200).unwrap();
    let changed = Leaf::new(150).unwrap();
    let old = &REFERENCE[..4];
    let new = &changed.bytes()[..4];
    assert_eq!(base.replace(&REFERENCE, 0, old, new).unwrap(), changed);
    assert_eq!(
        changed.replace(&REFERENCE, 0, new, old).unwrap_err(),
        "stale-base"
    );
    let mut stale = REFERENCE;
    stale[11] ^= 1;
    assert_eq!(base.replace(&stale, 0, old, new).unwrap_err(), "stale-base");
    assert_eq!(
        base.replace(&REFERENCE, 0, new, old).unwrap_err(),
        "expected-mismatch"
    );
    for offset in [1, 4, 12, 16, usize::MAX] {
        assert_eq!(
            base.replace(&REFERENCE, offset, old, new).unwrap_err(),
            "capacity-overflow"
        );
    }
    assert!(base.replace(&REFERENCE, 0, old, &new[..3]).is_err());
    assert!(base.replace(&REFERENCE, 0, &old[..1], &new[..1]).is_err());
    assert!(base.replace(&REFERENCE, 0, old, &[0; 4]).is_err());
    assert_eq!(base.bytes(), &REFERENCE);
}

// Adapted from Vercel Labs zerolang 02fe899 test/verify.test.ts parser vectors,
// substituting the MEN A64 reference for the original three x86 bytes.
#[test]
fn parser_strips_comments_and_rejects_malformed_input() {
    let view = "0000: 0396 80 D2 ; ignore zz\n0x04: 2000039b 00 00 02 8B\n000c: c0035fd6";
    assert_eq!(Leaf::from_hex(view).unwrap().bytes(), REFERENCE);
    for (input, reason) in [
        ("31 zz", "bad-hex on line 1"),
        ("3 1c0", "odd-digit on line 1"),
        ("   \n ; only a comment\n", "empty-input"),
        ("   \n bogus: 11", "bad-offset on line 2"),
        ("ab\n λ", "bad-hex on line 2"),
        ("ab", "bad-length"),
        (&"aa".repeat(17), "capacity-overflow on line 1"),
        (&"a".repeat(4097), "view-too-large"),
    ] {
        assert_eq!(Leaf::from_hex(input).unwrap_err(), reason);
    }
}

// This opt-in conformance test assembles only known test instructions. It never
// links or executes them and never forwards incoming proposal text to Clang.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires Apple Clang and otool"]
fn apple_clang_matches_boundaries_and_lane_defaults() {
    use std::io::Write;
    use std::process::{Command, Stdio};
    let path = std::env::temp_dir().join(format!("atlas-zero-{}", std::process::id()));
    std::fs::create_dir(&path).unwrap();
    let object = path.join("reference.o");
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
    let mut source = child.stdin.take().unwrap();
    let weights = [1, 150, 400, 650, 1200, 2047, 2048, 4095, 4096, 6000];
    for weight in weights {
        writeln!(
            source,
            ".text\nmovz x3, #{weight}\nmadd x0, x1, x3, x0\nadd x0, x0, x2\nret"
        )
        .unwrap();
    }
    drop(source);
    assert!(child.wait().unwrap().success());
    let result = Command::new("/usr/bin/otool")
        .arg("-t")
        .arg(&object)
        .output()
        .unwrap();
    std::fs::remove_file(&object).unwrap();
    std::fs::remove_dir(&path).unwrap();
    assert!(result.status.success());
    let output = String::from_utf8(result.stdout).unwrap();
    let lines: Vec<_> = output.lines().skip(2).collect();
    assert_eq!(lines.len(), weights.len());
    for (row, weight) in lines.into_iter().zip(weights) {
        let assembled: Vec<_> = row
            .split_whitespace()
            .skip(1)
            .flat_map(|word| u32::from_str_radix(word, 16).unwrap().to_le_bytes())
            .collect();
        assert_eq!(Leaf::new(weight).unwrap().bytes(), assembled);
    }
}
