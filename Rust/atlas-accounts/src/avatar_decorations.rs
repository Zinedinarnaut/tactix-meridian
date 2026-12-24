//! Operator-staged, immutable decoration artwork. Account authentication is
//! supplied by the public listener; no client path or remote URL is followed.
use crate::{
    auth, browser_sync,
    error::{Error, Result},
};
use axum::{
    Extension, Router,
    extract::{Path, State},
    http::{HeaderValue, Method},
    response::{IntoResponse, Response},
    routing::get,
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    path::{Path as FilePath, PathBuf},
    sync::Arc,
};

pub const PREFIX: &str = "/v1/browser/avatar-decorations/";
const MAX_BYTES: u64 = 6 * 1024 * 1024;
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Entry {
    id: String,
    byte_count: u64,
    sha256: String,
}
#[derive(Deserialize)]
struct Catalog {
    version: u32,
    entries: Vec<Entry>,
}
pub struct Service {
    directory: PathBuf,
    entries: HashMap<String, Entry>,
}

pub fn valid_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 128
        && value
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
}
pub fn allowed(method: &Method, path: &str) -> bool {
    *method == Method::GET && path.strip_prefix(PREFIX).is_some_and(valid_id)
}
fn invalid() -> Error {
    Error::Invalid("The decoration catalog is unavailable or invalid.")
}
impl Service {
    pub fn open(directory: &FilePath) -> Result<Arc<Self>> {
        let metadata = std::fs::symlink_metadata(directory).map_err(|_| invalid())?;
        if !directory.is_absolute() || !metadata.file_type().is_dir() {
            return Err(invalid());
        }
        let manifest = directory.join("catalog.json");
        let metadata = std::fs::symlink_metadata(&manifest).map_err(|_| invalid())?;
        if !metadata.file_type().is_file() || metadata.len() > 2 * 1024 * 1024 {
            return Err(invalid());
        }
        let catalog: Catalog =
            serde_json::from_slice(&std::fs::read(manifest)?).map_err(|_| invalid())?;
        if catalog.version != 1 || catalog.entries.len() > 1000 {
            return Err(invalid());
        }
        let mut entries = HashMap::new();
        for entry in catalog.entries {
            if !valid_id(&entry.id)
                || entry.byte_count == 0
                || entry.byte_count > MAX_BYTES
                || entry.sha256.len() != 64
                || !entry
                    .sha256
                    .bytes()
                    .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
                || entries.insert(entry.id.clone(), entry).is_some()
            {
                return Err(invalid());
            }
        }
        Ok(Arc::new(Self {
            directory: directory.to_owned(),
            entries,
        }))
    }
    fn read(&self, id: &str) -> Result<Vec<u8>> {
        let entry = self
            .entries
            .get(id)
            .ok_or_else(|| Error::http(404, "This decoration is unavailable."))?;
        let file = self.directory.join(format!("{id}.png"));
        let metadata = std::fs::symlink_metadata(&file).map_err(|_| invalid())?;
        if !metadata.file_type().is_file() || metadata.len() != entry.byte_count {
            return Err(invalid());
        }
        let bytes = std::fs::read(file)?;
        if bytes.len() as u64 != entry.byte_count
            || !bytes.starts_with(b"\x89PNG\r\n\x1a\n")
            || format!("{:x}", Sha256::digest(&bytes)) != entry.sha256
        {
            return Err(invalid());
        }
        Ok(bytes)
    }
}
#[derive(Clone)]
struct AssetState {
    catalog: Arc<Service>,
    sync: Arc<browser_sync::Service>,
}
pub fn router(catalog: Arc<Service>, sync: Arc<browser_sync::Service>) -> Router {
    Router::new()
        .route("/v1/browser/avatar-decorations/{id}", get(read))
        .with_state(AssetState { catalog, sync })
}
async fn read(
    State(state): State<AssetState>,
    Extension(identity): Extension<auth::Identity>,
    Path(id): Path<String>,
) -> Result<Response> {
    let user = identity.user.id;
    state
        .sync
        .auth
        .run(move |auth, _, redis| auth.rate(redis, "decoration-artwork-read", &user, 60, 60))
        .await?;
    let bytes = tokio::task::spawn_blocking(move || state.catalog.read(&id))
        .await
        .map_err(|_| invalid())??;
    let mut response = bytes.into_response();
    response
        .headers_mut()
        .insert("content-type", HeaderValue::from_static("image/png"));
    Ok(response)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn paths_never_select_arbitrary_files_or_remote_urls() {
        assert!(allowed(
            &Method::GET,
            "/v1/browser/avatar-decorations/pink_headset"
        ));
        for value in [
            "",
            "../avatar",
            "Pink_Headset",
            "pink/headset",
            "pink.png",
            "%2e%2e",
            "https://example.com",
        ] {
            assert!(!valid_id(value));
            assert!(!allowed(&Method::GET, &format!("{PREFIX}{value}")));
        }
        assert!(!allowed(
            &Method::PUT,
            "/v1/browser/avatar-decorations/pink_headset"
        ));
    }
    #[test]
    fn staged_catalog_verifies_exact_artwork_and_preserves_original_bytes() {
        let folder = tempfile::tempdir().unwrap();
        let png = b"\x89PNG\r\n\x1a\nfixture";
        let value = serde_json::json!({"version":1,"entries":[{"id":"fixture","byteCount":png.len(),"sha256":format!("{:x}",Sha256::digest(png))}]});
        std::fs::write(
            folder.path().join("catalog.json"),
            serde_json::to_vec(&value).unwrap(),
        )
        .unwrap();
        std::fs::write(folder.path().join("fixture.png"), png).unwrap();
        let catalog = Service::open(folder.path()).unwrap();
        assert_eq!(catalog.read("fixture").unwrap(), png);
        assert!(catalog.read("unknown").is_err());
        std::fs::write(folder.path().join("fixture.png"), b"damaged").unwrap();
        assert!(catalog.read("fixture").is_err());
        #[cfg(unix)]
        {
            std::fs::remove_file(folder.path().join("fixture.png")).unwrap();
            std::os::unix::fs::symlink("catalog.json", folder.path().join("fixture.png")).unwrap();
            assert!(catalog.read("fixture").is_err());
        }
    }
}
