//! One authenticated connection carries independently back-pressured streams.
//! Destination checks live here, even when the client has already checked them.
use crate::{Lane, Result, wire};
use quinn::{Connection, Endpoint, RecvStream, SendStream};
use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr, ToSocketAddrs},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    net::TcpStream,
    sync::Semaphore,
    task::JoinSet,
    time::{Instant, sleep_until, timeout},
};

const HANDSHAKE: Duration = Duration::from_secs(6);
const SETUP: Duration = Duration::from_secs(10);
const IDLE: Duration = Duration::from_secs(120);
const PER_ADDRESS: Duration = Duration::from_secs(2);

pub async fn run(endpoint: Endpoint, lane: Lane) -> Result<()> {
    let limit = if lane == Lane::Browser { 160 } else { 48 };
    let streams = Arc::new(Semaphore::new(limit));
    let mut peers = JoinSet::new();
    loop {
        tokio::select! {
            Some(_) = peers.join_next() => (),
            incoming = endpoint.accept() => {
                let Some(incoming) = incoming else { break };
                if !incoming.remote_address_validated() {
                    let _ = incoming.retry();
                    continue;
                }
                if peers.len() >= 8 {
                    incoming.refuse();
                    continue;
                }
                let streams = streams.clone();
                peers.spawn(async move {
                    // No early data. The lane's TLS configuration authenticates
                    // the paired client before accepting any routing requests.
                    if let Ok(Ok(conn)) = timeout(HANDSHAKE, incoming).await
                        && conn.peer_identity().is_some()
                    {
                        serve_peer(conn, lane, streams).await;
                    }
                });
            }
        }
    }
    Ok(())
}

async fn serve_peer(conn: Connection, lane: Lane, streams: Arc<Semaphore>) {
    let mut active = JoinSet::new();
    loop {
        tokio::select! {
            Some(_) = active.join_next() => (),
            next = conn.accept_bi() => {
                let Ok((mut send, recv)) = next else { break };
                let Ok(permit) = streams.clone().try_acquire_owned() else {
                    let _ = send.reset(1u32.into());
                    continue;
                };
                active.spawn(async move {
                    let _permit = permit;
                    // Errors are stream-local. Never log destinations or content.
                    let _ = handle(send, recv, lane).await;
                });
            }
        }
    }
}

fn status_request(host: &str, port: u16, lane: Lane) -> bool {
    lane == Lane::Services && host == wire::STATUS && port == 0
}

// The paired services connection is authenticated before this operation.
// The gateway cannot supply a query or read any database credentials.
async fn local_timings() -> Result<Vec<u8>> {
    let mut data = Vec::new();
    let socket = tokio::net::UnixStream::connect("/run/atlas-status.sock").await?;
    socket.take(257).read_to_end(&mut data).await?;
    timings(&data)
}

fn timings(data: &[u8]) -> Result<Vec<u8>> {
    if data.len() > 256 {
        return Err("oversized status response".into());
    }
    let value: serde_json::Value = serde_json::from_slice(data)?;
    let mut result = serde_json::json!({});
    for key in ["redis_ms", "db_ms"] {
        let ms = value.get(key).ok_or("missing timing")?;
        if !ms.is_null() && !ms.as_f64().is_some_and(|v| (0.0..=1500.0).contains(&v)) {
            return Err("invalid timing".into());
        }
        result[key] = ms.clone();
    }
    Ok(serde_json::to_vec(&result)?)
}

async fn handle(mut send: SendStream, mut recv: RecvStream, lane: Lane) -> Result<()> {
    let deadline = Instant::now() + SETUP;
    let (host, port) = timeout(SETUP, wire::read_target(&mut recv)).await??;
    if status_request(&host, port, lane) && std::env::var("ATLAS_MEN_STATUS").as_deref() == Ok("1")
    {
        let reply = timeout(Duration::from_millis(1300), local_timings()).await??;
        timeout(PER_ADDRESS, send.write_all(&reply)).await??;
        send.finish()?;
        return Ok(());
    }
    let open = async {
        if host.is_empty() && port == 0 {
            return Ok(None);
        }
        connect(host, port, lane).await.map(Some)
    };
    let status = match tokio::time::timeout_at(deadline, open).await {
        Ok(Ok(Some(tcp))) => {
            timeout(PER_ADDRESS, send.write_all(&[0])).await??;
            return relay(tcp, send, recv).await;
        }
        Ok(Ok(None)) => 2, // Authenticated health probe, no upstream socket.
        _ => 1,
    };
    timeout(PER_ADDRESS, send.write_all(&[status])).await??;
    send.finish()?;
    Ok(())
}

pub fn valid_target(host: &str, port: u16, lane: Lane) -> bool {
    if !(port == 443 || (port == 80 && lane == Lane::Browser)) {
        return false;
    }
    if let Ok(addr) = host.parse::<Ipv4Addr>() {
        return public(IpAddr::V4(addr));
    }
    if host.len() > 253 || !host.contains('.') {
        return false;
    }
    let name = host.to_ascii_lowercase();
    let mut labels = name.split('.');
    let suffix = labels.next_back().unwrap_or_default();
    let valid_label = |s: &str| {
        (1..=63).contains(&s.len())
            && !s.starts_with('-')
            && !s.ends_with('-')
            && s.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
    };
    valid_label(suffix)
        && suffix.len() >= 2
        && (suffix.bytes().all(|b| b.is_ascii_alphabetic()) || suffix.starts_with("xn--"))
        && !matches!(
            suffix,
            "localhost"
                | "local"
                | "lan"
                | "localdomain"
                | "home"
                | "internal"
                | "test"
                | "invalid"
                | "example"
                | "onion"
                | "arpa"
                | "alt"
        )
        && labels.all(valid_label)
}

// Conservative subset of global unicast. Exclude special-purpose allocations
// (IANA IPv4/IPv6 Special-Purpose Address Registries), including transition
// prefixes and IPv4-mapped IPv6, even when mixed with a valid answer.
pub(crate) fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => !matches!(
            ip.octets(),
            [0 | 10 | 127 | 224..=255, ..]
                | [100, 64..=127, ..]
                | [169, 254, ..]
                | [172, 16..=31, ..]
                | [192, 168, ..]
                | [192, 0, 0 | 2, _]
                | [192, 31, 196, _]
                | [192, 52, 193, _]
                | [192, 88, 99, _]
                | [192, 175, 48, _]
                | [198, 18 | 19, ..]
                | [198, 51, 100, _]
                | [203, 0, 113, _]
        ),
        IpAddr::V6(ip) => {
            let [a, b, c, ..] = ip.segments();
            (0x2000..=0x3fff).contains(&a)
                && !matches!(
                    (a, b, c),
                    (0x2001, 0..=0x1ff | 0xdb8, _)
                        | (0x2002, _, _)
                        | (0x2620, 0x4f, 0x8000)
                        | (0x3fff, 0..=0xfff, _)
                )
        }
    }
}

fn pin(answers: impl IntoIterator<Item = SocketAddr>) -> Result<Vec<SocketAddr>> {
    let mut pinned = Vec::new();
    for addr in answers {
        if !public(addr.ip()) {
            return Err("non-public DNS answer".into());
        }
        if pinned.len() < 64 && !pinned.contains(&addr) {
            pinned.push(addr);
        }
    }
    if pinned.is_empty() {
        return Err("empty DNS answer".into());
    }
    pinned.sort_by_key(SocketAddr::is_ipv6);
    // Keep a dual-stack fallback within the first three connection attempts.
    if let Some(index) = pinned.iter().position(SocketAddr::is_ipv6)
        && index > 1
    {
        pinned[1..=index].rotate_right(1);
    }
    Ok(pinned)
}

async fn connect(host: String, port: u16, lane: Lane) -> Result<TcpStream> {
    if !valid_target(&host, port, lane) {
        return Err("destination rejected".into());
    }
    let addresses = if let Ok(ip) = host.parse::<Ipv4Addr>() {
        vec![SocketAddr::from((ip, port))]
    } else {
        // Timeout cannot stop an in-flight system resolver. Keep its permit
        // inside the blocking task so abandoned lookups remain bounded.
        static RESOLVERS: Semaphore = Semaphore::const_new(24);
        let permit = RESOLVERS.acquire().await?;
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let fqdn = format!("{host}.");
            pin((fqdn.as_str(), port).to_socket_addrs()?)
        })
        .await??
    };
    for addr in addresses.into_iter().take(3) {
        // Never re-resolve the name between validation and connect.
        if let Ok(Ok(stream)) = timeout(PER_ADDRESS, TcpStream::connect(addr)).await {
            return Ok(stream);
        }
    }
    Err("destination unavailable".into())
}

pub async fn relay(mut tcp: TcpStream, mut send: SendStream, mut recv: RecvStream) -> Result<()> {
    tcp.set_nodelay(true)?;
    let (reader, writer) = tcp.split();
    let result = pump(reader, writer, &mut recv, &mut send, IDLE).await;
    if result.is_err() {
        let _ = send.reset(1u32.into());
        let _ = recv.stop(1u32.into());
    }
    result
}

async fn pump(
    a_in: impl AsyncRead + Unpin,
    a_out: impl AsyncWrite + Unpin,
    b_in: impl AsyncRead + Unpin,
    b_out: impl AsyncWrite + Unpin,
    idle: Duration,
) -> Result<()> {
    let start = Instant::now();
    let activity = AtomicU64::new(0);
    let touch = || activity.store(start.elapsed().as_millis() as u64, Ordering::Relaxed);
    let transfer = async {
        tokio::try_join!(copy(a_in, b_out, touch), copy(b_in, a_out, touch))?;
        Ok(())
    };
    // Either direction can keep the link alive during a long one-way transfer.
    // The idle timer wakes at most once per idle interval, not per packet.
    let expiry = async {
        let mut deadline = start + idle;
        loop {
            sleep_until(deadline).await;
            deadline = start + Duration::from_millis(activity.load(Ordering::Relaxed)) + idle;
            if deadline <= Instant::now() {
                return Err("idle stream".into());
            }
        }
    };
    tokio::select! {
        result = transfer => result,
        result = expiry => result,
    }
}

async fn copy(
    mut reader: impl AsyncRead + Unpin,
    mut writer: impl AsyncWrite + Unpin,
    touch: impl Fn(),
) -> std::io::Result<()> {
    let mut buffer = vec![0u8; 32 * 1024];
    loop {
        let n = reader.read(&mut buffer).await?;
        if n == 0 {
            // FIN on this half only. The peer can still send its response.
            return writer.shutdown().await;
        }
        let mut remaining = &buffer[..n];
        while !remaining.is_empty() {
            let n = writer.write(remaining).await?;
            if n == 0 {
                return Err(std::io::ErrorKind::WriteZero.into());
            }
            remaining = &remaining[n..];
            touch();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{duplex, split};

    #[test]
    fn status_only_accepts_reserved_services_request_and_returns_timings() -> Result<()> {
        for lane in Lane::ALL {
            assert_eq!(
                status_request(wire::STATUS, 0, lane),
                lane == Lane::Services
            );
            assert!(!valid_target(wire::STATUS, 0, lane));
            assert!(!status_request(wire::STATUS, 443, lane));
            assert!(!status_request("other.invalid", 0, lane));
        }
        let report = timings(br#"{"redis_ms":0.12,"db_ms":null,"extra":"ignore"}"#)?;
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&report)?,
            serde_json::json!({"redis_ms":0.12,"db_ms":null})
        );
        assert!(timings(br#"{"db_ms":false,"redis_ms":-5}"#).is_err());
        assert!(timings(&[0; 257]).is_err());
        assert!(timings(b"{}").is_err());
        Ok(())
    }

    #[test]
    fn lane_policy_and_host_syntax() {
        for lane in Lane::ALL {
            assert_eq!(valid_target("example.com", 80, lane), lane == Lane::Browser);
            assert!(valid_target("API.Example.com", 443, lane));
            assert!(valid_target("1.1.1.1", 443, lane));
            assert!(!valid_target("example.org", 22, lane));
            assert!(!valid_target("example.org", 8443, lane));
        }
        for host in [
            "",
            "localhost",
            "host.local",
            "host.LoCalHost",
            "router.home.arpa",
            "a..org",
            ".com",
            "a.org.",
            "bad-.com",
            "-bad.org",
            "a:b.net",
            "a/b.net",
            "127.1",
            "0177.0.0.1",
            "0x7f.0x01",
            "2130706433",
            "127.0.0.1",
            "[::1]",
            "example.com@evil.org",
            "a.org\r\nb.org",
            "a.\0org",
            "münchen.com",
        ] {
            assert!(!valid_target(host, 443, Lane::Browser), "{host:?}");
        }
        assert!(!valid_target(
            &format!("{}.com", "a".repeat(64)),
            443,
            Lane::Browser
        ));
    }

    #[test]
    fn all_answers_must_be_public() {
        let addr = |s: &str| SocketAddr::new(s.parse().unwrap(), 443);
        let good = addr("1.1.1.1");
        let v6 = addr("2606:4700:4700::1111");
        assert_eq!(pin([v6, good, good]).unwrap(), vec![good, v6]);
        assert_eq!(pin([v6]).unwrap(), vec![v6]);
        assert_eq!(
            pin([good, addr("8.8.8.8"), addr("8.8.4.4"), v6]).unwrap()[1],
            v6
        );
        assert!(!valid_target("2606:4700:4700::1111", 443, Lane::Dot));
        assert!(pin([]).is_err());
        for ip in [
            "0.0.0.0",
            "10.0.0.1",
            "100.64.0.1",
            "127.0.0.1",
            "169.254.169.254",
            "172.31.255.255",
            "192.0.0.1",
            "192.0.2.1",
            "192.88.99.1",
            "192.168.0.1",
            "198.18.0.1",
            "198.51.100.1",
            "203.0.113.1",
            "224.0.0.1",
            "255.255.255.255",
            "::",
            "::1",
            "fc00::1",
            "fe80::1",
            "ff02::1",
            "::ffff:10.0.0.1",
            "::ffff:1.1.1.1",
            "64:ff9b::a00:1",
            "2001::1",
            "2001:2::1",
            "2001:db8::1",
            "2002:7f00:1::1",
            "2620:4f:8000::1",
            "3fff::1",
        ] {
            assert!(pin([good, v6, addr(ip)]).is_err(), "{ip}");
        }
    }

    #[tokio::test]
    async fn authenticated_rejections_leave_other_streams_usable() -> Result<()> {
        use crate::transport;
        let pair = tempfile::tempdir()?;
        transport::provision(pair.path())?;
        let lane = Lane::Dot;
        let endpoint =
            transport::server(&pair.path().join("gateway"), lane, "127.0.0.1:0".parse()?)?;
        let client = transport::client(&pair.path().join("client"), lane)?;
        let worker = tokio::spawn(run(endpoint.clone(), lane));
        timeout(Duration::from_secs(4), async {
            let conn = client
                .connect(endpoint.local_addr()?, transport::NAME)?
                .await?;
            for (host, port) in [("127.0.0.1", 443), ("127.0.0.2", 80), ("localhost", 443)] {
                let (mut send, mut recv) = conn.open_bi().await?;
                wire::write_target(&mut send, host, port).await?;
                send.finish()?;
                assert_eq!(recv.read_to_end(1).await?, [1]);
            }
            endpoint.close(0u32.into(), b"");
            worker.await??;
            Result::Ok(())
        })
        .await?
    }

    #[tokio::test]
    async fn half_close_still_delivers_a_large_response() {
        let (mut client, a) = duplex(256);
        let (mut service, b) = duplex(256);
        let (a_in, a_out) = split(a);
        let (b_in, b_out) = split(b);
        let work = async {
            let network = pump(a_in, a_out, b_in, b_out, IDLE);
            let user = async {
                client.write_all(b"test").await.unwrap();
                client.shutdown().await.unwrap();
                let mut reply = Vec::new();
                client.read_to_end(&mut reply).await.unwrap();
                assert_eq!(reply, vec![42u8; 100_000]);
            };
            let worker = async {
                let mut req = Vec::new();
                service.read_to_end(&mut req).await.unwrap();
                assert_eq!(req, b"test");
                service.write_all(&vec![42u8; 100_000]).await.unwrap();
                service.shutdown().await.unwrap();
            };
            let (result, (), ()) = tokio::join!(network, user, worker);
            result.unwrap();
        };
        timeout(Duration::from_secs(3), work).await.unwrap();
    }

    #[tokio::test]
    async fn idle_peer_releases_both_halves() {
        let (_client, a) = duplex(8);
        let (_service, b) = duplex(8);
        let (a_in, a_out) = split(a);
        let (b_in, b_out) = split(b);
        let result = pump(a_in, a_out, b_in, b_out, Duration::from_millis(10)).await;
        assert!(result.is_err());
    }
}
