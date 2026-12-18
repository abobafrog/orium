//! Opt-in interoperability experiment. Starts an isolated, unprivileged sshd on
//! loopback; never enables Remote Login or edits the user's ~/.ssh directory.
use anyhow::{Context, Result, bail};
use russh::{
    ChannelMsg,
    keys::{Algorithm, HashAlg, PrivateKey},
};
use std::{
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::Arc,
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
};
use tokio_util::sync::CancellationToken;
use zvyaz_core::{ClientConfig, Session, generate_identity};
use zvyaz_protocol::{RelayCredentials, write_secret};
use zvyaz_relay::{AppState, Provisioned, Store};

#[derive(serde::Deserialize)]
struct RemoteRelayFixture {
    test_only: bool,
    relay_url: String,
    credentials: Provisioned,
}

struct Daemon(Child);
impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[tokio::test]
#[ignore = "requires /usr/sbin/sshd and permission to launch a temporary loopback SSH server"]
async fn system_openssh_interactive_shell_over_relay() -> Result<()> {
    check_system_openssh(Probe::Shell).await
}

#[tokio::test]
#[ignore = "requires system sshd and tmux; isolated socket and temporary loopback keys only"]
async fn system_tmux_process_survives_ssh_reconnect() -> Result<()> {
    check_system_openssh(Probe::Full).await
}

#[tokio::test]
#[ignore = "requires system sshd, tmux and running native monitor; 30 minutes"]
async fn terminal_monitor_soak() -> Result<()> {
    check_system_openssh(Probe::Soak).await
}

#[tokio::test]
#[ignore = "requires system sshd and tmux; no Docker inventory"]
async fn network_only_tmux_reconnect() -> Result<()> {
    check_system_openssh(Probe::Network).await
}

#[derive(Clone, Copy, PartialEq)]
enum Probe {
    Shell,
    Full,
    Network,
    Soak,
}

struct TmuxFixture {
    binary: PathBuf,
    directory: PathBuf,
}
impl TmuxFixture {
    fn socket(&self) -> Result<PathBuf> {
        for entry in std::fs::read_dir(&self.directory)? {
            let entry = entry?;
            if entry.file_name().to_string_lossy().starts_with("tmux-") {
                return Ok(entry.path().join("default"));
            }
        }
        bail!("isolated tmux socket not created")
    }
    fn pane_pid(&self) -> Result<String> {
        self.pane_pid_for("zvyaz_test")
    }
    fn pane_pid_for(&self, name: &str) -> Result<String> {
        let output = Command::new(&self.binary)
            .arg("-S")
            .arg(self.socket()?)
            .args(["display-message", "-p", "-t", name, "#{pane_pid}"])
            .output()?;
        anyhow::ensure!(output.status.success(), "cannot read isolated tmux pane");
        let pid = String::from_utf8(output.stdout)?.trim().to_owned();
        anyhow::ensure!(
            !pid.is_empty() && pid.bytes().all(|c| c.is_ascii_digit()),
            "invalid pane PID"
        );
        Ok(pid)
    }
}
impl Drop for TmuxFixture {
    fn drop(&mut self) {
        if let Ok(socket) = self.socket() {
            let _ = Command::new(&self.binary)
                .arg("-S")
                .arg(socket)
                .arg("kill-server")
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
    }
}

async fn check_system_openssh(probe: Probe) -> Result<()> {
    let use_tmux = probe != Probe::Shell;
    let temp = tempfile::tempdir()?;
    let tmux = if use_tmux {
        let binary = std::env::split_paths(&std::env::var_os("PATH").unwrap_or_default())
            .map(|path| path.join("tmux"))
            .find(|path| path.is_file())
            .ok_or_else(|| anyhow::anyhow!("install tmux before this opt-in test"))?;
        let directory = temp.path().join("mux");
        std::fs::create_dir(&directory)?;
        Some(TmuxFixture { binary, directory })
    } else {
        None
    };
    let identity = generate_identity()?;
    let web = TcpListener::bind("127.0.0.1:0").await?;
    let web_port = web.local_addr()?.port();
    let web_body = format!("zvyaz-openssh-http-{}", zvyaz_protocol::random_secret());
    let body = web_body.clone();
    let web_task = tokio::spawn(async move {
        let app = axum::Router::new().route(
            "/",
            axum::routing::get(move || {
                let body = body.clone();
                async move { body }
            }),
        );
        let _ = axum::serve(web, app).await;
    });
    let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
    write_secret(
        &temp.path().join("host"),
        host.to_openssh(russh::keys::ssh_key::LineEnding::LF)?
            .as_bytes(),
    )?;
    write_secret(
        &temp.path().join("authorized_keys"),
        identity.public_key.as_bytes(),
    )?;
    let socket = TcpListener::bind("127.0.0.1:0").await?;
    let ssh_addr = socket.local_addr()?;
    drop(socket);
    let mut config = format!(
        "Port {}\nListenAddress 127.0.0.1\nHostKey {}/host\nAuthorizedKeysFile {}/authorized_keys\nPidFile {}/pid\nUsePAM no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\nPermitRootLogin no\nMaxSessions 4\nAllowTcpForwarding local\nX11Forwarding no\nStrictModes yes\nLogLevel VERBOSE\n",
        ssh_addr.port(),
        temp.path().display(),
        temp.path().display(),
        temp.path().display()
    );
    config.push_str(&format!("PermitOpen 127.0.0.1:{web_port}\n"));
    if let Some(tmux) = &tmux {
        config.push_str(&format!(
            "SetEnv TMUX_TMPDIR={} PATH={}:/usr/bin:/bin:/usr/sbin:/sbin\n",
            tmux.directory.display(),
            tmux.binary
                .parent()
                .unwrap_or(Path::new("/usr/bin"))
                .display()
        ));
    }
    write_secret(&temp.path().join("sshd_config"), config.as_bytes())?;
    let log_path = temp.path().join("sshd.log");
    let log = std::fs::File::create(&log_path)?;
    let mut daemon = Daemon(
        Command::new("/usr/sbin/sshd")
            .args(["-D", "-e", "-f"])
            .arg(temp.path().join("sshd_config"))
            .stdout(Stdio::null())
            .stderr(log)
            .spawn()?,
    );
    let mut listening = false;
    for _ in 0..40 {
        if daemon.0.try_wait()?.is_some() {
            bail!(
                "isolated sshd exited: {}",
                std::fs::read_to_string(&log_path)?
            );
        }
        if tokio::net::TcpStream::connect(ssh_addr).await.is_ok() {
            listening = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    anyhow::ensure!(listening, "isolated sshd did not start");
    // External mode is opt-in for the tmux test only. Its URL must be a local
    // SSH forward, and credentials must belong to a disposable probe route.
    let external = if probe == Probe::Full {
        std::env::var_os("ZVYAZ_TEST_REMOTE_RELAY")
    } else {
        None
    };
    let (p, relay_url, relay_task) = if let Some(path) = external {
        let path = PathBuf::from(path);
        anyhow::ensure!(
            path.file_name()
                .is_some_and(|n| n == "zvyaz-server-probe.json"),
            "dedicated probe fixture required"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            anyhow::ensure!(
                std::fs::metadata(&path)?.permissions().mode() & 0o777 == 0o600,
                "probe fixture must be 0600"
            );
        }
        let fixture: RemoteRelayFixture = zvyaz_protocol::read_json(
            path.to_str()
                .ok_or_else(|| anyhow::anyhow!("invalid fixture path"))?,
        )?;
        anyhow::ensure!(
            fixture.test_only && fixture.relay_url.starts_with("ws://127.0.0.1:"),
            "probe requires an authenticated SSH loopback forward"
        );
        (fixture.credentials, fixture.relay_url, None)
    } else {
        let store = Arc::new(Store::open(":memory:")?);
        let p = store.provision()?;
        let relay = TcpListener::bind("127.0.0.1:0").await?;
        let relay_url = format!("ws://{}", relay.local_addr()?);
        let router = zvyaz_relay::router(AppState::new(store));
        let task = tokio::spawn(async move {
            let _ = axum::serve(relay, router).await;
        });
        (p, relay_url, Some(task))
    };
    let stop = CancellationToken::new();
    let cancel = stop.clone();
    let mac = RelayCredentials {
        relay_url: relay_url.clone(),
        route: p.route.clone(),
        token: p.mac_token.clone(),
    };
    let mac_task = tokio::spawn(async move {
        let _ = zvyaz_mac_agent::run(mac, ssh_addr, cancel).await;
    });
    let config = ClientConfig {
        direct_address: None,
        relay_fallback: false,
        relay: RelayCredentials {
            relay_url,
            route: p.route.clone(),
            token: p.phone_token.clone(),
        },
        username: std::env::var("USER")?,
        host_fingerprint: host.fingerprint(HashAlg::Sha256).to_string(),
        private_key: identity.private_key.clone(),
        allowed_ports: vec![web_port],
        tmux_session: None,
    };
    let soak = probe == Probe::Soak;
    let result = tokio::time::timeout(Duration::from_secs(if soak { 1900 } else { 75 }), async {
        if soak { return soak_workspace(&config).await; }
        if let Some(tmux) = &tmux {
            let session = connect_after_close(&config).await.context("initial valid SSH connect")?;
            check_http(&session, web_port, &web_body).await.context("initial HTTP forwarding")?;
            let mut shell = session.terminal(80, 24, Some("zvyaz_test")).await.context("initial tmux")?;
            // Escaped markers cannot pass by terminal echo alone.
            shell.data(&br#"export ZVYAZ_TEST_SHELL_PID=$$; printf '\132\126\131\101\132_\124\115\125\130_\122\105\101\104\131\n'
"#[..]).await?;
            wait_marker(&mut shell, b"ZVYAZ_TMUX_READY").await?;
            let before = tmux.pane_pid()?;
            session.disconnect().await;
            drop(shell);
            drop(session);
            anyhow::ensure!(tmux.pane_pid()? == before, "tmux process ended with SSH");
            let resumed = connect_after_close(&config).await.context("valid SSH reconnect")?;
            check_http(&resumed, web_port, &web_body).await?;
            let mut shell = resumed.terminal(100, 30, Some("zvyaz_test")).await?;
            shell.data(&br#"printf '\132\126\131\101\132_\122\105\101\124\124\101\103\110_%s\n' "$ZVYAZ_TEST_SHELL_PID"
"#[..]).await?;
            wait_marker(&mut shell, format!("ZVYAZ_REATTACH_{before}").as_bytes()).await?;
            anyhow::ensure!(tmux.pane_pid()? == before, "reattach created a different process");
            resumed.disconnect().await;
            drop(shell);
            drop(resumed);
            tokio::time::sleep(Duration::from_millis(500)).await;
            eprintln!("stock OpenSSH: starting four-tab workspace probe");
            check_workspace(&config, tmux, probe).await.context("four-PTY workspace on stock OpenSSH")?;
            if std::env::var_os("ZVYAZ_TEST_NATIVE_MONITOR").is_some() {check_native_monitor(&config).await?;}
            tokio::time::sleep(Duration::from_millis(500)).await;
            eprintln!("stock OpenSSH: workspace passed; checking authorization/pin rejection");
            // Deliberately aborting host verification can trigger OpenSSH's
            // per-source abuse penalty. Keep that case last, preserving the
            // daemon's protection and not mixing it with later auth probes.
            let mut wrong_key = config.clone();
            let wrong_identity = generate_identity()?;
            wrong_key.private_key = wrong_identity.private_key.clone();
            let wrong_fingerprint = russh::keys::PublicKey::from_openssh(&wrong_identity.public_key)?.fingerprint(HashAlg::Sha256).to_string();
            let error = connect_after_close(&wrong_key).await.err().ok_or_else(|| anyhow::anyhow!("unapproved client key accepted"))?;
            tokio::time::sleep(Duration::from_millis(100)).await;
            let log = std::fs::read_to_string(&log_path)?;
            let rejected_by_server = log.lines().any(|line| line.contains("Failed publickey") && line.contains(&wrong_fingerprint));
            let diagnostics: Vec<_> = ["penalty", "refusing", "Failed publickey", "Accepted publickey", "Authentication refused", "kex_exchange_identification"].into_iter().filter(|needle| log.contains(needle)).collect();
            anyhow::ensure!(error.to_string() == "SSH key was not authorized on Mac" || rejected_by_server,
                "wrong key did not fail at authentication ({}, {:?})", failure_kind(&error), diagnostics);
            tokio::time::sleep(Duration::from_millis(500)).await;
            let mut wrong_pin = config.clone();
            wrong_pin.host_fingerprint = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?.fingerprint(HashAlg::Sha256).to_string();
            let error = connect_after_close(&wrong_pin).await.err().ok_or_else(|| anyhow::anyhow!("substituted host pin accepted"))?;
            anyhow::ensure!(matches!(error.downcast_ref::<russh::Error>(), Some(russh::Error::UnknownKey)), "wrong pin did not fail at host verification");
            // Production run() uses backoff; give the proxy time to observe
            // this rejected probe socket closing before reusing its route.
            tokio::time::sleep(Duration::from_millis(500)).await;
            return anyhow::Ok(());
        }
        let session = Session::connect(&config).await?;
        let mut shell = session.terminal(80,24,None).await?;
        shell.data(&b"printf '\\132\\126\\131\\101\\132_\\117\\120\\105\\116\\123\\123\\110_\\117\\113\\n'\n"[..]).await?;
        let mut received = Vec::new();
        while let Some(message) = shell.wait().await {
            if let ChannelMsg::Data { data } = message {
                received.extend_from_slice(&data);
                anyhow::ensure!(received.len() < 65536, "unexpected shell output volume");
                if received.windows(b"ZVYAZ_OPENSSH_OK".len()).any(|w| w == b"ZVYAZ_OPENSSH_OK") { session.disconnect().await; return anyhow::Ok(()); }
            }
        }
        bail!("shell exited without marker; sshd log: {}", std::fs::read_to_string(&log_path)?)
    }).await;
    if !matches!(&result, Ok(Ok(()))) {
        let log = std::fs::read_to_string(&log_path).unwrap_or_default();
        for line in log
            .lines()
            .filter(|line| {
                [
                    "penalty",
                    "refusing",
                    "no more sessions",
                    "error:",
                    "fatal:",
                    "Starting session",
                    "Close session",
                ]
                .iter()
                .any(|needle| line.contains(needle))
            })
            .take(40)
        {
            eprintln!("isolated sshd: {line}");
        }
    }
    stop.cancel();
    mac_task.abort();
    if let Some(task) = relay_task {
        task.abort();
    }
    web_task.abort();
    result?
}

async fn connect_after_close(config: &ClientConfig) -> Result<Session> {
    // This low-level API does not retry. The production run() does; over a
    // proxy, an old route slot can still be closing after disconnect returns.
    // Retry transport teardown only; never retry away a host/auth rejection.
    for attempt in 0..5 {
        match Session::connect(config).await {
            Ok(session) => return Ok(session),
            Err(error) => {
                if attempt == 4
                    || !matches!(
                        failure_kind(&error),
                        "relay_slot_busy" | "connection_reset" | "connection_closed" | "timeout"
                    )
                {
                    return Err(error);
                }
                tokio::time::sleep(zvyaz_transport::backoff(attempt)).await;
            }
        }
    }
    unreachable!()
}

fn failure_kind(error: &anyhow::Error) -> &'static str {
    if let Some(failure) = error.downcast_ref::<zvyaz_transport::Failure>() {
        return match failure.kind {
            zvyaz_transport::FailureKind::Timeout => "timeout",
            zvyaz_transport::FailureKind::Network => "connection_reset",
            zvyaz_transport::FailureKind::Closed => "connection_closed",
            zvyaz_transport::FailureKind::Busy => "relay_slot_busy",
            _ => "permanent_transport_failure",
        };
    }
    let message = error.to_string();
    for (needle, kind) in [
        ("409", "relay_slot_busy"),
        ("timed out", "timeout"),
        ("reset", "connection_reset"),
        ("closed", "connection_closed"),
        ("eof", "connection_closed"),
        ("Unknown server key", "host_key_rejected"),
    ] {
        if message.contains(needle) {
            return kind;
        }
    }
    "other"
}

async fn check_http(session: &Session, port: u16, expected: &str) -> Result<()> {
    let unapproved = if port == u16::MAX { port - 1 } else { port + 1 };
    anyhow::ensure!(
        session.forward(unapproved).await.is_err(),
        "unapproved forwarding accepted"
    );
    let tunnel = session.forward(port).await?;
    let mut browser = TcpStream::connect(("127.0.0.1", tunnel.port)).await?;
    browser
        .write_all(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        .await?;
    let mut response = Vec::new();
    browser.take(8192).read_to_end(&mut response).await?;
    anyhow::ensure!(
        response.starts_with(b"HTTP/1.1 200 ") && response.ends_with(expected.as_bytes()),
        "real OpenSSH HTTP forwarding failed"
    );
    Ok(())
}

async fn wait_marker(shell: &mut russh::Channel<russh::client::Msg>, marker: &[u8]) -> Result<()> {
    let mut received = Vec::new();
    while let Some(message) = shell.wait().await {
        if let ChannelMsg::Data { data } = message {
            received.extend_from_slice(&data);
            anyhow::ensure!(received.len() <= 65536, "unexpected tmux output volume");
            if received
                .windows(marker.len())
                .any(|window| window == marker)
            {
                return Ok(());
            }
        }
    }
    bail!("PTY closed without expected tmux output")
}

async fn check_workspace(config: &ClientConfig, tmux: &TmuxFixture, probe: Probe) -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command as Input, Event, Request, TerminalSpec};
    let names = ["zvyaz_test", "zvyaz_second", "zvyaz_third", "zvyaz_fourth"];
    let (tx, rx) = mpsc::channel(32);
    let (events, mut output) = mpsc::channel(32);
    let (path, network) = watch::channel(true);
    let stop = CancellationToken::new();
    let task = tokio::spawn(workspace::run(
        Request {
            version: 1,
            config: config.clone(),
            terminals: names
                .iter()
                .enumerate()
                .map(|(id, name)| TerminalSpec {
                    id: id as u8,
                    name: (*name).into(),
                    cols: 80,
                    rows: 24,
                })
                .collect(),
        },
        rx,
        events,
        stop.clone(),
        network,
    ));
    let check = async {
        let mut epochs=[0;4];
        while epochs.contains(&0) {
            match output.recv().await.context("workspace ended")? {
                Event::TerminalState{id,epoch,value} if value=="connected" => epochs[id as usize]=epoch,
                Event::TerminalError{message,..} => bail!("{message}"),
                Event::State{value} if value=="disconnected" => bail!("workspace disconnected"),
                _=>{},
            }
        }
        eprintln!("workspace: four PTYs accepted");
        let pids:Vec<_>=names.iter().map(|name|tmux.pane_pid_for(name)).collect::<Result<_>>()?;
        anyhow::ensure!(pids.iter().collect::<std::collections::HashSet<_>>().len()==4,"tmux tabs share a shell PID");
        for id in 0..4 {
            let command=format!("export ZVYAZ_WORKSPACE_PID=$$; printf '\\127\\123\\137%s_%s\\n' {id} \"$ZVYAZ_WORKSPACE_PID\"\n");
            tx.send(Input::TerminalInput{id,epoch:epochs[id as usize],data:STANDARD.encode(command)}).await?;
        }
        let mut buffers=[Vec::new(),Vec::new(),Vec::new(),Vec::new()];
        let mut ready=[false;4];
        while ready.contains(&false) {
            if let Event::TerminalOutput{id,data,..}=output.recv().await.context("workspace ended")? {
                let buffer=&mut buffers[id as usize];buffer.extend(STANDARD.decode(data)?);
                anyhow::ensure!(buffer.len()<=65536,"unexpected output volume");
                let marker=format!("WS_{id}_{}",pids[id as usize]);
                ready[id as usize]=buffer.windows(marker.len()).any(|w|w==marker.as_bytes());
            }
        }
        eprintln!("workspace: four shell markers verified");
        tx.send(Input::TerminalClose{id:3}).await?;
        loop { if let Event::TerminalState{id:3,value,..}=output.recv().await.context("closed")? && value=="closed" {break;} }
        anyhow::ensure!(tmux.pane_pid_for(names[3])?==pids[3],"closing tab killed tmux shell");
        tx.send(Input::TerminalInput{id:0,epoch:epochs[0],data:STANDARD.encode("printf '\\101\\114\\111\\126\\105_%s\\n' \"$ZVYAZ_WORKSPACE_PID\"\n")}).await?;
        let alive=format!("ALIVE_{}",pids[0]);let mut alive_output=Vec::new();
        loop {
            match output.recv().await.context("live survivor")? {
                Event::TerminalOutput{id:0,data,..} => { alive_output.extend(STANDARD.decode(data)?); anyhow::ensure!(alive_output.len()<65536,"output limit"); if alive_output.windows(alive.len()).any(|w|w==alive.as_bytes()){break;} },
                Event::State{value} if value=="reconnecting" => bail!("closing one tab interrupted another SSH channel"),
                _=>{},
            }
        }

        tx.send(Input::Monitor).await?;
        loop {
            if let Event::Monitor{text}=output.recv().await.context("monitor")? {
                anyhow::ensure!(text.contains("CPU usage:") && text.contains("PhysMem:") && text.contains("load averages"),"real monitor snapshot missing CPU/memory/uptime");
                break;
            }
        }
        tx.send(Input::InspectPorts).await?;
        loop {
            if let Event::Ports{text}=output.recv().await.context("ports snapshot")? {
                anyhow::ensure!(text.contains("COMMAND") && text.contains("PID") && text.contains("LISTEN") && text.contains(&format!(":{}",config.allowed_ports[0])),"real port inventory missing known loopback HTTP listener");
                break;
            }
        }
        if probe == Probe::Full {
            tx.send(Input::InspectDocker).await?;
            loop {
                if let Event::Docker{text}=output.recv().await.context("Docker snapshot")? {
                    anyhow::ensure!(text.contains("NAMES") && text.contains("IMAGE") && text.contains("PORTS"),"Docker Desktop read-only inventory failed");
                    break;
                }
            }
        }
        tx.send(Input::InspectProcesses).await?;
        loop {
            if let Event::Processes{text}=output.recv().await.context("process snapshot")? {
                anyhow::ensure!(text.contains("PID") && text.contains("%CPU") && text.contains("RSS") && text.lines().count()<=41,"process snapshot lacks bounded ps inventory");
                break;
            }
        }
        // Reattach the same fourth slot repeatedly. The bounded channel renewal
        // budget eventually creates a fresh SSH connection, never a new shell.
        for cycle in 0..6 {
            eprintln!("workspace: reopen cycle {cycle}");
            tx.send(Input::TerminalOpen{id:3,name:names[3].into(),cols:100,rows:30}).await?;
            loop { if let Event::TerminalState{id:3,value,..}=output.recv().await.context("reattach")? && value=="connected" {break;} }
            anyhow::ensure!(tmux.pane_pid_for(names[3])?==pids[3],"tab reattach changed PID");
            tx.send(Input::TerminalClose{id:3}).await?;
            loop { if let Event::TerminalState{id:3,value,..}=output.recv().await.context("detach")? && value=="closed" {break;} }
        }
        eprintln!("workspace: all reopen cycles preserved shell PID; testing network resume");
        path.send(false)?;
        loop { if let Event::State{value}=output.recv().await.context("offline")? && value=="waiting_network" {break;} }
        tx.send(Input::TerminalInput{id:0,epoch:epochs[0],data:STANDARD.encode("exit\n")}).await?;
        path.send(true)?;
        let mut resumed=[false;3];
        while resumed.contains(&false) {
            if let Event::TerminalState{id,epoch,value}=output.recv().await.context("resume")? && value=="connected" {
                anyhow::ensure!(id<3 && epoch>epochs[id as usize],"stale restored channel");
                epochs[id as usize]=epoch;resumed[id as usize]=true;
            }
        }
        for id in 0..3 {
            anyhow::ensure!(tmux.pane_pid_for(names[id])?==pids[id],"reconnect or replay killed shell");
        }
        // A live command after resume proves PTY input works, not only PID lookup.
        tx.send(Input::TerminalInput{id:0,epoch:epochs[0],data:STANDARD.encode("printf '\\122\\105\\123\\125\\115\\105\\104_%s\\n' \"$ZVYAZ_WORKSPACE_PID\"\n")}).await?;
        let marker=format!("RESUMED_{}",pids[0]);let mut buffer=Vec::new();
        loop { if let Event::TerminalOutput{id:0,data,..}=output.recv().await.context("resumed output")? { buffer.extend(STANDARD.decode(data)?);anyhow::ensure!(buffer.len()<65536,"output limit");if buffer.windows(marker.len()).any(|w|w==marker.as_bytes()){break;} } }
        anyhow::Ok(())
    }.await;
    stop.cancel();
    task.await?;
    check
}

async fn check_native_monitor(config: &ClientConfig) -> Result<()> {
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command as Input, Event, Request};
    let (tx, rx) = mpsc::channel(8);
    let (events, mut output) = mpsc::channel(8);
    let (_path, network) = watch::channel(true);
    let stop = CancellationToken::new();
    let task = tokio::spawn(workspace::run(
        Request {
            version: 1,
            config: config.clone(),
            terminals: vec![],
        },
        rx,
        events,
        stop.clone(),
        network,
    ));
    let result=tokio::time::timeout(Duration::from_secs(20),async {
        loop {if let Event::State{value}=output.recv().await.context("native workspace closed")? && value=="connected" {break;}}
        tx.send(Input::IdentifyHost).await?;
        loop {if let Event::HostPlatform{text}=output.recv().await.context("platform query ended")? {anyhow::ensure!(text=="macos","native Mac fixture platform mismatch");break;}}
        tx.send(Input::SystemMonitor{enabled:true, mode:Default::default()}).await?;
        let mut count=0;
        while count<2 {
            match output.recv().await.context("native monitor closed")? {
                Event::Metrics{text}=>{let point:orium_monitor::Snapshot=serde_json::from_str(&text)?;point.validate()?;anyhow::ensure!(point.memory.is_some(),"missing actual native memory");count+=1;},
                Event::MetricsEnded{text}=>bail!("native stream failed: {text}"),
                _=>{}
            }
        }
        tx.send(Input::SystemMonitor{enabled:false, mode:Default::default()}).await?;
        loop {if let Event::MetricsEnded{..}=output.recv().await.context("native stop")? {break;}}
        let mut after=0;
        for _ in 0..2 {
            tx.send(Input::NativeProcesses{after_pid:Some(after)}).await?;
            let page=loop {
                if let Event::NativeProcesses{text}=output.recv().await.context("native page ended")? {
                    let page:orium_monitor::ProcessPage=serde_json::from_str(&text).context("native page through pinned SSH")?;
                    page.validate()?;break page;
                }
            };
            anyhow::ensure!(page.after_pid==after && page.processes.len()<=50,"page identity/size changed in transit");
            if let Some(next)=page.next_pid {after=next;}else{break;}
        }
        tx.send(Input::MemoryProcesses{}).await?;
        loop {
            if let Event::NativeProcesses{text}=output.recv().await.context("memory review ended")? {
                let inventory:orium_monitor::MemoryProcessInventory=serde_json::from_str(&text).context("memory review through pinned SSH")?;
                inventory.validate()?;break;
            }
        }
        tx.send(Input::HostInformation).await?;
        loop {
            if let Event::HostInformation{text}=output.recv().await.context("host metadata ended")? {
                let info:zvyaz_protocol::device::HostInformation=serde_json::from_str(&text).context("host metadata through pinned SSH")?;
                info.negotiate(1,1,&["monitor.native.v1"])?;
                anyhow::ensure!(info.operating_system==std::env::consts::OS,"host OS changed in transit");
                break;
            }
        }
        eprintln!("native monitor: real Mach samples, cancellation, PID pages, RSS review and host metadata through pinned OpenSSH/relay passed");
        anyhow::Ok(())
    }).await;
    stop.cancel();
    task.await?;
    result?
}

// Opt in on a Mac with the native monitor installed. No real device credentials.
async fn soak_workspace(config: &ClientConfig) -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use tokio::sync::{mpsc, watch};
    use zvyaz_core::workspace::{self, Command, Event, Request, TerminalSpec};
    let (tx, rx) = mpsc::channel(8);
    let (events, mut output) = mpsc::channel(32);
    let (_path, network) = watch::channel(true);
    let stop = CancellationToken::new();
    let task = tokio::spawn(workspace::run(
        Request {
            version: 1,
            config: config.clone(),
            terminals: vec![TerminalSpec {
                id: 0,
                name: "zvyaz_test".into(),
                cols: 80,
                rows: 24,
            }],
        },
        rx,
        events,
        stop.clone(),
        network,
    ));
    let check = async {
        let epoch = loop {
            match output.recv().await.context("setup")? {
                Event::TerminalState{epoch,value,..} if value=="connected" => break epoch,
                Event::State{value} if value=="connecting" || value=="connected" => {},
                Event::State{..}|Event::TerminalError{..} => bail!("setup failed"),
                _ => {}
            }
        };
        tx.send(Command::SystemMonitor{enabled:true,mode:Default::default()}).await?;
        let start = std::time::Instant::now();
        for cycle in 0..=180 {
            let marker = format!("SOAK_{cycle}_OK");
            let line = format!("printf 'SOAK_%s_OK\\n' {cycle}\n");
            tx.send(Command::TerminalInput{id:0,epoch,data:STANDARD.encode(line)}).await?;
            let mut buffer = Vec::new();
            let mut sample = false;
            let mut reply = false;
            let deadline = tokio::time::sleep(Duration::from_secs(10));
            tokio::pin!(deadline);
            loop {
                tokio::select! {
                    _=&mut deadline => break,
                    event=output.recv()=>match event.context("ended")? {
                        Event::TerminalOutput{data,..}=> {
                            buffer.extend(STANDARD.decode(data)?);
                            anyhow::ensure!(buffer.len()<65536);
                            reply |= buffer.windows(marker.len()).any(|w| w==marker.as_bytes());
                        }
                        Event::Metrics{text}=> {
                            let point:orium_monitor::Snapshot=serde_json::from_str(&text)?;
                            point.validate()?;
                            sample = true;
                        }
                        Event::MetricsEnded{..}=>bail!("monitor ended"), Event::State{..}=>bail!("session interrupted"), Event::TerminalState{..}|Event::TerminalError{..}=>bail!("terminal interrupted"),
                        Event::Connectivity{reconnects,active_tasks,..}=>anyhow::ensure!(reconnects==0 && active_tasks<=4),
                        _=>{}
                    }
                }
            }
            anyhow::ensure!(reply && sample,"probe {cycle}: terminal={reply} monitor={sample}");
            if cycle%6==0 {eprintln!("soak: {}s",start.elapsed().as_secs());}
        }
        anyhow::Ok(())
    }.await;
    stop.cancel();
    tokio::time::timeout(Duration::from_secs(3), task).await??;
    check
}
