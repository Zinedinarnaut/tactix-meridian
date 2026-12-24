//! Authenticated account profile images. No public URLs, website cookies or
//! browser-profile identifiers enter this API. AES-GCM at rest is server-side
//! encryption; it is not end-to-end encryption.
use crate::{
    auth, browser_sync,
    crypto::{SecretBox, digest},
    error::{Error, Result},
};
use axum::{
    Extension, Json, Router,
    body::Bytes,
    extract::{DefaultBodyLimit, Path, State},
    http::{HeaderMap, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    routing::get,
};
use base64::{Engine, engine::general_purpose::STANDARD};
use chrono::{DateTime, SecondsFormat, Utc};
use postgres::{Client, Row};
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use uuid::Uuid;

pub const MAX_IMAGE_BYTES: usize = 5 * 1024 * 1024;
pub const MAX_BODY: usize = 7_200_000;
const MAX_RECEIPTS: i64 = 50_000;

fn unavailable() -> Error {
    Error::http(
        503,
        "Profile sync is temporarily unavailable. Your current profile has been preserved.",
    )
}
fn bad() -> Error {
    Error::Invalid("This profile image request is invalid or exceeds its supported limits.")
}
fn quota() -> Error {
    Error::http(
        413,
        "The account's profile update limit has been reached. Existing profile images have been preserved.",
    )
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Avatar,
    Banner,
    Decoration,
}
impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Self::Avatar => "avatar",
            Self::Banner => "banner",
            Self::Decoration => "decoration",
        }
    }
    fn parse(value: &str) -> Result<Self> {
        match value {
            "avatar" => Ok(Self::Avatar),
            "banner" => Ok(Self::Banner),
            "decoration" => Ok(Self::Decoration),
            _ => Err(Error::http(404, "This profile image route does not exist.")),
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Mutation {
    pub version: u32,
    pub base_revision: i64,
    pub mutation_id: Uuid,
    pub deleted: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data_base64: Option<String>,
}
impl Mutation {
    fn validate(&self, kind: Kind) -> Result<usize> {
        if self.version != 1
            || self.base_revision < 0
            || self.mutation_id.is_nil()
            || self.deleted != self.data_base64.is_none()
        {
            return Err(bad());
        }
        match &self.data_base64 {
            None => Ok(0),
            Some(value) => {
                let limit = if kind == Kind::Decoration {
                    1024
                } else {
                    MAX_IMAGE_BYTES
                };
                if value.len() > limit.div_ceil(3) * 4 {
                    return Err(Error::http(413, "Choose a profile image up to 5 MB."));
                }
                let data = STANDARD.decode(value).map_err(|_| bad())?;
                if data.len() > limit {
                    return Err(Error::http(413, "Choose a profile image up to 5 MB."));
                }
                if !(if kind == Kind::Decoration {
                    supported_decoration(&data)
                } else {
                    supported_image(&data)
                }) {
                    return Err(bad());
                }
                Ok(data.len())
            }
        }
    }
    fn fingerprint(&self) -> Result<String> {
        Ok(digest(&serde_json::to_string(self).map_err(|_| bad())?))
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Record {
    pub version: u32,
    pub kind: Kind,
    pub revision: i64,
    pub deleted: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data_base64: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mutation_id: Option<Uuid>,
}
impl Record {
    fn missing(kind: Kind) -> Self {
        Self {
            version: 1,
            kind,
            revision: 0,
            deleted: true,
            data_base64: None,
            updated_at: None,
            mutation_id: None,
        }
    }
}
#[derive(Debug)]
pub enum WriteReply {
    Accepted(Record),
    Conflict(Record),
}

pub struct Service {
    sync: Arc<browser_sync::Service>,
}
impl Service {
    pub fn new(sync: Arc<browser_sync::Service>) -> Arc<Self> {
        Arc::new(Self { sync })
    }
    pub async fn read(self: &Arc<Self>, user_id: String, kind: Kind) -> Result<Record> {
        let service = self.clone();
        self.sync
            .auth
            .run(move |auth, pg, redis| {
                auth.rate(redis, "profile-media-read", &user_id, 120, 60)?;
                let row = pg
                    .query_opt(
                        "SELECT * FROM browser_sync.profile_media WHERE user_id=$1 AND kind=$2",
                        &[&user_id, &kind.name()],
                    )
                    .map_err(|_| unavailable())?;
                row.as_ref()
                    .map(|row| read_record(&service.sync.cipher, &user_id, kind, row))
                    .transpose()
                    .map(|value| value.unwrap_or_else(|| Record::missing(kind)))
            })
            .await
    }
    pub async fn write(
        self: &Arc<Self>,
        user_id: String,
        kind: Kind,
        input: Mutation,
    ) -> Result<WriteReply> {
        let bytes = input.validate(kind)?;
        let service = self.clone();
        self.sync
            .auth
            .run(move |auth, pg, redis| {
                auth.rate(redis, "profile-media-write", &user_id, 30, 60)?;
                service.transaction(pg, &user_id, kind, input, bytes)
            })
            .await
    }
    fn transaction(
        &self,
        pg: &mut Client,
        user: &str,
        kind: Kind,
        input: Mutation,
        bytes: usize,
    ) -> Result<WriteReply> {
        let mut tx = pg.transaction().map_err(|_| unavailable())?;
        // The existing account row serializes first writes and concurrent media
        // changes. Browsing revision/quota fields are deliberately untouched.
        tx.execute(
            "INSERT INTO browser_sync.accounts(user_id) VALUES($1) ON CONFLICT DO NOTHING",
            &[&user],
        )
        .map_err(|_| unavailable())?;
        tx.query_one(
            "SELECT user_id FROM browser_sync.accounts WHERE user_id=$1 FOR UPDATE",
            &[&user],
        )
        .map_err(|_| unavailable())?;
        let mutation = input.mutation_id.to_string();
        let fingerprint = input.fingerprint()?;
        if let Some(receipt)=tx.query_opt("SELECT revision,updated_at,request_box FROM browser_sync.profile_media_receipts WHERE user_id=$1 AND kind=$2 AND mutation_id=$3",&[&user,&kind.name(),&mutation]).map_err(|_|unavailable())? {
            let revision:i64=receipt.get(0);let at:i64=receipt.get(1);
            let expected:String=self.sync.cipher.open(&receipt.get::<_,String>(2),&receipt_context(user,kind,&mutation,revision,at)).map_err(|_|unavailable())?;
            if expected != fingerprint { return Err(bad()); }
            // The matching request supplies the original bytes. This receipt
            // never writes the asset back over a newer accepted edit.
            return Ok(WriteReply::Accepted(record_from_input(kind,input,revision,at)));
        }
        let old = tx
            .query_opt(
                "SELECT * FROM browser_sync.profile_media WHERE user_id=$1 AND kind=$2",
                &[&user, &kind.name()],
            )
            .map_err(|_| unavailable())?;
        let current = old
            .as_ref()
            .map(|row| read_record(&self.sync.cipher, user, kind, row))
            .transpose()?
            .unwrap_or_else(|| Record::missing(kind));
        if current.revision != input.base_revision {
            return Ok(WriteReply::Conflict(current));
        }
        let receipt_count: i64 = tx
            .query_one(
                "SELECT COUNT(*) FROM browser_sync.profile_media_receipts WHERE user_id=$1",
                &[&user],
            )
            .map_err(|_| unavailable())?
            .get(0);
        if receipt_count >= MAX_RECEIPTS {
            return Err(quota());
        }
        let revision = current.revision.checked_add(1).ok_or_else(quota)?;
        let at = Utc::now().timestamp_millis();
        let payload_box = self.sync.cipher.seal(
            &input.data_base64,
            &record_context(user, kind, &mutation, revision, input.deleted, at),
        )?;
        let request_box = self.sync.cipher.seal(
            &fingerprint,
            &receipt_context(user, kind, &mutation, revision, at),
        )?;
        tx.execute("INSERT INTO browser_sync.profile_media(user_id,kind,revision,deleted,mutation_id,payload_box,payload_bytes,updated_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT(user_id,kind) DO UPDATE SET revision=EXCLUDED.revision,deleted=EXCLUDED.deleted,mutation_id=EXCLUDED.mutation_id,payload_box=EXCLUDED.payload_box,payload_bytes=EXCLUDED.payload_bytes,updated_at=EXCLUDED.updated_at",&[&user,&kind.name(),&revision,&input.deleted,&mutation,&payload_box,&(bytes as i32),&at]).map_err(|_|unavailable())?;
        tx.execute("INSERT INTO browser_sync.profile_media_receipts(user_id,kind,mutation_id,revision,updated_at,request_box) VALUES($1,$2,$3,$4,$5,$6)",&[&user,&kind.name(),&mutation,&revision,&at,&request_box]).map_err(|_|unavailable())?;
        tx.commit().map_err(|_| unavailable())?;
        Ok(WriteReply::Accepted(record_from_input(
            kind, input, revision, at,
        )))
    }
}
fn record_from_input(kind: Kind, input: Mutation, revision: i64, at: i64) -> Record {
    Record {
        version: 1,
        kind,
        revision,
        deleted: input.deleted,
        data_base64: input.data_base64,
        updated_at: Some(timestamp(at)),
        mutation_id: Some(input.mutation_id),
    }
}
fn read_record(cipher: &SecretBox, user: &str, kind: Kind, row: &Row) -> Result<Record> {
    let revision: i64 = row.get("revision");
    let deleted: bool = row.get("deleted");
    let mutation: String = row.get("mutation_id");
    let at: i64 = row.get("updated_at");
    let data: Option<String> = cipher
        .open(
            &row.get::<_, String>("payload_box"),
            &record_context(user, kind, &mutation, revision, deleted, at),
        )
        .map_err(|_| unavailable())?;
    let input = Mutation {
        version: 1,
        base_revision: revision - 1,
        mutation_id: Uuid::parse_str(&mutation).map_err(|_| unavailable())?,
        deleted,
        data_base64: data,
    };
    if input.validate(kind).map_err(|_| unavailable())?
        != row.get::<_, i32>("payload_bytes") as usize
    {
        return Err(unavailable());
    }
    Ok(record_from_input(kind, input, revision, at))
}
fn timestamp(at: i64) -> String {
    DateTime::<Utc>::from_timestamp_millis(at)
        .unwrap_or_default()
        .to_rfc3339_opts(SecondsFormat::Millis, true)
}
fn record_context(
    user: &str,
    kind: Kind,
    mutation: &str,
    revision: i64,
    deleted: bool,
    at: i64,
) -> String {
    format!(
        "ctos.profile-media.record.v1|{user}|{}|{mutation}|{revision}|{deleted}|{at}",
        kind.name()
    )
}
fn receipt_context(user: &str, kind: Kind, mutation: &str, revision: i64, at: i64) -> String {
    format!(
        "ctos.profile-media.receipt.v1|{user}|{}|{mutation}|{revision}|{at}",
        kind.name()
    )
}
fn supported_image(data: &[u8]) -> bool {
    if data.starts_with(b"\x89PNG\r\n\x1a\n")
        || data.starts_with(b"GIF87a")
        || data.starts_with(b"GIF89a")
    {
        return true;
    }
    if data.starts_with(&[0xff, 0xd8, 0xff]) {
        return true;
    }
    if data.len() >= 16 && &data[4..8] == b"ftyp" {
        let length = u32::from_be_bytes(data[..4].try_into().unwrap()) as usize;
        if length >= 16 && length <= data.len() && length <= 1024 {
            return data[8..12]
                .as_chunks::<4>()
                .0
                .iter()
                .chain(data[16..length].as_chunks::<4>().0.iter())
                .any(|brand| {
                    [b"heic", b"heix", b"hevc", b"hevx", b"mif1", b"msf1"].contains(&brand)
                });
        }
    }
    false
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct DecorationSelection {
    version: u32,
    id: String,
}
fn supported_decoration(data: &[u8]) -> bool {
    data.len() <= 1024
        && serde_json::from_slice::<DecorationSelection>(data).is_ok_and(|selection| {
            selection.version == 1
                && !selection.id.is_empty()
                && selection.id.len() <= 128
                && selection
                    .id
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
        })
}

pub fn allowed(method: &axum::http::Method, path: &str) -> bool {
    (*method == axum::http::Method::GET || *method == axum::http::Method::PUT)
        && matches!(
            path,
            "/v1/browser/profile-media/avatar"
                | "/v1/browser/profile-media/banner"
                | "/v1/browser/profile-media/decoration"
        )
}
pub fn router(sync: Arc<browser_sync::Service>) -> Router {
    Router::new()
        .route("/v1/browser/profile-media/{kind}", get(read).put(write))
        .layer(DefaultBodyLimit::max(MAX_BODY))
        .with_state(Service::new(sync))
}
async fn read(
    State(service): State<Arc<Service>>,
    Extension(identity): Extension<auth::Identity>,
    Path(kind): Path<String>,
    headers: HeaderMap,
) -> Result<Response> {
    let record = service.read(identity.user.id, Kind::parse(&kind)?).await?;
    let etag = format!("\"{}\"", record.revision);
    let mut response = if headers
        .get("if-none-match")
        .and_then(|value| value.to_str().ok())
        == Some(etag.as_str())
    {
        StatusCode::NOT_MODIFIED.into_response()
    } else {
        Json(record).into_response()
    };
    response.headers_mut().insert(
        "etag",
        HeaderValue::from_str(&etag).map_err(|_| unavailable())?,
    );
    Ok(response)
}
async fn write(
    State(service): State<Arc<Service>>,
    Extension(identity): Extension<auth::Identity>,
    Path(kind): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response> {
    if !headers
        .get("content-type")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| {
            value
                .split(';')
                .next()
                .is_some_and(|value| value.trim().eq_ignore_ascii_case("application/json"))
        })
    {
        return Err(Error::http(415, "Use JSON for profile images."));
    }
    if body.len() > MAX_BODY {
        return Err(Error::http(413, "This profile image request is too large."));
    }
    let input: Mutation = serde_json::from_slice(&body).map_err(|_| bad())?;
    let (status, record) = match service
        .write(identity.user.id, Kind::parse(&kind)?, input)
        .await?
    {
        WriteReply::Accepted(record) => (StatusCode::OK, record),
        WriteReply::Conflict(record) => (StatusCode::CONFLICT, record),
    };
    let etag = format!("\"{}\"", record.revision);
    let mut response = (status, Json(record)).into_response();
    response.headers_mut().insert(
        "etag",
        HeaderValue::from_str(&etag).map_err(|_| unavailable())?,
    );
    Ok(response)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn mutation(data: Option<Vec<u8>>) -> Mutation {
        Mutation {
            version: 1,
            base_revision: 0,
            mutation_id: Uuid::new_v4(),
            deleted: data.is_none(),
            data_base64: data.map(|value| STANDARD.encode(value)),
        }
    }
    #[test]
    fn request_contract_bounds_bytes_and_prevents_ambiguous_deletions() {
        let image = b"\x89PNG\r\n\x1a\nsynthetic-image".to_vec();
        assert_eq!(
            mutation(Some(image.clone()))
                .validate(Kind::Avatar)
                .unwrap(),
            image.len()
        );
        assert_eq!(mutation(None).validate(Kind::Avatar).unwrap(), 0);
        let mut oversized = vec![0; MAX_IMAGE_BYTES + 1];
        oversized[..8].copy_from_slice(&image[..8]);
        assert_eq!(
            mutation(Some(oversized))
                .validate(Kind::Avatar)
                .unwrap_err()
                .status(),
            413
        );
        for input in [
            "{\"version\":1,\"baseRevision\":0,\"mutationId\":\"00000000-0000-0000-0000-000000000001\",\"deleted\":true,\"dataBase64\":\"eA==\"}",
            "{\"version\":1,\"baseRevision\":0,\"mutationId\":\"00000000-0000-0000-0000-000000000001\",\"deleted\":false}",
        ] {
            assert!(
                serde_json::from_str::<Mutation>(input)
                    .unwrap()
                    .validate(Kind::Avatar)
                    .is_err()
            );
        }
        let mut invalid = mutation(Some(image));
        invalid.mutation_id = Uuid::nil();
        assert!(invalid.validate(Kind::Avatar).is_err());
        invalid.mutation_id = Uuid::new_v4();
        invalid.base_revision = -1;
        assert!(invalid.validate(Kind::Avatar).is_err());
        invalid.base_revision = 0;
        invalid.version = 2;
        assert!(invalid.validate(Kind::Avatar).is_err());
        assert!(
            mutation(Some(b"<svg><script/>".to_vec()))
                .validate(Kind::Avatar)
                .is_err()
        );
    }
    #[test]
    fn fingerprints_bind_retries_to_exact_mutations_and_encrypt_context() {
        let input = mutation(Some(b"GIF89asynthetic".to_vec()));
        let expected = input.fingerprint().unwrap();
        let mut changed = input.clone();
        changed.base_revision += 1;
        assert_ne!(changed.fingerprint().unwrap(), expected);
        let key = SecretBox::new(&"a5".repeat(32)).unwrap();
        let context = record_context("user-a", Kind::Avatar, "mutation", 1, false, 123);
        let sealed = key.seal(&input.data_base64, &context).unwrap();
        assert!(!sealed.contains("GIF"));
        assert!(
            key.open::<Option<String>>(
                &sealed,
                &record_context("user-b", Kind::Avatar, "mutation", 1, false, 123)
            )
            .is_err()
        );
        assert!(
            key.open::<Option<String>>(
                &sealed,
                &record_context("user-a", Kind::Banner, "mutation", 1, false, 123)
            )
            .is_err()
        );
        assert!(
            key.open::<Option<String>>(
                &sealed,
                &record_context("user-a", Kind::Avatar, "mutation", 2, false, 123)
            )
            .is_err()
        );
        assert!(
            key.open::<Option<String>>(
                &sealed,
                &record_context("user-a", Kind::Avatar, "mutation", 1, true, 123)
            )
            .is_err()
        );
        assert_eq!(
            key.open::<Option<String>>(&sealed, &context).unwrap(),
            input.data_base64
        );
    }
    #[test]
    fn route_policy_exposes_only_account_assets() {
        use axum::http::Method;
        assert!(allowed(&Method::GET, "/v1/browser/profile-media/avatar"));
        assert!(allowed(&Method::PUT, "/v1/browser/profile-media/banner"));
        assert!(allowed(
            &Method::GET,
            "/v1/browser/profile-media/decoration"
        ));
        for path in [
            "/v1/browser/profile-media/avatar/",
            "/v1/browser/profile-media/Avatar",
            "/v1/browser/profile-media/private",
            "/v1/browser/profile-media/avatar?user=other",
        ] {
            assert!(!allowed(&Method::GET, path));
        }
        assert!(!allowed(
            &Method::DELETE,
            "/v1/browser/profile-media/avatar"
        ));
        assert_eq!(
            serde_json::to_value(Record::missing(Kind::Avatar)).unwrap(),
            serde_json::json!({"version":1,"kind":"avatar","revision":0,"deleted":true})
        );
    }
    #[test]
    fn decoration_selection_is_small_versioned_metadata_and_cannot_replace_images() {
        let selection = br#"{"id":"future_safe_decoration_2","version":1}"#;
        assert_eq!(
            mutation(Some(selection.to_vec()))
                .validate(Kind::Decoration)
                .unwrap(),
            selection.len()
        );
        assert!(
            mutation(Some(selection.to_vec()))
                .validate(Kind::Avatar)
                .is_err()
        );
        assert!(
            mutation(Some(b"GIF89atest".to_vec()))
                .validate(Kind::Decoration)
                .is_err()
        );
        for json in [
            r#"{"id":"../private","version":1}"#,
            r#"{"id":"x","version":2}"#,
            r#"{"id":"x","version":1,"url":"https://example.com"}"#,
            r#"{"id":null,"version":1}"#,
        ] {
            assert!(
                mutation(Some(json.as_bytes().to_vec()))
                    .validate(Kind::Decoration)
                    .is_err()
            );
        }
        assert_eq!(mutation(None).validate(Kind::Decoration).unwrap(), 0);
        assert!(
            mutation(Some(vec![b' '; 1025]))
                .validate(Kind::Decoration)
                .is_err()
        );
    }
    #[test]
    fn allowed_signatures_exclude_unrelated_active_formats() {
        for bytes in [
            b"\xff\xd8\xffsynthetic".as_slice(),
            b"GIF87atest".as_slice(),
            b"GIF89atest".as_slice(),
            b"\x89PNG\r\n\x1a\n".as_slice(),
            b"\0\0\0\x18ftypheic\0\0\0\0mif1heic".as_slice(),
        ] {
            assert!(supported_image(bytes));
        }
        assert!(!supported_image(b"\0\0\0\x18ftypavif\0\0\0\0avifavif"));
        assert!(!supported_image(b"\0\0\0\xffftypheic\0\0\0\0mif1heic"));
        assert!(!supported_image(b"<html>"));
    }
}
