//! A separate bidirectional QUIC stream per TCP flow. TLS authenticates
//! the protocol version (ALPN) and lane (distinct client and server keys).
//! The target is inside that stream. No destination in the handshake.
use crate::Result;
use quinn::{RecvStream, SendStream};

// Reserved control request. Port zero is never a routable TCP destination.
pub const STATUS: &str = "status.atlas.invalid";

pub async fn write_target(send: &mut SendStream, host: &str, port: u16) -> Result<()> {
    if !host.is_ascii() || host.is_empty() || host.len() > 253 {
        return Err("bad host length".into());
    }
    let [hi, lo] = port.to_be_bytes();
    let mut head = Vec::with_capacity(3 + host.len());
    head.extend_from_slice(&[host.len() as u8, hi, lo]);
    head.extend_from_slice(host.as_bytes());
    send.write_all(&head).await?;
    Ok(())
}

pub async fn read_target(recv: &mut RecvStream) -> Result<(String, u16)> {
    let mut hdr = [0; 3];
    recv.read_exact(&mut hdr).await?;
    if hdr == [0, 0, 0] {
        return Ok((String::new(), 0));
    }
    if !(1..=253).contains(&hdr[0]) {
        return Err("bad target length".into());
    }
    let mut host = vec![0; usize::from(hdr[0])];
    recv.read_exact(&mut host).await?;
    Ok((
        String::from_utf8(host)?,
        u16::from_be_bytes([hdr[1], hdr[2]]),
    ))
}
