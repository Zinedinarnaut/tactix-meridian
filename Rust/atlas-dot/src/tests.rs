use super::*;
use axum::body::Body;
use jobs::{Cadence, Kind, Ledger};
use serde_json::{json, Value};
use tower::ServiceExt;

fn spec() -> Spec {
    Spec {
        id: Uuid::new_v4(),
        kind: Kind::Reminder,
        prompt: "Synthetic reminder text".into(),
        keywords: String::new(),
        cadence: Cadence::Daily,
        next_run: 1024,
        summarize: false,
    }
}
fn directory() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o700)).unwrap();
    dir
}
fn snapshot(ledger: &Ledger) -> Value {
    serde_json::to_value(&ledger.state).unwrap()
}

#[tokio::test]
async fn claim_advances_once_and_skips_missed_intervals() {
    let mut ledger = Ledger::default();
    let job = spec();
    assert!(ledger.apply(Action::Add(job.clone()), 1000).unwrap());
    assert!(!ledger.apply(Action::Add(job.clone()), 1000).unwrap());
    assert!(ledger.claim(1023).is_none());
    let work = ledger.claim(1024 + 3 * 86400).unwrap();
    assert!(ledger.claim(1024 + 3 * 86400).is_none());
    let result = net::run(&work, None).await;
    assert!(ledger.finish(work.ticket, result, 1024 + 3 * 86400));
    let data = snapshot(&ledger);
    assert_eq!(data["jobs"][0]["nextRun"], 1024 + 4 * 86400);
    assert_eq!(data["outputs"][0]["jobID"], job.id.to_string());
    assert_eq!(data["outputs"][0]["text"], job.prompt);
    assert!(data["outputs"][0]["sources"].as_array().unwrap().is_empty());
}

#[test]
fn pauses_and_deletes_invalidate_inflight_work_and_run_retries() {
    let mut ledger = Ledger::default();
    let job = spec();
    let id = job.id;
    ledger.apply(Action::Add(job.clone()), 1000).unwrap();
    let request = Uuid::new_v4();
    assert!(ledger.apply(Action::Run(id, request), 1000).unwrap());
    assert!(!ledger.apply(Action::Run(id, request), 1000).unwrap());
    let work = ledger.claim(1000).unwrap();
    assert!(ledger.apply(Action::Pause(id, true), 1000).unwrap());
    assert!(!ledger.apply(Action::Pause(id, true), 1001).unwrap());
    assert!(!ledger.finish(work.ticket, Ok(("late".into(), vec![])), 1002));
    assert!(ledger.claim(1050).is_none());
    ledger.apply(Action::Pause(id, false), 1050).unwrap();
    let second = ledger.claim(1050).unwrap();
    assert!(ledger.apply(Action::Delete(id), 1050).unwrap());
    assert!(!ledger.apply(Action::Delete(id), 1050).unwrap());
    assert!(!ledger.finish(second.ticket, Ok(("late".into(), vec![])), 1050));
    assert_eq!(snapshot(&ledger), json!({"jobs":[],"outputs":[]}));
    assert!(ledger.apply(Action::Add(job), 1050).is_err());
}

#[test]
fn durable_claim_recovery_encryption_and_owner_separation() {
    let dir = directory();
    let owners = Owners::parse(&format!("{},{}", "a".repeat(64), "b".repeat(64))).unwrap();
    let open = || Store::open(dir.path().to_path_buf(), &owners);
    let mut db = open().unwrap();
    let owner = "a".repeat(64);
    let other = "b".repeat(64);
    let mut one = spec();
    one.cadence = Cadence::Once;
    db.apply(&owner, Action::Add(one.clone()), 1024).unwrap();
    assert!(db.claim(1024, &owners).unwrap().is_some());
    assert!(open().is_err());
    drop(db);
    let mut db = open().unwrap();
    assert!(db.claim(2000, &owners).unwrap().is_none());
    let view = serde_json::to_value(db.snapshot(&owner)).unwrap();
    assert_eq!(view["jobs"][0]["paused"], true);
    assert!(view["jobs"][0]["lastError"].is_string());
    assert_eq!(
        serde_json::to_value(db.snapshot(&other)).unwrap(),
        json!({"jobs":[],"outputs":[]})
    );
    drop(db);
    let path = dir.path().join(format!("{owner}.sealed"));
    let bytes = fs::read(&path).unwrap();
    assert!(!bytes
        .windows(one.prompt.len())
        .any(|w| w == one.prompt.as_bytes()));
    fs::rename(&path, dir.path().join(format!("{other}.sealed"))).unwrap();
    assert!(open().is_err());
}

#[test]
fn validates_input_and_enforces_caps() {
    let mut ledger = Ledger::default();
    for bad in [
        "",
        "a@b.example",
        "https://private",
        "gsk_example",
        "query\nheader",
        "key=value",
    ] {
        let mut task = spec();
        task.kind = Kind::Github;
        task.keywords = bad.into();
        assert!(ledger.apply(Action::Add(task), 1000).is_err());
    }
    for _ in 0..24 {
        ledger.apply(Action::Add(spec()), 1000).unwrap();
    }
    assert!(ledger.apply(Action::Add(spec()), 1000).is_err());
    let mut ledger = Ledger::default();
    let mut job = spec();
    job.kind = Kind::Wikipedia;
    job.keywords = "Swift".into();
    let id = job.id;
    ledger.apply(Action::Add(job), 1024).unwrap();
    for n in 0..41 {
        let t = 1024 + 20 * n;
        ledger.apply(Action::Run(id, Uuid::new_v4()), t).unwrap();
        let work = ledger.claim(t).unwrap();
        assert_eq!(work.limited, n >= 40);
        ledger.finish(work.ticket, Err("test"), t);
    }
}

#[tokio::test]
async fn stripped_and_full_paths_reject_missing_bearers_and_browser_origins() {
    let dir = directory();
    let owners = Owners::parse(&"a".repeat(64)).unwrap();
    let s = Arc::new(Service {
        host: "atlas.example".into(),
        store: Mutex::new(Store::open(dir.path().into(), &owners).unwrap()),
        owners,
        groq: None,
        rate: Rate::default(),
        slots: Semaphore::new(8),
        browser_slots: Semaphore::new(3),
        browser_rate: Rate::default(),
        stream_slots: Arc::new(Semaphore::new(4)),
        event_slots: Arc::new(Semaphore::new(4)),
        stream_rate: Rate::default(),
        wake: Notify::new(),
    });
    let router = routes(s.clone());
    for prefix in ["", "/v1/browser/dot"] {
        for (path, expected) in [("state", 401), ("events", 401), ("health", 200)] {
            let request = Request::builder()
                .uri(format!("{prefix}/{path}"))
                .header("host", "atlas.example")
                .body(Body::empty())
                .unwrap();
            assert_eq!(
                router.clone().oneshot(request).await.unwrap().status(),
                expected
            );
        }
        let request = Request::builder()
            .uri(format!("{prefix}/state"))
            .header("host", "atlas.example")
            .header("authorization", "Bearer synthetic")
            .header("origin", "https://other.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(router.clone().oneshot(request).await.unwrap().status(), 401);
        for (method, path) in [
            ("POST", "browser"),
            ("POST", "agent"),
            ("GET", "agent/2ad75ccc-bce0-48ec-8abf-5d39c6e73e4c"),
            ("DELETE", "agent/2ad75ccc-bce0-48ec-8abf-5d39c6e73e4c"),
        ] {
            for origin in [false, true] {
                let mut request = Request::builder()
                    .method(method)
                    .uri(format!("{prefix}/{path}"))
                    .header("host", "atlas.example");
                if origin {
                    request = request
                        .header("origin", "https://other.example")
                        .header("authorization", format!("Bearer ctos_a_{}", "M".repeat(43)));
                }
                let reply = router
                    .clone()
                    .oneshot(request.body(Body::empty()).unwrap())
                    .await
                    .unwrap();
                assert_eq!(reply.status(), 401);
                assert_eq!(reply.headers()["cache-control"], "private, no-store");
            }
        }
    }
    let malformed = Request::builder()
        .uri("/state")
        .header("host", "atlas.example")
        .header("authorization", "Bearer malformed")
        .body(Body::empty())
        .unwrap();
    assert_eq!(router.oneshot(malformed).await.unwrap().status(), 401);
    for _ in 0..72 {
        s.rate.admit(72).unwrap();
    }
    assert!(matches!(s.rate.admit(72), Err(Fault::Busy)));
    for _ in 0..76 {
        s.browser_rate.admit(76).unwrap();
    }
    assert!(matches!(s.browser_rate.admit(76), Err(Fault::Busy)));
    for _ in 0..20 {
        s.stream_rate.admit(20).unwrap();
    }
    assert!(matches!(s.stream_rate.admit(20), Err(Fault::Busy)));
}

#[test]
fn example_config_contains_an_inert_owner() {
    let config = include_str!("../atlas-dot.conf.example")
        .lines()
        .filter(|s| !s.is_empty() && !s.starts_with('#'))
        .map(|s| s.split_once('=').unwrap())
        .collect::<BTreeMap<_, _>>();
    assert_eq!(config["ATLAS_ACCOUNT_HOST"], "accounts.example.invalid");
    let owners = Owners::parse(config["ATLAS_DOT_OWNERS"]).unwrap();
    assert_eq!(owners.0.len(), 1);
    assert!(owners.allows(&"0".repeat(64)));
    assert!(!config.contains_key("DOT_GROQ_KEY_FILE"));
}

#[test]
fn strict_allowlist_and_owner_budgets() {
    let a = "a".repeat(64);
    let b = "b".repeat(64);
    for bad in [
        "",
        " ",
        "acct",
        &"A".repeat(64),
        &format!("{a},"),
        &format!("{a},{a}"),
        &format!("{a},invalid"),
    ] {
        assert!(Owners::parse(bad).is_err());
    }
    let owners = Owners::parse(&format!("{a},{b}")).unwrap();
    for _ in 0..4 {
        owners.admit_agent_start(&a).unwrap();
    }
    assert!(matches!(owners.admit_agent_start(&a), Err(Fault::Busy)));
    assert!(owners.admit_agent_start(&b).is_ok());
    assert!(matches!(
        owners.admit_agent_start(&"c".repeat(64)),
        Err(Fault::Forbidden)
    ));
    for _ in 0..36 {
        owners.admit(&a).unwrap();
    }
    assert!(matches!(owners.admit(&a), Err(Fault::Busy)));
    assert!(owners.admit(&b).is_ok());
    for _ in 0..150 {
        owners.admit_browser(&a).unwrap();
    }
    assert!(matches!(owners.admit_browser(&a), Err(Fault::Busy)));
    assert!(owners.admit_browser(&b).is_ok());
    assert!(matches!(
        owners.admit_browser(&"c".repeat(64)),
        Err(Fault::Forbidden)
    ));
    assert!(matches!(
        owners.admit(&"c".repeat(64)),
        Err(Fault::Forbidden)
    ));
}

#[test]
fn removed_owners_do_not_load_or_run_previously_saved_tasks() {
    let dir = directory();
    let first = "a".repeat(64);
    let old = Owners::parse(&first).unwrap();
    let new = Owners::parse(&"b".repeat(64)).unwrap();
    let mut db = Store::open(dir.path().into(), &old).unwrap();
    db.apply(&first, Action::Add(spec()), 1024).unwrap();
    assert!(db.claim(1024, &new).unwrap().is_none());
    drop(db);
    let mut db = Store::open(dir.path().into(), &new).unwrap();
    assert_eq!(
        serde_json::to_value(db.snapshot(&first)).unwrap(),
        json!({"jobs":[],"outputs":[]})
    );
    assert!(db.claim(1024, &new).unwrap().is_none());
    drop(db);
    let mut db = Store::open(dir.path().into(), &old).unwrap();
    assert!(db.claim(1024, &old).unwrap().is_some());
}
