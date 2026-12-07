//! Separate, explicitly provisioned SSH authority for restricted QR routing.
//! Never reuses phone/Host relay tokens or a general administrator SSH identity.
use anyhow::{Context, Result, ensure};
use russh::{
    ChannelMsg, client,
    keys::{Algorithm, PrivateKey, PrivateKeyWithHashAlg},
};
use serde::Deserialize;
use std::{
    net::SocketAddr,
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::net::TcpStream;
use tokio_util::sync::CancellationToken;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub version: u8,
    pub server: SocketAddr,
    pub username: String,
    pub host_fingerprint: String,
    pub private_key: String,
    pub expires_at: u64,
    pub operation: Operation,
}
#[derive(Deserialize, serde::Serialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Operation {
    Issue {},
    Commit { reservation: String },
    Cancel { reservation: String },
}
impl Drop for Request {
    fn drop(&mut self) {
        use zeroize::Zeroize;
        self.private_key.zeroize();
    }
}
impl Request {
    pub fn validate(&self) -> Result<()> {
        let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
        ensure!(
            self.version == 1
                && self.server.port() != 0
                && !self.server.ip().is_unspecified()
                && !self.server.ip().is_multicast(),
            "invalid issuer server"
        );
        ensure!(
            self.username.len() <= 64
                && !self.username.is_empty()
                && self
                    .username
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(&b)),
            "invalid issuer account"
        );
        ensure!(
            self.host_fingerprint.starts_with("SHA256:")
                && self.host_fingerprint.len() == 50
                && self.private_key.len() <= 16384,
            "dedicated pinned issuer identity required"
        );
        ensure!(
            self.expires_at > now && self.expires_at <= now + 30 * 86400,
            "issuer grant expired or exceeds thirty days"
        );
        if let Operation::Commit { reservation } | Operation::Cancel { reservation } =
            &self.operation
        {
            ensure!(valid_id(reservation), "invalid issuer reservation");
        }
        Ok(())
    }
}
fn valid_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}
/// Private stdout IPC response, strictly bounded. The caller must not log it.
pub async fn request(
    config: Request,
    stop: CancellationToken,
) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    config.validate()?;
    let job = async {
        let key = PrivateKey::from_openssh(config.private_key.as_bytes())?;
        ensure!(
            key.algorithm() == Algorithm::Ed25519 && !key.is_encrypted(),
            "dedicated Ed25519 issuer key required"
        );
        let tcp = tokio::time::timeout(Duration::from_secs(5), TcpStream::connect(config.server))
            .await??;
        tcp.set_nodelay(true)?;
        let settings = client::Config {
            window_size: 32768,
            maximum_packet_size: 16384,
            channel_buffer_size: 4,
            inactivity_timeout: Some(Duration::from_secs(30)),
            ..Default::default()
        };
        let mut session = tokio::time::timeout(
            Duration::from_secs(8),
            client::connect_stream(
                Arc::new(settings),
                tcp,
                crate::PinHost {
                    expected: config.host_fingerprint.clone(),
                    key_seen: None,
                },
            ),
        )
        .await??;
        let auth = tokio::time::timeout(
            Duration::from_secs(5),
            session.authenticate_publickey(
                &config.username,
                PrivateKeyWithHashAlg::new(Arc::new(key), None),
            ),
        )
        .await??;
        ensure!(auth.success(), "restricted issuer key not authorized");
        let mut channel = session.channel_open_session().await?;
        channel.exec(true, b"orium-qr-issuer/1".as_slice()).await?;
        let mut body = serde_json::to_value(&config.operation)?;
        body.as_object_mut()
            .context("issuer operation")?
            .insert("version".into(), 1.into());
        let mut bytes = serde_json::to_vec(&body)?;
        bytes.push(b'\n');
        ensure!(bytes.len() <= 4096, "issuer request too large");
        channel.data(bytes.as_slice()).await?;
        channel.eof().await?;
        let mut output = zeroize::Zeroizing::new(Vec::new());
        let mut diagnostics = 0usize;
        let mut status = None;
        while let Some(message) = channel.wait().await {
            match message {
                ChannelMsg::Data { data } => {
                    ensure!(
                        output.len() + data.len() <= 8192,
                        "issuer response too large"
                    );
                    output.extend_from_slice(&data);
                }
                ChannelMsg::ExtendedData { data, .. } => {
                    diagnostics += data.len();
                    ensure!(diagnostics <= 4096, "issuer diagnostic overflow");
                }
                ChannelMsg::ExitStatus { exit_status } => status = Some(exit_status),
                _ => {}
            }
        }
        ensure!(status == Some(0), "restricted issuer request rejected");
        validate_response(&config.operation, &output)?;
        let _ = tokio::time::timeout(
            Duration::from_secs(1),
            session.disconnect(russh::Disconnect::ByApplication, "", ""),
        )
        .await;
        Ok(output)
    };
    tokio::select! {biased;_=stop.cancelled()=>anyhow::bail!("issuer request cancelled"),result=tokio::time::timeout(Duration::from_secs(35),job)=>result?}
}
fn validate_response(operation: &Operation, bytes: &[u8]) -> Result<()> {
    let value: serde_json::Value = serde_json::from_slice(bytes)?;
    ensure!(
        value["version"] == 1 && value["reservation"].as_str().is_some_and(valid_id),
        "invalid issuer response"
    );
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    match operation {
        Operation::Issue {} => {
            ensure!(
                value.as_object().is_some_and(|v| v.len() == 4),
                "unexpected issuer response fields"
            );
            for (name, ttl) in [("temporary", 300), ("permanent", 30 * 86400)] {
                let route = &value[name];
                ensure!(
                    route["route"].as_str().is_some_and(valid_id),
                    "invalid issued route"
                );
                for role in ["mac_token", "phone_token"] {
                    ensure!(
                        route[role].as_str().is_some_and(
                            |v| v.len() == 64 && v.bytes().all(|b| b.is_ascii_hexdigit())
                        ),
                        "invalid issued credential"
                    );
                }
                ensure!(
                    route["mac_token"] != route["phone_token"],
                    "distinct role credentials required"
                );
                ensure!(
                    route["expires_at"]
                        .as_u64()
                        .is_some_and(|v| v > now && v <= now + ttl),
                    "invalid issuer expiry"
                );
            }
            ensure!(
                value["temporary"]["route"] != value["permanent"]["route"],
                "distinct routes required"
            );
        }
        Operation::Commit { reservation } | Operation::Cancel { reservation } => {
            ensure!(
                value.as_object().is_some_and(|v| v.len() == 3)
                    && value["reservation"] == reservation.as_str(),
                "issuer reservation mismatch"
            );
            let expected = if matches!(operation, Operation::Commit { .. }) {
                "committed"
            } else {
                "cancelled"
            };
            ensure!(value["state"] == expected, "issuer state mismatch");
        }
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn issuer_protocol_cannot_request_arbitrary_commands_or_change_scope() {
        for input in [
            r#"{"action":"shell"}"#,
            r#"{"action":"issue","ttl":9999}"#,
            r#"{"action":"cancel","reservation":"../other"}"#,
        ] {
            let value = serde_json::from_str::<Operation>(input);
            assert!(
                value.is_err()
                    || matches!(value,Ok(Operation::Cancel{reservation}) if !valid_id(&reservation))
            );
        }
        assert!(validate_response(&Operation::Commit{reservation:"a".repeat(32)},br#"{"version":1,"reservation":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","state":"committed"}"#).is_err());
    }
}
