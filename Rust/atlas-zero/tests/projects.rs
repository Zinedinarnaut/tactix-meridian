// SPDX-License-Identifier: Apache-2.0
#![cfg(feature = "cli")]
use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    process::{Command, Output},
    sync::Barrier,
};
use tempfile::TempDir;

const ADD: &str = "20000091";
const MOV: &str = "e00301aa";
const RET: &str = "c0035fd6";

struct Fixture(TempDir);
impl Fixture {
    fn new() -> Self {
        Self(tempfile::tempdir().unwrap())
    }
    fn cmd(&self) -> Command {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_atlas-zero"));
        cmd.current_dir(self.0.path())
            .env("ATLAS_ZERO_HOME", self.0.path().join("verifier"))
            .arg("project");
        cmd
    }
    fn out(&self, args: &[&str]) -> Output {
        self.cmd().args(args).output().unwrap()
    }
    fn ok(&self, args: &[&str]) -> String {
        let out = self.out(args);
        assert!(
            out.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim_end().into()
    }
    fn err(&self, args: &[&str]) -> String {
        let out = self.out(args);
        assert_eq!(
            out.status.code(),
            Some(2),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        assert!(out.stdout.is_empty());
        String::from_utf8(out.stderr).unwrap()
    }
    fn write(&self, path: &str, bytes: impl AsRef<[u8]>) {
        fs::write(self.0.path().join(path), bytes).unwrap()
    }
    fn read(&self, path: &str) -> Vec<u8> {
        fs::read(self.0.path().join(path)).unwrap()
    }
}

#[test]
fn example_can_be_observed_edited_and_rolled_back_without_aba() {
    let f = Fixture::new();
    let first = f.ok(&["init", "demo"]);
    assert_eq!(first.len(), 64);
    assert_eq!(
        f.ok(&["test", "demo"]),
        "PASS public=3 regression=0 held-out=0"
    );
    assert_eq!(f.ok(&["run", "demo", "0000ff", "2"]), "3");
    assert_eq!(f.ok(&["run", "demo", ""]), "0");
    f.err(&["run", "demo", "00", "1"]);
    f.err(&["run", "demo", "00", "65537"]);
    let observe = f.ok(&["observe", "demo"]);
    assert!(observe.contains(&first) && observe.contains("20 00 00 91"));
    let path = format!("demo/revisions/{first}/app");
    let bytes = f.read(&path);
    let second = f.ok(&["edit", "demo", &first, "0", ADD, MOV]);
    assert_ne!(first, second);
    assert_eq!(f.ok(&["run", "demo", "4142"]), "2");
    assert_eq!(f.read(&path), bytes);
    f.err(&["rollback", "demo", &first, &second]);
    f.err(&["rollback", "demo", &second, &"0".repeat(64)]);
    let restored = f.ok(&["rollback", "demo", &second, &first]);
    assert_ne!(restored, first);
    assert_eq!(f.read(&format!("demo/revisions/{restored}/app")), bytes);
    f.err(&["edit", "demo", &first, "0", ADD, MOV]);
    let history = f.ok(&["history", "demo"]);
    assert_eq!(
        history.lines().map(|s| &s[..64]).collect::<Vec<_>>(),
        [restored, second, first]
    );
}

#[test]
fn retry_after_snapshot_publication_reuses_only_a_matching_revision() {
    let f = Fixture::new();
    let first = f.ok(&["init", "demo"]);
    let pointer = f.read("demo/current.json");
    let edit = ["edit", "demo", &first, "0", ADD, MOV];
    let second = f.ok(&edit);
    // Simulate a process exit between the durable snapshot and pointer rename.
    f.write("demo/current.json", &pointer);
    assert_eq!(f.ok(&edit), second);
    f.write("demo/current.json", &pointer);
    let path = format!("demo/revisions/{second}/app");
    f.write(&path, [0; 8]);
    f.err(&edit);
    assert_eq!(f.read("demo/current.json"), pointer);
    assert_eq!(f.read(&path), [0; 8]);
    assert_eq!(
        fs::read_dir(f.0.path().join("demo/revisions"))
            .unwrap()
            .count(),
        2
    );
}

#[test]
fn invalid_edits_leave_no_new_revision() {
    let f = Fixture::new();
    let first = f.ok(&["init", "demo"]);
    let pointer = f.read("demo/current.json");
    for (offset, old, new) in [
        ("0", MOV, ADD),
        ("4", RET, MOV),
        ("0", ADD, RET),
        ("0", ADD, "20040091"),
        ("0", ADD, "ffffffff"),
        ("1", ADD, MOV),
        ("0", ADD, "e003"),
        ("0", "", ""),
        ("18446744073709551615", ADD, MOV),
        ("0", ADD, ADD),
    ] {
        f.err(&["edit", "demo", &first, offset, old, new]);
    }
    assert_eq!(pointer, f.read("demo/current.json"));
    assert_eq!(
        fs::read_dir(f.0.path().join("demo/revisions"))
            .unwrap()
            .count(),
        1
    );
}

fn suite(input: &str, output: u64, steps: u64) -> Vec<u8> {
    serde_json::to_vec(&serde_json::json!({"cases":[{"name":"example",
        "stdin_hex":input,"stdout":format!("{output}\n"),"exit":0,
        "limits":{"max_steps":steps}}]}))
    .unwrap()
}

#[test]
fn evaluator_holds_private_cases_and_tests_every_edit() {
    let f = Fixture::new();
    f.write("intent.md", "Return the input length.");
    f.write("p.json", suite("", 0, 2));
    f.write("h.json", suite("deadbeef", 4, 2));
    f.write("r.json", suite("", 0, 2));
    let first = f.ok(&[
        "init",
        "demo",
        &format!("{ADD}{RET}"),
        "intent.md",
        "p.json",
        "--held-out",
        "h.json",
        "--regression",
        "r.json",
    ]);
    assert_eq!(
        f.ok(&["test", "demo"]),
        "PASS public=1 regression=1 held-out=1"
    );
    // Returning zero is correct for both visible cases but fails the held-out case.
    let msg = f.err(&["edit", "demo", &first, "0", ADD, "000080d2"]);
    assert!(msg.contains("held-out") && !msg.contains("deadbeef"));
    assert_eq!(
        fs::read_dir(f.0.path().join("demo/tests")).unwrap().count(),
        2
    );
    let outside = fs::read_dir(f.0.path().join("verifier"))
        .unwrap()
        .filter_map(|p| p.ok())
        .find(|p| p.path().extension().is_some_and(|s| s == "held"))
        .unwrap();
    fs::remove_file(outside.path()).unwrap();
    f.err(&["test", "demo"]);
    f.err(&["edit", "demo", &first, "0", ADD, MOV]);
}

#[test]
fn case_syntax_resource_bounds_and_regressions_are_enforced() {
    let f = Fixture::new();
    f.write("intent", "Return the input length.");
    let image = format!("{ADD}{RET}");
    for bad in [
        suite("aa", 1, 1),
        suite("aa", 1, 65537),
        suite("aa", 1, 0),
        suite("aa;comment", 1, 2),
        suite("aa bb", 2, 2),
        suite("a", 1, 2),
        suite(&"00".repeat(4097), 4097, 2),
        br#"{"cases":[]}"#.to_vec(),
        br#"{"cases":[],"script":"true"}"#.to_vec(),
        vec![b'x'; 262145],
    ] {
        f.write("cases", bad);
        f.err(&["init", "demo", &image, "intent", "cases"]);
        assert!(!f.0.path().join("demo").exists());
    }
    f.write("cases", suite("", 0, 2));
    f.write("regression", suite("11", 1, 2));
    let id = f.ok(&[
        "init",
        "demo",
        &image,
        "intent",
        "cases",
        "--regression",
        "regression",
    ]);
    assert!(
        f.err(&["edit", "demo", &id, "0", ADD, "000080d2"])
            .contains("regression")
    );
}

#[test]
fn tampered_inputs_receipt_and_program_are_refused() {
    let f = Fixture::new();
    let first = f.ok(&["init", "demo"]);
    for path in [
        "current.json",
        "project.json",
        "tests/public.json",
        "intent.md",
        &format!("revisions/{first}/app"),
        &format!("revisions/{first}/receipt.json"),
    ] {
        let full = format!("demo/{path}");
        let original = f.read(&full);
        let mut corrupt = original.clone();
        corrupt[0] ^= 1;
        f.write(&full, corrupt);
        f.err(&["test", "demo"]);
        f.err(&["run", "demo", "00"]);
        f.write(&full, original);
        f.ok(&["test", "demo"]);
    }
    let second = f.ok(&["edit", "demo", &first, "0", ADD, MOV]);
    f.write(&format!("demo/revisions/{first}/app"), [0; 8]);
    f.err(&["rollback", "demo", &second, &first]);
    f.err(&["history", "demo"]);
    f.ok(&["run", "demo", "00"]);
}

#[test]
fn symlinks_key_substitution_and_traversal_are_refused() {
    let f = Fixture::new();
    let first = f.ok(&["init", "demo"]);
    let root = f.0.path();
    symlink("demo", root.join("alias")).unwrap();
    for bad in ["alias", "demo/", "./demo", "alias/../demo", "demo/."] {
        f.err(&["test", bad]);
    }
    f.err(&["init", "alias/fake"]);
    f.err(&["init", "demo"]);
    f.write("demo/key", [1; 32]);
    let outside = root.join("verifier");
    if root.join("DEMO").exists() {
        assert!(
            !f.cmd()
                .env("ATLAS_ZERO_HOME", root.join("DEMO"))
                .args(["init", "demo/nested"])
                .output()
                .unwrap()
                .status
                .success()
        );
        assert!(!root.join("demo/nested/project.json").exists());
    }
    assert!(
        !f.cmd()
            .env("ATLAS_ZERO_HOME", root.join("demo"))
            .args(["test", "demo"])
            .output()
            .unwrap()
            .status
            .success()
    );
    let key = fs::read_dir(&outside)
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    assert_eq!(fs::metadata(&key).unwrap().permissions().mode() & 0o077, 0);
    f.write("victim", "keep");
    fs::rename(root.join("demo/current.json"), root.join("hold")).unwrap();
    symlink("../victim", root.join("demo/current.json")).unwrap();
    f.err(&["edit", "demo", &first, "0", ADD, MOV]);
    assert_eq!(f.read("victim"), b"keep");
    fs::remove_file(root.join("demo/current.json")).unwrap();
    fs::rename(root.join("hold"), root.join("demo/current.json")).unwrap();
    fs::write(&key, [1; 32]).unwrap();
    f.err(&["observe", "demo"]);
}

#[test]
fn simultaneous_writers_have_one_winner() {
    let f = Fixture::new();
    let id = f.ok(&["init", "demo"]);
    let barrier = Barrier::new(3);
    let successes = std::thread::scope(|s| {
        let workers: Vec<_> = (0..3)
            .map(|_| {
                s.spawn(|| {
                    barrier.wait();
                    f.out(&["edit", "demo", &id, "0", ADD, MOV])
                        .status
                        .success()
                })
            })
            .collect();
        workers
            .into_iter()
            .map(|t| usize::from(t.join().unwrap()))
            .sum::<usize>()
    });
    assert_eq!(successes, 1);
    assert_eq!(f.ok(&["history", "demo"]).lines().count(), 2);
}
