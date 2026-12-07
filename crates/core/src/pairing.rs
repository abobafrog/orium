//! Restricted, pinned SSH enrollment over the existing opaque relay transport.
//! No operating-system key installation or permanent access is performed here.
use crate::{
    ClientConfig, PinHost,
    enrollment::{EnrollmentGate, Invitation, OwnerDecision, RestrictedEnrollment},
};
use anyhow::{Context, Result, ensure};
use russh::{
    Channel, ChannelId, ChannelMsg, client,
    keys::{Algorithm, PrivateKey, PrivateKeyWithHashAlg},
    server::{self, ChannelOpenHandle, VerifiedPublicKey},
};
use serde::{Deserialize, Serialize};
use std::{
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;
use zeroize::Zeroize;
use zvyaz_protocol::{RelayCredentials, Role};

#[derive(Clone, Serialize, Deserialize, Zeroize)]
#[zeroize(drop)]
#[serde(deny_unknown_fields)]
pub struct Bootstrap {
    pub version: u8,
    pub host_platform: Option<String>,
    pub native_linux_monitor: Option<bool>,
    pub relay: RelayCredentials,
    pub username: String,
    pub host_fingerprint: String,
    pub allowed_ports: Vec<u16>,
    pub tmux_session: Option<String>,
}
impl Bootstrap {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.host_platform
                .as_ref()
                .is_none_or(|value| ["macos", "linux", "windows"].contains(&value.as_str())),
            "unknown host platform"
        );
        ensure!(
            self.native_linux_monitor != Some(true)
                || self.host_platform.as_deref() == Some("linux"),
            "native Linux adapter requires Linux identity"
        );
        ensure!(self.version == 1, "unsupported connection bootstrap");
        ClientConfig {
            direct_address: None,
            relay_fallback: false,
            relay: self.relay.clone(),
            username: self.username.clone(),
            host_fingerprint: self.host_fingerprint.clone(),
            private_key: String::new(),
            allowed_ports: self.allowed_ports.clone(),
            tmux_session: self.tmux_session.clone(),
        }
        .validate()
    }
}
struct Delivery {
    inner: RestrictedEnrollment,
    bytes: Vec<u8>,
    channel: Option<ChannelId>,
    delivered: bool,
    completed: watch::Sender<bool>,
}
impl server::Handler for Delivery {
    type Error = anyhow::Error;
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: VerifiedPublicKey<'_>,
    ) -> Result<server::Auth> {
        self.inner.auth_publickey(user, key).await
    }
    async fn channel_open_session(
        &mut self,
        channel: Channel<server::Msg>,
        reply: ChannelOpenHandle,
        _: &mut server::Session,
    ) -> Result<()> {
        if self.channel.is_none()
            && !self.delivered
            && self
                .inner
                .gate
                .lock()
                .map_err(|_| anyhow::anyhow!("enrollment unavailable"))?
                .stage()
                == crate::enrollment::Stage::Approved
        {
            self.channel = Some(channel.id());
            reply.accept().await;
        }
        Ok(())
    }
    async fn shell_request(&mut self, id: ChannelId, session: &mut server::Session) -> Result<()> {
        session.channel_failure(id)?;
        Ok(())
    }
    async fn exec_request(
        &mut self,
        id: ChannelId,
        _: &[u8],
        session: &mut server::Session,
    ) -> Result<()> {
        session.channel_failure(id)?;
        Ok(())
    }
    async fn subsystem_request(
        &mut self,
        id: ChannelId,
        name: &str,
        session: &mut server::Session,
    ) -> Result<()> {
        if name != "zvyaz-enroll/1" || self.channel != Some(id) || self.delivered {
            session.channel_failure(id)?;
            return Ok(());
        }
        self.delivered = true;
        session.channel_success(id)?;
        session.data(id, self.bytes.clone())?;
        session.eof(id)?;
        // Client acknowledges import receipt before endpoint is torn down.
        Ok(())
    }
    async fn data(
        &mut self,
        id: ChannelId,
        data: &[u8],
        session: &mut server::Session,
    ) -> Result<()> {
        if self.delivered && self.channel == Some(id) && data == b"zvyaz/1 received\n" {
            self.completed.send_replace(true);
            session.close(id)?;
        } else {
            session.close(id)?;
        }
        Ok(())
    }
}
fn now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}

pub struct Progress {
    pub candidate: watch::Sender<Option<String>>,
    pub public_key: watch::Sender<Option<String>>,
}
/// The caller must provision two distinct temporary role credentials and install
/// the verified candidate's permanent permissions BEFORE approving the decision.
/// Dropping/cancelling this future cancels the private relay transport and auth.
pub async fn serve(
    mac: RelayCredentials,
    invitation: Invitation,
    host_key: PrivateKey,
    bootstrap: Bootstrap,
    progress: Progress,
    decision: watch::Receiver<OwnerDecision>,
    stop: CancellationToken,
) -> Result<()> {
    let lifetime = invitation.validate_at(now()?)?;
    mac.validate()?;
    bootstrap.validate()?;
    ensure!(
        mac.route == invitation.relay.route
            && mac.relay_url == invitation.relay.relay_url
            && mac.token != invitation.relay.token,
        "temporary roles must share a distinct enrollment route"
    );
    ensure!(
        bootstrap.relay.route != mac.route,
        "permanent route must differ from enrollment route"
    );
    ensure!(
        host_key.algorithm() == Algorithm::Ed25519 && !host_key.is_encrypted(),
        "dedicated enrollment Ed25519 host key required"
    );
    ensure!(
        host_key
            .fingerprint(russh::keys::HashAlg::Sha256)
            .to_string()
            == invitation.host_fingerprint,
        "enrollment host pin mismatch"
    );
    let bytes = serde_json::to_vec(&bootstrap)?;
    ensure!(bytes.len() <= 8192, "bootstrap too large");
    let gate = Arc::new(Mutex::new(EnrollmentGate::new(invitation)?));
    let cancel = stop.child_token();
    let _guard = cancel.clone().drop_guard();
    let work = async {
        // The relay may retire an unmatched role before the invitation TTL.
        // Retry only typed transient transport failures, before any SSH peer;
        // the outer absolute lifetime and cancellation still bound every attempt.
        let deadline = tokio::time::Instant::now() + lifetime;
        let mut transport = loop {
            let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
            ensure!(!remaining.is_zero(), "enrollment invitation expired");
            match zvyaz_transport::connect_with_peer_wait(&mac, Role::Mac, remaining).await {
                Ok(connection) => break connection,
                Err(error)
                    if error
                        .downcast_ref::<zvyaz_transport::Failure>()
                        .is_some_and(|failure| failure.retryable()) =>
                {
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
                Err(error) => return Err(error),
            }
        };
        let (completed, mut receipt) = watch::channel(false);
        let handler = Delivery {
            inner: RestrictedEnrollment {
                gate,
                candidate: progress.candidate,
                public_key: Some(progress.public_key),
                decision,
                stop: cancel.clone(),
            },
            bytes,
            channel: None,
            delivered: false,
            completed,
        };
        let config = server::Config {
            keys: vec![host_key],
            window_size: 32 * 1024,
            maximum_packet_size: 16 * 1024,
            channel_buffer_size: 4,
            auth_rejection_time: Duration::from_millis(100),
            ..Default::default()
        };
        let session =
            server::run_stream(Arc::new(config), transport.take_stream(), handler).await?;
        tokio::pin!(session);
        await_receipt(&mut receipt, &mut session).await?;
        // Keep polling SSH so its queued channel-close reaches the phone. The
        // phone drops its session after that close; never wait without a bound.
        let _ = tokio::time::timeout(Duration::from_secs(2), &mut session).await;
        Ok(())
    };
    tokio::select! { biased; _=stop.cancelled()=>anyhow::bail!("enrollment cancelled"),result=tokio::time::timeout(lifetime,work)=>result.context(ReceiveStage::Deadline)? }
}
// A receipt and session EOF can become ready in the same scheduler turn.
// A completed receipt wins, but EOF alone must never count as delivery.
async fn await_receipt<F>(receipt: &mut watch::Receiver<bool>, session: F) -> Result<()>
where
    F: std::future::Future<Output = Result<()>>,
{
    tokio::select! {
        biased;
        changed = receipt.changed() => {
            changed?;
            ensure!(*receipt.borrow(), "enrollment not received");
        }
        result = session => {
            if !*receipt.borrow() {
                result?;
                anyhow::bail!("enrollment ended without receipt");
            }
        }
    }
    Ok(())
}

/// Fixed, secret-free diagnostics for enrollment UI. Never expose raw errors.
#[derive(Clone, Copy, Debug)]
pub enum ReceiveStage {
    Transport,
    Identity,
    Approval,
    Profile,
    Deadline,
}
impl std::fmt::Display for ReceiveStage {
    fn fmt(&self, out: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        out.write_str(match self {
            Self::Transport => "enrollment transport",
            Self::Identity => "enrollment host identity",
            Self::Approval => "enrollment owner approval",
            Self::Profile => "enrollment profile delivery",
            Self::Deadline => "enrollment deadline",
        })
    }
}

/// Uses the phone's existing Keychain identity, which never leaves this process.
/// Returns connection parameters only; caller saves them to Keychain after owner
/// approval and separately verifies actual permanent SSH connectivity.
pub async fn receive(
    invitation: Invitation,
    private_key: &str,
    stop: CancellationToken,
) -> Result<Bootstrap> {
    let lifetime = invitation.validate_at(now()?)?;
    ensure!(private_key.len() <= 16 * 1024, "device key too large");
    let key = PrivateKey::from_openssh(private_key.as_bytes())?;
    ensure!(
        key.algorithm() == Algorithm::Ed25519 && !key.is_encrypted(),
        "device Keychain Ed25519 key required"
    );
    let work = async {
        let mut transport = zvyaz_transport::connect(&invitation.relay, Role::Phone)
            .await
            .context(ReceiveStage::Transport)?;
        let config = client::Config {
            window_size: 32 * 1024,
            maximum_packet_size: 16 * 1024,
            channel_buffer_size: 4,
            ..Default::default()
        };
        let mut client = client::connect_stream(
            Arc::new(config),
            transport.take_stream(),
            PinHost {
                expected: invitation.host_fingerprint.clone(),
                key_seen: None,
            },
        )
        .await
        .context(ReceiveStage::Identity)?;
        let auth = client
            .authenticate_publickey(
                "zvyaz-enroll",
                PrivateKeyWithHashAlg::new(Arc::new(key), None),
            )
            .await
            .context(ReceiveStage::Approval)?;
        if !auth.success() {
            return Err(
                anyhow::anyhow!("Mac did not approve this device").context(ReceiveStage::Approval)
            );
        }
        let mut channel = client
            .channel_open_session()
            .await
            .context(ReceiveStage::Profile)?;
        channel
            .request_subsystem(true, "zvyaz-enroll/1")
            .await
            .context(ReceiveStage::Profile)?;
        let mut bytes = zeroize::Zeroizing::new(Vec::new());
        loop {
            match channel.wait().await {
                Some(ChannelMsg::Data { data }) => {
                    ensure!(
                        bytes.len() + data.len() <= 8192,
                        "enrollment response too large"
                    );
                    bytes.extend_from_slice(&data);
                }
                Some(ChannelMsg::Eof) => break,
                Some(ChannelMsg::Failure | ChannelMsg::Close) | None => {
                    return Err(anyhow::anyhow!("enrollment delivery failed")
                        .context(ReceiveStage::Profile));
                }
                _ => {}
            }
        }
        let bootstrap: Bootstrap = serde_json::from_slice(&bytes)
            .map_err(|_| anyhow::anyhow!("invalid enrollment response"))?;
        bootstrap.validate()?;
        ensure!(
            bootstrap.relay.route != invitation.relay.route,
            "permanent route must differ"
        );
        channel.data(&b"zvyaz/1 received\n"[..]).await?;
        // Wait for close to ensure receipt reached the Mac before transport drop.
        while let Some(message) = channel.wait().await {
            if matches!(message, ChannelMsg::Close) {
                break;
            }
        }
        Ok(bootstrap)
    };
    tokio::select! { biased; _=stop.cancelled()=>anyhow::bail!("enrollment cancelled"), result=tokio::time::timeout(lifetime,work)=>result.context(ReceiveStage::Deadline)? }
}

#[cfg(test)]
mod receipt_tests {
    use super::*;
    #[tokio::test]
    async fn acknowledged_receipt_wins_simultaneous_session_end() -> Result<()> {
        let (sender, mut receipt) = watch::channel(false);
        sender.send_replace(true);
        await_receipt(&mut receipt, async { anyhow::bail!("peer closed") }).await
    }
    #[tokio::test]
    async fn session_end_without_receipt_is_not_delivery() {
        let (_sender, mut receipt) = watch::channel(false);
        assert!(await_receipt(&mut receipt, async { Ok(()) }).await.is_err());
    }
}
