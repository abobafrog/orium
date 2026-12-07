//! Per-user binary installation only. Never configures SSH, services, PATH or VPN.
use anyhow::Result;
#[cfg(any(windows, test))]
use anyhow::ensure;
#[cfg(any(windows, test))]
use std::{
    fs,
    io::{Read, Write},
    path::Path,
};
#[cfg(any(windows, test))]
const BINARY_LIMIT: u64 = 128 * 1024 * 1024;
#[cfg(any(windows, test))]
fn regular(path: &Path) -> Result<fs::Metadata> {
    let meta = fs::symlink_metadata(path)?;
    ensure!(
        meta.is_file() && !meta.file_type().is_symlink(),
        "expected a regular binary"
    );
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        ensure!(
            meta.file_attributes() & 0x400 == 0,
            "reparse-point binary refused"
        );
    }
    ensure!(
        meta.len() > 0 && meta.len() <= BINARY_LIMIT,
        "binary size out of bounds"
    );
    Ok(meta)
}
#[cfg(any(windows, test))]
fn same_file_contents(a: &Path, b: &Path) -> Result<bool> {
    if regular(a)?.len() != regular(b)?.len() {
        return Ok(false);
    }
    let mut a = fs::File::open(a)?;
    let mut b = fs::File::open(b)?;
    let mut left = [0; 65536];
    let mut right = [0; 65536];
    loop {
        let n = a.read(&mut left)?;
        b.read_exact(&mut right[..n])?;
        if left[..n] != right[..n] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
        }
    }
}
#[cfg(any(windows, test))]
fn copy_new(source: &Path, destination: &Path) -> Result<()> {
    regular(source)?;
    if destination.exists() {
        ensure!(
            same_file_contents(source, destination)?,
            "a different binary is installed at this version; existing installation preserved"
        );
        return Ok(());
    }
    let mut input = fs::File::open(source)?;
    let mut output = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(destination)?;
    let result = (|| -> Result<()> {
        let count = std::io::copy(
            &mut std::io::Read::by_ref(&mut input).take(BINARY_LIMIT + 1),
            &mut output,
        )?;
        ensure!(
            count > 0 && count <= BINARY_LIMIT,
            "binary size changed during copy"
        );
        output.flush()?;
        output.sync_all()?;
        ensure!(
            same_file_contents(source, destination)?,
            "installed copy differs from source"
        );
        Ok(())
    })();
    if result.is_err() {
        drop(output);
        let _ = fs::remove_file(destination);
    }
    result
}
pub fn installation_version() -> &'static str {
    option_env!("ORIUM_HOST_BUILD_ID").unwrap_or(env!("CARGO_PKG_VERSION"))
}
#[cfg(windows)]
pub fn install() -> Result<std::path::PathBuf> {
    use std::{os::windows::fs::MetadataExt, path::PathBuf};
    let root = PathBuf::from(
        std::env::var_os("LOCALAPPDATA")
            .ok_or_else(|| anyhow::anyhow!("LOCALAPPDATA is missing"))?,
    );
    ensure!(root.is_absolute(), "LOCALAPPDATA must be absolute");
    let version = installation_version();
    ensure!(
        !version.is_empty()
            && version.len() <= 64
            && version
                .bytes()
                .all(|v| v.is_ascii_alphanumeric() || matches!(v, b'.' | b'-' | b'_')),
        "invalid installation build identifier"
    );
    let destination = root.join("ORIUM").join("versions").join(version);
    let mut current = PathBuf::new();
    for component in destination.components() {
        current.push(component);
        if !current.exists() {
            fs::create_dir(&current)?;
        }
        let meta = fs::symlink_metadata(&current)?;
        ensure!(
            meta.is_dir() && !meta.file_type().is_symlink() && meta.file_attributes() & 0x400 == 0,
            "installation path contains a reparse point or non-directory"
        );
    }
    let target = destination.join("orium-host.exe");
    copy_new(&std::env::current_exe()?, &target)?;
    Ok(target)
}
#[cfg(not(windows))]
pub fn install() -> Result<std::path::PathBuf> {
    anyhow::bail!("per-user installation is currently available only on Windows")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exclusive_install_is_idempotent_and_preserves_a_different_existing_binary() {
        let root = std::env::temp_dir().join(format!(
            "orium-install-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&root).unwrap();
        let source = root.join("source");
        let dest = root.join("installed");
        fs::write(&source, b"test binary fixture").unwrap();
        copy_new(&source, &dest).unwrap();
        copy_new(&source, &dest).unwrap();
        fs::write(&source, b"different fixture").unwrap();
        assert!(copy_new(&source, &dest).is_err());
        assert_eq!(fs::read(&dest).unwrap(), b"test binary fixture");
        fs::write(&source, []).unwrap();
        assert!(copy_new(&source, &root.join("empty")).is_err());
        assert!(!root.join("empty").exists());
        fs::remove_dir_all(root).unwrap();
    }
    #[cfg(unix)]
    #[test]
    fn destination_symlink_is_never_followed_or_overwritten() {
        let root = std::env::temp_dir().join(format!("orium-install-link-{}", std::process::id()));
        fs::create_dir(&root).unwrap();
        let source = root.join("source");
        fs::write(&source, b"fixture").unwrap();
        let destination = root.join("link");
        std::os::unix::fs::symlink(&source, &destination).unwrap();
        assert!(copy_new(&source, &destination).is_err());
        assert_eq!(fs::read(&source).unwrap(), b"fixture");
        fs::remove_dir_all(root).unwrap();
    }
}
