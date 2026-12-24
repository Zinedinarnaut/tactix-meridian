// SPDX-License-Identifier: Apache-2.0
//! Rust port of zerolang 02fe899 src/host/runner.ts literal hex, suite and
//! exact result checks. Interpreter fuel replaces guest CPU and wall timers.
use super::{Dir, Program, Result, sha};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub(super) const STEPS: u64 = 65_536;
const CASE_FILE: usize = 256 * 1024;
const INTENT_FILE: usize = 16 * 1024;
const EXAMPLE: &str = r#"{
  "cases": [
    {"name":"empty","stdin_hex":"","stdout":"0\n","exit":0,"limits":{"max_steps":2}},
    {"name":"two bytes","stdin_hex":"00ff","stdout":"2\n","exit":0,"limits":{"max_steps":2}},
    {"name":"A64 word","stdin_hex":"20000091","stdout":"4\n","exit":0,"limits":{"max_steps":2}}
  ]
}
"#;
const INTENT: &str = "# Byte count\n\nReturn the length of a raw byte string, including zeros. An empty input returns zero. Inputs are at most 4096 bytes. This counts bytes, not characters. The example must finish in two instructions.\n";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Suite {
    cases: Vec<Case>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    name: String,
    stdin_hex: String,
    stdout: String,
    exit: u8,
    limits: Limits,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Limits {
    max_steps: u64,
}

pub(super) struct Spec {
    intent: Vec<u8>,
    public: Vec<u8>,
    regression: Option<Vec<u8>>,
    held: Option<Vec<u8>>,
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Binding {
    intent_digest: String,
    public_digest: String,
    regression_digest: Option<String>,
    held_digest: Option<String>,
}

impl Spec {
    pub(super) fn inputs(args: &[&str]) -> Result<(Self, Vec<u8>)> {
        let (intent, public, app, mut tail) = match args {
            [code, intent, public, tail @ ..] if !code.starts_with("--") => (
                Dir::import(intent, INTENT_FILE)?,
                Dir::import(public, CASE_FILE)?,
                atlas_zero::parse_hex(code, 128)?,
                tail,
            ),
            tail => (
                INTENT.as_bytes().to_vec(),
                EXAMPLE.as_bytes().to_vec(),
                atlas_zero::parse_hex("20000091c0035fd6", 128)?,
                tail,
            ),
        };
        let mut regression = None;
        let mut held = None;
        while !tail.is_empty() {
            match tail {
                ["--regression", path, rest @ ..] if regression.is_none() => {
                    regression = Some(Dir::import(path, CASE_FILE)?);
                    tail = rest;
                }
                ["--held-out", path, rest @ ..] if held.is_none() => {
                    held = Some(Dir::import(path, CASE_FILE)?);
                    tail = rest;
                }
                _ => return Err(super::HELP.into()),
            }
        }
        if std::str::from_utf8(&intent)?.trim().is_empty() || intent.contains(&0) {
            return Err("expected a non-empty UTF-8 intent".into());
        }
        Ok((
            Self {
                intent,
                public,
                regression,
                held,
            },
            app,
        ))
    }

    pub(super) fn save(&self, root: &Dir, home: &Dir, id: &str) -> Result<()> {
        root.put("intent.md", &self.intent, false)?;
        let tests = root.create_child("tests")?;
        tests.put("public.json", &self.public, false)?;
        if let Some(file) = &self.regression {
            tests.put("regression.json", file, false)?;
        }
        if let Some(file) = &self.held {
            home.put(&format!("{id}.held"), file, false)?;
        }
        Ok(())
    }

    pub(super) fn load(root: &Dir, home: &Dir, id: &str, expected: &Binding) -> Result<Self> {
        let tests = root.child("tests")?;
        let spec = Self {
            intent: root.artifact("intent.md", INTENT_FILE)?,
            public: tests.artifact("public.json", CASE_FILE)?,
            regression: tests.optional("regression.json", CASE_FILE)?,
            held: if expected.held_digest.is_some() {
                Some(home.artifact(&format!("{id}.held"), CASE_FILE)?)
            } else {
                None
            },
        };
        if &spec.binding() != expected {
            return Err("acceptance criteria changed".into());
        }
        Ok(spec)
    }

    pub(super) fn binding(&self) -> Binding {
        Binding {
            intent_digest: sha(&self.intent),
            public_digest: sha(&self.public),
            regression_digest: self.regression.as_deref().map(sha),
            held_digest: self.held.as_deref().map(sha),
        }
    }
    pub(super) fn test(&self, p: &Program) -> Result<[usize; 3]> {
        let mut passed = [0; 3];
        for (i, (name, data)) in [
            ("public", Some(&self.public)),
            ("regression", self.regression.as_ref()),
            ("held-out", self.held.as_ref()),
        ]
        .into_iter()
        .enumerate()
        {
            let Some(data) = data else { continue };
            let suite: Suite =
                serde_json::from_slice(data).map_err(|_| format!("invalid {name} suite"))?;
            if !(1..=64).contains(&suite.cases.len()) {
                return Err(format!("{name} requires 1 to 64 cases").into());
            }
            let mut names = HashSet::new();
            for (j, c) in suite.cases.iter().enumerate() {
                if c.name.trim().is_empty()
                    || c.name.len() > 128
                    || !names.insert(&c.name)
                    || c.exit != 0
                    || !(1..=STEPS).contains(&c.limits.max_steps)
                    || c.stdin_hex.len() > 8192
                    || !c.stdin_hex.len().is_multiple_of(2)
                    || !c.stdin_hex.bytes().all(|b| b.is_ascii_hexdigit())
                {
                    return Err(format!("invalid {name} case").into());
                }
                let input = atlas_zero::parse_hex(&c.stdin_hex, 4096)?;
                let actual = p.run(&input, c.limits.max_steps);
                if !matches!(actual,Ok(value) if format!("{value}\n")==c.stdout) {
                    if i == 2 {
                        return Err("held-out verification failed".into());
                    }
                    return Err(
                        format!("{name} case {} failed (result or step limit)", j + 1).into(),
                    );
                }
                passed[i] += 1;
            }
        }
        Ok(passed)
    }
}
