//! Offline admin command, never an HTTP endpoint. Consistent SQLite snapshot.
use anyhow::{Result, ensure};
use rusqlite::{Connection, OpenFlags};
use std::path::Path;
pub fn create(source: &Path, destination: &Path) -> Result<()> {
    ensure!(source != destination, "backup destination must differ");
    let source = Connection::open_with_flags(source, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    source.busy_timeout(std::time::Duration::from_secs(3))?;
    // SQLite VACUUM INTO accepts an existing empty file. Create it exclusively
    // first so it is 0600 throughout and cannot overwrite a user's backup.
    zvyaz_protocol::write_secret(destination, &[])?;
    let output = destination
        .to_str()
        .ok_or_else(|| anyhow::anyhow!("invalid backup path"))?;
    source.execute("VACUUM INTO ?1", [output])?;
    std::fs::File::open(destination)?.sync_all()?;
    let verify = Connection::open_with_flags(destination, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let check: String = verify.query_row("PRAGMA quick_check", [], |row| row.get(0))?;
    ensure!(check == "ok", "backup integrity check failed");
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn live_snapshot_is_consistent_private_and_never_overwrites() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let db = folder.path().join("relay.sqlite");
        let backup = folder.path().join("backup.sqlite");
        let store = crate::Store::open(db.to_str().unwrap())?;
        let route = store.provision()?;
        create(&db, &backup)?;
        let bytes = std::fs::read(&backup)?;
        assert!(create(&db, &backup).is_err());
        assert_eq!(std::fs::read(&backup)?, bytes);
        store.revoke(&route.route)?;
        let copy = crate::Store::open(backup.to_str().unwrap())?;
        assert!(copy.authorize(
            &route.route,
            zvyaz_protocol::Role::Phone,
            &route.phone_token
        )?);
        assert!(!store.authorize(
            &route.route,
            zvyaz_protocol::Role::Phone,
            &route.phone_token
        )?);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(&backup)?.permissions().mode() & 0o777,
                0o600
            );
        }
        Ok(())
    }
}
