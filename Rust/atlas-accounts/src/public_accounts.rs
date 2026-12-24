//! Isolated native-client identity listener. It cannot construct or reach Home,
//! router, MM2, Roblox, Watch, device-pairing, or owner-token services.
//! TLS terminates at an explicitly configured external proxy/tunnel; this process
//! binds loopback only. Deploying that proxy is a separate operator action.
use crate::{
    auth, avatar_decorations, browser_sync, browser_updates,
    error::{Error, Result},
    google_oidc, passkeys, profile_media,
};
use axum::{
    Json, Router,
    extract::{ConnectInfo, Request, State},
    http::{HeaderValue, Method},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::get,
};
use serde::Deserialize;
use serde_json::json;
use std::{
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::Arc,
};
use tokio::sync::Semaphore;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Config {
    version: u32,
    enabled: bool,
    listen_address: SocketAddr,
    public_origin: String,
    data_services_config: PathBuf,
    #[serde(default)]
    allow_registration: bool,
    #[serde(default)]
    sync_key_file: Option<PathBuf>,
    #[serde(default, rename = "googleOAuthConfigFile")]
    google_oauth_config_file: Option<PathBuf>,
    #[serde(default)]
    decoration_assets_directory: Option<PathBuf>,
    #[serde(default)]
    updates_directory: Option<PathBuf>,
    #[serde(default)]
    passkeys_enabled: bool,
}
impl Config {
    pub fn from_json(bytes: &[u8]) -> Result<Self> {
        if bytes.len() > 16_384 {
            return Err(Error::Invalid("Invalid accounts service configuration."));
        }
        let config: Self = serde_json::from_slice(bytes)
            .map_err(|_| Error::Invalid("Invalid accounts service configuration."))?;
        let origin = url::Url::parse(&config.public_origin)
            .map_err(|_| Error::Invalid("Accounts require an explicit public HTTPS origin."))?;
        if config.version != 1
            || !config.enabled
            || !config.listen_address.ip().is_loopback()
            || config.listen_address.port() == 0
            || !config.data_services_config.is_absolute()
            || config
                .sync_key_file
                .as_ref()
                .is_some_and(|path| !path.is_absolute())
            || config
                .google_oauth_config_file
                .as_ref()
                .is_some_and(|path| !path.is_absolute())
            || config
                .decoration_assets_directory
                .as_ref()
                .is_some_and(|path| !path.is_absolute())
            || config
                .updates_directory
                .as_ref()
                .is_some_and(|path| !path.is_absolute())
            || origin.scheme() != "https"
            || origin.path() != "/"
            || !origin.username().is_empty()
            || origin.password().is_some()
            || origin.query().is_some()
            || origin.fragment().is_some()
            || origin
                .host_str()
                .is_none_or(|host| crate::config::is_local_host(host) || !host.contains('.'))
        {
            return Err(Error::Invalid(
                "Accounts require explicit enablement, a loopback listener, private data-service configuration and a public HTTPS origin.",
            ));
        }
        Ok(config)
    }
    pub fn from_file(path: &Path) -> Result<Self> {
        let metadata = std::fs::symlink_metadata(path)
            .map_err(|_| Error::Invalid("Accounts configuration could not be read."))?;
        if !path.is_absolute() || !metadata.file_type().is_file() || metadata.len() > 16_384 {
            return Err(Error::Invalid("Invalid private accounts configuration."));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if metadata.permissions().mode() & 0o077 != 0 {
                return Err(Error::Invalid("Accounts configuration must be owner-only."));
            }
        }
        Self::from_json(
            &std::fs::read(path)
                .map_err(|_| Error::Invalid("Accounts configuration could not be read."))?,
        )
    }
    fn host(&self) -> String {
        let origin = url::Url::parse(&self.public_origin).expect("validated origin");
        match origin.port() {
            Some(port) => format!("{}:{port}", origin.host_str().unwrap()),
            None => origin.host_str().unwrap().into(),
        }
    }
}
struct AccountState {
    auth: Option<Arc<auth::Service>>,
    expected_host: String,
    slots: Arc<Semaphore>,
    sync_enabled: bool,
    decorations_enabled: bool,
    updates_enabled: bool,
    passkey_origin: Option<String>,
}

#[derive(Default)]
pub(crate) struct Services {
    pub(crate) auth: Option<Arc<auth::Service>>,
    pub(crate) sync: Option<Arc<browser_sync::Service>>,
    pub(crate) google: Option<Arc<google_oidc::Service>>,
    pub(crate) decorations: Option<Arc<avatar_decorations::Service>>,
    pub(crate) updates: Option<Arc<browser_updates::Service>>,
    pub(crate) passkeys: Option<Arc<passkeys::Service>>,
}

/// A missing auth service is used only by no-database policy fixtures and fails
/// closed. The actual accounts command opens PostgreSQL/Redis before binding.
pub(crate) fn application(
    services: Services,
    expected_host: String,
    allow_registration: bool,
) -> Router {
    let Services {
        auth,
        sync,
        google,
        decorations,
        updates,
        passkeys,
    } = services;
    let updates_enabled = updates.is_some();
    let passkey_origin = passkeys.as_ref().map(|service| service.origin().to_owned());
    let mut routes = Router::new()
        .merge(google_oidc::router(google))
        .merge(passkeys::router(passkeys))
        .route(
            "/health",
            get(|| async { Json(json!({"service":"ctos-accounts","status":"ok"})) }),
        );
    if let Some(service) = updates {
        routes = routes.merge(browser_updates::router(service));
    }
    if let Some(service) = &auth {
        routes = routes.merge(auth::online_router(service.clone(), allow_registration));
    }
    let sync_enabled = sync.is_some();
    let decorations_enabled = sync_enabled && decorations.is_some();
    if let Some(service) = sync {
        if let Some(catalog) = decorations {
            routes = routes.merge(avatar_decorations::router(catalog, service.clone()));
        }
        routes = routes
            .merge(profile_media::router(service.clone()))
            .merge(browser_sync::router(service));
    }
    let state = Arc::new(AccountState {
        auth,
        expected_host,
        slots: Arc::new(Semaphore::new(32)),
        sync_enabled,
        decorations_enabled,
        updates_enabled,
        passkey_origin,
    });
    routes
        .fallback(|| async { Error::http(404, "This account route does not exist.") })
        .layer(middleware::from_fn_with_state(state, guard))
}
fn allowed(method: &Method, path: &str) -> bool {
    (*method == Method::GET && matches!(path, "/health" | "/v1/browser/auth/me"))
        || auth::public_auth_route(method, path)
        || google_oidc::allowed(method, path)
}
async fn guard(
    State(state): State<Arc<AccountState>>,
    mut request: Request,
    next: Next,
) -> Response {
    let update_route =
        state.updates_enabled && browser_updates::allowed(request.method(), request.uri().path());
    let passkey_status =
        request.method() == Method::GET && request.uri().path() == passkeys::STATUS;
    let passkey_route =
        state.passkey_origin.is_some() && passkeys::allowed(request.method(), request.uri().path());
    let passkey_browser_request =
        passkey_route && passkeys::is_browser_request(request.method(), request.uri().path());
    let passkey_page = passkey_route
        && request.method() == Method::GET
        && request.uri().path() == passkeys::VERIFY;
    let permit = state.slots.clone().try_acquire_owned();
    let result: Result<()> = if permit.is_err() {
        Err(Error::http(
            429,
            "The account service is busy. Try again shortly.",
        ))
    } else {
        async {
            let sync_route = request.uri().path() == "/v1/browser/sync"
                && *request.method() == Method::POST
                && state.sync_enabled;
            let media_route = profile_media::allowed(request.method(), request.uri().path())
                && state.sync_enabled;
            let decoration_route =
                avatar_decorations::allowed(request.method(), request.uri().path())
                    && state.decorations_enabled;
            if !(allowed(request.method(), request.uri().path())
                || sync_route
                || media_route
                || decoration_route
                || update_route
                || passkey_route
                || passkey_status)
                || (request.uri().query().is_some()
                    && !update_route
                    && request.uri().path() != "/v1/browser/auth/google/callback")
            {
                return Err(Error::http(404, "This account route does not exist."));
            }
            let mut origins = request.headers().get_all("origin").iter();
            let origin = origins.next();
            if passkey_browser_request {
                if origin.and_then(|value| value.to_str().ok()) != state.passkey_origin.as_deref()
                    || origins.next().is_some()
                    || request.headers().contains_key("authorization")
                {
                    return Err(Error::http(
                        403,
                        "Open this verification request at the Meridian account address.",
                    ));
                }
            } else if origin.is_some() {
                return Err(Error::http(
                    403,
                    "Browser origins are not enabled for this native account service.",
                ));
            }
            if request.uri().path() == "/health" {
                return Ok(());
            }
            let mut hosts = request.headers().get_all("host").iter();
            if !hosts
                .next()
                .and_then(|v| v.to_str().ok())
                .is_some_and(|host| host.eq_ignore_ascii_case(&state.expected_host))
                || hosts.next().is_some()
                || request.uri().authority().is_some_and(|authority| {
                    !authority
                        .as_str()
                        .eq_ignore_ascii_case(&state.expected_host)
                })
            {
                return Err(Error::http(400, "The account service host is invalid."));
            }
            if update_route || passkey_route || passkey_status {
                return Ok(());
            }
            let service = state
                .auth
                .as_ref()
                .ok_or_else(|| Error::http(503, "Account sign-in is currently unavailable."))?;
            if request.uri().path() == "/v1/browser/auth/me"
                || sync_route
                || media_route
                || decoration_route
            {
                let token = request
                    .headers()
                    .get("authorization")
                    .and_then(|v| v.to_str().ok())
                    .and_then(|v| v.strip_prefix("Bearer "))
                    .ok_or_else(|| Error::http(401, "Sign in to your Meridian account."))?;
                let peer = request
                    .extensions()
                    .get::<ConnectInfo<SocketAddr>>()
                    .ok_or_else(|| Error::http(503, "Account sign-in is currently unavailable."))?;
                let identity = service.identify_online(token, peer.0.ip()).await?;
                if !(if sync_route || media_route || decoration_route {
                    identity
                        .user
                        .scopes
                        .iter()
                        .any(|scope| scope == "browser:session")
                } else {
                    auth::permits(&identity, request.method(), request.uri().path())
                }) {
                    return Err(Error::http(
                        403,
                        "This account cannot access a browser profile.",
                    ));
                }
                request.extensions_mut().insert(identity);
            }
            Ok(())
        }
        .await
    };
    let mut response = match result {
        Err(error) => error.into_response(),
        Ok(()) => next.run(request).await,
    };
    if !update_route || !response.status().is_success() {
        response
            .headers_mut()
            .insert("cache-control", HeaderValue::from_static("no-store"));
        response
            .headers_mut()
            .insert("pragma", HeaderValue::from_static("no-cache"));
    }
    response.headers_mut().insert(
        "x-content-type-options",
        HeaderValue::from_static("nosniff"),
    );
    response.headers_mut().insert(
        "strict-transport-security",
        HeaderValue::from_static("max-age=31536000"),
    );
    response
        .headers_mut()
        .insert("referrer-policy", HeaderValue::from_static("no-referrer"));
    let csp = if passkey_page {
        "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    } else {
        "default-src 'none'; frame-ancestors 'none'"
    };
    response
        .headers_mut()
        .insert("content-security-policy", HeaderValue::from_static(csp));
    if passkey_page {
        response.headers_mut().insert(
            "permissions-policy",
            HeaderValue::from_static(
                "publickey-credentials-create=(self), publickey-credentials-get=(self)",
            ),
        );
    }
    response
}
pub async fn serve(config: Config) -> Result<()> {
    let data = auth::DataServicesConfig::from_file(&config.data_services_config)?;
    let auth = auth::Service::open_existing(&data.postgres_url, &data.redis_url).await?;
    let sync = if let Some(path) = &config.sync_key_file {
        Some(browser_sync::Service::open_existing(auth.clone(), path).await?)
    } else {
        None
    };
    let google = if let Some(path) = &config.google_oauth_config_file {
        Some(
            google_oidc::Service::open(
                auth.clone(),
                google_oidc::Config::from_file(path)?,
                &config.public_origin,
                config.allow_registration,
            )
            .await?,
        )
    } else {
        None
    };
    let decorations = config
        .decoration_assets_directory
        .as_ref()
        .map(|path| avatar_decorations::Service::open(path))
        .transpose()?;
    let updates = config
        .updates_directory
        .as_ref()
        .map(|path| browser_updates::Service::open(path))
        .transpose()?;
    let passkeys = if config.passkeys_enabled {
        passkeys::Service::open(auth.clone(), &config.public_origin).await?
    } else {
        None
    };
    let app = application(
        Services {
            auth: Some(auth),
            sync,
            google,
            decorations,
            updates,
            passkeys,
        },
        config.host(),
        config.allow_registration,
    );
    let listener = tokio::net::TcpListener::bind(config.listen_address).await?;
    println!("Meridian accounts listener ready on loopback.");
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async {
        let _ = tokio::signal::ctrl_c().await;
    })
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{
        body::{Body, to_bytes},
        http::Request,
    };
    use tower::ServiceExt;
    fn config() -> serde_json::Value {
        json!({"version":1,"enabled":true,"listenAddress":"127.0.0.1:8791","publicOrigin":"https://accounts.example.test","dataServicesConfig":"/private/ctos-data-services.json","allowRegistration":true})
    }
    #[test]
    fn optional_google_config_uses_operator_oauth_acronym() {
        let mut value = config();
        value["googleOAuthConfigFile"] = json!("/private/google-oauth.json");
        let parsed = Config::from_json(&serde_json::to_vec(&value).unwrap())
            .expect("documented OAuth configuration");
        assert_eq!(
            parsed.google_oauth_config_file.as_deref(),
            Some(Path::new("/private/google-oauth.json"))
        );
        value["googleOAuthConfigFile"] = json!("relative.json");
        assert!(Config::from_json(&serde_json::to_vec(&value).unwrap()).is_err());
    }
    #[test]
    fn public_service_requires_explicit_separate_loopback_mode() {
        assert!(Config::from_json(&serde_json::to_vec(&config()).unwrap()).is_ok());
        for (key, value) in [
            ("enabled", json!(false)),
            ("version", json!(2)),
            ("listenAddress", json!("0.0.0.0:8791")),
            ("publicOrigin", json!("http://accounts.example.test")),
            ("publicOrigin", json!("https://127.0.0.1")),
            ("publicOrigin", json!("https://home.local")),
            (
                "publicOrigin",
                json!("https://owner:secret@accounts.example.test"),
            ),
            ("dataServicesConfig", json!("relative.json")),
            ("ownerToken", json!("never-import")),
        ] {
            let mut bad = config();
            bad[key] = value;
            assert!(
                Config::from_json(&serde_json::to_vec(&bad).unwrap()).is_err(),
                "{key}"
            );
        }
    }
    #[tokio::test]
    async fn private_routes_and_owner_credentials_have_no_public_surface() {
        let app = application(Services::default(), "accounts.example.test".into(), true);
        for path in [
            "/v1/home/status",
            "/v1/router/request",
            "/v1/roblox/request",
            "/v1/mm2/status",
            "/v1/watch/status",
            "/v1/status",
            "/v1/browser/auth/login?redirect=evil",
            "/v1/browser/auth/%6cogin",
            "/v1/browser/sync",
        ] {
            let response = app
                .clone()
                .oneshot(
                    Request::builder()
                        .method("POST")
                        .uri(path)
                        .header("host", "accounts.example.test")
                        .header("authorization", "Bearer synthetic-owner-token")
                        .body(Body::empty())
                        .unwrap(),
                )
                .await
                .unwrap();
            assert_eq!(response.status().as_u16(), 404, "{path}");
            assert_eq!(response.headers()["cache-control"], "no-store");
        }
    }
    #[tokio::test]
    async fn origins_wrong_hosts_and_unavailable_backends_fail_closed() {
        let app = application(Services::default(), "accounts.example.test".into(), true);
        for (host, origin, status) in [
            ("accounts.example.test", true, 403),
            ("evil.example.test", false, 400),
            ("accounts.example.test", false, 503),
        ] {
            let mut request = Request::builder()
                .method("POST")
                .uri("/v1/browser/auth/login")
                .header("host", host);
            if origin {
                request = request.header("origin", "https://evil.example.test");
            }
            let response = app
                .clone()
                .oneshot(request.body(Body::empty()).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status().as_u16(), status);
        }
        let response = app
            .oneshot(
                Request::builder()
                    .uri("/health")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let value: serde_json::Value =
            serde_json::from_slice(&to_bytes(response.into_body(), 1024).await.unwrap()).unwrap();
        assert_eq!(value, json!({"service":"ctos-accounts","status":"ok"}));
    }
}
