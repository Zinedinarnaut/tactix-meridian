mod benchmark;
mod control;
mod gateway;
mod mesh;
mod optimizer;
mod proxy;
mod receipts;
mod relay;
mod shields;
mod transport;
mod wire;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Hash, Ord, PartialOrd)]
#[repr(u16)]
enum Lane {
    Browser,
    Dot,
    Agent,
    Services,
}
impl Lane {
    const ALL: [Self; 4] = [Self::Browser, Self::Dot, Self::Agent, Self::Services];
    fn name(self) -> &'static str {
        match self {
            Self::Browser => "browser",
            Self::Dot => "dot",
            Self::Agent => "agent",
            Self::Services => "services",
        }
    }
}

use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    fs::{self, OpenOptions},
    io::Write,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    sync::Arc,
};
use tokio::{net::TcpListener, task::JoinSet};

fn private_write(path: &Path, data: &Value) -> Result<()> {
    let mut out = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(path)?;
    out.write_all(&serde_json::to_vec(data)?)?;
    out.sync_all()?;
    Ok(())
}

fn provision(dir: &Path, addr: IpAddr, base: u16, direct: bool) -> Result<()> {
    transport::provision(dir)?;
    let mut peer = json!({"address":addr,"base_port":base});
    if direct {
        peer["direct"] = json!(true);
    }
    private_write(&dir.join("client/routes.json"), &json!({"peers":[peer]}))
}

async fn gateway(dir: &Path, ip: IpAddr, base: u16) -> Result<()> {
    let mut tasks = JoinSet::new();
    for lane in Lane::ALL {
        let socket = SocketAddr::new(ip, base + lane as u16);
        let server = transport::server(dir, lane, socket)?;
        tasks.spawn(gateway::run(server, lane));
    }
    // Never leave a partially active service after a listener fails.
    tasks.join_next().await.ok_or("no listeners")???;
    Err("gateway stopped".into())
}

async fn client(dir: &Path, state: &Path) -> Result<()> {
    let mut data = json!({"pid":std::process::id()});
    let mut tasks = JoinSet::new();
    let policy = control::initial(dir);
    let mut lanes = Vec::new();
    for lane in Lane::ALL {
        let routes = Arc::new(mesh::Mesh::load(dir, lane, policy.clone())?);
        lanes.push(routes.clone());
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
        data[lane.name()] = json!(listener.local_addr()?.port());
        tasks.spawn(proxy::serve(listener, lane, routes));
    }
    // A damaged tuning record must never disable the encrypted transport.
    // The adapter falls back to the stock, already verified route policy.
    let _controller = control::launch(dir, lanes, policy);
    // A closed pipe means the UI exited, even if a flow is still open.
    // A detached blocking thread doesn't hold up Tokio runtime shutdown.
    let (closed, exit) = tokio::sync::oneshot::channel();
    std::thread::spawn(move || {
        let _ = std::io::copy(&mut std::io::stdin().lock(), &mut std::io::sink());
        let _ = closed.send(());
    });
    private_write(state, &data)?;
    tokio::select! {
        _=exit=>Ok(()),
        _=tasks.join_next()=>Err("listener stopped".into()),
    }
}

#[tokio::main(flavor = "multi_thread", worker_threads = 3)]
async fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let mode = args
        .next()
        .ok_or("expected pair, gateway, relay, client or probe")?;
    let mut opts = BTreeMap::new();
    while let Some(key) = args.next() {
        if opts
            .insert(key, args.next().ok_or("missing argument")?)
            .is_some()
        {
            return Err("duplicate argument".into());
        }
    }
    if mode == "benchmark" && opts.is_empty() {
        println!("{}", serde_json::to_string(&benchmark::run())?);
        return Ok(());
    }
    // The relay never loads an identity or a client route table.
    if mode == "relay" && opts.len() == 3 {
        return relay::run(
            opts.remove("--address")
                .ok_or("expected --address")?
                .parse()?,
            opts.remove("--client")
                .ok_or("expected --client")?
                .parse()?,
            opts.remove("--exit").ok_or("expected --exit")?.parse()?,
        )
        .await;
    }
    let dir = PathBuf::from(opts.remove("--dir").ok_or("expected --dir")?);
    let meta = fs::symlink_metadata(&dir)?;
    if !meta.is_dir() || meta.permissions().mode() & 0o077 != 0 {
        return Err("private directory required".into());
    }
    match mode.as_str() {
        "probe" if opts.is_empty() => {
            println!("{}", mesh::probe::run(&dir).await?);
            Ok(())
        }
        "check-gateway" if opts.is_empty() => {
            for lane in Lane::ALL {
                transport::server_config(&dir, lane)?;
            }
            Ok(())
        }
        "status" | "optimize" | "reset" | "benchmark" | "history" | "rollback" | "inspect"
            if opts.is_empty() =>
        {
            let report = control::command(&dir, &mode).await?;
            println!("{}", serde_json::to_string(&report)?);
            Ok(())
        }
        "client" if opts.len() == 1 => {
            let state = PathBuf::from(opts.remove("--state").ok_or("expected --state")?);
            client(&dir, &state).await
        }
        "gateway" | "pair" | "pair-direct" => {
            let ip: IpAddr = opts
                .remove("--address")
                .ok_or("expected --address")?
                .parse()?;
            let port: u16 = opts.remove("--port").ok_or("expected --port")?.parse()?;
            let direct = mode == "pair-direct";
            if !opts.is_empty() || !mesh::valid_target(ip, port, direct) {
                return Err("invalid MEN address or port for this operation".into());
            }
            if mode == "gateway" {
                gateway(&dir, ip, port).await
            } else {
                provision(&dir, ip, port, direct)
            }
        }
        _ => Err("invalid operation".into()),
    }
}
