// SPDX-License-Identifier: Apache-2.0
//! Rust port of Vercel Labs zerolang's serializeReceipt, sealReceipt, checkReceipt,
//! commitRevision and writePointer (src/receipt/receipt.ts, src/store/store.ts,
//! 02fe89970ffa63fda55ab255afe9c7d84c7cb7dc). Copyright 2026 Vercel, Inc.
//! Apache-2.0, see ../../atlas-zero/LICENSE. Modified for MEN's four AArch64
//! leaves, topology binding, immutable combined snapshots and Unix file locking.
//! A local seal catches damage and untrusted edits without the secret. It cannot
//! defend against software running as the owner or replay of an entire backup.
use crate::{
    Lane, Result,
    optimizer::{DEFAULTS, LOSS_DEFAULTS, regression},
};
use atlas_zero::{Leaf, RouteProgram};
use ring::{
    digest, hmac,
    rand::{SecureRandom, SystemRandom},
};
use serde::{Deserialize, Serialize};
use std::{
    ffi::CString,
    fs::{File, OpenOptions},
    io::{self, Read, Write},
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawFd, FromRawFd},
    },
    path::Path,
};

const LEGACY: &str = "atlas-men-a64-v1";
const SCHEMA: &str = "atlas-men-a64-v2";

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Action {
    Default,
    Legacy,
    Optimize,
    Reset,
    Rollback,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Revision {
    pub weights: [u16; 4],
    pub loss: [u16; 4],
    pub id: String,
    pub action: Action,
    parent: Option<String>,
    undo: Option<String>,
}

impl Revision {
    pub fn can_rollback(&self) -> bool {
        self.undo.is_some()
    }
}

// Fixed field and lane order. Never serialize an unordered map into the seal.
// The snapshot embeds the four tiny artifacts in the authenticated object.
// Including the parent in the digest lets a reset create a distinct revision.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Receipt {
    schema: String,
    parent_digest: String,
    routes_digest: String,
    evidence_digest: String,
    images: [Vec<u8>; 4],
    // Keep v1 canonical bytes intact so old records still authenticate.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    action: Option<Action>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    undo: Option<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Snapshot {
    receipt: Receipt,
    mac: [u8; 32],
}

fn sha256(bytes: &[u8]) -> String {
    digest::digest(&digest::SHA256, bytes)
        .as_ref()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn random() -> Result<[u8; 32]> {
    let mut bytes = [0; 32];
    SystemRandom::new()
        .fill(&mut bytes)
        .map_err(|_| "no system randomness")?;
    Ok(bytes)
}

fn validate(weights: [u16; 4], loss: [u16; 4]) -> Result<()> {
    for (lane, w) in Lane::ALL.into_iter().zip(weights) {
        if !regression(lane, &RouteProgram::from_weights(w, loss[lane as usize])?) {
            return Err("route weight outside verified limits".into());
        }
    }
    Ok(())
}

// Pin both the client directory and the store. All subsequent operations take
// a single internally generated component relative to an open directory.
struct Dir(File);

impl Dir {
    fn client(path: &Path) -> Result<Self> {
        // A trailing separator can otherwise force Unix to follow a directory link.
        let path = path.components().as_path();
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_DIRECTORY)
            .open(path)?;
        Self::check(file)
    }
    fn check(file: File) -> Result<Self> {
        let meta = file.metadata()?;
        // SAFETY: geteuid has no arguments and cannot fail.
        if !meta.is_dir() || meta.mode() & 0o077 != 0 || meta.uid() != unsafe { libc::geteuid() } {
            return Err("private MEN directory required".into());
        }
        Ok(Self(file))
    }
    fn open(&self, name: &str, flags: i32) -> io::Result<File> {
        let name = CString::new(name)?;
        // SAFETY: valid directory fd, terminated component and promoted mode_t.
        let fd = unsafe {
            libc::openat(
                self.0.as_raw_fd(),
                name.as_ptr(),
                flags | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK,
                0o600 as libc::c_int,
            )
        };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: openat returned a new descriptor owned by this File.
        Ok(unsafe { File::from_raw_fd(fd) })
    }
    fn store(&self, create: bool) -> Result<Option<Self>> {
        if create {
            // SAFETY: fixed directory component and open directory descriptor.
            if unsafe { libc::mkdirat(self.0.as_raw_fd(), c"zero".as_ptr(), 0o700) } != 0 {
                let error = io::Error::last_os_error();
                if error.kind() != io::ErrorKind::AlreadyExists {
                    return Err(error.into());
                }
            }
        }
        match self.open("zero", libc::O_DIRECTORY | libc::O_RDONLY) {
            Ok(file) => Ok(Some(Self::check(file)?)),
            Err(e) if !create && e.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e.into()),
        }
    }
    fn read(&self, name: &str) -> Result<Option<Vec<u8>>> {
        let file = match self.open(name, libc::O_RDONLY) {
            Ok(file) => file,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        let meta = file.metadata()?;
        // SAFETY: geteuid has no arguments and cannot fail.
        if !meta.is_file()
            || meta.nlink() != 1
            || meta.uid() != unsafe { libc::geteuid() }
            || meta.mode() & 0o077 != 0
            || meta.len() > 8192
        {
            return Err("invalid MEN artifact or permissions".into());
        }
        let mut bytes = Vec::new();
        file.take(8193).read_to_end(&mut bytes)?;
        if bytes.len() as u64 != meta.len() {
            return Err("MEN artifact changed".into());
        }
        Ok(Some(bytes))
    }
    fn routes(&self) -> Result<String> {
        Ok(sha256(
            &self.read("routes.json")?.ok_or("missing MEN topology")?,
        ))
    }
    fn key(&self, create: bool) -> Result<hmac::Key> {
        let secret = match self.read("evaluator.key")? {
            Some(bytes) if bytes.len() == 32 => bytes,
            None if create => {
                let key = random()?;
                self.write("evaluator.key", &key, false)?;
                key.to_vec()
            }
            _ => return Err("missing or invalid MEN evaluator key".into()),
        };
        Ok(hmac::Key::new(hmac::HMAC_SHA256, &secret))
    }
    // A synced temporary file prevents an interrupted write from occupying
    // an immutable revision name. Only the current pointer may be replaced.
    fn write(&self, name: &str, bytes: &[u8], replace: bool) -> Result<()> {
        let temp = format!(".pending-{}", sha256(&random()?));
        use rustix::fs::{self, AtFlags, RenameFlags};
        let mut file = self.open(&temp, libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL)?;
        let write = (|| -> io::Result<()> {
            file.write_all(bytes)?;
            file.sync_all()?;
            if replace {
                fs::renameat(&self.0, temp.as_str(), &self.0, name)?;
            } else {
                // A hard-link plus unlink would briefly give an immutable
                // file two names. After a crash that file would fail nlink.
                fs::renameat_with(
                    &self.0,
                    temp.as_str(),
                    &self.0,
                    name,
                    RenameFlags::NOREPLACE,
                )?;
            }
            Ok(())
        })();
        if write.is_err() {
            let _ = fs::unlinkat(&self.0, temp.as_str(), AtFlags::empty());
        }
        write?;
        fs::fsync(&self.0)?;
        Ok(())
    }
}

fn pointer(key: &hmac::Key, id: &str) -> Vec<u8> {
    let mac = hmac::sign(key, format!("atlas-men-current-v1/{id}").as_bytes());
    [id.as_bytes(), mac.as_ref()].concat()
}

fn genesis(routes: &str) -> Revision {
    Revision {
        weights: DEFAULTS,
        loss: LOSS_DEFAULTS,
        id: sha256(format!("{LEGACY}:{routes}").as_bytes()),
        action: Action::Default,
        parent: None,
        undo: None,
    }
}

fn valid_id(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

fn current(store: Option<&Dir>, routes: &str) -> Result<Revision> {
    let genesis = genesis(routes);
    let Some(store) = store else {
        return Ok(genesis);
    };
    let Some(pointer) = store.read(&format!("current-{routes}"))? else {
        return Ok(genesis);
    };
    if pointer.len() != 96 || !pointer[..64].iter().all(u8::is_ascii_hexdigit) {
        return Err("invalid MEN revision pointer".into());
    }
    // A prior snapshot is not authority to reactivate that revision.
    let id = std::str::from_utf8(&pointer[..64])?.to_owned();
    let key = store.key(false)?;
    hmac::verify(
        &key,
        format!("atlas-men-current-v1/{id}").as_bytes(),
        &pointer[64..],
    )
    .map_err(|_| "unauthenticated MEN pointer")?;
    read_revision(store, routes, &id)
}

fn read_revision(store: &Dir, routes: &str, id: &str) -> Result<Revision> {
    if !valid_id(id) {
        return Err("invalid MEN revision id".into());
    }
    let stock = genesis(routes);
    if id == stock.id {
        return Ok(stock);
    }
    let key = store.key(false)?;
    let image = store
        .read(&format!("{id}.json"))?
        .ok_or("missing MEN revision")?;
    let signed: Snapshot = serde_json::from_slice(&image)?;
    let canonical = serde_json::to_vec(&signed.receipt)?;
    if !valid_id(&signed.receipt.parent_digest)
        || signed
            .receipt
            .undo
            .as_deref()
            .is_some_and(|id| !valid_id(id))
        || signed.receipt.routes_digest != routes
        || sha256(&canonical) != id
        || serde_json::to_vec(&signed)? != image
    {
        return Err("MEN receipt does not match the revision".into());
    }
    hmac::verify(&key, &canonical, &signed.mac).map_err(|_| "unauthenticated MEN revision")?;
    let receipt = signed.receipt;
    let mut weights = [0; 4];
    let mut loss = LOSS_DEFAULTS;
    let action = match (receipt.schema.as_str(), receipt.action) {
        (LEGACY, None) if receipt.undo.is_none() => Action::Legacy,
        (SCHEMA, Some(Action::Rollback)) => Action::Rollback,
        (SCHEMA, Some(op @ (Action::Optimize | Action::Reset))) if receipt.undo.is_none() => op,
        _ => return Err("unknown MEN receipt format".into()),
    };
    for (i, bytes) in receipt.images.iter().enumerate() {
        if action == Action::Legacy {
            weights[i] = Leaf::verify(bytes)?.weight();
        } else {
            let route = RouteProgram::verify(bytes)?;
            weights[i] = route.weight();
            loss[i] = route.loss_quarters();
        }
    }
    validate(weights, loss)?;
    let undo = if action == Action::Rollback {
        receipt.undo
    } else {
        Some(receipt.parent_digest.clone())
    };
    Ok(Revision {
        weights,
        loss,
        id: id.to_owned(),
        action,
        parent: Some(receipt.parent_digest),
        undo,
    })
}

pub fn history(dir: &Path, base: &Revision) -> Result<Vec<Revision>> {
    let root = Dir::client(dir)?;
    let routes = root.routes()?;
    let store = root.store(false)?;
    let mut rev = current(store.as_ref(), &routes)?;
    if &rev != base {
        return Err("stale MEN history".into());
    }
    let mut records = vec![rev.clone()];
    while records.len() < 8 {
        let Some(parent) = rev.parent else {
            break;
        };
        rev = read_revision(store.as_ref().ok_or("missing MEN store")?, &routes, &parent)?;
        records.push(rev.clone());
    }
    Ok(records)
}

pub fn previous(dir: &Path, base: &Revision) -> Result<Option<Revision>> {
    let Some(id) = &base.undo else {
        return Ok(None);
    };
    let root = Dir::client(dir)?;
    let routes = root.routes()?;
    let store = root.store(false)?.ok_or("missing MEN store")?;
    if current(Some(&store), &routes)? != *base {
        return Err("stale MEN history".into());
    }
    Ok(Some(read_revision(&store, &routes, id)?))
}

pub fn load(dir: &Path) -> Result<Revision> {
    let root = Dir::client(dir)?;
    current(root.store(false)?.as_ref(), &root.routes()?)
}

#[cfg(test)]
fn publish(dir: &Path, base: &Revision, weights: [u16; 4], evidence: &[u8]) -> Result<Revision> {
    commit(
        dir,
        base,
        weights,
        LOSS_DEFAULTS,
        Action::Optimize,
        evidence,
    )
}

pub fn commit(
    dir: &Path,
    base: &Revision,
    weights: [u16; 4],
    loss: [u16; 4],
    action: Action,
    evidence: &[u8],
) -> Result<Revision> {
    validate(weights, loss)?;
    let undo = match action {
        Action::Optimize => None,
        Action::Reset if (weights, loss) == (DEFAULTS, LOSS_DEFAULTS) => None,
        Action::Rollback => {
            let prev = previous(dir, base)?.ok_or("no previous revision")?;
            if (weights, loss) != (prev.weights, prev.loss) {
                return Err("rollback target mismatch".into());
            }
            prev.undo
        }
        _ => return Err("invalid revision action".into()),
    };
    let root = Dir::client(dir)?;
    root.0.try_lock()?;
    let routes = root.routes()?;
    let existing = root.store(false)?;
    if current(existing.as_ref(), &routes)? != *base {
        return Err("stale MEN revision".into());
    }
    if weights == base.weights && loss == base.loss && action != Action::Rollback {
        return Ok(base.clone());
    }
    if evidence.is_empty() {
        return Err("missing MEN evidence".into());
    }
    let mut images = [const { Vec::new() }; 4];
    for (i, &w) in weights.iter().enumerate() {
        let old = RouteProgram::from_weights(base.weights[i], base.loss[i])?;
        let next = old.edit(w)?.with_loss(loss[i])?;
        if RouteProgram::verify(next.bytes())? != next
            || (next.weight(), next.loss_quarters()) != (w, loss[i])
        {
            return Err("edited MEN program did not match proposal".into());
        }
        images[i] = next.bytes().to_vec();
    }
    let receipt = Receipt {
        schema: SCHEMA.to_owned(),
        parent_digest: base.id.clone(),
        routes_digest: routes.clone(),
        evidence_digest: sha256(evidence),
        images,
        action: Some(action),
        undo: undo.clone(),
    };
    let store = root.store(true)?.ok_or("missing MEN revision store")?;
    let canonical = serde_json::to_vec(&receipt)?;
    let id = sha256(&canonical);
    let key = store.key(true)?;
    let mac = hmac::sign(&key, &canonical).as_ref().try_into()?;
    let image = serde_json::to_vec(&Snapshot { receipt, mac })?;
    let name = format!("{id}.json");
    match store.read(&name)? {
        Some(other) if other != image => return Err("MEN revision already exists".into()),
        None => store.write(&name, &image, false)?,
        _ => (),
    }
    if root.routes()? != routes || current(Some(&store), &routes)? != *base {
        return Err("stale MEN revision".into());
    }
    store.write(&format!("current-{routes}"), &pointer(&key, &id), true)?;
    Ok(Revision {
        weights,
        loss,
        id,
        action,
        parent: Some(base.id.clone()),
        undo: if action == Action::Rollback {
            undo
        } else {
            Some(base.id.clone())
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        fs,
        os::unix::fs::{PermissionsExt, symlink},
    };
    use tempfile::TempDir;

    fn fixture() -> Result<TempDir> {
        let d = tempfile::tempdir()?;
        fs::set_permissions(d.path(), fs::Permissions::from_mode(0o700))?;
        let mut routes = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(d.path().join("routes.json"))?;
        routes.write_all(br#"{"peers":[]}"#)?;
        Ok(d)
    }

    fn candidate() -> [u16; 4] {
        let mut w = DEFAULTS;
        w[1] += 1;
        w
    }

    #[test]
    fn stale_writers_and_bad_weights_never_advance_pointer() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let base = load(dir)?;
        assert!(!dir.join("zero").exists());
        assert!(publish(dir, &base, [1; 4], b"bad").is_err());
        assert!(publish(dir, &base, candidate(), b"").is_err());
        let first = publish(dir, &base, candidate(), b"test")?;
        assert_eq!(load(dir)?, first);
        assert!(publish(dir, &base, DEFAULTS, b"reset").is_err());
        let path = dir.join(format!("zero/{}.json", first.id));
        let snapshot = fs::read(&path)?;
        let reset = publish(dir, &first, DEFAULTS, b"reset")?;
        assert_eq!(load(dir)?, reset);
        assert_eq!(reset.weights, base.weights);
        assert_ne!(reset.id, base.id);
        assert_eq!(fs::read(path)?, snapshot);
        fs::write(dir.join("routes.json"), b"changed")?;
        assert_ne!(load(dir)?.id, reset.id);
        assert!(publish(dir, &reset, candidate(), b"old").is_err());
        Ok(())
    }

    #[test]
    fn cannot_redirect_a_pointer_to_a_previous_snapshot() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let first = publish(dir, &load(dir)?, candidate(), b"test")?;
        publish(dir, &first, DEFAULTS, b"reset")?;
        let root = Dir::client(dir)?;
        let store = root.store(false)?.unwrap();
        let name = format!("current-{}", root.routes()?);
        let mut altered = store.read(&name)?.unwrap();
        altered[..64].copy_from_slice(first.id.as_bytes());
        store.write(&name, &altered, true)?;
        assert!(load(dir).is_err());
        Ok(())
    }

    #[test]
    fn tamper_and_forged_weight_change_are_refused() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let rev = publish(dir, &load(dir)?, candidate(), b"test")?;
        let path = dir.join(format!("zero/{}.json", rev.id));
        let mut snapshot: Snapshot = serde_json::from_slice(&fs::read(&path)?)?;
        snapshot.mac[0] ^= 1;
        fs::write(&path, serde_json::to_vec(&snapshot)?)?;
        assert!(load(dir).is_err());
        assert!(publish(dir, &rev, DEFAULTS, b"reset").is_err());
        // Even a valid HMAC cannot authorise a weight outside the MEN guardrails.
        let store = Dir::client(dir)?.store(false)?.unwrap();
        snapshot.receipt.images[0] = RouteProgram::new(1)?.bytes().to_vec();
        let bytes = serde_json::to_vec(&snapshot.receipt)?;
        snapshot.mac = hmac::sign(&store.key(false)?, &bytes).as_ref().try_into()?;
        let id = sha256(&bytes);
        store.write(
            &format!("{id}.json"),
            &serde_json::to_vec(&snapshot)?,
            false,
        )?;
        store.write(
            &format!("current-{}", snapshot.receipt.routes_digest),
            &pointer(&store.key(false)?, &id),
            true,
        )?;
        assert!(load(dir).is_err());
        Ok(())
    }

    #[test]
    fn refuses_symlinks_and_insecure_permissions() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let base = load(dir)?;
        let other = fixture()?;
        symlink(other.path(), dir.join("zero"))?;
        assert!(publish(dir, &base, candidate(), b"test").is_err());
        fs::remove_file(dir.join("zero"))?;
        let rev = publish(dir, &base, candidate(), b"test")?;
        let key = dir.join("zero/evaluator.key");
        fs::set_permissions(&key, fs::Permissions::from_mode(0o644))?;
        assert!(load(dir).is_err());
        fs::remove_file(&key)?;
        symlink(dir.join("routes.json"), key)?;
        assert!(publish(dir, &rev, DEFAULTS, b"reset").is_err());
        Ok(())
    }

    #[test]
    fn simultaneous_publications_have_one_winner() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let base = load(dir)?;
        let barrier = std::sync::Barrier::new(4);
        let winners = std::thread::scope(|s| {
            let handles: Vec<_> = (0..4)
                .map(|_| {
                    s.spawn(|| {
                        barrier.wait();
                        publish(dir, &base, candidate(), b"test")
                    })
                })
                .collect();
            handles
                .into_iter()
                .filter_map(|h| h.join().unwrap().ok())
                .collect::<Vec<_>>()
        });
        assert_eq!(winners, vec![load(dir)?]);
        Ok(())
    }
    #[test]
    fn verified_legacy_record_can_be_updated_and_restored_without_rewriting_it() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let root = Dir::client(dir)?;
        let store = root.store(true)?.unwrap();
        let routes = root.routes()?;
        let key = store.key(true)?;
        let images = candidate().map(|weight| Leaf::new(weight).unwrap().bytes().to_vec());
        // Construct the 0.42 wire representation without using the new serializer.
        let original = format!(
            r#"{{"schema":"atlas-men-a64-v1","parent_digest":"{}","routes_digest":"{}","evidence_digest":"{}","images":{}}}"#,
            genesis(&routes).id,
            routes,
            sha256(b"legacy"),
            serde_json::to_string(&images)?
        );
        let id = sha256(original.as_bytes());
        let mac = hmac::sign(&key, original.as_bytes());
        let snapshot = format!(
            r#"{{"receipt":{},"mac":{}}}"#,
            original,
            serde_json::to_string(mac.as_ref())?
        );
        let name = format!("{id}.json");
        store.write(&name, snapshot.as_bytes(), false)?;
        store.write(&format!("current-{routes}"), &pointer(&key, &id), false)?;
        let old = load(dir)?;
        assert_eq!(old.action, Action::Legacy);
        assert_eq!(old.weights, candidate());
        assert_eq!(old.loss, LOSS_DEFAULTS);
        let new = commit(
            dir,
            &old,
            old.weights,
            [4, 6, 4, 4],
            Action::Optimize,
            b"loss proof",
        )?;
        assert_eq!(previous(dir, &new)?.unwrap(), old);
        assert!(
            commit(
                dir,
                &new,
                DEFAULTS,
                LOSS_DEFAULTS,
                Action::Rollback,
                b"wrong target"
            )
            .is_err()
        );
        let undo = commit(dir, &new, old.weights, old.loss, Action::Rollback, b"undo")?;
        assert_ne!(undo.id, id);
        assert_eq!(load(dir)?, undo);
        assert_eq!(store.read(&name)?.unwrap(), snapshot.as_bytes());
        assert_eq!(history(dir, &undo)?.len(), 4);
        assert_eq!(previous(dir, &undo)?.unwrap(), genesis(&routes));
        let reset = commit(
            dir,
            &undo,
            DEFAULTS,
            LOSS_DEFAULTS,
            Action::Rollback,
            b"undo again",
        )?;
        assert!(previous(dir, &reset)?.is_none());
        assert_eq!(history(dir, &reset)?.len(), 5);
        Ok(())
    }

    #[test]
    fn missing_parent_cannot_be_used_for_rollback() -> Result<()> {
        let d = fixture()?;
        let dir = d.path();
        let first = publish(dir, &load(dir)?, candidate(), b"first")?;
        let second = publish(dir, &first, DEFAULTS, b"second")?;
        fs::remove_file(dir.join(format!("zero/{}.json", first.id)))?;
        assert!(previous(dir, &second).is_err());
        assert!(history(dir, &second).is_err());
        assert_eq!(load(dir)?, second);
        Ok(())
    }
    #[test]
    fn immutable_publication_has_one_name_and_survives_collision() -> Result<()> {
        let d = fixture()?;
        let store = Dir::client(d.path())?.store(true)?.unwrap();
        store.write("fixture", b"one", false)?;
        assert!(store.write("fixture", b"two", false).is_err());
        assert_eq!(store.read("fixture")?.unwrap(), b"one");
        assert_eq!(fs::read_dir(d.path().join("zero"))?.count(), 1);
        assert_eq!(fs::metadata(d.path().join("zero/fixture"))?.nlink(), 1);
        Ok(())
    }
}
