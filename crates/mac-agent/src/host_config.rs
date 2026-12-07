//! Shared portable Host configuration; never Debug/print credentials.
use anyhow::{Result, ensure};
use serde::Deserialize;
use std::net::SocketAddr;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    pub linux_monitor: Option<LinuxMonitor>,
    pub version: u8,
    pub expires_at: Option<u64>,
    pub ssh: SocketAddr,
    pub relay: Option<zvyaz_protocol::RelayCredentials>,
    pub lan: Option<SocketAddr>,
}
impl Config {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.linux_monitor.is_none() || cfg!(target_os = "linux"),
            "Linux monitor adapter unavailable on this platform"
        );
        ensure!(self.version == 1, "unsupported Host configuration");
        if let Some(expiry) = self.expires_at {
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)?
                .as_secs();
            ensure!(
                expiry > now && expiry - now <= 30 * 86400,
                "Host expiry must be within thirty days"
            );
        }
        ensure!(
            self.ssh.ip().is_loopback() && self.ssh.port() != 0,
            "SSH must listen on numeric loopback"
        );
        ensure!(
            self.relay.is_some() || self.lan.is_some(),
            "choose Relay or explicit LAN endpoint"
        );
        if let Some(relay) = &self.relay {
            relay.validate()?;
        }
        if let Some(lan) = self.lan {
            ensure!(
                zvyaz_protocol::lan::permitted(lan),
                "LAN must use numeric private/loopback address"
            );
        }
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LinuxMonitor {
    #[serde(default)]
    pub history: bool,
}
