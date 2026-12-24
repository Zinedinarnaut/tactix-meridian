//! Read-only Settings snapshot. Use fresh, short-lived connections without
//! starting a proxy, changing routes or contributing samples to the optimiser.
use super::{configured, ping};
use crate::{Lane, Result, relay, transport, wire};
use quinn::Connection;
use serde_json::{Value, json};
use std::{
    net::{IpAddr, SocketAddr},
    path::Path,
    time::Duration,
};
use tokio::time::{Instant, timeout, timeout_at};

const SYDNEY: &str = "oracle-syd";
const BUDGET: Duration = Duration::from_millis(3300);

struct Targets {
    pi: SocketAddr,
    lanes: [Option<SocketAddr>; 4],
}

fn targets(dir: &Path) -> Result<Targets> {
    let peers = configured(dir)?;
    let [entry] = peers.as_slice() else {
        return Err("expected a single relay".into());
    };
    if !matches!(entry.address, IpAddr::V4(ip) if ip.is_private())
        || entry.direct
        || entry.base_port != relay::ENTRY
        || entry.pair.as_deref() != Some(SYDNEY)
    {
        return Err("expected the private Sydney relay".into());
    }
    // Only use the exit pairing for authentication. Its own routes.json
    // contains a direct address and must never be consulted by this probe.
    Ok(Targets {
        pi: SocketAddr::new(entry.address, relay::EXIT + Lane::Services as u16),
        lanes: Lane::ALL.map(|lane| {
            entry
                .allowed(lane)
                .then(|| SocketAddr::new(entry.address, relay::ENTRY + lane as u16))
        }),
    })
}

async fn services(conn: &Connection) -> Result<Value> {
    let (mut tx, mut rx) = conn.open_bi().await?;
    wire::write_target(&mut tx, wire::STATUS, 0).await?;
    tx.finish()?;
    let response: Value = serde_json::from_slice(&rx.read_to_end(256).await?)?;
    for key in ["redis_ms", "db_ms"] {
        let value = response.get(key).ok_or("missing timing")?;
        if !(value.is_null() || value.as_f64().is_some_and(|ms| ms >= 0.0)) {
            return Err("invalid timing".into());
        }
    }
    Ok(response)
}

#[derive(Default)]
struct Reading {
    ms: Option<f64>,
    services: Option<Value>,
}

async fn sample(
    dir: &Path,
    exit: Option<Lane>,
    addr: Option<SocketAddr>,
    deadline: Instant,
) -> Reading {
    let Some(addr) = addr else {
        return Reading::default();
    };
    let location = match exit {
        Some(_) => dir.join(SYDNEY),
        None => dir.to_owned(),
    };
    let Ok(endpoint) = transport::client_for(&location, exit.unwrap_or(Lane::Services), addr)
    else {
        return Reading::default();
    };
    let mut result = Reading::default();
    let probe = async {
        let conn = endpoint.connect(addr, transport::NAME)?.await?;
        let start = Instant::now();
        ping(&conn).await?;
        result.ms = Some(start.elapsed().as_secs_f64() * 1000.0);
        if exit.is_none() {
            result.services = Some(timeout(Duration::from_millis(1500), services(&conn)).await??);
        }
        Result::Ok(())
    };
    // Preserve a successful ping when the services request fails or stalls.
    let _ = timeout_at(deadline, probe).await;
    endpoint.close(0u32.into(), b"");
    let _ = timeout(Duration::from_millis(300), endpoint.wait_idle()).await;
    result
}

async fn snapshot(dir: &Path, targets: Targets) -> Value {
    let deadline = Instant::now() + BUDGET;
    let lane = |l| sample(dir, Some(l), targets.lanes[l as usize], deadline);
    let (pi, browser, dot, agent, services) = tokio::join!(
        sample(dir, None, Some(targets.pi), deadline),
        lane(Lane::Browser),
        lane(Lane::Dot),
        lane(Lane::Agent),
        lane(Lane::Services),
    );
    let status = pi.services.unwrap_or(Value::Null);
    json!({
        "pi_ms": pi.ms,
        "lanes_ms": {"browser":browser.ms, "dot":dot.ms, "agent":agent.ms, "services":services.ms},
        "status_available": !status.is_null(),
        "redis_ms": status["redis_ms"],
        "db_ms": status["db_ms"],
    })
}

pub async fn run(dir: &Path) -> Result<Value> {
    Ok(snapshot(dir, targets(dir)?).await)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn only_the_pinned_lan_entry_and_permitted_lanes_are_probed() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let dir = tmp.path();
        let routes = dir.join("routes.json");
        let entry = json!({"address":"10.0.0.7","base_port":48524,"pair":SYDNEY});
        let direct = json!({"address":"1.1.1.1","base_port":48520,"pair":SYDNEY,"direct":true});
        for peers in [json!([direct]), json!([entry, direct])] {
            fs::write(&routes, json!({"peers": peers}).to_string())?;
            assert!(targets(dir).is_err());
        }
        for (key, value) in [
            ("address", json!("1.1.1.1")),
            ("address", json!("127.0.0.1")),
            ("base_port", json!(48520)),
            ("direct", json!(true)),
            ("pair", json!("../other")),
        ] {
            let mut changed = entry.clone();
            changed[key] = value;
            fs::write(&routes, json!({"peers":[changed]}).to_string())?;
            assert!(targets(dir).is_err());
        }
        fs::create_dir(dir.join(SYDNEY))?;
        fs::write(dir.join(SYDNEY).join("routes.json"), b"ignore this file")?;
        let mut entry = entry;
        entry["lanes"] = json!(["dot", "services"]);
        let before = json!({"peers":[entry]}).to_string();
        fs::write(&routes, &before)?;
        let t = targets(dir)?;
        assert_eq!(t.pi, "10.0.0.7:48523".parse()?);
        assert_eq!(
            t.lanes,
            [
                None,
                Some("10.0.0.7:48525".parse()?),
                None,
                Some("10.0.0.7:48527".parse()?)
            ]
        );
        assert_eq!(fs::read_to_string(routes)?, before);
        Ok(())
    }

    // A separate fake peer asserts the only traffic is an empty health
    // request and, on the original Pi connection only, one status request.
    async fn answer(server: quinn::Endpoint, status: Option<&[u8]>) -> Result<()> {
        let conn = server.accept().await.ok_or("listener closed")?.await?;
        let (mut tx, mut rx) = conn.accept_bi().await?;
        assert_eq!(rx.read_to_end(3).await?, [0, 0, 0]);
        tx.write_all(&[2]).await?;
        tx.finish()?;
        if let Some(reply) = status {
            let (mut tx, mut rx) = conn.accept_bi().await?;
            assert_eq!(
                wire::read_target(&mut rx).await?,
                ("status.atlas.invalid".into(), 0)
            );
            assert!(rx.read_to_end(0).await?.is_empty());
            tx.write_all(reply).await?;
            tx.finish()?;
        }
        assert!(conn.accept_bi().await.is_err());
        Ok(())
    }

    #[tokio::test]
    async fn independent_authenticated_timings_and_no_old_service_false_positive() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let other = tmp.path().join("exit");
        let dir = tmp.path().join("client");
        transport::provision(tmp.path())?;
        transport::provision(&other)?;
        fs::rename(other.join("client"), dir.join(SYDNEY))?;
        for (reply, available) in [
            (br#"{"redis_ms":0.3,"db_ms":null}"#.as_slice(), true),
            (&[1][..], false),
            (br#"{"redis_ms":-1,"db_ms":1}"#, false),
        ] {
            let local = "127.0.0.1:0".parse()?;
            let pi = transport::server(&tmp.path().join("gateway"), Lane::Services, local)?;
            let exit = transport::server(&other.join("gateway"), Lane::Services, local)?;
            let targets = Targets {
                pi: pi.local_addr()?,
                lanes: [None, None, None, Some(exit.local_addr()?)],
            };
            let (report, a, b) = timeout(Duration::from_secs(5), async {
                tokio::join!(
                    snapshot(&dir, targets),
                    answer(pi, Some(reply)),
                    answer(exit, None)
                )
            })
            .await?;
            a?;
            b?;
            assert!(report["pi_ms"].is_number());
            assert!(report["lanes_ms"]["services"].is_number());
            assert_eq!(report["lanes_ms"].as_object().unwrap().len(), 4);
            for lane in ["browser", "dot", "agent"] {
                assert!(report["lanes_ms"][lane].is_null());
            }
            assert_eq!(report["status_available"], available);
            assert_eq!(report["redis_ms"].as_f64(), available.then_some(0.3));
            assert!(report["db_ms"].is_null());
        }
        Ok(())
    }
}
