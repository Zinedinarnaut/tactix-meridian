//! One socket-activated invocation per sample. No user-supplied commands,
//! parameters or database data cross this boundary, including on failure.
use serde_json::{Value, json};
use std::{
    fs,
    path::PathBuf,
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};

const CONNECT: Duration = Duration::from_millis(450);
const BUDGET: Duration = Duration::from_millis(900);

fn local(url: &str, schemes: &[&str]) -> bool {
    url::Url::parse(url).is_ok_and(|u| {
        schemes.contains(&u.scheme())
            && u.host_str() == Some("127.0.0.1")
            && u.query().is_none()
            && u.fragment().is_none()
    })
}

fn redis_ping(url: &str) -> Option<f64> {
    if !local(url, &["redis"]) {
        return None;
    }
    let mut conn = redis::Client::open(url)
        .ok()?
        .get_connection_with_timeout(CONNECT)
        .ok()?;
    conn.set_read_timeout(Some(CONNECT)).ok()?;
    conn.set_write_timeout(Some(CONNECT)).ok()?;
    let start = Instant::now();
    let pong: String = redis::cmd("PING").query(&mut conn).ok()?;
    (pong == "PONG").then(|| start.elapsed().as_secs_f64() * 1000.0)
}

fn db_ping(url: &str) -> Option<f64> {
    if !local(url, &["postgres", "postgresql"]) {
        return None;
    }
    let mut conn = url
        .parse::<postgres::Config>()
        .ok()?
        .connect_timeout(CONNECT)
        .connect(postgres::NoTls)
        .ok()?;
    let start = Instant::now();
    let row = conn.query_one("SELECT 1", &[]).ok()?;
    (row.try_get::<_, i32>(0).ok()? == 1).then(|| start.elapsed().as_secs_f64() * 1000.0)
}

type Check = Box<dyn FnOnce() -> Option<f64> + Send>;

fn measure(checks: [Check; 2], budget: Duration) -> Value {
    let end = Instant::now() + budget;
    let (tx, rx) = mpsc::channel();
    for (i, check) in checks.into_iter().enumerate() {
        let tx = tx.clone();
        thread::spawn(move || {
            let _ = tx.send((i, check()));
        });
    }
    drop(tx);
    let mut times = [None; 2];
    while let Ok((index, result)) = rx.recv_timeout(end.saturating_duration_since(Instant::now())) {
        times[index] = result;
    }
    json!({"redis_ms": times[0], "db_ms": times[1]})
}

fn config() -> Option<Value> {
    let path = PathBuf::from(std::env::var_os("CREDENTIALS_DIRECTORY")?).join("data-services.json");
    let data: Value = serde_json::from_slice(&fs::read(path).ok()?).ok()?;
    (data["version"] == 1).then_some(data)
}

fn main() {
    // A missing deployment credential is different from two failed checks.
    let Some(config) = config() else { return };
    let (Some(redis), Some(db)) = (config["redisURL"].as_str(), config["postgresURL"].as_str())
    else {
        return;
    };
    let redis = redis.to_owned();
    let db = db.to_owned();
    let result = measure(
        [
            Box::new(move || redis_ping(&redis)),
            Box::new(move || db_ping(&db)),
        ],
        BUDGET,
    );
    println!("{result}");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn example_config_uses_valid_loopback_urls() {
        let sample: Value =
            serde_json::from_str(include_str!("../data-services.json.example")).unwrap();
        assert_eq!(sample["version"], 1);
        let redis = sample["redisURL"].as_str().unwrap();
        let db = sample["postgresURL"].as_str().unwrap();
        assert!(local(redis, &["redis"]));
        assert!(local(db, &["postgres", "postgresql"]));
        redis::Client::open(redis).unwrap();
        db.parse::<postgres::Config>().unwrap();
    }

    #[test]
    fn local_services_only() {
        assert!(local("redis://127.0.0.1:6381/0", &["redis"]));
        assert!(!local(
            "postgresql://127.0.0.1/x?host=example.com",
            &["postgresql"]
        ));
        assert_eq!(db_ping("postgresql://example.com/db"), None);
        assert_eq!(redis_ping("redis://127.0.0.1@other.invalid"), None);
    }

    #[test]
    fn slow_service_does_not_hide_the_other() {
        let output = measure(
            [
                Box::new(|| {
                    thread::sleep(Duration::from_secs(2));
                    Some(2.0)
                }),
                Box::new(|| Some(0.15)),
            ],
            Duration::from_millis(150),
        );
        assert_eq!(output, json!({"db_ms":0.15,"redis_ms":null}));
    }
}
