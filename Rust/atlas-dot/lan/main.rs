//! One fixed, local CONNECT route to this machine's Tailscale HTTPS listener.
//! The client keeps TLS validation, WebSocket authentication and session keys.
//! Build with rustc --edition 2021 -O main.rs -o atlas-dot-lan.
use std::{
    env,
    io::{self, Read, Write},
    net::{Ipv4Addr, Shutdown, SocketAddr, SocketAddrV4, TcpListener, TcpStream},
    process::ExitCode,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};

const CLIENTS: usize = 12;
const HEADER_TIMEOUT: Duration = Duration::from_secs(4);
const WRITE_TIMEOUT: Duration = Duration::from_secs(15);
const IDLE: Duration = Duration::from_secs(180);

struct Route {
    bind: SocketAddrV4,
    host: String,
    target: SocketAddrV4,
}

impl Route {
    fn parse(mut args: impl Iterator<Item = String>) -> Option<Self> {
        let bind = args.next()?.parse::<SocketAddrV4>().ok()?;
        let host = args.next()?.to_ascii_lowercase();
        let ip = args.next()?.parse::<Ipv4Addr>().ok()?;
        if args.next().is_some()
            || bind.port() == 0
            || !local_peer(*bind.ip(), *bind.ip())
            || !matches!(ip.octets(), [100, 64..=127, _, _])
            || !valid_host(&host)
        {
            return None;
        }
        Some(Self {
            bind,
            host,
            target: SocketAddrV4::new(ip, 443),
        })
    }
}

fn valid_host(host: &str) -> bool {
    let Some((_, suffix)) = host.rsplit_once('.') else {
        return false;
    };
    host.len() <= 253
        && suffix.len() >= 2
        && suffix.bytes().all(|b| b.is_ascii_alphabetic())
        && !matches!(
            suffix,
            "localhost" | "local" | "arpa" | "internal" | "home" | "lan"
        )
        && host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

fn local_peer(bind: Ipv4Addr, peer: Ipv4Addr) -> bool {
    bind.is_private()
        && peer.octets()[..3] == bind.octets()[..3]
        && !matches!(peer.octets()[3], 0 | 255)
}

fn permitted(header: &[u8], host: &str) -> bool {
    let Ok(text) = std::str::from_utf8(header) else {
        return false;
    };
    let Some(head) = text.strip_suffix("\r\n\r\n") else {
        return false;
    };
    let mut lines = head.split("\r\n");
    let authority = format!("{host}:443");
    if lines.next() != Some(format!("CONNECT {authority} HTTP/1.1").as_str()) {
        return false;
    }
    let mut seen_host = false;
    let mut seen_length = false;
    for line in lines {
        let Some((field, value)) = line.split_once(':') else {
            return false;
        };
        if field.is_empty()
            || !field
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
            || !value.bytes().all(|b| matches!(b, b'\t' | 32..=126))
        {
            return false;
        }
        let value = value.trim_matches([' ', '\t']);
        match field.to_ascii_lowercase().as_str() {
            "host"
                if !seen_host
                    && (value.eq_ignore_ascii_case(&authority)
                        || value.eq_ignore_ascii_case(host)) =>
            {
                seen_host = true
            }
            "content-length" if !seen_length && value == "0" => seen_length = true,
            "host"
            | "content-length"
            | "transfer-encoding"
            | "trailer"
            | "upgrade"
            | "expect"
            | "authorization"
            | "proxy-authorization"
            | "cookie" => return false,
            _ => (),
        }
    }
    seen_host
}

fn handshake(mut client: &TcpStream, host: &str, deadline: Instant) -> io::Result<bool> {
    let mut buf = [0u8; 8192];
    let mut n = 0;
    while n < buf.len() {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        client.set_read_timeout(Some(left))?;
        let count = client.read(&mut buf[n..])?;
        if count == 0 || Instant::now() > deadline {
            break;
        }
        let start = n.saturating_sub(3);
        n += count;
        if buf[start..n].windows(4).any(|w| w == b"\r\n\r\n") {
            // Reject pipelining. TLS may start after the 200, never before.
            return Ok(buf[..n].ends_with(b"\r\n\r\n") && permitted(&buf[..n], host));
        }
    }
    Ok(false)
}

fn tunnel(client: &TcpStream, upstream: &TcpStream, idle: Duration) -> io::Result<()> {
    let start = Instant::now();
    let activity = AtomicU64::new(0);
    // A quiet keyboard is normal during playback. Only expire an idle pair.
    let copy = |mut from: &TcpStream, mut to: &TcpStream| -> io::Result<()> {
        let result = (|| {
            let mut buf = [0u8; 32 * 1024];
            loop {
                match from.read(&mut buf) {
                    Ok(0) => return to.shutdown(Shutdown::Write),
                    Ok(n) => {
                        to.write_all(&buf[..n])?;
                        activity.fetch_max(start.elapsed().as_millis() as u64, Ordering::Relaxed);
                    }
                    Err(e)
                        if matches!(
                            e.kind(),
                            io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                        ) =>
                    {
                        let last = Duration::from_millis(activity.load(Ordering::Relaxed));
                        if start.elapsed().saturating_sub(last) >= idle {
                            return Err(e);
                        }
                    }
                    Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                    Err(e) => return Err(e),
                }
            }
        })();
        if result.is_err() {
            let _ = from.shutdown(Shutdown::Both);
            let _ = to.shutdown(Shutdown::Both);
        }
        result
    };
    for socket in [client, upstream] {
        socket.set_read_timeout(Some(idle.min(Duration::from_secs(15))))?;
        socket.set_write_timeout(Some(WRITE_TIMEOUT))?;
    }
    thread::scope(|scope| {
        let inbound = thread::Builder::new().spawn_scoped(scope, || copy(upstream, client))?;
        let outbound = copy(client, upstream);
        inbound.join().map_err(|_| io::ErrorKind::Other)??;
        outbound
    })
}

fn serve(mut client: TcpStream, route: &Route) -> io::Result<()> {
    client.set_nodelay(true)?;
    client.set_write_timeout(Some(HEADER_TIMEOUT))?;
    if !handshake(&client, &route.host, Instant::now() + HEADER_TIMEOUT)? {
        return client.write_all(
            b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        );
    }
    let Ok(upstream) = TcpStream::connect_timeout(&SocketAddr::V4(route.target), HEADER_TIMEOUT)
    else {
        return client.write_all(
            b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        );
    };
    upstream.set_nodelay(true)?;
    client.write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n")?;
    tunnel(&client, &upstream, IDLE)
}

fn main() -> ExitCode {
    let Some(route) = Route::parse(env::args().skip(1)) else {
        return ExitCode::from(2);
    };
    let Ok(listener) = TcpListener::bind(route.bind) else {
        return ExitCode::FAILURE;
    };
    // Only the accept thread creates a new route reference, one per client.
    let route = Arc::new(route);
    loop {
        let (client, peer) = match listener.accept() {
            Ok(conn) => conn,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(_) => return ExitCode::FAILURE,
        };
        let SocketAddr::V4(peer) = peer else { continue };
        if !local_peer(*route.bind.ip(), *peer.ip()) || Arc::strong_count(&route) > CLIENTS {
            continue;
        }
        let route = Arc::clone(&route);
        let _ = thread::Builder::new().spawn(move || {
            let _ = serve(client, &route);
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOST: &str = "atlas.example.ts.net";
    const HEAD: &str = "CONNECT atlas.example.ts.net:443 HTTP/1.1\r\nHost: atlas.example.ts.net:443\r\nProxy-Connection: keep-alive\r\nUser-Agent: CFNetwork/1.0\r\nX-Test: stripped\r\n\r\n";

    fn parse(args: &str) -> Option<Route> {
        Route::parse(args.split_ascii_whitespace().map(str::to_owned))
    }

    #[test]
    fn example_config_is_a_valid_route() {
        let config = include_str!("atlas-dot-lan.conf.example")
            .lines()
            .filter(|s| !s.is_empty() && !s.starts_with('#'))
            .map(|s| s.split_once('=').unwrap())
            .collect::<std::collections::BTreeMap<_, _>>();
        let args = ["ATLAS_LAN_BIND", "ATLAS_DOT_HOST", "ATLAS_TAIL_IP"];
        let route = Route::parse(args.into_iter().map(|k| config[k].to_owned())).unwrap();
        assert_eq!(route.host, "accounts.example.invalid");
    }

    #[test]
    fn fixed_numeric_addresses_and_same_private_subnet_only() {
        let r = parse("192.168.1.8:9443 atlas.example.ts.net 100.64.0.99").unwrap();
        assert_eq!(r.target.to_string(), "100.64.0.99:443");
        for ok in [
            "172.16.5.4:1234 atlas.example.net 100.127.255.250",
            "10.0.0.1:443 atlas.example.net 100.64.0.2",
        ] {
            assert!(parse(ok).is_some());
        }
        for bad in [
            "192.168.1.1:9443 atlas.example.net",
            "0.0.0.0:9443 atlas.example.net 100.64.0.2",
            "127.0.0.1:9443 atlas.example.net 100.64.0.2",
            "172.32.0.1:9443 atlas.example.net 100.64.0.2",
            "10.0.0.1:0 atlas.example.net 100.64.0.2",
            "10.0.0.1:9443 atlas.example.net 10.1.2.3",
            "10.0.0.1:9443 atlas.example.net 100.63.255.255",
            "10.0.0.1:9443 atlas.example.net 100.128.0.1",
            "10.0.0.1:9443 atlas.example.net 100.64.0.1:8443",
            "10.0.0.1:9443 atlas.example.net 100.64.0.1 extra",
            "10.0.0.1:9443 atlas.example.net some.target.example",
        ] {
            assert!(parse(bad).is_none(), "{bad}");
        }
        for host in [
            "an-ip.local",
            "127.0.0.1",
            ".bad.example",
            "a:b.org",
            "bad..example",
            "bad\r\nhost.net",
            "na-me-.net",
            "a.example:443",
        ] {
            assert!(!valid_host(host));
        }
        for addr in ["192.168.1.1", "192.168.1.254"] {
            assert!(local_peer(*r.bind.ip(), addr.parse().unwrap()));
        }
        for addr in [
            "192.168.2.9",
            "192.168.1.255",
            "192.168.1.0",
            "10.0.0.1",
            "100.64.0.2",
            "8.8.8.8",
        ] {
            assert!(!local_peer(*r.bind.ip(), addr.parse().unwrap()));
        }
    }

    #[test]
    fn only_one_canonical_authority_and_no_http_bodies() {
        assert!(permitted(HEAD.as_bytes(), HOST));
        assert!(permitted(
            HEAD.replace(
                "Host: atlas.example.ts.net:443",
                "hOST:\tATLAS.example.ts.net\r\nContent-Length: 0"
            )
            .as_bytes(),
            HOST
        ));
        for bad in [
            HEAD.replace("CONNECT ", "GET "),
            HEAD.replace("HTTP/1.1", "HTTP/1.0"),
            HEAD.replace(HOST, "outside.example"),
            HEAD.replacen(":443 ", ":80 ", 1),
            HEAD.replacen(":443 ", ":443/path ", 1),
            HEAD.replacen("CONNECT ", "CONNECT user@", 1),
            HEAD.replace("Host: ", "Host: other.example\r\nHost: "),
            HEAD.replace("Host: ", "Host: other.example\r\nX-Other: "),
            HEAD.replace("Host:", " Host:"),
            HEAD.replace("Host:", "X-Host:"),
            HEAD.replace("\r\n", "\n"),
            HEAD.replace("X-Test: stripped", "Content-Length: 1"),
            HEAD.replace("X-Test: stripped", "Transfer-Encoding: chunked"),
            HEAD.replace("X-Test: stripped", "Proxy-Authorization: forbidden"),
            HEAD.replace("X-Test: stripped", "Authorization: forbidden"),
            format!("{HEAD}extra"),
            format!("{HEAD}{HEAD}"),
        ] {
            assert!(!permitted(bad.as_bytes(), HOST));
        }
    }

    fn pair() -> (TcpStream, TcpStream) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let a = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let b = listener.accept().unwrap().0;
        for socket in [&a, &b] {
            socket
                .set_read_timeout(Some(Duration::from_secs(3)))
                .unwrap();
        }
        (a, b)
    }

    #[test]
    fn headers_are_bounded_by_size_and_an_absolute_deadline() {
        let (mut sender, receiver) = pair();
        sender.write_all(&[b'X'; 8192]).unwrap();
        assert!(!handshake(&receiver, HOST, Instant::now() + HEADER_TIMEOUT).unwrap());
        sender.write_all(b"CON").unwrap();
        let result = handshake(&receiver, HOST, Instant::now() + Duration::from_millis(50));
        assert!(!matches!(result, Ok(true)));
    }

    #[test]
    fn serves_both_directions_without_forwarding_headers() {
        let (mut client, proxy) = pair();
        let destination = TcpListener::bind("127.0.0.1:0").unwrap();
        let SocketAddr::V4(addr) = destination.local_addr().unwrap() else {
            unreachable!()
        };
        let route = Route {
            bind: addr,
            host: HOST.to_owned(),
            target: addr,
        };
        let handle = thread::spawn(move || serve(proxy, &route));
        let split = HEAD.len() - 2;
        client.write_all(&HEAD.as_bytes()[..split]).unwrap();
        client.write_all(&HEAD.as_bytes()[split..]).unwrap();
        let ok = b"HTTP/1.1 200 Connection Established\r\n\r\n";
        let mut response = [0; 39];
        client.read_exact(&mut response).unwrap();
        assert_eq!(response.as_slice(), ok);
        let mut upstream = destination.accept().unwrap().0;
        upstream
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let challenge = [0x16, 3, 1, 0, 3, 0, 0xfe, 0xff];
        client.write_all(&challenge).unwrap();
        let mut seen = [0; 8];
        upstream.read_exact(&mut seen).unwrap();
        assert_eq!(seen, challenge);
        client.shutdown(Shutdown::Write).unwrap();
        assert_eq!(upstream.read(&mut seen).unwrap(), 0);
        let frame = vec![0xa4; 96 * 1024];
        upstream.write_all(&frame).unwrap();
        upstream.shutdown(Shutdown::Write).unwrap();
        let mut decoded = Vec::new();
        client.read_to_end(&mut decoded).unwrap();
        assert_eq!(decoded, frame);
        handle.join().unwrap().unwrap();
    }

    #[test]
    fn one_way_activity_keeps_the_tunnel_open_then_idle_expires() {
        let (mut user, client) = pair();
        let (upstream, mut browser) = pair();
        let handle = thread::spawn(move || tunnel(&client, &upstream, Duration::from_millis(300)));
        for i in 0..6 {
            let mut b = [0];
            browser.write_all(&[i]).unwrap();
            user.read_exact(&mut b).unwrap();
            assert_eq!(b[0], i);
            thread::sleep(Duration::from_millis(80));
        }
        assert_eq!(user.read(&mut [0]).unwrap(), 0);
        assert!(handle.join().unwrap().is_err());
    }
}
