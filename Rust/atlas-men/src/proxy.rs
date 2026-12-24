//! The operating system and Chromium expose explicit HTTP proxy hooks.
//! CONNECT tunnels opaque bytes, never terminating the website's TLS here.
use crate::{Lane, Result, gateway, mesh::Mesh, shields};
use std::{sync::Arc, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    task::JoinSet,
    time::timeout,
};

const MAX_HEAD: usize = 32 * 1024;
struct Request {
    host: String,
    port: u16,
    plain: Option<Vec<u8>>,
}

fn parse(head: &[u8], lane: Lane) -> Result<Request> {
    let mut slots = [httparse::EMPTY_HEADER; 96];
    let mut req = httparse::Request::new(&mut slots);
    if req.parse(head)? != httparse::Status::Complete(head.len()) || req.version.is_none() {
        return Err("bad header".into());
    }
    let target = req.path.ok_or("no authority")?;
    let method = req.method.ok_or("no method")?;
    let connect = method == "CONNECT";
    let (authority, path) = if connect {
        (target, "")
    } else if lane == Lane::Browser && matches!(method, "GET" | "HEAD") {
        let url = target
            .strip_prefix("http://")
            .ok_or("absolute HTTP target required")?;
        let end = url.find(['/', '?']).unwrap_or(url.len());
        if url.contains(['#', '\\']) {
            return Err("invalid target".into());
        }
        url.split_at(end)
    } else {
        return Err("method unavailable".into());
    };
    let (host, port) = match authority.rsplit_once(':') {
        Some((h, "443")) if connect => (h, 443),
        Some((h, "80")) if !connect => (h, 80),
        None if !connect => (authority, 80),
        _ => return Err("unsupported port".into()),
    };
    if !gateway::valid_target(host, port, lane) {
        return Err("invalid destination".into());
    }
    // Reject before opening a QUIC stream or disclosing a target to a gateway.
    let canonical = host.to_ascii_lowercase();
    if shields::blocks(&canonical) {
        return Err("blocked destination".into());
    }
    let mut got_host = false;
    let mut plain = vec![];
    if !connect {
        let slash = if path.starts_with('/') { "" } else { "/" };
        plain.extend_from_slice(
            format!("{method} {slash}{path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n")
                .as_bytes(),
        );
    }
    for h in req.headers.iter() {
        let key = h.name.to_ascii_lowercase();
        match key.as_str() {
            "host" => {
                let value = std::str::from_utf8(h.value)?;
                if got_host
                    || !(value.eq_ignore_ascii_case(authority)
                        || value.eq_ignore_ascii_case(host)
                        || value.eq_ignore_ascii_case(&format!("{host}:{port}")))
                {
                    return Err("conflicting host".into());
                }
                got_host = true;
            }
            "content-length" if h.value == b"0" => (),
            "content-length" | "transfer-encoding" | "upgrade" | "expect" | "trailer" => {
                return Err("unexpected framing".into());
            }
            "proxy-connection"
            | "proxy-authorization"
            | "proxy-authenticate"
            | "connection"
            | "keep-alive"
            | "te" => (),
            _ if !connect => {
                plain.extend_from_slice(h.name.as_bytes());
                plain.extend_from_slice(b": ");
                plain.extend_from_slice(h.value);
                plain.extend_from_slice(b"\r\n");
            }
            _ => (),
        }
    }
    plain.extend_from_slice(b"\r\n");
    Ok(Request {
        host: canonical,
        port,
        plain: (!connect).then_some(plain),
    })
}

async fn header(stream: &mut TcpStream, lane: Lane) -> Result<(Request, Vec<u8>)> {
    let mut buf = Vec::with_capacity(2048);
    let mut chunk = [0; 4096];
    while buf.len() < MAX_HEAD {
        let n = stream.read(&mut chunk).await?;
        if n == 0 {
            break;
        }
        let start = buf.len().saturating_sub(3);
        buf.extend_from_slice(&chunk[..n]);
        if let Some(i) = buf[start..].windows(4).position(|w| w == b"\r\n\r\n") {
            let end = start + i + 4;
            if end > MAX_HEAD {
                break;
            }
            let tail = buf.split_off(end);
            let req = parse(&buf, lane)?;
            if req.plain.is_some() && !tail.is_empty() {
                return Err("unexpected HTTP body".into());
            }
            return Ok((req, tail));
        }
    }
    Err("missing or excessive request header".into())
}

async fn handle(mut stream: TcpStream, lane: Lane, mesh: Arc<Mesh>) -> Result<()> {
    stream.set_nodelay(true)?;
    let Ok(Ok((request, tail))) = timeout(Duration::from_secs(6), header(&mut stream, lane)).await
    else {
        stream
            .write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .await?;
        return Ok(());
    };
    let Ok(mut flow) = mesh.open(&request.host, request.port).await else {
        stream
            .write_all(
                b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
            .await?;
        return Ok(());
    };
    if let Some(plain) = request.plain {
        // Exactly one HTTP request. Never let a second target travel on the
        // already authorised flow or forward Proxy-Authorization upstream.
        flow.send.write_all(&plain).await?;
        flow.send.finish()?;
        let mut buf = vec![0; 32768];
        while let Some(n) = timeout(Duration::from_secs(120), flow.recv.read(&mut buf)).await?? {
            timeout(Duration::from_secs(60), stream.write_all(&buf[..n])).await??;
        }
        stream.shutdown().await?;
        return Ok(());
    }
    stream
        .write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        .await?;
    if !tail.is_empty() {
        flow.send.write_all(&tail).await?;
    }
    gateway::relay(stream, flow.send, flow.recv).await
}
pub async fn serve(listener: TcpListener, lane: Lane, mesh: Arc<Mesh>) -> Result<()> {
    let mut active = JoinSet::new();
    let limit = if lane == Lane::Browser { 192 } else { 56 };
    loop {
        tokio::select! {
            Some(_)=active.join_next()=>(),
            incoming=listener.accept()=>{
                let (stream,addr) = match incoming {
                    Ok(accepted) => accepted,
                    Err(error) if matches!(error.kind(), std::io::ErrorKind::ConnectionAborted | std::io::ErrorKind::Interrupted) => continue,
                    Err(error) if matches!(error.raw_os_error(), Some(libc::EMFILE | libc::ENFILE | libc::ENOBUFS | libc::ENOMEM)) => {
                        // Keep other lanes and open streams alive while the OS
                        // recovers resources. Avoid spinning under pressure.
                        tokio::time::sleep(Duration::from_millis(200)).await;
                        continue;
                    }
                    Err(error) => return Err(error.into()),
                };
                if !addr.ip().is_loopback() || active.len()>=limit {continue;}
                let routes=mesh.clone();
                active.spawn(async move {let _=handle(stream,lane,routes).await;});
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn https_and_plain_http_do_not_cross_lanes() {
        let plain=b"GET http://example.com/?q=1 HTTP/1.1\r\nHost: example.com\r\nProxy-Authorization: secret\r\n\r\n";
        for lane in Lane::ALL {
            assert!(
                parse(
                    b"CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n",
                    lane
                )
                .is_ok()
            );
            assert_eq!(parse(plain, lane).is_ok(), lane == Lane::Browser);
        }
        let req = parse(plain, Lane::Browser).unwrap();
        assert_eq!(
            req.plain.unwrap(),
            b"GET /?q=1 HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n"
        );
    }
    #[test]
    fn ads_and_trackers_are_refused_locally_on_every_lane() {
        for lane in Lane::ALL {
            for host in [
                "DoubleClick.NET",
                "AdS.g.doubleclick.net",
                "www.google-analytics.com",
                "bat.bing.com",
                "px.ads.linkedin.com",
            ] {
                let request = format!("CONNECT {host}:443 HTTP/1.1\r\nHost: {host}:443\r\n\r\n");
                let error = parse(request.as_bytes(), lane).err().unwrap();
                assert_eq!(error.to_string(), "blocked destination");
            }
            for host in [
                "accounts.google.com",
                "youtube.com",
                "analytics.google.com",
                "www.bing.com",
                "api.github.com",
                "api.groq.com",
                "auth.example.com",
                "notdoubleclick.net",
                "doubleclick.net.example.org",
            ] {
                let request = format!("CONNECT {host}:443 HTTP/1.1\r\n\r\n");
                assert!(parse(request.as_bytes(), lane).is_ok(), "{host}");
            }
        }
        for method in ["GET", "HEAD"] {
            let ad =
                format!("{method} http://pagead2.GoogleSyndication.com:80/ad HTTP/1.1\r\n\r\n");
            assert!(parse(ad.as_bytes(), Lane::Browser).is_err());
            let page = format!("{method} http://example.com/?q=doubleclick.net HTTP/1.1\r\n\r\n");
            assert!(parse(page.as_bytes(), Lane::Browser).is_ok());
        }
    }
    #[test]
    fn invalid_requests_are_declined_before_dns() {
        for request in [
            "CONNECT localhost:443",
            "CONNECT 192.168.0.1:443",
            "CONNECT 127.0.0.1:443",
            "CONNECT example.com:22",
            "GET https://example.com/",
            "GET http://user@example.com/",
            "GET http://[::1]/",
            "GET http://example.com/ HTTP/1.1\r\nHost: different.org\r\nX: foo",
            "GET http://example.com/ HTTP/1.1\r\nTransfer-Encoding: chunked\r\nX: foo",
        ] {
            let input = format!("{request} HTTP/1.1\r\n\r\n");
            assert!(parse(input.as_bytes(), Lane::Browser).is_err());
        }
    }
}
