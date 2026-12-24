//! All endpoints are loopback. Only the client and exit have MEN credentials.
use super::forward;
use crate::{Lane, Result, transport, wire};
use quinn::{Connection, Endpoint};
use std::{
    net::{Ipv4Addr, SocketAddr},
    time::Duration,
};
use tokio::{net::UdpSocket, time::timeout};

const LOCAL: Ipv4Addr = Ipv4Addr::LOCALHOST;

async fn handshake(
    client: &Endpoint,
    relay: SocketAddr,
    exit: &Endpoint,
) -> Result<(Connection, Connection)> {
    let connect = client.connect(relay, transport::NAME)?;
    let accept = async {
        loop {
            let incoming = exit.accept().await.ok_or("closed listener")?;
            // Production Sydney requires an address validation round trip.
            if !incoming.remote_address_validated() {
                incoming.retry()?;
                continue;
            }
            return Result::Ok(incoming.await?);
        }
    };
    let (outbound, inbound) = tokio::try_join!(async { Result::Ok(connect.await?) }, accept)?;
    assert!(outbound.peer_identity().is_some() && inbound.peer_identity().is_some());
    assert_eq!(outbound.remote_address(), relay);
    Ok((outbound, inbound))
}

async fn exchange(pair: &(Connection, Connection), tag: u8) -> Result<()> {
    let mac = async {
        let (mut ping, mut pong) = pair.0.open_bi().await?;
        ping.write_all(&[0, 0, 0]).await?;
        ping.finish()?;
        assert_eq!(pong.read_to_end(1).await?, [2]);

        let (mut send, mut recv) = pair.0.open_bi().await?;
        wire::write_target(&mut send, "echo.example.org", 443).await?;
        let mut status = [1];
        recv.read_exact(&mut status).await?;
        assert_eq!(status, [0]);
        // Force many packets in both directions after both clients are live.
        let data = vec![tag; 100_000];
        send.write_all(&data).await?;
        send.finish()?;
        assert_eq!(recv.read_to_end(data.len()).await?, data);
        Result::Ok(())
    };
    let sydney = async {
        let (mut pong, mut ping) = pair.1.accept_bi().await?;
        assert_eq!(wire::read_target(&mut ping).await?, (String::new(), 0));
        pong.write_all(&[2]).await?;
        pong.finish()?;

        let (mut send, mut recv) = pair.1.accept_bi().await?;
        assert_eq!(
            wire::read_target(&mut recv).await?,
            ("echo.example.org".into(), 443)
        );
        send.write_all(&[0]).await?;
        let data = recv.read_to_end(128 * 1024).await?;
        assert_eq!(data, vec![tag; 100_000]);
        send.write_all(&data).await?;
        send.finish()?;
        Result::Ok(())
    };
    tokio::try_join!(mac, sydney)?;
    Ok(())
}

#[tokio::test]
async fn relay_preserves_authenticated_clients_and_cannot_replace_a_lost_exit() -> Result<()> {
    timeout(Duration::from_secs(10), async {
        let dir = tempfile::tempdir()?;
        transport::provision(dir.path())?;
        let lane = Lane::Browser;
        let exit = transport::server(&dir.path().join("gateway"), lane, (LOCAL, 0).into())?;
        let SocketAddr::V4(upstream) = exit.local_addr()? else {
            unreachable!()
        };
        let listener = UdpSocket::bind((LOCAL, 0)).await?;
        let relay = listener.local_addr()?;
        let worker = tokio::spawn(forward(listener, LOCAL, upstream));

        let client = || transport::client(&dir.path().join("client"), lane);
        let (a, b) = (client()?, client()?);
        let first = handshake(&a, relay, &exit).await?;
        let second = handshake(&b, relay, &exit).await?;
        assert_ne!(first.1.remote_address(), second.1.remote_address());
        tokio::try_join!(exchange(&first, 17), exchange(&second, 91))?;

        exit.close(0u32.into(), b"offline");
        first.0.closed().await;
        second.0.closed().await;
        let fresh = client()?;
        let dial = fresh.connect(relay, transport::NAME)?;
        assert!(!matches!(
            timeout(Duration::from_millis(650), dial).await,
            Ok(Ok(_))
        ));
        assert!(
            !worker.is_finished(),
            "losing the exit must not kill the relay"
        );
        worker.abort();
        Result::Ok(())
    })
    .await?
}

#[tokio::test]
async fn relay_rejects_a_source_outside_the_allowlist() -> Result<()> {
    let receiver = UdpSocket::bind((LOCAL, 0)).await?;
    let SocketAddr::V4(upstream) = receiver.local_addr()? else {
        unreachable!()
    };
    let listener = UdpSocket::bind((LOCAL, 0)).await?;
    let relay = listener.local_addr()?;
    let other = Ipv4Addr::new(127, 0, 0, 2);
    let worker = tokio::spawn(forward(listener, other, upstream));
    let sender = UdpSocket::bind((LOCAL, 0)).await?;
    sender.send_to(&[0xc0; 1200], relay).await?;
    let mut buf = [0; 1500];
    assert!(
        timeout(Duration::from_millis(300), receiver.recv_from(&mut buf))
            .await
            .is_err()
    );
    assert!(!worker.is_finished());
    worker.abort();
    Ok(())
}
