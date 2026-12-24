//! Public, read-only release delivery. Signing keys never enter this directory.
use crate::error::{Error, Result};
use axum::{
    Router,
    body::Body,
    extract::{Path as RoutePath, State},
    http::{HeaderMap, HeaderValue, Method, StatusCode},
    response::Response,
    routing::get,
};
use std::{
    path::{Path, PathBuf},
    pin::Pin,
    sync::Arc,
    task::{Context, Poll},
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncSeekExt, ReadBuf},
    sync::{OwnedSemaphorePermit, Semaphore},
};
use tokio_util::io::ReaderStream;

const PREFIX: &str = "/v1/browser/updates/";
const MAX_ARCHIVE: u64 = 2 * 1_073_741_824;
const MAX_METADATA: u64 = 131_072;

pub struct Service {
    directory: PathBuf,
    #[cfg(unix)]
    owner: u32,
    slots: Arc<Semaphore>,
}
impl Service {
    pub fn open(directory: &Path) -> Result<Arc<Self>> {
        let metadata = std::fs::symlink_metadata(directory)
            .map_err(|_| Error::Invalid("The staged update directory is unavailable."))?;
        if !directory.is_absolute()
            || !metadata.file_type().is_dir()
            || metadata.file_type().is_symlink()
        {
            return Err(Error::Invalid(
                "Updates require an explicit regular directory.",
            ));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if metadata.permissions().mode() & 0o022 != 0 {
                return Err(Error::Invalid(
                    "The update directory must not be writable by other users.",
                ));
            }
        }
        let directory = std::fs::canonicalize(directory)
            .map_err(|_| Error::Invalid("The update directory is unavailable."))?;
        Ok(Arc::new(Self {
            directory,
            #[cfg(unix)]
            owner: {
                use std::os::unix::fs::MetadataExt;
                metadata.uid()
            },
            slots: Arc::new(Semaphore::new(8)),
        }))
    }
    fn trusted(&self, metadata: &std::fs::Metadata) -> bool {
        #[cfg(unix)]
        {
            use std::os::unix::fs::{MetadataExt, PermissionsExt};
            if metadata.uid() != self.owner || metadata.permissions().mode() & 0o022 != 0 {
                return false;
            }
        }
        !metadata.file_type().is_symlink()
    }
    fn file(&self, relative: &str) -> Result<(PathBuf, std::fs::Metadata)> {
        if !valid_relative(relative) {
            return Err(missing());
        }
        let root = std::fs::symlink_metadata(&self.directory).map_err(|_| missing())?;
        if !root.is_dir() || !self.trusted(&root) {
            return Err(missing());
        }
        let mut path = self.directory.clone();
        let mut parts = relative.split('/').peekable();
        let metadata = loop {
            let part = parts.next().ok_or_else(missing)?;
            path.push(part);
            let metadata = std::fs::symlink_metadata(&path).map_err(|_| missing())?;
            if !self.trusted(&metadata) {
                return Err(missing());
            }
            if parts.peek().is_none() {
                // Reject FIFOs/devices before any asynchronous open can block.
                if !metadata.is_file() {
                    return Err(missing());
                }
                break metadata;
            }
            if !metadata.is_dir() {
                return Err(missing());
            }
        };
        let canonical = std::fs::canonicalize(&path).map_err(|_| missing())?;
        if !canonical.starts_with(&self.directory) {
            return Err(missing());
        }
        Ok((canonical, metadata))
    }
}
fn missing() -> Error {
    Error::http(404, "This release is not available.")
}
fn valid_relative(value: &str) -> bool {
    if value.len() > 240
        || !value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-._/".contains(&b))
    {
        return false;
    }
    let parts: Vec<_> = value.split('/').collect();
    if parts
        .iter()
        .any(|p| p.is_empty() || p.starts_with('.') || p.ends_with('.'))
    {
        return false;
    }
    match parts.as_slice() {
        ["macos", "appcast.xml"] => true,
        ["macos" | "artifacts", file] => file.starts_with("Atlas-") && file.ends_with(".zip"),
        ["windows", "x64" | "arm64", "latest.json"] => true,
        _ => false,
    }
}
pub fn allowed(method: &Method, path: &str) -> bool {
    (*method == Method::GET || *method == Method::HEAD)
        && path.strip_prefix(PREFIX).is_some_and(valid_relative)
}
pub fn router(service: Arc<Service>) -> Router {
    Router::new()
        .route("/v1/browser/updates/{*relative}", get(deliver))
        .with_state(service)
}
struct Transfer {
    reader: tokio::io::Take<tokio::fs::File>,
    _permit: OwnedSemaphorePermit,
}
impl AsyncRead for Transfer {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buffer: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.get_mut().reader).poll_read(cx, buffer)
    }
}
fn interval(header: Option<&HeaderValue>, size: u64) -> std::result::Result<(u64, u64, bool), ()> {
    let Some(header) = header else {
        return Ok((0, size, false));
    };
    let value = header.to_str().map_err(|_| ())?;
    let value = value.strip_prefix("bytes=").ok_or(())?;
    if value.contains(',') || value.len() > 64 || size == 0 {
        return Err(());
    }
    let (start, end) = value.split_once('-').ok_or(())?;
    if !start
        .bytes()
        .chain(end.bytes())
        .all(|byte| byte.is_ascii_digit())
    {
        return Err(());
    }
    if start.is_empty() {
        let suffix = end.parse::<u64>().map_err(|_| ())?;
        if suffix == 0 {
            return Err(());
        }
        let length = suffix.min(size);
        return Ok((size - length, length, true));
    }
    let start = start.parse::<u64>().map_err(|_| ())?;
    let end = if end.is_empty() {
        size - 1
    } else {
        end.parse::<u64>().map_err(|_| ())?.min(size - 1)
    };
    if start >= size || end < start {
        return Err(());
    }
    Ok((start, end - start + 1, true))
}
async fn deliver(
    State(service): State<Arc<Service>>,
    RoutePath(relative): RoutePath<String>,
    method: Method,
    headers: HeaderMap,
) -> Result<Response> {
    let (path, expected) = service.file(&relative)?;
    let archive = relative.ends_with(".zip");
    let limit = if archive { MAX_ARCHIVE } else { MAX_METADATA };
    if expected.len() == 0 || expected.len() > limit {
        return Err(missing());
    }
    let mut file = tokio::fs::File::open(path).await.map_err(|_| missing())?;
    let metadata = file.metadata().await.map_err(|_| missing())?;
    if !metadata.is_file()
        || !service.trusted(&metadata)
        || metadata.len() != expected.len()
        || metadata.len() > limit
    {
        return Err(missing());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        // A concurrently replaced publication is retried, never read through
        // a different inode than the regular file checked above.
        if metadata.dev() != expected.dev() || metadata.ino() != expected.ino() {
            return Err(missing());
        }
    }
    let size = metadata.len();
    let range = if method == Method::HEAD {
        None
    } else {
        headers.get("range")
    };
    let multiple_ranges = method != Method::HEAD && headers.get_all("range").iter().count() > 1;
    let (start, length, partial) = match if multiple_ranges {
        Err(())
    } else {
        interval(range, size)
    } {
        Ok(value) => value,
        Err(()) => {
            return Ok(Response::builder()
                .status(StatusCode::RANGE_NOT_SATISFIABLE)
                .header("content-range", format!("bytes */{size}"))
                .body(Body::empty())
                .unwrap());
        }
    };
    let content_type = if archive {
        "application/zip"
    } else if relative.ends_with(".json") {
        "application/json"
    } else if relative.ends_with(".xml") {
        "application/xml"
    } else {
        "text/plain"
    };
    let mut builder = Response::builder()
        .status(if partial {
            StatusCode::PARTIAL_CONTENT
        } else {
            StatusCode::OK
        })
        .header("content-type", content_type)
        .header("content-length", length.to_string())
        .header("accept-ranges", "bytes")
        .header(
            "cache-control",
            if archive {
                "public, max-age=31536000, immutable, no-transform"
            } else {
                "no-cache, no-transform"
            },
        );
    if partial {
        builder = builder.header(
            "content-range",
            format!("bytes {start}-{}/{size}", start + length - 1),
        );
    }
    if method == Method::HEAD {
        return Ok(builder.body(Body::empty()).unwrap());
    }
    let permit = service
        .slots
        .clone()
        .try_acquire_owned()
        .map_err(|_| Error::http(429, "Release downloads are busy. Try again shortly."))?;
    file.seek(std::io::SeekFrom::Start(start))
        .await
        .map_err(|_| missing())?;
    let reader = Transfer {
        reader: file.take(length),
        _permit: permit,
    };
    Ok(builder
        .body(Body::from_stream(ReaderStream::new(reader)))
        .unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::http::Request;
    use http_body_util::BodyExt;
    use tower::ServiceExt;
    #[test]
    fn exact_read_only_paths_exclude_private_files_and_traversal() {
        for path in [
            "/v1/browser/updates/macos/appcast.xml",
            "/v1/browser/updates/windows/x64/latest.json",
            "/v1/browser/updates/artifacts/Atlas-Windows-1.0.0-x64.zip",
        ] {
            assert!(allowed(&Method::GET, path));
            assert!(allowed(&Method::HEAD, path));
            assert!(!allowed(&Method::POST, path));
        }
        for path in [
            "../secret.json",
            "macos/../appcast.xml",
            "macos/.key",
            "windows/x64/other.json",
            "macos/Atlas-release.pem",
            "artifacts/Atlas-a.zip/secret",
            "macos/Atlas-a.zip%2fsecret",
            "macos/Atlas-a.zip\\secret",
            "macos/appcast.xml.sig",
            "macos/appcast.xml.edSignature",
            "ios/arm64/latest.json",
        ] {
            assert!(!valid_relative(path));
        }
    }
    #[tokio::test]
    async fn bounded_stream_supports_head_and_byte_ranges() {
        let temp = tempfile::tempdir().unwrap();
        std::fs::create_dir(temp.path().join("artifacts")).unwrap();
        std::fs::write(
            temp.path().join("artifacts/Atlas-fixture.zip"),
            b"0123456789",
        )
        .unwrap();
        let app = router(Service::open(temp.path()).unwrap());
        let response = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/browser/updates/artifacts/Atlas-fixture.zip")
                    .header("range", "bytes=2-5")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), 206);
        assert_eq!(response.headers()["content-range"], "bytes 2-5/10");
        assert_eq!(
            response.into_body().collect().await.unwrap().to_bytes(),
            "2345"
        );
        let response = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("HEAD")
                    .uri("/v1/browser/updates/artifacts/Atlas-fixture.zip")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.headers()["content-length"], "10");
        assert!(
            response
                .into_body()
                .collect()
                .await
                .unwrap()
                .to_bytes()
                .is_empty()
        );
        let response = app
            .oneshot(
                Request::builder()
                    .uri("/v1/browser/updates/artifacts/Atlas-fixture.zip")
                    .header("range", "bytes=20-")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), 416);
    }
    #[test]
    fn suffix_and_invalid_ranges_are_bounded() {
        assert_eq!(
            interval(Some(&HeaderValue::from_static("bytes=-3")), 10),
            Ok((7, 3, true))
        );
        for value in [
            "bytes=2-1",
            "bytes=-0",
            "bytes=0-1,4-5",
            "bytes=18446744073709551616-",
            "units=0-1",
            "bytes=+1-2",
            "bytes=1-+2",
            "bytes=-+2",
        ] {
            assert!(interval(Some(&HeaderValue::from_str(value).unwrap()), 10).is_err());
        }
    }
    #[cfg(unix)]
    #[tokio::test]
    async fn symlinks_cannot_serve_files_outside_release_root() {
        use std::os::unix::fs::symlink;
        let temp = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::create_dir(temp.path().join("artifacts")).unwrap();
        std::fs::write(outside.path().join("secret"), b"private fixture").unwrap();
        symlink(
            outside.path().join("secret"),
            temp.path().join("artifacts/Atlas-fixture.zip"),
        )
        .unwrap();
        let app = router(Service::open(temp.path()).unwrap());
        let response = app
            .oneshot(
                Request::builder()
                    .uri("/v1/browser/updates/artifacts/Atlas-fixture.zip")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), 404);
    }
    #[cfg(unix)]
    #[test]
    fn unsafe_permissions_and_fifo_are_rejected_before_open() {
        use std::os::unix::fs::PermissionsExt;
        let temp = tempfile::tempdir().unwrap();
        let directory = temp.path().join("artifacts");
        std::fs::create_dir(&directory).unwrap();
        let path = directory.join("Atlas-fixture.zip");
        std::fs::write(&path, b"fixture").unwrap();
        let service = Service::open(temp.path()).unwrap();
        assert!(service.file("artifacts/Atlas-fixture.zip").is_ok());
        std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o777)).unwrap();
        assert!(service.file("artifacts/Atlas-fixture.zip").is_err());
        std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o666)).unwrap();
        assert!(service.file("artifacts/Atlas-fixture.zip").is_err());
        std::fs::remove_file(&path).unwrap();
        assert!(
            std::process::Command::new("mkfifo")
                .arg(&path)
                .status()
                .unwrap()
                .success()
        );
        assert!(service.file("artifacts/Atlas-fixture.zip").is_err());
    }
    #[tokio::test]
    async fn oversized_files_and_duplicate_ranges_are_rejected() {
        let temp = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(temp.path().join("windows/x64")).unwrap();
        std::fs::create_dir(temp.path().join("artifacts")).unwrap();
        let oversized =
            std::fs::File::create(temp.path().join("artifacts/Atlas-large.zip")).unwrap();
        oversized.set_len(MAX_ARCHIVE + 1).unwrap();
        std::fs::write(
            temp.path().join("windows/x64/latest.json"),
            vec![b' '; MAX_METADATA as usize + 1],
        )
        .unwrap();
        std::fs::write(
            temp.path().join("artifacts/Atlas-fixture.zip"),
            b"0123456789",
        )
        .unwrap();
        let app = router(Service::open(temp.path()).unwrap());
        for path in ["artifacts/Atlas-large.zip", "windows/x64/latest.json"] {
            let response = app
                .clone()
                .oneshot(
                    Request::builder()
                        .uri(format!("{PREFIX}{path}"))
                        .body(Body::empty())
                        .unwrap(),
                )
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::NOT_FOUND);
        }
        let response = app
            .oneshot(
                Request::builder()
                    .uri(format!("{PREFIX}artifacts/Atlas-fixture.zip"))
                    .header("range", "bytes=1-2")
                    .header("range", "bytes=4-5")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::RANGE_NOT_SATISFIABLE);
    }
    #[tokio::test]
    async fn active_transfer_limit_releases_capacity_when_body_is_dropped() {
        let temp = tempfile::tempdir().unwrap();
        std::fs::create_dir(temp.path().join("artifacts")).unwrap();
        std::fs::write(
            temp.path().join("artifacts/Atlas-fixture.zip"),
            b"0123456789",
        )
        .unwrap();
        let app = router(Service::open(temp.path()).unwrap());
        let request = || {
            Request::builder()
                .uri(format!("{PREFIX}artifacts/Atlas-fixture.zip"))
                .body(Body::empty())
                .unwrap()
        };
        let mut responses = Vec::new();
        for _ in 0..8 {
            let response = app.clone().oneshot(request()).await.unwrap();
            assert_eq!(response.status(), StatusCode::OK);
            responses.push(response);
        }
        assert_eq!(
            app.clone().oneshot(request()).await.unwrap().status(),
            StatusCode::TOO_MANY_REQUESTS
        );
        drop(responses.pop());
        let response = app.oneshot(request()).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            response.into_body().collect().await.unwrap().to_bytes(),
            "0123456789"
        );
    }
}
