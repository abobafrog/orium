//! A real SSH protocol fixture (not the production SSH server). No system service,
//! user authorized_keys, login setting or external network is changed by tests.
use anyhow::Result;
use russh::{
    Channel, ChannelId, ChannelMsg, Pty,
    keys::{Algorithm, HashAlg, PrivateKey, PublicKey},
    server::{self, ChannelOpenHandle, Msg, VerifiedPublicKey},
};
use std::{sync::Arc, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    task::JoinHandle,
};
use tokio_util::sync::CancellationToken;
use zvyaz_core::{ClientConfig, Session, generate_identity};
use zvyaz_protocol::RelayCredentials;
use zvyaz_relay::{AppState, Store};

#[derive(Clone)]
struct SshFixture {
    authorized: PublicKey,
    web_port: u16,
    advertised_port: u16,
    report_resize: bool,
    screen_started: Arc<std::sync::atomic::AtomicUsize>,
    screen_closed: Arc<std::sync::atomic::AtomicUsize>,
    clipboard: Vec<u8>,
    writing: Option<ChannelId>,
    held_screens: std::collections::HashSet<ChannelId>,
}
impl server::Handler for SshFixture {
    type Error = anyhow::Error;
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: VerifiedPublicKey<'_>,
    ) -> Result<server::Auth> {
        Ok(if user == "tester" && key.public_key == &self.authorized {
            server::Auth::Accept
        } else {
            server::Auth::reject()
        })
    }
    async fn channel_open_session(
        &mut self,
        _channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut server::Session,
    ) -> Result<()> {
        reply.accept().await;
        Ok(())
    }
    async fn pty_request(
        &mut self,
        id: ChannelId,
        _term: &str,
        _cols: u32,
        _rows: u32,
        _x: u32,
        _y: u32,
        _modes: &[(Pty, u32)],
        session: &mut server::Session,
    ) -> Result<()> {
        session.channel_success(id)?;
        Ok(())
    }
    async fn shell_request(&mut self, id: ChannelId, session: &mut server::Session) -> Result<()> {
        session.channel_success(id)?;
        Ok(())
    }
    async fn channel_close(&mut self, id: ChannelId, session: &mut server::Session) -> Result<()> {
        if self.held_screens.remove(&id) {
            self.screen_closed
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
        session.close(id)?;
        Ok(())
    }
    async fn exec_request(
        &mut self,
        id: ChannelId,
        command: &[u8],
        session: &mut server::Session,
    ) -> Result<()> {
        if command == b"LC_ALL=en_US.UTF-8 /usr/bin/pbcopy" {
            self.writing = Some(id);
            self.clipboard.clear();
            session.channel_success(id)?;
            return Ok(());
        }
        if command == b"LC_ALL=en_US.UTF-8 /usr/bin/pbpaste -Prefer txt" {
            session.channel_success(id)?;
            if !self.clipboard.is_empty() {
                session.data(id, self.clipboard.clone())?;
            }
            session.exit_status_request(id, 0)?;
            session.eof(id)?;
            session.close(id)?;
            return Ok(());
        }
        if command == br#"exec "$HOME/Library/Application Support/ORIUM/bin/orium-screen" capture"# {
            let index = self
                .screen_started
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            session.channel_success(id)?;
            if index == 0 {
                session.data(
                    id,
                    b"{\"version\":1,\"error\":\"owner_disabled\"}\n".to_vec(),
                )?;
                session.exit_status_request(id, 0)?;
                session.eof(id)?;
                session.close(id)?;
            } else {
                self.held_screens.insert(id);
            }
            return Ok(());
        }
        if command == b"LC_ALL=C /usr/bin/uptime && LC_ALL=C /usr/bin/top -l 2 -s 1 -n 0" {
            session.channel_success(id)?;
            session.data(id, b"sample".to_vec())?;
            session.exit_status_request(id, 0)?;
            session.eof(id)?;
            session.close(id)?;
            return Ok(());
        }
        // Protocol fixture only. Real tmux process persistence is covered by
        // the separate system OpenSSH experiment, never simulated here.
        if [
            b"tmux new-session -A -s zvyaz_test".as_slice(),
            b"tmux new-session -A -s zvyaz_test2",
            b"tmux new-session -A -s zvyaz_test3",
            b"tmux new-session -A -s zvyaz_test4",
        ]
        .contains(&command)
        {
            session.channel_success(id)?;
        } else {
            session.channel_failure(id)?;
        }
        Ok(())
    }
    async fn window_change_request(
        &mut self,
        id: ChannelId,
        cols: u32,
        rows: u32,
        _x: u32,
        _y: u32,
        session: &mut server::Session,
    ) -> Result<()> {
        if self.report_resize {
            session.data(id, format!("SIZE{cols}x{rows}").into_bytes())?;
        }
        Ok(())
    }
    async fn data(
        &mut self,
        id: ChannelId,
        bytes: &[u8],
        session: &mut server::Session,
    ) -> Result<()> {
        if self.writing == Some(id) {
            self.clipboard.extend_from_slice(bytes);
            return Ok(());
        }
        session.data(id, bytes.to_vec())?;
        Ok(())
    }
    async fn channel_eof(&mut self, id: ChannelId, session: &mut server::Session) -> Result<()> {
        if self.writing == Some(id) {
            self.writing = None;
            session.exit_status_request(id, 0)?;
            session.eof(id)?;
            session.close(id)?;
        }
        Ok(())
    }
    async fn channel_open_direct_tcpip(
        &mut self,
        channel: Channel<Msg>,
        host: &str,
        port: u32,
        _origin: &str,
        _source_port: u32,
        reply: ChannelOpenHandle,
        _session: &mut server::Session,
    ) -> Result<()> {
        if host != "127.0.0.1" || port != self.advertised_port as u32 {
            return Ok(());
        }
        let mut tcp = TcpStream::connect(("127.0.0.1", self.web_port)).await?;
        reply.accept().await;
        tokio::spawn(async move {
            let mut stream = channel.into_stream();
            let _ = tokio::io::copy_bidirectional(&mut tcp, &mut stream).await;
        });
        Ok(())
    }
}
struct Rig {
    screen_started: Arc<std::sync::atomic::AtomicUsize>,
    screen_closed: Arc<std::sync::atomic::AtomicUsize>,
    ssh_address: std::net::SocketAddr,
    mac_status: tokio::sync::watch::Receiver<zvyaz_mac_agent::Status>,
    config: ClientConfig,
    store: Arc<Store>,
    tasks: Vec<JoinHandle<()>>,
    stop: CancellationToken,
}
impl Drop for Rig {
    fn drop(&mut self) {
        self.stop.cancel();
        for task in &self.tasks {
            task.abort();
        }
    }
}
impl Rig {
    async fn start() -> Result<Self> {
        Self::start_with_resize(false).await
    }
    async fn start_with_resize(report_resize: bool) -> Result<Self> {
        Self::start_options(report_resize, None, "hello local").await
    }
    async fn start_options(
        report_resize: bool,
        advertised_port: Option<u16>,
        body: &'static str,
    ) -> Result<Self> {
        let identity = generate_identity()?;
        let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
        let fingerprint = host.fingerprint(HashAlg::Sha256).to_string();
        let web = TcpListener::bind("127.0.0.1:0").await?;
        let web_port = web.local_addr()?.port();
        let web_task = tokio::spawn(async move {
            while let Ok((mut stream, _)) = web.accept().await {
                tokio::spawn(async move {
                    let mut request = [0; 1024];
                    let _ = stream.read(&mut request).await;
                    let response = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(response.as_bytes()).await;
                });
            }
        });
        let ssh = TcpListener::bind("127.0.0.1:0").await?;
        let ssh_addr = ssh.local_addr()?;
        let screen_started = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let screen_closed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let handler = SshFixture {
            authorized: PublicKey::from_openssh(&identity.public_key)?,
            web_port,
            advertised_port: advertised_port.unwrap_or(web_port),
            report_resize,
            screen_started: screen_started.clone(),
            screen_closed: screen_closed.clone(),
            clipboard: vec![],
            writing: None,
            held_screens: Default::default(),
        };
        let ssh_config = Arc::new(server::Config {
            keys: vec![host],
            auth_rejection_time: Duration::from_millis(10),
            auth_rejection_time_initial: Some(Duration::ZERO),
            ..Default::default()
        });
        let ssh_task = tokio::spawn(async move {
            while let Ok((stream, _)) = ssh.accept().await {
                let c = ssh_config.clone();
                let h = handler.clone();
                tokio::spawn(async move {
                    if let Ok(session) = server::run_stream(c, stream, h).await {
                        let _ = session.await;
                    }
                });
            }
        });
        let store = Arc::new(Store::open(":memory:")?);
        let route = store.provision()?;
        let relay = TcpListener::bind("127.0.0.1:0").await?;
        let relay_url = format!("ws://{}", relay.local_addr()?);
        let router = zvyaz_relay::router(AppState::new(store.clone()));
        let relay_task = tokio::spawn(async move {
            let _ = axum::serve(relay, router).await;
        });
        let stop = CancellationToken::new();
        let mac = RelayCredentials {
            relay_url: relay_url.clone(),
            route: route.route.clone(),
            token: route.mac_token.clone(),
        };
        let cancel = stop.clone();
        let (status, mac_status) = tokio::sync::watch::channel(zvyaz_mac_agent::Status::Connecting);
        let mac_task = tokio::spawn(async move {
            let _ = zvyaz_mac_agent::run_with_status(mac, ssh_addr, cancel, Some(status)).await;
        });
        let config = ClientConfig {
            direct_address: None,
            relay_fallback: false,
            relay: RelayCredentials {
                relay_url,
                route: route.route.clone(),
                token: route.phone_token.clone(),
            },
            username: "tester".into(),
            host_fingerprint: fingerprint,
            private_key: identity.private_key.clone(),
            allowed_ports: vec![advertised_port.unwrap_or(web_port)],
            tmux_session: None,
        };
        Ok(Self {
            screen_started,
            screen_closed,
            ssh_address: ssh_addr,
            mac_status,
            config,
            store,
            tasks: vec![web_task, ssh_task, relay_task, mac_task],
            stop,
        })
    }
}

#[tokio::test]
async fn ssh_pty_and_http_cross_the_opaque_relay() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(20), async {
        let rig = Rig::start().await?;
        let session = Session::connect(&rig.config).await?;
        assert_eq!(
            *rig.mac_status.borrow(),
            zvyaz_mac_agent::Status::Forwarding
        );
        let mut pty = session.terminal(80, 24, None).await?;
        let message = "Привет 🔐\x1b[31mred\x1b[0m\r\n".as_bytes();
        pty.data(message).await?;
        loop {
            if let Some(ChannelMsg::Data { data }) = pty.wait().await {
                assert_eq!(data.as_ref(), message);
                break;
            }
        }
        pty.window_change(120, 40, 0, 0).await?;
        assert!(
            session.forward(1).await.is_err(),
            "unapproved destination must fail locally"
        );
        let tunnel = session.forward(rig.config.allowed_ports[0]).await?;
        let mut web = TcpStream::connect(("127.0.0.1", tunnel.port)).await?;
        web.write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .await?;
        let mut response = Vec::new();
        web.read_to_end(&mut response).await?;
        assert!(response.ends_with(b"hello local"));
        session.disconnect().await;
        anyhow::Ok(())
    })
    .await?
}
#[tokio::test]
async fn substituted_host_key_is_rejected() -> Result<()> {
    let mut rig = Rig::start().await?;
    rig.config.host_fingerprint = format!("SHA256:{}", "A".repeat(43));
    assert!(
        tokio::time::timeout(Duration::from_secs(10), Session::connect(&rig.config))
            .await?
            .is_err()
    );
    Ok(())
}
#[tokio::test]
async fn unapproved_ssh_key_is_rejected() -> Result<()> {
    let mut rig = Rig::start().await?;
    rig.config.private_key = generate_identity()?.private_key.clone();
    assert!(
        tokio::time::timeout(Duration::from_secs(10), Session::connect(&rig.config))
            .await?
            .is_err()
    );
    Ok(())
}
#[tokio::test]
async fn revoke_closes_an_authenticated_ssh_session() -> Result<()> {
    let rig = Rig::start().await?;
    let session = Session::connect(&rig.config).await?;
    let mut pty = session.terminal(80, 24, None).await?;
    rig.store.revoke(&rig.config.relay.route)?;
    tokio::time::timeout(Duration::from_secs(3), async {
        while pty.wait().await.is_some() {}
    })
    .await?;
    Ok(())
}

#[tokio::test]
async fn reconnects_after_socket_path_loss_without_replaying_offline_input() -> Result<()> {
    reconnect_exercise(false).await
}

#[tokio::test]
async fn network_notice_pauses_offline_then_reattaches_without_replay() -> Result<()> {
    reconnect_exercise(true).await
}

async fn reconnect_exercise(path_notice: bool) -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::{Command, Event};
    tokio::time::timeout(Duration::from_secs(20), async {
        let mut rig = Rig::start().await?;
        let target = rig.config.relay.relay_url.trim_start_matches("ws://").to_owned();
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        rig.config.relay.relay_url = format!("ws://{}", listener.local_addr()?);
        rig.config.tmux_session = Some("zvyaz_test".into());
        let (online, mut changed) = watch::channel(true);
        let proxy = tokio::spawn(async move {
            let mut sockets = tokio::task::JoinSet::new();
            loop {
                tokio::select! {
                    result = changed.changed() => { if result.is_err() { break; } },
                    _ = sockets.join_next(), if !sockets.is_empty() => {},
                    accepted = listener.accept() => {
                        let Ok((mut incoming, _)) = accepted else { break; };
                        if !*changed.borrow() { continue; }
                        let target = target.clone();
                        let mut route = changed.clone();
                        sockets.spawn(async move {
                            let Ok(mut outgoing) = TcpStream::connect(target).await else { return; };
                            tokio::select! {
                                _ = route.changed() => {},
                                _ = tokio::io::copy_bidirectional(&mut incoming, &mut outgoing) => {},
                            }
                        });
                    }
                }
            }
        });
        rig.tasks.push(proxy);
        let (commands, rx) = mpsc::channel(16);
        let (tx, mut events) = mpsc::channel(64);
        let cancel = rig.stop.clone();
        let (path, changes) = watch::channel(true);
        let runner = tokio::spawn(zvyaz_core::run_with_network(rig.config.clone(), rx, tx, cancel, changes));
        let mut ports = Vec::new();
        loop {
            match events.recv().await.unwrap() {
                Event::State { value } if value == "connected" => break,
                Event::Tunnel { local_port, .. } => ports.push(local_port),
                _ => {},
            }
        }
        commands.send(Command::Input { data: STANDARD.encode(b"before cut") }).await?;
        loop {
            if let Event::Output { data } = events.recv().await.unwrap() {
                assert_eq!(STANDARD.decode(data)?, b"before cut"); break;
            }
        }
        if path_notice { path.send(false)?; } else { online.send(false)?; }
        loop {
            if let Event::State { value } = events.recv().await.unwrap()
                && value == if path_notice { "waiting_network" } else { "reconnecting" } { break; }
        }
        commands.send(Command::Input { data: STANDARD.encode(b"NEVER_REPLAY") }).await?;
        commands.send(Command::Resize { cols: 120, rows: 40 }).await?;
        if path_notice {
            assert!(tokio::time::timeout(Duration::from_millis(100), events.recv()).await.is_err(), "offline path must not reconnect");
            path.send(true)?;
        } else { online.send(true)?; }
        loop {
            match events.recv().await.unwrap() {
                Event::State { value } if value == "connected" => break,
                Event::Tunnel { local_port, .. } => ports.push(local_port),
                Event::Output { data } => panic!("offline input replayed: {} bytes", data.len()),
                _ => {},
            }
        }
        assert_eq!(ports.len(), 2);
        if ports[0] != ports[1] { assert!(TcpStream::connect(("127.0.0.1", ports[0])).await.is_err(), "old tunnel leaked"); }
        let mut web = TcpStream::connect(("127.0.0.1", ports[1])).await?;
        web.write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n").await?;
        let mut response = Vec::new(); web.read_to_end(&mut response).await?;
        assert!(response.ends_with(b"hello local"));
        commands.send(Command::Input { data: STANDARD.encode(b"after reconnect") }).await?;
        loop {
            if let Event::Output { data } = events.recv().await.unwrap() {
                assert_eq!(STANDARD.decode(data)?, b"after reconnect"); break;
            }
        }
        rig.stop.cancel(); runner.await?;
        anyhow::Ok(())
    }).await?
}

#[tokio::test]
async fn pinned_host_rejection_stops_automatic_reconnect() -> Result<()> {
    use tokio::sync::mpsc;
    let mut rig = Rig::start().await?;
    rig.config.host_fingerprint = format!("SHA256:{}", "A".repeat(43));
    rig.config.tmux_session = Some("zvyaz_test".into());
    let (_commands, rx) = mpsc::channel(8);
    let (tx, mut events) = mpsc::channel(16);
    let runner = tokio::spawn(zvyaz_core::run(
        rig.config.clone(),
        rx,
        tx,
        rig.stop.clone(),
    ));
    let mut reconnected = false;
    tokio::time::timeout(Duration::from_secs(5), async {
        while let Some(event) = events.recv().await {
            if let zvyaz_core::Event::State { value } = event {
                reconnected |= value == "reconnecting";
            }
        }
    })
    .await?;
    runner.await?;
    assert!(!reconnected, "security failure retried automatically");
    Ok(())
}

#[tokio::test]
async fn workspace_channels_are_isolated_and_reconnect_never_replays_input() -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command, Event, Request, TerminalSpec};
    tokio::time::timeout(Duration::from_secs(30), async {
        let rig = Rig::start_with_resize(true).await?;
        let request = Request {
            version: 1,
            config: rig.config.clone(),
            terminals: (0..4)
                .map(|id| TerminalSpec {
                    id,
                    name: if id == 0 {
                        "zvyaz_test".into()
                    } else {
                        format!("zvyaz_test{}", id + 1)
                    },
                    cols: 80,
                    rows: 24,
                })
                .collect(),
        };
        let stop = CancellationToken::new();
        let (tx, rx) = mpsc::channel(32);
        let (events, mut output) = mpsc::channel(32);
        let (path, network) = watch::channel(true);
        let task = tokio::spawn(workspace::run(request, rx, events, stop.clone(), network));
        let mut epochs = [0; 4];
        let mut local = 0;
        while epochs.contains(&0) {
            match next_workspace_event(&mut output).await {
                Event::TerminalState { id, epoch, value } if value == "connected" => {
                    epochs[id as usize] = epoch
                }
                Event::Tunnel { local_port, .. } => local = local_port,
                Event::Error { message } => panic!("initial connect: {message}"),
                _ => {}
            }
        }
        for id in 0..4 {
            tx.send(Command::TerminalInput {
                id,
                epoch: epochs[id as usize],
                data: STANDARD.encode(format!("only-tab-{id}")),
            })
            .await?;
            tx.send(Command::TerminalResize {
                id,
                cols: 100 + u32::from(id),
                rows: 30,
            })
            .await?;
        }
        let mut seen = [false; 4];
        let mut sizes = [false; 4];
        while seen.contains(&false) || sizes.contains(&false) {
            if let Event::TerminalOutput { id, epoch, data } =
                next_workspace_event(&mut output).await
            {
                assert_eq!(epoch, epochs[id as usize]);
                let bytes = STANDARD.decode(data)?;
                if bytes == format!("only-tab-{id}").as_bytes() {
                    seen[id as usize] = true;
                } else {
                    assert_eq!(bytes, format!("SIZE{}x30", 100 + id).as_bytes());
                    sizes[id as usize] = true;
                }
            }
        }
        let mut http = TcpStream::connect(("127.0.0.1", local)).await?;
        http.write_all(b"GET / HTTP/1.1\r\nHost: local\r\n\r\n")
            .await?;
        let mut response = String::new();
        http.read_to_string(&mut response).await?;
        assert!(response.ends_with("hello local"));
        tx.send(Command::TerminalOpen {
            id: 4,
            name: "fifth".into(),
            cols: 80,
            rows: 24,
        })
        .await?;
        loop {
            if let Event::TerminalError { id: 4, .. } = next_workspace_event(&mut output).await {
                break;
            }
        }
        // Detach one channel without interrupting the other three.
        tx.send(Command::TerminalClose { id: 3 }).await?;
        loop {
            if let Event::TerminalState { id: 3, value, .. } =
                next_workspace_event(&mut output).await
                && value == "closed"
            {
                break;
            }
        }
        tx.send(Command::TerminalInput {
            id: 0,
            epoch: epochs[0],
            data: STANDARD.encode("survivor"),
        })
        .await?;
        loop {
            if let Event::TerminalOutput { id: 0, data, .. } =
                next_workspace_event(&mut output).await
            {
                assert_eq!(STANDARD.decode(data)?, b"survivor");
                break;
            }
        }
        // A rejected exec affects only that tab; existing PTYs keep their epoch.
        tx.send(Command::TerminalOpen {
            id: 3,
            name: "rejected_by_fixture".into(),
            cols: 80,
            rows: 24,
        })
        .await?;
        let mut rejected = false;
        loop {
            match next_workspace_event(&mut output).await {
                Event::TerminalError { id: 3, .. } => rejected = true,
                Event::TerminalState { id: 3, value, .. } if value == "closed" => {
                    assert!(rejected);
                    break;
                }
                Event::State { value } if value == "reconnecting" => {
                    panic!("one rejected PTY reset the workspace")
                }
                _ => {}
            }
        }
        tx.send(Command::TerminalClose { id: 3 }).await?;
        path.send(false)?;
        loop {
            if let Event::State { value } = next_workspace_event(&mut output).await
                && value == "waiting_network"
            {
                break;
            }
        }
        tx.send(Command::TerminalInput {
            id: 0,
            epoch: epochs[0],
            data: STANDARD.encode("NEVER_REPLAY"),
        })
        .await?;
        tx.send(Command::TerminalClose { id: 1 }).await?;
        tx.send(Command::TerminalOpen {
            id: 3,
            name: "zvyaz_test4".into(),
            cols: 120,
            rows: 40,
        })
        .await?;
        path.send(true)?;
        let old_epochs = epochs;
        epochs = [0; 4];
        while [0, 2, 3].iter().any(|id| epochs[*id] == 0) {
            match next_workspace_event(&mut output).await {
                Event::TerminalState { id, epoch, value } if value == "connected" => {
                    assert_ne!(id, 1);
                    assert!(epoch > old_epochs[id as usize]);
                    epochs[id as usize] = epoch;
                }
                Event::TerminalOutput { .. } => panic!("offline input replayed"),
                _ => {}
            }
        }
        // Even a delayed FFI input after new connected notification is stale.
        tx.send(Command::TerminalInput {
            id: 0,
            epoch: old_epochs[0],
            data: STANDARD.encode("STALE_EPOCH"),
        })
        .await?;
        tx.send(Command::TerminalInput {
            id: 0,
            epoch: epochs[0],
            data: STANDARD.encode("fresh"),
        })
        .await?;
        loop {
            if let Event::TerminalOutput { id: 0, data, .. } =
                next_workspace_event(&mut output).await
            {
                assert_eq!(STANDARD.decode(data)?, b"fresh");
                break;
            }
        }
        rig.store.revoke(&rig.config.relay.route)?;
        loop {
            if let Event::State { value } = next_workspace_event(&mut output).await
                && value == "disconnected"
            {
                break;
            }
        }
        stop.cancel();
        task.await?;
        anyhow::Ok(())
    })
    .await??;
    Ok(())
}

async fn next_workspace_event(
    output: &mut tokio::sync::mpsc::Receiver<zvyaz_core::workspace::Event>,
) -> zvyaz_core::workspace::Event {
    output.recv().await.unwrap()
}

#[tokio::test]
async fn workspace_pin_and_client_key_fail_closed_without_retry() -> Result<()> {
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Event, Request};
    for wrong_pin in [true, false] {
        let mut rig = Rig::start().await?;
        if wrong_pin {
            rig.config.host_fingerprint = format!("SHA256:{}", "A".repeat(43));
        } else {
            rig.config.private_key = generate_identity()?.private_key.clone();
        }
        let (_tx, rx) = mpsc::channel(32);
        let (events, mut output) = mpsc::channel(32);
        let (_path, network) = watch::channel(true);
        let stop = CancellationToken::new();
        let task = tokio::spawn(workspace::run(
            Request {
                version: 1,
                config: rig.config.clone(),
                terminals: vec![],
            },
            rx,
            events,
            stop.clone(),
            network,
        ));
        tokio::time::timeout(Duration::from_secs(10), async {
            let mut attempts = 0;
            while let Some(event) = output.recv().await {
                match event {
                    Event::State { value } if value == "connecting" => attempts += 1,
                    Event::State { value } if value == "disconnected" => break,
                    Event::State { value } if value == "connected" => {
                        panic!("untrusted SSH accepted")
                    }
                    _ => {}
                }
            }
            assert_eq!(attempts, 1, "permanent trust failure retried");
        })
        .await?;
        task.await?;
    }
    Ok(())
}

// Two independent authenticated SSH protocol hosts, not two physical machines.
// A logical remote localhost:8000 maps to separate fixture services; neither
// VPN routes nor system listeners/configuration are modified.
#[tokio::test]
async fn two_hosts_same_remote_port_keep_streams_and_revocation_isolated() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(20), async {
        let (first, second) = tokio::try_join!(
            Rig::start_options(false, Some(8000), "fixture-a"),
            Rig::start_options(false, Some(8000), "fixture-b")
        )?;
        assert_ne!(
            first.config.host_fingerprint,
            second.config.host_fingerprint
        );
        assert_ne!(first.config.relay.route, second.config.relay.route);
        let (a, b) = tokio::try_join!(
            Session::connect(&first.config),
            Session::connect(&second.config)
        )?;
        let mut a_pty = a.terminal(80, 24, None).await?;
        let mut b_pty = b.terminal(80, 24, None).await?;
        let (a_web, b_web) = tokio::try_join!(a.forward(8000), b.forward(8000))?;
        assert_ne!(
            a_web.port, b_web.port,
            "Equal remote ports shared a local listener"
        );
        async fn fetch(port: u16) -> Result<Vec<u8>> {
            let mut socket = TcpStream::connect(("127.0.0.1", port)).await?;
            socket
                .write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
                .await?;
            let mut bytes = Vec::new();
            socket.take(4096).read_to_end(&mut bytes).await?;
            Ok(bytes)
        }
        assert!(fetch(a_web.port).await?.ends_with(b"fixture-a"));
        assert!(fetch(b_web.port).await?.ends_with(b"fixture-b"));
        a_pty.data(b"only-A".as_slice()).await?;
        b_pty.data(b"only-B".as_slice()).await?;
        async fn expect(channel: &mut Channel<russh::client::Msg>, expected: &[u8]) -> Result<()> {
            loop {
                match channel.wait().await {
                    Some(ChannelMsg::Data { data }) => {
                        assert_eq!(data.as_ref(), expected);
                        return Ok(());
                    }
                    None => anyhow::bail!("Host channel closed unexpectedly"),
                    _ => {}
                }
            }
        }
        expect(&mut a_pty, b"only-A").await?;
        expect(&mut b_pty, b"only-B").await?;
        first.store.revoke(&first.config.relay.route)?;
        tokio::time::timeout(Duration::from_secs(3), async {
            while a_pty.wait().await.is_some() {}
        })
        .await?;
        b_pty.data(b"B-still-live".as_slice()).await?;
        expect(&mut b_pty, b"B-still-live").await?;
        assert!(fetch(b_web.port).await?.ends_with(b"fixture-b"));
        b.disconnect().await;
        Ok(())
    })
    .await?
}

#[tokio::test]
async fn explicit_lan_uses_same_pinned_ssh_http_policy_and_cancels_blocked_bridge() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(10), async {
        let mut rig = Rig::start().await?;
        let listen = TcpListener::bind("127.0.0.1:0").await?;
        let address = listen.local_addr()?;
        let stop = CancellationToken::new();
        let bridge_stop = stop.clone();
        let ssh = rig.ssh_address;
        let bridge = tokio::spawn(zvyaz_mac_agent::lan::serve_bound(listen, ssh, bridge_stop));
        rig.config.direct_address = Some(address);
        // A broken Relay proves this test never silently falls back or bypasses pins.
        rig.config.relay.relay_url = String::new();
        rig.config.relay.route.clear();
        rig.config.relay.token.clear();
        let session = Session::connect(&rig.config).await?;
        let mut terminal = session.terminal(80, 24, None).await?;
        terminal.data(&b"LAN_ONLY"[..]).await?;
        loop {
            if let Some(russh::ChannelMsg::Data { data }) = terminal.wait().await {
                assert_eq!(data.as_ref(), b"LAN_ONLY");
                break;
            }
        }
        let tunnel = session.forward(rig.config.allowed_ports[0]).await?;
        let mut web = TcpStream::connect(("127.0.0.1", tunnel.port)).await?;
        web.write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .await?;
        let mut response = Vec::new();
        web.read_to_end(&mut response).await?;
        assert!(response.ends_with(b"hello local"));
        assert!(session.forward(1).await.is_err());
        rig.config.host_fingerprint = format!("SHA256:{}", "A".repeat(43));
        assert!(
            Session::connect(&rig.config).await.is_err(),
            "LAN ignored host pin"
        );
        stop.cancel();
        bridge.await??;
        assert!(
            tokio::time::timeout(Duration::from_secs(2), terminal.wait())
                .await
                .is_ok(),
            "blocked bridge survived cancellation"
        );
        assert!(
            TcpStream::connect(address).await.is_err(),
            "listener leaked"
        );
        anyhow::Ok(())
    })
    .await??;
    Ok(())
}

#[tokio::test]
async fn screen_denial_and_cancel_close_only_the_frame_channel() -> Result<()> {
    use std::sync::atomic::Ordering;
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command, Event, Request};
    tokio::time::timeout(Duration::from_secs(20), async {
        let rig = Rig::start().await?;
        let (tx, rx) = mpsc::channel(32);
        let (events, mut output) = mpsc::channel(32);
        let (_path, network) = watch::channel(true);
        let stop = CancellationToken::new();
        let task = tokio::spawn(workspace::run(
            Request {
                version: 1,
                config: rig.config.clone(),
                terminals: vec![],
            },
            rx,
            events,
            stop.clone(),
            network,
        ));
        let mut local = 0;
        loop {
            match next_workspace_event(&mut output).await {
                Event::Tunnel { local_port, .. } => local = local_port,
                Event::State { value } if value == "connected" => break,
                _ => {}
            }
        }
        tx.send(Command::ScreenPreview { request_id: 1 }).await?;
        loop {
            if let Event::ScreenPreview { request_id, text } =
                next_workspace_event(&mut output).await
            {
                assert_eq!(request_id, 1);
                assert!(text.contains("owner_disabled"));
                break;
            }
        }
        tx.send(Command::ScreenPreview { request_id: 2 }).await?;
        while rig.screen_started.load(Ordering::SeqCst) < 2 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        tx.send(Command::ScreenPreviewCancel { request_id: 2 })
            .await?;
        while rig.screen_closed.load(Ordering::SeqCst) < 1 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        let mut http = TcpStream::connect(("127.0.0.1", local)).await?;
        http.write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
            .await?;
        let mut response = String::new();
        http.read_to_string(&mut response).await?;
        assert!(response.contains("hello local"));
        stop.cancel();
        tokio::time::timeout(Duration::from_secs(5), task).await??;
        Ok::<(), anyhow::Error>(())
    })
    .await??;
    Ok(())
}

#[tokio::test]
async fn opted_in_lan_tcp_fallback_keeps_pinned_ssh_and_rejects_wrong_lan_key() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(20), async {
        let mut rig = Rig::start().await?;
        let reserve = TcpListener::bind("127.0.0.1:0").await?;
        let unavailable = reserve.local_addr()?;
        drop(reserve);
        rig.config.direct_address = Some(unavailable);
        rig.config.relay_fallback = true;
        let session = Session::connect(&rig.config).await?;
        let mut terminal = session.terminal(80, 24, None).await?;
        terminal.data(b"fallback-keeps-ssh".as_slice()).await?;
        loop {
            match terminal.wait().await {
                Some(ChannelMsg::Data { data }) => {
                    assert_eq!(data.as_ref(), b"fallback-keeps-ssh");
                    break;
                }
                None => anyhow::bail!("fallback terminal closed"),
                _ => {}
            }
        }
        session.disconnect().await;
        let other = Rig::start().await?;
        rig.config.direct_address = Some(other.ssh_address);
        assert!(
            Session::connect(&rig.config).await.is_err(),
            "wrong LAN host key was bypassed using Relay"
        );
        Ok(())
    })
    .await?
}

#[tokio::test]
async fn opted_in_lan_falls_back_when_tcp_accepts_but_ssh_never_arrives() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(22), async {
        let mut rig = Rig::start().await?;
        let blackhole = TcpListener::bind("127.0.0.1:0").await?;
        rig.config.direct_address = Some(blackhole.local_addr()?);
        rig.config.relay_fallback = true;
        let accepted = tokio::spawn(async move {
            let (mut socket, _) = blackhole.accept().await?;
            let mut buffer = [0; 512];
            // Test-only proxy: acknowledges TCP and drains, but never sends SSH.
            loop {
                if socket.read(&mut buffer).await? == 0 {
                    break;
                }
            }
            anyhow::Ok(())
        });
        let session = Session::connect(&rig.config).await?;
        let mut terminal = session.terminal(80, 24, None).await?;
        terminal
            .data(b"fallback-after-pre-key-timeout".as_slice())
            .await?;
        loop {
            match terminal.wait().await {
                Some(ChannelMsg::Data { data }) => {
                    assert_eq!(data.as_ref(), b"fallback-after-pre-key-timeout");
                    break;
                }
                None => anyhow::bail!("fallback terminal closed"),
                _ => {}
            }
        }
        session.disconnect().await;
        tokio::time::timeout(Duration::from_secs(2), accepted).await???;
        Ok(())
    })
    .await?
}

#[tokio::test]
async fn opted_in_lan_auth_rejection_never_uses_relay() -> Result<()> {
    tokio::time::timeout(Duration::from_secs(8), async {
        let mut rig = Rig::start().await?;
        rig.config.direct_address = Some(rig.ssh_address);
        rig.config.relay_fallback = true;
        rig.config.username = "not-authorized".into();
        let reserve = TcpListener::bind("127.0.0.1:0").await?;
        let unavailable = reserve.local_addr()?;
        drop(reserve);
        rig.config.relay.relay_url = format!("ws://{unavailable}");
        let error = match Session::connect(&rig.config).await {
            Ok(_) => anyhow::bail!("wrong account accepted"),
            Err(e) => e,
        };
        assert_eq!(
            error.to_string(),
            "SSH key was not authorized on Mac",
            "SSH auth rejection was replaced with a Relay network attempt"
        );
        Ok(())
    })
    .await?
}

#[tokio::test]
async fn peer_closed_snapshots_do_not_reconnect_terminal() -> Result<()> {
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command, Event, Request, TerminalSpec};
    tokio::time::timeout(Duration::from_secs(20), async {
        let rig = Rig::start().await?;
        let request = Request {
            version: 1,
            config: rig.config.clone(),
            terminals: vec![TerminalSpec {
                id: 0,
                name: "zvyaz_test".into(),
                cols: 80,
                rows: 24,
            }],
        };
        let (tx, rx) = mpsc::channel(8);
        let (events, mut out) = mpsc::channel(16);
        let (_path, network) = watch::channel(true);
        let stop = CancellationToken::new();
        let task = tokio::spawn(workspace::run(request, rx, events, stop.clone(), network));
        loop {
            if let Event::TerminalState { value, .. } = next_workspace_event(&mut out).await
                && value == "connected"
            {
                break;
            }
        }
        for _ in 0..24 {
            tx.send(Command::Monitor).await?;
            loop {
                match next_workspace_event(&mut out).await {
                    Event::Monitor { text } => {
                        assert_eq!(text, "sample");
                        break;
                    }
                    Event::State { .. } | Event::TerminalState { .. } | Event::Error { .. } => {
                        panic!("unexpected reconnect")
                    }
                    _ => {}
                }
            }
        }
        stop.cancel();
        task.await?;
        anyhow::Ok(())
    })
    .await?
}

#[tokio::test]
async fn clipboard_is_literal_text_and_never_terminal_input() -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command, Event, Request, TerminalSpec};
    tokio::time::timeout(Duration::from_secs(15), async {
        let rig = Rig::start().await?;
        let request = Request {
            version: 1,
            config: rig.config.clone(),
            terminals: vec![TerminalSpec {
                id: 0,
                name: "zvyaz_test".into(),
                cols: 80,
                rows: 24,
            }],
        };
        let (tx, rx) = mpsc::channel(8);
        let (events, mut out) = mpsc::channel(16);
        let (_path, network) = watch::channel(true);
        let stop = CancellationToken::new();
        let task = tokio::spawn(workspace::run(request, rx, events, stop.clone(), network));
        loop {
            if let Event::TerminalState { value, .. } = next_workspace_event(&mut out).await
                && value == "connected"
            {
                break;
            }
        }
        let text = STANDARD.encode("Сообщение 🧩\n$(echo hello) ' \"\n");
        for id in 0..21 {
            let (command, expected) = match id {
                0 => (Command::ClipboardGet { request_id: id }, "empty"),
                1 => (
                    Command::ClipboardPut {
                        request_id: id,
                        data: STANDARD.encode(vec![65; 16385]),
                    },
                    "failed",
                ),
                n if n % 2 == 0 => (
                    Command::ClipboardPut {
                        request_id: id,
                        data: text.clone(),
                    },
                    "sent",
                ),
                _ => (Command::ClipboardGet { request_id: id }, "received"),
            };
            tx.send(command).await?;
            loop {
                let event = next_workspace_event(&mut out).await;
                match &event {
                    Event::Clipboard {
                        request_id, value, ..
                    } => {
                        assert_eq!(*request_id, id);
                        assert_eq!(*value, expected);
                        if expected == "received" {
                            assert_eq!(serde_json::to_value(&event)?["data"], text);
                            assert!(!format!("{event:?}").contains(&text));
                        }
                        break;
                    }
                    Event::State { .. } | Event::TerminalOutput { .. } | Event::Error { .. } => {
                        panic!("unexpected terminal activity")
                    }
                    _ => {}
                }
            }
        }
        stop.cancel();
        task.await?;
        anyhow::Ok(())
    })
    .await?
}
