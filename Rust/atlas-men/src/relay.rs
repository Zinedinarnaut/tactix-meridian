//! Fixed four-lane UDP forwarder. Only the Mac and the exit terminate QUIC.
//! No site DNS, credentials, configurable packet destinations or TCP egress.
use crate::{Lane, Result, gateway};
use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4},
    sync::Arc,
    time::Duration,
};
use tokio::{
    net::UdpSocket,
    task::{AbortHandle, JoinSet},
    time::{Instant, interval},
};

pub(crate) const ENTRY: u16 = 48524;
pub(crate) const EXIT: u16 = 48520;
const MAX_ROUTES: usize = 16;
// MEN sends authenticated health checks every 12 seconds, even on idle lanes.
const EXPIRY: Duration = Duration::from_secs(75);

fn validate(address: Ipv4Addr, client: Ipv4Addr, exit: Ipv4Addr) -> Result<()> {
    if !address.is_private()
        || !client.is_private()
        || address == client
        || !gateway::public(IpAddr::V4(exit))
    {
        return Err(
            "relay requires distinct private entry and client addresses and a public exit".into(),
        );
    }
    Ok(())
}

pub async fn run(address: Ipv4Addr, client: Ipv4Addr, exit: Ipv4Addr) -> Result<()> {
    validate(address, client, exit)?;
    let mut tasks = JoinSet::new();
    for lane in Lane::ALL {
        let listener = UdpSocket::bind((address, ENTRY + lane as u16)).await?;
        let upstream = SocketAddrV4::new(exit, EXIT + lane as u16);
        tasks.spawn(forward(listener, client, upstream));
    }
    tasks.join_next().await.ok_or("no relay lanes")???;
    Err("relay stopped".into())
}

struct Mapping {
    upstream: Arc<UdpSocket>,
    reader: AbortHandle,
    last_request: Instant,
}

impl Drop for Mapping {
    fn drop(&mut self) {
        self.reader.abort();
    }
}

async fn forward(listener: UdpSocket, client: Ipv4Addr, exit: SocketAddrV4) -> Result<()> {
    let bind = listener.local_addr()?.ip();
    let listener = Arc::new(listener);
    let mut routes = HashMap::<u16, Mapping>::new();
    let mut readers = JoinSet::new();
    let mut sweep = interval(Duration::from_secs(10));
    let mut buf = vec![0u8; 65536];
    loop {
        tokio::select! {
            Some(_) = readers.join_next() => (),
            _ = sweep.tick() => routes.retain(|_, r| !r.reader.is_finished() && r.last_request.elapsed() < EXPIRY),
            packet = listener.recv_from(&mut buf) => {
                let (len, source) = packet?;
                let SocketAddr::V4(source) = source else { continue };
                if *source.ip() != client || source.port() < 1024 || len == 0 {
                    continue;
                }
                let port = source.port();
                if let Some(r) = routes.get(&port)
                    && r.reader.is_finished() {
                    routes.remove(&port);
                }
                // UDP source ports must stay stable across QUIC Retry. An
                // overlapping client (e.g. a diagnostic) gets its own map.
                if !routes.contains_key(&port) && routes.len() >= MAX_ROUTES {
                    continue;
                }
                if let std::collections::hash_map::Entry::Vacant(slot) = routes.entry(port) {
                    // Only allocate for a possible QUIC Initial datagram.
                    if len < 1200 || buf[0] & 0x80 == 0 { continue; }
                    let Ok(socket) = UdpSocket::bind((bind, 0)).await else { continue };
                    if socket.connect(exit).await.is_err() { continue; }
                    let upstream = Arc::new(socket);
                    let input = upstream.clone();
                    let output = listener.clone();
                    let reader = readers.spawn(async move {
                        let mut data = vec![0u8; 65536];
                        // Connected UDP only receives replies from this lane's
                        // configured exit. A dead exit never changes the target.
                        while let Ok(n) = input.recv(&mut data).await {
                            if output.send_to(&data[..n], source).await.is_err() { break; }
                        }
                    });
                    slot.insert(Mapping { upstream, reader, last_request: Instant::now() });
                }
                if let Some(route) = routes.get_mut(&port) {
                    route.last_request = Instant::now();
                    if route.upstream.send(&buf[..len]).await.is_err() {
                        routes.remove(&port);
                    }
                }
            }
        }
    }
}

#[cfg(test)]
#[path = "relay_tests.rs"]
mod tests;

#[test]
fn only_an_explicit_local_client_and_public_exit() {
    let entry = Ipv4Addr::new(192, 168, 1, 20);
    let client = Ipv4Addr::new(192, 168, 1, 21);
    let exit = Ipv4Addr::new(1, 1, 1, 1);
    assert!(validate(entry, client, exit).is_ok());
    for args in [
        (entry, entry, exit),
        (exit, client, exit),
        (entry, exit, exit),
        (entry, client, entry),
        (entry, client, Ipv4Addr::LOCALHOST),
        (entry, client, Ipv4Addr::new(169, 254, 169, 254)),
        (Ipv4Addr::UNSPECIFIED, client, exit),
    ] {
        assert!(validate(args.0, args.1, args.2).is_err());
    }
}
