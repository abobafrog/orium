//! Bounded host metadata, transported only inside authenticated pinned SSH.
//! Device IDs identify installations; they never replace cryptographic host pins.
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct HostInformation {
    pub version: u8,
    pub device_id: String,
    pub operating_system: String,
    pub binary_architecture: String,
    pub host_version: String,
    pub protocol_min: u16,
    pub protocol_max: u16,
    pub capabilities: Vec<String>,
}
impl HostInformation {
    pub fn validate(&self) -> Result<()> {
        ensure!(self.version == 1, "unsupported host information version");
        ensure!(valid_device_id(&self.device_id), "invalid host device ID");
        ensure!(
            ["macos", "windows", "linux"].contains(&self.operating_system.as_str()),
            "unsupported OS adapter"
        );
        ensure!(
            identifier(&self.binary_architecture, 32) && identifier(&self.host_version, 48),
            "invalid host architecture/version"
        );
        ensure!(
            self.protocol_min > 0
                && self.protocol_min <= self.protocol_max
                && self.protocol_max <= 1024,
            "invalid protocol range"
        );
        ensure!(self.capabilities.len() <= 64, "too many host capabilities");
        let mut seen = std::collections::BTreeSet::new();
        for capability in &self.capabilities {
            ensure!(
                identifier(capability, 64) && seen.insert(capability),
                "invalid/duplicate capability"
            );
        }
        Ok(())
    }
    pub fn negotiate(
        &self,
        minimum: u16,
        maximum: u16,
        requested: &[&str],
    ) -> Result<(u16, Vec<String>)> {
        self.validate()?;
        ensure!(
            minimum > 0 && minimum <= maximum && requested.len() <= 64,
            "invalid client offer"
        );
        let version = maximum.min(self.protocol_max);
        ensure!(
            version >= minimum.max(self.protocol_min),
            "no compatible application protocol"
        );
        let mut capabilities = std::collections::BTreeSet::new();
        for capability in requested {
            ensure!(identifier(capability, 64), "invalid requested capability");
            if self.capabilities.iter().any(|c| c == capability) {
                capabilities.insert((*capability).to_owned());
            }
        }
        Ok((version, capabilities.into_iter().collect()))
    }
}
fn identifier(value: &str, limit: usize) -> bool {
    !value.is_empty()
        && value.len() <= limit
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}
pub fn valid_device_id(value: &str) -> bool {
    value.len() == 32
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}
pub fn new_device_id() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 16];
    rand::rngs::OsRng.fill_bytes(&mut bytes);
    hex::encode(bytes)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn identity_and_capability_negotiation_are_bounded_and_fail_closed() -> Result<()> {
        let mut info = HostInformation {
            version: 1,
            device_id: new_device_id(),
            operating_system: "macos".into(),
            binary_architecture: "aarch64".into(),
            host_version: "0.1.0".into(),
            protocol_min: 1,
            protocol_max: 1,
            capabilities: vec!["monitor.native.v1".into()],
        };
        let (version, caps) = info.negotiate(1, 2, &["monitor.native.v1", "files.write.v1"])?;
        assert_eq!(version, 1);
        assert_eq!(caps, vec!["monitor.native.v1"]);
        assert!(info.negotiate(2, 2, &[]).is_err());
        info.capabilities.push("monitor.native.v1".into());
        assert!(info.validate().is_err());
        info.capabilities.clear();
        info.device_id = "../other".into();
        assert!(info.validate().is_err());
        Ok(())
    }
}
