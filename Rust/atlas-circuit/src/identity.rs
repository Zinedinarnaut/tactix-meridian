//! Per-launch identities. Only public certificates cross the controller pipes.
use std::io;
use std::sync::Arc;

use rcgen::{
    CertificateParams, DistinguishedName, DnType, ExtendedKeyUsagePurpose, KeyPair, KeyUsagePurpose,
};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName};
use rustls::{ClientConfig, RootCertStore, ServerConfig, server::WebPkiClientVerifier};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite};
use tokio_rustls::{TlsAcceptor, TlsConnector, client};

use crate::{Error, Result, invalid};

const ALPN: &[u8] = b"atlas-circuit/1";
pub const OPENED: u8 = 1;
pub const HOPS: [&str; 3] = ["entry", "middle", "exit"];
type Cert = CertificateDer<'static>;

pub struct Identity {
    cert: Cert,
    key: PrivateKeyDer<'static>,
}

impl Identity {
    pub fn generate(role: &str, client: bool) -> Result<Self> {
        let name = if client {
            format!("client-{role}.atlas.invalid")
        } else {
            format!("{role}.atlas.invalid")
        };
        let mut params = CertificateParams::new(vec![name.clone()])?;
        params.distinguished_name = DistinguishedName::new();
        params.distinguished_name.push(DnType::CommonName, name);
        params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
        params.extended_key_usages = vec![if client {
            ExtendedKeyUsagePurpose::ClientAuth
        } else {
            ExtendedKeyUsagePurpose::ServerAuth
        }];
        let key = KeyPair::generate_for(&rcgen::PKCS_ED25519)?;
        let cert = params.self_signed(&key)?.der().clone();
        let key = PrivatePkcs8KeyDer::from(key.serialize_der()).into();
        Ok(Self { cert, key })
    }

    pub fn public_hex(&self) -> String {
        use std::fmt::Write;
        let mut result = String::with_capacity(self.cert.len() * 2);
        for b in self.cert.iter() {
            write!(result, "{b:02x}").expect("writing a string");
        }
        result
    }

    pub fn server(self, expected: &str) -> Result<RelayTls> {
        let (peer, roots) = parse_pin(expected)?;
        let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
        let verifier =
            WebPkiClientVerifier::builder_with_provider(Arc::new(roots), provider.clone())
                .build()?;
        let mut config = ServerConfig::builder_with_provider(provider)
            .with_protocol_versions(&[&rustls::version::TLS13])?
            .with_client_cert_verifier(verifier)
            .with_single_cert(vec![self.cert], self.key)?;
        config.alpn_protocols = vec![ALPN.to_vec()];
        config.send_tls13_tickets = 0;
        config.max_early_data_size = 0;
        Ok(RelayTls {
            acceptor: Arc::new(config).into(),
            peer,
        })
    }

    pub fn client(self, role: &str, expected: &str) -> Result<Hop> {
        let (peer, roots) = parse_pin(expected)?;
        let mut config = ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_root_certificates(roots)
        .with_client_auth_cert(vec![self.cert], self.key)?;
        config.alpn_protocols = vec![ALPN.to_vec()];
        config.resumption = rustls::client::Resumption::disabled();
        config.enable_early_data = false;
        config.enable_sni = false;
        Ok(Hop {
            connector: Arc::new(config).into(),
            name: ServerName::try_from(format!("{role}.atlas.invalid"))?,
            peer,
        })
    }
}

// rustls performs certificate, name and handshake verification. Also require
// the exact leaf exchanged with the controller, even if a CA could sign another.
fn parse_pin(value: &str) -> Result<(Cert, RootCertStore)> {
    if !(2..=4096).contains(&value.len()) || !value.len().is_multiple_of(2) || !value.is_ascii() {
        return Err(invalid("invalid peer pin"));
    }
    let bytes = (0..value.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&value[i..i + 2], 16))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let cert = Cert::from(bytes);
    let mut roots = RootCertStore::empty();
    roots.add(cert.clone())?;
    Ok((cert, roots))
}

fn check_peer(
    peer: &Cert,
    chain: Option<&[CertificateDer<'_>]>,
    alpn: Option<&[u8]>,
) -> Result<()> {
    if alpn != Some(ALPN) || !matches!(chain, Some([leaf]) if leaf.as_ref() == peer.as_ref()) {
        return Err(Error::from(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "circuit identity mismatch",
        )));
    }
    Ok(())
}

pub struct RelayTls {
    pub acceptor: TlsAcceptor,
    peer: Cert,
}

impl RelayTls {
    pub fn check(
        &self,
        stream: &tokio_rustls::server::TlsStream<tokio::net::TcpStream>,
    ) -> Result<()> {
        let conn = stream.get_ref().1;
        check_peer(&self.peer, conn.peer_certificates(), conn.alpn_protocol())
    }
}

pub struct Hop {
    connector: TlsConnector,
    name: ServerName<'static>,
    peer: Cert,
}

impl Hop {
    /// Wrap the previous encrypted byte stream. The gateway terminates all
    /// three TLS sessions, each with a distinct client and relay identity.
    pub async fn extend<S: AsyncRead + AsyncWrite + Unpin>(
        &self,
        stream: S,
    ) -> Result<client::TlsStream<S>> {
        let mut stream = self.connector.connect(self.name.clone(), stream).await?;
        let conn = stream.get_ref().1;
        check_peer(&self.peer, conn.peer_certificates(), conn.alpn_protocol())?;
        // The client's handshake can finish before the server verifies its
        // client certificate. Wait for the relay's encrypted acceptance.
        if stream.read_u8().await? != OPENED {
            return Err(invalid("relay unavailable"));
        }
        Ok(stream)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(flavor = "current_thread")]
    async fn exit_tls_requires_a_client_certificate() {
        let exit = Identity::generate("exit", false).unwrap();
        let expected = Identity::generate("exit", true).unwrap();
        let (_, root) = parse_pin(&exit.public_hex()).unwrap();
        let server = exit.server(&expected.public_hex()).unwrap();
        let mut anonymous = ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_protocol_versions(&[&rustls::version::TLS13])
        .unwrap()
        .with_root_certificates(root)
        .with_no_client_auth();
        anonymous.alpn_protocols = vec![ALPN.to_vec()];
        let client = TlsConnector::from(Arc::new(anonymous));
        let (a, b) = tokio::io::duplex(64 * 1024);
        let name = ServerName::try_from("exit.atlas.invalid").unwrap();
        let (server_result, _client_result) =
            tokio::join!(server.acceptor.accept(a), client.connect(name, b));
        let error = server_result.expect_err("anonymous TLS must be rejected");
        assert!(
            matches!(
                error
                    .get_ref()
                    .and_then(|e| e.downcast_ref::<rustls::Error>()),
                Some(rustls::Error::NoCertificatesPresented)
            ),
            "{error}"
        );
    }

    #[test]
    fn pins_are_unique_role_bound_and_strict() {
        let a = Identity::generate("entry", false).unwrap();
        let b = Identity::generate("entry", false).unwrap();
        assert_ne!(a.public_hex(), b.public_hex());
        assert!(check_peer(&a.cert, Some(std::slice::from_ref(&b.cert)), Some(ALPN)).is_err());
        assert!(check_peer(&a.cert, Some(std::slice::from_ref(&a.cert)), None).is_err());
        assert!(check_peer(&a.cert, None, Some(ALPN)).is_err());
        assert!(check_peer(&a.cert, Some(std::slice::from_ref(&a.cert)), Some(ALPN)).is_ok());
        for invalid in ["", "123", "aa11", "zz", "ø"] {
            assert!(parse_pin(invalid).is_err());
        }
    }
}
