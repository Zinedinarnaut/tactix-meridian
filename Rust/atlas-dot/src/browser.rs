//! The broker gets one typed command, a verified account digest and a tab UUID.
//! It never receives Atlas headers, tokens, task storage or arbitrary socket paths.
use crate::{Fault, Owner, Result};
use axum::{Extension, Json};
use serde::{Deserialize, Serialize};
use std::{io, path::Path, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::timeout,
};
use uuid::Uuid;

pub(super) const SOCKET: &str = "/run/atlas-dot-browser.sock";
pub(super) const MAX_LINE: u64 = 1024 * 1024;

#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
enum Op {
    Navigate,
    Back,
    Forward,
    Reload,
    Snapshot,
    Scroll,
    Click,
    Close,
    Stop,
    Read,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Command {
    op: Op,
    session: Uuid,
    #[serde(skip_serializing_if = "Option::is_none")]
    url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    x: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    y: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    dy: Option<i16>,
}

impl Command {
    fn valid(&self) -> bool {
        if self.session.is_nil() {
            return false;
        }
        match (&self.op, &self.url, self.x, self.y, self.dy) {
            (Op::Navigate, Some(url), None, None, None) => public_url(url),
            (Op::Click, None, Some(0..=1023), Some(0..=767), None) => true,
            (Op::Scroll, None, None, None, Some(-1500..=1500)) => true,
            (
                Op::Back
                | Op::Forward
                | Op::Reload
                | Op::Snapshot
                | Op::Close
                | Op::Stop
                | Op::Read,
                None,
                None,
                None,
                None,
            ) => true,
            _ => false,
        }
    }
}

// Syntactic filter only. The isolated browser must also enforce DNS and
// destination restrictions at connect time for redirects and subresources.
pub(super) fn public_url(url: &str) -> bool {
    if url.len() > 4096 || url.bytes().any(|b| b <= 32 || b == 127 || b == b'\\') {
        return false;
    }
    let Some((scheme, rest)) = url.split_once("://") else {
        return false;
    };
    if !scheme.eq_ignore_ascii_case("https") {
        return false;
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
    let host = authority
        .strip_suffix(":443")
        .unwrap_or(authority)
        .to_ascii_lowercase();
    if host.len() > 253
        || !host.contains('.')
        || !host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return false;
    }
    let suffix = host.rsplit('.').next().unwrap_or_default();
    // Requiring a DNS suffix also rules out browser-specific IPv4 spellings.
    (suffix.starts_with("xn--")
        || (suffix.len() >= 2 && suffix.bytes().all(|x| x.is_ascii_alphabetic())))
        && !matches!(
            suffix,
            "localhost"
                | "local"
                | "localdomain"
                | "internal"
                | "home"
                | "lan"
                | "arpa"
                | "onion"
                | "invalid"
                | "test"
                | "example"
        )
}

#[derive(Serialize)]
struct Packet<'a> {
    owner: &'a str,
    #[serde(flatten)]
    command: &'a Command,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Problem {
    Expired,
    Blocked,
    Busy,
    Failed,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Frame {
    session: Uuid,
    #[serde(skip_serializing_if = "Option::is_none")]
    url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    jpeg: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    loading: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    can_go_back: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    can_go_forward: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<Problem>,
}

impl Frame {
    fn valid(&self, command: &Command) -> bool {
        self.validate(command.session, command.op == Op::Read)
            .is_ok()
    }

    pub(super) fn has_text(&self) -> bool {
        self.text.is_some()
    }

    fn validate(&self, session: Uuid, allow_read: bool) -> io::Result<Option<Vec<u8>>> {
        if self.session != session
            || self.url.as_deref().is_some_and(|value| !public_url(value))
            || self.title.as_ref().is_some_and(|title| title.len() > 2048)
            || self
                .text
                .as_ref()
                .is_some_and(|text| !allow_read || text.len() > 3600)
        {
            return Err(io::ErrorKind::InvalidData.into());
        }
        self.jpeg
            .as_deref()
            .map(|jpeg| decode_jpeg(jpeg).ok_or_else(|| io::ErrorKind::InvalidData.into()))
            .transpose()
    }

    // Every frame, including legacy JSON, goes through the same validation.
    // Reuse the decoded JPEG and serialize only its small metadata envelope.
    pub(super) fn stream_binary(
        mut self,
        session: Uuid,
        allow_read: bool,
        negotiated: bool,
    ) -> io::Result<Option<Vec<u8>>> {
        let Some(bytes) = self.validate(session, allow_read)? else {
            return Ok(None);
        };
        if !negotiated || self.error.is_some() || self.text.is_some() {
            return Ok(None);
        }
        self.jpeg = None;
        let metadata = serde_json::to_vec(&self)?;
        if metadata.len() > 16 * 1024 || 8 + metadata.len() + bytes.len() > MAX_LINE as usize {
            return Err(io::ErrorKind::InvalidData.into());
        }
        let mut packet = Vec::with_capacity(8 + metadata.len() + bytes.len());
        packet.extend_from_slice(b"ATF1");
        packet.extend_from_slice(&(metadata.len() as u32).to_be_bytes());
        packet.extend_from_slice(&metadata);
        packet.extend_from_slice(&bytes);
        Ok(Some(packet))
    }
}

// Bound the decoded frame geometry before returning bytes to the native viewer.
// Inspect baseline/progressive JPEG headers only. Pixel decoding stays on the Mac.
fn decode_jpeg(jpeg: &str) -> Option<Vec<u8>> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    if jpeg.len() > MAX_LINE as usize || !jpeg.starts_with("/9j/") {
        return None;
    }
    let Ok(bytes) = STANDARD.decode(jpeg) else {
        return None;
    };
    if !bytes.ends_with(&[0xff, 0xd9]) {
        return None;
    }
    let mut segment = &bytes[2..];
    while let [0xff, marker, hi, lo, ..] = segment {
        let size = usize::from(u16::from_be_bytes([*hi, *lo]));
        if size < 2 || size + 2 > segment.len() {
            return None;
        }
        match marker {
            0xc0 | 0xc2 => return (size >= 8 && segment[4..9] == [8, 3, 0, 4, 0]).then_some(bytes),
            0xda | 0xd9 => return None,
            _ => segment = &segment[size + 2..],
        }
    }
    None
}

async fn exchange(path: &Path, mut packet: Vec<u8>) -> io::Result<Vec<u8>> {
    let mut stream = UnixStream::connect(path).await?;
    packet.push(b'\n');
    stream.write_all(&packet).await?;
    let mut line = Vec::new();
    BufReader::new(stream.take(MAX_LINE))
        .read_until(b'\n', &mut line)
        .await?;
    if !line.ends_with(b"\n") {
        return Err(io::Error::other("Invalid browser response"));
    }
    Ok(line)
}

async fn relay(path: &Path, owner: &str, command: &Command) -> Result<Frame> {
    if !command.valid() {
        return Err(Fault::Invalid("Invalid browser command."));
    }
    let packet = serde_json::to_vec(&Packet { owner, command }).map_err(|_| Fault::Unavailable)?;
    let line = timeout(Duration::from_secs(12), exchange(path, packet))
        .await
        .map_err(|_| Fault::Unavailable)?
        .map_err(|_| Fault::Unavailable)?;
    let frame: Frame = serde_json::from_slice(&line).map_err(|_| Fault::Unavailable)?;
    if !frame.valid(command) {
        return Err(Fault::Unavailable);
    }
    Ok(frame)
}

pub(super) async fn handle(
    Extension(owner): Owner,
    Json(command): Json<Command>,
) -> Result<Json<Frame>> {
    relay(Path::new(SOCKET), &owner, &command).await.map(Json)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};
    use tokio::net::UnixListener;

    #[test]
    fn public_navigation_and_typed_controls() {
        for url in [
            "https://example.org",
            "https://sub.example.org:443/a?b=c#d",
            "https://xn--bcher-kva.de/",
        ] {
            assert!(public_url(url), "{url}");
        }
        for url in [
            "http://example.org",
            "file:///sample",
            "https://abc@site.org",
            "https://site.org:444",
            "https://site.org:443:443",
            "https://localhost",
            "https://abc.local",
            "https://10.0.0.1",
            "https://127.1",
            "https://0x7f.0x1",
            "https://[::1]/",
            "https://%31.example.org",
            "https://site.org./",
            "https://site.org\\@example.org/",
            "https://site.org/\nextra",
        ] {
            assert!(!public_url(url), "{url}");
        }
        let valid = |mut data: Value| {
            data["session"] = json!(Uuid::new_v4());
            serde_json::from_value::<Command>(data).is_ok_and(|c| c.valid())
        };
        for op in [
            "reload", "back", "forward", "read", "snapshot", "close", "stop",
        ] {
            assert!(valid(json!({"op":op})));
            assert!(!valid(json!({"op":op, "x":1})));
        }
        assert!(valid(json!({"op":"click","x":1023,"y":767})));
        assert!(valid(json!({"op":"scroll","dy":-1500})));
        assert!(valid(json!({"op":"navigate","url":"https://example.org"})));
        for bad in [
            json!({"op":"scroll","dy":1501}),
            json!({"op":"click","x":1}),
            json!({"op":"click","x":0,"y":768}),
            json!({"op":"click","x":1024,"y":0}),
            json!({"op":"snapshot","owner":"forged"}),
            json!({"op":"close","url":"https://example.org"}),
            json!({"op":"navigate","url":"https://user@example.org"}),
            json!({"op":"other"}),
        ] {
            assert!(!valid(bad));
        }
    }

    #[test]
    fn browser_responses_validate_identity_excerpt_and_image_bounds() {
        let session = Uuid::new_v4();
        let command = |op: &str| {
            serde_json::from_value::<Command>(json!({"op":op,"session": session})).unwrap()
        };
        let valid = |data: Value, op: &str| {
            serde_json::from_value::<Frame>(data).is_ok_and(|f| f.valid(&command(op)))
        };
        assert!(valid(json!({"session":session}), "close"));
        assert!(valid(json!({"session":session,"error":"expired"}), "read"));
        assert!(valid(json!({"session":session,"text":"hi"}), "read"));
        assert!(!valid(json!({"session":session,"text":"hi"}), "snapshot"));
        assert!(!valid(
            json!({"session":session,"text":"😀".repeat(901)}),
            "read"
        ));
        assert!(!valid(json!({"session":Uuid::new_v4()}), "read"));
        assert!(!valid(
            json!({"session":session,"error":"unexpected"}),
            "read"
        ));
        assert!(!valid(
            json!({"session":session,"url":"http://host.local"}),
            "read"
        ));
        // Synthetic SOI, app segment, SOF, EOI. No actual pixels are decoded here.
        assert!(decode_jpeg("/9j/4AADAf/AAAgIAwAEAAH/2Q==").is_some());
        for bad in ["", "/9j/XX", "/9j/4AADAf/CAAgIAQAEAAH/2Q==", "/9j/bad!"] {
            assert!(decode_jpeg(bad).is_none());
        }
    }

    #[tokio::test]
    async fn broker_gets_only_verified_owner_and_command_and_single_bounded_frame() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("broker.sock");
        let listener = UnixListener::bind(&path).unwrap();
        let owner = "a".repeat(64);
        let id = Uuid::new_v4();
        let command: Command =
            serde_json::from_value(json!({"session":id,"op":"scroll","dy":200})).unwrap();
        let task = tokio::spawn(async move {
            for response in [
                format!(
                    "{}\n",
                    json!({"session":id,"loading":true,"canGoBack":false})
                ),
                format!("{}\n", json!({"session":Uuid::new_v4()})),
                json!({"session":id}).to_string(),
                format!(
                    "{}{}\n",
                    json!({"session":id}),
                    " ".repeat(MAX_LINE as usize)
                ),
            ] {
                let (mut conn, _) = listener.accept().await.unwrap();
                let mut line = String::new();
                BufReader::new(&mut conn)
                    .read_line(&mut line)
                    .await
                    .unwrap();
                assert!(line.ends_with('\n'));
                assert_eq!(
                    serde_json::from_str::<Value>(&line).unwrap(),
                    json!({"owner":"a".repeat(64),"session":id,"op":"scroll","dy":200})
                );
                let _ = conn.write_all(response.as_bytes()).await;
            }
        });
        let frame = relay(&path, &owner, &command).await.unwrap();
        assert_eq!(
            serde_json::to_value(frame).unwrap(),
            json!({"session":id,"loading":true,"canGoBack":false})
        );
        for _ in 0..3 {
            assert!(matches!(
                relay(&path, &owner, &command).await,
                Err(Fault::Unavailable)
            ));
        }
        task.await.unwrap();
    }
}
