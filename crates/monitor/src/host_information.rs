//! Non-secret persistent installation ID; never rotates/replaces SSH identity.
use anyhow::{Result, ensure};
use std::{
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
};
pub fn read() -> Result<zvyaz_protocol::device::HostInformation> {
    let path = crate::hub::directory()?.join("host-device-id");
    if !path.exists() {
        let id = zvyaz_protocol::device::new_device_id();
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
        {
            Ok(mut file) => {
                file.write_all(id.as_bytes())?;
                file.sync_all()?;
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
    }
    let file = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&path)?;
    let metadata = file.metadata()?;
    ensure!(
        metadata.is_file()
            && metadata.uid() == unsafe { libc::geteuid() }
            && metadata.nlink() == 1
            && metadata.mode() & 0o077 == 0
            && metadata.len() == 32,
        "invalid host installation identity file"
    );
    let mut id = String::new();
    file.take(33).read_to_string(&mut id)?;
    ensure!(
        zvyaz_protocol::device::valid_device_id(&id),
        "invalid host installation identity"
    );
    let info = zvyaz_protocol::device::HostInformation {
        version: 1,
        device_id: id,
        operating_system: std::env::consts::OS.into(),
        binary_architecture: std::env::consts::ARCH.into(),
        host_version: env!("CARGO_PKG_VERSION").into(),
        protocol_min: 1,
        protocol_max: 1,
        capabilities: [
            "monitor.native.v1",
            "monitor.processes.page.v1",
            "monitor.history.v2",
            "monitor.alerts.read.v1",
        ]
        .into_iter()
        .map(str::to_owned)
        .collect(),
    };
    info.validate()?;
    Ok(info)
}
