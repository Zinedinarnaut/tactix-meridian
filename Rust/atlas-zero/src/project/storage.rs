// SPDX-License-Identifier: Apache-2.0
//! Modified Rust port of zerolang 02fe899, src/{receipt/key,store/store}.ts.
//! Directory handles keep all reads and atomic publications inside the opened
//! tree. No evaluator secret or held-out case is read from a project.
use super::{Result, hex, random};
use rustix::{
    fs::{self, AtFlags, Mode, OFlags, RenameFlags},
    io::Errno,
    process::geteuid,
};
use std::{
    fs::File,
    io::{Read, Write},
    os::unix::fs::MetadataExt,
    path::{Component, Path, PathBuf},
};

const SAFE: OFlags = OFlags::NOFOLLOW
    .union(OFlags::CLOEXEC)
    .union(OFlags::NONBLOCK);

pub(super) fn absolute(text: &str) -> Result<PathBuf> {
    let path = Path::new(text);
    if text.is_empty()
        || text.contains("//")
        || text.ends_with('/')
        || text.split('/').any(|c| c == "." || c == "..")
        || text.chars().any(char::is_control)
    {
        return Err("use a canonical path with no dot components or empty names".into());
    }
    let mut full = std::env::current_dir()?;
    full.push(path);
    // Darwin exposes the standard temp directories using these system links.
    // Only map the fixed prefixes. Never resolve user-controlled symlinks.
    #[cfg(target_vendor = "apple")]
    for name in ["/tmp", "/var", "/etc"] {
        if let Ok(rest) = full.strip_prefix(name) {
            let target = Path::new("/private").join(&name[1..]);
            if Path::new("/").join(std::fs::read_link(name)?) != target {
                return Err("unexpected system path".into());
            }
            return Ok(target.join(rest));
        }
    }
    Ok(full)
}

pub(super) struct Dir(File);

impl Dir {
    // Check the actual directory identities too. Spelling alone is ambiguous
    // on case-insensitive and Unicode-normalizing filesystems.
    pub(super) fn contains(&self, other: &Dir) -> Result<bool> {
        let identity = |dir: &File| -> Result<_> {
            let metadata = dir.metadata()?;
            Ok((metadata.dev(), metadata.ino()))
        };
        let root = identity(&self.0)?;
        let mut node = other.0.try_clone()?;
        let mut current = identity(&node)?;
        for _ in 0..1024 {
            if current == root {
                return Ok(true);
            }
            node = File::from(fs::openat(
                &node,
                "..",
                SAFE | OFlags::DIRECTORY | OFlags::RDONLY,
                Mode::empty(),
            )?);
            let parent = identity(&node)?;
            if parent == current {
                return Ok(false);
            }
            current = parent;
        }
        Err("directory nesting limit exceeded".into())
    }

    fn parent(path: &Path) -> Result<(Self, &str)> {
        let mut dir = File::open("/")?;
        for part in path
            .parent()
            .ok_or("expected a file or folder name")?
            .components()
        {
            match part {
                Component::RootDir => (),
                Component::Normal(name) => {
                    dir = File::from(fs::openat(
                        &dir,
                        name,
                        SAFE | OFlags::DIRECTORY | OFlags::RDONLY,
                        Mode::empty(),
                    )?);
                }
                _ => return Err("unexpected path component".into()),
            }
        }
        Ok((
            Self(dir),
            path.file_name()
                .and_then(|n| n.to_str())
                .ok_or("invalid filename")?,
        ))
    }

    pub(super) fn open(path: &Path, create: bool, exclusive: bool) -> Result<Self> {
        let (parent, name) = Self::parent(path)?;
        if create {
            match fs::mkdirat(&parent.0, name, Mode::RWXU) {
                Err(Errno::EXIST) if !exclusive => (),
                Err(e) => return Err(e.into()),
                Ok(()) => fs::fsync(&parent.0)?,
            }
        }
        parent.child(name)
    }

    pub(super) fn child(&self, name: &str) -> Result<Self> {
        let dir = File::from(fs::openat(
            &self.0,
            name,
            SAFE | OFlags::DIRECTORY | OFlags::RDONLY,
            Mode::empty(),
        )?);
        let meta = dir.metadata()?;
        if meta.uid() != geteuid().as_raw() || meta.mode() & 0o077 != 0 {
            return Err("private directory required (mode 0700)".into());
        }
        Ok(Self(dir))
    }

    pub(super) fn create_child(&self, name: &str) -> Result<Self> {
        fs::mkdirat(&self.0, name, Mode::RWXU)?;
        fs::fsync(&self.0)?;
        self.child(name)
    }

    pub(super) fn lock(&self) -> Result<()> {
        self.0.try_lock().map_err(|_| "project busy".into())
    }

    fn read(&self, name: &str, limit: usize, private: bool) -> Result<Vec<u8>> {
        let file = File::from(fs::openat(
            &self.0,
            name,
            SAFE | OFlags::RDONLY,
            Mode::empty(),
        )?);
        let meta = file.metadata()?;
        if !meta.is_file()
            || meta.nlink() != 1
            || meta.len() > limit as u64
            || (private && (meta.uid() != geteuid().as_raw() || meta.mode() & 0o077 != 0))
        {
            return Err("invalid artifact, size or permissions".into());
        }
        let mut data = Vec::new();
        file.take(limit as u64 + 1).read_to_end(&mut data)?;
        if data.len() as u64 != meta.len() {
            return Err("artifact changed".into());
        }
        Ok(data)
    }

    pub(super) fn artifact(&self, name: &str, limit: usize) -> Result<Vec<u8>> {
        self.read(name, limit, true)
    }

    pub(super) fn import(path: &str, limit: usize) -> Result<Vec<u8>> {
        let full = absolute(path)?;
        let (parent, name) = Self::parent(&full)?;
        parent.read(name, limit, false)
    }

    // Sync contents and rename a fresh entry. A published immutable object is never overwritten.
    pub(super) fn put(&self, name: &str, data: &[u8], replace: bool) -> Result<()> {
        let temp = format!(".tmp-{}", hex(&random()?));
        let mut file = File::from(fs::openat(
            &self.0,
            temp.as_str(),
            SAFE | OFlags::CREATE | OFlags::EXCL | OFlags::WRONLY,
            Mode::RUSR | Mode::WUSR,
        )?);
        let result = (|| -> Result<()> {
            file.write_all(data)?;
            file.sync_all()?;
            if replace {
                fs::renameat(&self.0, temp.as_str(), &self.0, name)?;
            } else {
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
        if result.is_err() {
            let _ = fs::unlinkat(&self.0, temp.as_str(), AtFlags::empty());
        }
        result?;
        fs::fsync(&self.0)?;
        Ok(())
    }
    pub(super) fn optional(&self, name: &str, limit: usize) -> Result<Option<Vec<u8>>> {
        match fs::statat(&self.0, name, AtFlags::SYMLINK_NOFOLLOW) {
            Err(Errno::NOENT) => Ok(None),
            Err(e) => Err(e.into()),
            Ok(_) => self.artifact(name, limit).map(Some),
        }
    }
    pub(super) fn snapshot(&self, id: &str, image: &[u8], receipt: &[u8]) -> Result<()> {
        let temp = format!(".pending-{}", hex(&random()?));
        let dir = self.create_child(&temp)?;
        let mut published = false;
        let result = (|| -> Result<()> {
            dir.put("app", image, false)?;
            dir.put("receipt.json", receipt, false)?;
            match fs::renameat_with(&self.0, temp.as_str(), &self.0, id, RenameFlags::NOREPLACE) {
                Ok(()) => {
                    published = true;
                    fs::fsync(&self.0)?;
                }
                Err(Errno::EXIST) => {
                    let existing = self.child(id)?;
                    if existing.artifact("app", 128)? != image
                        || existing.artifact("receipt.json", 4096)? != receipt
                    {
                        return Err("immutable revision collision".into());
                    }
                    return Ok(());
                }
                Err(e) => return Err(e.into()),
            }
            Ok(())
        })();
        if !published {
            let _ = fs::unlinkat(&dir.0, "app", AtFlags::empty());
            let _ = fs::unlinkat(&dir.0, "receipt.json", AtFlags::empty());
            let _ = fs::unlinkat(&self.0, temp.as_str(), AtFlags::REMOVEDIR);
        }
        result
    }
}
