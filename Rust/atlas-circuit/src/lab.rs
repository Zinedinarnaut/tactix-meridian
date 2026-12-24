//! Native controller for Atlas's local, synthetic circuit check. The app can
//! request operations on the inherited pipes only. No URL or port is accepted.
use std::collections::HashSet;
use std::io::{self, BufRead, Read, Write};
use std::process::Stdio;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::process::{Child, Command};
use tokio::time::timeout;

use crate::{CONFIG_LIMIT, HOPS, LOCAL, Result, invalid, port, socks};

const DEADLINE: Duration = Duration::from_secs(8);
const QUIET: Duration = Duration::from_millis(150);

struct Node {
    role: &'static str,
    child: Child,
    port: u16,
    pins: Vec<String>,
}

impl Node {
    async fn start(role: &'static str) -> Result<Self> {
        let mut child = Command::new(std::env::current_exe()?)
            .arg(role)
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()?;
        let hello = Self::read(&mut child).await?;
        let mut fields = hello.split_ascii_whitespace();
        if fields.next() != Some("HELLO") || fields.next() != Some(role) {
            return Err(invalid("unexpected worker"));
        }
        let port = port(fields.next().unwrap_or_default())?;
        let pins: Vec<_> = fields.map(str::to_owned).collect();
        let count = if role == "gateway" { HOPS.len() } else { 1 };
        if pins.len() != count
            || pins
                .iter()
                .any(|p| !p.bytes().all(|b| b.is_ascii_hexdigit()))
        {
            return Err(invalid("unexpected worker identity"));
        }
        Ok(Self {
            role,
            child,
            port,
            pins,
        })
    }

    async fn read(child: &mut Child) -> Result<String> {
        let output = child.stdout.as_mut().ok_or_else(|| invalid("no output"))?;
        let mut line = String::new();
        BufReader::new(output.take(CONFIG_LIMIT))
            .read_line(&mut line)
            .await?;
        if !line.ends_with('\n') || !line.is_ascii() {
            return Err(invalid("missing worker response"));
        }
        Ok(line)
    }

    async fn route(&mut self, next: u16, pins: &str) -> Result<()> {
        let input = self
            .child
            .stdin
            .as_mut()
            .ok_or_else(|| invalid("no input"))?;
        input
            .write_all(format!("ROUTE {next} {pins}\n").as_bytes())
            .await?;
        if Self::read(&mut self.child).await? != format!("READY {}\n", self.role) {
            return Err(invalid("worker not ready"));
        }
        Ok(())
    }

    fn running(&mut self) -> io::Result<bool> {
        Ok(self.child.try_wait()?.is_none())
    }

    async fn stop(&mut self) -> io::Result<()> {
        self.child.stdin.take();
        match timeout(Duration::from_millis(500), self.child.wait()).await {
            Ok(status) => status.map(|_| ()),
            Err(_) => self.child.kill().await,
        }
    }
}

struct Circuit {
    gateway: Node,
    relays: [Node; 3],
    origin: TcpListener,
    paused: bool,
}

impl Circuit {
    async fn build() -> Result<Self> {
        let origin = TcpListener::bind((LOCAL, 0)).await?;
        let destination = origin.local_addr()?.port();
        let (mut gateway, entry, middle, exit) = tokio::try_join!(
            Node::start("gateway"),
            Node::start(HOPS[0]),
            Node::start(HOPS[1]),
            Node::start(HOPS[2])
        )?;
        let mut relays = [entry, middle, exit];
        let servers = relays.each_ref().map(|r| r.pins[0].clone());
        if servers
            .iter()
            .chain(&gateway.pins)
            .collect::<HashSet<_>>()
            .len()
            != 6
        {
            return Err(invalid("duplicate peer identity"));
        }
        let mut next = destination;
        for (relay, client) in relays.iter_mut().zip(&gateway.pins).rev() {
            relay.route(next, client).await?;
            next = relay.port;
        }
        gateway
            .route(next, &format!("{destination} {}", servers.join(" ")))
            .await?;
        Ok(Self {
            gateway,
            relays,
            origin,
            paused: false,
        })
    }

    async fn stop(&mut self) -> Result<()> {
        let [entry, middle, exit] = &mut self.relays;
        let (a, b, c, d) = tokio::join!(
            self.gateway.stop(),
            entry.stop(),
            middle.stop(),
            exit.stop()
        );
        a.and(b).and(c).and(d)?;
        Ok(())
    }

    fn running(&mut self) -> io::Result<[bool; 4]> {
        let [entry, middle, exit] = &mut self.relays;
        Ok([
            self.gateway.running()?,
            entry.running()?,
            middle.running()?,
            exit.running()?,
        ])
    }

    async fn probe(&mut self) -> Value {
        let started = Instant::now();
        let mut hits = 0;
        let result = timeout(DEADLINE, self.exchange(&mut hits)).await;
        let elapsed = started.elapsed().as_micros() as f64 / 1000.0;
        let expected = [true, true, !self.paused, true];
        let status = match result {
            // Exclude the observation interval from the elapsed time. A
            // rejection only counts if the destination saw no connection.
            Ok(Ok(false))
                if self.paused
                    && timeout(QUIET, self.origin.accept()).await.is_err()
                    && self.running().ok() == Some(expected) =>
            {
                "blocked"
            }
            Ok(Ok(true)) if !self.paused && self.running().ok() == Some(expected) => "passed",
            _ => "error",
        };
        json!({"status": status, "elapsedMs": elapsed, "originHits": hits})
    }

    // Use a real SOCKS client, a real TCP origin and the same strict worker
    // protocol as the Chromium fixture. Only the generated request is served.
    async fn exchange(&self, hits: &mut u32) -> Result<bool> {
        let port = self.origin.local_addr()?.port();
        let mut client = TcpStream::connect((LOCAL, self.gateway.port)).await?;
        client.write_all(&[5, 1, 0]).await?;
        expect(&mut client, &[5, 0]).await?;
        let mut connect = vec![5, 1, 0, 3, socks::ORIGIN.len() as u8];
        connect.extend_from_slice(socks::ORIGIN);
        connect.extend_from_slice(&port.to_be_bytes());
        client.write_all(&connect).await?;
        let mut reply = [0; 10];
        client.read_exact(&mut reply).await?;
        if reply == [5, 1, 0, 1, 0, 0, 0, 0, 0, 0] {
            return Ok(false);
        }
        if reply != [5, 0, 0, 1, 0, 0, 0, 0, 0, 0] {
            return Err(invalid("unexpected gateway response"));
        }
        let host = std::str::from_utf8(socks::ORIGIN)?;
        let request =
            format!("GET /check HTTP/1.1\r\nHost: {host}:{port}\r\nConnection: close\r\n\r\n");
        client.write_all(request.as_bytes()).await?;
        let (mut site, _) = self.origin.accept().await?;
        expect(&mut site, request.as_bytes()).await?;
        *hits += 1;
        // Fresh response on every probe, never included in the UI state.
        let mut marker = [0; 32];
        rustls::crypto::aws_lc_rs::default_provider()
            .secure_random
            .fill(&mut marker)
            .map_err(|_| invalid("unavailable random source"))?;
        let mut body =
            b"HTTP/1.1 200 OK\r\nContent-Length: 32\r\nConnection: close\r\n\r\n".to_vec();
        body.extend_from_slice(&marker);
        site.write_all(&body).await?;
        site.shutdown().await?;
        expect(&mut client, &body).await?;
        Ok(true)
    }

    fn send(&mut self, generation: u64, result: &Value) -> Result<()> {
        let [gateway, entry, middle, exit] = self.running()?;
        let data = json!({
            "generation": generation,
            "running": {"gateway": gateway, "entry": entry, "middle": middle, "exit": exit},
            "result": result,
        });
        let mut output = io::stdout().lock();
        writeln!(output, "{data}")?;
        output.flush()?;
        Ok(())
    }
}

async fn expect(stream: &mut TcpStream, expected: &[u8]) -> Result<()> {
    let mut data = vec![0; expected.len()];
    stream.read_exact(&mut data).await?;
    if data != expected {
        return Err(invalid("incorrect probe response"));
    }
    Ok(())
}

pub async fn run() -> Result<()> {
    let mut circuit = timeout(DEADLINE, Circuit::build()).await??;
    let mut generation = 1_u64;
    let mut result = Value::Null;
    let control = async {
        loop {
            circuit.send(generation, &result)?;
            // No work is scheduled on this process between UI requests. The
            // four independent workers own the live network and lifetime pipes.
            let mut command = String::new();
            let length = io::stdin().lock().take(16).read_line(&mut command)?;
            if length == 0 || command == "quit\n" {
                return Ok(());
            }
            match command.as_str() {
                "state\n" => (),
                "probe\n" => result = circuit.probe().await,
                "pause\n" => {
                    circuit.relays[1].stop().await?;
                    circuit.paused = true;
                    result = Value::Null;
                }
                "rebuild\n" => {
                    let replacement = timeout(DEADLINE, Circuit::build()).await??;
                    circuit.stop().await?;
                    circuit = replacement;
                    generation += 1;
                    result = Value::Null;
                }
                _ => return Err(invalid("unknown lab command")),
            }
        }
    }
    .await;
    circuit.stop().await?;
    control
}
