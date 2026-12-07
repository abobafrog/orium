use anyhow::Result;
use std::process::Command;
use zvyaz_protocol::Role;
use zvyaz_relay::{Provisioned, Store};
#[test]
fn cli_rotation_is_private_persistent_and_refuses_output_overwrite() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let database = temp.path().join("db");
    let first = temp.path().join("first.json");
    let second = temp.path().join("second.json");
    let command = Command::new(env!("CARGO_BIN_EXE_zvyaz-relay"))
        .args([
            "provision",
            database.to_str().unwrap(),
            first.to_str().unwrap(),
            "86400",
        ])
        .output()?;
    assert!(command.status.success());
    let original: Provisioned = serde_json::from_slice(&std::fs::read(&first)?)?;
    assert!(original.expires_at.is_some());
    let command = Command::new(env!("CARGO_BIN_EXE_zvyaz-relay"))
        .args([
            "rotate",
            database.to_str().unwrap(),
            &original.route,
            second.to_str().unwrap(),
        ])
        .output()?;
    assert!(command.status.success());
    let rotated: Provisioned = serde_json::from_slice(&std::fs::read(&second)?)?;
    assert_eq!(original.expires_at, rotated.expires_at);
    let db = Store::open(database.to_str().unwrap())?;
    assert!(!db.authorize(&original.route, Role::Phone, &original.phone_token)?);
    assert!(db.authorize(&rotated.route, Role::Phone, &rotated.phone_token)?);
    let command = Command::new(env!("CARGO_BIN_EXE_zvyaz-relay"))
        .args([
            "rotate",
            database.to_str().unwrap(),
            &original.route,
            second.to_str().unwrap(),
        ])
        .output()?;
    assert!(!command.status.success());
    assert!(db.authorize(&rotated.route, Role::Phone, &rotated.phone_token)?);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(second)?.permissions().mode() & 0o777,
            0o600
        );
    }
    Ok(())
}
