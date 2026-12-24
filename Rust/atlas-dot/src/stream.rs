//! One authenticated WebSocket per tab. Only the opening broker packet carries
//! an owner and session. Subsequent commands cannot switch tabs or accounts.
use crate::{
    authorization,
    browser::{self, Frame, MAX_LINE},
    net, App, Fault, Result,
};
use axum::{
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        FromRequestParts, Request, State,
    },
    http::{header, Method},
    response::Response,
};
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use std::{
    io,
    path::Path,
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::{sleep, timeout, Instant},
};
use uuid::Uuid;

const MAX_COMMAND: usize = 4096;
const IO_TIMEOUT: Duration = Duration::from_secs(10);

pub(super) async fn upgrade(State(s): App, req: Request) -> Result<Response> {
    authorized_upgrade(s, req, false).await
}

pub(super) async fn events(State(s): App, req: Request) -> Result<Response> {
    authorized_upgrade(s, req, true).await
}

async fn authorized_upgrade(
    s: std::sync::Arc<crate::Service>,
    req: Request,
    events: bool,
) -> Result<Response> {
    if req.method() != Method::GET {
        return Err(Fault::Unauthorized);
    }
    let auth = authorization(&s, &req)?;
    net::Bearer::parse(auth)?;
    let auth = auth.to_owned();
    let (mut parts, _) = req.into_parts();
    parts.headers.remove(header::AUTHORIZATION);
    let binary = !events && jpeg_v1(&parts.headers);
    let ws = WebSocketUpgrade::from_request_parts(&mut parts, &())
        .await
        .map_err(|_| Fault::Invalid("A WebSocket upgrade is required."))?;
    let slots = if events {
        &s.event_slots
    } else {
        &s.stream_slots
    };
    let permit = slots.clone().try_acquire_owned().map_err(|_| Fault::Busy)?;
    s.stream_rate.admit(20)?;
    let owner = net::account(&s.host, net::Bearer::parse(&auth)?).await?;
    if !s.owners.allows(&owner) {
        return Err(Fault::Forbidden);
    }

    let ws = if events {
        ws.max_frame_size(256).max_message_size(256)
    } else {
        configure(ws)
    };
    Ok(ws.on_upgrade(move |socket| async move {
        let _slot = permit;
        // Revocation, sign-out, a changed identity or failure to reach the
        // account service ends this stream. The bearer stays in this process.
        let check = async {
            loop {
                sleep(Duration::from_secs(60)).await;
                let Ok(bearer) = net::Bearer::parse(&auth) else {
                    break;
                };
                if net::account(&s.host, bearer).await.as_deref().ok() != Some(owner.as_str()) {
                    break;
                }
            }
        };
        tokio::select! {
            _ = check => (),
            _ = async {
                if events {
                    if let Some(account) = s.owners.0.get(&owner) {
                        account.events.run(socket).await;
                    }
                } else {
                    let _ = bridge(socket, Path::new(browser::SOCKET), &owner, binary).await;
                }
            } => (),
        }
    }))
}

fn jpeg_v1(headers: &axum::http::HeaderMap) -> bool {
    let mut versions = headers.get_all("x-atlas-frames").iter();
    versions.next().is_some_and(|v| v == "jpeg-v1") && versions.next().is_none()
}

fn configure(ws: WebSocketUpgrade) -> WebSocketUpgrade {
    ws.read_buffer_size(8192)
        .write_buffer_size(8192)
        .max_write_buffer_size(2 * MAX_LINE as usize)
        .max_frame_size(MAX_COMMAND)
        .max_message_size(MAX_COMMAND)
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Hello {
    op: Start,
    session: Uuid,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Start {
    Stream,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Phase {
    Down,
    Up,
    Move,
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "lowercase", deny_unknown_fields)]
enum Control {
    Navigate {
        url: String,
    },
    Pointer {
        x: u16,
        y: u16,
        phase: Phase,
        button: u8,
    },
    Key {
        key: String,
        modifiers: u8,
    },
    Text {
        text: String,
    },
    Scroll {
        x: u16,
        y: u16,
        dy: i16,
    },
    // Empty structs enforce deny_unknown_fields even for parameterless controls.
    Takeover {},
    Return {},
    Close {},
    Back {},
    Forward {},
    Reload {},
    Stop {},
    Read {},
    Snapshot {},
    Activity {},
}

impl Control {
    fn valid(&self) -> bool {
        match self {
            Self::Navigate { url } => browser::public_url(url),
            Self::Pointer { x, y, button, .. } => *x < 1024 && *y < 768 && *button <= 2,
            Self::Scroll { x, y, dy } => *x < 1024 && *y < 768 && (-1500..=1500).contains(dy),
            Self::Key { key, modifiers } => {
                (1..=32).contains(&key.len())
                    && !key.chars().any(char::is_control)
                    && *modifiers <= 15
            }
            Self::Text { text } => (1..=2048).contains(&text.len()) && !text.contains('\0'),
            _ => true,
        }
    }
}

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

fn packet(text: &str) -> io::Result<(Vec<u8>, bool)> {
    if text.len() > MAX_COMMAND {
        return Err(invalid());
    }
    let control: Control = serde_json::from_str(text)?;
    if !control.valid() {
        return Err(invalid());
    }
    // Always reserialize so even multiline JSON and pasted newlines are
    // exactly one bounded broker command.
    let mut line = serde_json::to_vec(&control)?;
    if line.len() > MAX_COMMAND {
        return Err(invalid());
    }
    line.push(b'\n');
    Ok((line, matches!(control, Control::Read {})))
}

async fn begin(socket: &mut WebSocket, path: &Path, owner: &str) -> io::Result<(Uuid, UnixStream)> {
    let Some(Ok(Message::Text(message))) = socket.recv().await else {
        return Err(invalid());
    };
    let hello: Hello = serde_json::from_str(message.as_str())?;
    if hello.session.is_nil() {
        return Err(invalid());
    }
    let mut stream = UnixStream::connect(path).await?;
    let mut start = serde_json::to_vec(
        &serde_json::json!({"owner":owner,"op":"stream","session":hello.session}),
    )?;
    start.push(b'\n');
    stream.write_all(&start).await?;
    Ok((hello.session, stream))
}

async fn bridge(mut socket: WebSocket, path: &Path, owner: &str, binary: bool) -> io::Result<()> {
    let (session, stream) =
        timeout(Duration::from_secs(5), begin(&mut socket, path, owner)).await??;
    let (mut sender, mut receiver) = socket.split();
    let (read, mut write) = stream.into_split();
    let mut reader = BufReader::new(read);
    let awaiting_text = AtomicBool::new(false);

    let controls = async {
        let mut start = Instant::now();
        let mut events = 0u32;
        while let Some(message) = receiver.next().await {
            if start.elapsed() >= Duration::from_secs(1) {
                start = Instant::now();
                events = 0;
            }
            events += 1;
            if events > 256 {
                return Err(invalid());
            }
            match message {
                Ok(Message::Text(text)) => {
                    let (line, read) = packet(text.as_str())?;
                    if read {
                        awaiting_text.store(true, Ordering::Relaxed);
                    }
                    timeout(IO_TIMEOUT, write.write_all(&line)).await??;
                }
                Ok(Message::Close(_)) => break,
                Ok(Message::Ping(_) | Message::Pong(_)) => continue,
                _ => return Err(invalid()),
            }
        }
        Ok(())
    };
    let frames = async {
        loop {
            let mut line = Vec::new();
            let count = (&mut reader)
                .take(MAX_LINE)
                .read_until(b'\n', &mut line)
                .await?;
            if count == 0 {
                return Ok(());
            }
            if line.pop() != Some(b'\n') {
                return Err(invalid());
            }
            let frame: Frame = serde_json::from_slice(&line)?;
            let has_text = frame.has_text();
            let message = match frame.stream_binary(
                session,
                awaiting_text.load(Ordering::Relaxed),
                binary,
            )? {
                Some(packet) => Message::Binary(packet.into()),
                None => Message::Text(String::from_utf8(line).map_err(|_| invalid())?.into()),
            };
            if has_text {
                awaiting_text.store(false, Ordering::Relaxed);
            }
            timeout(IO_TIMEOUT, sender.send(message))
                .await?
                .map_err(|_| invalid())?;
        }
    };
    // Neither direction queues frames. Slow sockets apply backpressure and
    // control input continues independently while the current frame is sent.
    let result = tokio::select! { outcome = controls => outcome, outcome = frames => outcome };
    let _ = timeout(Duration::from_secs(1), sender.close()).await;
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{routing::get, Router};
    use serde_json::{json, Value};
    use tokio::net::{TcpListener, UnixListener};
    use tokio_tungstenite::{connect_async, tungstenite::Message as Wire};

    #[test]
    fn stream_command_schema_is_closed_and_line_safe() {
        for op in [
            "takeover", "return", "close", "back", "forward", "reload", "stop", "read", "snapshot",
            "activity",
        ] {
            let (line, read) = packet(&json!({"op":op}).to_string()).unwrap();
            assert_eq!(read, op == "read");
            assert!(line.ends_with(b"\n"));
            assert!(packet(&json!({"op":op,"session":Uuid::new_v4()}).to_string()).is_err());
        }
        for value in [
            json!({"op":"pointer","phase":"move","button":2,"x":1023,"y":767}),
            json!({"op":"key","key":"ArrowDown","modifiers":15}),
            json!({"op":"scroll","x":0,"y":0,"dy":-1500}),
            json!({"op":"text","text":"x".repeat(2048)}),
            json!({"op":"text","text":"first\n{\"op\":\"back\"}\r\nsecond"}),
            json!({"op":"navigate","url":"https://example.org/path"}),
        ] {
            let (line, _) = packet(&serde_json::to_string_pretty(&value).unwrap()).unwrap();
            assert_eq!(line.iter().filter(|&&c| c == b'\n').count(), 1);
            assert_eq!(serde_json::from_slice::<Value>(&line).unwrap(), value);
        }
        for value in [
            json!({"op":"pointer","phase":"other","button":0,"x":10,"y":20}),
            json!({"op":"pointer","phase":"down","button":3,"x":10,"y":20}),
            json!({"op":"pointer","phase":"up","button":1,"x":1024,"y":20}),
            json!({"op":"key","key":"x".repeat(33),"modifiers":15}),
            json!({"op":"key","key":"x","modifiers":16}),
            json!({"op":"key","key":"x","modifiers":0,"owner":"forged"}),
            json!({"op":"scroll","x":0,"y":768,"dy":-10}),
            json!({"op":"scroll","x":0,"y":0,"dy":1501}),
            json!({"op":"text","text":"😀".repeat(513)}),
            json!({"op":"navigate","url":"https://127.0.0.1/private"}),
            json!({"op":"navigate","url":format!("https://example.org/{}", "a".repeat(4070))}),
            json!({"op":"stream","session":Uuid::new_v4()}),
            json!({"op":"exec"}),
        ] {
            assert!(packet(&value.to_string()).is_err());
        }
        assert!(packet("{\"op\":\"back\"}\n{\"op\":\"close\"}").is_err());
        assert!(serde_json::from_value::<Hello>(
            json!({"op":"stream","session":Uuid::new_v4(),"owner":"forged"})
        )
        .is_err());
    }

    #[test]
    fn only_exact_opt_in_and_valid_session_jpeg_can_use_binary() {
        let mut headers = axum::http::HeaderMap::new();
        assert!(!jpeg_v1(&headers));
        headers.insert("x-atlas-frames", "jpeg-v2".parse().unwrap());
        assert!(!jpeg_v1(&headers));
        headers.insert("x-atlas-frames", "jpeg-v1".parse().unwrap());
        assert!(jpeg_v1(&headers));
        headers.append("x-atlas-frames", "jpeg-v1".parse().unwrap());
        assert!(!jpeg_v1(&headers));
        let id = Uuid::new_v4();
        let jpeg = "/9j/4AADAf/AAAgIAwAEAAH/2Q==";
        for value in [
            json!({"session":id,"jpeg":"YQ=="}),
            json!({"session":Uuid::new_v4(),"jpeg":jpeg}),
            json!({"session":id,"jpeg":jpeg,"title":"a".repeat(2049)}),
            json!({"session":id,"jpeg":jpeg,"text":"unrequested"}),
        ] {
            let frame: Frame = serde_json::from_value(value).unwrap();
            assert!(frame.stream_binary(id, false, true).is_err());
        }
        let error: Frame =
            serde_json::from_value(json!({"session":id,"jpeg":jpeg,"error":"blocked"})).unwrap();
        assert!(error.stream_binary(id, false, true).unwrap().is_none());
    }

    #[tokio::test]
    async fn websocket_carries_independent_frames_and_only_one_bound_identity() {
        for binary in [false, true] {
            exercise_bridge(binary).await;
        }
    }

    async fn exercise_bridge(binary: bool) {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        timeout(Duration::from_secs(8), async {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("test.sock");
            let broker = UnixListener::bind(&path).unwrap();
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let location = format!("ws://{}/browser/stream", listener.local_addr().unwrap());
            let route = get(move |ws: WebSocketUpgrade, headers: axum::http::HeaderMap| async move {
                configure(ws).on_upgrade(move |ws| async move {
                    let _ = bridge(ws, &path, &"a".repeat(64), jpeg_v1(&headers)).await;
                })
            });
            let app = Router::new().route("/browser/stream", route);
            let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
            let mut request = location.into_client_request().unwrap();
            if binary {
                request.headers_mut().insert("x-atlas-frames", "jpeg-v1".parse().unwrap());
            }
            let (mut client, _) = connect_async(request).await.unwrap();
            let session = Uuid::new_v4();
            client
                .send(Wire::text(
                    json!({"op":"stream","session":session}).to_string(),
                ))
                .await
                .unwrap();
            let (stream, _) = broker.accept().await.unwrap();
            let (rx, mut tx) = stream.into_split();
            let mut lines = BufReader::new(rx).lines();
            let initial = lines.next_line().await.unwrap().unwrap();
            assert_eq!(
                serde_json::from_str::<Value>(&initial).unwrap(),
                json!({"op":"stream","session":session,"owner":"a".repeat(64)})
            );
            let one = json!({"session": session, "loading":true});
            let two =
                json!({"session":session,"jpeg":"/9j/4AADAf/AAAgIAwAEAAH/2Q==","canGoBack":true,"title":"🌐 Atlas"});
            tx.write_all(format!("{one}\n{two}\n").as_bytes())
                .await
                .unwrap();
            let inputs = vec![
                json!({"op":"takeover"}),
                json!({"op":"pointer","x":10,"y":74,"button":0,"phase":"down"}),
                json!({"op":"read"}),
            ];
            for value in &inputs {
                client.send(Wire::text(value.to_string())).await.unwrap();
            }
            for value in inputs {
                let line = lines.next_line().await.unwrap().unwrap();
                assert_eq!(serde_json::from_str::<Value>(&line).unwrap(), value);
            }
            let excerpt = json!({"session":session,"text":"Visible excerpt"});
            let busy = json!({"session":session,"error":"busy"});
            tx.write_all(format!("{excerpt}\n{busy}\n").as_bytes())
                .await
                .unwrap();
            for expected in [one, two, excerpt.clone(), busy] {
                let frame = client.next().await.unwrap().unwrap();
                if binary && expected.get("jpeg").is_some() {
                    use base64::{engine::general_purpose::STANDARD, Engine};
                    let Wire::Binary(data) = frame else {panic!("expected JPEG")};
                    assert_eq!(&data[..4], b"ATF1");
                    let end = 8 + u32::from_be_bytes(data[4..8].try_into().unwrap()) as usize;
                    let mut metadata: Value = serde_json::from_slice(&data[8..end]).unwrap();
                    assert!(metadata.get("jpeg").is_none());
                    metadata["jpeg"] = json!(STANDARD.encode(&data[end..]));
                    assert_eq!(metadata, expected);
                } else {
                    assert!(frame.is_text());
                    assert_eq!(serde_json::from_str::<Value>(&frame.into_text().unwrap()).unwrap(), expected);
                }
            }
            // A second unsolicited excerpt ends the connection and cannot reach the client.
            tx.write_all(format!("{excerpt}\n").as_bytes())
                .await
                .unwrap();
            assert!(matches!(
                client.next().await,
                Some(Ok(Wire::Close(_))) | None
            ));
            assert!(lines.next_line().await.unwrap().is_none());
            server.abort();
        })
        .await
        .unwrap();
    }
}
