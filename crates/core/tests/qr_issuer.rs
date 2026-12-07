//! Real SSH restricted-command fixture. No user/server keys or settings change.
use anyhow::Result;
use russh::{
    Channel, ChannelId,
    keys::{Algorithm, HashAlg, PrivateKey, PublicKey},
    server::{self, ChannelOpenHandle, Msg, VerifiedPublicKey},
};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::net::TcpListener;
use tokio_util::sync::CancellationToken;
use zvyaz_core::qr_issuer::{Operation, Request};
#[derive(Clone)]
struct Restricted {
    key: PublicKey,
    body: Vec<u8>,
    exec: bool,
    called: Arc<AtomicBool>,
    oversized: bool,
}
impl server::Handler for Restricted {
    type Error = anyhow::Error;
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: VerifiedPublicKey<'_>,
    ) -> Result<server::Auth> {
        Ok(if user == "issuer" && key.public_key == &self.key {
            server::Auth::Accept
        } else {
            server::Auth::reject()
        })
    }
    async fn channel_open_session(
        &mut self,
        _: Channel<Msg>,
        reply: ChannelOpenHandle,
        _: &mut server::Session,
    ) -> Result<()> {
        reply.accept().await;
        Ok(())
    }
    async fn exec_request(
        &mut self,
        id: ChannelId,
        command: &[u8],
        session: &mut server::Session,
    ) -> Result<()> {
        self.exec = command == b"orium-qr-issuer/1";
        if self.exec {
            session.channel_success(id)?
        } else {
            session.channel_failure(id)?;
            session.close(id)?
        };
        Ok(())
    }
    async fn data(
        &mut self,
        id: ChannelId,
        data: &[u8],
        session: &mut server::Session,
    ) -> Result<()> {
        if !self.exec || self.body.len() + data.len() > 4096 {
            session.close(id)?;
        } else {
            self.body.extend_from_slice(data);
        }
        Ok(())
    }
    async fn channel_eof(&mut self, id: ChannelId, session: &mut server::Session) -> Result<()> {
        let value: serde_json::Value = serde_json::from_slice(&self.body)?;
        assert_eq!(
            value,
            serde_json::json!({"version":1,"action":"commit","reservation":"a".repeat(32)})
        );
        self.called.store(true, Ordering::SeqCst);
        let output = if self.oversized {
            vec![b'x'; 9000]
        } else {
            serde_json::to_vec(
                &serde_json::json!({"version":1,"reservation":"a".repeat(32),"state":"committed"}),
            )?
        };
        session.data(id, output)?;
        session.exit_status_request(id, 0)?;
        session.eof(id)?;
        session.close(id)?;
        Ok(())
    }
}
async fn fixture(
    oversized: bool,
) -> Result<(Request, Arc<AtomicBool>, tokio::task::JoinHandle<()>)> {
    let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
    let identity = zvyaz_core::generate_identity()?;
    let client = PrivateKey::from_openssh(identity.private_key.as_bytes())?;
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let address = listener.local_addr()?;
    let called = Arc::new(AtomicBool::new(false));
    let handler = Restricted {
        key: client.public_key().clone(),
        body: vec![],
        exec: false,
        called: called.clone(),
        oversized,
    };
    let config = server::Config {
        keys: vec![host.clone()],
        auth_rejection_time: Duration::ZERO,
        auth_rejection_time_initial: Some(Duration::ZERO),
        ..Default::default()
    };
    let task = tokio::spawn(async move {
        if let Ok((stream, _)) = listener.accept().await
            && let Ok(session) = server::run_stream(Arc::new(config), stream, handler).await
        {
            let _ = session.await;
        }
    });
    Ok((
        Request {
            version: 1,
            server: address,
            username: "issuer".into(),
            host_fingerprint: host.fingerprint(HashAlg::Sha256).to_string(),
            private_key: identity.private_key.clone(),
            expires_at: SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() + 60,
            operation: Operation::Commit {
                reservation: "a".repeat(32),
            },
        },
        called,
        task,
    ))
}
#[tokio::test]
async fn restricted_issuer_uses_pinned_ssh_proof_and_only_fixed_command() -> Result<()> {
    let (config, called, task) = fixture(false).await?;
    let output = zvyaz_core::qr_issuer::request(config, CancellationToken::new()).await?;
    assert!(called.load(Ordering::SeqCst));
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&output)?["state"],
        "committed"
    );
    task.abort();
    Ok(())
}
#[tokio::test]
async fn issuer_rejects_wrong_host_key_and_limits_private_response() -> Result<()> {
    let (mut config, called, task) = fixture(false).await?;
    config.host_fingerprint = "SHA256:".to_owned() + &"A".repeat(43);
    assert!(
        zvyaz_core::qr_issuer::request(config, CancellationToken::new())
            .await
            .is_err()
    );
    assert!(!called.load(Ordering::SeqCst));
    task.abort();
    let (config, _, task) = fixture(true).await?;
    assert!(
        zvyaz_core::qr_issuer::request(config, CancellationToken::new())
            .await
            .is_err()
    );
    task.abort();
    Ok(())
}
