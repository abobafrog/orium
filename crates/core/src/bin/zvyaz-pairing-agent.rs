//! Private stdio broker; stdout is an app-only secret IPC pipe, never a log.
use anyhow::{Result, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use russh::keys::{Algorithm, HashAlg, PrivateKey};
use serde::Deserialize;
use std::{
    io::{BufRead, Read, Write},
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;
use zvyaz_core::{
    enrollment::{Invitation, OwnerDecision},
    pairing::{Bootstrap, Progress, serve},
};
use zvyaz_protocol::RelayCredentials;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Config {
    version: u8,
    enrollment_mac: RelayCredentials,
    enrollment_phone: RelayCredentials,
    expires_at: u64,
    connection: Bootstrap,
}
#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
enum Decision {
    Approve { fingerprint: String },
    Reject,
}
#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<()> {
    let arguments = std::env::args().skip(1).collect::<Vec<_>>();
    if arguments == ["--issuer-keygen"] {
        let identity = zvyaz_core::generate_identity()?;
        let data = zeroize::Zeroizing::new(serde_json::to_vec(&identity)?);
        std::io::stdout().write_all(&data)?;
        return Ok(());
    }
    if arguments == ["--issuer-request"] {
        let mut length = [0; 4];
        std::io::stdin().read_exact(&mut length)?;
        let length = u32::from_le_bytes(length) as usize;
        ensure!(length <= 32768, "issuer configuration too large");
        let mut bytes = zeroize::Zeroizing::new(vec![0; length]);
        std::io::stdin().read_exact(&mut bytes)?;
        let config: zvyaz_core::qr_issuer::Request = serde_json::from_slice(&bytes)
            .map_err(|_| anyhow::anyhow!("invalid issuer configuration"))?;
        let stop = CancellationToken::new();
        let parent = stop.clone();
        std::thread::spawn(move || {
            let _ = std::io::stdin().read(&mut [0; 1]);
            parent.cancel();
        });
        let result = zvyaz_core::qr_issuer::request(config, stop).await?;
        std::io::stdout().write_all(&result)?;
        return Ok(());
    }
    ensure!(
        arguments == ["--supervised"],
        "private supervised broker required"
    );
    let mut length = [0; 4];
    std::io::stdin().read_exact(&mut length)?;
    let length = u32::from_le_bytes(length) as usize;
    ensure!(length <= 65536, "configuration too large");
    let mut bytes = zeroize::Zeroizing::new(vec![0; length]);
    std::io::stdin().read_exact(&mut bytes)?;
    let config: Config =
        serde_json::from_slice(&bytes).map_err(|_| anyhow::anyhow!("invalid configuration"))?;
    ensure!(config.version == 1, "unsupported broker version");
    config.connection.validate()?;
    let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
    let invitation = Invitation {
        version: 1,
        nonce: zvyaz_protocol::random_secret(),
        relay: config.enrollment_phone,
        host_fingerprint: host.fingerprint(HashAlg::Sha256).to_string(),
        expires_at: config.expires_at,
    };
    invitation.validate_at(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())?;
    let (events,mut output)=watch::channel(Some(serde_json::json!({"type":"invitation","qr":format!("ZVYAZ-PAIR-1:{}",STANDARD.encode(serde_json::to_vec(&invitation)?))}).to_string()));
    let runtime = tokio::runtime::Handle::current();
    std::thread::spawn(move || {
        runtime.block_on(async move {
            loop {
                let line = output.borrow_and_update().clone();
                if let Some(line) = line
                    && writeln!(std::io::stdout(), "{line}").is_err()
                {
                    break;
                }
                if output.changed().await.is_err() {
                    break;
                }
            }
        })
    });
    let stop = CancellationToken::new();
    let cancel = stop.clone();
    let (owner, decision) = watch::channel(OwnerDecision::Waiting);
    std::thread::spawn(move || {
        let mut reader = std::io::BufReader::new(std::io::stdin());
        loop {
            let mut line = Vec::new();
            match reader.by_ref().take(513).read_until(b'\n', &mut line) {
                Ok(n) if n > 0 && n <= 512 && line.last() == Some(&b'\n') => {}
                _ => {
                    cancel.cancel();
                    break;
                }
            }
            match serde_json::from_slice::<Decision>(&line) {
                Ok(Decision::Approve { fingerprint }) if fingerprint.len() == 50 => {
                    owner.send_replace(OwnerDecision::Approve(fingerprint));
                }
                Ok(Decision::Reject) => {
                    owner.send_replace(OwnerDecision::Reject);
                }
                _ => {
                    cancel.cancel();
                    break;
                }
            }
        }
    });
    let (candidate, mut candidates) = watch::channel(None);
    let (public_key, keys) = watch::channel(None);
    let notify = events.clone();
    let notifications = tokio::spawn(async move {
        while candidates.changed().await.is_ok() {
            let fingerprint = candidates.borrow_and_update().clone();
            let public_key = keys.borrow().clone();
            if let (Some(fingerprint), Some(public_key)) = (fingerprint, public_key) {
                notify.send_replace(Some(serde_json::json!({"type":"candidate","fingerprint":fingerprint,"public_key":public_key}).to_string()));
            }
        }
    });
    let result = serve(
        config.enrollment_mac,
        invitation,
        host,
        config.connection,
        Progress {
            candidate,
            public_key,
        },
        decision,
        stop,
    )
    .await;
    notifications.abort();
    events.send_replace(Some(
        serde_json::json!({"type":if result.is_ok(){"delivered"}else{"failed"}}).to_string(),
    ));
    // Give the private pipe reader one scheduling window; no secrets are logged.
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    result.map_err(|_| anyhow::anyhow!("enrollment did not complete"))
}
