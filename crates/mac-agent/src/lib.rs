pub mod host_config;
pub mod lan;
pub mod linux_monitor;
pub mod observation;
pub mod systemd_credential;
pub mod windows_gui;
pub mod windows_install;
pub mod windows_profile;
use anyhow::Result;
use std::net::SocketAddr;
use tokio::{net::TcpStream, sync::watch};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    Connecting,
    RelayPeerReady,
    Forwarding,
    Retrying,
    Failed,
    Stopped,
}
impl Status {
    pub fn code(self) -> &'static str {
        match self {
            Self::Connecting => "connecting",
            Self::RelayPeerReady => "relay_peer_ready",
            Self::Forwarding => "forwarding",
            Self::Retrying => "retrying",
            Self::Failed => "failed",
            Self::Stopped => "stopped",
        }
    }
}
fn report(status: &Option<watch::Sender<Status>>, value: Status) {
    if let Some(status) = status {
        status.send_replace(value);
    }
}
use tokio_util::sync::CancellationToken;
use zvyaz_protocol::{RelayCredentials, Role};

/// No destination comes from the relay. Only the local SSH service is reachable.
pub async fn run(
    credentials: RelayCredentials,
    ssh: SocketAddr,
    stop: CancellationToken,
) -> Result<()> {
    run_with_status(credentials, ssh, stop, None).await
}
pub async fn run_with_status(
    credentials: RelayCredentials,
    ssh: SocketAddr,
    stop: CancellationToken,
    status: Option<watch::Sender<Status>>,
) -> Result<()> {
    run_observed(credentials, ssh, stop, status, None).await
}
pub async fn run_observed(
    credentials: RelayCredentials,
    ssh: SocketAddr,
    stop: CancellationToken,
    status: Option<watch::Sender<Status>>,
    observation: Option<std::sync::Arc<observation::Observation>>,
) -> Result<()> {
    anyhow::ensure!(
        ssh.ip().is_loopback(),
        "SSH target must be numeric loopback"
    );
    credentials.validate()?;
    static NEXT_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
    let session_id = NEXT_ID.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let mut generation = 0u64;
    let mut attempt = 0;
    loop {
        if let Some(observation) = &observation {
            observation.attempt();
        }
        report(&status, Status::Connecting);
        let started = std::time::Instant::now();
        generation += 1;
        let mut connected = None;
        let result = tokio::select! {
            _ = stop.cancelled() => None,
            result = session(&credentials, ssh, &status,observation.as_ref(),&mut connected) => Some(result),
        };
        let reason = match &result {
            None => "local_cancel".to_owned(),
            Some(Ok(())) => "bridge_eof".to_owned(),
            Some(Err(e)) => e
                .downcast_ref::<zvyaz_transport::Failure>()
                .map(ToString::to_string)
                .unwrap_or_else(|| "bridge_error".into()),
        };
        use std::io::Write;
        let _ = writeln!(
            std::io::stderr(),
            "{}",
            serde_json::json!({
                "event":"mac_bridge_end","session_id":session_id,"generation":generation,
                "transport":"relay","disconnect_reason":reason,"lifetime_ms":connected.map(|t:std::time::Instant|t.elapsed().as_millis())
            })
        );
        let Some(result) = result else {
            report(&status, Status::Stopped);
            return Ok(());
        };
        if let Some(observation) = &observation {
            observation.finish();
            if result.is_err() {
                observation.error();
            }
        }
        if let Err(error) = &result {
            if let Some(failure) = error.downcast_ref::<zvyaz_transport::Failure>() {
                eprintln!("{failure}");
            }
            if !zvyaz_transport::retryable(error) {
                report(&status, Status::Failed);
                return result;
            }
        }
        // Avoid reconnect storms after quick successful handshakes/disconnects.
        if started.elapsed() > std::time::Duration::from_secs(60) {
            attempt = 0;
        }
        report(&status, Status::Retrying);
        eprintln!("Remote transport unavailable; retrying");
        tokio::select! { _ = stop.cancelled() => { report(&status,Status::Stopped); return Ok(()); }, _ = tokio::time::sleep(zvyaz_transport::backoff(attempt)) => {} }
        attempt = attempt.saturating_add(1);
    }
}
async fn session(
    credentials: &RelayCredentials,
    ssh: SocketAddr,
    status: &Option<watch::Sender<Status>>,
    observation: Option<&std::sync::Arc<observation::Observation>>,
    connected: &mut Option<std::time::Instant>,
) -> Result<()> {
    let mut relay = zvyaz_transport::connect(credentials, Role::Mac).await?;
    if let Some(observation) = observation {
        observation.attach(relay.metrics_handle());
    }
    report(status, Status::RelayPeerReady);
    let mut local =
        tokio::time::timeout(std::time::Duration::from_secs(5), TcpStream::connect(ssh)).await??;
    local.set_nodelay(true)?;
    *connected = Some(std::time::Instant::now());
    report(status, Status::Forwarding);
    let copied = tokio::io::copy_bidirectional(&mut relay.stream, &mut local).await;
    if let Some(failure) = relay.failure() {
        return Err(failure.into());
    }
    copied?;
    Ok(())
}

pub mod windows_ssh;
