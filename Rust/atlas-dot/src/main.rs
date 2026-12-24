mod agent;
mod browser;
mod events;
mod jobs;
mod net;
mod storage;
mod stream;

use axum::{
    extract::{DefaultBodyLimit, Extension, Path, Request, State},
    http::{header, HeaderValue, Method, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{delete, get, post},
    Json, Router,
};
use jobs::{Action, Snapshot, Spec};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::{
    collections::{BTreeMap, VecDeque},
    env, fs, io,
    os::unix::fs::PermissionsExt,
    sync::{Arc, Mutex},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use storage::Store;
use tokio::{
    sync::{Notify, Semaphore},
    time::timeout,
};
use uuid::Uuid;

#[derive(Debug)]
enum Fault {
    Unauthorized,
    Forbidden,
    Invalid(&'static str),
    Unavailable,
    Busy,
    Conflict,
    Missing,
}
type Result<T> = std::result::Result<T, Fault>;
impl IntoResponse for Fault {
    fn into_response(self) -> Response {
        let (status, error) = match self {
            Self::Unauthorized => (StatusCode::UNAUTHORIZED, "Sign in to Meridian to use Dot."),
            Self::Forbidden => (
                StatusCode::FORBIDDEN,
                "Dot is not enabled for this account.",
            ),
            Self::Invalid(text) => (StatusCode::BAD_REQUEST, text),
            Self::Busy => (
                StatusCode::TOO_MANY_REQUESTS,
                "Too many requests. Wait before trying again.",
            ),
            Self::Conflict => (StatusCode::CONFLICT, "This task ID has already been used."),
            Self::Missing => (StatusCode::NOT_FOUND, "Task not found."),
            Self::Unavailable => (
                StatusCode::SERVICE_UNAVAILABLE,
                "Dot is temporarily unavailable.",
            ),
        };
        (status, Json(json!({"error":error}))).into_response()
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

#[derive(Default)]
struct Rate(Mutex<VecDeque<Instant>>);

impl Rate {
    fn admit(&self, max: usize) -> Result<()> {
        let mut times = self.0.lock().map_err(|_| Fault::Unavailable)?;
        while times
            .front()
            .is_some_and(|t| t.elapsed() >= Duration::from_secs(60))
        {
            times.pop_front();
        }
        if times.len() >= max {
            return Err(Fault::Busy);
        }
        times.push_back(Instant::now());
        Ok(())
    }
}

/// Parsed once per process. Each owner has an independent request budget.
/// A malformed entry rejects the entire configuration without echoing it.
#[derive(Default)]
struct OwnerRates {
    tasks: Rate,
    agent_starts: Rate,
    browser: Rate,
    events: events::Channel,
}
struct Owners(BTreeMap<String, OwnerRates>);
impl Owners {
    fn parse(config: &str) -> io::Result<Self> {
        let mut owners = BTreeMap::new();
        for id in config.split(',').map(str::trim) {
            if id.len() != 64
                || !id
                    .bytes()
                    .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
                || owners.len() >= 64
                || owners
                    .insert(id.to_owned(), OwnerRates::default())
                    .is_some()
            {
                return Err(io::Error::other(
                    "ATLAS_DOT_OWNERS must contain 1–64 distinct lowercase SHA-256 digests",
                ));
            }
        }
        Ok(Self(owners))
    }
    fn allows(&self, id: &str) -> bool {
        self.0.contains_key(id)
    }
    fn admit(&self, id: &str) -> Result<()> {
        self.0.get(id).ok_or(Fault::Forbidden)?.tasks.admit(36)
    }
    fn admit_agent_start(&self, id: &str) -> Result<()> {
        // Polling and cancellation only consume the ordinary task budget.
        self.0
            .get(id)
            .ok_or(Fault::Forbidden)?
            .agent_starts
            .admit(4)
    }
    fn admit_browser(&self, id: &str) -> Result<()> {
        self.0.get(id).ok_or(Fault::Forbidden)?.browser.admit(150)
    }
}

struct Service {
    host: String,
    owners: Owners,
    store: Mutex<Store>,
    wake: Notify,
    slots: Semaphore,
    rate: Rate,
    browser_slots: Semaphore,
    browser_rate: Rate,
    stream_slots: Arc<Semaphore>,
    event_slots: Arc<Semaphore>,
    stream_rate: Rate,
    groq: Option<String>,
}

impl Service {
    async fn snapshot(
        self: &Arc<Self>,
        owner: String,
        action: Option<Action>,
    ) -> Result<Json<View>> {
        let service = self.clone();
        let view = tokio::task::spawn_blocking(move || {
            let mut store = service.store.lock().map_err(|_| Fault::Unavailable)?;
            let state = if let Some(action) = action {
                let updated = store.apply(&owner, action, now())?;
                service.wake.notify_one();
                updated
            } else {
                store.snapshot(&owner)
            };
            Ok(Json(View {
                state,
                can_summarize: service.groq.is_some(),
            }))
        })
        .await
        .map_err(|_| Fault::Unavailable)??;
        Ok(view)
    }

    async fn worker(self: Arc<Self>) -> io::Result<()> {
        loop {
            let claim = self
                .store
                .lock()
                .expect("worker state")
                .claim(now(), &self.owners)?;
            if let Some((owner, work)) = claim {
                let result = net::run(&work, self.groq.as_deref()).await;
                self.store
                    .lock()
                    .expect("worker state")
                    .finish(&owner, &work, result, now())?;
            } else {
                let _ = timeout(Duration::from_secs(3), self.wake.notified()).await;
            }
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct View {
    #[serde(flatten)]
    state: Snapshot,
    can_summarize: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Pause {
    paused: bool,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Run {
    #[serde(rename = "requestID")]
    request_id: Uuid,
}
type Reply = Result<Json<View>>;
type App = State<Arc<Service>>;
type Owner = Extension<String>;

async fn read(State(s): App, Extension(owner): Owner) -> Reply {
    s.snapshot(owner, None).await
}
async fn create(State(s): App, Extension(owner): Owner, Json(spec): Json<Spec>) -> Reply {
    if spec.summarize && s.groq.is_none() {
        return Err(Fault::Invalid("Groq summaries are unavailable."));
    }
    s.snapshot(owner, Some(Action::Add(spec))).await
}
async fn pause(
    State(s): App,
    Extension(owner): Owner,
    Path(id): Path<Uuid>,
    Json(p): Json<Pause>,
) -> Reply {
    s.snapshot(owner, Some(Action::Pause(id, p.paused))).await
}
async fn run(
    State(s): App,
    Extension(owner): Owner,
    Path(id): Path<Uuid>,
    Json(run): Json<Run>,
) -> Reply {
    s.snapshot(owner, Some(Action::Run(id, run.request_id)))
        .await
}
async fn remove(State(s): App, Extension(owner): Owner, Path(id): Path<Uuid>) -> Reply {
    s.snapshot(owner, Some(Action::Delete(id))).await
}

fn authorization<'a>(s: &Service, req: &'a Request) -> Result<&'a str> {
    let headers = req.headers();
    let host = headers
        .get(header::HOST)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    if headers.contains_key(header::ORIGIN)
        || req.uri().query().is_some()
        || req.uri().authority().is_some()
        || !host.eq_ignore_ascii_case(&s.host)
        || headers.get_all(header::HOST).iter().count() != 1
        || headers.get_all(header::AUTHORIZATION).iter().count() != 1
        || !matches!(*req.method(), Method::GET | Method::POST | Method::DELETE)
    {
        return Err(Fault::Unauthorized);
    }
    headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .ok_or(Fault::Unauthorized)
}

async fn guard<const BROWSER: bool>(
    State(s): App,
    mut req: Request,
    next: Next,
) -> Result<Response> {
    let bearer = net::Bearer::parse(authorization(&s, &req)?)?;
    // Loopback /auth/me permits 180 checks per minute. Reserve 20 for stream
    // handshakes, eight for live rechecks and four for other account clients.
    let (slots, rate, limit) = if BROWSER {
        (&s.browser_slots, &s.browser_rate, 76)
    } else {
        (&s.slots, &s.rate, 72)
    };
    let _slot = slots.try_acquire().map_err(|_| Fault::Busy)?;
    rate.admit(limit)?;
    let owner = net::account(&s.host, bearer).await?;
    if BROWSER {
        s.owners.admit_browser(&owner)?;
    } else {
        s.owners.admit(&owner)?;
    }
    req.headers_mut().remove(header::AUTHORIZATION);
    req.extensions_mut().insert(owner);
    let mut response = timeout(
        Duration::from_secs(if BROWSER { 14 } else { 8 }),
        next.run(req),
    )
    .await
    .map_err(|_| Fault::Unavailable)?;
    if response.status().is_client_error()
        && !response
            .headers()
            .get(header::CONTENT_TYPE)
            .is_some_and(|v| v == "application/json")
    {
        response = Fault::Invalid("Invalid Dot request.").into_response();
    }
    Ok(response)
}

async fn no_store(req: Request, next: Next) -> Response {
    let mut response = next.run(req).await;
    response.headers_mut().insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("private, no-store"),
    );
    response
}

fn routes(s: Arc<Service>) -> Router {
    let api = Router::new()
        .route("/state", get(read))
        .route("/jobs", post(create))
        .route("/jobs/{id}/pause", post(pause))
        .route("/jobs/{id}/run", post(run))
        .route("/jobs/{id}", delete(remove))
        .route("/agent", post(agent::start))
        .route("/agent/{id}", get(agent::status).delete(agent::cancel))
        .route_layer(middleware::from_fn_with_state(s.clone(), guard::<false>))
        .route(
            "/browser",
            post(browser::handle).layer(middleware::from_fn_with_state(s.clone(), guard::<true>)),
        )
        .route("/browser/stream", get(stream::upgrade))
        .route("/events", get(stream::events))
        .layer(DefaultBodyLimit::max(8192))
        .layer(middleware::from_fn(no_store))
        .route("/health", get(|| async { Json(json!({"status":"ok"})) }))
        .with_state(s);
    Router::new()
        .nest("/v1/browser/dot", api.clone())
        .merge(api)
}

fn read_key() -> io::Result<Option<String>> {
    let Some(path) = env::var_os("DOT_GROQ_KEY_FILE") else {
        return Ok(None);
    };
    let file = fs::symlink_metadata(&path)?;
    if !file.is_file() || file.permissions().mode() & 0o077 != 0 || file.len() > 1024 {
        return Err(io::Error::other("Invalid private key file"));
    }
    let text = fs::read_to_string(path)?;
    let key = text.trim();
    if key.len() < 20
        || !key.starts_with("gsk_")
        || !key
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b))
    {
        return Err(io::Error::other("Invalid Groq credentials"));
    }
    Ok(Some(key.to_owned()))
}

#[tokio::main(worker_threads = 2)]
async fn main() -> io::Result<()> {
    let host = env::var("ATLAS_ACCOUNT_HOST").unwrap_or_default();
    if host.is_empty()
        || host.len() > 253
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-".contains(&b))
    {
        return Err(io::Error::other(
            "ATLAS_ACCOUNT_HOST must be the public account hostname",
        ));
    }
    let owners = Owners::parse(&env::var("ATLAS_DOT_OWNERS").unwrap_or_default())?;
    let dir = env::var_os("DOT_STATE_DIR").unwrap_or_else(|| "/var/lib/atlas-dot".into());
    let s = Arc::new(Service {
        host,
        store: Mutex::new(Store::open(dir.into(), &owners)?),
        owners,
        groq: read_key()?,
        rate: Rate::default(),
        slots: Semaphore::new(8),
        browser_slots: Semaphore::new(3),
        browser_rate: Rate::default(),
        stream_slots: Arc::new(Semaphore::new(4)),
        event_slots: Arc::new(Semaphore::new(4)),
        stream_rate: Rate::default(),
        wake: Notify::new(),
    });
    let tcp = tokio::net::TcpListener::bind("127.0.0.1:8793").await?;
    let app = routes(s.clone());
    tokio::select! {
        result=axum::serve(tcp,app) => result,
        result=s.worker() => result,
    }
}

#[cfg(test)]
mod tests;
