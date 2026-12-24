use crate::{
    jobs::{Action, Ledger, Snapshot, Work},
    Fault, Owners, Result,
};
use aes_gcm::{
    aead::{Aead, Payload},
    Aes256Gcm, KeyInit, Nonce,
};
use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    io::{self, Write},
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
};

pub struct Store {
    path: PathBuf,
    _lock: File,
    cipher: Aes256Gcm,
    users: BTreeMap<String, Ledger>,
}

fn private_read(path: &Path, max: u64) -> io::Result<Vec<u8>> {
    let m = path.symlink_metadata()?;
    if !m.is_file() || m.permissions().mode() & 0o077 != 0 || m.len() > max {
        return Err(io::Error::other("Invalid private file or permissions"));
    }
    fs::read(path)
}

impl Store {
    pub fn open(path: PathBuf, owners: &Owners) -> io::Result<Self> {
        let meta = path.metadata()?;
        if !meta.is_dir() || meta.permissions().mode() & 0o077 != 0 {
            return Err(io::Error::other(
                "Create an owner-only state directory first",
            ));
        }
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .mode(0o600)
            .open(path.join("lock"))?;
        lock.try_lock()
            .map_err(|_| io::Error::other("State directory in use"))?;
        let records: Vec<_> = fs::read_dir(&path)?
            .map(|e| e.map(|v| v.path()))
            .collect::<io::Result<_>>()?;
        let keyfile = path.join("dot.key");
        if !keyfile.try_exists()? {
            if records
                .iter()
                .any(|p| p.extension().is_some_and(|e| e == "sealed"))
            {
                return Err(io::Error::other("Missing original Dot encryption key"));
            }
            let mut key = [0u8; 32];
            getrandom::getrandom(&mut key)
                .map_err(|_| io::Error::other("Randomness unavailable"))?;
            let mut f = OpenOptions::new()
                .create_new(true)
                .mode(0o600)
                .write(true)
                .open(&keyfile)?;
            f.write_all(&key)?;
            f.sync_all()?;
            File::open(&path)?.sync_all()?;
        }
        let cipher = Aes256Gcm::new_from_slice(&private_read(&keyfile, 32)?)
            .map_err(|_| io::Error::other("Invalid key"))?;
        let mut db = Store {
            path,
            _lock: lock,
            cipher,
            users: BTreeMap::new(),
        };
        for path in records {
            if !path.extension().is_some_and(|e| e == "sealed") {
                continue;
            }
            let id = path
                .file_stem()
                .and_then(|v| v.to_str())
                .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
                .ok_or(io::Error::other("Invalid record name"))?;
            if !owners.allows(id) {
                continue;
            }
            let data = private_read(&path, 2 * 1024 * 1024)?;
            let nonce = data
                .get(..12)
                .ok_or(io::Error::other("Short encrypted record"))?;
            let plain = db
                .cipher
                .decrypt(
                    Nonce::from_slice(nonce),
                    Payload {
                        msg: &data[12..],
                        aad: id.as_bytes(),
                    },
                )
                .map_err(|_| io::Error::other("Encrypted Dot record could not be authenticated"))?;
            let mut ledger: Ledger = serde_json::from_slice(&plain)
                .map_err(|_| io::Error::other("Unreadable Dot record"))?;
            if ledger.recover() {
                db.save(id, &ledger)?;
            }
            db.users.insert(id.into(), ledger);
        }
        Ok(db)
    }

    fn save(&self, id: &str, data: &Ledger) -> io::Result<()> {
        let mut nonce = [0u8; 12];
        getrandom::getrandom(&mut nonce).map_err(|_| io::Error::other("Randomness unavailable"))?;
        let encrypted = self
            .cipher
            .encrypt(
                Nonce::from_slice(&nonce),
                Payload {
                    msg: &serde_json::to_vec(data)?,
                    aad: id.as_bytes(),
                },
            )
            .map_err(|_| io::Error::other("Encryption failed"))?;
        let tmp = self.path.join("pending");
        let mut f = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&tmp)?;
        f.write_all(&nonce)?;
        f.write_all(&encrypted)?;
        f.sync_all()?;
        fs::rename(tmp, self.path.join(format!("{id}.sealed")))?;
        File::open(&self.path)?.sync_all()
    }

    pub fn snapshot(&self, id: &str) -> Snapshot {
        self.users
            .get(id)
            .map(|u| u.state.clone())
            .unwrap_or_default()
    }

    pub fn apply(&mut self, id: &str, action: Action, now: u64) -> Result<Snapshot> {
        if self.users.len() >= 64 && !self.users.contains_key(id) {
            return Err(Fault::Busy);
        }
        let mut ledger = self.users.get(id).cloned().unwrap_or_default();
        if ledger.apply(action, now)? {
            self.save(id, &ledger).map_err(|_| Fault::Unavailable)?;
            self.users.insert(id.into(), ledger);
        }
        Ok(self.snapshot(id))
    }

    pub fn claim(&mut self, now: u64, owners: &Owners) -> io::Result<Option<(String, Work)>> {
        for (id, user) in &self.users {
            if !owners.allows(id) {
                continue;
            }
            let mut ledger = user.clone();
            if let Some(work) = ledger.claim(now) {
                let owner = id.clone();
                self.save(&owner, &ledger)?;
                self.users.insert(owner.clone(), ledger);
                return Ok(Some((owner, work)));
            }
        }
        Ok(None)
    }

    pub fn finish(
        &mut self,
        owner: &str,
        work: &Work,
        result: crate::net::Report,
        now: u64,
    ) -> io::Result<()> {
        let Some(mut ledger) = self.users.get(owner).cloned() else {
            return Ok(());
        };
        if ledger.finish(work.ticket, result, now) {
            self.save(owner, &ledger)?;
            self.users.insert(owner.into(), ledger);
        }
        Ok(())
    }
}
