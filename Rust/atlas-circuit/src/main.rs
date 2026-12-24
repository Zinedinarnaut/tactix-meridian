#![forbid(unsafe_code)]

mod identity;
mod lab;
mod socks;

use std::io::{self, BufRead, Read, Write};
use std::net::Ipv4Addr;
use std::sync::Arc;
use std::time::Duration;

use identity::{HOPS, Hop, Identity, OPENED, RelayTls};
use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt, copy_bidirectional};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Semaphore, oneshot};
use tokio::time::timeout;

type Error = Box<dyn std::error::Error + Send + Sync>;
type Result<T> = std::result::Result<T, Error>;

const LOCAL: Ipv4Addr = Ipv4Addr::LOCALHOST;
const OPEN_TIME: Duration = Duration::from_secs(5);
const LIFETIME: Duration = Duration::from_secs(60);
const MAX_STREAMS: usize = 24;
const CONFIG_LIMIT: u64 = 16 * 1024;

fn invalid(message: &'static str) -> Error {
    io::Error::new(io::ErrorKind::InvalidData, message).into()
}

fn port(value: &str) -> Result<u16> {
    value
        .parse::<u16>()
        .ok()
        .filter(|v| *v >= 1024)
        .ok_or_else(|| invalid("invalid lab port"))
}

struct Gateway {
    entry: u16,
    origin: u16,
    hops: [Hop; 3],
}

impl Gateway {
    async fn open(&self) -> Result<impl AsyncRead + AsyncWrite + Unpin + use<>> {
        // No relay has a list of the whole route. Only the gateway dials
        // the entry and then extends TLS through each previous layer.
        let socket = TcpStream::connect((LOCAL, self.entry)).await?;
        socket.set_nodelay(true)?;
        let entry = self.hops[0].extend(socket).await?;
        let middle = self.hops[1].extend(entry).await?;
        self.hops[2].extend(middle).await
    }

    async fn forward(&self, mut browser: TcpStream) -> Result<()> {
        timeout(OPEN_TIME, socks::request(&mut browser, self.origin)).await??;
        let Ok(Ok(mut circuit)) = timeout(OPEN_TIME, self.open()).await else {
            // A failed circuit is a failed request. There is no direct route.
            socks::reply(&mut browser, 1).await?;
            return Ok(());
        };
        socks::reply(&mut browser, 0).await?;
        copy_bidirectional(&mut browser, &mut circuit).await?;
        Ok(())
    }
}

struct Relay {
    next: u16,
    tls: RelayTls,
}

impl Relay {
    async fn forward(&self, socket: TcpStream) -> Result<()> {
        let mut upstream = timeout(OPEN_TIME, self.tls.acceptor.accept(socket)).await??;
        self.tls.check(&upstream)?;
        // The next port is fixed by the local controller before serving.
        // The data stream cannot supply a destination or issue a route change.
        let mut downstream = timeout(OPEN_TIME, TcpStream::connect((LOCAL, self.next))).await??;
        downstream.set_nodelay(true)?;
        upstream.write_all(&[OPENED]).await?;
        upstream.flush().await?;
        copy_bidirectional(&mut upstream, &mut downstream).await?;
        Ok(())
    }
}

enum Worker {
    Gateway(Box<Gateway>),
    Relay(Relay),
}

impl Worker {
    fn configure(role: &str, local_port: u16) -> Result<Self> {
        let gateway = role == "gateway";
        let identities = if gateway {
            HOPS.iter()
                .map(|r| Identity::generate(r, true))
                .collect::<Result<Vec<_>>>()?
        } else if HOPS.contains(&role) {
            vec![Identity::generate(role, false)?]
        } else {
            return Err(invalid("unknown worker"));
        };
        let public = identities
            .iter()
            .map(Identity::public_hex)
            .collect::<Vec<_>>()
            .join(" ");
        println!("HELLO {role} {local_port} {public}");
        io::stdout().flush()?;
        let mut config = String::new();
        io::stdin()
            .lock()
            .take(CONFIG_LIMIT)
            .read_line(&mut config)?;
        if !config.ends_with('\n') || !config.is_ascii() {
            return Err(invalid("invalid route"));
        }
        let fields: Vec<_> = config.split_ascii_whitespace().collect();
        let mut ids = identities.into_iter();
        match fields.as_slice() {
            ["ROUTE", first, origin, a, b, c] if gateway => {
                let (entry, origin) = (port(first)?, port(origin)?);
                if entry == origin
                    || [entry, origin].contains(&local_port)
                    || a == b
                    || a == c
                    || b == c
                {
                    return Err(invalid("route collision"));
                }
                let mut hop = |i, pin| {
                    ids.next()
                        .ok_or_else(|| invalid("missing identity"))?
                        .client(HOPS[i], pin)
                };
                Ok(Self::Gateway(Box::new(Gateway {
                    entry,
                    origin,
                    hops: [hop(0, a)?, hop(1, b)?, hop(2, c)?],
                })))
            }
            ["ROUTE", address, client] if !gateway => {
                let next = port(address)?;
                if next == local_port {
                    return Err(invalid("recursive route"));
                }
                let tls = ids
                    .next()
                    .ok_or_else(|| invalid("missing identity"))?
                    .server(client)?;
                Ok(Self::Relay(Relay { next, tls }))
            }
            _ => Err(invalid("invalid controller request")),
        }
    }

    async fn handle(&self, socket: TcpStream) -> Result<()> {
        socket.set_nodelay(true)?;
        match self {
            Self::Gateway(g) => g.forward(socket).await,
            Self::Relay(r) => r.forward(socket).await,
        }
    }
}

async fn run() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let role = args.next().ok_or_else(|| invalid("missing role"))?;
    if args.next().is_some() {
        return Err(invalid("unexpected arguments"));
    }
    if role == "lab" {
        return lab::run().await;
    }
    let listener = TcpListener::bind((LOCAL, 0)).await?;
    let worker = Arc::new(Worker::configure(&role, listener.local_addr()?.port())?);
    let slots = Arc::new(Semaphore::new(MAX_STREAMS));
    // A dedicated pipe is our lifetime lease. Parent exit, invalid additional
    // commands and normal shutdown all tear down the listener and live streams.
    let (dead, mut closed) = oneshot::channel();
    std::thread::spawn(move || {
        let _ = io::stdin().lock().read(&mut [0_u8; 1]);
        let _ = dead.send(());
    });
    println!("READY {role}");
    io::stdout().flush()?;
    loop {
        tokio::select! {
            _ = &mut closed => return Ok(()),
            accepted = listener.accept() => {
                let (socket, _) = accepted?;
                let Ok(slot) = slots.clone().try_acquire_owned() else { continue };
                let worker = worker.clone();
                tokio::spawn(async move {
                    let _slot = slot;
                    // Do not log request bytes, targets or connection metadata.
                    let _ = timeout(LIFETIME, worker.handle(socket)).await;
                });
            }
        }
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> std::process::ExitCode {
    if run().await.is_err() {
        eprintln!("Meridian circuit worker could not start or continue");
        return std::process::ExitCode::FAILURE;
    }
    std::process::ExitCode::SUCCESS
}
