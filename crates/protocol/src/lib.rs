//! Only routing metadata crosses the relay. Application data lives inside SSH.
pub mod device;
pub mod lan;
use anyhow::{Result, bail, ensure};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{net::IpAddr, path::Path};
use zeroize::Zeroize;

pub const FRAME_LIMIT: usize = 32 * 1024;
pub const CONFIG_LIMIT: usize = 64 * 1024;
pub const QUEUE_DEPTH: usize = 8;
pub const READY: &str = "zvyaz/1 ready";

#[derive(Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Debug)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    Mac,
    Phone,
}
impl Role {
    pub fn other(self) -> Self {
        match self {
            Self::Mac => Self::Phone,
            Self::Phone => Self::Mac,
        }
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Mac => "mac",
            Self::Phone => "phone",
        }
    }
}

// Deliberately no Debug: these structures contain bearer credentials.
#[derive(Clone, Serialize, Deserialize, Zeroize)]
#[zeroize(drop)]
pub struct RelayCredentials {
    pub relay_url: String,
    pub route: String,
    pub token: String,
}
impl RelayCredentials {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.route.len() == 32 && self.route.bytes().all(|c| c.is_ascii_hexdigit()),
            "invalid route"
        );
        ensure!(
            self.token.len() == 64 && self.token.bytes().all(|c| c.is_ascii_hexdigit()),
            "invalid credential"
        );
        let u = url::Url::parse(&self.relay_url)?;
        ensure!(
            u.username().is_empty()
                && u.password().is_none()
                && u.query().is_none()
                && u.fragment().is_none(),
            "credentials/query/fragment forbidden in relay URL"
        );
        ensure!(
            u.path() == "/" || u.path().is_empty(),
            "relay URL must have no path"
        );
        let loopback = u
            .host_str()
            .and_then(|h| h.trim_matches(['[', ']']).parse::<IpAddr>().ok())
            .is_some_and(|ip| ip.is_loopback());
        ensure!(
            u.scheme() == "wss" || (u.scheme() == "ws" && loopback),
            "TLS required except numeric loopback for local tests"
        );
        ensure!(u.host_str().is_some(), "relay host required");
        Ok(())
    }
    pub fn endpoint(&self, role: Role) -> Result<String> {
        self.validate()?;
        Ok(format!(
            "{}/v1/stream/{}/{}",
            self.relay_url.trim_end_matches('/'),
            self.route,
            role.as_str()
        ))
    }
}

pub fn random_secret() -> String {
    let mut b = [0; 32];
    rand::rngs::OsRng.fill_bytes(&mut b);
    hex::encode(b)
}
pub fn token_hash(token: &str) -> String {
    hex::encode(Sha256::digest(token.as_bytes()))
}

pub fn read_json<T: serde::de::DeserializeOwned>(path: &str) -> Result<T> {
    use std::io::Read;
    let mut bytes = Vec::new();
    if path == "-" {
        std::io::stdin()
            .take(CONFIG_LIMIT as u64 + 1)
            .read_to_end(&mut bytes)?;
    } else {
        std::fs::File::open(path)?
            .take(CONFIG_LIMIT as u64 + 1)
            .read_to_end(&mut bytes)?;
    }
    if bytes.len() > CONFIG_LIMIT {
        bytes.zeroize();
        bail!("configuration too large");
    }
    let result =
        serde_json::from_slice(&bytes).map_err(|_| anyhow::anyhow!("invalid configuration JSON"));
    bytes.zeroize();
    result
}

/// Exclusive creation; refuses symlinks/existing files. Never overwrite user keys.
pub fn write_secret(path: &Path, bytes: &[u8]) -> Result<()> {
    use std::io::Write;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(path)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn transport_policy() {
        let mut c = RelayCredentials {
            relay_url: "wss://relay.example".into(),
            route: "a".repeat(32),
            token: "b".repeat(64),
        };
        assert!(c.validate().is_ok());
        for bad in [
            "ws://example.com",
            "wss://u:p@example.com",
            "wss://example.com/?token=x",
            "wss://example.com/a",
            "http://127.0.0.1",
        ] {
            c.relay_url = bad.into();
            assert!(c.validate().is_err(), "{bad}");
        }
        c.relay_url = "ws://127.0.0.1:9230".into();
        assert!(c.validate().is_ok());
    }
}
