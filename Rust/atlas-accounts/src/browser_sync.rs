//! Typed account-only browser sync. No cookies, passwords, form data or private
//! browsing records exist in this protocol. Payloads and device names are AES-GCM
//! encrypted at rest; this is server-side encryption, not end-to-end encryption.
use crate::{
    auth,
    crypto::{SecretBox, digest},
    error::{Error, Result},
};
use axum::{
    Extension, Json, Router,
    body::Bytes,
    extract::{DefaultBodyLimit, State},
    http::HeaderMap,
    routing::post,
};
use chrono::{DateTime, SecondsFormat, Utc};
use postgres::{Client, NoTls, Row};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, path::Path, sync::Arc, time::Duration};
use uuid::Uuid;
use zeroize::Zeroizing;

pub const MAX_BODY: usize = 256 * 1024;
const MAX_MUTATIONS: usize = 200;
const MAX_RECORDS: i32 = 25_000;
const MAX_ACCOUNT_BYTES: i64 = 8 * 1024 * 1024;
const MAX_PAYLOAD: usize = 12 * 1024;
const MAX_DEVICES: i64 = 32;
const FEED_BYTES: usize = 512 * 1024;
fn unavailable() -> Error {
    Error::http(
        503,
        "Browser sync is temporarily unavailable. Existing data has been preserved.",
    )
}
fn bad() -> Error {
    Error::Invalid("This browser sync request is invalid or exceeds its supported limits.")
}
fn quota() -> Error {
    Error::http(
        413,
        "The account's browser sync storage limit has been reached. Remove saved data before adding more.",
    )
}
fn timestamp(at: i64) -> String {
    DateTime::<Utc>::from_timestamp_millis(at)
        .unwrap_or_default()
        .to_rfc3339_opts(SecondsFormat::Millis, true)
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Bookmark,
    History,
    Tab,
}
impl Kind {
    fn name(self) -> &'static str {
        match self {
            Self::Bookmark => "bookmark",
            Self::History => "history",
            Self::Tab => "tab",
        }
    }
}
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Payload {
    pub title: String,
    pub url: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub visited_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub is_pinned: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scroll_x: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scroll_y: Option<f64>,
}
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Device {
    pub id: Uuid,
    pub name: String,
    pub platform: String,
}
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Mutation {
    pub id: Uuid,
    pub kind: Kind,
    pub base_revision: i64,
    pub deleted: bool,
    pub payload: Option<Payload>,
}
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Exchange {
    pub version: u32,
    pub device: Device,
    pub cursor: i64,
    pub mutations: Vec<Mutation>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Record {
    pub id: Uuid,
    pub kind: Kind,
    pub device_id: Uuid,
    pub revision: i64,
    pub deleted: bool,
    pub payload: Option<Payload>,
    pub updated_at: String,
}
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfo {
    pub id: Uuid,
    pub name: String,
    pub platform: String,
    pub last_seen_at: String,
}
#[derive(Debug, Serialize)]
pub struct Acknowledged {
    pub id: Uuid,
    pub kind: Kind,
    pub revision: i64,
}
#[derive(Debug, Serialize)]
pub struct Conflict {
    pub id: Uuid,
    pub kind: Kind,
    pub current: Option<Record>,
}
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reply {
    pub version: u32,
    pub cursor: i64,
    pub changes: Vec<Record>,
    pub devices: Vec<DeviceInfo>,
    pub acknowledged: Vec<Acknowledged>,
    pub conflicts: Vec<Conflict>,
    pub has_more: bool,
}

impl Exchange {
    fn validate(&self) -> Result<()> {
        if self.version != 1
            || self.cursor < 0
            || self.device.id.is_nil()
            || self.device.name.trim().is_empty()
            || self.device.name.chars().count() > 64
            || self.device.name.chars().any(char::is_control)
            || !["macOS", "iOS", "Windows"].contains(&self.device.platform.as_str())
            || self.mutations.len() > MAX_MUTATIONS
        {
            return Err(bad());
        }
        let mut ids = HashSet::new();
        for item in &self.mutations {
            if item.id.is_nil()
                || item.base_revision < 0
                || !ids.insert((item.kind, item.id))
                || item.deleted != item.payload.is_none()
            {
                return Err(bad());
            }
            if let Some(payload) = &item.payload {
                let url = url::Url::parse(&payload.url).map_err(|_| bad())?;
                if !["https", "http"].contains(&url.scheme())
                    || url.host_str().is_none()
                    || !url.username().is_empty()
                    || url.password().is_some()
                    || payload.url.len() > 8192
                    || payload.title.chars().count() > 1024
                    || payload.title.contains('\0')
                    || payload
                        .visited_at
                        .as_ref()
                        .is_some_and(|value| DateTime::parse_from_rfc3339(value).is_err())
                    || [payload.scroll_x, payload.scroll_y]
                        .iter()
                        .flatten()
                        .any(|v| !v.is_finite() || *v < 0.0 || *v > 100_000_000.0)
                    || serde_json::to_vec(payload).map_err(|_| bad())?.len() > MAX_PAYLOAD
                {
                    return Err(bad());
                }
            }
        }
        Ok(())
    }
}
fn read_key(path: &Path) -> Result<Zeroizing<String>> {
    let metadata=std::fs::symlink_metadata(path).map_err(|_|Error::Invalid("The original browser sync encryption key is unavailable. Existing data has been preserved."))?;
    if !path.is_absolute() || !metadata.file_type().is_file() || metadata.len() > 256 {
        return Err(Error::Invalid("Invalid browser sync key file."));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if metadata.permissions().mode() & 0o077 != 0 {
            return Err(Error::Invalid(
                "The browser sync key file must be owner-only.",
            ));
        }
    }
    let key = Zeroizing::new(std::fs::read_to_string(path).map_err(|_| unavailable())?);
    let normalized = Zeroizing::new(key.trim().to_ascii_lowercase());
    if normalized.len() != 64
        || hex::decode(normalized.as_str()).map_or(true, |value| value.len() != 32)
    {
        return Err(Error::Invalid("Invalid browser sync encryption key."));
    }
    Ok(normalized)
}
fn connection(url: &str) -> Result<Client> {
    let mut config: postgres::Config = url.parse().map_err(|_| unavailable())?;
    config.connect_timeout(Duration::from_secs(3));
    config.options("-c statement_timeout=5000 -c lock_timeout=3000");
    config.connect(NoTls).map_err(|_| unavailable())
}
/// Explicit operator-only initialization. Never called by the public listener.
pub async fn initialize_schema(postgres_url: &str, key_file: &Path) -> Result<()> {
    let key = read_key(key_file)?;
    let fingerprint = digest(key.as_str());
    let url = postgres_url.to_owned();
    tokio::task::spawn_blocking(move || {
        let mut pg=connection(&url)?;let mut tx=pg.transaction().map_err(|_|unavailable())?;
        tx.batch_execute(include_str!("browser_sync_schema.sql")).map_err(|_|unavailable())?;
        tx.batch_execute(include_str!("profile_media_schema.sql")).map_err(|_|unavailable())?;
        if let Some(row)=tx.query_opt("SELECT version,key_fingerprint FROM browser_sync.metadata WHERE singleton=TRUE",&[]).map_err(|_|unavailable())? {
            if row.get::<_,i32>(0)!=1 || row.get::<_,String>(1)!=fingerprint{return Err(Error::Invalid("The original browser sync encryption key is required; no key or data was replaced."));}
        } else {
            let count:i64=tx.query_one("SELECT (SELECT COUNT(*) FROM browser_sync.records)+(SELECT COUNT(*) FROM browser_sync.devices)+(SELECT COUNT(*) FROM browser_sync.accounts)",&[]).map_err(|_|unavailable())?.get(0);
            if count>0{return Err(Error::Invalid("Browser sync key metadata is missing. Existing encrypted records were preserved."));}
            tx.execute("INSERT INTO browser_sync.metadata(singleton,version,key_fingerprint) VALUES(TRUE,1,$1)",&[&fingerprint]).map_err(|_|unavailable())?;
        }
        tx.commit().map_err(|_|unavailable())?;Ok(())
    }).await.map_err(|_|unavailable())?
}

pub struct Service {
    pub(crate) auth: Arc<auth::Service>,
    pub(crate) cipher: SecretBox,
}
impl Service {
    pub async fn open_existing(auth: Arc<auth::Service>, key_file: &Path) -> Result<Arc<Self>> {
        let key = read_key(key_file)?;
        let fingerprint = digest(key.as_str());
        let cipher = SecretBox::new(key.as_str())?;
        auth.run(move |_,pg,_| {
            let row=pg.query_opt("SELECT version,key_fingerprint FROM browser_sync.metadata WHERE singleton=TRUE",&[]).map_err(|_|unavailable())?.ok_or_else(unavailable)?;
            if row.get::<_,i32>(0)!=1 || row.get::<_,String>(1)!=fingerprint{return Err(Error::Invalid("The original browser sync encryption key is required. Existing data was preserved."));}
            pg.query("SELECT a.user_id,d.name_box,r.payload_box FROM browser_sync.accounts a,browser_sync.devices d,browser_sync.records r WHERE FALSE",&[]).map_err(|_|unavailable())?;
            pg.query("SELECT m.payload_box,r.request_box FROM browser_sync.profile_media m,browser_sync.profile_media_receipts r WHERE FALSE",&[]).map_err(|_|unavailable())?;
            Ok(())
        }).await?;
        Ok(Arc::new(Self { auth, cipher }))
    }
    pub async fn exchange(self: &Arc<Self>, user_id: String, input: Exchange) -> Result<Reply> {
        input.validate()?;
        let service = self.clone();
        self.auth
            .run(move |auth, pg, redis| {
                auth.rate(redis, "browser-sync", &user_id, 120, 60)?;
                service.transaction(pg, &user_id, input)
            })
            .await
    }
    fn transaction(&self, pg: &mut Client, user_id: &str, input: Exchange) -> Result<Reply> {
        let mut tx = pg.transaction().map_err(|_| unavailable())?;
        tx.execute(
            "INSERT INTO browser_sync.accounts(user_id) VALUES($1) ON CONFLICT DO NOTHING",
            &[&user_id],
        )
        .map_err(|_| unavailable())?;
        let state=tx.query_one("SELECT revision,payload_bytes,record_count FROM browser_sync.accounts WHERE user_id=$1 FOR UPDATE",&[&user_id]).map_err(|_|unavailable())?;
        let mut revision: i64 = state.get(0);
        let mut account_bytes: i64 = state.get(1);
        let mut count: i32 = state.get(2);
        if input.cursor > revision {
            return Err(Error::http(
                409,
                "The browser sync cursor is ahead of this account. Pull from cursor zero without discarding pending local changes.",
            ));
        }
        let device_id = input.device.id.to_string();
        let at = Utc::now().timestamp_millis();
        let exists = tx
            .query_opt(
                "SELECT 1 FROM browser_sync.devices WHERE user_id=$1 AND device_id=$2",
                &[&user_id, &device_id],
            )
            .map_err(|_| unavailable())?
            .is_some();
        if !exists {
            let devices: i64 = tx
                .query_one(
                    "SELECT COUNT(*) FROM browser_sync.devices WHERE user_id=$1",
                    &[&user_id],
                )
                .map_err(|_| unavailable())?
                .get(0);
            if devices >= MAX_DEVICES {
                return Err(quota());
            }
        }
        let name_box = self.cipher.seal(
            &input.device.name,
            &device_context(user_id, &device_id, &input.device.platform),
        )?;
        tx.execute("INSERT INTO browser_sync.devices(user_id,device_id,name_box,platform,last_seen_at) VALUES($1,$2,$3,$4,$5) ON CONFLICT(user_id,device_id) DO UPDATE SET name_box=EXCLUDED.name_box,platform=EXCLUDED.platform,last_seen_at=EXCLUDED.last_seen_at",&[&user_id,&device_id,&name_box,&input.device.platform,&at]).map_err(|_|unavailable())?;
        let mut acknowledged = Vec::new();
        let mut conflicts = Vec::new();
        for item in input.mutations {
            let id = item.id.to_string();
            let kind = item.kind.name();
            let old=tx.query_opt("SELECT * FROM browser_sync.records WHERE user_id=$1 AND kind=$2 AND record_id=$3",&[&user_id,&kind,&id]).map_err(|_|unavailable())?;
            let current = old
                .as_ref()
                .map(|row| self.record(user_id, row))
                .transpose()?;
            if item.kind == Kind::Tab
                && current
                    .as_ref()
                    .is_some_and(|row| row.device_id != input.device.id)
            {
                return Err(Error::http(
                    403,
                    "Only the originating device may update or close its synced tabs.",
                ));
            }
            if let Some(current) = &current
                && current.deleted == item.deleted
                && current.payload == item.payload
            {
                acknowledged.push(Acknowledged {
                    id: item.id,
                    kind: item.kind,
                    revision: current.revision,
                });
                continue;
            }
            if current.as_ref().map_or(0, |row| row.revision) != item.base_revision {
                conflicts.push(Conflict {
                    id: item.id,
                    kind: item.kind,
                    current,
                });
                continue;
            }
            let bytes = if item.deleted {
                0
            } else {
                serde_json::to_vec(&item.payload).map_err(|_| bad())?.len() as i64
            };
            let prior = old
                .as_ref()
                .map_or(0, |row| row.get::<_, i32>("payload_bytes")) as i64;
            let next_bytes = account_bytes - prior + bytes;
            let next_count = count + if old.is_none() { 1 } else { 0 };
            if next_bytes > MAX_ACCOUNT_BYTES || next_count > MAX_RECORDS {
                return Err(quota());
            }
            revision = revision.checked_add(1).ok_or_else(quota)?;
            let context =
                record_context(user_id, kind, &id, revision, &device_id, item.deleted, at);
            let payload_box = self.cipher.seal(&item.payload, &context)?;
            tx.execute("INSERT INTO browser_sync.records(user_id,kind,record_id,device_id,revision,deleted,payload_box,payload_bytes,updated_at) VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9) ON CONFLICT(user_id,kind,record_id) DO UPDATE SET device_id=EXCLUDED.device_id,revision=EXCLUDED.revision,deleted=EXCLUDED.deleted,payload_box=EXCLUDED.payload_box,payload_bytes=EXCLUDED.payload_bytes,updated_at=EXCLUDED.updated_at",&[&user_id,&kind,&id,&device_id,&revision,&item.deleted,&payload_box,&(bytes as i32),&at]).map_err(|_|unavailable())?;
            account_bytes = next_bytes;
            count = next_count;
            acknowledged.push(Acknowledged {
                id: item.id,
                kind: item.kind,
                revision,
            });
        }
        tx.execute("UPDATE browser_sync.accounts SET revision=$2,payload_bytes=$3,record_count=$4 WHERE user_id=$1",&[&user_id,&revision,&account_bytes,&count]).map_err(|_|unavailable())?;
        let rows=tx.query("SELECT * FROM browser_sync.records WHERE user_id=$1 AND revision>$2 ORDER BY revision ASC LIMIT 501",&[&user_id,&input.cursor]).map_err(|_|unavailable())?;
        let mut changes = Vec::new();
        let mut bytes = 0;
        let mut has_more = false;
        for row in rows {
            let record = self.record(user_id, &row)?;
            let cost = serde_json::to_vec(&record)
                .map_err(|_| unavailable())?
                .len();
            if changes.len() >= 500 || (!changes.is_empty() && bytes + cost > FEED_BYTES) {
                has_more = true;
                break;
            }
            bytes += cost;
            changes.push(record);
        }
        let cursor = if has_more {
            changes.last().map_or(input.cursor, |row| row.revision)
        } else {
            revision
        };
        let mut devices = Vec::new();
        for row in tx.query("SELECT device_id,name_box,platform,last_seen_at FROM browser_sync.devices WHERE user_id=$1 ORDER BY last_seen_at DESC",&[&user_id]).map_err(|_|unavailable())? {
            let id:String=row.get(0);let platform:String=row.get(2);let name:String=self.cipher.open(&row.get::<_,String>(1),&device_context(user_id,&id,&platform)).map_err(|_|unavailable())?;
            devices.push(DeviceInfo{id:Uuid::parse_str(&id).map_err(|_|unavailable())?,name,platform,last_seen_at:timestamp(row.get(3))});
        }
        tx.commit().map_err(|_| unavailable())?;
        Ok(Reply {
            version: 1,
            cursor,
            changes,
            devices,
            acknowledged,
            conflicts,
            has_more,
        })
    }
    fn record(&self, user_id: &str, row: &Row) -> Result<Record> {
        let id: String = row.get("record_id");
        let kind: String = row.get("kind");
        let device: String = row.get("device_id");
        let revision: i64 = row.get("revision");
        let deleted: bool = row.get("deleted");
        let at: i64 = row.get("updated_at");
        let payload: Option<Payload> = self
            .cipher
            .open(
                &row.get::<_, String>("payload_box"),
                &record_context(user_id, &kind, &id, revision, &device, deleted, at),
            )
            .map_err(|_| unavailable())?;
        if deleted != payload.is_none() {
            return Err(unavailable());
        }
        Ok(Record {
            id: Uuid::parse_str(&id).map_err(|_| unavailable())?,
            kind: match kind.as_str() {
                "bookmark" => Kind::Bookmark,
                "history" => Kind::History,
                "tab" => Kind::Tab,
                _ => return Err(unavailable()),
            },
            device_id: Uuid::parse_str(&device).map_err(|_| unavailable())?,
            revision,
            deleted,
            payload,
            updated_at: timestamp(at),
        })
    }
}
fn device_context(user: &str, device: &str, platform: &str) -> String {
    format!("ctos.browser-sync.device.v1|{user}|{device}|{platform}")
}
fn record_context(
    user: &str,
    kind: &str,
    id: &str,
    revision: i64,
    device: &str,
    deleted: bool,
    at: i64,
) -> String {
    format!("ctos.browser-sync.record.v1|{user}|{kind}|{id}|{revision}|{device}|{deleted}|{at}")
}
pub fn router(service: Arc<Service>) -> Router {
    Router::new()
        .route("/v1/browser/sync", post(exchange))
        .layer(DefaultBodyLimit::max(MAX_BODY))
        .with_state(service)
}
async fn exchange(
    State(service): State<Arc<Service>>,
    Extension(identity): Extension<auth::Identity>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<Reply>> {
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
        return Err(Error::http(415, "Use JSON for browser sync."));
    }
    if body.len() > MAX_BODY {
        return Err(Error::http(413, "This browser sync batch is too large."));
    }
    let input: Exchange = serde_json::from_slice(&body).map_err(|_| bad())?;
    Ok(Json(service.exchange(identity.user.id, input).await?))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};
    fn fixture() -> Value {
        serde_json::from_str(include_str!(
            "../../../Tests/AtlasTests/Fixtures/browser_sync_contract.json"
        ))
        .unwrap()
    }
    #[test]
    fn shared_wire_fixture_has_exact_camel_case_and_nullable_tombstones() {
        let fixture = fixture();
        let mut request = fixture["request"].clone();
        let mut change = fixture["response"]["changes"][0].clone();
        let mut input: Exchange = serde_json::from_value(request.clone()).unwrap();
        input.validate().unwrap();
        let record: Record = serde_json::from_value(change.clone()).unwrap();
        assert_eq!(input.device.id, record.device_id);
        assert_eq!(input.mutations[0].id, record.id);
        // Foundation emits uppercase UUIDs. Compare the exact JSON contract
        // after normalizing only those UUID fields to Rust's lowercase form.
        fn lowercase_uuid(field: &mut Value) {
            *field = json!(field.as_str().unwrap().to_ascii_lowercase());
        }
        lowercase_uuid(&mut request["device"]["id"]);
        lowercase_uuid(&mut request["mutations"][0]["id"]);
        lowercase_uuid(&mut change["id"]);
        lowercase_uuid(&mut change["deviceId"]);
        assert_eq!(serde_json::to_value(&input).unwrap(), request);
        assert_eq!(serde_json::to_value(&record).unwrap(), change);
        // The shared fixture has a live bookmark. Delete that same revision.
        let deletion = json!({
            "id": record.id, "kind": record.kind, "baseRevision": record.revision,
            "deleted": true, "payload": null
        });
        input.cursor = record.revision;
        input.mutations[0] = serde_json::from_value(deletion.clone()).unwrap();
        input.validate().unwrap();
        assert_eq!(serde_json::to_value(&input.mutations[0]).unwrap(), deletion);
    }
    #[test]
    fn windows_devices_use_the_existing_account_scoped_protocol() {
        for platform in ["macOS", "iOS", "Windows"] {
            let mut body = fixture()["request"].clone();
            body["device"]["platform"] = json!(platform);
            let input: Exchange = serde_json::from_value(body).unwrap();
            input.validate().unwrap();
        }
        for platform in ["windows", "Windows 11", "Windows\0", "Linux", ""] {
            let mut body = fixture()["request"].clone();
            body["device"]["platform"] = json!(platform);
            assert!(
                serde_json::from_value::<Exchange>(body)
                    .unwrap()
                    .validate()
                    .is_err()
            );
        }
    }
    #[test]
    fn private_credentials_cookies_and_unsupported_kinds_have_no_wire_fields() {
        for key in ["cookies", "password", "formData", "isPrivate"] {
            let mut body = fixture()["request"].clone();
            body["mutations"][0]["payload"][key] = json!("never-sync");
            assert!(serde_json::from_value::<Exchange>(body).is_err());
        }
        let mut body = fixture()["request"].clone();
        body["mutations"][0]["kind"] = json!("site");
        assert!(serde_json::from_value::<Exchange>(body).is_err());
        let mut body = fixture()["request"].clone();
        body["userId"] = json!("other-account");
        assert!(serde_json::from_value::<Exchange>(body).is_err());
    }
    #[test]
    fn malformed_urls_coordinates_versions_and_batches_are_rejected() {
        let base = fixture()["request"].clone();
        for url in [
            "javascript:alert(1)",
            "file:///private/file",
            "https://user:password@example.com",
        ] {
            let mut body = base.clone();
            body["mutations"][0]["payload"]["url"] = json!(url);
            assert!(
                serde_json::from_value::<Exchange>(body)
                    .unwrap()
                    .validate()
                    .is_err()
            );
        }
        let mut input: Exchange = serde_json::from_value(base).unwrap();
        input.cursor = -1;
        assert!(input.validate().is_err());
        input.cursor = 0;
        input.version = 2;
        assert!(input.validate().is_err());
        input.version = 1;
        input.mutations[0].payload.as_mut().unwrap().scroll_y = Some(f64::NAN);
        assert!(input.validate().is_err());
        input.mutations[0].payload.as_mut().unwrap().scroll_y = None;
        input.mutations.push(input.mutations[0].clone());
        assert!(input.validate().is_err());
        input.mutations = vec![input.mutations[0].clone(); 201];
        assert!(input.validate().is_err());
    }
    #[test]
    fn encryption_authenticates_account_record_device_revision_and_tombstone() {
        let cipher = SecretBox::new(&"a5".repeat(32)).unwrap();
        let payload = Some(Payload {
            title: "Private bookmark".into(),
            url: "https://example.com/private".into(),
            visited_at: None,
            is_pinned: None,
            scroll_x: None,
            scroll_y: None,
        });
        let context = record_context("account-a", "bookmark", "record", 1, "device", false, 1000);
        let first = cipher.seal(&payload, &context).unwrap();
        let second = cipher.seal(&payload, &context).unwrap();
        assert_ne!(first, second);
        assert!(!first.contains("example.com"));
        assert_eq!(
            cipher.open::<Option<Payload>>(&first, &context).unwrap(),
            payload
        );
        for wrong in [
            record_context("account-b", "bookmark", "record", 1, "device", false, 1000),
            record_context("account-a", "history", "record", 1, "device", false, 1000),
            record_context("account-a", "bookmark", "record", 2, "device", false, 1000),
            record_context(
                "account-a",
                "bookmark",
                "record",
                1,
                "other-device",
                false,
                1000,
            ),
            record_context("account-a", "bookmark", "record", 1, "device", true, 1000),
        ] {
            assert!(cipher.open::<Option<Payload>>(&first, &wrong).is_err());
        }
    }
    #[test]
    fn key_file_must_be_private_regular_and_original_material_is_not_replaced() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("fixture-key");
        std::fs::write(&path, "a5".repeat(32)).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        }
        assert_eq!(read_key(&path).unwrap().as_str(), "a5".repeat(32));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
            assert!(read_key(&path).is_err());
        }
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "a5".repeat(32));
    }
}
