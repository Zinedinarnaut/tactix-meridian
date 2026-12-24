// SPDX-License-Identifier: Apache-2.0
use atlas_zero::Leaf;
use std::io::Write;
use std::process::{Command, Output, Stdio};

fn invoke(args: &str, input: &str) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_atlas-zero"))
        .args(args.split_ascii_whitespace())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(input.as_bytes())
        .unwrap();
    child.wait_with_output().unwrap()
}

fn ok(args: &str, input: &str) -> String {
    let out = invoke(args, input);
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(out.stderr.is_empty());
    String::from_utf8(out.stdout).unwrap()
}

fn rejected(args: &str, input: &str, marker: &str) {
    let out = invoke(args, input);
    assert_eq!(out.status.code(), Some(2));
    assert!(out.stdout.is_empty());
    assert!(String::from_utf8_lossy(&out.stderr).contains(marker));
}

#[test]
fn check_edit_and_evaluate_a_leaf() {
    assert!(ok("--help", "").contains("verify-leaf"));
    let view = ok("observe", "");
    assert_eq!(view, Leaf::new(1200).unwrap().to_hex());
    assert_eq!(ok("verify-leaf", &view), "verified A64 MEN weight=1200\n");
    let next = ok("edit --expected 1200 --new 900", &view);
    assert_eq!(next, ok("observe 900", ""));
    assert_eq!(ok("run-leaf 2000 6 25", &next), "7425\n");
    assert_eq!(ok("run-leaf 18446744073709551615 0 1", &next), "0\n");
    rejected("edit --expected 1200 --new 600", &next, "stale-base");
}

#[test]
fn bad_edits_and_unverified_programs_produce_no_output() {
    let leaf = Leaf::new(400).unwrap().to_hex();
    rejected("edit --new 1200", "", "expected");
    rejected("edit --expected 400 --new 6001", "", "weight-out-of-range");
    rejected("observe 0", "", "weight-out-of-range");
    rejected("run-leaf -1 0 0", "", "unsigned decimal");
    rejected("verify-leaf", &"a".repeat(4097), "view-too-large");
    rejected("verify-leaf", "    ; no data\n", "empty-input");
    rejected("run-leaf 5 4 3", &leaf.replace("d6", "00"), "invalid-ret");
    rejected(
        "edit --expected 400 --new 800",
        &leaf.replace("d6", "00"),
        "invalid-ret",
    );
}

#[test]
fn standalone_programs_are_bounded_and_do_not_open_a_project() {
    let image = "030080d2 c10000b4 04686238 6300048b 42040091 5f0001eb 83ffff54 e00303aa c0035fd6";
    let view = ok("verify", image);
    assert!(view.contains("ldrb"));
    assert_eq!(ok("run 0102ff 19", &view), "258\n");
    rejected("run 0102ff 18", &view, "step-limit");
    rejected("run ff 65537", &view, "step limit");
    rejected("scalar 0 3 0", &view, "byte-input-required");
    let recipe = ok("route 150 6", "");
    assert_eq!(recipe.lines().count(), 7);
    assert_eq!(ok("scalar 2000 6 101", &recipe), "3051\n");
    rejected("route 1200 9", "", "routing profile");
    rejected("verify", "010000d4", ""); // system instructions must never be accepted
}
