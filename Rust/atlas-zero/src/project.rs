// SPDX-License-Identifier: Apache-2.0
//! Atlas modifications of Vercel Labs zerolang, Copyright 2026 Vercel, Inc.
//! Upstream 02fe89970ffa63fda55ab255afe9c7d84c7cb7dc, src/cli/commands.ts,
//! src/project/project.ts, src/receipt/receipt.ts and src/store/store.ts.
//! This profile has one fixed AArch64 range. Each immutable snapshot owns the
//! app and detached receipt. No executable working copy can drift from HEAD.
mod cases;
mod storage;

use atlas_zero::{parse_hex, program::Program};
use cases::{Binding, STEPS, Spec};
use ring::{
    digest, hmac,
    rand::{SecureRandom, SystemRandom},
};
use serde::{Deserialize, Serialize};
use std::{env, path::Path};
use storage::{Dir, absolute};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
const MAX_HISTORY: u32 = 4096;
const TARGET: &str = "aarch64-le";
const ABI: &str = "atlas-zero-byte-leaf-v1";

pub const HELP: &str = "\
atlas-zero project init DIR [HEX INTENT_FILE PUBLIC_JSON] [--regression FILE] [--held-out FILE]
atlas-zero project observe DIR
atlas-zero project test DIR
atlas-zero project run DIR INPUT_HEX [MAX_STEPS]
atlas-zero project edit DIR BASE OFFSET EXPECTED_HEX REPLACEMENT_HEX
atlas-zero project history DIR
atlas-zero project rollback DIR BASE TARGET

init without files creates a byte-counting example. BASE and TARGET are revision
IDs. OFFSET is a decimal byte offset. Input is bounded to 4096 bytes. See PROJECTS.md.
";

pub fn command(args: &[&str]) -> std::result::Result<String, String> {
    dispatch(args).map_err(|e| e.to_string())
}

fn random() -> Result<[u8; 32]> {
    let mut buf = [0; 32];
    SystemRandom::new()
        .fill(&mut buf)
        .map_err(|_| "randomness unavailable")?;
    Ok(buf)
}
fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|x| format!("{x:02x}")).collect()
}
fn sha(bytes: &[u8]) -> String {
    hex(digest::digest(&digest::SHA256, bytes).as_ref())
}
fn valid_id(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|x| x.is_ascii_digit() || (b'a'..=b'f').contains(&x))
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Range {
    range_id: String,
    file_offset: usize,
    capacity: usize,
    used_length: usize,
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    schema: String,
    project_id: String,
    target: String,
    abi: String,
    ranges: [Range; 1],
    acceptance: Binding,
}

// Only fixed-order structs and arrays enter the canonical encoding. The seal
// covers the exact accepted bytes, tests and intent via their digests.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Receipt {
    schema: String,
    verifier: String,
    target: String,
    abi: String,
    project_digest: String,
    app_digest: String,
    parent_digest: Option<String>,
    restored_from: Option<String>,
    generation: u32,
    passed: [usize; 3],
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Sealed {
    receipt: Receipt,
    mac: [u8; 32],
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Pointer {
    revision: String,
    mac: [u8; 32],
}

struct Revision {
    id: String,
    receipt: Receipt,
    image: Vec<u8>,
    program: Program,
}
struct Project {
    root: Dir,
    revisions: Dir,
    home: Dir,
    manifest: Manifest,
    digest: String,
    key: hmac::Key,
}

fn home_path(project: &Path) -> Result<std::path::PathBuf> {
    let text = match env::var("ATLAS_ZERO_HOME") {
        Ok(v) if Path::new(&v).is_absolute() => v,
        Err(env::VarError::NotPresent) => format!("{}/.atlas-zero", env::var("HOME")?),
        _ => return Err("ATLAS_ZERO_HOME must be an absolute path".into()),
    };
    let path = absolute(&text)?;
    if path.starts_with(project) || project.starts_with(&path) {
        return Err("keep the evaluator home separate from the project".into());
    }
    Ok(path)
}

impl Project {
    fn open(path: &Path, init: Option<(&Spec, usize)>, write: bool) -> Result<Self> {
        let evaluator = home_path(path)?;
        let root = Dir::open(path, init.is_some(), true)?;
        if write {
            root.lock()?;
        }
        let home = Dir::open(&evaluator, init.is_some(), false)?;
        if root.contains(&home)? || home.contains(&root)? {
            return Err("keep the evaluator home separate from the project".into());
        }
        if let Some((spec, len)) = init {
            let id = hex(&random()?);
            let manifest = Manifest {
                schema: "atlas-zero-project-v1".into(),
                project_id: id.clone(),
                target: TARGET.into(),
                abi: ABI.into(),
                ranges: [Range {
                    range_id: "main".into(),
                    file_offset: 0,
                    capacity: len,
                    used_length: len,
                }],
                acceptance: spec.binding(),
            };
            home.put(&format!("{id}.key"), &random()?, false)?;
            spec.save(&root, &home, &id)?;
            root.put(
                "project.json",
                &serde_json::to_vec_pretty(&manifest)?,
                false,
            )?;
            root.create_child("revisions")?;
        }
        let metadata = root.artifact("project.json", 4096)?;
        let manifest: Manifest =
            serde_json::from_slice(&metadata).map_err(|_| "invalid project manifest")?;
        let range = &manifest.ranges[0];
        if manifest.schema != "atlas-zero-project-v1"
            || manifest.target != TARGET
            || manifest.abi != ABI
            || !valid_id(&manifest.project_id)
            || range.range_id != "main"
            || range.file_offset != 0
            || !(4..=128).contains(&range.capacity)
            || !range.capacity.is_multiple_of(4)
            || range.used_length != range.capacity
        {
            return Err("unexpected project profile".into());
        }
        let raw = home.artifact(&format!("{}.key", manifest.project_id), 32)?;
        if raw.len() != 32 {
            return Err("invalid evaluator key".into());
        }
        // Bind the evaluator key to this location. An imported directory cannot
        // substitute another project's valid receipt or choose the secret path.
        let key = hmac::Key::new(hmac::HMAC_SHA256, &raw);
        let bound = hmac::sign(&key, path.as_os_str().as_encoded_bytes());
        let key = hmac::Key::new(hmac::HMAC_SHA256, bound.as_ref());
        let revisions = root.child("revisions")?;
        Ok(Self {
            root,
            revisions,
            home,
            manifest,
            digest: sha(&metadata),
            key,
        })
    }

    fn spec(&self) -> Result<Spec> {
        if sha(&self.root.artifact("project.json", 4096)?) != self.digest {
            return Err("project changed".into());
        }
        Spec::load(
            &self.root,
            &self.home,
            &self.manifest.project_id,
            &self.manifest.acceptance,
        )
    }

    fn current(&self) -> Result<String> {
        let pointer: Pointer = serde_json::from_slice(&self.root.artifact("current.json", 512)?)
            .map_err(|_| "invalid project pointer")?;
        if !valid_id(&pointer.revision) {
            return Err("invalid project pointer".into());
        }
        hmac::verify(&self.key, pointer.revision.as_bytes(), &pointer.mac)
            .map_err(|_| "untrusted current pointer")?;
        Ok(pointer.revision)
    }

    fn load(&self, id: String) -> Result<Revision> {
        if !valid_id(&id) {
            return Err("invalid revision".into());
        }
        let dir = self.revisions.child(&id)?;
        let image = dir.artifact("app", 128)?;
        let data = dir.artifact("receipt.json", 4096)?;
        let sealed: Sealed = serde_json::from_slice(&data).map_err(|_| "invalid receipt")?;
        if serde_json::to_vec(&sealed)? != data {
            return Err("receipt encoding changed".into());
        }
        let receipt = sealed.receipt;
        let canonical = serde_json::to_vec(&receipt)?;
        hmac::verify(&self.key, &canonical, &sealed.mac).map_err(|_| "unauthenticated receipt")?;
        if receipt.schema != "atlas-zero-receipt-v1"
            || receipt.target != TARGET
            || receipt.abi != ABI
            || sha(&canonical) != id
            || receipt.project_digest != self.digest
            || receipt.app_digest != sha(&image)
            || image.len() != self.manifest.ranges[0].used_length
            || !(1..=MAX_HISTORY).contains(&receipt.generation)
            || (receipt.generation == 1) != receipt.parent_digest.is_none()
        {
            return Err("revision or acceptance criteria mismatch".into());
        }
        let program = Program::verify(&image)?;
        Ok(Revision {
            id,
            receipt,
            image,
            program,
        })
    }

    fn publish(
        &self,
        base: Option<&Revision>,
        image: &[u8],
        restored_from: Option<String>,
    ) -> Result<String> {
        let generation = base.map_or(1, |r| r.receipt.generation + 1);
        if generation > MAX_HISTORY {
            return Err("project history limit reached".into());
        }
        if image.len() != self.manifest.ranges[0].capacity {
            return Err("wrong image length".into());
        }
        let program = Program::verify(image)?;
        let passed = self.spec()?.test(&program)?;
        let receipt = Receipt {
            schema: "atlas-zero-receipt-v1".into(),
            verifier: format!("atlas-zero {}", env!("CARGO_PKG_VERSION")),
            target: TARGET.into(),
            abi: ABI.into(),
            project_digest: self.digest.clone(),
            app_digest: sha(image),
            parent_digest: base.map(|b| b.id.clone()),
            restored_from,
            generation,
            passed,
        };
        let canonical = serde_json::to_vec(&receipt)?;
        let revision = sha(&canonical);
        let mac = hmac::sign(&self.key, &canonical).as_ref().try_into()?;
        let sealed = serde_json::to_vec(&Sealed { receipt, mac })?;
        // An immutable snapshot is not live until the pointer rename. Stage
        // both files together to make even an interrupted publication retryable.
        self.revisions.snapshot(&revision, image, &sealed)?;
        self.load(revision.clone())?;
        self.spec()?;
        if let Some(parent) = base {
            if self.current()? != parent.id {
                return Err("stale-base".into());
            }
            self.load(parent.id.clone())?;
        }
        let mac = hmac::sign(&self.key, revision.as_bytes())
            .as_ref()
            .try_into()?;
        let pointer = Pointer {
            revision: revision.clone(),
            mac,
        };
        self.root.put(
            "current.json",
            &serde_json::to_vec(&pointer)?,
            base.is_some(),
        )?;
        Ok(format!("{revision}\n"))
    }

    fn ancestors(&self, mut node: Revision, target: Option<&str>) -> Result<String> {
        let mut history = String::new();
        let base_id = node.id.clone();
        let mut restore = None;
        loop {
            let r = &node.receipt;
            if Some(node.id.as_str()) == target {
                if node.id == base_id {
                    return Err("already current".into());
                }
                restore = Some(node.image.clone());
            }
            history.push_str(&format!(
                "{} {} {}\n",
                node.id,
                r.app_digest,
                r.restored_from.as_deref().unwrap_or("-")
            ));
            let Some(parent) = &r.parent_digest else {
                break;
            };
            let generation = r.generation;
            node = self.load(parent.clone())?;
            if node.receipt.generation + 1 != generation {
                return Err("broken parent chain".into());
            }
        }
        if let Some(id) = target {
            let image = restore.ok_or("revision is outside this history")?;
            self.publish(Some(&self.load(base_id)?), &image, Some(id.into()))
        } else {
            Ok(history)
        }
    }
}

fn dispatch(args: &[&str]) -> Result<String> {
    if matches!(args, [] | ["help" | "-h" | "--help"]) {
        return Ok(HELP.into());
    }
    let [verb, dir, tail @ ..] = args else {
        return Err(HELP.into());
    };
    let path = absolute(dir)?;
    if *verb == "init" {
        let (spec, app) = Spec::inputs(tail)?;
        spec.test(&Program::verify(&app)?)?;
        return Project::open(&path, Some((&spec, app.len())), true)?.publish(None, &app, None);
    }
    let store = Project::open(&path, None, matches!(*verb, "edit" | "rollback"))?;
    let base = store.load(store.current()?)?;
    let spec = store.spec()?;
    match (*verb, tail) {
        ("observe", []) => Ok(format!(
            "revision {}\nimage {}\nmain 0 {}\n{}",
            base.id,
            base.receipt.app_digest,
            base.image.len(),
            base.program.disassemble()
        )),
        ("test", []) => {
            let [public, regression, held] = spec.test(&base.program)?;
            Ok(format!(
                "PASS public={public} regression={regression} held-out={held}\n"
            ))
        }
        ("run", [input] | [input, _]) => {
            let steps = match tail.get(1) {
                Some(budget) => super::number::<u64>(budget)?,
                None => STEPS,
            };
            if !(1..=STEPS).contains(&steps) {
                return Err("invalid step limit".into());
            }
            let output = base.program.run(&parse_hex(input, 4096)?, steps)?;
            Ok(format!("{output}\n"))
        }
        ("edit", [expected, offset, old, new]) => {
            if *expected != base.id {
                return Err("stale-base".into());
            }
            let start = super::number::<usize>(offset)?;
            let expected = parse_hex(old, 128)?;
            let replacement = parse_hex(new, 128)?;
            let length = expected.len();
            if length == 0
                || length != replacement.len()
                || !length.is_multiple_of(4)
                || !start.is_multiple_of(4)
                || start > base.image.len().saturating_sub(length)
                || length > base.image.len()
                || expected == replacement
            {
                return Err("expected one changed, equal-length aligned span".into());
            }
            let mut image = base.image.clone();
            let bytes = &mut image[start..start + length];
            if bytes != expected.as_slice() {
                return Err("expected bytes differ".into());
            }
            bytes.copy_from_slice(&replacement);
            store.publish(Some(&base), &image, None)
        }
        ("history", []) => store.ancestors(base, None),
        ("rollback", [expected, target]) => {
            if *expected != base.id {
                return Err("stale-base".into());
            }
            if !valid_id(target) {
                return Err("invalid rollback target".into());
            }
            store.ancestors(base, Some(target))
        }
        _ => Err(HELP.into()),
    }
}
