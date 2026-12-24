//! Strict subset of SOCKS5 for the single generated Atlas QA destination.
use crate::{Result, invalid};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

pub const ORIGIN: &[u8] = b"atlas-circuit.invalid";

pub async fn reply<W: AsyncWrite + Unpin>(socket: &mut W, status: u8) -> Result<()> {
    socket
        .write_all(&[5, status, 0, 1, 0, 0, 0, 0, 0, 0])
        .await?;
    Ok(())
}

pub async fn request<S: AsyncRead + AsyncWrite + Unpin>(
    socket: &mut S,
    origin_port: u16,
) -> Result<()> {
    if socket.read_u8().await? != 5 {
        return Err(invalid("unsupported proxy version"));
    }
    let mut buffer = [0u8; 255];
    let methods = socket.read_u8().await? as usize;
    socket.read_exact(&mut buffer[..methods]).await?;
    if !buffer[..methods].contains(&0) {
        socket.write_all(&[5, 255]).await?;
        return Err(invalid("unsupported authentication method"));
    }
    socket.write_all(&[5, 0]).await?;
    socket.read_exact(&mut buffer[..4]).await?;
    let status = match &buffer[..4] {
        [5, 1, 0, 3] => {
            let len = socket.read_u8().await? as usize;
            socket.read_exact(&mut buffer[..len]).await?;
            let port = socket.read_u16().await?;
            if buffer[..len].eq_ignore_ascii_case(ORIGIN) && port == origin_port {
                return Ok(());
            }
            2 // not allowed
        }
        [5, 1, 0, _] => 8, // no IP literals
        [5, _, 0, _] => 7, // no BIND or UDP ASSOCIATE
        _ => 1,
    };
    reply(socket, status).await?;
    Err(invalid("destination not permitted"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::duplex;

    async fn exchange(input: &[u8]) -> (bool, Vec<u8>) {
        let (mut side, mut server) = duplex(1024);
        side.write_all(input).await.unwrap();
        side.shutdown().await.unwrap();
        let accepted = request(&mut server, 4242).await.is_ok();
        drop(server);
        let mut output = Vec::new();
        side.read_to_end(&mut output).await.unwrap();
        (accepted, output)
    }

    #[tokio::test(flavor = "current_thread")]
    async fn allowlist_is_exact_and_requires_complete_input() {
        let mut valid = vec![5, 1, 0, 5, 1, 0, 3, ORIGIN.len() as u8];
        valid.extend(ORIGIN);
        valid.extend(4242_u16.to_be_bytes());
        assert_eq!(exchange(&valid).await, (true, vec![5, 0]));
        for cut in 0..valid.len() {
            assert!(!exchange(&valid[..cut]).await.0);
        }
        for (pos, val, status) in [
            (4, 2, 7),
            (4, 3, 7),
            (5, 1, 1),
            (6, 1, 8),
            (6, 4, 8),
            (8, 0, 2),
            (8, b'x', 2),
            (valid.len() - 1, 0, 2),
        ] {
            let mut bad = valid.clone();
            bad[pos] = val;
            let (ok, out) = exchange(&bad).await;
            assert!(!ok);
            assert_eq!(out[3], status);
        }
        assert_eq!(exchange(&[5, 1, 2]).await, (false, vec![5, 255]));
    }
}
