//! Read a systemd-provided in-memory credential; never persist decrypted JSON.
use anyhow::Result;
#[cfg(any(target_os = "linux", all(unix, test)))]
fn read_private(path: &std::path::Path) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    use anyhow::ensure;
    use std::{io::Read, os::unix::fs::MetadataExt};
    let before = std::fs::symlink_metadata(path)?;
    ensure!(
        before.is_file()
            && !before.file_type().is_symlink()
            && before.mode() & 0o077 == 0
            && before.len() <= zvyaz_protocol::CONFIG_LIMIT as u64,
        "private bounded credential required"
    );
    let mut file = std::fs::File::open(path)?;
    let after = file.metadata()?;
    ensure!(
        after.dev() == before.dev() && after.ino() == before.ino(),
        "credential changed during open"
    );
    let mut bytes = zeroize::Zeroizing::new(Vec::new());
    Read::by_ref(&mut file)
        .take((zvyaz_protocol::CONFIG_LIMIT + 1) as u64)
        .read_to_end(&mut bytes)?;
    ensure!(
        !bytes.is_empty() && bytes.len() <= zvyaz_protocol::CONFIG_LIMIT,
        "credential size refused"
    );
    Ok(bytes)
}
#[cfg(target_os = "linux")]
pub fn load() -> Result<zeroize::Zeroizing<Vec<u8>>> {
    let directory = std::path::PathBuf::from(
        std::env::var_os("CREDENTIALS_DIRECTORY")
            .ok_or_else(|| anyhow::anyhow!("systemd credential directory missing"))?,
    );
    anyhow::ensure!(
        directory.is_absolute(),
        "absolute systemd credential directory required"
    );
    read_private(&directory.join("orium.conf"))
}
#[cfg(not(target_os = "linux"))]
pub fn load() -> Result<zeroize::Zeroizing<Vec<u8>>> {
    anyhow::bail!("systemd credentials require Linux")
}
#[cfg(all(unix, test))]
mod tests {
    use super::*;
    use std::os::unix::fs::{OpenOptionsExt, symlink};
    #[test]
    fn credential_reader_requires_private_regular_bounded_input() -> Result<()> {
        let root = std::env::temp_dir().join(format!("orium-credential-{}", std::process::id()));
        std::fs::create_dir(&root)?;
        let result = (|| -> Result<()> {
            let path = root.join("profile");
            let mut file = std::fs::OpenOptions::new()
                .create_new(true)
                .write(true)
                .mode(0o600)
                .open(&path)?;
            use std::io::Write;
            file.write_all(b"test-only credential fixture")?;
            assert_eq!(
                read_private(&path)?.as_slice(),
                b"test-only credential fixture"
            );
            symlink(&path, root.join("link"))?;
            assert!(read_private(&root.join("link")).is_err());
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644))?;
            assert!(read_private(&path).is_err());
            Ok(())
        })();
        let _ = std::fs::remove_dir_all(root);
        result
    }
}
