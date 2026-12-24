//! Each lane has a distinct pair of Ed25519 identities. Only the paired
//! peer's public certificate is a trust anchor. Never consult system roots.
use crate::{Lane, Result};
use quinn::{
    Endpoint, TransportConfig,
    crypto::rustls::{QuicClientConfig, QuicServerConfig},
};
use rcgen::{CertificateParams, DnType, ExtendedKeyUsagePurpose, KeyPair, KeyUsagePurpose};
use rustls::{
    RootCertStore,
    pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer},
    server::WebPkiClientVerifier,
};
use std::{
    fs::{DirBuilder, OpenOptions},
    io::{Read, Write},
    net::SocketAddr,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::Path,
    sync::Arc,
    time::Duration,
};

// The address is supplied separately. No public DNS lookups or destination
// names in the outer TLS handshake.
pub const NAME: &str = "gateway.atlas.invalid";
const ALPN: &[u8] = b"atlas-men/1";

// This release targets ring on both Mac and ARM Linux. It does not negotiate
// post-quantum groups. Keep the backend explicit even if features unify.
#[allow(
    deprecated,
    reason = "rustls 0.23.48 deprecated the classical ring provider"
)]
fn provider() -> Arc<rustls::crypto::CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

fn write_private(path: &Path, data: &[u8]) -> Result<()> {
    let mut out = OpenOptions::new()
        .create_new(true)
        .write(true)
        .mode(0o600)
        .open(path)?;
    out.write_all(data)?;
    out.sync_all()?;
    Ok(())
}

/// Pair once in a trusted location. Transfer only the gateway directory to
/// the gateway. Reprovision into a fresh location when rotating credentials.
pub fn provision(base: &Path) -> Result<()> {
    let client = base.join("client");
    let gateway = base.join("gateway");
    if client.try_exists()? || gateway.try_exists()? {
        return Err("MEN pairing already exists".into());
    }
    DirBuilder::new().mode(0o700).recursive(true).create(base)?;
    for dir in [&client, &gateway] {
        DirBuilder::new().mode(0o700).create(dir)?;
    }
    for lane in Lane::ALL {
        let name = lane.name();
        for (local, remote, dns, purpose) in [
            (
                &client,
                &gateway,
                "client.atlas.invalid",
                ExtendedKeyUsagePurpose::ClientAuth,
            ),
            (&gateway, &client, NAME, ExtendedKeyUsagePurpose::ServerAuth),
        ] {
            let key = KeyPair::generate_for(&rcgen::PKCS_ED25519)?;
            let mut cert = CertificateParams::new(vec![dns.into()])?;
            cert.distinguished_name.push(DnType::CommonName, dns);
            cert.key_usages = vec![KeyUsagePurpose::DigitalSignature];
            cert.extended_key_usages = vec![purpose];
            let cert = cert.self_signed(&key)?;
            write_private(&local.join(format!("{name}.key")), &key.serialize_der())?;
            write_private(&local.join(format!("{name}.cert")), cert.der())?;
            write_private(&remote.join(format!("{name}.peer")), cert.der())?;
        }
    }
    Ok(())
}

struct Pair {
    cert: CertificateDer<'static>,
    key: PrivateKeyDer<'static>,
    peer: RootCertStore,
}

impl Pair {
    fn load(dir: &Path, lane: Lane) -> Result<Self> {
        let meta = dir.symlink_metadata()?;
        if !meta.is_dir() || meta.permissions().mode() & 0o077 != 0 {
            return Err("MEN pairing directory must be private".into());
        }
        let read = |ext: &str| -> Result<Vec<u8>> {
            let path = dir.join(format!("{}.{ext}", lane.name()));
            let file = OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                .open(path)?;
            let meta = file.metadata()?;
            if !meta.is_file() || meta.permissions().mode() & 0o077 != 0 || meta.len() > 4096 {
                return Err("Invalid MEN identity file or permissions".into());
            }
            let mut bytes = Vec::with_capacity(meta.len() as usize);
            file.take(4096).read_to_end(&mut bytes)?;
            Ok(bytes)
        };
        let mut peer = RootCertStore::empty();
        peer.add(CertificateDer::from(read("peer")?))?;
        Ok(Self {
            cert: CertificateDer::from(read("cert")?),
            key: PrivatePkcs8KeyDer::from(read("key")?).into(),
            peer,
        })
    }
}

fn limits(gateway: bool) -> Arc<TransportConfig> {
    let mut config = TransportConfig::default();
    // Only clients initiate streams. Keep the limit across all streams on a
    // connection lower than the sum of the individual stream allowances.
    config
        .max_concurrent_bidi_streams(if gateway { 128u32 } else { 0 }.into())
        .max_concurrent_uni_streams(0u32.into())
        .stream_receive_window((2u32 * 1024 * 1024).into())
        .receive_window((8u32 * 1024 * 1024).into())
        .send_window(8 * 1024 * 1024)
        .datagram_receive_buffer_size(None)
        .datagram_send_buffer_size(0)
        .max_idle_timeout(Some(quinn::VarInt::from_u32(45_000).into()));
    if !gateway {
        config.keep_alive_interval(Some(Duration::from_secs(15)));
    }
    Arc::new(config)
}

pub fn client(dir: &Path, lane: Lane) -> Result<Endpoint> {
    client_bound(dir, lane, "0.0.0.0:0".parse()?)
}

pub fn client_for(dir: &Path, lane: Lane, addr: SocketAddr) -> Result<Endpoint> {
    if addr.is_ipv6() {
        client_bound(dir, lane, "[::]:0".parse()?)
    } else {
        client(dir, lane)
    }
}

fn client_bound(dir: &Path, lane: Lane, bind: SocketAddr) -> Result<Endpoint> {
    let pair = Pair::load(dir, lane)?;
    let mut tls = rustls::ClientConfig::builder_with_provider(provider())
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_root_certificates(pair.peer)
        .with_client_auth_cert(vec![pair.cert], pair.key)?;
    tls.alpn_protocols = vec![ALPN.to_vec()];
    tls.resumption = rustls::client::Resumption::disabled();
    tls.enable_early_data = false;
    let mut config = quinn::ClientConfig::new(Arc::new(QuicClientConfig::try_from(tls)?));
    config.transport_config(limits(false));
    let mut endpoint = Endpoint::client(bind)?;
    endpoint.set_default_client_config(config);
    Ok(endpoint)
}

// The installer uses the same TLS backend as the service to check each
// certificate/key pair before writing files or binding any network sockets.
pub fn server_config(dir: &Path, lane: Lane) -> Result<quinn::ServerConfig> {
    let pair = Pair::load(dir, lane)?;
    let crypto = provider();
    let verifier =
        WebPkiClientVerifier::builder_with_provider(Arc::new(pair.peer), crypto.clone()).build()?;
    let mut tls = rustls::ServerConfig::builder_with_provider(crypto)
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_client_cert_verifier(verifier)
        .with_single_cert(vec![pair.cert], pair.key)?;
    tls.alpn_protocols = vec![ALPN.to_vec()];
    tls.send_tls13_tickets = 0;
    tls.max_early_data_size = 0;
    let mut config = quinn::ServerConfig::with_crypto(Arc::new(QuicServerConfig::try_from(tls)?));
    config
        .transport_config(limits(true))
        .max_incoming(16)
        .incoming_buffer_size_total(512 * 1024);
    Ok(config)
}

pub fn server(dir: &Path, lane: Lane, addr: SocketAddr) -> Result<Endpoint> {
    Ok(Endpoint::server(server_config(dir, lane)?, addr)?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use quinn::Connection;
    use std::fs;
    use tokio::time::timeout;

    const WAIT: Duration = Duration::from_secs(4);

    async fn pair(
        sender: &Endpoint,
        listener: &Endpoint,
    ) -> Result<(Result<Connection>, Result<Connection>)> {
        let connect = sender.connect(listener.local_addr()?, NAME)?;
        let accept = async {
            let incoming = listener.accept().await.ok_or("closed listener")?;
            Ok(incoming.await?)
        };
        Ok(timeout(WAIT, async {
            tokio::join!(async { Ok(connect.await?) }, accept)
        })
        .await?)
    }

    #[tokio::test]
    async fn paired_lanes_exchange_only_authenticated_streams() -> Result<()> {
        let base = tempfile::tempdir()?;
        provision(base.path())?;
        let gateway = base.path().join("gateway");
        let mac = base.path().join("client");
        for lane in Lane::ALL {
            let sender = client(&mac, lane)?;
            let listener = server(&gateway, lane, "127.0.0.1:0".parse()?)?;
            let (outbound, inbound) = pair(&sender, &listener).await?;
            let (outbound, inbound) = (outbound?, inbound?);
            for conn in [&outbound, &inbound] {
                let info = conn
                    .handshake_data()
                    .unwrap()
                    .downcast::<quinn::crypto::rustls::HandshakeData>()
                    .unwrap();
                assert_eq!(info.protocol.as_deref(), Some(ALPN));
                assert!(conn.peer_identity().is_some());
                assert!(conn.max_datagram_size().is_none());
            }
            timeout(WAIT, async {
                let (mut tx, mut rx) = outbound.open_bi().await?;
                tx.write_all(b"request").await?;
                tx.finish()?;
                let (mut reply, mut request) = inbound.accept_bi().await?;
                assert_eq!(request.read_to_end(10).await?, b"request");
                reply.write_all(b"response").await?;
                reply.finish()?;
                assert_eq!(rx.read_to_end(10).await?, b"response");
                Result::Ok(())
            })
            .await??;
        }
        Ok(())
    }

    #[tokio::test]
    async fn ipv6_gateway_uses_ipv6_client() -> Result<()> {
        if std::net::UdpSocket::bind("[::1]:0").is_err() {
            return Ok(());
        }
        let base = tempfile::tempdir()?;
        provision(base.path())?;
        let lane = Lane::ALL[0];
        let gateway = server(&base.path().join("gateway"), lane, "[::1]:0".parse()?)?;
        let mac = client_for(&base.path().join("client"), lane, gateway.local_addr()?)?;
        assert!(mac.local_addr()?.is_ipv6());
        let (outbound, inbound) = pair(&mac, &gateway).await?;
        assert!(outbound.is_ok() && inbound.is_ok());
        Ok(())
    }

    #[tokio::test]
    async fn different_lane_or_pair_cannot_connect() -> Result<()> {
        let base = tempfile::tempdir()?;
        let other = tempfile::tempdir()?;
        provision(base.path())?;
        provision(other.path())?;
        let lane = Lane::ALL[0];
        let listener = server(&base.path().join("gateway"), lane, "127.0.0.1:0".parse()?)?;
        let wrong_lane = client(&base.path().join("client"), Lane::ALL[1])?;
        assert!(pair(&wrong_lane, &listener).await?.0.is_err());
        let unrelated = client(&other.path().join("client"), lane)?;
        assert!(pair(&unrelated, &listener).await?.0.is_err());

        // Even an unpaired client that knows the gateway's public certificate
        // cannot gain access. Check rejection at the accepting end of mTLS.
        let pin = format!("client/{}.peer", lane.name());
        fs::copy(base.path().join(&pin), other.path().join(pin))?;
        let unpaired = client(&other.path().join("client"), lane)?;
        assert!(pair(&unpaired, &listener).await?.1.is_err());
        Ok(())
    }

    #[test]
    fn gateway_preflight_rejects_mismatched_key_without_binding() -> Result<()> {
        let base = tempfile::tempdir()?;
        provision(base.path())?;
        let gateway = base.path().join("gateway");
        for lane in Lane::ALL {
            server_config(&gateway, lane)?;
        }
        let lane = Lane::ALL[0];
        let key = format!("{}.key", lane.name());
        fs::copy(base.path().join("client").join(&key), gateway.join(key))?;
        assert!(server_config(&gateway, lane).is_err());
        Ok(())
    }

    #[test]
    fn pairing_is_private_and_cannot_be_replaced() -> Result<()> {
        let base = tempfile::tempdir()?;
        provision(base.path())?;
        assert!(provision(base.path()).is_err());
        let local = base.path().join("client");
        let lane = Lane::ALL[0];
        let key = local.join(format!("{}.key", lane.name()));
        assert_eq!(key.metadata()?.permissions().mode() & 0o777, 0o600);
        fs::set_permissions(key, fs::Permissions::from_mode(0o644))?;
        assert!(Pair::load(&local, lane).is_err());
        Ok(())
    }
}
