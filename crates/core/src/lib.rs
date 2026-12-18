//! End-to-end SSH, terminal and loopback forwarding. No UI or platform secrets.
pub mod git_inspect;
pub mod linux_metrics;
pub mod screen_preview;
mod tool_failure;
pub mod traffic;
use anyhow::{Result, ensure};
use russh::{
    Channel, ChannelMsg, client,
    keys::{Algorithm, HashAlg, PrivateKey, PrivateKeyWithHashAlg, PublicKeyOrCertificate},
};
use serde::{Deserialize, Serialize};
use std::{sync::Arc, time::Duration};
use tokio::{
    net::TcpListener,
    sync::{Semaphore, mpsc, watch},
    task::JoinHandle,
};
use tokio_util::sync::CancellationToken;
use zeroize::Zeroize;
use zvyaz_protocol::{RelayCredentials, Role};

pub mod enrollment;
pub mod files;
pub mod pairing;
pub mod qr_issuer;
pub mod workspace;

#[derive(Clone, Serialize, Deserialize, Zeroize)]
#[zeroize(drop)]
pub struct ClientConfig {
    pub relay: RelayCredentials,
    #[serde(default)]
    #[zeroize(skip)]
    pub direct_address: Option<std::net::SocketAddr>,
    #[serde(default)]
    pub relay_fallback: bool,
    pub username: String,
    pub host_fingerprint: String,
    pub private_key: String,
    #[serde(default)]
    pub allowed_ports: Vec<u16>,
    #[serde(default)]
    pub tmux_session: Option<String>,
}
impl ClientConfig {
    pub fn validate(&self) -> Result<()> {
        if self.direct_address.is_none() || self.relay_fallback {
            self.relay.validate()?;
        }
        ensure!(
            !self.relay_fallback || self.direct_address.is_some(),
            "fallback requires an explicit LAN endpoint"
        );
        if let Some(address) = self.direct_address {
            ensure!(
                zvyaz_protocol::lan::permitted(address),
                "direct endpoint must be numeric private/loopback"
            );
        }
        ensure!(
            !self.username.is_empty()
                && self.username.len() <= 64
                && self
                    .username
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"_-.".contains(&c)),
            "invalid macOS user"
        );
        ensure!(
            self.host_fingerprint.starts_with("SHA256:") && self.host_fingerprint.len() == 50,
            "SHA256 host fingerprint required from independent Mac source"
        );
        ensure!(self.private_key.len() <= 16 * 1024, "private key too large");
        ensure!(
            self.allowed_ports.len() <= 8 && !self.allowed_ports.contains(&0),
            "at most eight nonzero destination ports allowed"
        );
        if let Some(name) = &self.tmux_session {
            validate_session_name(name)?;
        }
        Ok(())
    }
}
pub fn validate_session_name(name: &str) -> Result<()> {
    ensure!(
        !name.is_empty()
            && !name.starts_with('-')
            && name.len() <= 48
            && name
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"_-".contains(&c)),
        "tmux name must contain letters, digits, underscore or dash, without a leading dash"
    );
    Ok(())
}

pub struct PinHost {
    expected: String,
    key_seen: Option<Arc<std::sync::atomic::AtomicBool>>,
}
impl client::Handler for PinHost {
    type Error = russh::Error;
    async fn check_server_key(
        &mut self,
        key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        if let Some(seen) = &self.key_seen {
            seen.store(true, std::sync::atomic::Ordering::SeqCst);
        }
        Ok(match key {
            PublicKeyOrCertificate::PublicKey { key, .. } => {
                key.fingerprint(HashAlg::Sha256).to_string() == self.expected
            }
            _ => false,
        })
    }
}

pub struct Session {
    pub(crate) traffic: Arc<traffic::Counters>,
    handle: Arc<client::Handle<PinHost>>,
    _transport: zvyaz_transport::Connection,
    allowed_ports: Vec<u16>,
}
impl Session {
    pub async fn connect(config: &ClientConfig) -> Result<Self> {
        Self::connect_observed(config, Arc::new(traffic::Counters::default())).await
    }
    pub(crate) async fn connect_observed(
        config: &ClientConfig,
        traffic: Arc<traffic::Counters>,
    ) -> Result<Self> {
        config.validate()?;
        let key = PrivateKey::from_openssh(config.private_key.as_bytes())?;
        ensure!(
            key.algorithm() == Algorithm::Ed25519 && !key.is_encrypted(),
            "use a dedicated Ed25519 key protected by Keychain"
        );
        let mut transport = if let Some(address) = config.direct_address {
            match zvyaz_transport::connect_direct(address).await {
                Ok(transport) => transport,
                // Only a failed TCP delivery may select the explicitly enabled
                // WSS route. SSH pin/auth failures below NEVER trigger fallback.
                Err(_) if config.relay_fallback => {
                    zvyaz_transport::connect(&config.relay, Role::Phone).await?
                }
                Err(error) => return Err(error),
            }
        } else {
            zvyaz_transport::connect(&config.relay, Role::Phone).await?
        };
        let ssh_config = client::Config {
            window_size: 256 * 1024,
            maximum_packet_size: 32 * 1024,
            channel_buffer_size: 8,
            keepalive_interval: Some(Duration::from_secs(15)),
            keepalive_max: 3,
            ..Default::default()
        };
        let ssh_config = Arc::new(ssh_config);
        let mut may_fallback = config.relay_fallback && transport.metrics().direct;
        let mut handle = loop {
            let seen = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let result = tokio::time::timeout(
                Duration::from_secs(if may_fallback { 5 } else { 15 }),
                client::connect_stream(
                    ssh_config.clone(),
                    transport.take_stream(),
                    PinHost {
                        expected: config.host_fingerprint.clone(),
                        key_seen: Some(seen.clone()),
                    },
                ),
            )
            .await;
            let network_failure = matches!(
                &result,
                Err(_)
                    | Ok(Err(russh::Error::IO(_)
                        | russh::Error::Disconnect
                        | russh::Error::HUP
                        | russh::Error::ConnectionTimeout))
            );
            if may_fallback && network_failure && !seen.load(std::sync::atomic::Ordering::SeqCst) {
                // A VPN/proxy can acknowledge TCP before any SSH host identity
                // arrives. Only a pre-key network failure may use the opted-in
                // Relay. Every presented key (including a rejected key) blocks
                // this fallback; SSH authentication below never selects it.
                may_fallback = false;
                drop(transport);
                transport = zvyaz_transport::connect(&config.relay, Role::Phone).await?;
                continue;
            }
            break result??;
        };
        let auth = tokio::time::timeout(
            Duration::from_secs(15),
            handle.authenticate_publickey(
                &config.username,
                PrivateKeyWithHashAlg::new(Arc::new(key), None),
            ),
        )
        .await??;
        ensure!(auth.success(), "SSH key was not authorized on Mac");
        Ok(Self {
            handle: Arc::new(handle),
            traffic,
            _transport: transport,
            allowed_ports: config.allowed_ports.clone(),
        })
    }
    pub async fn terminal(
        &self,
        cols: u32,
        rows: u32,
        tmux: Option<&str>,
    ) -> Result<Channel<client::Msg>> {
        validate_size(cols, rows)?;
        let channel = self.handle.channel_open_session().await?;
        channel
            .request_pty(true, "xterm-256color", cols, rows, 0, 0, &[])
            .await?;
        if let Some(name) = tmux {
            validate_session_name(name)?;
            // Strict allowlist means no shell metacharacters can enter this command.
            channel
                .exec(true, format!("tmux new-session -A -s {name}"))
                .await?;
        } else {
            channel.request_shell(true).await?;
        }
        Ok(channel)
    }
    pub async fn forward(&self, remote_port: u16) -> Result<Tunnel> {
        ensure!(
            self.allowed_ports.contains(&remote_port),
            "destination has not been approved"
        );
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let port = listener.local_addr()?.port();
        let handle = self.handle.clone();
        let stop = CancellationToken::new();
        let cancel = stop.clone();
        let traffic = self.traffic.clone();
        let task = tokio::spawn(async move {
            let limit = Arc::new(Semaphore::new(16));
            let mut streams = tokio::task::JoinSet::new();
            loop {
                tokio::select! {
                    _ = cancel.cancelled() => break,
                    _ = streams.join_next(), if !streams.is_empty() => {},
                    accepted = listener.accept() => {
                        let Ok((local, source)) = accepted else { break; };
                        let Ok(permit) = limit.clone().try_acquire_owned() else { drop(local); continue; };
                        let handle = handle.clone();let traffic=traffic.clone();
                        streams.spawn(async move {
                            let _permit = permit;
                            let channel = tokio::time::timeout(Duration::from_secs(10), handle.channel_open_direct_tcpip("127.0.0.1", remote_port as u32, source.ip().to_string(), source.port() as u32)).await??;
                            let mut local=traffic::ProjectStream::new(local,traffic);
                            let mut remote = channel.into_stream();
                            tokio::io::copy_bidirectional(&mut local, &mut remote).await?;
                            anyhow::Ok(())
                        });
                    }
                }
            }
            streams.abort_all();
            while streams.join_next().await.is_some() {}
        });
        Ok(Tunnel { port, stop, task })
    }
    pub async fn disconnect(&self) {
        let _ = self
            .handle
            .disconnect(russh::Disconnect::ByApplication, "", "")
            .await;
    }
}

pub struct Tunnel {
    pub port: u16,
    stop: CancellationToken,
    task: JoinHandle<()>,
}
impl Drop for Tunnel {
    fn drop(&mut self) {
        self.stop.cancel();
        self.task.abort();
    }
}
pub fn validate_size(cols: u32, rows: u32) -> Result<()> {
    ensure!(
        (1..=500).contains(&cols) && (1..=300).contains(&rows),
        "terminal size out of bounds"
    );
    Ok(())
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Input { data: String },
    Resize { cols: u32, rows: u32 },
}
#[derive(Serialize, Debug)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    State { value: String },
    Output { data: String },
    Tunnel { remote_port: u16, local_port: u16 },
    Error { message: String },
}

/// A session is only reattached automatically when the caller supplied a tmux
/// session. We never replay terminal input or arbitrary shell commands.
pub async fn run(
    config: ClientConfig,
    commands: mpsc::Receiver<Command>,
    events: mpsc::Sender<Event>,
    stop: CancellationToken,
) {
    let (_network_tx, network) = watch::channel(true);
    run_with_network(config, commands, events, stop, network).await;
}

/// Platform adapters only report path availability/changes. This never changes
/// routing, DNS policy, TLS trust or SSH identity; repeated reports coalesce.
pub async fn run_with_network(
    config: ClientConfig,
    mut commands: mpsc::Receiver<Command>,
    events: mpsc::Sender<Event>,
    stop: CancellationToken,
    mut network: watch::Receiver<bool>,
) {
    let mut attempt: u32 = 0;
    let mut cols = 80;
    let mut rows = 24;
    let mut network_open = true;
    loop {
        if network_open && !*network.borrow_and_update() {
            if !emit(
                &events,
                &stop,
                Event::State {
                    value: "waiting_network".into(),
                },
            )
            .await
            {
                return;
            }
            loop {
                tokio::select! {
                    _ = stop.cancelled() => return,
                    changed = network.changed() => {
                        if changed.is_err() { network_open = false; break; }
                        if *network.borrow_and_update() { break; }
                    }
                    command = commands.recv() => match command {
                        Some(Command::Resize { cols: c, rows: r }) if validate_size(c,r).is_ok() => { cols=c; rows=r; },
                        Some(_) => {}, // Never buffer offline input.
                        None => return,
                    }
                }
            }
        }
        if !emit(
            &events,
            &stop,
            Event::State {
                value: "connecting".into(),
            },
        )
        .await
        {
            return;
        }
        let started = std::time::Instant::now();
        let result = tokio::select! {
            biased;
            _ = stop.cancelled() => return,
            result = active(&config, &mut commands, &events, &mut cols, &mut rows) => Some(result),
            changed = network.changed(), if network_open => {
                if changed.is_err() { network_open = false; }
                None
            },
        };
        // Never allow keystrokes queued for a dead session into a new session.
        for _ in 0..commands.max_capacity() {
            match commands.try_recv() {
                Ok(Command::Resize { cols: c, rows: r }) if validate_size(c, r).is_ok() => {
                    cols = c;
                    rows = r;
                }
                Ok(_) => {}
                Err(_) => break,
            }
        }
        if stop.is_cancelled() || commands.is_closed() {
            return;
        }
        let Some(result) = result else {
            if config.tmux_session.is_none() {
                emit(
                    &events,
                    &stop,
                    Event::State {
                        value: "disconnected".into(),
                    },
                )
                .await;
                return;
            }
            attempt = 0;
            if !emit(
                &events,
                &stop,
                Event::State {
                    value: "reconnecting".into(),
                },
            )
            .await
            {
                return;
            }
            continue;
        };
        let permanent = result.as_ref().err().is_some_and(|error| {
            !zvyaz_transport::retryable(error)
                || matches!(
                    error.downcast_ref::<russh::Error>(),
                    Some(russh::Error::UnknownKey)
                )
                || error.to_string() == "SSH key was not authorized on Mac"
        });
        let message = if let Some(failure) = result
            .as_ref()
            .err()
            .and_then(|e| e.downcast_ref::<zvyaz_transport::Failure>())
        {
            failure.to_string()
        } else if result.is_ok() {
            "Remote session closed".into()
        } else {
            "Connection failed: verify relay, pinned host key and SSH authorization".into()
        };
        if !emit(&events, &stop, Event::Error { message }).await {
            return;
        }
        if permanent || config.tmux_session.is_none() {
            emit(
                &events,
                &stop,
                Event::State {
                    value: "disconnected".into(),
                },
            )
            .await;
            return;
        }
        if !emit(
            &events,
            &stop,
            Event::State {
                value: "reconnecting".into(),
            },
        )
        .await
        {
            return;
        }
        if started.elapsed() > Duration::from_secs(60) {
            attempt = 0;
        }
        tokio::select! {
            _ = stop.cancelled() => return,
            _ = tokio::time::sleep(zvyaz_transport::backoff(attempt)) => {},
            changed = network.changed(), if network_open => {
                if changed.is_err() { network_open = false; }
                attempt = 0;
                continue;
            },
        }
        attempt = attempt.saturating_add(1);
    }
}

async fn emit(events: &mpsc::Sender<Event>, stop: &CancellationToken, event: Event) -> bool {
    tokio::select! {
        biased;
        _ = stop.cancelled() => false,
        result = events.send(event) => result.is_ok(),
    }
}
async fn active(
    config: &ClientConfig,
    commands: &mut mpsc::Receiver<Command>,
    events: &mpsc::Sender<Event>,
    cols: &mut u32,
    rows: &mut u32,
) -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    let session = Session::connect(config).await?;
    let mut stale_input = false;
    while let Ok(command) = commands.try_recv() {
        match command {
            Command::Resize { cols: c, rows: r } => {
                validate_size(c, r)?;
                *cols = c;
                *rows = r;
            }
            Command::Input { .. } => stale_input = true,
        }
    }
    if stale_input {
        events.send(Event::Error { message: "Input entered while disconnected was discarded; enter it again after connection".into() }).await?;
    }
    let terminal = session
        .terminal(*cols, *rows, config.tmux_session.as_deref())
        .await?;
    let mut tunnels = Vec::new();
    for &port in &config.allowed_ports {
        let tunnel = session.forward(port).await?;
        events
            .send(Event::Tunnel {
                remote_port: port,
                local_port: tunnel.port,
            })
            .await?;
        tunnels.push(tunnel);
    }
    // Setup can block on PTY/tunnel requests after SSH authentication. Drop
    // keystrokes accumulated during that interval as well, before announcing
    // a new connected session. Never replay an old command after reconnect.
    let mut late_input = false;
    for _ in 0..commands.max_capacity() {
        match commands.try_recv() {
            Ok(Command::Input { .. }) => late_input = true,
            Ok(Command::Resize { cols: c, rows: r }) => {
                validate_size(c, r)?;
                *cols = c;
                *rows = r;
            }
            Err(_) => break,
        }
    }
    ensure!(commands.is_empty(), "input queue busy during reconnect");
    if late_input {
        events.send(Event::Error { message: "Input entered while disconnected was discarded; enter it again after connection".into() }).await?;
    }
    terminal.window_change(*cols, *rows, 0, 0).await?;
    events
        .send(Event::State {
            value: "connected".into(),
        })
        .await?;
    let (mut output, input) = terminal.split();
    loop {
        tokio::select! {
            msg = output.wait() => match msg {
                Some(ChannelMsg::Data { data }) | Some(ChannelMsg::ExtendedData { data, .. }) => {
                    // Bound every FFI event, including output from an untrusted SSH server.
                    for chunk in data.chunks(16 * 1024) { events.send(Event::Output { data: STANDARD.encode(chunk) }).await?; }
                }
                Some(ChannelMsg::Failure) => anyhow::bail!("remote PTY/shell request rejected"),
                Some(ChannelMsg::Eof) | Some(ChannelMsg::Close) | None => break,
                _ => {},
            },
            command = commands.recv() => match command {
                Some(Command::Input { data }) => {
                    ensure!(data.len() <= 24 * 1024, "input too large");
                    let bytes = STANDARD.decode(data)?;
                    input.data(bytes.as_slice()).await?;
                }
                Some(Command::Resize { cols: c, rows: r }) => {
                    validate_size(c, r)?; *cols = c; *rows = r;
                    input.window_change(c, r, 0, 0).await?;
                }
                None => break,
            }
        }
    }
    if let Some(failure) = session._transport.failure() {
        return Err(failure.into());
    }
    session.disconnect().await;
    Ok(())
}

#[derive(Serialize, Deserialize, Zeroize)]
#[zeroize(drop)]
pub struct Identity {
    pub private_key: String,
    pub public_key: String,
}
pub fn generate_identity() -> Result<Identity> {
    let key = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
    Ok(Identity {
        private_key: key
            .to_openssh(russh::keys::ssh_key::LineEnding::LF)?
            .to_string(),
        public_key: key.public_key().to_openssh()?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_shell_injection_and_unbounded_sizes() {
        for bad in ["x; id", "$(id)", "-x", "x:y", ""] {
            assert!(validate_session_name(bad).is_err());
        }
        assert!(validate_size(0, 24).is_err());
        assert!(validate_size(80, 24).is_ok());
    }

    #[tokio::test]
    async fn cancellation_interrupts_a_full_event_queue() {
        let (events, _reader_not_polling) = mpsc::channel(1);
        events
            .send(Event::State {
                value: "occupied".into(),
            })
            .await
            .unwrap();
        let stop = CancellationToken::new();
        let cancel = stop.clone();
        let blocked = tokio::spawn(async move {
            emit(
                &events,
                &cancel,
                Event::State {
                    value: "connecting".into(),
                },
            )
            .await
        });
        stop.cancel();
        assert!(
            !tokio::time::timeout(Duration::from_secs(1), blocked)
                .await
                .unwrap()
                .unwrap()
        );
    }
}
