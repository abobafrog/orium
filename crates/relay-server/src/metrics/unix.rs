//! Owner-only local adapter. Never bind a TCP metrics listener.
use anyhow::{Result, ensure};
use std::{path::Path, sync::Arc};
use tokio::{
    io::AsyncWriteExt,
    net::{UnixListener, UnixStream},
    sync::Semaphore,
};
use tokio_util::sync::CancellationToken;
struct FileGuard(std::path::PathBuf, u64);
impl Drop for FileGuard {
    fn drop(&mut self) {
        use std::os::unix::fs::MetadataExt;
        if std::fs::symlink_metadata(&self.0).is_ok_and(|m| m.ino() == self.1) {
            let _ = std::fs::remove_file(&self.0);
        }
    }
}
pub async fn serve(state: crate::AppState, path: &Path, stop: CancellationToken) -> Result<()> {
    use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
    ensure!(path.is_absolute(), "metrics path must be absolute");
    let parent = path
        .parent()
        .ok_or_else(|| anyhow::anyhow!("metrics parent missing"))?;
    let info = std::fs::symlink_metadata(parent)?;
    let uid = unsafe { libc::geteuid() };
    ensure!(
        info.is_dir()
            && !info.file_type().is_symlink()
            && info.uid() == uid
            && info.mode() & 0o077 == 0,
        "metrics requires an owner-only directory"
    );
    if let Ok(info) = std::fs::symlink_metadata(path) {
        ensure!(
            info.file_type().is_socket() && info.uid() == uid,
            "unsafe existing metrics endpoint"
        );
        ensure!(
            std::os::unix::net::UnixStream::connect(path).is_err(),
            "metrics endpoint already active"
        );
        std::fs::remove_file(path)?;
    }
    let listener = UnixListener::bind(path)?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    let _file = FileGuard(path.to_owned(), std::fs::symlink_metadata(path)?.ino());
    let slots = Arc::new(Semaphore::new(4));
    let mut tasks = tokio::task::JoinSet::new();
    loop {
        tokio::select! {biased;_=stop.cancelled()=>break,Some(_)=tasks.join_next(),if !tasks.is_empty()=>{},incoming=listener.accept()=>{
            let (mut socket,_)=incoming?;let Ok(permit)=slots.clone().try_acquire_owned() else {continue};let state=state.clone();let cancel=stop.clone();
            tasks.spawn(async move {let _permit=permit;if !same_user(&socket,uid){return;}let text=state.prometheus();if text.len()>8192{return;}tokio::select!{_=cancel.cancelled()=>{},_=tokio::time::timeout(std::time::Duration::from_secs(1),socket.write_all(text.as_bytes()))=>{}}});
        }}
    }
    tasks.abort_all();
    while tasks.join_next().await.is_some() {}
    Ok(())
}
fn same_user(socket: &UnixStream, uid: u32) -> bool {
    socket.peer_cred().is_ok_and(|cred| cred.uid() == uid)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn exporter_refuses_shared_directory_and_preserves_regular_file() -> Result<()> {
        use std::os::unix::fs::PermissionsExt;
        let temp = tempfile::tempdir()?;
        let state = crate::AppState::new(Arc::new(crate::Store::open(":memory:")?));
        let path = temp.path().join("admin.sock");
        std::fs::set_permissions(temp.path(), std::fs::Permissions::from_mode(0o755))?;
        ensure!(
            serve(state.clone(), &path, CancellationToken::new())
                .await
                .is_err(),
            "shared parent accepted"
        );
        ensure!(!path.exists(), "refused exporter created a socket");
        std::fs::set_permissions(temp.path(), std::fs::Permissions::from_mode(0o700))?;
        std::fs::write(&path, b"preserve")?;
        ensure!(
            serve(state, &path, CancellationToken::new()).await.is_err(),
            "regular file overwritten"
        );
        ensure!(std::fs::read(&path)? == b"preserve", "existing data lost");
        Ok(())
    }
    #[tokio::test]
    async fn owner_socket_export_and_no_identity_data() -> Result<()> {
        use std::os::unix::fs::PermissionsExt;
        use tokio::io::AsyncReadExt;
        let temp = tempfile::tempdir()?;
        std::fs::set_permissions(temp.path(), std::fs::Permissions::from_mode(0o700))?;
        let path = temp.path().join("metrics.sock");
        let state = crate::AppState::new(Arc::new(crate::Store::open(":memory:")?));
        let stop = CancellationToken::new();
        let server_state = state.clone();
        let server_path = path.clone();
        let server_stop = stop.clone();
        let task =
            tokio::spawn(async move { serve(server_state, &server_path, server_stop).await });
        for _ in 0..50 {
            if path.exists() {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
        let mut socket = UnixStream::connect(&path).await?;
        let mut output = String::new();
        socket.read_to_string(&mut output).await?;
        ensure!(
            output.contains("orium_relay_uptime_seconds")
                && !output.contains("token")
                && !output.contains("route"),
            "unsafe/incomplete exporter"
        );
        ensure!(
            std::fs::metadata(&path)?.permissions().mode() & 0o777 == 0o600,
            "metrics permissions"
        );
        stop.cancel();
        task.await??;
        ensure!(!path.exists(), "metrics socket not cleaned");
        Ok(())
    }
}
