//! Enrollment policy foundation. This gate consumes SSH-verified identities,
//! never authenticates raw JSON public keys and never grants OS shell access.
use anyhow::{Result, ensure};
use russh::keys::{Algorithm, HashAlg, PublicKey};
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use zeroize::Zeroize;
use zvyaz_protocol::RelayCredentials;

pub const INVITATION_MAX_SECONDS: u64 = 300;
#[derive(Clone, Serialize, Deserialize, Zeroize)]
#[zeroize(drop)]
#[serde(deny_unknown_fields)]
pub struct Invitation {
    pub version: u8,
    pub nonce: String,
    pub relay: RelayCredentials,
    pub host_fingerprint: String,
    pub expires_at: u64,
}
impl Invitation {
    pub fn validate_at(&self, now: u64) -> Result<Duration> {
        ensure!(self.version == 1, "unsupported enrollment version");
        ensure!(
            self.nonce.len() == 64 && self.nonce.bytes().all(|b| b.is_ascii_hexdigit()),
            "invalid enrollment nonce"
        );
        self.relay.validate()?;
        ensure!(
            self.host_fingerprint.starts_with("SHA256:") && self.host_fingerprint.len() == 50,
            "independently pinned enrollment SSH key required"
        );
        let seconds = self
            .expires_at
            .checked_sub(now)
            .ok_or_else(|| anyhow::anyhow!("invitation expired"))?;
        ensure!(
            (1..=INVITATION_MAX_SECONDS).contains(&seconds),
            "invitation expired or lifetime too long"
        );
        Ok(Duration::from_secs(seconds))
    }
    pub fn decode(bytes: &[u8], now: u64) -> Result<Self> {
        ensure!(
            !bytes.is_empty() && bytes.len() <= 4096,
            "enrollment payload too large"
        );
        let invitation: Self = serde_json::from_slice(bytes)
            .map_err(|_| anyhow::anyhow!("invalid enrollment payload"))?;
        invitation.validate_at(now)?;
        Ok(invitation)
    }
}
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Stage {
    Waiting,
    PendingApproval,
    Approved,
    Rejected,
    Expired,
}
pub struct EnrollmentGate {
    invitation: Invitation,
    deadline: Instant,
    stage: Stage,
    candidate: Option<PublicKey>,
}
impl EnrollmentGate {
    pub fn new(invitation: Invitation) -> Result<Self> {
        let lifetime = invitation.validate_at(unix_now()?)?;
        Ok(Self {
            invitation,
            deadline: Instant::now() + lifetime,
            stage: Stage::Waiting,
            candidate: None,
        })
    }
    pub fn stage(&mut self) -> Stage {
        let _ = self.check_live();
        self.stage
    }
    fn check_live(&mut self) -> Result<()> {
        if matches!(self.stage, Stage::Waiting | Stage::PendingApproval)
            && (Instant::now() >= self.deadline || unix_now()? >= self.invitation.expires_at)
        {
            self.stage = Stage::Expired;
            self.candidate = None;
        }
        ensure!(
            matches!(self.stage, Stage::Waiting | Stage::PendingApproval),
            "enrollment closed"
        );
        Ok(())
    }
    /// Call only after the SSH library has verified public-key authentication
    /// over the separately pinned, restricted enrollment endpoint.
    pub fn claim_authenticated_key(&mut self, key: PublicKey) -> Result<String> {
        self.check_live()?;
        ensure!(self.stage == Stage::Waiting, "invitation already claimed");
        ensure!(
            key.algorithm() == Algorithm::Ed25519,
            "device Ed25519 identity required"
        );
        let fingerprint = key.fingerprint(HashAlg::Sha256).to_string();
        self.candidate = Some(key);
        self.stage = Stage::PendingApproval;
        Ok(fingerprint)
    }
    /// Exact fingerprint approval consumes the invitation. Caller must still
    /// install endpoint permissions and deliver credentials securely afterwards.
    pub fn approve(&mut self, fingerprint: &str) -> Result<PublicKey> {
        self.check_live()?;
        ensure!(
            self.stage == Stage::PendingApproval,
            "no device awaiting confirmation"
        );
        let key = self
            .candidate
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("candidate missing"))?;
        ensure!(
            key.fingerprint(HashAlg::Sha256).to_string() == fingerprint,
            "device fingerprint mismatch"
        );
        let key = self
            .candidate
            .take()
            .ok_or_else(|| anyhow::anyhow!("candidate missing"))?;
        self.stage = Stage::Approved;
        Ok(key)
    }
    pub fn reject(&mut self) {
        if self.check_live().is_ok() {
            self.stage = Stage::Rejected;
            self.candidate = None;
        }
    }
}
fn unix_now() -> Result<u64> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())
}

/// Restricted SSH enrollment handler. It never accepts a shell, exec, forwarding
/// or file channel. A matching owner decision approves only the proven identity.
/// Production transport/UI wiring and OS access installation are separate.
pub struct RestrictedEnrollment {
    pub gate: std::sync::Arc<std::sync::Mutex<EnrollmentGate>>,
    pub candidate: tokio::sync::watch::Sender<Option<String>>,
    pub public_key: Option<tokio::sync::watch::Sender<Option<String>>>,
    pub decision: tokio::sync::watch::Receiver<OwnerDecision>,
    pub stop: tokio_util::sync::CancellationToken,
}
#[derive(Clone, PartialEq, Eq)]
pub enum OwnerDecision {
    Waiting,
    Reject,
    Approve(String),
}
impl russh::server::Handler for RestrictedEnrollment {
    type Error = anyhow::Error;
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: russh::server::VerifiedPublicKey<'_>,
    ) -> Result<russh::server::Auth> {
        if user != "zvyaz-enroll" {
            return Ok(russh::server::Auth::reject());
        }
        let fingerprint = {
            let mut gate = self
                .gate
                .lock()
                .map_err(|_| anyhow::anyhow!("enrollment unavailable"))?;
            match gate.claim_authenticated_key(key.public_key.clone()) {
                Ok(value) => value,
                Err(_) => return Ok(russh::server::Auth::reject()),
            }
        };
        if let Some(public_key) = &self.public_key {
            public_key.send_replace(Some(key.public_key.to_openssh()?));
        }
        self.candidate.send_replace(Some(fingerprint));
        loop {
            let decision = self.decision.borrow_and_update().clone();
            match decision {
                OwnerDecision::Reject => {
                    self.gate
                        .lock()
                        .map_err(|_| anyhow::anyhow!("enrollment unavailable"))?
                        .reject();
                    return Ok(russh::server::Auth::reject());
                }
                OwnerDecision::Approve(fingerprint) => {
                    let accepted = self
                        .gate
                        .lock()
                        .map_err(|_| anyhow::anyhow!("enrollment unavailable"))?
                        .approve(&fingerprint)
                        .is_ok();
                    return Ok(if accepted {
                        russh::server::Auth::Accept
                    } else {
                        russh::server::Auth::reject()
                    });
                }
                OwnerDecision::Waiting => {}
            }
            if self
                .gate
                .lock()
                .map_err(|_| anyhow::anyhow!("enrollment unavailable"))?
                .stage()
                != Stage::PendingApproval
            {
                return Ok(russh::server::Auth::reject());
            }
            tokio::select! {
                _=self.stop.cancelled()=>{self.gate.lock().map_err(|_|anyhow::anyhow!("enrollment unavailable"))?.reject();return Ok(russh::server::Auth::reject());},
                changed=self.decision.changed()=>{if changed.is_err(){self.gate.lock().map_err(|_|anyhow::anyhow!("enrollment unavailable"))?.reject();return Ok(russh::server::Auth::reject());}},
                _=tokio::time::sleep(Duration::from_millis(250))=>{},
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn invitation() -> Invitation {
        Invitation {
            version: 1,
            nonce: "a".repeat(64),
            relay: RelayCredentials {
                relay_url: "wss://relay.example.com".into(),
                route: "b".repeat(32),
                token: "c".repeat(64),
            },
            host_fingerprint: format!("SHA256:{}", "A".repeat(43)),
            expires_at: unix_now().unwrap() + 300,
        }
    }
    fn key() -> PublicKey {
        let identity = crate::generate_identity().unwrap();
        PublicKey::from_openssh(&identity.public_key).unwrap()
    }
    #[test]
    fn bounded_strict_invitation() {
        let good = invitation();
        let now = unix_now().unwrap();
        let bytes = serde_json::to_vec(&good).unwrap();
        assert!(Invitation::decode(&bytes, now).is_ok());
        assert!(Invitation::decode(&bytes, good.expires_at).is_err());
        let mut bad = good.clone();
        bad.expires_at = now + 301;
        assert!(bad.validate_at(now).is_err());
        bad = good.clone();
        bad.version = 2;
        assert!(bad.validate_at(now).is_err());
        bad = good.clone();
        bad.relay.relay_url = "ws://example.com".into();
        assert!(bad.validate_at(now).is_err());
        let mut value = serde_json::to_value(&good).unwrap();
        value["private_key"] = serde_json::json!("NEVER_TRANSFER");
        assert!(Invitation::decode(&serde_json::to_vec(&value).unwrap(), now).is_err());
        assert!(Invitation::decode(&vec![b'x'; 4097], now).is_err());
    }
    #[test]
    fn owner_confirmation_replay_and_substitution() {
        let mut gate = EnrollmentGate::new(invitation()).unwrap();
        let device = key();
        let fingerprint = gate.claim_authenticated_key(device.clone()).unwrap();
        assert_eq!(gate.stage(), Stage::PendingApproval);
        assert!(gate.claim_authenticated_key(key()).is_err());
        assert!(
            gate.approve(&key().fingerprint(HashAlg::Sha256).to_string())
                .is_err()
        );
        assert_eq!(gate.approve(&fingerprint).unwrap(), device);
        assert_eq!(gate.stage(), Stage::Approved);
        assert!(gate.approve(&fingerprint).is_err());
        assert!(gate.claim_authenticated_key(key()).is_err());
    }
    #[test]
    fn rejection_and_monotonic_expiry_are_terminal() {
        let mut gate = EnrollmentGate::new(invitation()).unwrap();
        gate.reject();
        assert_eq!(gate.stage(), Stage::Rejected);
        assert!(gate.claim_authenticated_key(key()).is_err());
        let mut gate = EnrollmentGate::new(invitation()).unwrap();
        let fingerprint = gate.claim_authenticated_key(key()).unwrap();
        gate.deadline = Instant::now() - Duration::from_secs(1);
        assert!(gate.approve(&fingerprint).is_err());
        assert_eq!(gate.stage(), Stage::Expired);
        assert!(gate.claim_authenticated_key(key()).is_err());
    }
    #[tokio::test]
    async fn real_ssh_proof_requires_owner_and_grants_no_shell_or_forward() -> Result<()> {
        use russh::{
            client,
            keys::{PrivateKey, PrivateKeyWithHashAlg},
            server,
        };
        use std::sync::{Arc, Mutex};
        let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
        let pin = host.fingerprint(HashAlg::Sha256).to_string();
        let identity = crate::generate_identity()?;
        let key = PrivateKey::from_openssh(identity.private_key.as_bytes())?;
        let fingerprint = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        let gate = Arc::new(Mutex::new(EnrollmentGate::new(invitation())?));
        let (candidate, mut candidates) = tokio::sync::watch::channel(None);
        let (owner, decision) = tokio::sync::watch::channel(OwnerDecision::Waiting);
        let stop = tokio_util::sync::CancellationToken::new();
        let (left, right) = tokio::io::duplex(64 * 1024);
        let handler = RestrictedEnrollment {
            gate: gate.clone(),
            candidate,
            public_key: None,
            decision,
            stop: stop.clone(),
        };
        let config = server::Config {
            keys: vec![host],
            auth_rejection_time: Duration::from_millis(10),
            ..Default::default()
        };
        let server = tokio::spawn(async move {
            let session = server::run_stream(Arc::new(config), left, handler).await?;
            session.await
        });
        let mut client = client::connect_stream(
            Arc::new(client::Config::default()),
            right,
            crate::PinHost {
                expected: pin,
                key_seen: None,
            },
        )
        .await?;
        let auth = tokio::spawn(async move {
            let result = client
                .authenticate_publickey(
                    "zvyaz-enroll",
                    PrivateKeyWithHashAlg::new(Arc::new(key), None),
                )
                .await;
            (client, result)
        });
        tokio::time::timeout(Duration::from_secs(3), candidates.changed()).await??;
        assert_eq!(*candidates.borrow(), Some(fingerprint.clone()));
        assert_eq!(gate.lock().unwrap().stage(), Stage::PendingApproval);
        assert!(
            !auth.is_finished(),
            "identity was accepted before owner confirmation"
        );
        owner.send(OwnerDecision::Approve(fingerprint))?;
        let (client, result) = tokio::time::timeout(Duration::from_secs(3), auth).await??;
        assert!(result?.success());
        assert!(client.channel_open_session().await.is_err());
        assert!(
            client
                .channel_open_direct_tcpip("127.0.0.1", 22, "127.0.0.1", 0)
                .await
                .is_err()
        );
        assert_eq!(gate.lock().unwrap().stage(), Stage::Approved);
        stop.cancel();
        client
            .disconnect(russh::Disconnect::ByApplication, "", "")
            .await?;
        tokio::time::timeout(Duration::from_secs(3), server).await???;
        Ok(())
    }
}
