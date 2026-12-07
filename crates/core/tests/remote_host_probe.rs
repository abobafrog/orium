//! Explicit owner-approved deployment probe. No credentials in logs or source.
use anyhow::{Context, Result, ensure};
#[tokio::test]
#[ignore = "requires explicit owner-approved remote Host bootstrap path"]
async fn owner_approved_host_keeps_tls_pin_and_rejects_unknown_device_key() -> Result<()> {
    let path =
        std::env::var("ORIUM_TEST_REMOTE_BOOTSTRAP").context("set private bootstrap path")?;
    let bootstrap: zvyaz_core::pairing::Bootstrap = zvyaz_protocol::read_json(&path)?;
    bootstrap.validate()?;
    let identity = zvyaz_core::generate_identity()?;
    let config = zvyaz_core::ClientConfig {
        relay: bootstrap.relay.clone(),
        direct_address: None,
        relay_fallback: false,
        username: bootstrap.username.clone(),
        host_fingerprint: bootstrap.host_fingerprint.clone(),
        private_key: identity.private_key.clone(),
        allowed_ports: bootstrap.allowed_ports.clone(),
        tmux_session: bootstrap.tmux_session.clone(),
    };
    let result = tokio::time::timeout(
        std::time::Duration::from_secs(30),
        zvyaz_core::Session::connect(&config),
    )
    .await?;
    let error = match result {
        Ok(_) => anyhow::bail!("unapproved fresh key was accepted"),
        Err(e) => e,
    };
    ensure!(
        error.to_string() == "SSH key was not authorized on Mac",
        "probe did not reach SSH public-key rejection: {error}"
    );
    eprintln!(
        "Owner-approved remote Host: WSS/TLS + pinned SSH reached; unapproved ephemeral key rejected. No authenticated shell claimed."
    );
    Ok(())
}

#[test]
#[ignore = "requires explicit owner-approved operator SSH session to Linux"]
fn owner_approved_linux_read_only_tool_commands() -> Result<()> {
    use zvyaz_core::workspace::LinuxTool;
    let socket = std::env::var("ORIUM_TEST_SSH_CONTROL")?;
    let host = std::env::var("ORIUM_TEST_SSH_HOST")?;
    ensure!(
        !host.is_empty()
            && host.len() <= 200
            && host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"@.-".contains(&b)),
        "invalid SSH destination"
    );
    let port = std::env::var("ORIUM_TEST_SSH_PORT")?.parse::<u16>()?;
    for (tool, marker, limit) in [
        (LinuxTool::Processes, "PID", 41),
        (LinuxTool::Ports, "State", 81),
        (LinuxTool::Docker, "NAMES", 41),
        (LinuxTool::Summary, "Mem:", 64),
        (LinuxTool::Metrics, "@cpu_b", 2048),
    ] {
        let quoted = tool.command().replace('\'', "'\\''");
        let command = format!("/usr/bin/timeout 8s /bin/sh -c '{quoted}'");
        let result = std::process::Command::new("/usr/bin/ssh")
            .args([
                "-S",
                &socket,
                "-o",
                "BatchMode=yes",
                "-o",
                "StrictHostKeyChecking=yes",
                "-o",
                "ConnectTimeout=8",
                "-p",
                &port.to_string(),
                &host,
                &command,
            ])
            .output()?;
        ensure!(result.status.success(), "read-only Linux adapter failed");
        ensure!(
            result.stdout.len() <= 32768,
            "adapter output exceeded wire limit"
        );
        let text = std::str::from_utf8(&result.stdout)?;
        ensure!(
            text.contains(marker) && text.lines().count() <= limit,
            "adapter columns/row bound missing"
        );
        if matches!(tool, LinuxTool::Metrics) {
            let value = zvyaz_core::linux_metrics::parse(text)
                .context("real Linux snapshot parse failed")?;
            let json = serde_json::to_value(value)?;
            ensure!(json["cpu_percent"].as_f64().is_some(), "missing CPU delta");
            ensure!(
                json["memory_available"].as_u64().is_some(),
                "missing MemAvailable"
            );
            ensure!(
                json["disk_total"].as_u64().is_some(),
                "missing disk counters"
            );
            eprintln!("Real Linux structured CPU/memory/disk snapshot parsed");
        }
        eprintln!(
            "Linux read-only adapter passed: {} rows, {} bytes",
            text.lines().count(),
            result.stdout.len()
        );
    }
    Ok(())
}
