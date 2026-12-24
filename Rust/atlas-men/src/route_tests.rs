// Two independently paired loopback gateways. No public DNS or internet access.
use super::*;
use crate::private_write;
use serde_json::json;
use std::fs;

async fn serve(endpoint: Endpoint, tag: u8, requests: Arc<AtomicUsize>) {
    while let Some(incoming) = endpoint.accept().await {
        let Ok(connection) = incoming.await else {
            continue;
        };
        let requests = requests.clone();
        tokio::spawn(async move {
            while let Ok((mut tx, mut rx)) = connection.accept_bi().await {
                let requests = requests.clone();
                tokio::spawn(async move {
                    let (host, port) = wire::read_target(&mut rx).await?;
                    if port == 0 {
                        tx.write_all(&[2]).await?;
                    } else {
                        requests.fetch_add(1, Ordering::Relaxed);
                        if host == "echo.example" {
                            tx.write_all(&[0, tag]).await?;
                            let mut buf = [0; 1];
                            while rx.read_exact(&mut buf).await.is_ok() {
                                tx.write_all(&buf).await?;
                            }
                        } else {
                            tx.write_all(&[1]).await?;
                        }
                    }
                    tx.finish()?;
                    Ok::<(), Box<dyn std::error::Error + Send + Sync>>(())
                });
            }
        });
    }
}

async fn tag(flow: &mut Flow) -> Result<usize> {
    let mut buf = [0];
    flow.recv.read_exact(&mut buf).await?;
    Ok(usize::from(buf[0]))
}

#[tokio::test]
async fn paired_routes_adapt_without_replay_or_moving_streams() -> Result<()> {
    timeout(Duration::from_secs(10), async {
        let base = tempfile::tempdir()?;
        let other = base.path().join("other");
        let dir = base.path().join("client");
        let count = Arc::new(AtomicUsize::new(0));
        let mut servers = vec![];
        let mut peers = vec![];
        for (i, root) in [base.path(), &other].into_iter().enumerate() {
            transport::provision(root)?;
            let (ep, port) = loop {
                let ep =
                    transport::server(&root.join("gateway"), Lane::Agent, "127.0.0.1:0".parse()?)?;
                let port = ep.local_addr()?.port() - Lane::Agent as u16;
                if (1024..=65532).contains(&port) {
                    break (ep, port);
                }
            };
            let mut peer = json!({"address":"127.0.0.1","base_port":port,"lanes":["agent"]});
            if i > 0 {
                fs::rename(root.join("client"), dir.join("second"))?;
                peer["pair"] = json!("second");
            }
            tokio::spawn(serve(ep.clone(), i as u8, count.clone()));
            servers.push(ep);
            peers.push(peer);
        }
        private_write(&dir.join("routes.json"), &json!({"peers":peers}))?;
        assert!(Mesh::load(&dir, Lane::Browser, crate::control::initial(&dir)).is_err());
        let policy = crate::control::initial(&dir);
        let mesh = Arc::new(Mesh::load(&dir, Lane::Agent, policy.clone())?);
        while mesh.ranked().len() != 2 {
            sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(mesh.observe().await.unwrap().len(), 2);
        // Exercise the live controller with two real authenticated local peers,
        // including observation, read-back, pause and recovery. Accelerate
        // only the sampling timer. Both gateways answer the normal wire ping.
        let task = crate::control::launch_with_interval(
            &dir,
            vec![mesh.clone()],
            policy,
            Duration::from_millis(25),
        )
        .unwrap();
        loop {
            let reply = crate::control::command(&dir, "status").await?;
            if reply["observations"].as_u64().unwrap() > 1 {
                break;
            }
            sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(
            crate::control::command(&dir, "reset").await?["paused"],
            true
        );
        sleep(Duration::from_millis(40)).await;
        assert_eq!(
            crate::control::command(&dir, "status").await?["observations"],
            0
        );
        assert_eq!(
            crate::control::command(&dir, "optimize").await?["paused"],
            false
        );
        task.abort();
        let mut first = mesh.open("echo.example", 443).await?;
        let busy = tag(&mut first).await?;
        assert_eq!(mesh.paths[busy].active.load(Ordering::Relaxed), 1);
        // Simulate the other active leases on this same transport.
        mesh.paths[busy].active.fetch_add(43, Ordering::Relaxed);
        assert!(mesh.observe().await.is_none(), "saturated path was sampled");
        let mut second = mesh.open("echo.example", 443).await?;
        assert_eq!(tag(&mut second).await?, 1 - busy);
        mesh.paths[busy].active.fetch_sub(43, Ordering::Relaxed);
        assert_eq!(mesh.observe().await.unwrap().len(), 2);
        assert!(mesh.open("decline.example", 443).await.is_err());
        assert_eq!(
            count.load(Ordering::Relaxed),
            3,
            "a refusal must never be replayed"
        );
        servers[1 - busy].close(0u32.into(), b"offline");
        while mesh.ranked().len() != 1 {
            sleep(Duration::from_millis(10)).await;
        }
        let mut next = mesh.open("echo.example", 443).await?;
        assert_eq!(tag(&mut next).await?, busy);
        first.send.write_all(&[42]).await?;
        assert_eq!(tag(&mut first).await?, 42);
        drop(first);
        drop(next);
        drop(second);
        assert!(
            mesh.paths
                .iter()
                .all(|p| p.active.load(Ordering::Relaxed) == 0)
        );
        Ok::<_, Box<dyn std::error::Error + Send + Sync>>(())
    })
    .await?
}
