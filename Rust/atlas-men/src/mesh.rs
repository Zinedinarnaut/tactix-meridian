//! Mesh selects a live, authorised route independently for each new flow.
//! A route is never changed under an existing byte stream.
use crate::{
    Lane, Result,
    control::Policy,
    optimizer::{Features, Observation},
    transport, wire,
};
use quinn::{Connection, Endpoint, RecvStream, SendStream};
use serde::Deserialize;
use std::{
    net::{IpAddr, SocketAddr},
    path::Path,
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};
use tokio::{
    sync::Notify,
    time::{Instant, sleep, timeout, timeout_at},
};

#[path = "probe.rs"]
pub mod probe;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Routes {
    peers: Vec<Peer>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Peer {
    address: IpAddr,
    base_port: u16,
    // A cloud VM may have a public NAT address but still bind privately.
    // This opt-in affects only where the paired client dials.
    #[serde(default)]
    direct: bool,
    // Additional gateways use separate client identities under the pairing dir.
    pair: Option<String>,
    lanes: Option<Vec<String>>,
}

pub fn private_network(addr: IpAddr) -> bool {
    match addr {
        IpAddr::V4(v) => {
            v.is_loopback() || v.is_private() || matches!(v.octets(), [100, 64..=127, ..])
        }
        IpAddr::V6(v) => v.is_loopback() || v.is_unique_local(),
    }
}

pub fn valid_target(ip: IpAddr, port: u16, direct: bool) -> bool {
    if direct {
        port == 48520 && ip.is_ipv4() && crate::gateway::public(ip)
    } else {
        (1024..=65532).contains(&port) && private_network(ip)
    }
}

impl Peer {
    fn target(&self, lane: Lane) -> Result<SocketAddr> {
        if !valid_target(self.address, self.base_port, self.direct) {
            return Err("invalid MEN peer address or port for this route type".into());
        }
        Ok(SocketAddr::new(self.address, self.base_port + lane as u16))
    }
    fn allowed(&self, lane: Lane) -> bool {
        self.lanes
            .as_ref()
            .is_none_or(|ls| ls.iter().any(|l| l == lane.name()))
    }
}

struct PathState {
    active: AtomicUsize,
    live: Mutex<Option<Connection>>,
}

struct Lease(Arc<PathState>);
impl Drop for Lease {
    fn drop(&mut self) {
        self.0.active.fetch_sub(1, Ordering::Relaxed);
    }
}

pub struct Flow {
    pub send: SendStream,
    pub recv: RecvStream,
    _lease: Lease,
}

pub struct Mesh {
    lane: Lane,
    policy: Policy,
    paths: Vec<Arc<PathState>>,
    changed: Arc<Notify>,
    workers: Vec<tokio::task::JoinHandle<()>>,
}
impl Drop for Mesh {
    fn drop(&mut self) {
        for task in &self.workers {
            task.abort();
        }
    }
}

fn features(path: &PathState, connection: &Connection) -> Features {
    let stats = connection.stats().path;
    Features::new(
        connection.rtt(),
        path.active.load(Ordering::Relaxed),
        stats.lost_packets,
        stats.sent_packets,
    )
}

#[cfg(test)]
fn cost(lane: Lane, rtt: Duration, active: usize, lost: u64, sent: u64) -> u64 {
    Features::new(rtt, active, lost, sent).score(&crate::optimizer::baseline(lane))
}

async fn ping(conn: &Connection) -> Result<()> {
    let (mut tx, mut rx) = conn.open_bi().await?;
    tx.write_all(&[0, 0, 0]).await?;
    tx.finish()?;
    let mut reply = [0];
    rx.read_exact(&mut reply).await?;
    if reply != [2] {
        return Err("unexpected peer".into());
    }
    Ok(())
}

async fn maintain(
    endpoint: Endpoint,
    addr: SocketAddr,
    path: Arc<PathState>,
    changed: Arc<Notify>,
) {
    let mut delay = 250;
    loop {
        let dial = async {
            let c = endpoint.connect(addr, transport::NAME)?.await?;
            ping(&c).await?;
            Ok::<_, Box<dyn std::error::Error + Send + Sync>>(c)
        };
        if let Ok(Ok(conn)) = timeout(Duration::from_secs(4), dial).await {
            delay = 250;
            *path.live.lock().unwrap() = Some(conn.clone());
            changed.notify_waiters();
            loop {
                tokio::select! {
                    _=conn.closed()=>break,
                    _=sleep(Duration::from_secs(12))=> {
                        if !matches!(timeout(Duration::from_secs(4),ping(&conn)).await,Ok(Ok(()))) {break;}
                    }
                }
            }
            *path.live.lock().unwrap() = None;
            // A failed probe withdraws the route for new work. Dropping our
            // handle keeps in-flight stream handles alive until they finish.
            // An explicit close here would also kill healthy downloads.
            drop(conn);
        }
        sleep(Duration::from_millis(delay)).await;
        delay = (delay * 2).min(4000);
    }
}

fn configured(dir: &Path) -> Result<Vec<Peer>> {
    let file = dir.join("routes.json");
    let meta = file.symlink_metadata()?;
    if !meta.is_file() || meta.len() > 8192 {
        return Err("invalid routes file".into());
    }
    let Routes { peers } = serde_json::from_slice(&std::fs::read(file)?)?;
    if peers.is_empty() || peers.len() > 8 {
        return Err("invalid peer count".into());
    }

    Ok(peers)
}

pub fn peer_count(dir: &Path) -> Result<usize> {
    Ok(configured(dir)?.len())
}

impl Mesh {
    pub fn load(dir: &Path, lane: Lane, policy: Policy) -> Result<Self> {
        let peers = configured(dir)?;
        let mut mesh = Mesh {
            lane,
            policy,
            paths: vec![],
            workers: vec![],
            changed: Arc::new(Notify::new()),
        };
        let mut destinations = std::collections::HashSet::new();
        for peer in peers {
            if !peer.allowed(lane) {
                continue;
            }
            let addr = peer.target(lane)?;
            if !destinations.insert(addr) {
                return Err("duplicate gateway".into());
            }
            let location = match peer.pair {
                None => dir.to_owned(),
                Some(id)
                    if !id.is_empty()
                        && id.len() <= 40
                        && id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-') =>
                {
                    dir.join(id)
                }
                Some(_) => return Err("invalid pairing".into()),
            };
            let endpoint = transport::client_for(&location, lane, addr)?;
            let path = Arc::new(PathState {
                active: AtomicUsize::new(0),
                live: Mutex::new(None),
            });
            mesh.workers.push(tokio::spawn(maintain(
                endpoint,
                addr,
                path.clone(),
                mesh.changed.clone(),
            )));
            mesh.paths.push(path);
        }
        if mesh.paths.is_empty() {
            return Err("missing lane".into());
        }
        Ok(mesh)
    }

    pub fn lane(&self) -> Lane {
        self.lane
    }

    pub fn can_compare(&self) -> bool {
        self.paths.len() >= 2
    }

    fn stream_limit(&self) -> usize {
        if self.lane == Lane::Browser { 120 } else { 44 }
    }

    /// Simultaneously probe the eligible live paths without issuing a site
    /// request. Discard incomplete comparisons and keep the stable peer order.
    pub async fn observe(&self) -> Option<Observation> {
        if !self.can_compare() {
            return None;
        }
        let mut jobs = tokio::task::JoinSet::new();
        let mut probes = Vec::new();
        for path in &self.paths {
            let conn = path.live.lock().ok()?.clone()?;
            if conn.close_reason().is_some() {
                return None;
            }
            let stats = features(path, &conn);
            // A reserved probe can succeed when a user stream cannot be
            // admitted. Never train on a partial set of usable gateways.
            if stats.active >= self.stream_limit() as u64 {
                return None;
            }
            probes.push((stats, conn));
        }
        for (index, (stats, conn)) in probes.into_iter().enumerate() {
            jobs.spawn(async move {
                let t = Instant::now();
                timeout(Duration::from_secs(2), ping(&conn))
                    .await
                    .ok()?
                    .ok()?;
                Some((index, (stats, t.elapsed().as_micros() as u64)))
            });
        }
        let mut results = Vec::new();
        while let Some(result) = jobs.join_next().await {
            results.push(result.ok()??);
        }
        results.sort_by_key(|pair| pair.0);
        Some(results.into_iter().map(|(_, value)| value).collect())
    }

    fn ranked(&self) -> Vec<(u64, Arc<PathState>, Connection)> {
        let leaf = self.policy.read().unwrap()[self.lane as usize].clone();
        let mut paths = Vec::new();
        for path in &self.paths {
            let Some(conn) = path.live.lock().unwrap().clone() else {
                continue;
            };
            if conn.close_reason().is_some() {
                continue;
            }
            let score = features(path, &conn).score(&leaf);
            paths.push((score, path.clone(), conn));
        }
        paths.sort_by_key(|p| p.0);
        paths
    }
    pub async fn open(&self, host: &str, port: u16) -> Result<Flow> {
        let until = Instant::now() + Duration::from_secs(5);
        let routes = loop {
            let notified = self.changed.notified();
            let ready = self.ranked();
            if !ready.is_empty() {
                break ready;
            }
            timeout_at(until, notified).await?;
        };
        for (_, path, conn) in routes {
            // Reserve room for health probes and stream teardown at both
            // ends. A saturated path can only redirect *new* work.
            let limit = self.stream_limit();
            if path
                .active
                .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| {
                    (n < limit).then_some(n + 1)
                })
                .is_err()
            {
                continue;
            }
            let lease = Lease(path);
            // Only retry while selecting a transport. Never replay an accepted
            // request, DNS policy refusal, or a single byte of application data.
            let Ok(Ok((mut send, mut recv))) =
                timeout(Duration::from_millis(800), conn.open_bi()).await
            else {
                continue;
            };
            let _ = send.set_priority(match self.lane {
                Lane::Dot => 4,
                Lane::Services => 3,
                Lane::Agent => 2,
                Lane::Browser => 1,
            });
            wire::write_target(&mut send, host, port).await?;
            let mut result = [1];
            timeout(Duration::from_secs(12), recv.read_exact(&mut result)).await??;
            if result != [0] {
                return Err("gateway declined connection".into());
            }
            return Ok(Flow {
                send,
                recv,
                _lease: lease,
            });
        }
        Err("no available route".into())
    }
}

#[cfg(test)]
#[path = "route_tests.rs"]
mod route_tests;

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn load_shifts_bulk_before_interactive_and_loss_costs_more() {
        let busy = Duration::from_millis(2);
        let free = Duration::from_millis(6);
        for (lane, prefer_busy) in [(Lane::Browser, false), (Lane::Dot, true)] {
            assert_eq!(
                cost(lane, busy, 6, 0, 100) < cost(lane, free, 0, 0, 100),
                prefer_busy
            );
            assert!(cost(lane, busy, 0, 3, 100) > cost(lane, free, 0, 0, 100));
        }
    }
    #[test]
    fn direct_peers_require_explicit_consent_global_ipv4_and_fixed_ports() {
        let legacy: Peer =
            serde_json::from_str(r#"{"address":"1.1.1.1","base_port":48520}"#).unwrap();
        assert!(legacy.target(Lane::ALL[0]).is_err());
        let mut explicit: Peer =
            serde_json::from_str(r#"{"address":"1.1.1.1","base_port":48520,"direct":true}"#)
                .unwrap();
        for (offset, lane) in Lane::ALL.into_iter().enumerate() {
            assert_eq!(explicit.target(lane).unwrap().port(), 48520 + offset as u16);
        }
        explicit.base_port = 443;
        assert!(explicit.target(Lane::ALL[0]).is_err());
        for ip in [
            "0.0.0.0",
            "169.254.169.254",
            "10.0.0.1",
            "127.0.0.1",
            "100.64.1.1",
            "224.0.0.1",
            "198.51.100.3",
            "2606:4700:4700::1111",
        ] {
            assert!(!valid_target(ip.parse().unwrap(), 48520, true));
        }
    }

    #[test]
    fn peers_are_explicit_and_lane_scoped() {
        let p: Peer =
            serde_json::from_str(r#"{"address":"10.4.3.2","base_port":48520,"lanes":["dot"]}"#)
                .unwrap();
        assert!(p.allowed(Lane::Dot));
        assert!(!p.allowed(Lane::Browser));
        assert_eq!(p.target(Lane::Dot).unwrap().port(), 48521);
        assert!(!private_network("0.0.0.0".parse().unwrap()));
        assert!(!private_network("1.1.1.1".parse().unwrap()));
        assert!(!private_network("::".parse().unwrap()));
    }
}
