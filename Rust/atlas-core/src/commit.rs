//! Commit already sealed Dot and session records. Keys stay in CryptoKit.
//! Anchor work to the prepared directory descriptor, even during a profile move.
use std::{
    ffi::{CStr, CString, OsStr},
    fs::{File, OpenOptions, Permissions},
    io::{self, Read, Write},
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
        io::{AsRawFd, FromRawFd, IntoRawFd},
    },
    path::Path,
    time::SystemTime,
};

const SESSION: &CStr = c"browser-session.ctvault";
const DOT: &CStr = c"dot-chat.ctvault";
const HEADER: &[u8] = b"CTOSVLT\x01";

#[derive(Debug, PartialEq, Eq)]
#[repr(i32)]
enum Error {
    Invalid = 1,
    Conflict = 2,
    Access = 3,
    Verification = 4,
}
impl From<io::Error> for Error {
    fn from(_: io::Error) -> Self {
        Self::Access
    }
}

fn open_at(dir: &File, name: &CStr, flags: i32) -> io::Result<File> {
    // SAFETY: fixed single-component names, live directory and promoted mode_t.
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            flags | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK,
            0o600 as libc::c_int,
        )
    };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: openat returned a new descriptor whose ownership we transfer once.
    Ok(unsafe { File::from_raw_fd(fd) })
}

fn matches_file(dir: &File, name: &CStr, bytes: &[u8]) -> Result<bool, Error> {
    let mut file = match open_at(dir, name, libc::O_RDONLY) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(bytes.is_empty()),
        Err(_) => return Err(Error::Access),
    };
    let meta = file.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 {
        return Err(Error::Access);
    }
    if bytes.is_empty() || meta.len() != bytes.len() as u64 {
        return Ok(false);
    }
    let mut buffer = [0u8; 16 * 1024];
    for part in bytes.chunks(buffer.len()) {
        file.read_exact(&mut buffer[..part.len()])?;
        if part != &buffer[..part.len()] {
            return Ok(false);
        }
    }
    Ok(file.read(&mut buffer[..1])? == 0)
}

// Keep the same fsync + atomic rename + directory fsync contract as
// SecureVaultFiles. File::sync_all uses F_FULLFSYNC on Apple platforms.
fn sync(file: &File) -> io::Result<()> {
    loop {
        // SAFETY: the file owns this descriptor for the duration of the call.
        if unsafe { libc::fsync(file.as_raw_fd()) } == 0 {
            return Ok(());
        }
        let error = io::Error::last_os_error();
        if error.kind() != io::ErrorKind::Interrupted {
            return Err(error);
        }
    }
}

fn commit_record(
    record: &CStr,
    directory: &[u8],
    expected: &[u8],
    payload: &[u8],
) -> Result<(), Error> {
    // Keep the existing CTOSVLT format: version, GCM nonce, ciphertext and tag.
    let envelope = |bytes: &[u8]| bytes.len() > HEADER.len() + 12 + 16 && bytes.starts_with(HEADER);
    if !envelope(payload) || (!expected.is_empty() && !envelope(expected)) {
        return Err(Error::Invalid);
    }
    // A trailing slash would cause the OS to follow a final directory symlink.
    let end = directory
        .iter()
        .rposition(|&b| b != b'/')
        .ok_or(Error::Invalid)?;
    let raw = &directory[..=end];
    if raw[0] != b'/' || raw.contains(&0) || raw.ends_with(b"/.") || raw.ends_with(b"/..") {
        return Err(Error::Invalid);
    }
    // A session save may race the Dot queue within this process. Serialize
    // these short commits before attempting the inter-process directory lock.
    static WRITERS: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _writer = WRITERS.lock().map_err(|_| Error::Access)?;
    let dir = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(Path::new(OsStr::from_bytes(raw)))?;
    let meta = dir.metadata()?;
    // SAFETY: geteuid has no arguments or failure case.
    if meta.mode() & 0o077 != 0 || meta.uid() != unsafe { libc::geteuid() } {
        return Err(Error::Access);
    }
    // Serialize other Rust writers, including a different Atlas process.
    // Swift also orders reads, history resets and profile shutdown on its queue.
    dir.try_lock().map_err(|_| Error::Conflict)?;
    if expected == payload {
        return if matches_file(&dir, record, expected)? {
            Ok(())
        } else {
            Err(Error::Conflict)
        };
    }
    let stamp = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_err(|_| Error::Access)?
        .as_nanos();
    let name = CString::new(format!(".pending-atlas-{}-{stamp}", std::process::id()))
        .map_err(|_| Error::Invalid)?;
    let mut file = open_at(&dir, &name, libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL)?;
    let fd = dir.as_raw_fd();
    let result = (|| {
        file.write_all(payload)?;
        file.set_permissions(Permissions::from_mode(0o600))?;
        sync(&file)?;
        // SAFETY: move ownership out of File and close the descriptor just once.
        if unsafe { libc::close(file.into_raw_fd()) } != 0 {
            return Err(Error::Access);
        }
        if !matches_file(&dir, &name, payload)? {
            return Err(Error::Verification);
        }
        if !matches_file(&dir, record, expected)? {
            return Err(Error::Conflict);
        }
        // SAFETY: both names are single components under the same open directory.
        #[cfg(target_vendor = "apple")]
        let status = unsafe {
            let flags = if expected.is_empty() {
                libc::RENAME_EXCL
            } else {
                0
            };
            libc::renameatx_np(fd, name.as_ptr(), fd, record.as_ptr(), flags)
        };
        #[cfg(not(target_vendor = "apple"))]
        let status = unsafe { libc::renameat(fd, name.as_ptr(), fd, record.as_ptr()) };
        if status != 0 {
            return Err(Error::Access);
        }
        // Match SecureVaultFiles on filesystems without directory fsync.
        let _ = sync(&dir);
        Ok(())
    })();
    if result.is_err() {
        // SAFETY: only clean up the file this call created exclusively.
        unsafe {
            libc::unlinkat(fd, name.as_ptr(), 0);
        }
    }
    result
}

/// # Safety
/// Non-empty inputs must remain readable and immutable until the call returns.
/// No pointers are retained. Only the existing and proposed ciphertext are compared.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_commit(
    directory: *const u8,
    directory_len: usize,
    expected: *const u8,
    expected_len: usize,
    payload: *const u8,
    payload_len: usize,
) -> i32 {
    unsafe {
        dispatch(
            DOT,
            (directory, directory_len),
            (expected, expected_len),
            (payload, payload_len),
        )
    }
}

/// # Safety
/// Same borrowed-buffer contract as atlas_dot_commit. This entry point
/// always targets the browser session, never an arbitrary caller-supplied name.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_session_commit(
    directory: *const u8,
    directory_len: usize,
    expected: *const u8,
    expected_len: usize,
    payload: *const u8,
    payload_len: usize,
) -> i32 {
    unsafe {
        dispatch(
            SESSION,
            (directory, directory_len),
            (expected, expected_len),
            (payload, payload_len),
        )
    }
}

unsafe fn dispatch(
    record: &CStr,
    (directory, directory_len): (*const u8, usize),
    (expected, expected_len): (*const u8, usize),
    (payload, payload_len): (*const u8, usize),
) -> i32 {
    let bytes = |ptr: *const u8, len: usize| {
        if len == 0 {
            Some(&[][..])
        } else if ptr.is_null() || len > isize::MAX as usize {
            None
        } else {
            // SAFETY: the caller provides valid borrowed buffers per the ABI above.
            Some(unsafe { std::slice::from_raw_parts(ptr, len) })
        }
    };
    match (
        bytes(directory, directory_len),
        bytes(expected, expected_len),
        bytes(payload, payload_len),
    ) {
        (Some(path), Some(old), Some(new)) => {
            commit_record(record, path, old, new).map_or_else(|error| error as i32, |_| 0)
        }
        _ => Error::Invalid as i32,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        fs,
        os::unix::fs::{DirBuilderExt, symlink},
        path::PathBuf,
    };

    fn commit(directory: &[u8], expected: &[u8], payload: &[u8]) -> Result<(), Error> {
        commit_record(DOT, directory, expected, payload)
    }

    #[test]
    fn session_and_dot_are_independent_and_no_op_still_verifies() {
        let vault = Vault::new();
        let session = vault.0.join("browser-session.ctvault");
        let old = record(1);
        let new = record(2);
        std::thread::scope(|scope| {
            scope.spawn(|| commit(vault.bytes(), &[], &new).unwrap());
            commit_record(SESSION, vault.bytes(), &[], &old).unwrap();
        });
        let ino = fs::metadata(&session).unwrap().ino();
        commit_record(SESSION, vault.bytes(), &old, &old).unwrap();
        assert_eq!(ino, fs::metadata(&session).unwrap().ino());
        assert_eq!(
            commit_record(SESSION, vault.bytes(), &new, &new),
            Err(Error::Conflict)
        );
        assert_eq!(
            commit_record(SESSION, vault.bytes(), &new, &old),
            Err(Error::Conflict)
        );
        assert_eq!(fs::read(&session).unwrap(), old);
        assert_eq!(fs::read(vault.record()).unwrap(), new);
        assert_eq!(vault.count(), 2);
    }

    struct Vault(PathBuf);
    impl Vault {
        fn new() -> Self {
            // Parallel tests can share a clock tick, even at nanosecond precision.
            use std::sync::atomic::{AtomicUsize, Ordering};
            static NEXT: AtomicUsize = AtomicUsize::new(0);
            let n = NEXT.fetch_add(1, Ordering::Relaxed);
            let stamp = SystemTime::now()
                .duration_since(SystemTime::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let path = std::env::temp_dir()
                .join(format!("atlas-dot-test-{}-{stamp}-{n}", std::process::id()));
            fs::DirBuilder::new().mode(0o700).create(&path).unwrap();
            Self(path)
        }
        fn bytes(&self) -> &[u8] {
            self.0.as_os_str().as_bytes()
        }
        fn record(&self) -> PathBuf {
            self.0.join("dot-chat.ctvault")
        }
        fn count(&self) -> usize {
            fs::read_dir(&self.0).unwrap().count()
        }
    }
    impl Drop for Vault {
        fn drop(&mut self) {
            fs::remove_dir_all(&self.0).unwrap();
        }
    }
    fn record(tag: u8) -> Vec<u8> {
        [HEADER, &[tag; 40_000]].concat()
    }

    #[test]
    fn creates_private_archive_and_replaces_only_authenticated_snapshot() {
        let vault = Vault::new();
        let old = record(1);
        let new = record(2);
        let path = vault.bytes();
        // SAFETY: borrowed input buffers live through the call, no previous record.
        assert_eq!(
            unsafe {
                atlas_dot_commit(
                    path.as_ptr(),
                    path.len(),
                    std::ptr::null(),
                    0,
                    old.as_ptr(),
                    old.len(),
                )
            },
            0
        );
        let previous = File::open(vault.record()).unwrap();
        commit(path, &old, &new).unwrap();
        let meta = fs::metadata(vault.record()).unwrap();
        assert_ne!(previous.metadata().unwrap().ino(), meta.ino());
        assert_eq!(meta.mode() & 0o777, 0o600);
        assert_eq!(fs::read(vault.record()).unwrap(), new);
        assert_eq!(vault.count(), 1);
    }

    #[test]
    fn stale_or_cleared_record_never_reappears_and_pending_files_are_cleaned() {
        let vault = Vault::new();
        let old = record(4);
        let mut stale = old.clone();
        *stale.last_mut().unwrap() ^= 1;
        let update = record(5);
        commit(vault.bytes(), &[], &old).unwrap();
        for expected in [&[][..], &stale[..]] {
            assert_eq!(
                commit(vault.bytes(), expected, &update),
                Err(Error::Conflict)
            );
            assert_eq!(fs::read(vault.record()).unwrap(), old);
            assert_eq!(vault.count(), 1);
        }
        fs::remove_file(vault.record()).unwrap();
        assert_eq!(commit(vault.bytes(), &old, &update), Err(Error::Conflict));
        assert_eq!(vault.count(), 0);
    }

    #[test]
    fn rejects_links_and_busy_or_public_directories() {
        let vault = Vault::new();
        let target = Vault::new();
        let body = record(6);
        commit(target.bytes(), &[], &body).unwrap();
        symlink(target.record(), vault.record()).unwrap();
        assert_eq!(commit(vault.bytes(), &body, &record(7)), Err(Error::Access));
        assert_eq!(vault.count(), 1);
        let link = vault.0.join("profile");
        symlink(&target.0, &link).unwrap();
        let path = [link.as_os_str().as_bytes(), b"/"].concat();
        assert_eq!(commit(&path, &body, &record(8)), Err(Error::Access));
        let guard = File::open(&target.0).unwrap();
        guard.try_lock().unwrap();
        assert_eq!(
            commit(target.bytes(), &body, &record(9)),
            Err(Error::Conflict)
        );
        drop(guard);
        fs::set_permissions(&target.0, Permissions::from_mode(0o755)).unwrap();
        assert_eq!(
            commit(target.bytes(), &body, &record(10)),
            Err(Error::Access)
        );
        assert_eq!(fs::read(target.record()).unwrap(), body);
    }

    #[test]
    fn rejects_wrong_or_truncated_envelopes_before_writing() {
        let vault = Vault::new();
        let new = record(1);
        for bad in [&new[..36], &[0u8; 128][..]] {
            assert_eq!(commit(vault.bytes(), &[], bad), Err(Error::Invalid));
            assert_eq!(commit(vault.bytes(), bad, &new), Err(Error::Invalid));
        }
        assert_eq!(commit(b"relative", &[], &new), Err(Error::Invalid));
        assert_eq!(vault.count(), 0);
    }
}
