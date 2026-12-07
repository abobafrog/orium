//! Optional native Windows Forms shell. Networking and secrets stay in Rust.
use anyhow::Result;
#[cfg(windows)]
pub fn run() -> Result<()> {
    let windows = std::env::var_os("SystemRoot")
        .ok_or_else(|| anyhow::anyhow!("Windows directory missing"))?;
    let powershell =
        std::path::PathBuf::from(windows).join("System32/WindowsPowerShell/v1.0/powershell.exe");
    let status = std::process::Command::new(powershell)
        .args([
            "-NoProfile",
            "-STA",
            "-Command",
            include_str!("windows_gui.ps1"),
        ])
        .env("ORIUM_HOST_EXECUTABLE", std::env::current_exe()?)
        .status()?;
    anyhow::ensure!(
        status.success(),
        "Windows GUI unavailable or denied by local policy; no policy bypass attempted"
    );
    Ok(())
}
#[cfg(not(windows))]
pub fn run() -> Result<()> {
    anyhow::bail!("native Windows shell requires Windows")
}
