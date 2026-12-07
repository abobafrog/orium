//! Opt-in tests against an isolated Linux Compose stack. Explicit fixture CA,
//! normal chain/hostname validation, no OS root-store changes or TLS bypass.
use anyhow::{Result, bail, ensure};
use futures_util::{SinkExt, StreamExt};
use rustls::{
    ClientConfig, RootCertStore,
    pki_types::{CertificateDer, pem::PemObject},
};
use std::{sync::Arc, time::Duration};
use tokio::net::TcpStream;
use tokio_tungstenite::{
    Connector, MaybeTlsStream, WebSocketStream, connect_async_tls_with_config,
    tungstenite::{Message, client::IntoClientRequest},
};
use zvyaz_protocol::{FRAME_LIMIT, READY, RelayCredentials, Role};
use zvyaz_relay::Provisioned;

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;
struct Fixture {
    credentials: Provisioned,
    url: String,
    tls: Arc<ClientConfig>,
    project: String,
}
impl Fixture {
    fn load() -> Result<Self> {
        Self::load_credentials("ZVYAZ_TEST_CREDENTIALS")
    }
    fn load_credentials(account: &str) -> Result<Self> {
        let project = std::env::var("ZVYAZ_TEST_COMPOSE_PROJECT")?;
        ensure!(
            project.starts_with("zvyaz-test-")
                && project.len() <= 64
                && project
                    .bytes()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-'),
            "invalid test project"
        );
        let credentials = zvyaz_protocol::read_json(&std::env::var(account)?)?;
        let url = std::env::var("ZVYAZ_TEST_RELAY_URL")?;
        ensure!(
            url.starts_with("wss://127.0.0.1:"),
            "deployment test must remain loopback-only"
        );
        let cert = CertificateDer::from_pem_file(std::env::var("ZVYAZ_TEST_CA_FILE")?)?;
        let mut roots = RootCertStore::empty();
        roots.add(cert)?;
        let tls = ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_safe_default_protocol_versions()?
        .with_root_certificates(roots)
        .with_no_client_auth();
        Ok(Self {
            credentials,
            url,
            tls: Arc::new(tls),
            project,
        })
    }
    async fn connect(&self, role: Role, token: &str) -> Result<Socket> {
        let credentials = RelayCredentials {
            relay_url: self.url.clone(),
            route: self.credentials.route.clone(),
            token: token.to_owned(),
        };
        let mut request = credentials.endpoint(role)?.into_client_request()?;
        request
            .headers_mut()
            .insert("authorization", format!("Bearer {token}").parse()?);
        let config = tokio_tungstenite::tungstenite::protocol::WebSocketConfig::default()
            .max_message_size(Some(FRAME_LIMIT))
            .max_frame_size(Some(FRAME_LIMIT))
            .write_buffer_size(0)
            .max_write_buffer_size(128 * 1024);
        let (socket, _) = tokio::time::timeout(
            Duration::from_secs(5),
            connect_async_tls_with_config(
                request,
                Some(config),
                true,
                Some(Connector::Rustls(self.tls.clone())),
            ),
        )
        .await??;
        Ok(socket)
    }
}
async fn next_data(socket: &mut Socket) -> Result<Message> {
    loop {
        match socket.next().await {
            Some(Ok(Message::Ping(p))) => socket.send(Message::Pong(p)).await?,
            Some(Ok(Message::Pong(_))) => {}
            Some(result) => return Ok(result?),
            None => bail!("socket closed"),
        }
    }
}

#[tokio::test]
#[ignore = "requires scripts/test-relay-deployment.py isolated Linux/TLS fixture"]
async fn linux_tls_routing_and_live_revocation() -> Result<()> {
    let f = Fixture::load()?;
    assert!(
        f.connect(Role::Phone, &f.credentials.mac_token)
            .await
            .is_err(),
        "role credential accepted for the wrong endpoint"
    );
    let (mac, phone) = tokio::join!(
        f.connect(Role::Mac, &f.credentials.mac_token),
        f.connect(Role::Phone, &f.credentials.phone_token)
    );
    let mut mac = mac?;
    let mut phone = phone?;
    ensure!(
        matches!(next_data(&mut mac).await?,Message::Text(s) if s==READY),
        "missing Mac ready"
    );
    ensure!(
        matches!(next_data(&mut phone).await?,Message::Text(s) if s==READY),
        "missing phone ready"
    );
    for counter in 0..32u8 {
        // 1 MiB streamed in fixed blocks; never buffer a complete transfer.
        let block = vec![counter; FRAME_LIMIT];
        phone.send(Message::Binary(block.clone().into())).await?;
        let received = tokio::time::timeout(Duration::from_secs(5), next_data(&mut mac)).await??;
        ensure!(
            matches!(received,Message::Binary(ref b) if b.as_ref()==block.as_slice()),
            "opaque payload changed"
        );
    }
    mac.send(Message::Binary(b"return direction".to_vec().into()))
        .await?;
    ensure!(
        matches!(next_data(&mut phone).await?,Message::Binary(b) if b.as_ref()==b"return direction"),
        "reverse payload changed"
    );
    let result = std::process::Command::new("docker")
        .args([
            "compose",
            "-p",
            &f.project,
            "-f",
            "deploy/compose.yaml",
            "-f",
            "deploy/compose.test.yaml",
            "exec",
            "-T",
            "relay",
            "/usr/local/bin/zvyaz-relay",
            "revoke",
            "/var/lib/zvyaz/relay.sqlite",
            &f.credentials.route,
        ])
        .output()?;
    ensure!(result.status.success(), "fixture route revocation failed");
    tokio::time::timeout(Duration::from_secs(3), async {
        while let Some(Ok(message)) = phone.next().await {
            if matches!(message, Message::Close(_)) {
                break;
            }
        }
    })
    .await?;
    assert!(
        f.connect(Role::Phone, &f.credentials.phone_token)
            .await
            .is_err()
    );
    Ok(())
}

#[tokio::test]
#[ignore = "run after the Compose fixture is restarted by test-relay-deployment.py"]
async fn revoked_credentials_stay_revoked_after_restart() -> Result<()> {
    let f = Fixture::load()?;
    assert!(
        f.connect(Role::Phone, &f.credentials.phone_token)
            .await
            .is_err()
    );
    assert!(
        f.connect(Role::Mac, &f.credentials.mac_token)
            .await
            .is_err()
    );
    Ok(())
}

#[tokio::test]
#[ignore = "requires isolated short-lived route from deployment test script"]
async fn linux_tls_expiry_closes_live_connections() -> Result<()> {
    let f = Fixture::load_credentials("ZVYAZ_TEST_EXPIRING_CREDENTIALS")?;
    ensure!(
        f.credentials.expires_at.is_some(),
        "missing actual server expiry"
    );
    let (mac, phone) = tokio::join!(
        f.connect(Role::Mac, &f.credentials.mac_token),
        f.connect(Role::Phone, &f.credentials.phone_token)
    );
    let mut mac = mac?;
    let mut phone = phone?;
    for socket in [&mut mac, &mut phone] {
        ensure!(
            matches!(next_data(socket).await?,Message::Text(s) if s==READY),
            "missing ready before expiry"
        );
    }
    let closed = async |socket: &mut Socket| -> Result<()> {
        let result = tokio::time::timeout(Duration::from_secs(12), next_data(socket)).await?;
        ensure!(
            result.is_err() || matches!(result, Ok(Message::Close(_))),
            "route stayed open after expiry"
        );
        Ok(())
    };
    let (a, b) = tokio::join!(closed(&mut mac), closed(&mut phone));
    a?;
    b?;
    ensure!(
        f.connect(Role::Phone, &f.credentials.phone_token)
            .await
            .is_err(),
        "expired token accepted"
    );
    Ok(())
}
#[tokio::test]
#[ignore = "requires expired route after isolated deployment restart"]
async fn expired_credentials_stay_expired_after_restart() -> Result<()> {
    let f = Fixture::load_credentials("ZVYAZ_TEST_EXPIRING_CREDENTIALS")?;
    ensure!(
        f.connect(Role::Phone, &f.credentials.phone_token)
            .await
            .is_err(),
        "restart resurrected expired route"
    );
    Ok(())
}
