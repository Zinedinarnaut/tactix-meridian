//! Atlas browser accounts.
//! PostgreSQL is authoritative; Redis provides bounded quotas/session TTL state.
//! Passwords and raw session credentials are never logged or stored in either database.
use crate::{
    crypto::{digest, opaque_token},
    error::{Error, Result},
};
use argon2::{
    Algorithm, Argon2, Params, PasswordHash, PasswordHasher, PasswordVerifier, Version,
    password_hash::SaltString,
};
use axum::{
    Extension, Json, Router,
    body::Bytes,
    extract::{ConnectInfo, DefaultBodyLimit, State},
    http::{HeaderMap, Method, StatusCode},
    routing::{get, post},
};
use chrono::{DateTime, SecondsFormat, Utc};
use postgres::{Client, NoTls, Row};
use rand::rngs::OsRng;
use redis::Commands;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::{
    net::{IpAddr, SocketAddr},
    path::Path,
    sync::Arc,
    time::Duration,
};
use tokio::sync::Semaphore;
use uuid::Uuid;
use zeroize::Zeroizing;

const ACCESS_SECONDS: i64 = 600;
#[path = "session_policy.rs"]
mod session_policy;
use session_policy::SessionPolicy;
const MAX_AUTH_BODY: usize = 8192;
const COLUMNS: &str = "u.id AS user_id,u.username,u.display_name,u.role,u.scopes,s.id AS session_id,s.access_expires_at,s.refresh_expires_at";
const UNAVAILABLE: &str =
    "Account sign-in is temporarily unavailable. Your saved data has been preserved.";
const UNAUTHORIZED: &str = "The sign-in credentials or session could not be verified.";

pub(crate) fn unavailable() -> Error {
    Error::http(503, UNAVAILABLE)
}
pub(crate) fn unauthorized() -> Error {
    Error::http(401, UNAUTHORIZED)
}
pub(crate) fn now() -> i64 {
    Utc::now().timestamp()
}
pub(crate) fn date(at: i64) -> String {
    DateTime::<Utc>::from_timestamp(at, 0)
        .unwrap_or_default()
        .to_rfc3339_opts(SecondsFormat::Secs, true)
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct DataServicesConfig {
    version: u32,
    #[serde(rename = "postgresURL")]
    pub postgres_url: String,
    #[serde(rename = "redisURL")]
    pub redis_url: String,
    #[serde(default, rename = "testPostgresURL")]
    pub test_postgres_url: Option<String>,
    #[serde(default, rename = "testRedisURL")]
    pub test_redis_url: Option<String>,
}
impl DataServicesConfig {
    pub fn from_file(path: &Path) -> Result<Self> {
        let metadata = std::fs::symlink_metadata(path)?;
        if !path.is_absolute() || !metadata.file_type().is_file() || metadata.len() > 16_384 {
            return Err(Error::Invalid(
                "Private data-service configuration is invalid.",
            ));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if metadata.permissions().mode() & 0o077 != 0 {
                return Err(Error::Invalid(
                    "Private data-service configuration must be owner-only.",
                ));
            }
        }
        let config: Self = serde_json::from_slice(&std::fs::read(path)?)
            .map_err(|_| Error::Invalid("Private data-service configuration is invalid."))?;
        if config.version != 1
            || !local_url(&config.postgres_url, &["postgres", "postgresql"])
            || !local_url(&config.redis_url, &["redis"])
        {
            return Err(Error::Invalid(
                "Data services must use the configured authenticated loopback endpoints.",
            ));
        }
        Ok(config)
    }
}
fn local_url(value: &str, schemes: &[&str]) -> bool {
    url::Url::parse(value).ok().is_some_and(|u| {
        schemes.contains(&u.scheme())
            && matches!(
                u.host_str(),
                Some("127.0.0.1" | "localhost" | "[::1]" | "::1")
            )
            && !u.username().is_empty()
            && u.password().is_some_and(|p| !p.is_empty())
            && u.fragment().is_none()
    })
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct User {
    pub id: String,
    pub username: String,
    pub display_name: String,
    pub role: String,
    pub scopes: Vec<String>,
}
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionInfo {
    pub id: String,
    pub access_expires_at: String,
    pub refresh_expires_at: String,
}
#[derive(Clone, Serialize)]
pub struct Identity {
    pub user: User,
    pub session: SessionInfo,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionTokens {
    pub id: String,
    pub access_token: String,
    pub access_expires_at: String,
    pub refresh_token: String,
    pub refresh_expires_at: String,
}
#[derive(Serialize)]
pub struct SignIn {
    pub user: User,
    pub session: SessionTokens,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Login {
    username: String,
    password: String,
    #[serde(default)]
    device_name: Option<String>,
}
/// Native sign-ups cannot choose a role or scopes.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct OnlineRegistration {
    username: String,
    password: String,
    #[serde(default)]
    display_name: Option<String>,
    #[serde(default)]
    device_name: Option<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Refresh {
    refresh_token: String,
}

pub struct Service {
    policy: SessionPolicy,
    postgres_url: String,
    redis_url: String,
    namespace: String,
    dummy_hash: String,
    workers: Arc<Semaphore>,
    passwords: Arc<Semaphore>,
}
impl Service {
    /// Public runtime credentials need no schema/table ownership or DDL grants.
    /// An operator initializes auth_schema.sql separately using the private role.
    pub async fn open_existing(postgres_url: &str, redis_url: &str) -> Result<Arc<Self>> {
        Self::open_with_namespace(postgres_url, redis_url, "ctos:auth").await
    }

    pub(crate) async fn open_with_namespace(
        postgres_url: &str,
        redis_url: &str,
        namespace: &str,
    ) -> Result<Arc<Self>> {
        if !namespace.starts_with("ctos:auth")
            || namespace.len() > 120
            || !namespace
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b":_-".contains(&b))
        {
            return Err(Error::Invalid("Invalid account namespace."));
        }
        let postgres_url = postgres_url.to_owned();
        let redis_url = redis_url.to_owned();
        let namespace = namespace.to_owned();
        tokio::task::spawn_blocking(move || {
            let mut pg = postgres_connection(&postgres_url)?;
            #[cfg(test)]
            if namespace.starts_with("ctos:auth:test:") {
                pg.batch_execute(include_str!("auth_schema.sql")).map_err(|_| unavailable())?;
            }
            pg.query("SELECT u.id,u.password_hash,s.id,r.token_hash FROM auth.users u,auth.sessions s,auth.refresh_tokens r WHERE FALSE", &[]).map_err(|_| unavailable())?;
            let mut redis = redis_connection(&redis_url)?;
            let _: String = redis::cmd("PING")
                .query(&mut redis)
                .map_err(|_| unavailable())?;
            Ok(Arc::new(Self {
                postgres_url,
                redis_url,
                namespace,
                policy: SessionPolicy,
                dummy_hash: hash_password("unmatched-household-account")?,
                workers: Arc::new(Semaphore::new(4)),
                passwords: Arc::new(Semaphore::new(2)),
            }))
        })
        .await
        .map_err(|_| unavailable())?
    }
    pub(crate) async fn run<T: Send + 'static>(
        self: &Arc<Self>,
        work: impl FnOnce(&Self, &mut Client, &mut redis::Connection) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        let permit = self
            .workers
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| unavailable())?;
        let service = self.clone();
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let mut pg = postgres_connection(&service.postgres_url)?;
            let mut redis = redis_connection(&service.redis_url)?;
            work(&service, &mut pg, &mut redis)
        })
        .await
        .map_err(|_| unavailable())?
    }

    pub(crate) async fn password_permit(&self) -> Result<tokio::sync::OwnedSemaphorePermit> {
        self.passwords
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| unavailable())
    }

    pub(crate) fn cache_sign_in(
        &self,
        redis: &mut redis::Connection,
        sign_in: &SignIn,
    ) -> Result<()> {
        self.cache(
            redis,
            &sign_in.session.id,
            &digest(&sign_in.session.access_token),
            ACCESS_SECONDS,
        )
    }
    async fn login(self: &Arc<Self>, input: Login, ip: IpAddr) -> Result<SignIn> {
        let username = normalize_username(&input.username).map_err(|_| unauthorized())?;
        if input.password.is_empty() || input.password.len() > 1024 {
            return Err(unauthorized());
        }
        let password = Zeroizing::new(input.password);
        let device = input.device_name.unwrap_or_else(|| "TACTIX Meridian".into());
        if device.is_empty() || device.chars().count() > 64 || device.chars().any(char::is_control)
        {
            return Err(Error::Invalid("The device name is invalid."));
        }
        let hash_permit = self
            .passwords
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| unavailable())?;
        self.run(move |s, pg, redis| {
            let _hash_permit = hash_permit;
            s.rate(redis, "login-ip", &ip.to_string(), 30, 60)?;
            s.rate(redis, "login-account", &format!("{ip}:{username}"), 8, 300)?;
            let row = pg.query_opt("SELECT id AS user_id,username,display_name,role,scopes,password_hash,disabled FROM auth.users WHERE username=$1", &[&username]).map_err(|_| unavailable())?;
            let hash = row.as_ref().map(|r| r.get::<_, String>("password_hash")).unwrap_or_else(|| s.dummy_hash.clone());
            let matched = verify_password(&password, &hash);
            let Some(row) = row else { return Err(unauthorized()); };
            if !matched || row.get::<_, bool>("disabled") { return Err(unauthorized()); }
            let user = user(&row);
            let mut tx=pg.transaction().map_err(|_|unavailable())?;
            lock_atlas_user(&mut tx, &user.id)?;
            let still_current = tx.query_opt("SELECT id FROM auth.users WHERE id=$1 AND password_hash=$2 AND NOT disabled", &[&user.id, &hash])
                .map_err(|_| unavailable())?.is_some();
            if !still_current { return Err(unauthorized()); }
            let response=insert_session(s, &mut tx,user,&device)?;
            tx.commit().map_err(|_|unavailable())?;
            s.cache(redis,&response.session.id,&digest(&response.session.access_token),ACCESS_SECONDS)?;
            Ok(response)
        }).await
    }
    async fn register_online(
        self: &Arc<Self>,
        input: OnlineRegistration,
        ip: IpAddr,
    ) -> Result<SignIn> {
        let username = normalize_username(&input.username)?;
        if !(12..=1024).contains(&input.password.len()) {
            return Err(Error::Invalid("Use a password between 12 and 1,024 bytes."));
        }
        let password = Zeroizing::new(input.password);
        let display = input.display_name.unwrap_or_else(|| username.clone());
        let device = input.device_name.unwrap_or_else(|| "TACTIX Meridian".into());
        if display.trim().is_empty()
            || display.chars().count() > 80
            || display.chars().any(char::is_control)
            || device.is_empty()
            || device.chars().count() > 64
            || device.chars().any(char::is_control)
        {
            return Err(Error::Invalid("Invalid account details."));
        }
        let permit = self
            .passwords
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| unavailable())?;
        self.run(move |s, pg, redis| {
            let _permit = permit;
            s.rate(redis, "online-register-ip", &ip.to_string(), 5, 300)?;
            s.rate(redis, "online-register-name", &username, 8, 300)?;
            let hash = hash_password(&password)?;
            let account = User { id: Uuid::new_v4().to_string(), username, display_name: display.trim().into(),
                role: "member".into(), scopes: vec!["browser:session".into()] };
            let mut tx = pg.transaction().map_err(|_| unavailable())?;
            tx.execute("INSERT INTO auth.users(id,username,display_name,password_hash,role,scopes,created_at) VALUES($1,$2,$3,$4,$5,$6,$7)",
                &[&account.id,&account.username,&account.display_name,&hash,&account.role,&account.scopes,&now()])
                .map_err(|error| if error.code() == Some(&postgres::error::SqlState::UNIQUE_VIOLATION) {
                    Error::http(409, "That username is already in use. Choose another username or sign in.")
                } else { unavailable() })?;
            let response = insert_session(s, &mut tx, account, &device)?;
            tx.commit().map_err(|_| unavailable())?;
            s.cache(redis, &response.session.id, &digest(&response.session.access_token), ACCESS_SECONDS)?;
            Ok(response)
        }).await
    }
    #[cfg(test)]
    pub async fn identify(self: &Arc<Self>, token: &str) -> Result<Identity> {
        self.identify_at(token, None).await
    }
    pub async fn identify_online(self: &Arc<Self>, token: &str, ip: IpAddr) -> Result<Identity> {
        self.identify_at(token, Some(ip)).await
    }
    async fn identify_at(self: &Arc<Self>, token: &str, ip: Option<IpAddr>) -> Result<Identity> {
        if !valid_token(token, "ctos_a_") {
            return Err(unauthorized());
        }
        let token_hash = digest(token);
        self.run(move |s, pg, redis| {
            if let Some(ip) = ip { s.rate(redis,"online-me",&ip.to_string(),180,60)?; }
            let row = pg.query_opt(&format!("SELECT {COLUMNS} FROM auth.sessions s JOIN auth.users u ON u.id=s.user_id WHERE s.access_hash=$1 AND s.revoked_at IS NULL AND s.access_expires_at>$2 AND s.refresh_expires_at>$2 AND NOT u.disabled"), &[&token_hash,&now()]).map_err(|_| unavailable())?.ok_or_else(unauthorized)?;
            let identity = identity(&row);
            let revoked: bool = redis.exists(s.key("revoked", &identity.session.id)).map_err(|_| unavailable())?;
            if revoked { return Err(unauthorized()); }
            // Never authorize from a Redis cache alone. PostgreSQL was checked above.
            let _: Option<String> = redis.get(s.key("session", &identity.session.id)).map_err(|_| unavailable())?;
            s.cache(redis, &identity.session.id, &token_hash, row.get::<_, i64>("access_expires_at")-now())?;
            Ok(identity)
        }).await
    }
    async fn refresh(self: &Arc<Self>, token: String, ip: IpAddr) -> Result<SignIn> {
        if !valid_token(&token, "ctos_r_") {
            return Err(unauthorized());
        }
        let token_hash = digest(&token);
        self.run(move |s, pg, redis| {
            s.rate(redis,"refresh",&ip.to_string(),60,60)?;
            let mut tx = pg.transaction().map_err(|_| unavailable())?;
            let row = tx.query_opt(&format!("SELECT {COLUMNS},s.created_at,r.used_at,r.expires_at FROM auth.refresh_tokens r JOIN auth.sessions s ON s.id=r.session_id JOIN auth.users u ON u.id=s.user_id WHERE r.token_hash=$1 FOR UPDATE OF s,r"), &[&token_hash]).map_err(|_| unavailable())?.ok_or_else(unauthorized)?;
            let sid: String = row.get("session_id"); let expiry: i64 = row.get("refresh_expires_at"); let at=now();
            let revoked: bool = redis.exists(s.key("revoked",&sid)).map_err(|_| unavailable())?;
            let status = tx.query_one("SELECT s.revoked_at,u.disabled FROM auth.sessions s JOIN auth.users u ON u.id=s.user_id WHERE s.id=$1", &[&sid]).map_err(|_| unavailable())?;
            if revoked || status.get::<_,Option<i64>>("revoked_at").is_some() || status.get::<_,bool>("disabled") || expiry<=at || row.get::<_,i64>("expires_at")<=at { return Err(unauthorized()); }
            if row.get::<_,Option<i64>>("used_at").is_some() {
                tx.execute("UPDATE auth.sessions SET revoked_at=$2 WHERE id=$1", &[&sid,&at]).map_err(|_| unavailable())?;
                tx.commit().map_err(|_| unavailable())?;
                s.revoke_cache(redis,&sid,expiry-at)?;
                return Err(unauthorized());
            }
            let access=access_token(); let refresh=refresh_token(); let access_hash=digest(&access); let refresh_hash=digest(&refresh);
            let expiry = s.policy.rotate(row.get("created_at"), at, expiry).ok_or_else(unauthorized)?;
            let access_expiry=(at+ACCESS_SECONDS).min(expiry);
            // Bound a cache failure to the uncommitted transaction so the old token remains usable.
            s.cache(redis,&sid,&access_hash,access_expiry-at)?;
            tx.execute("UPDATE auth.refresh_tokens SET used_at=$2 WHERE token_hash=$1", &[&token_hash,&at]).map_err(|_| unavailable())?;
            tx.execute("UPDATE auth.sessions SET access_hash=$2,access_expires_at=$3,refresh_expires_at=$4 WHERE id=$1", &[&sid,&access_hash,&access_expiry,&expiry]).map_err(|_| unavailable())?;
            tx.execute("INSERT INTO auth.refresh_tokens(token_hash,session_id,created_at,expires_at) VALUES($1,$2,$3,$4)", &[&refresh_hash,&sid,&at,&expiry]).map_err(|_| unavailable())?;
            let user=user(&row); tx.commit().map_err(|_| unavailable())?;
            Ok(sign_in(user,sid,access,refresh,access_expiry,expiry))
        }).await
    }
    async fn logout(self: &Arc<Self>, token: String, ip: IpAddr) -> Result<()> {
        if !valid_token(&token, "ctos_r_") {
            return Ok(());
        }
        let hash = digest(&token);
        self.run(move |s,pg,redis| {
            s.rate(redis,"logout",&ip.to_string(),120,60)?;
            let row=pg.query_opt("SELECT s.id,s.refresh_expires_at FROM auth.refresh_tokens r JOIN auth.sessions s ON s.id=r.session_id WHERE r.token_hash=$1", &[&hash]).map_err(|_|unavailable())?;
            if let Some(row)=row {
                let sid:String=row.get("id"); let expiry:i64=row.get("refresh_expires_at");
                pg.execute("UPDATE auth.sessions SET revoked_at=COALESCE(revoked_at,$2) WHERE id=$1", &[&sid,&now()]).map_err(|_|unavailable())?;
                s.revoke_cache(redis,&sid,expiry-now())?;
            }
            Ok(())
        }).await
    }
    #[cfg(test)]
    pub(crate) async fn create_fixture_account(self: &Arc<Self>, username: String) -> Result<User> {
        let input = OnlineRegistration {
            username,
            display_name: Some("Existing Atlas fixture".into()),
            device_name: None,
            password: opaque_token(),
        };
        Ok(self
            .register_online(input, "203.0.113.41".parse().unwrap())
            .await?
            .user)
    }
    /// Verified OIDC subjects are distinct identities. Email is deliberately not
    /// used for lookup/linking; only an authenticated principal can request a link.
    pub(crate) async fn google_sign_in(
        self: &Arc<Self>,
        subject: String,
        display: String,
        linked_user: Option<String>,
        device: String,
        ip: IpAddr,
        allow_creation: bool,
    ) -> Result<SignIn> {
        let permit = self
            .passwords
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| unavailable())?;
        self.run(move |s, pg, redis| {
            let _permit=permit;
            s.rate(redis,"google-exchange",&ip.to_string(),30,60)?;
            let mut tx=pg.transaction().map_err(|_|unavailable())?;
            // Serialize competing links/registrations for this subject only.
            tx.query_one("SELECT pg_advisory_xact_lock(hashtextextended($1,1668575092))",&[&subject]).map_err(|_|unavailable())?;
            let existing=tx.query_opt("SELECT user_id FROM auth.google_identities WHERE issuer='https://accounts.google.com' AND subject=$1",&[&subject]).map_err(|_|unavailable())?;
            let user_id=if let Some(row)=existing {
                let id:String=row.get(0);
                if linked_user.as_ref().is_some_and(|expected|expected!=&id) {return Err(Error::http(409,"This Google account is already linked to another Meridian account."));}
                id
            } else {
                let id=if let Some(id)=linked_user {id} else {
                    if !allow_creation {return Err(Error::http(403,"Account creation is currently disabled. Sign in to your existing Meridian account to link Google."));}
                    s.rate(redis,"google-register-ip",&ip.to_string(),5,300)?;
                    let id=Uuid::new_v4().to_string();
                    let username=format!("google_{}",&Uuid::new_v4().simple().to_string()[..24]);
                    // Existing schema requires a password hash. The random password
                    // is never disclosed or retained, and existing users are untouched.
                    let random=Zeroizing::new(opaque_token()); let hash=hash_password(&random)?;
                    let scopes=vec!["browser:session".to_owned()];
                    tx.execute("INSERT INTO auth.users(id,username,display_name,password_hash,role,scopes,created_at) VALUES($1,$2,$3,$4,'member',$5,$6)",&[&id,&username,&display,&hash,&scopes,&now()]).map_err(|_|unavailable())?;
                    id
                };
                // Disabled users and users without a browser session cannot link.
                let eligible=tx.query_opt("SELECT disabled,scopes FROM auth.users WHERE id=$1 FOR UPDATE",&[&id]).map_err(|_|unavailable())?.ok_or_else(unauthorized)?;
                if eligible.get::<_,bool>("disabled") || !eligible.get::<_,Vec<String>>("scopes").iter().any(|s|s=="browser:session") {return Err(unauthorized());}
                tx.execute("INSERT INTO auth.google_identities(issuer,subject,user_id,created_at) VALUES('https://accounts.google.com',$1,$2,$3)",&[&subject,&id,&now()]).map_err(|_|unavailable())?;
                id
            };
            let row=tx.query_opt("SELECT id AS user_id,username,display_name,role,scopes,disabled FROM auth.users WHERE id=$1 FOR UPDATE",&[&user_id]).map_err(|_|unavailable())?.ok_or_else(unauthorized)?;
            if row.get::<_,bool>("disabled") || !row.get::<_,Vec<String>>("scopes").iter().any(|s|s=="browser:session") {return Err(unauthorized());}
            let response=insert_session(s, &mut tx,user(&row),&device)?;
            tx.commit().map_err(|_|unavailable())?;
            s.cache(redis,&response.session.id,&digest(&response.session.access_token),ACCESS_SECONDS)?;
            Ok(response)
        }).await
    }
    fn key(&self, kind: &str, id: &str) -> String {
        format!("{}:{kind}:{id}", self.namespace)
    }
    fn cache(
        &self,
        redis: &mut redis::Connection,
        sid: &str,
        hash: &str,
        seconds: i64,
    ) -> Result<()> {
        redis
            .set_ex::<_, _, ()>(self.key("session", sid), hash, seconds.max(1) as u64)
            .map_err(|_| unavailable())
    }
    fn revoke_cache(&self, redis: &mut redis::Connection, sid: &str, seconds: i64) -> Result<()> {
        redis
            .set_ex::<_, _, ()>(self.key("revoked", sid), "1", seconds.max(1) as u64)
            .map_err(|_| unavailable())?;
        redis
            .del::<_, ()>(self.key("session", sid))
            .map_err(|_| unavailable())
    }
    pub(crate) fn rate(
        &self,
        redis: &mut redis::Connection,
        kind: &str,
        subject: &str,
        maximum: i64,
        seconds: i64,
    ) -> Result<()> {
        // Use EVAL directly: Script::invoke implicitly needs SCRIPT LOAD,
        // which the deliberately restricted Redis role does not permit.
        let count: i64 = redis::cmd("EVAL")
            .arg("local n=redis.call('INCR',KEYS[1]); if n==1 then redis.call('EXPIRE',KEYS[1],ARGV[1]); end; return n")
            .arg(1)
            .arg(self.key(kind, &digest(subject)))
            .arg(seconds)
            .query(redis)
            .map_err(|_| unavailable())?;
        if count > maximum {
            return Err(Error::http(
                429,
                "Too many sign-in attempts. Wait a moment and try again.",
            ));
        }
        Ok(())
    }
}
pub(crate) fn insert_session(
    service: &Service,
    tx: &mut postgres::Transaction<'_>,
    user: User,
    device: &str,
) -> Result<SignIn> {
    let at = now();
    let sid = Uuid::new_v4().to_string();
    let access = access_token();
    let refresh = refresh_token();
    let access_hash = digest(&access);
    let refresh_hash = digest(&refresh);
    let access_expiry = at + ACCESS_SECONDS;
    let refresh_expiry = service.policy.expires(at, at);
    tx.execute("INSERT INTO auth.sessions(id,user_id,device_name,access_hash,access_expires_at,refresh_expires_at,created_at) VALUES($1,$2,$3,$4,$5,$6,$7)",&[&sid,&user.id,&device,&access_hash,&access_expiry,&refresh_expiry,&at]).map_err(|_|unavailable())?;
    tx.execute("INSERT INTO auth.refresh_tokens(token_hash,session_id,created_at,expires_at) VALUES($1,$2,$3,$4)",&[&refresh_hash,&sid,&at,&refresh_expiry]).map_err(|_|unavailable())?;
    Ok(sign_in(
        user,
        sid,
        access,
        refresh,
        access_expiry,
        refresh_expiry,
    ))
}
fn postgres_connection(url: &str) -> Result<Client> {
    let mut config: postgres::Config = url.parse().map_err(|_| unavailable())?;
    config.connect_timeout(Duration::from_secs(3));
    config.options("-c statement_timeout=5000 -c lock_timeout=3000");
    config.connect(NoTls).map_err(|_| unavailable())
}
fn redis_connection(url: &str) -> Result<redis::Connection> {
    let client = redis::Client::open(url).map_err(|_| unavailable())?;
    let connection = client
        .get_connection_with_timeout(Duration::from_secs(2))
        .map_err(|_| unavailable())?;
    connection
        .set_read_timeout(Some(Duration::from_secs(2)))
        .map_err(|_| unavailable())?;
    connection
        .set_write_timeout(Some(Duration::from_secs(2)))
        .map_err(|_| unavailable())?;
    Ok(connection)
}
// Serialize password resets with key and session writes, without granting the
// public role any UPDATE capability on auth.users.
pub(crate) fn lock_atlas_user(transaction: &mut postgres::Transaction<'_>, id: &str) -> Result<()> {
    transaction
        .query_one(
            "SELECT pg_advisory_xact_lock(hashtextextended('atlas:authentication:' || $1, 0))",
            &[&id],
        )
        .map_err(|_| unavailable())?;
    Ok(())
}

fn hasher() -> Argon2<'static> {
    Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(65_536, 3, 1, Some(32)).expect("fixed Argon2id parameters"),
    )
}
fn hash_password(password: &str) -> Result<String> {
    hasher()
        .hash_password(password.as_bytes(), &SaltString::generate(&mut OsRng))
        .map(|h| h.to_string())
        .map_err(|_| unavailable())
}
pub(crate) fn verify_password(password: &str, hash: &str) -> bool {
    let Ok(parsed) = PasswordHash::new(hash) else {
        return false;
    };
    if parsed.algorithm.as_str() != "argon2id"
        || parsed.version != Some(19)
        || parsed.params.get_decimal("m").is_none_or(|v| v > 262_144)
        || parsed.params.get_decimal("t").is_none_or(|v| v > 6)
        || parsed.params.get_decimal("p").is_none_or(|v| v > 4)
    {
        return false;
    }
    hasher()
        .verify_password(password.as_bytes(), &parsed)
        .is_ok()
}
pub(crate) fn normalize_username(value: &str) -> Result<String> {
    let name = value.trim().to_ascii_lowercase();
    if !(3..=32).contains(&name.len())
        || !name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(&b))
        || !name.as_bytes()[0].is_ascii_alphanumeric()
    {
        return Err(Error::Invalid(
            "Use a username of 3–32 letters, numbers, dots, hyphens or underscores.",
        ));
    }
    Ok(name)
}
fn access_token() -> String {
    format!("ctos_a_{}", opaque_token())
}
fn refresh_token() -> String {
    format!("ctos_r_{}", opaque_token())
}
fn valid_token(token: &str, prefix: &str) -> bool {
    token.strip_prefix(prefix).is_some_and(|t| {
        t.len() == 43
            && t.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b))
    })
}
pub(crate) fn user(row: &Row) -> User {
    User {
        id: row.get("user_id"),
        username: row.get("username"),
        display_name: row.get("display_name"),
        role: row.get("role"),
        scopes: row.get("scopes"),
    }
}
fn identity(row: &Row) -> Identity {
    Identity {
        user: user(row),
        session: SessionInfo {
            id: row.get("session_id"),
            access_expires_at: date(row.get("access_expires_at")),
            refresh_expires_at: date(row.get("refresh_expires_at")),
        },
    }
}
fn sign_in(
    user: User,
    id: String,
    access_token: String,
    refresh_token: String,
    access: i64,
    refresh: i64,
) -> SignIn {
    SignIn {
        user,
        session: SessionTokens {
            id,
            access_token,
            refresh_token,
            access_expires_at: date(access),
            refresh_expires_at: date(refresh),
        },
    }
}

pub fn public_auth_route(method: &Method, path: &str) -> bool {
    method == Method::POST
        && matches!(
            path,
            "/v1/browser/auth/login"
                | "/v1/browser/auth/register"
                | "/v1/browser/auth/refresh"
                | "/v1/browser/auth/logout"
        )
}
pub fn permits(identity: &Identity, method: &Method, path: &str) -> bool {
    method == Method::GET
        && path == "/v1/browser/auth/me"
        && identity.user.scopes.iter().any(|s| s == "browser:session")
}

pub(crate) fn online_router(service: Arc<Service>, allow_registration: bool) -> Router {
    let registration = if allow_registration {
        post(register_online)
    } else {
        post(registration_disabled)
    };
    Router::new()
        .route("/v1/browser/auth/login", post(login))
        .route("/v1/browser/auth/register", registration)
        .route("/v1/browser/auth/me", get(me))
        .route("/v1/browser/auth/refresh", post(refresh))
        .route("/v1/browser/auth/logout", post(logout))
        .layer(DefaultBodyLimit::max(MAX_AUTH_BODY))
        .with_state(service)
}
async fn registration_disabled() -> Error {
    Error::http(403, "Account creation is currently disabled.")
}
async fn register_online(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<SignIn>> {
    Ok(Json(
        service
            .register_online(parse(&headers, &body)?, peer.ip())
            .await?,
    ))
}
fn parse<T: DeserializeOwned>(headers: &HeaderMap, body: &Bytes) -> Result<T> {
    if body.len() > MAX_AUTH_BODY {
        return Err(Error::http(413, "This sign-in request is too large."));
    }
    if !headers
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| {
            v.split(';')
                .next()
                .is_some_and(|t| t.trim().eq_ignore_ascii_case("application/json"))
        })
    {
        return Err(Error::http(415, "Use JSON for account sign-in."));
    }
    serde_json::from_slice(body)
        .map_err(|_| Error::Invalid("The sign-in request contains invalid fields."))
}
async fn login(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<SignIn>> {
    Ok(Json(
        service.login(parse(&headers, &body)?, peer.ip()).await?,
    ))
}
async fn me(identity: Option<Extension<Identity>>) -> Result<Json<Identity>> {
    identity
        .map(|Extension(i)| Json(i))
        .ok_or_else(unauthorized)
}
async fn refresh(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<SignIn>> {
    let input: Refresh = parse(&headers, &body)?;
    Ok(Json(service.refresh(input.refresh_token, peer.ip()).await?))
}
async fn logout(
    State(service): State<Arc<Service>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<StatusCode> {
    let input: Refresh = parse(&headers, &body)?;
    service.logout(input.refresh_token, peer.ip()).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn online_registration_has_no_invitation_or_privilege_fields() {
        let valid = serde_json::json!({"username":"fixture","password":"synthetic-password-123","displayName":"Fixture","deviceName":"Fixture device"});
        assert!(serde_json::from_value::<OnlineRegistration>(valid.clone()).is_ok());
        for (name, value) in [
            ("inviteToken", serde_json::json!("ctos_i_synthetic")),
            ("role", serde_json::json!("admin")),
            ("scopes", serde_json::json!(["router:read"])),
        ] {
            let mut body = valid.clone();
            body[name] = value;
            assert!(serde_json::from_value::<OnlineRegistration>(body).is_err());
        }
    }
    #[test]
    fn password_hashes_are_salted_argon2id_and_never_plaintext() {
        let first = hash_password("fixture-password-123").unwrap();
        let second = hash_password("fixture-password-123").unwrap();
        assert!(first.starts_with("$argon2id$v=19$m=65536,t=3,p=1$"));
        assert_ne!(first, second);
        assert!(!first.contains("fixture-password"));
        assert!(verify_password("fixture-password-123", &first));
        assert!(!verify_password("wrong", &first));
        assert!(!verify_password(
            "x",
            "$argon2id$v=19$m=999999999,t=3,p=1$bad$bad"
        ));
    }
    #[test]
    fn tokens_and_scope_boundaries_are_restricted() {
        let token = access_token();
        assert!(valid_token(&token, "ctos_a_"));
        assert!(!valid_token(&token, "ctos_r_"));
        let id = Identity {
            user: User {
                id: "fixture".into(),
                username: "fixture".into(),
                display_name: "Fixture".into(),
                role: "admin".into(),
                scopes: vec!["browser:session".into()],
            },
            session: SessionInfo {
                id: "fixture".into(),
                access_expires_at: date(0),
                refresh_expires_at: date(1),
            },
        };
        assert!(permits(&id, &Method::GET, "/v1/browser/auth/me"));
        assert!(!permits(&id, &Method::GET, "/v1/mm2/vault"));
        assert!(!permits(&id, &Method::POST, "/v1/router/request"));
        assert!(!permits(&id, &Method::DELETE, "/v1/roblox/accounts/1"));
    }
    #[test]
    fn local_config_and_user_validation_are_bounded() {
        assert_eq!(normalize_username("  Person.One ").unwrap(), "person.one");
        assert!(normalize_username("a").is_err());
        assert!(normalize_username("x@example.com").is_err());
        assert!(local_url(
            "postgresql://user:synthetic@127.0.0.1:5432/test",
            &["postgresql"]
        ));
        assert!(!local_url(
            "postgresql://user:synthetic@example.com/test",
            &["postgresql"]
        ));
    }
    #[test]
    fn private_runtime_accepts_installer_url_acronyms_and_rejects_public_permissions() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("runtime.json");
        std::fs::write(&path, br#"{"version":1,"postgresURL":"postgresql://fixture:synthetic@127.0.0.1:5432/ctos_test_fixture","redisURL":"redis://fixture:synthetic@127.0.0.1:6379/15","testPostgresURL":null,"testRedisURL":null}"#).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        }
        let config = DataServicesConfig::from_file(&path).expect("installer JSON contract");
        assert_eq!(
            url::Url::parse(&config.postgres_url).unwrap().path(),
            "/ctos_test_fixture"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
            assert!(DataServicesConfig::from_file(&path).is_err());
        }
    }
}
