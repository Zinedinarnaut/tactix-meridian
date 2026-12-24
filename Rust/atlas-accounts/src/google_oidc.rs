//! Optional Google OIDC for the isolated public listener. Codes live only in
//! bounded, expiring RAM; neither Google tokens nor email addresses are stored.
use crate::{
    auth,
    crypto::{digest, opaque_token, secret_equal},
    error::{Error, Result},
};
use axum::{
    Json, Router,
    body::Bytes,
    extract::{ConnectInfo, DefaultBodyLimit, Query, State},
    http::HeaderMap,
    response::Redirect,
    routing::{get, post},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    net::SocketAddr,
    path::Path,
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::sync::Mutex;
use zeroize::Zeroizing;

const CALLBACK: &str = "atlas-auth://google";
const PREFIX: &str = "/v1/browser/auth/google";
const TTL: Duration = Duration::from_secs(300);
fn rejected() -> Error {
    Error::http(
        401,
        "Google sign-in could not be verified. Start again from Meridian.",
    )
}
fn unavailable() -> Error {
    Error::http(
        503,
        "Google sign-in is not configured or is temporarily unavailable.",
    )
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Config {
    version: u32,
    #[serde(rename = "clientID")]
    client_id: String,
    client_secret: String,
}
impl Config {
    pub fn from_file(path: &Path) -> Result<Self> {
        let meta = std::fs::symlink_metadata(path).map_err(|_| unavailable())?;
        if !path.is_absolute() || !meta.file_type().is_file() || meta.len() > 8192 {
            return Err(unavailable());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if meta.permissions().mode() & 0o077 != 0 {
                return Err(unavailable());
            }
        }
        let bytes = Zeroizing::new(std::fs::read(path).map_err(|_| unavailable())?);
        let config: Self = serde_json::from_slice(&bytes).map_err(|_| unavailable())?;
        if config.version != 1
            || config.client_id.len() > 256
            || !config.client_id.ends_with(".apps.googleusercontent.com")
            || !config
                .client_id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-._".contains(&b))
            || !(1..=1024).contains(&config.client_secret.len())
            || config.client_secret.chars().any(char::is_control)
        {
            return Err(unavailable());
        }
        Ok(config)
    }
}
struct Flow {
    challenge: String,
    client_state: String,
    nonce: String,
    linked_user: Option<String>,
    created: Instant,
}
struct Ticket {
    flow: Flow,
    google_code: Zeroizing<String>,
}
#[derive(Default)]
struct Flows {
    states: HashMap<String, Flow>,
    tickets: HashMap<String, Ticket>,
}
impl Flows {
    fn prune(&mut self) {
        self.states.retain(|_, v| v.created.elapsed() < TTL);
        self.tickets.retain(|_, v| v.flow.created.elapsed() < TTL);
    }
    fn add(&mut self, flow: Flow) -> Result<String> {
        self.prune();
        if self.states.len() + self.tickets.len() >= 128 {
            return Err(Error::http(
                429,
                "Google sign-in is busy. Try again shortly.",
            ));
        }
        let state = opaque_token();
        self.states.insert(digest(&state), flow);
        Ok(state)
    }
    fn callback(&mut self, state: &str, code: String) -> Result<(String, String)> {
        self.prune();
        let flow = self.states.remove(&digest(state)).ok_or_else(rejected)?;
        let client_state = flow.client_state.clone();
        let ticket = opaque_token();
        self.tickets.insert(
            digest(&ticket),
            Ticket {
                flow,
                google_code: Zeroizing::new(code),
            },
        );
        Ok((ticket, client_state))
    }
    fn exchange(&mut self, code: &str, verifier: &str, user: Option<&str>) -> Result<Ticket> {
        self.prune();
        let key = digest(code);
        let ticket = self.tickets.get(&key).ok_or_else(rejected)?;
        if !valid_verifier(verifier)
            || !secret_equal(&ticket.flow.challenge, &challenge(verifier))
            || ticket.flow.linked_user.as_deref() != user
        {
            return Err(rejected());
        }
        Ok(self.tickets.remove(&key).expect("checked ticket"))
    }
}
#[derive(Default)]
struct KeyCache {
    keys: Vec<Jwk>,
    fetched: Option<Instant>,
}
#[derive(Clone, Deserialize)]
struct Jwk {
    kid: String,
    kty: String,
    n: String,
    e: String,
    #[serde(default)]
    alg: Option<String>,
    #[serde(rename = "use", default)]
    usage: Option<String>,
}
#[derive(Deserialize)]
struct Jwks {
    keys: Vec<Jwk>,
}
#[derive(Deserialize, Clone)]
struct Claims {
    sub: String,
    aud: String,
    iss: String,
    exp: u64,
    iat: u64,
    nonce: String,
    #[serde(default)]
    azp: Option<String>,
    #[serde(default)]
    name: Option<String>,
}
#[derive(Deserialize)]
struct TokenResponse {
    #[serde(deserialize_with = "secret_string")]
    id_token: Zeroizing<String>,
}
fn secret_string<'de, D: serde::Deserializer<'de>>(
    decoder: D,
) -> std::result::Result<Zeroizing<String>, D::Error> {
    String::deserialize(decoder).map(Zeroizing::new)
}

pub struct Service {
    auth: Arc<auth::Service>,
    client_id: String,
    client_secret: Zeroizing<String>,
    redirect: String,
    http: reqwest::Client,
    flows: Mutex<Flows>,
    keys: Mutex<KeyCache>,
    allow_creation: bool,
}
impl Service {
    pub async fn open(
        auth: Arc<auth::Service>,
        config: Config,
        origin: &str,
        allow_creation: bool,
    ) -> Result<Arc<Self>> {
        // SELECT-only startup. The operator must initialize and grant the table.
        auth.run(|_, pg, _| {
            pg.query(
                "SELECT issuer,subject,user_id FROM auth.google_identities WHERE FALSE",
                &[],
            )
            .map_err(|_| unavailable())?;
            Ok(())
        })
        .await?;
        let http = reqwest::Client::builder()
            .https_only(true)
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(12))
            .connect_timeout(Duration::from_secs(5))
            .build()
            .map_err(|_| unavailable())?;
        Ok(Arc::new(Self {
            auth,
            client_id: config.client_id,
            client_secret: Zeroizing::new(config.client_secret),
            redirect: format!("{}{PREFIX}/callback", origin.trim_end_matches('/')),
            http,
            flows: Mutex::new(Flows::default()),
            keys: Mutex::new(KeyCache::default()),
            allow_creation,
        }))
    }
    async fn quota(&self, ip: std::net::IpAddr) -> Result<()> {
        self.auth
            .run(move |s, _, redis| s.rate(redis, "google-start", &ip.to_string(), 30, 60))
            .await
    }
    async fn principal(&self, headers: &HeaderMap, ip: std::net::IpAddr) -> Result<Option<String>> {
        let Some(header) = headers.get("authorization") else {
            return Ok(None);
        };
        let bearer = header
            .to_str()
            .ok()
            .and_then(|s| s.strip_prefix("Bearer "))
            .filter(|s| s.len() <= 1024)
            .ok_or_else(rejected)?;
        let identity = self.auth.identify_online(bearer, ip).await?;
        if !identity.user.scopes.iter().any(|s| s == "browser:session") {
            return Err(Error::http(
                403,
                "This account cannot access a browser profile.",
            ));
        }
        Ok(Some(identity.user.id))
    }
    async fn id_token(&self, token: &str, nonce: &str) -> Result<Claims> {
        if token.len() > 16384 {
            return Err(rejected());
        }
        let header = decode_header(token).map_err(|_| rejected())?;
        if header.alg != Algorithm::RS256 {
            return Err(rejected());
        }
        let kid = header
            .kid
            .filter(|s| !s.is_empty() && s.len() <= 128)
            .ok_or_else(rejected)?;
        let mut cache = self.keys.lock().await;
        let age = cache.fetched.map(|at| at.elapsed());
        let found = cache.keys.iter().any(|key| key.kid == kid);
        // Unknown kids trigger a throttled fixed-origin refresh; no jku/x5u URL is followed.
        if age.is_none_or(|age| age > Duration::from_secs(3600))
            || (!found && age.is_some_and(|age| age > Duration::from_secs(30)))
        {
            let response = self
                .http
                .get("https://www.googleapis.com/oauth2/v3/certs")
                .send()
                .await
                .map_err(|_| unavailable())?;
            let bytes = bounded_response(response, 65536).await?;
            let keys: Jwks = serde_json::from_slice(&bytes).map_err(|_| unavailable())?;
            if keys.keys.is_empty() || keys.keys.len() > 16 {
                return Err(unavailable());
            }
            cache.keys = keys.keys;
            cache.fetched = Some(Instant::now());
        }
        let jwk = cache
            .keys
            .iter()
            .find(|key| key.kid == kid)
            .ok_or_else(rejected)?;
        let claims = verify(token, jwk, &self.client_id, nonce)?;
        Ok(claims)
    }
}
fn verify(token: &str, jwk: &Jwk, audience: &str, nonce: &str) -> Result<Claims> {
    if jwk.kty != "RSA"
        || jwk.alg.as_deref().is_some_and(|v| v != "RS256")
        || jwk.usage.as_deref().is_some_and(|v| v != "sig")
        || jwk.n.len() > 2048
        || jwk.e.len() > 16
    {
        return Err(rejected());
    }
    let key = DecodingKey::from_rsa_components(&jwk.n, &jwk.e).map_err(|_| rejected())?;
    let mut validation = Validation::new(Algorithm::RS256);
    validation.set_audience(&[audience]);
    validation.set_issuer(&["https://accounts.google.com", "accounts.google.com"]);
    validation.leeway = 30;
    validation.set_required_spec_claims(&["exp", "iss", "aud", "sub"]);
    let claims = decode::<Claims>(token, &key, &validation)
        .map_err(|_| rejected())?
        .claims;
    let now = chrono::Utc::now().timestamp().max(0) as u64;
    if claims.aud != audience
        || !["accounts.google.com", "https://accounts.google.com"].contains(&claims.iss.as_str())
        || claims.sub.is_empty()
        || claims.sub.len() > 255
        || claims.sub.chars().any(char::is_control)
        || !secret_equal(&claims.nonce, nonce)
        || claims.iat > now + 30
        || claims.exp <= now
        || claims.azp.as_deref().is_some_and(|v| v != audience)
    {
        return Err(rejected());
    }
    Ok(claims)
}
async fn bounded_response(
    mut response: reqwest::Response,
    limit: usize,
) -> Result<Zeroizing<Vec<u8>>> {
    if !response.status().is_success()
        || response.content_length().is_some_and(|n| n > limit as u64)
    {
        return Err(rejected());
    }
    let mut bytes = Zeroizing::new(Vec::new());
    while let Some(chunk) = response.chunk().await.map_err(|_| unavailable())? {
        if bytes.len() + chunk.len() > limit {
            return Err(rejected());
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}
fn challenge(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}
fn opaque(value: &str) -> bool {
    value.len() == 43
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b))
}
fn valid_verifier(value: &str) -> bool {
    (43..=128).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
}
fn parse<T: serde::de::DeserializeOwned>(headers: &HeaderMap, bytes: Bytes) -> Result<T> {
    if !headers
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| {
            v.split(';')
                .next()
                .unwrap_or("")
                .trim()
                .eq_ignore_ascii_case("application/json")
        })
    {
        return Err(Error::http(415, "Use JSON for Google sign-in."));
    }
    serde_json::from_slice(&bytes).map_err(|_| Error::Invalid("Invalid Google sign-in request."))
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Start {
    mode: String,
    code_challenge: String,
    client_state: String,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Started {
    #[serde(rename = "authorizationURL")]
    authorization_url: String,
}
#[derive(Deserialize)]
struct Callback {
    state: String,
    code: Option<String>,
    error: Option<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Exchange {
    code: String,
    code_verifier: String,
    device_name: String,
}
#[derive(Clone)]
struct RouteState(Option<Arc<Service>>);
pub fn router(service: Option<Arc<Service>>) -> Router {
    Router::new()
        .route(&format!("{PREFIX}/status"), get(status))
        .route(&format!("{PREFIX}/start"), post(start))
        .route(&format!("{PREFIX}/callback"), get(callback))
        .route(&format!("{PREFIX}/exchange"), post(exchange))
        .layer(DefaultBodyLimit::max(8192))
        .with_state(RouteState(service))
}
pub fn allowed(method: &axum::http::Method, path: &str) -> bool {
    (method == axum::http::Method::GET
        && matches!(
            path,
            "/v1/browser/auth/google/status" | "/v1/browser/auth/google/callback"
        ))
        || (method == axum::http::Method::POST
            && matches!(
                path,
                "/v1/browser/auth/google/start" | "/v1/browser/auth/google/exchange"
            ))
}
async fn status(State(RouteState(service)): State<RouteState>) -> Json<serde_json::Value> {
    Json(serde_json::json!({"configured":service.is_some()}))
}
async fn start(
    State(RouteState(service)): State<RouteState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<Started>> {
    let service = service.ok_or_else(unavailable)?;
    let input: Start = parse(&headers, body)?;
    if !["signIn", "link"].contains(&input.mode.as_str())
        || !opaque(&input.code_challenge)
        || !opaque(&input.client_state)
    {
        return Err(Error::Invalid("Invalid Google sign-in request."));
    }
    service.quota(peer.ip()).await?;
    let user = service.principal(&headers, peer.ip()).await?;
    if (input.mode == "link") != user.is_some() {
        return Err(rejected());
    }
    let nonce = opaque_token();
    let state = service.flows.lock().await.add(Flow {
        challenge: input.code_challenge.clone(),
        client_state: input.client_state,
        nonce: nonce.clone(),
        linked_user: user,
        created: Instant::now(),
    })?;
    let mut url = url::Url::parse("https://accounts.google.com/o/oauth2/v2/auth")
        .expect("fixed Google endpoint");
    url.query_pairs_mut().extend_pairs([
        ("client_id", service.client_id.as_str()),
        ("redirect_uri", service.redirect.as_str()),
        ("response_type", "code"),
        ("scope", "openid email profile"),
        ("state", state.as_str()),
        ("nonce", nonce.as_str()),
        ("code_challenge", input.code_challenge.as_str()),
        ("code_challenge_method", "S256"),
        ("prompt", "select_account"),
    ]);
    Ok(Json(Started {
        authorization_url: url.to_string(),
    }))
}
async fn callback(
    State(RouteState(service)): State<RouteState>,
    Query(input): Query<Callback>,
) -> Result<Redirect> {
    let service = service.ok_or_else(unavailable)?;
    if !opaque(&input.state) {
        return Err(rejected());
    }
    let code = input.code.unwrap_or_default();
    if code.len() > 4096 || code.chars().any(char::is_control) {
        return Err(rejected());
    }
    let canceled = input.error.is_some() || code.is_empty();
    let (ticket, state) = service.flows.lock().await.callback(&input.state, code)?;
    let mut target = url::Url::parse(CALLBACK).expect("fixed callback");
    target.query_pairs_mut().append_pair("state", &state);
    if canceled {
        service.flows.lock().await.tickets.remove(&digest(&ticket));
        target.query_pairs_mut().append_pair("error", "canceled");
    } else {
        target.query_pairs_mut().append_pair("code", &ticket);
    }
    Ok(Redirect::to(target.as_str()))
}
async fn exchange(
    State(RouteState(service)): State<RouteState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<auth::SignIn>> {
    let service = service.ok_or_else(unavailable)?;
    let input: Exchange = parse(&headers, body)?;
    if !opaque(&input.code)
        || !valid_verifier(&input.code_verifier)
        || input.device_name.is_empty()
        || input.device_name.chars().count() > 64
        || input.device_name.chars().any(char::is_control)
    {
        return Err(rejected());
    }
    service.quota(peer.ip()).await?;
    let user = service.principal(&headers, peer.ip()).await?;
    let ticket =
        service
            .flows
            .lock()
            .await
            .exchange(&input.code, &input.code_verifier, user.as_deref())?;
    let response = service
        .http
        .post("https://oauth2.googleapis.com/token")
        .form(&[
            ("grant_type", "authorization_code"),
            ("client_id", service.client_id.as_str()),
            ("client_secret", service.client_secret.as_str()),
            ("redirect_uri", service.redirect.as_str()),
            ("code", ticket.google_code.as_str()),
            ("code_verifier", input.code_verifier.as_str()),
        ])
        .send()
        .await
        .map_err(|_| unavailable())?;
    let bytes = bounded_response(response, 32768).await?;
    let response: TokenResponse = serde_json::from_slice(&bytes).map_err(|_| rejected())?;
    let claims = service
        .id_token(&response.id_token, &ticket.flow.nonce)
        .await?;
    let display = claims
        .name
        .filter(|s| {
            !s.trim().is_empty() && s.chars().count() <= 80 && !s.chars().any(char::is_control)
        })
        .unwrap_or_else(|| "Google account".into());
    Ok(Json(
        service
            .auth
            .google_sign_in(
                claims.sub,
                display,
                user,
                input.device_name,
                peer.ip(),
                service.allow_creation,
            )
            .await?,
    ))
}
#[cfg(test)]
async fn initialize_schema(postgres_url: &str) -> Result<()> {
    let value = postgres_url.to_owned();
    tokio::task::spawn_blocking(move || {
        let mut config: postgres::Config = value.parse().map_err(|_| unavailable())?;
        config.connect_timeout(Duration::from_secs(3));
        let mut pg = config.connect(postgres::NoTls).map_err(|_| unavailable())?;
        pg.batch_execute(include_str!("google_oidc_schema.sql"))
            .map_err(|_| unavailable())
    })
    .await
    .map_err(|_| unavailable())?
}

#[cfg(test)]
mod tests {
    use super::*;
    fn flow(verifier: &str, user: Option<&str>) -> Flow {
        Flow {
            challenge: challenge(verifier),
            client_state: opaque_token(),
            nonce: opaque_token(),
            linked_user: user.map(str::to_owned),
            created: Instant::now(),
        }
    }
    #[test]
    fn pkce_rfc7636_vector() {
        assert_eq!(
            challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        );
    }
    #[test]
    fn state_ticket_are_single_use_and_bound_to_verifier() {
        let verifier = opaque_token();
        let mut f = Flows::default();
        let state = f.add(flow(&verifier, None)).unwrap();
        assert!(f.callback("bad", "code".into()).is_err());
        let (ticket, _) = f.callback(&state, "google-code".into()).unwrap();
        assert!(f.callback(&state, "code".into()).is_err());
        assert!(f.exchange(&ticket, &opaque_token(), None).is_err());
        assert_eq!(
            f.exchange(&ticket, &verifier, None)
                .unwrap()
                .google_code
                .as_str(),
            "google-code"
        );
        assert!(f.exchange(&ticket, &verifier, None).is_err());
    }
    #[test]
    fn link_requires_same_authenticated_principal() {
        let verifier = opaque_token();
        let mut f = Flows::default();
        let state = f.add(flow(&verifier, Some("alice"))).unwrap();
        let (ticket, _) = f.callback(&state, "code".into()).unwrap();
        assert!(f.exchange(&ticket, &verifier, None).is_err());
        assert!(f.exchange(&ticket, &verifier, Some("bob")).is_err());
        assert!(f.exchange(&ticket, &verifier, Some("alice")).is_ok());
    }
    #[test]
    fn expiration_and_capacity_are_bounded() {
        let mut f = Flows::default();
        let mut expired = flow(&opaque_token(), None);
        expired.created = Instant::now() - TTL;
        let state = f.add(expired).unwrap();
        assert!(f.callback(&state, "code".into()).is_err());
        for _ in 0..128 {
            f.add(flow(&opaque_token(), None)).unwrap();
        }
        assert_eq!(
            f.add(flow(&opaque_token(), None)).unwrap_err().status(),
            429
        );
    }
    #[test]
    fn input_cannot_choose_redirect_or_privileges() {
        assert!(serde_json::from_value::<Start>(serde_json::json!({"mode":"link","codeChallenge":opaque_token(),"clientState":opaque_token(),"redirectURI":"https://evil.example"})).is_err());
        assert!(!valid_verifier("short"));
    }
    fn claims() -> serde_json::Value {
        let now = chrono::Utc::now().timestamp();
        serde_json::json!({"sub":"google-subject-123","aud":"synthetic-client.apps.googleusercontent.com","iss":"https://accounts.google.com","exp":now+300,"iat":now,"nonce":"synthetic-nonce","email":"same-email-never-a-link-key@example.invalid"})
    }
    #[test]
    fn real_rsa_signature_and_claims_validation() {
        use aws_lc_rs::{
            rand::SystemRandom,
            rsa::{KeyPair, KeySize},
            signature::{KeyPair as _, RSA_PKCS1_SHA256},
        };
        // The fixture is created in memory for this test and is never serialized to disk.
        let private = KeyPair::generate(KeySize::Rsa2048).unwrap();
        let public = private.public_key();
        let jwk = Jwk {
            kid: "synthetic-only-key".into(),
            kty: "RSA".into(),
            n: URL_SAFE_NO_PAD.encode(public.modulus().big_endian_without_leading_zero()),
            e: URL_SAFE_NO_PAD.encode(public.exponent().big_endian_without_leading_zero()),
            alg: Some("RS256".into()),
            usage: Some("sig".into()),
        };
        let signed = |claims: serde_json::Value, algorithm: Algorithm| {
            let mut header = jsonwebtoken::Header::new(algorithm);
            header.kid = Some(jwk.kid.clone());
            if algorithm != Algorithm::RS256 {
                let key = jsonwebtoken::EncodingKey::from_secret(b"synthetic-only-wrong-algorithm");
                return jsonwebtoken::encode(&header, &claims, &key).unwrap();
            }
            let message = format!(
                "{}.{}",
                URL_SAFE_NO_PAD.encode(serde_json::to_vec(&header).unwrap()),
                URL_SAFE_NO_PAD.encode(serde_json::to_vec(&claims).unwrap())
            );
            let mut signature = vec![0; public.modulus_len()];
            private
                .sign(
                    &RSA_PKCS1_SHA256,
                    &SystemRandom::new(),
                    message.as_bytes(),
                    &mut signature,
                )
                .unwrap();
            format!("{message}.{}", URL_SAFE_NO_PAD.encode(signature))
        };
        let audience = "synthetic-client.apps.googleusercontent.com";
        assert_eq!(
            verify(
                &signed(claims(), Algorithm::RS256),
                &jwk,
                audience,
                "synthetic-nonce"
            )
            .unwrap()
            .sub,
            "google-subject-123"
        );
        for (key, value) in [
            ("aud", serde_json::json!("wrong-client")),
            ("iss", serde_json::json!("https://evil.example")),
            ("exp", serde_json::json!(1)),
            ("nonce", serde_json::json!("wrong-nonce")),
            ("sub", serde_json::json!("")),
            ("azp", serde_json::json!("another-client")),
            (
                "iat",
                serde_json::json!(chrono::Utc::now().timestamp() + 300),
            ),
        ] {
            let mut c = claims();
            c[key] = value;
            assert!(
                verify(
                    &signed(c, Algorithm::RS256),
                    &jwk,
                    audience,
                    "synthetic-nonce"
                )
                .is_err(),
                "must reject {key}"
            );
        }
        assert!(
            verify(
                &signed(claims(), Algorithm::HS256),
                &jwk,
                audience,
                "synthetic-nonce"
            )
            .is_err()
        );
        let token = signed(claims(), Algorithm::RS256);
        let mut chunks: Vec<_> = token.split('.').map(str::to_owned).collect();
        let replacement = if chunks[2].starts_with('A') { "B" } else { "A" };
        chunks[2].replace_range(0..1, replacement);
        assert!(verify(&chunks.join("."), &jwk, audience, "synthetic-nonce").is_err());
    }

    #[tokio::test]
    async fn unconfigured_google_routes_have_no_private_or_arbitrary_redirect_surface() {
        use axum::{
            body::{Body, to_bytes},
            http::Request,
        };
        use tower::ServiceExt;
        let app = router(None);
        let status = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/browser/auth/google/status")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(status.status().as_u16(), 200);
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(
                &to_bytes(status.into_body(), 1024).await.unwrap()
            )
            .unwrap(),
            serde_json::json!({"configured":false})
        );
        for path in [
            "/v1/browser/auth/google/callback?state=evil&code=secret",
            "/v1/router/status",
        ] {
            let result = app
                .clone()
                .oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
                .await
                .unwrap();
            assert!(matches!(result.status().as_u16(), 503 | 404));
            assert!(result.headers().get("location").is_none());
        }
    }
    #[tokio::test]
    #[ignore = "requires explicit disposable CTOS_TEST_DATA_SERVICES_CONFIG (ctos_test_* and Redis15)"]
    async fn database_link_preserves_identity_hash_and_never_merges_distinct_subjects() {
        let path = std::env::var_os("CTOS_TEST_DATA_SERVICES_CONFIG")
            .expect("explicit disposable runtime required");
        let config = auth::DataServicesConfig::from_file(Path::new(&path)).unwrap();
        assert!(
            url::Url::parse(&config.postgres_url)
                .unwrap()
                .path()
                .starts_with("/ctos_test_"),
            "refuse production PostgreSQL"
        );
        assert_eq!(
            url::Url::parse(&config.redis_url).unwrap().path(),
            "/15",
            "refuse production Redis"
        );
        let suffix = uuid::Uuid::new_v4().simple().to_string();
        let service = auth::Service::open_with_namespace(
            &config.postgres_url,
            &config.redis_url,
            &format!("ctos:auth:test:google:{suffix}"),
        )
        .await
        .unwrap();
        initialize_schema(&config.postgres_url).await.unwrap();
        let original = service
            .create_fixture_account(format!("oidc_{}", &suffix[..20]))
            .await
            .unwrap();
        let original_id = original.id.clone();
        let before = service
            .run(move |_, pg, _| {
                Ok(pg
                    .query_one(
                        "SELECT password_hash FROM auth.users WHERE id=$1",
                        &[&original_id],
                    )
                    .unwrap()
                    .get::<_, String>(0))
            })
            .await
            .unwrap();
        let subject = format!("synthetic-subject-{suffix}");
        let ip = "203.0.113.41".parse().unwrap();
        let linked = service
            .google_sign_in(
                subject.clone(),
                "Google display must not overwrite".into(),
                Some(original.id.clone()),
                "Synthetic Mac".into(),
                ip,
                false,
            )
            .await
            .unwrap();
        assert_eq!(linked.user.id, original.id);
        assert_eq!(linked.user.username, original.username);
        assert_eq!(linked.user.display_name, original.display_name);
        let signed = service
            .google_sign_in(
                subject.clone(),
                "Another transient display".into(),
                None,
                "Synthetic iPhone".into(),
                ip,
                false,
            )
            .await
            .unwrap();
        assert_eq!(signed.user.id, original.id);
        let user = service
            .identify(&signed.session.access_token)
            .await
            .unwrap();
        assert_eq!(user.user.id, original.id);
        let other = service
            .google_sign_in(
                format!("synthetic-other-{suffix}"),
                original.display_name.clone(),
                None,
                "Synthetic other".into(),
                ip,
                true,
            )
            .await
            .unwrap();
        assert_ne!(other.user.id, original.id);
        assert_eq!(other.user.role, "member");
        assert_eq!(other.user.scopes, vec!["browser:session"]);
        assert_eq!(
            service
                .google_sign_in(
                    subject.clone(),
                    "ignored".into(),
                    Some(other.user.id.clone()),
                    "Fixture".into(),
                    ip,
                    true
                )
                .await
                .err()
                .unwrap()
                .status(),
            409
        );
        assert_eq!(
            service
                .google_sign_in(
                    format!("disabled-registration-{suffix}"),
                    "ignored".into(),
                    None,
                    "Fixture".into(),
                    ip,
                    false
                )
                .await
                .err()
                .unwrap()
                .status(),
            403
        );
        let id = original.id.clone();
        let after = service
            .run(move |_, pg, _| {
                Ok(pg
                    .query_one("SELECT password_hash FROM auth.users WHERE id=$1", &[&id])
                    .unwrap()
                    .get::<_, String>(0))
            })
            .await
            .unwrap();
        assert_eq!(before, after);
        // Delete only the two synthetic users created in this disposable fixture.
        service
            .run(move |_, pg, _| {
                let ids = vec![original.id, other.user.id];
                pg.execute(
                    "DELETE FROM auth.google_identities WHERE user_id=ANY($1)",
                    &[&ids],
                )
                .unwrap();
                pg.execute("DELETE FROM auth.sessions WHERE user_id=ANY($1)", &[&ids])
                    .unwrap();
                pg.execute("DELETE FROM auth.users WHERE id=ANY($1)", &[&ids])
                    .unwrap();
                Ok(())
            })
            .await
            .unwrap();
    }
    #[test]
    fn native_wire_acronyms_match_swift_contract() {
        assert_eq!(
            serde_json::to_value(Started {
                authorization_url: "https://accounts.google.com/o/oauth2/v2/auth".into()
            })
            .unwrap()["authorizationURL"],
            "https://accounts.google.com/o/oauth2/v2/auth"
        );
        assert!(serde_json::from_value::<Config>(serde_json::json!({"version":1,"clientID":"synthetic.apps.googleusercontent.com","clientSecret":"synthetic-only"})).is_ok());
    }
}
