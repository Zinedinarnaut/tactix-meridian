//! Atlas account credentials use WebAuthn at the configured HTTPS origin. Native
//! sessions, passwords and verifier secrets stay outside the verification page.
use crate::auth::{self, Identity, SignIn, User};
use crate::crypto::{challenge, digest, opaque_token, secret_equal};
use crate::error::{Error, Result};
use axum::extract::{ConnectInfo, DefaultBodyLimit, State};
use axum::http::{HeaderMap, Method, StatusCode, header};
use axum::response::{Html, IntoResponse};
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use postgres::Transaction;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use uuid::Uuid;
use webauthn_rs::prelude::*;
use zeroize::Zeroizing;

pub(crate) const STATUS: &str = "/v1/browser/passkeys/status";
const START: &str = "/v1/browser/passkeys/start";
pub(crate) const VERIFY: &str = "/v1/browser/passkeys/verify";
const SCRIPT: &str = "/v1/browser/passkeys/verify.js";
const STYLE: &str = "/v1/browser/passkeys/verify.css";
const OPTIONS: &str = "/v1/browser/passkeys/options";
const FINISH: &str = "/v1/browser/passkeys/finish";
const EXCHANGE: &str = "/v1/browser/passkeys/exchange";
const CREDENTIALS: &str = "/v1/browser/passkeys/credentials";
const REMOVE: &str = "/v1/browser/passkeys/remove";
const MAX_KEYS: i64 = 10;
const FLOW_LIMIT: usize = 128;
const FLOW_TTL: Duration = Duration::from_secs(300);
const BODY_LIMIT: usize = 64 * 1024;
const USER_COLUMNS: &str = "id AS user_id, username, display_name, role, scopes, password_hash";
const SELECT_ACTIVE_KEYS: &str = "SELECT id, name, created_at, credential_id, public_credential
    FROM auth.passkeys WHERE user_id = $1 AND rp_id = $2 AND revoked_at IS NULL
    ORDER BY created_at, id LIMIT 10";

pub(crate) fn allowed(method: &Method, path: &str) -> bool {
    (*method == Method::GET && matches!(path, STATUS | VERIFY | SCRIPT | STYLE | CREDENTIALS))
        || (*method == Method::POST && matches!(path, START | OPTIONS | FINISH | EXCHANGE | REMOVE))
}
pub(crate) fn is_browser_request(method: &Method, path: &str) -> bool {
    *method == Method::POST && matches!(path, OPTIONS | FINISH)
}
fn fixed_token(value: &str) -> bool {
    value.len() == 43
        && URL_SAFE_NO_PAD
            .decode(value)
            .is_ok_and(|bytes| bytes.len() == 32)
}
fn valid_verifier(value: &str) -> bool {
    (43..=128).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
}
fn flow_ended() -> Error {
    Error::http(
        410,
        "The passkey request expired or has already been used. Open Meridian to try again.",
    )
}
fn credential_failed() -> Error {
    Error::http(403, "Meridian could not verify that passkey or security key.")
}
fn incorrect_password() -> Error {
    Error::http(403, "The current Meridian password was incorrect.")
}
fn no_key() -> Error {
    Error::http(
        404,
        "A passkey is unavailable for that sign-in. Use your password or try another username.",
    )
}
fn invalid_request() -> Error {
    Error::Invalid("The Meridian passkey request was invalid.")
}

#[derive(Deserialize, Clone, Copy)]
#[serde(rename_all = "camelCase")]
enum Kind {
    SignIn,
    Register,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Start {
    kind: Kind,
    username: Option<String>,
    name: Option<String>,
    password: Option<String>,
    code_challenge: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct BrowserFlow {
    flow_id: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Finish {
    flow_id: String,
    credential: Value,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Exchange {
    flow_id: String,
    code_verifier: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Remove {
    id: String,
    password: String,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct KeySummary {
    id: String,
    name: String,
    created_at: String,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ExchangeResponse {
    status: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    account: Option<SignIn>,
}

enum Ceremony {
    SignIn(Box<PasskeyAuthentication>, HashMap<Vec<u8>, String>),
    Register(Box<PasskeyRegistration>),
}
enum Completed {
    SignIn(AuthenticationResult, String),
    Register(Passkey),
}
enum Step {
    Ready(Value, Ceremony),
    Offered(Ceremony),
    Done(Completed),
    Failed,
}
struct Enrollment {
    session_id: String,
    name: String,
}
struct Flow {
    expires: Instant,
    app_proof: String,
    user_id: String,
    password_epoch: String,
    enrollment: Option<Enrollment>,
    step: Step,
}
#[derive(Default)]
struct Flows(HashMap<String, Flow>);
impl Flows {
    fn clear_expired(&mut self, now: Instant) {
        self.0.retain(|_, flow| flow.expires > now);
    }
    fn insert(&mut self, id: String, flow: Flow) -> Result<()> {
        self.clear_expired(Instant::now());
        if self.0.len() >= FLOW_LIMIT {
            return Err(Error::http(
                429,
                "Meridian passkeys are busy. Try again shortly.",
            ));
        }
        self.0.insert(id, flow);
        Ok(())
    }
    fn current(&mut self, id: &str) -> Result<&mut Flow> {
        if !fixed_token(id) {
            return Err(invalid_request());
        }
        self.clear_expired(Instant::now());
        self.0.get_mut(id).ok_or_else(flow_ended)
    }
    fn exchange(
        &mut self,
        id: &str,
        verifier: &str,
        identity: Option<&Identity>,
    ) -> Result<Option<Flow>> {
        let flow = self.current(id)?;
        if !secret_equal(&flow.app_proof, &challenge(verifier)) {
            return Err(credential_failed());
        }
        if let Some(enrollment) = &flow.enrollment
            && !identity
                .is_some_and(|i| i.user.id == flow.user_id && i.session.id == enrollment.session_id)
        {
            return Err(auth::unauthorized());
        }
        if matches!(flow.step, Step::Ready(..) | Step::Offered(_)) {
            return Ok(None);
        }
        Ok(self.0.remove(id))
    }
}

pub(crate) struct Service {
    auth: Arc<auth::Service>,
    origin: String,
    rp_id: String,
    webauthn: Webauthn,
    flows: Mutex<Flows>,
}
fn stable_origin(origin: &str) -> Option<Url> {
    let parsed = Url::parse(origin).ok()?;
    let Some(url::Host::Domain(host)) = parsed.host() else {
        return None;
    };
    if parsed.scheme() != "https"
        || parsed.path() != "/"
        || parsed.query().is_some()
        || parsed.fragment().is_some()
        || parsed.password().is_some()
        || !parsed.username().is_empty()
        || crate::config::is_local_host(host)
        || host.len() > 253
        || !host.contains('.')
        || host.ends_with('.')
        || host == "trycloudflare.com"
        || host.ends_with(".trycloudflare.com")
    {
        return None;
    }
    Some(parsed)
}
impl Service {
    pub(crate) async fn open(auth: Arc<auth::Service>, origin: &str) -> Result<Option<Arc<Self>>> {
        let Some(origin) = stable_origin(origin) else {
            return Ok(None);
        };
        let rp_id = origin.host_str().ok_or_else(invalid_request)?.to_owned();
        let webauthn = WebauthnBuilder::new(&rp_id, &origin)
            .map_err(|_| invalid_request())?
            .rp_name("TACTIX Meridian")
            .allow_subdomains(false)
            .allow_any_port(false)
            .timeout(Duration::from_secs(120))
            .build()
            .map_err(|_| invalid_request())?;
        auth.run(|_, db, _| {
            db.query("SELECT id, user_id, rp_id, credential_id, public_credential, name, created_at, revoked_at FROM auth.passkeys WHERE FALSE", &[])
                .map_err(|_| Error::Invalid("The passkey database migration must be installed before enabling Meridian passkeys."))?;
            Ok(())
        }).await?;
        Ok(Some(Arc::new(Self {
            auth,
            origin: origin.origin().ascii_serialization(),
            rp_id,
            webauthn,
            flows: Mutex::new(Flows::default()),
        })))
    }
    pub(crate) fn origin(&self) -> &str {
        &self.origin
    }
    async fn identity(&self, headers: &HeaderMap, ip: IpAddr) -> Result<Identity> {
        let token = headers
            .get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.strip_prefix("Bearer "))
            .ok_or_else(auth::unauthorized)?;
        let identity = self.auth.identify_online(token, ip).await?;
        if !identity
            .user
            .scopes
            .iter()
            .any(|scope| scope == "browser:session")
        {
            return Err(credential_failed());
        }
        Ok(identity)
    }
    async fn account_for_login(
        &self,
        username: String,
        ip: IpAddr,
    ) -> Result<(User, String, Vec<(Passkey, String)>)> {
        let rp_id = self.rp_id.clone();
        self.auth.run(move |service, db, redis| {
            service.rate(redis, "passkey-start-ip", &ip.to_string(), 60, 60)?;
            service.rate(redis, "passkey-start-name", &username, 12, 300)?;
            let query = format!("SELECT {USER_COLUMNS} FROM auth.users WHERE username = $1 AND NOT disabled AND 'browser:session' = ANY(scopes)");
            let user = db.query_opt(&query, &[&username]).map_err(|_| auth::unavailable())?.ok_or_else(no_key)?;
            let account = auth::user(&user);
            let epoch = digest(user.get::<_, &str>("password_hash"));
            let keys = db.query(SELECT_ACTIVE_KEYS, &[&account.id, &rp_id]).map_err(|_| auth::unavailable())?;
            if keys.is_empty() {
                return Err(no_key());
            }
            let keys = keys.into_iter().map(|row| {
                let blob: &str = row.get("public_credential");
                Ok((serde_json::from_str::<Passkey>(blob)?, digest(blob)))
            }).collect::<Result<_>>()?;
            Ok((account, epoch, keys))
        }).await
    }
    async fn step_up(
        &self,
        identity: &Identity,
        password: Zeroizing<String>,
        ip: IpAddr,
    ) -> Result<String> {
        if password.is_empty() || password.len() > 1024 {
            return Err(invalid_request());
        }
        let user_id = identity.user.id.clone();
        let semaphore = self.auth.password_permit().await?;
        self.auth
            .run(move |service, db, redis| {
                let _permit = semaphore;
                service.rate(redis, "passkey-management-ip", &ip.to_string(), 25, 300)?;
                service.rate(redis, "passkey-management-user", &user_id, 10, 300)?;
                let row = db
                    .query_opt(
                        "SELECT password_hash FROM auth.users
                WHERE id = $1 AND NOT disabled AND 'browser:session' = ANY(scopes)",
                        &[&user_id],
                    )
                    .map_err(|_| auth::unavailable())?
                    .ok_or_else(auth::unauthorized)?;
                let hash = row.get::<_, &str>("password_hash");
                if !auth::verify_password(&password, hash) {
                    return Err(incorrect_password());
                }
                Ok(digest(hash))
            })
            .await
    }
    async fn commit(&self, flow: Flow, identity: Option<Identity>) -> Result<ExchangeResponse> {
        let rp_id = self.rp_id.clone();
        match flow.step {
            Step::Done(Completed::Register(key)) => {
                let enrollment = flow.enrollment.ok_or_else(invalid_request)?;
                let active_session = identity.ok_or_else(auth::unauthorized)?.session.id;
                let credential_id: &[u8] = key.cred_id().as_ref();
                let credential_id = credential_id.to_vec();
                let serialized = serde_json::to_string(&key)?;
                if credential_id.is_empty()
                    || credential_id.len() > 1023
                    || serialized.len() > 16384
                {
                    return Err(credential_failed());
                }
                self.auth.run(move |_, db, _| {
                    let mut tx = db.transaction().map_err(|_| auth::unavailable())?;
                    guarded_account(&mut tx, &flow.user_id, &flow.password_epoch, Some(&active_session))?;
                    let count: i64 = tx.query_one("SELECT count(*) FROM auth.passkeys WHERE user_id = $1 AND rp_id = $2 AND revoked_at IS NULL", &[&flow.user_id, &rp_id])
                        .map_err(|_| auth::unavailable())?.get(0);
                    if count >= MAX_KEYS {
                        return Err(Error::http(409, "Remove an existing passkey before adding another."));
                    }
                    let id = Uuid::new_v4().to_string();
                    let inserted = tx.execute("INSERT INTO auth.passkeys (id, user_id, rp_id, credential_id, public_credential, name, created_at)
                        VALUES ($1,$2,$3,$4,$5,$6,$7) ON CONFLICT (rp_id, credential_id) DO NOTHING",
                        &[&id, &flow.user_id, &rp_id, &credential_id, &serialized, &enrollment.name, &auth::now()])
                        .map_err(|_| auth::unavailable())?;
                    if inserted != 1 {
                        return Err(Error::http(409, "That passkey already belongs to a Meridian account or was previously removed."));
                    }
                    tx.commit().map_err(|_| auth::unavailable())
                }).await?;
                Ok(ExchangeResponse {
                    status: "complete",
                    account: None,
                })
            }
            Step::Done(Completed::SignIn(result, expected_credential)) => {
                let account = self.auth.run(move |service, db, redis| {
                    let mut tx = db.transaction().map_err(|_| auth::unavailable())?;
                    let account = guarded_account(&mut tx, &flow.user_id, &flow.password_epoch, None)?;
                    let id: &[u8] = result.cred_id().as_ref();
                    let row = tx.query_opt("SELECT id, public_credential FROM auth.passkeys
                        WHERE user_id = $1 AND rp_id = $2 AND credential_id = $3 AND revoked_at IS NULL FOR UPDATE",
                        &[&flow.user_id, &rp_id, &id]).map_err(|_| auth::unavailable())?
                        .ok_or_else(credential_failed)?;
                    let blob = row.get::<_, &str>("public_credential");
                    // Fail closed if this credential changed while the browser was open.
                    if !secret_equal(&digest(blob), &expected_credential) {
                        return Err(credential_failed());
                    }
                    let mut key: Passkey = serde_json::from_str(blob)?;
                    if key.update_credential(&result).ok_or_else(credential_failed)? {
                        let updated = serde_json::to_string(&key)?;
                        tx.execute("UPDATE auth.passkeys SET public_credential = $2 WHERE id = $1", &[&row.get::<_, &str>("id"), &updated])
                            .map_err(|_| auth::unavailable())?;
                    }
                    let sign_in = auth::insert_session(service, &mut tx, account, "Meridian Passkey")?;
                    service.cache_sign_in(redis, &sign_in)?;
                    tx.commit().map_err(|_| auth::unavailable())?;
                    Ok(sign_in)
                }).await?;
                Ok(ExchangeResponse {
                    status: "complete",
                    account: Some(account),
                })
            }
            Step::Failed => Ok(ExchangeResponse {
                status: "failed",
                account: None,
            }),
            _ => Err(flow_ended()),
        }
    }
}

fn guarded_account(
    tx: &mut Transaction<'_>,
    user_id: &str,
    password_epoch: &str,
    session_id: Option<&str>,
) -> Result<User> {
    auth::lock_atlas_user(tx, user_id)?;
    if let Some(session_id) = session_id {
        let live = tx.query_opt("SELECT id FROM auth.sessions
            WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL AND refresh_expires_at > $3 FOR UPDATE",
            &[&session_id, &user_id, &auth::now()]).map_err(|_| auth::unavailable())?;
        if live.is_none() {
            return Err(auth::unauthorized());
        }
    }
    let query = format!(
        "SELECT {USER_COLUMNS} FROM auth.users WHERE id = $1 AND NOT disabled AND 'browser:session' = ANY(scopes)"
    );
    let user = tx
        .query_opt(&query, &[&user_id])
        .map_err(|_| auth::unavailable())?
        .ok_or_else(auth::unauthorized)?;
    if !secret_equal(
        &digest(user.get::<_, &str>("password_hash")),
        password_epoch,
    ) {
        return Err(credential_failed());
    }
    Ok(auth::user(&user))
}

async fn start(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<Start>,
) -> Result<Json<Value>> {
    let password = request.password.map(Zeroizing::new);
    if !fixed_token(&request.code_challenge) {
        return Err(invalid_request());
    }
    let (user_id, epoch, enrollment, options, ceremony) = match request.kind {
        Kind::SignIn => {
            if password.is_some()
                || request.name.is_some()
                || headers.contains_key(header::AUTHORIZATION)
            {
                return Err(invalid_request());
            }
            let name =
                auth::normalize_username(request.username.as_deref().ok_or_else(invalid_request)?)
                    .map_err(|_| no_key())?;
            let (user, epoch, keys) = service.account_for_login(name, peer.ip()).await?;
            let mut digests = HashMap::with_capacity(keys.len());
            let keys: Vec<_> = keys
                .into_iter()
                .map(|(key, hash)| {
                    let id: &[u8] = key.cred_id().as_ref();
                    digests.insert(id.to_vec(), hash);
                    key
                })
                .collect();
            let (options, state) = service
                .webauthn
                .start_passkey_authentication(&keys)
                .map_err(|_| credential_failed())?;
            (
                user.id,
                epoch,
                None,
                serde_json::to_value(options)?,
                Ceremony::SignIn(Box::new(state), digests),
            )
        }
        Kind::Register => {
            if request.username.is_some() {
                return Err(invalid_request());
            }
            let name = request
                .name
                .as_deref()
                .map(str::trim)
                .ok_or_else(invalid_request)?;
            if !(1..=64).contains(&name.chars().count()) || name.chars().any(char::is_control) {
                return Err(invalid_request());
            }
            let password = password.ok_or_else(invalid_request)?;
            let identity = service.identity(&headers, peer.ip()).await?;
            let epoch = service.step_up(&identity, password, peer.ip()).await?;
            let user_id = identity.user.id.clone();
            let rp_id = service.rp_id.clone();
            let ids = service
                .auth
                .run(move |_, db, _| {
                    let rows = db
                        .query(SELECT_ACTIVE_KEYS, &[&user_id, &rp_id])
                        .map_err(|_| auth::unavailable())?;
                    if rows.len() >= MAX_KEYS as usize {
                        return Err(Error::http(
                            409,
                            "Remove an existing passkey before adding another.",
                        ));
                    }
                    Ok(rows
                        .into_iter()
                        .map(|row| {
                            let bytes: Vec<u8> = row.get("credential_id");
                            CredentialID::from(bytes)
                        })
                        .collect::<Vec<_>>())
                })
                .await?;
            let id = Uuid::parse_str(&identity.user.id).map_err(|_| auth::unavailable())?;
            let (options, state) = service
                .webauthn
                .start_passkey_registration(
                    id,
                    &identity.user.username,
                    &identity.user.display_name,
                    Some(ids),
                )
                .map_err(|_| credential_failed())?;
            let enrollment = Enrollment {
                session_id: identity.session.id,
                name: name.into(),
            };
            (
                identity.user.id,
                epoch,
                Some(enrollment),
                serde_json::to_value(options)?,
                Ceremony::Register(Box::new(state)),
            )
        }
    };
    let flow_id = opaque_token();
    service
        .flows
        .lock()
        .map_err(|_| auth::unavailable())?
        .insert(
            flow_id.clone(),
            Flow {
                expires: Instant::now() + FLOW_TTL,
                app_proof: request.code_challenge,
                user_id,
                password_epoch: epoch,
                enrollment,
                step: Step::Ready(options, ceremony),
            },
        )?;
    Ok(Json(json!({"flowId":flow_id})))
}

async fn options(
    State(service): State<Arc<Service>>,
    Json(request): Json<BrowserFlow>,
) -> Result<Json<Value>> {
    let mut flows = service.flows.lock().map_err(|_| auth::unavailable())?;
    let flow = flows.current(&request.flow_id)?;
    if !matches!(flow.step, Step::Ready(..)) {
        return Err(flow_ended());
    }
    let Step::Ready(mut options, ceremony) = std::mem::replace(&mut flow.step, Step::Failed) else {
        return Err(flow_ended());
    };
    flow.step = Step::Offered(ceremony);
    options["kind"] = json!(if flow.enrollment.is_some() {
        "register"
    } else {
        "signIn"
    });
    Ok(Json(options))
}

async fn finish(
    State(service): State<Arc<Service>>,
    Json(request): Json<Finish>,
) -> Result<StatusCode> {
    let mut flows = service.flows.lock().map_err(|_| auth::unavailable())?;
    let flow = flows.current(&request.flow_id)?;
    if !matches!(flow.step, Step::Offered(_)) {
        return Err(flow_ended());
    }
    let Step::Offered(ceremony) = std::mem::replace(&mut flow.step, Step::Failed) else {
        return Err(flow_ended());
    };
    let outcome = match ceremony {
        Ceremony::Register(state) => {
            let credential: RegisterPublicKeyCredential =
                serde_json::from_value(request.credential).map_err(|_| credential_failed())?;
            let key = service
                .webauthn
                .finish_passkey_registration(&credential, &state)
                .map_err(|_| credential_failed())?;
            Completed::Register(key)
        }
        Ceremony::SignIn(state, mut hashes) => {
            let credential: PublicKeyCredential =
                serde_json::from_value(request.credential).map_err(|_| credential_failed())?;
            let result = service
                .webauthn
                .finish_passkey_authentication(&credential, &state)
                .map_err(|_| credential_failed())?;
            let id: &[u8] = result.cred_id().as_ref();
            let hash = hashes.remove(id).ok_or_else(credential_failed)?;
            Completed::SignIn(result, hash)
        }
    };
    flow.step = Step::Done(outcome);
    Ok(StatusCode::NO_CONTENT)
}

async fn exchange(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<Exchange>,
) -> Result<Json<ExchangeResponse>> {
    let verifier = Zeroizing::new(request.code_verifier);
    if !valid_verifier(&verifier) {
        return Err(invalid_request());
    }
    // App proof is checked before expensive authentication. An open browser never receives it.
    let requires_bearer = {
        let mut flows = service.flows.lock().map_err(|_| auth::unavailable())?;
        let flow = flows.current(&request.flow_id)?;
        if !secret_equal(&flow.app_proof, &challenge(&verifier)) {
            return Err(credential_failed());
        }
        if matches!(flow.step, Step::Ready(..) | Step::Offered(_)) {
            return Ok(Json(ExchangeResponse {
                status: "pending",
                account: None,
            }));
        }
        flow.enrollment.is_some()
    };
    let identity = if requires_bearer {
        Some(service.identity(&headers, peer.ip()).await?)
    } else {
        None
    };
    let flow = service
        .flows
        .lock()
        .map_err(|_| auth::unavailable())?
        .exchange(&request.flow_id, &verifier, identity.as_ref())?;
    match flow {
        Some(flow) => Ok(Json(service.commit(flow, identity).await?)),
        None => Ok(Json(ExchangeResponse {
            status: "pending",
            account: None,
        })),
    }
}

async fn credentials(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Result<Json<Value>> {
    let identity = service.identity(&headers, peer.ip()).await?;
    let rp_id = service.rp_id.clone();
    let keys = service
        .auth
        .run(move |_, db, _| {
            let rows = db
                .query(SELECT_ACTIVE_KEYS, &[&identity.user.id, &rp_id])
                .map_err(|_| auth::unavailable())?;
            Ok(rows
                .into_iter()
                .map(|row| KeySummary {
                    id: row.get("id"),
                    name: row.get("name"),
                    created_at: auth::date(row.get("created_at")),
                })
                .collect::<Vec<_>>())
        })
        .await?;
    Ok(Json(json!({"credentials": keys})))
}

async fn remove(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<Remove>,
) -> Result<StatusCode> {
    let password = Zeroizing::new(request.password);
    let id = Uuid::parse_str(&request.id)
        .map_err(|_| invalid_request())?
        .to_string();
    let identity = service.identity(&headers, peer.ip()).await?;
    let epoch = service.step_up(&identity, password, peer.ip()).await?;
    let rp_id = service.rp_id.clone();
    service
        .auth
        .run(move |_, db, _| {
            let user_id = identity.user.id;
            let mut tx = db.transaction().map_err(|_| auth::unavailable())?;
            guarded_account(&mut tx, &user_id, &epoch, Some(&identity.session.id))?;
            let updated = tx
                .execute(
                    "UPDATE auth.passkeys SET revoked_at = $4
            WHERE id = $1 AND user_id = $2 AND rp_id = $3 AND revoked_at IS NULL",
                    &[&id, &user_id, &rp_id, &auth::now()],
                )
                .map_err(|_| auth::unavailable())?;
            if updated == 0 {
                return Err(Error::http(404, "That Meridian passkey could not be found."));
            }
            tx.commit().map_err(|_| auth::unavailable())
        })
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) fn router(service: Option<Arc<Service>>) -> Router {
    let available = service.is_some();
    let router = Router::new().route(
        STATUS,
        get(move || async move { Json(json!({"available":available})) }),
    );
    let Some(service) = service else {
        return router;
    };
    router.merge(
        Router::new()
            .route(START, post(start))
            .route(
                VERIFY,
                get(|| async { Html(include_str!("passkeys/verify.html")).into_response() }),
            )
            .route(
                SCRIPT,
                get(|| async {
                    (
                        [(
                            header::CONTENT_TYPE,
                            "application/javascript; charset=utf-8",
                        )],
                        include_str!("passkeys/verify.js"),
                    )
                }),
            )
            .route(
                STYLE,
                get(|| async {
                    (
                        [(header::CONTENT_TYPE, "text/css; charset=utf-8")],
                        include_str!("passkeys/verify.css"),
                    )
                }),
            )
            .route(OPTIONS, post(options))
            .route(FINISH, post(finish))
            .route(EXCHANGE, post(exchange))
            .route(CREDENTIALS, get(credentials))
            .route(REMOVE, post(remove))
            .layer(DefaultBodyLimit::max(BODY_LIMIT))
            .with_state(service),
    )
}

#[cfg(test)]
mod tests;
