//! Named PTYs multiplexed over one authenticated SSH connection. No shell input
//! survives a channel epoch. Legacy single-terminal API is intentionally separate.
use super::{ClientConfig, Session, validate_session_name, validate_size};
use anyhow::{Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use russh::ChannelMsg;
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, sync::Arc, time::Duration};
use tokio::{
    sync::{mpsc, watch},
    task::JoinSet,
};
use tokio_util::sync::CancellationToken;

pub const TERMINAL_LIMIT: usize = 4;
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TerminalSpec {
    pub id: u8,
    pub name: String,
    pub cols: u32,
    pub rows: u32,
}
impl TerminalSpec {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            usize::from(self.id) < TERMINAL_LIMIT,
            "invalid terminal slot"
        );
        validate_session_name(&self.name)?;
        validate_size(self.cols, self.rows)
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub version: u8,
    pub config: ClientConfig,
    pub terminals: Vec<TerminalSpec>,
}
impl Request {
    pub fn validate(&self) -> Result<()> {
        ensure!(self.version == 1, "unsupported workspace version");
        self.config.validate()?;
        ensure!(self.terminals.len() <= TERMINAL_LIMIT, "too many terminals");
        let mut registry = BTreeMap::new();
        for spec in &self.terminals {
            insert(&mut registry, spec.clone())?;
        }
        Ok(())
    }
}
#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MetricRange {
    Hour,
    Day,
    Week,
    Month,
}
impl MetricRange {
    fn command(self) -> &'static str {
        match self {
            Self::Hour => {
                r#"exec "$HOME/Library/Application Support/ORIUM/bin/orium-monitor" history-hour"#
            }
            Self::Day => {
                r#"exec "$HOME/Library/Application Support/ORIUM/bin/orium-monitor" history-day"#
            }
            Self::Week => {
                r#"exec "$HOME/Library/Application Support/ORIUM/bin/orium-monitor" history-week"#
            }
            Self::Month => {
                r#"exec "$HOME/Library/Application Support/ORIUM/bin/orium-monitor" history-month"#
            }
        }
    }
}
#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LinuxTool {
    Processes,
    Ports,
    Docker,
    Summary,
    Metrics,
}
impl LinuxTool {
    pub fn command(self) -> String {
        let prefix = "test \"$(/usr/bin/uname -s)\" = Linux || exit 1; LC_ALL=C ";
        let command = match self {
            Self::Processes => {
                r#"/usr/bin/ps -u "$(/usr/bin/id -u)" -o pid,pcpu,rss,comm --sort=-pcpu | /usr/bin/awk 'NR<=41 {print} END {if(NR==0)exit 1}'"#
            }
            Self::Ports => {
                r#"/usr/bin/ss -ltnp | /usr/bin/awk 'NR<=81 {print} END {if(NR==0)exit 1}'"#
            }
            Self::Docker => {
                r#"/usr/bin/docker --host unix:///var/run/docker.sock container ls -a --format 'table {{.Names}}\t{{.State}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}' | /usr/bin/awk 'NR<=41 {print} END {if(NR==0)exit 1}'"#
            }
            Self::Metrics => {
                r#"/usr/bin/printf '@time_a\n'; /usr/bin/cat /proc/uptime; /usr/bin/printf '@cpu_a\n'; /usr/bin/awk '/^cpu/ {if(++n<=129)print;next} {exit}' /proc/stat; /usr/bin/printf '@net_a\n'; /usr/bin/cat /proc/net/dev; /bin/sleep 0.25; /usr/bin/printf '@time_b\n'; /usr/bin/cat /proc/uptime; /usr/bin/printf '@cpu_b\n'; /usr/bin/awk '/^cpu/ {if(++n<=129)print;next} {exit}' /proc/stat; /usr/bin/printf '@net_b\n'; /usr/bin/cat /proc/net/dev; /usr/bin/printf '@mem\n'; /usr/bin/cat /proc/meminfo; /usr/bin/printf '@load\n'; /usr/bin/cat /proc/loadavg; /usr/bin/printf '@disk\n'; /usr/bin/df -P -B1 /"#
            }
            Self::Summary => "/usr/bin/uptime && /usr/bin/free -b && /usr/bin/df -P -B1 /",
        };
        format!("{prefix}{command}")
    }
}
#[derive(Clone)]
enum NativeQuery {
    Git(u64, crate::git_inspect::Query),
    ScreenPreview(u64),
    Linux(LinuxTool),
    WindowsMetrics,
    Platform,
    HostInformation,
    Processes(Option<u32>),
    MemoryProcesses,
    Events,
    Series { range: MetricRange, metric: String },
    Terminate { pid: u32, start: u64 },
}
impl NativeQuery {
    fn command(&self) -> Result<String> {
        let prefix = r#"if test "$(/usr/bin/uname -s)" = Linux; then ORIUM_METRICS_BIN="$HOME/.local/share/orium-host/bin/orium-monitor"; else ORIUM_METRICS_BIN="$HOME/Library/Application Support/ORIUM/bin/orium-monitor"; fi; exec "$ORIUM_METRICS_BIN" "#;
        Ok(match self {
            Self::Git(id, query) => {
                ensure!(*id > 0, "invalid Git request");
                query.command()?
            }
            Self::ScreenPreview(id) => {
                ensure!(*id > 0, "invalid screen request");
                r#"exec "$HOME/Library/Application Support/ORIUM/bin/orium-screen" capture"#.into()
            }
            Self::Linux(tool) => tool.command(),
            Self::WindowsMetrics => windows_metrics_command().into(),
            Self::Platform => "/usr/bin/uname -s || powershell.exe -NoProfile -NonInteractive -Command \"Write-Output windows\"".into(),
            Self::HostInformation => format!("{prefix}capabilities"),
            Self::Processes(None) => format!("{prefix}processes"),
            Self::MemoryProcesses => format!("{prefix}processes-memory"),
            Self::Processes(Some(after)) => format!("{prefix}processes-page {after}"),
            Self::Events => format!("{prefix}events"),
            Self::Series { range, metric } => {
                ensure!(
                    orium_monitor::series::valid_key(metric),
                    "invalid metric key"
                );
                let range = match range {
                    MetricRange::Hour => "hour",
                    MetricRange::Day => "day",
                    MetricRange::Week => "week",
                    MetricRange::Month => "month",
                };
                format!("{prefix}series-{range} '{metric}'")
            }
            Self::Terminate { pid, start } => {
                ensure!(*pid > 1 && *start > 0, "invalid process identity");
                format!("{prefix}terminate {pid} {start}")
            }
        })
    }
    fn event(&self, text: String) -> Event {
        match self {
            Self::Git(id, _) => Event::GitReport {
                request_id: *id,
                text,
            },
            Self::ScreenPreview(id) => Event::ScreenPreview {
                request_id: *id,
                text,
            },
            Self::Linux(tool) => match tool {
                LinuxTool::Processes => Event::Processes { text },
                LinuxTool::Ports => Event::Ports { text },
                LinuxTool::Docker => Event::Docker { text },
                LinuxTool::Summary => Event::Monitor { text },
                LinuxTool::Metrics => Event::LinuxMetrics {
                    text: crate::linux_metrics::parse(&text)
                        .and_then(|s| serde_json::to_string(&s).ok())
                        .unwrap_or_else(|| "{}".to_string()),
                },
            },
            Self::WindowsMetrics => Event::WindowsMetrics { text },
            Self::Processes(_) | Self::MemoryProcesses => Event::NativeProcesses { text },
            Self::Platform => Event::HostPlatform { text },
            Self::HostInformation => Event::HostInformation { text },
            Self::Events => Event::NativeEvents { text },
            Self::Series { .. } => Event::MetricSeries { text },
            Self::Terminate { .. } => Event::ProcessControl { text },
        }
    }
}
#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MetricMode {
    #[default]
    Auto,
    Live,
    Home,
    Emergency,
}
#[derive(Clone, Copy)]
struct MetricPolicy {
    mode: MetricMode,
    weak: bool,
}
impl MetricPolicy {
    fn name(self) -> &'static str {
        match self.mode {
            MetricMode::Emergency => "emergency",
            MetricMode::Home => "home",
            MetricMode::Auto if self.weak => "weak",
            _ => "live",
        }
    }
    fn command(self) -> String {
        let operation = match self.name() {
            "home" => "stream-home-delta",
            "weak" => "stream-weak-delta",
            "emergency" => "stream-emergency-delta",
            _ => "stream-delta",
        };
        format!(
            "if test \"$(/usr/bin/uname -s)\" = Linux; then exec \"$HOME/.local/share/orium-host/bin/orium-monitor\" {operation}; else exec \"$HOME/Library/Application Support/ORIUM/bin/orium-monitor\" {operation}; fi"
        )
    }
    fn timeout(self) -> Duration {
        Duration::from_secs(match self.name() {
            "home" => 20,
            "weak" => 27,
            "emergency" => 72,
            _ => 12,
        })
    }
}
#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    ClipboardGet {
        request_id: u64,
    },
    ClipboardPut {
        request_id: u64,
        data: String,
    },
    Files {
        request: crate::files::Request,
    },
    FilesCancel,
    GitInspect {
        request_id: u64,
        query: crate::git_inspect::Query,
    },
    GitCancel {
        request_id: u64,
    },
    ScreenPreview {
        request_id: u64,
    },
    ScreenPreviewCancel {
        request_id: u64,
    },
    Monitor,
    MetricHistory {
        range: MetricRange,
    },
    SystemMonitor {
        enabled: bool,
        #[serde(default)]
        mode: MetricMode,
    },
    InspectPorts,
    InspectDocker,
    InspectProcesses,
    NativeProcesses {
        #[serde(default)]
        after_pid: Option<u32>,
    },
    MemoryProcesses {},
    NativeEvents,
    WindowsMetrics {},
    LinuxInspect {
        kind: LinuxTool,
    },
    IdentifyHost,
    HostInformation,
    MetricSeries {
        range: MetricRange,
        metric: String,
    },
    TerminateProcess {
        pid: u32,
        start_time_us: u64,
    },
    TerminalOpen {
        id: u8,
        name: String,
        cols: u32,
        rows: u32,
    },
    TerminalClose {
        id: u8,
    },
    TerminalInput {
        id: u8,
        epoch: u64,
        data: String,
    },
    TerminalResize {
        id: u8,
        cols: u32,
        rows: u32,
    },
}
#[derive(Debug, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    Clipboard {
        request_id: u64,
        value: &'static str,
        data: Option<ClipboardPayload>,
    },
    Files {
        response: crate::files::Response,
    },
    GitReport {
        request_id: u64,
        text: String,
    },
    ScreenPreview {
        request_id: u64,
        text: String,
    },
    LinuxMetrics {
        text: String,
    },
    WindowsMetrics {
        text: String,
    },
    Monitor {
        text: String,
    },
    MetricHistory {
        text: String,
    },
    Metrics {
        text: String,
    },
    MetricsEnded {
        text: String,
    },
    Ports {
        text: String,
    },
    Docker {
        text: String,
    },
    Processes {
        text: String,
    },
    HostPlatform {
        text: String,
    },
    HostInformation {
        text: String,
    },
    NativeProcesses {
        text: String,
    },
    NativeEvents {
        text: String,
    },
    MetricSeries {
        text: String,
    },
    ProcessControl {
        text: String,
    },
    Connectivity {
        direct: bool,
        relay_rtt_us: Option<u64>,
        ssh_rtt_us: Option<u64>,
        received_bytes: u64,
        sent_bytes: u64,
        reconnects: u64,
        network_errors: u64,
        recovery_ms: u64,
        active_tasks: u32,
        queued_send_bytes: u64,
        queued_receive_bytes: u64,
        feature_traffic: crate::traffic::Snapshot,
        input_queue_messages: u32,
    },
    State {
        value: String,
    },
    Tunnel {
        remote_port: u16,
        local_port: u16,
    },
    Error {
        message: String,
    },
    TerminalState {
        id: u8,
        epoch: u64,
        value: String,
    },
    TerminalOutput {
        id: u8,
        epoch: u64,
        data: String,
    },
    TerminalError {
        id: u8,
        message: String,
    },
}
fn insert(registry: &mut BTreeMap<u8, TerminalSpec>, spec: TerminalSpec) -> Result<()> {
    spec.validate()?;
    ensure!(
        !registry.contains_key(&spec.id),
        "terminal slot already exists"
    );
    ensure!(
        !registry.values().any(|s| s.name == spec.name),
        "tmux name already attached"
    );
    registry.insert(spec.id, spec);
    Ok(())
}
fn offline(registry: &mut BTreeMap<u8, TerminalSpec>, command: Command) -> Result<()> {
    match command {
        Command::TerminalOpen {
            id,
            name,
            cols,
            rows,
        } => insert(
            registry,
            TerminalSpec {
                id,
                name,
                cols,
                rows,
            },
        ),
        Command::TerminalClose { id } => {
            registry.remove(&id);
            Ok(())
        }
        Command::TerminalResize { id, cols, rows } => {
            validate_size(cols, rows)?;
            if let Some(spec) = registry.get_mut(&id) {
                spec.cols = cols;
                spec.rows = rows;
            }
            Ok(())
        }
        Command::ClipboardGet { .. }
        | Command::ClipboardPut { .. }
        | Command::GitInspect { .. }
        | Command::GitCancel { .. }
        | Command::ScreenPreview { .. }
        | Command::ScreenPreviewCancel { .. }
        | Command::SystemMonitor { .. }
        | Command::MetricHistory { .. }
        | Command::WindowsMetrics { .. }
        | Command::LinuxInspect { .. }
        | Command::IdentifyHost
        | Command::HostInformation
        | Command::NativeEvents
        | Command::MetricSeries { .. }
        | Command::TerminateProcess { .. }
        | Command::NativeProcesses { .. }
        | Command::MemoryProcesses { .. }
        | Command::Files { .. }
        | Command::FilesCancel
        | Command::InspectProcesses
        | Command::InspectDocker
        | Command::InspectPorts
        | Command::Monitor
        | Command::TerminalInput { .. } => Ok(()), // Never retain/replay input.
    }
}
async fn state(events: &mpsc::Sender<Event>, value: &str) -> Result<()> {
    events
        .send(Event::State {
            value: value.into(),
        })
        .await?;
    Ok(())
}
async fn report(events: &mpsc::Sender<Event>, message: &str) -> Result<()> {
    events
        .send(Event::Error {
            message: message.into(),
        })
        .await?;
    Ok(())
}
// Poll control intent while DNS/auth/setup/backoff is pending. The caller wraps
// this entire future in network/cancellation select; input is always discarded.
async fn waiting<T>(
    future: impl Future<Output = T>,
    registry: &mut BTreeMap<u8, TerminalSpec>,
    commands: &mut mpsc::Receiver<Command>,
    events: &mpsc::Sender<Event>,
) -> Result<T> {
    tokio::pin!(future);
    loop {
        tokio::select! {
            result = &mut future => return Ok(result),
            command = commands.recv() => {
                let Some(command) = command else { bail!("command channel closed"); };
                if offline(registry, command).is_err() { report(events, "Terminal request rejected: check slot, size and unique tmux name").await?; }
            }
        }
    }
}
struct ConnectionHistory {
    reconnects: u64,
    network_errors: u64,
    recovering: std::time::Instant,
    received: u64,
    sent: u64,
    traffic: Arc<crate::traffic::Counters>,
}
#[derive(Default)]
struct ObservedConnection {
    since: std::sync::OnceLock<std::time::Instant>,
    connected: std::sync::atomic::AtomicBool,
    metrics: std::sync::Mutex<Option<Arc<zvyaz_transport::Metrics>>>,
}
static NEXT_SESSION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

struct AttemptLog {
    session_id: u64,
    generation: u64,
    observed: Arc<ObservedConnection>,
    reason: String,
}

impl Drop for AttemptLog {
    fn drop(&mut self) {
        use std::io::Write;
        let transport = self
            .observed
            .metrics
            .lock()
            .ok()
            .and_then(|m| {
                m.as_ref()
                    .map(|m| if m.snapshot().direct { "lan" } else { "relay" })
            })
            .unwrap_or("pending");
        let _ = writeln!(
            std::io::stderr(),
            "{}",
            serde_json::json!({
                "event":"workspace_end","session_id":self.session_id,"generation":self.generation,
                "transport":transport,"disconnect_reason":self.reason,
                "lifetime_ms":self.observed.since.get().map(|t|t.elapsed().as_millis())
            })
        );
    }
}

// Never interpolate raw SSH errors, addresses or terminal data.
fn disconnect_reason(error: &anyhow::Error) -> String {
    if let Some(failure) = error.downcast_ref::<zvyaz_transport::Failure>() {
        return failure.to_string();
    }
    match error.to_string().as_str() {
        "SSH channel renewal budget reached" | "SSH terminal renewal budget reached" => {
            "local_channel_budget"
        }
        "SSH connection closed" => "ssh_closed",
        "terminal channel failed or close timed out" => "terminal_channel",
        "terminal input queue full; connection closed to avoid lost input" => "input_full",
        "terminal resize queue full" => "resize_full",
        "SSH key was not authorized on Mac" => "auth_rejected",
        _ if matches!(
            error.downcast_ref::<russh::Error>(),
            Some(russh::Error::UnknownKey)
        ) =>
        {
            "host_key"
        }
        _ => "workspace_error",
    }
    .into()
}

pub async fn run(
    request: Request,
    mut commands: mpsc::Receiver<Command>,
    events: mpsc::Sender<Event>,
    stop: CancellationToken,
    mut network: watch::Receiver<bool>,
) {
    if request.validate().is_err() {
        return;
    }
    let mut registry = request.terminals.into_iter().map(|s| (s.id, s)).collect();
    let config = request.config;
    let session_id = NEXT_SESSION.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let mut generation = 0;
    let mut workers_state = WorkspaceState::default();
    let mut network_open = true;
    let mut attempt: u32 = 0;
    let mut history = ConnectionHistory {
        reconnects: 0,
        network_errors: 0,
        recovering: std::time::Instant::now(),
        received: 0,
        sent: 0,
        traffic: Arc::new(crate::traffic::Counters::default()),
    };
    // All event sends, setup and worker I/O are underneath this root select.
    let work = async {
        loop {
            if network_open && !*network.borrow_and_update() {
                state(&events, "waiting_network").await?;
                while !*network.borrow() {
                    let changed =
                        waiting(network.changed(), &mut registry, &mut commands, &events).await?;
                    if changed.is_err() {
                        network_open = false;
                        break;
                    }
                    network.borrow_and_update();
                }
            }
            state(&events, "connecting").await?;
            let started = std::time::Instant::now();
            let observed = Arc::new(ObservedConnection::default());
            generation += 1;
            let mut log = AttemptLog {
                session_id,
                generation,
                observed: observed.clone(),
                reason: "local_cancel".into(),
            };
            let result = tokio::select! {
                result = active(&config, &mut registry, &mut commands, &events, &mut workers_state, &history, observed.clone()) => Some(result),
                changed = network.changed(), if network_open => { if changed.is_err() { network_open = false; } None },
            };
            retire_files(&mut workers_state.files).await;
            log.reason = match &result {
                None if !network_open => "observer_closed".into(),
                None if *network.borrow() => "ios_path_changed".into(),
                None => "ios_offline".into(),
                Some(Ok(())) => "workspace_finished".into(),
                Some(Err(e)) => disconnect_reason(e),
            };
            drop(log);
            if observed
                .connected
                .load(std::sync::atomic::Ordering::Relaxed)
            {
                history.reconnects = history.reconnects.saturating_add(1);
                history.recovering = std::time::Instant::now();
                if let Some(metrics) = observed.metrics.lock().unwrap().as_ref() {
                    let metrics = metrics.snapshot();
                    history.received = history.received.saturating_add(metrics.received_bytes);
                    history.sent = history.sent.saturating_add(metrics.sent_bytes);
                }
            }
            if commands.is_closed() {
                return anyhow::Ok(());
            }
            if let Some(result) = result {
                history.network_errors = history.network_errors.saturating_add(u64::from(
                    result
                        .as_ref()
                        .err()
                        .is_some_and(|e| e.downcast_ref::<zvyaz_transport::Failure>().is_some()),
                ));
                let permanent = result.as_ref().err().is_some_and(|e| {
                    !zvyaz_transport::retryable(e)
                        || matches!(
                            e.downcast_ref::<russh::Error>(),
                            Some(russh::Error::UnknownKey)
                        )
                        || e.to_string() == "SSH key was not authorized on Mac"
                });
                let message = result
                    .as_ref()
                    .err()
                    .and_then(|e| e.downcast_ref::<zvyaz_transport::Failure>())
                    .map(ToString::to_string)
                    .unwrap_or_else(|| "SSH connection ended; reconnecting named terminals".into());
                report(&events, &message).await?;
                if permanent {
                    state(&events, "disconnected").await?;
                    return Ok(());
                }

                state(&events, "reconnecting").await?;
                if started.elapsed() > Duration::from_secs(60) {
                    attempt = 0;
                }
                tokio::select! {
                    _ = waiting(tokio::time::sleep(zvyaz_transport::backoff(attempt)), &mut registry, &mut commands, &events) => {},
                    changed = network.changed(), if network_open => { if changed.is_err() { network_open = false; } attempt = 0; continue; },
                }
                attempt = attempt.saturating_add(1);
            } else {
                attempt = 0;
                state(&events, "reconnecting").await?;
            }
        }
    };
    tokio::select! { biased; _ = stop.cancelled() => {}, _ = work => {} }
    retire_files(&mut workers_state.files).await;
}
enum Input {
    Data(Vec<u8>),
    Resize(u32, u32),
}
struct Worker {
    epoch: u64,
    ready: bool,
    commands: mpsc::Sender<Input>,
    stop: CancellationToken,
}
// Keep the worker reachable when a path change or shutdown drops active().
#[derive(Default)]
struct WorkspaceState {
    next_epoch: u64,
    files: Option<FilesWorker>,
}
async fn active(
    config: &ClientConfig,
    registry: &mut BTreeMap<u8, TerminalSpec>,
    commands: &mut mpsc::Receiver<Command>,
    events: &mpsc::Sender<Event>,
    workers_state: &mut WorkspaceState,
    history: &ConnectionHistory,
    observed: Arc<ObservedConnection>,
) -> Result<()> {
    let session = Arc::new(
        waiting(
            Session::connect_observed(config, history.traffic.clone()),
            registry,
            commands,
            events,
        )
        .await??,
    );
    let mut tunnels = Vec::new();
    for &port in &config.allowed_ports {
        let tunnel = waiting(session.forward(port), registry, commands, events).await??;
        events
            .send(Event::Tunnel {
                remote_port: port,
                local_port: tunnel.port,
            })
            .await?;
        tunnels.push(tunnel);
    }
    // Drain queued intent before creating channels; no old keystroke can enter a
    // new epoch even when it arrived in the setup/connected notification gap.
    for _ in 0..commands.max_capacity() {
        match commands.try_recv() {
            Ok(command) => {
                if offline(registry, command).is_err() {
                    report(events, "Terminal request rejected").await?;
                }
            }
            Err(_) => break,
        }
    }
    let mut tasks = JoinSet::new();
    // russh 0.65.4 removes its protocol-channel entry when close is queued,
    // before peer ACK; its read-half cannot be used to await that ACK. Bound
    // channel churn as well as concurrency, renewing the SSH socket after 8
    // potentially retained opens. Snapshot channels explicitly closed by
    // the peer are removed by russh and do not consume this budget.
    let mut opened = registry.len();
    let WorkspaceState { next_epoch, files } = workers_state;
    let mut files_generation = 0u64;
    let (files_output, mut files_events) = mpsc::channel::<crate::files::Response>(2);
    let mut monitoring = false;
    let mut git_stop: Option<(u64, CancellationToken)> = None;
    let mut screen_stop: Option<(u64, CancellationToken)> = None;
    let mut metric_stop: Option<(CancellationToken, watch::Sender<MetricPolicy>)> = None;
    let mut desired_monitor: Option<MetricPolicy> = None;
    let mut workers = BTreeMap::<u8, Worker>::new();
    let (output, mut incoming) = mpsc::channel(32);
    for spec in registry.values() {
        spawn(
            &mut tasks,
            &mut workers,
            &session,
            spec.clone(),
            next_epoch,
            &output,
        );
    }
    observed
        .connected
        .store(true, std::sync::atomic::Ordering::Relaxed);
    observed.since.get_or_init(std::time::Instant::now);
    *observed.metrics.lock().unwrap() = Some(session._transport.metrics_handle());
    let recovery_ms = history
        .recovering
        .elapsed()
        .as_millis()
        .min(u128::from(u64::MAX)) as u64;
    state(events, "connected").await?;
    let mut ssh_rtt_us = None;
    let mut next_observation = tokio::time::Instant::now();
    let mut ping_pending = false;
    let mut health = tokio::time::interval(Duration::from_millis(250));
    loop {
        tokio::select! {
            Some(response) = files_events.recv() => {
                if files.is_none() || response.generation != files_generation { continue; }
                let failed = response.error.is_some();
                events.send(Event::Files { response }).await?;
                if failed { opened -= retire_files(files).await; }
            }
            _ = health.tick() => {
                if let Some(failure) = session._transport.failure() { return Err(failure.into()); }
                ensure!(!session.handle.is_closed(), "SSH connection closed");
                if tokio::time::Instant::now()>=next_observation {
                    next_observation=tokio::time::Instant::now()+Duration::from_secs(10);
                    let metrics=session._transport.metrics();
                    if let Some((_,policy))=&metric_stop {let weak=metrics.relay_rtt_us.is_some_and(|n|n>750000)||ssh_rtt_us.is_some_and(|n|n>1500000);policy.send_if_modified(|value|{if value.weak!=weak {value.weak=weak;true}else{false}});}
                    events.send(Event::Connectivity{direct:metrics.direct,relay_rtt_us:metrics.relay_rtt_us,ssh_rtt_us,received_bytes:history.received.saturating_add(metrics.received_bytes),sent_bytes:history.sent.saturating_add(metrics.sent_bytes),reconnects:history.reconnects,network_errors:history.network_errors,recovery_ms,active_tasks:tasks.len() as u32,queued_send_bytes:metrics.queued_send_bytes,queued_receive_bytes:metrics.queued_receive_bytes,feature_traffic:session.traffic.snapshot(),input_queue_messages:workers.values().map(|w|(w.commands.max_capacity()-w.commands.capacity()) as u32).sum()}).await?;
                    if !ping_pending {
                        ping_pending=true;let session=session.clone();let output=output.clone();tasks.spawn(async move {
                            let started=std::time::Instant::now();let response=tokio::time::timeout(Duration::from_secs(5),session.handle.send_ping()).await;
                            let micros=if response.is_ok_and(|r|r.is_ok())&&!session.handle.is_closed(){Some(started.elapsed().as_micros().min(u128::from(u64::MAX)) as u64)}else{None};
                            let _=output.send(Message::Latency(micros)).await;
                        });
                    }
                }
            }
            Some(message) = incoming.recv() => {
                let event = match message {
                    Message::PeerClosed => { opened -= 1; continue; }
                    Message::Latency(value)=>{ssh_rtt_us=value;ping_pending=false;continue;},
                    Message::Event(event) => event,
                    Message::Done(id, epoch, result) => {
                        if workers.get(&id).is_none_or(|w| w.epoch != epoch) { continue; }
                        workers.remove(&id);
                        if let Err(error) = result { events.send(Event::TerminalError {id, message: if error.downcast_ref::<tokio::time::error::Elapsed>().is_some() { "SSH channel operation timed out".into() } else { "SSH channel operation failed".into() }}).await?; bail!("terminal channel failed or close timed out"); }
                        events.send(Event::TerminalState {id, epoch, value: "closed".into()}).await?;
                        continue;
                    }
                };
                let valid = match &event {
                    Event::Metrics {..} => metric_stop.is_some(),
                    Event::MetricsEnded {..} => {
                        let cancelled=metric_stop.take().is_some_and(|(stop,_)|stop.is_cancelled());
                        if cancelled && opened < 8 && let Some(policy)=desired_monitor && !monitoring && workers.len()+usize::from(files.is_some())<4 {metric_stop=Some(spawn_monitor(&mut tasks,session.clone(),output.clone(),policy,&mut opened)?);continue;}
                        true
                    },
                    Event::GitReport {request_id,..} if git_stop.as_ref().is_some_and(|(id,stop)|id==request_id && !stop.is_cancelled()) => {git_stop=None;monitoring=false;true},
                    Event::ScreenPreview {request_id,..} if screen_stop.as_ref().is_some_and(|(id,stop)|id==request_id && !stop.is_cancelled()) => {screen_stop=None;monitoring=false;true},
                    Event::Clipboard {..} | Event::WindowsMetrics {..} | Event::LinuxMetrics {..} | Event::HostPlatform {..} | Event::HostInformation {..} | Event::NativeEvents {..} | Event::MetricSeries {..} | Event::ProcessControl {..} | Event::NativeProcesses {..} | Event::MetricHistory {..} | Event::Processes {..} | Event::Docker {..} | Event::Ports {..} | Event::Monitor {..} => { monitoring = false; true },
                    Event::TerminalState {id, epoch, value} => {
                        if let Some(w) = workers.get_mut(id).filter(|w| w.epoch == *epoch && !w.stop.is_cancelled()) { w.ready = value == "connected"; true } else { false }
                    },
                    Event::TerminalOutput {id, epoch, ..} => workers.get(id).is_some_and(|w| w.epoch == *epoch && !w.stop.is_cancelled()),
                    Event::TerminalError {id, ..} => workers.get(id).is_some_and(|w| !w.stop.is_cancelled()),
                    _ => false,
                };
                if valid { events.send(event).await?; }
            }
            Some(done) = tasks.join_next(), if !tasks.is_empty() => {
                done?;
            }
            command = commands.recv() => {
                let Some(command) = command else { return Ok(()); };
                match command {
                    Command::ClipboardGet {request_id} | Command::ClipboardPut {request_id,..} => {
                        if monitoring || opened>=8 || workers.len()+usize::from(metric_stop.is_some())+usize::from(files.is_some())>=4 {
                            events.send(Event::Clipboard{request_id,value:"busy",data:None}).await?;
                            continue;
                        }
                        let payload = match command {
                            Command::ClipboardPut{data,..} => {
                                let decoded=STANDARD.decode(data).ok().filter(|bytes|
                                    !bytes.is_empty() && bytes.len()<=CLIPBOARD_LIMIT && !bytes.contains(&0) && std::str::from_utf8(bytes).is_ok());
                                if decoded.is_none(){
                                    events.send(Event::Clipboard{request_id,value:"failed",data:None}).await?;
                                    continue;
                                }
                                decoded
                            },
                            _ => None,
                        };
                        monitoring=true;
                        opened+=1;
                        let session=session.clone();
                        let output=output.clone();
                        tasks.spawn(async move {
                            let result=transfer_clipboard(&session,&output,payload).await;
                            let (value,data)=match result {
                                Ok(response)=>response,
                                _=>("failed",None),
                            };
                            let _=output.send(Message::Event(Event::Clipboard{request_id,value,data})).await;
                        });
                    }
                    Command::FilesCancel => { opened -= retire_files(files).await; },
                    Command::Files { request } => {
                        if !request.valid() {
                            events.send(Event::Files { response: crate::files::Response::error(request.id,"invalid_request") }).await?;
                            continue;
                        }
                        if files.as_ref().is_some_and(|worker|worker.task.is_finished()) { opened -= retire_files(files).await; }
                        if files.is_none() {
                            if monitoring || workers.len()+usize::from(metric_stop.is_some())>=4 || opened>=8 {
                                events.send(Event::Files { response: crate::files::Response::error(request.id,"channel_busy") }).await?;
                                continue;
                            }
                            opened+=1;
                            let (tx,rx)=mpsc::channel(1);
                            let stop=CancellationToken::new();
                            files_generation+=1;
                            let task=tokio::spawn(crate::files::run(session.clone(),rx,files_output.clone(),stop.clone(),files_generation));
                            *files=Some(FilesWorker{commands:tx,stop,task});
                        }
                        let id=request.id;
                        if files.as_ref().unwrap().commands.try_send(request).is_err() {
                            events.send(Event::Files { response: crate::files::Response::error(id,"channel_busy") }).await?;
                        }
                    },
                    Command::SystemMonitor { enabled,mode } => {
                        if !enabled {desired_monitor=None;if let Some((stop,_))=&metric_stop {stop.cancel();}}
                        else {
                            let policy=MetricPolicy{mode,weak:session._transport.metrics().relay_rtt_us.is_some_and(|n|n>750000)};desired_monitor=Some(policy);
                            if let Some((_,sender))=&metric_stop {sender.send_replace(policy);}
                            else if opened>=8 || monitoring || workers.len()+usize::from(files.is_some())>=4 {events.send(Event::MetricsEnded{text:"Нужен свободный SSH-канал.".into()}).await?;}
                            else {metric_stop=Some(spawn_monitor(&mut tasks,session.clone(),output.clone(),policy,&mut opened)?);}
                        }
                    },
                    Command::GitCancel {request_id} => {if git_stop.as_ref().is_some_and(|(id,_)|*id==request_id) {if let Some((_,stop))=git_stop.take(){stop.cancel();}monitoring=false;}},
                    Command::ScreenPreviewCancel {request_id} => {if screen_stop.as_ref().is_some_and(|(id,_)|*id==request_id) {if let Some((_,stop))=screen_stop.take(){stop.cancel();}monitoring=false;}},
                    Command::WindowsMetrics { .. } | Command::GitInspect {..} | Command::ScreenPreview {..} | Command::LinuxInspect {..} | Command::IdentifyHost | Command::HostInformation | Command::NativeEvents | Command::MetricSeries {..} | Command::TerminateProcess {..} | Command::NativeProcesses { .. } | Command::MemoryProcesses { .. } | Command::Monitor | Command::InspectPorts | Command::InspectDocker | Command::InspectProcesses | Command::MetricHistory { .. } => {
                        let native = match &command {Command::GitInspect{request_id,query}=>Some(NativeQuery::Git(*request_id,query.clone())),Command::ScreenPreview{request_id}=>Some(NativeQuery::ScreenPreview(*request_id)),Command::WindowsMetrics { .. }=>Some(NativeQuery::WindowsMetrics),Command::LinuxInspect{kind}=>Some(NativeQuery::Linux(*kind)),Command::IdentifyHost=>Some(NativeQuery::Platform),Command::HostInformation=>Some(NativeQuery::HostInformation),Command::NativeProcesses { after_pid }=>Some(NativeQuery::Processes(*after_pid)),Command::MemoryProcesses { .. }=>Some(NativeQuery::MemoryProcesses),Command::NativeEvents=>Some(NativeQuery::Events),Command::MetricSeries{range,metric}=>Some(NativeQuery::Series{range:*range,metric:metric.clone()}),Command::TerminateProcess{pid,start_time_us}=>Some(NativeQuery::Terminate{pid:*pid,start:*start_time_us}),_=>None};
                        if let Some(query)=&native&& query.command().is_err(){events.send(query.event("Некорректный запрос.".into())).await?;continue;}
                        let history = if let Command::MetricHistory { range } = command {Some(range)}else{None};
                        let ports = matches!(command, Command::InspectPorts);
                        let docker = matches!(command, Command::InspectDocker);
                        let processes = matches!(command, Command::InspectProcesses);
                        if opened>=8 || monitoring || workers.len() + usize::from(metric_stop.is_some()) + usize::from(files.is_some()) >= 4 {
                            let text=if let Some(NativeQuery::Git(_,query))=&native {serde_json::json!({"version":1,"kind":query.kind,"error_code":"channel_busy"}).to_string()}else{"Освободите одну терминальную вкладку или дождитесь предыдущего запроса.".into()};
                            events.send(if let Some(query)=&native {query.event(text)} else if history.is_some() {Event::MetricHistory{text}} else if processes {Event::Processes{text}} else if docker {Event::Docker{text}} else if ports {Event::Ports{text}} else {Event::Monitor{text}}).await?;
                        } else {
                            opened += 1;
                            monitoring = true;
                            let session = session.clone(); let output = output.clone();
                            let screen_cancel=CancellationToken::new();
                            if let Some(NativeQuery::ScreenPreview(id))=&native {screen_stop=Some((*id,screen_cancel.clone()));}
                            if let Some(NativeQuery::Git(id,_))=&native {git_stop=Some((*id,screen_cancel.clone()));}
                            tasks.spawn(async move {
                                let result = if let Some(NativeQuery::Git(_,query))=&native {Ok(git_capture(&session,&screen_cancel,&output,query).await)}else if matches!(native,Some(NativeQuery::ScreenPreview(_))) {Ok(screen_capture(&session,&screen_cancel,&output).await)}else {tokio::time::timeout(Duration::from_secs(8), snapshot(&session, &output, ports, docker, processes, history, native.clone())).await};
                                if screen_cancel.is_cancelled(){return;}
                                let text = match result { Ok(Ok(text)) => text, _ => if docker { "Docker Desktop недоступен, context desktop-linux отсутствует либо ответ превысил лимит. Проверьте Docker Desktop на Mac; конфигурация не изменена.".into() } else { "Запрос недоступен: проверьте поддержку инструмента и свободный SSH-канал.".into() } };
                                let _ = output.send(Message::Event(if let Some(query)=&native {query.event(text)} else if history.is_some() {Event::MetricHistory{text}} else if processes {Event::Processes{text}} else if docker {Event::Docker{text}} else if ports {Event::Ports{text}} else {Event::Monitor{text}})).await;
                            });
                        }
                    },
                    Command::TerminalOpen { id, name, cols, rows } => {
                        let spec = TerminalSpec {id, name, cols, rows};
                        if (workers.len() + usize::from(monitoring) + usize::from(metric_stop.is_some()) + usize::from(files.is_some()) >= 4) || workers.contains_key(&id) || insert(registry, spec.clone()).is_err() {
                            events.send(Event::TerminalError {id, message: "Terminal slot busy, limit exceeded or invalid/duplicate tmux name".into()}).await?;
                        } else {
                            ensure!(opened < 8, "SSH terminal renewal budget reached");
                            opened += 1;
                            spawn(&mut tasks, &mut workers, &session, spec, next_epoch, &output);
                        }
                    },
                    Command::TerminalClose { id } => { registry.remove(&id); if let Some(w) = workers.get_mut(&id) { w.ready = false; w.stop.cancel(); } else { events.send(Event::TerminalState {id, epoch: 0, value: "closed".into()}).await?; } },
                    Command::TerminalInput { id, epoch, data } => {
                        if let Some(w) = workers.get(&id).filter(|w| w.epoch == epoch && w.ready && !w.stop.is_cancelled()) {
                            ensure!(data.len() <= 24 * 1024, "input too large");
                            let bytes = STANDARD.decode(data)?;
                            ensure!(bytes.len() <= 16 * 1024, "input too large");
                            if w.commands.try_send(Input::Data(bytes)).is_err() { bail!("terminal input queue full; connection closed to avoid lost input"); }
                        }
                    },
                    Command::TerminalResize { id, cols, rows } => {
                        validate_size(cols, rows)?;
                        if let Some(spec) = registry.get_mut(&id) { spec.cols = cols; spec.rows = rows; }
                        if let Some(w) = workers.get(&id).filter(|w| !w.stop.is_cancelled())
                            && w.commands.try_send(Input::Resize(cols, rows)).is_err() { bail!("terminal resize queue full"); }
                    },
                }
            }
        }
    }
}
// Retain the read half until the peer closes. Sending CLOSE first makes
// russh remove its channel entry, so a local close is not an acknowledgement.
pub(crate) async fn finish_channel(channel: &mut russh::Channel<russh::client::Msg>) -> bool {
    let confirmed = tokio::time::timeout(Duration::from_secs(1), async {
        channel.eof().await?;
        while let Some(message) = channel.wait().await {
            if matches!(message, ChannelMsg::Close) {
                return anyhow::Ok(true);
            }
        }
        Ok(false)
    })
    .await;
    if matches!(confirmed, Ok(Ok(true))) {
        return true;
    }
    let _ = tokio::time::timeout(Duration::from_secs(1), channel.close()).await;
    false
}

async fn retire_files(files: &mut Option<FilesWorker>) -> usize {
    let Some(worker) = files.as_mut() else {
        return 0;
    };
    worker.stop.cancel();
    // Borrow through await so an interrupted retirement can still be joined.
    let confirmed = matches!((&mut worker.task).await, Ok(true));
    *files = None;
    usize::from(confirmed)
}

struct FilesWorker {
    commands: mpsc::Sender<crate::files::Request>,
    stop: CancellationToken,
    task: tokio::task::JoinHandle<bool>,
}
impl Drop for FilesWorker {
    fn drop(&mut self) {
        self.stop.cancel();
        // Drop the future immediately: no blocked SFTP transfer survives SSH loss.
        self.task.abort();
    }
}
enum Message {
    PeerClosed,
    Latency(Option<u64>),
    Event(Event),
    Done(u8, u64, Result<()>),
}
type Completion = ();

async fn open_command_channel(session: &Session) -> Result<russh::Channel<russh::client::Msg>> {
    // OpenSSH may still be reaping the previous short-lived command. Only
    // retry CHANNEL_OPEN rejection; exec and user input are never replayed.
    for attempt in 0..6 {
        match session.handle.channel_open_session().await {
            Ok(channel) => return Ok(channel),
            Err(russh::Error::ChannelOpenFailure(_)) if attempt < 5 => {
                tokio::time::sleep(Duration::from_millis((100u64 << attempt).min(1000))).await;
            }
            Err(error) => return Err(error.into()),
        }
    }
    unreachable!()
}
async fn open_terminal(
    session: &Session,
    spec: &TerminalSpec,
) -> Result<russh::Channel<russh::client::Msg>> {
    // OpenSSH reaps the previous PTY child asynchronously after CHANNEL_CLOSE.
    // A replacement may reach MaxSessions before that child has been reaped.
    // Retry only a refused CHANNEL_OPEN: no PTY/exec/input was sent on it.
    for attempt in 0..6 {
        match session
            .terminal(spec.cols, spec.rows, Some(&spec.name))
            .await
        {
            Ok(channel) => return Ok(channel),
            Err(error)
                if attempt < 5
                    && matches!(
                        error.downcast_ref::<russh::Error>(),
                        Some(russh::Error::ChannelOpenFailure(_))
                    ) =>
            {
                tokio::time::sleep(Duration::from_millis((100u64 << attempt).min(1000))).await;
            }
            Err(error) => return Err(error),
        }
    }
    unreachable!()
}
fn spawn(
    tasks: &mut JoinSet<Completion>,
    workers: &mut BTreeMap<u8, Worker>,
    session: &Arc<Session>,
    spec: TerminalSpec,
    epoch: &mut u64,
    output: &mpsc::Sender<Message>,
) {
    *epoch += 1;
    let generation = *epoch;
    let (tx, rx) = mpsc::channel(8);
    let stop = CancellationToken::new();
    workers.insert(
        spec.id,
        Worker {
            epoch: generation,
            ready: false,
            commands: tx,
            stop: stop.clone(),
        },
    );
    let session = session.clone();
    let output = output.clone();
    tasks.spawn(async move {
        let result = terminal(&session, &spec, generation, rx, output.clone(), stop).await;
        let _ = output
            .send(Message::Done(spec.id, generation, result))
            .await;
    });
}
async fn terminal(
    session: &Session,
    spec: &TerminalSpec,
    epoch: u64,
    mut commands: mpsc::Receiver<Input>,
    output: mpsc::Sender<Message>,
    stop: CancellationToken,
) -> Result<()> {
    // Keep the slot occupied during bounded setup even if close was requested.
    // Once a channel exists, cancellation closes it without sending user input.
    output
        .send(Message::Event(Event::TerminalState {
            id: spec.id,
            epoch,
            value: "opening".into(),
        }))
        .await?;
    let setup = tokio::time::timeout(Duration::from_secs(15), open_terminal(session, spec));
    let channel = setup.await??;
    let (mut reader, writer) = channel.split();
    let work = async {
        let mut replies = 0;
        let deadline = tokio::time::sleep(Duration::from_secs(15));
        tokio::pin!(deadline);
        loop {
            tokio::select! {
                _ = &mut deadline, if replies < 2 => bail!("PTY request timed out"),
                msg = reader.wait() => match msg {
                    Some(ChannelMsg::Success) => { replies += 1; if replies == 2 { output.send(Message::Event(Event::TerminalState {id: spec.id, epoch, value: "connected".into()})).await?; } },
                    Some(ChannelMsg::Data { data }) | Some(ChannelMsg::ExtendedData { data, .. }) => {
                        session.traffic.terminal_received.fetch_add(data.len() as u64,std::sync::atomic::Ordering::Relaxed);
                        for chunk in data.chunks(16 * 1024) { output.send(Message::Event(Event::TerminalOutput {id: spec.id, epoch, data: STANDARD.encode(chunk)})).await?; }
                    },
                    Some(ChannelMsg::Failure) => return anyhow::Ok(true),
                    Some(ChannelMsg::Close) => { output.send(Message::PeerClosed).await?; return Ok(false); },
                    Some(ChannelMsg::Eof) | None => return Ok(false),
                    _ => {},
                },
                command = commands.recv(), if replies >= 2 => match command {
                    Some(Input::Data(data)) => { tokio::time::timeout(Duration::from_secs(10), writer.data(data.as_slice())).await??;session.traffic.terminal_sent.fetch_add(data.len() as u64,std::sync::atomic::Ordering::Relaxed); },
                    Some(Input::Resize(cols, rows)) => { tokio::time::timeout(Duration::from_secs(10), writer.window_change(cols, rows, 0, 0)).await??; },
                    None => return Ok(false),
                }
            }
        }
    };
    let result =
        tokio::select! { biased; _ = stop.cancelled() => Ok(false), result = work => result };
    // Close only this SSH channel. No tmux kill or administrative shell command.
    tokio::time::timeout(Duration::from_secs(2), writer.close()).await??;
    if result? {
        output
            .send(Message::Event(Event::TerminalError {
                id: spec.id,
                message: "Mac rejected PTY/tmux request; check tmux availability".into(),
            }))
            .await?;
    }
    Ok(())
}

fn spawn_monitor(
    tasks: &mut JoinSet<()>,
    session: Arc<Session>,
    output: mpsc::Sender<Message>,
    policy: MetricPolicy,
    opened: &mut usize,
) -> Result<(CancellationToken, watch::Sender<MetricPolicy>)> {
    ensure!(*opened < 8, "SSH channel renewal budget reached");
    *opened += 1;
    let stop = CancellationToken::new();
    let worker_stop = stop.clone();
    let (sender, receiver) = watch::channel(policy);
    tasks.spawn(async move {
        let result = metric_stream(&session, &output, &worker_stop, receiver).await;
        let text = if result.is_err() {
            "Нативный монитор недоступен. Проверьте ORIUM Host и свободный SSH-канал."
        } else {
            "Наблюдение остановлено."
        };
        let _ = output
            .send(Message::Event(Event::MetricsEnded { text: text.into() }))
            .await;
    });
    Ok((stop, sender))
}
async fn metric_stream(
    session: &Session,
    output: &mpsc::Sender<Message>,
    stop: &CancellationToken,
    mut policy: watch::Receiver<MetricPolicy>,
) -> Result<()> {
    let mut channel = tokio::select! {
        biased;
        _ = stop.cancelled() => return Ok(()),
        result = tokio::time::timeout(Duration::from_secs(8), open_command_channel(session)) => result??,
    };
    let mut line = Vec::with_capacity(4096);
    let mut peer_closed = false;
    let mut decoder = orium_monitor::wire::Decoder::default();
    let work = async {
        let command = policy.borrow().command();
        tokio::time::timeout(Duration::from_secs(8), channel.exec(true, command)).await??;
        loop {
            let response_timeout = policy.borrow().timeout();
            tokio::select! {
                _ = stop.cancelled() => return Ok(()),
                changed=policy.changed()=>{
                    if changed.is_err(){return Ok(());}
                    let mode=policy.borrow_and_update().name();let mut bytes=serde_json::to_vec(&serde_json::json!({"version":1,"mode":mode,"delta":true}))?;bytes.push(b'\n');
                    tokio::time::timeout(Duration::from_secs(1),channel.data(bytes.as_slice())).await??;
                },
                message = tokio::time::timeout(response_timeout, channel.wait()) => {
                    match message?.ok_or_else(||anyhow::anyhow!("monitor channel closed"))? {
                        ChannelMsg::Data{data} => {session.traffic.monitor_received.fetch_add(data.len() as u64,std::sync::atomic::Ordering::Relaxed);for byte in data.iter() {
                            if *byte == b'\n' {
                                let sample=decoder.decode(&line)?;line.clear();
                                let text=serde_json::to_string(&sample)?;
                                tokio::select! { _=stop.cancelled()=>return Ok(()), result=output.send(Message::Event(Event::Metrics{text}))=>result?, }
                            } else {ensure!(line.len()<32*1024,"metric frame too large");line.push(*byte);}
                        }},
                        ChannelMsg::Close => {peer_closed=true; bail!("monitor ended")},
                        ChannelMsg::Failure|ChannelMsg::ExitStatus{..} => bail!("monitor ended"),
                        _=>{}
                    }
                }
            }
        }
    };
    let result: Result<()> =
        tokio::select! { biased; _ = stop.cancelled() => Ok(()), result = work => result };
    if peer_closed || finish_channel(&mut channel).await {
        output.send(Message::PeerClosed).await?;
    }
    result
}

#[derive(Serialize)]
#[serde(transparent)]
pub struct ClipboardPayload(String);

impl std::fmt::Debug for ClipboardPayload {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("[redacted]")
    }
}

const CLIPBOARD_LIMIT: usize = 16 * 1024;

// Text travels only on stdin/stdout of a dedicated exec channel. Never paste
// into the PTY, interpolate text into a command or retry after a disconnect.
async fn transfer_clipboard(
    session: &Session,
    output: &mpsc::Sender<Message>,
    payload: Option<Vec<u8>>,
) -> Result<(&'static str, Option<ClipboardPayload>)> {
    let mut channel =
        tokio::time::timeout(Duration::from_secs(4), open_command_channel(session)).await??;
    let work = async {
        let command = if payload.is_some() {
            "LC_ALL=en_US.UTF-8 /usr/bin/pbcopy"
        } else {
            "LC_ALL=en_US.UTF-8 /usr/bin/pbpaste -Prefer txt"
        };
        channel.exec(true, command).await?;
        if let Some(bytes) = &payload {
            channel.data(bytes.as_slice()).await?;
        }
        channel.eof().await?;
        let mut bytes = Vec::new();
        let mut success = false;
        while let Some(message) = channel.wait().await {
            match message {
                ChannelMsg::Data { data } => {
                    ensure!(payload.is_none(), "unexpected clipboard output");
                    if bytes.len() + data.len() > CLIPBOARD_LIMIT {
                        return Ok(("too_large", None));
                    }
                    bytes.extend_from_slice(&data);
                }
                ChannelMsg::ExitStatus { exit_status } => success = exit_status == 0,
                ChannelMsg::Failure => bail!("clipboard rejected"),
                ChannelMsg::Close => {
                    output.send(Message::PeerClosed).await?;
                    ensure!(success, "clipboard unavailable");
                    if payload.is_some() {
                        return Ok(("sent", None));
                    }
                    if bytes.is_empty() {
                        return Ok(("empty", None));
                    }
                    ensure!(!bytes.contains(&0), "invalid clipboard");
                    std::str::from_utf8(&bytes)?;
                    return Ok(("received", Some(ClipboardPayload(STANDARD.encode(bytes)))));
                }
                _ => {}
            }
        }
        bail!("clipboard channel ended")
    };
    let result = tokio::time::timeout(Duration::from_secs(4), work).await;
    if !matches!(result, Ok(Ok(("sent" | "received" | "empty", _)))) {
        let _ = tokio::time::timeout(Duration::from_secs(1), channel.close()).await;
    }
    result?
}

async fn bounded_capture(
    session: &Session,
    stop: &CancellationToken,
    output: &mpsc::Sender<Message>,
    command: String,
    limit: usize,
) -> Result<Vec<u8>> {
    let mut channel = tokio::select! {biased;_ = stop.cancelled()=>bail!("screen cancelled"),result=tokio::time::timeout(Duration::from_secs(3),open_command_channel(session))=>result??};
    let work = async {
        channel.exec(true, command).await?;
        let mut bytes = Vec::new();
        let mut stderr = zeroize::Zeroizing::new(Vec::new());
        let mut success = false;
        while let Some(message) = channel.wait().await {
            match message {
                ChannelMsg::Data { data } => {
                    if bytes.len() + data.len() > limit {
                        return Err(crate::tool_failure::Failure("output_limit").into());
                    }
                    session
                        .traffic
                        .tools_received
                        .fetch_add(data.len() as u64, std::sync::atomic::Ordering::Relaxed);
                    bytes.extend_from_slice(&data);
                }
                ChannelMsg::ExtendedData { data, .. } => {
                    let remaining = 4096_usize.saturating_sub(stderr.len());
                    stderr.extend_from_slice(&data[..data.len().min(remaining)]);
                }
                ChannelMsg::ExitStatus { exit_status } => {
                    if exit_status != 0 {
                        return Err(
                            crate::tool_failure::Failure::classify(&stderr, exit_status).into()
                        );
                    }
                    success = true;
                }
                ChannelMsg::Failure => bail!("screen rejected"),
                ChannelMsg::Close => {
                    output.send(Message::PeerClosed).await?;
                    break;
                }
                _ => {}
            }
        }
        ensure!(success, "screen did not complete");
        Ok(bytes)
    };
    let result = tokio::select! {biased;_ = stop.cancelled()=>Err(anyhow::anyhow!("screen cancelled")),result=tokio::time::timeout(Duration::from_secs(8),work)=>match result {Ok(result)=>result,Err(error)=>Err(error.into())}};
    let _ = tokio::time::timeout(Duration::from_secs(1), channel.eof()).await;
    let _ = tokio::time::timeout(Duration::from_secs(1), channel.close()).await;
    result
}

async fn screen_capture(
    session: &Session,
    stop: &CancellationToken,
    output: &mpsc::Sender<Message>,
) -> Result<String> {
    let bytes = bounded_capture(
        session,
        stop,
        output,
        NativeQuery::ScreenPreview(1).command()?,
        48 * 1024,
    )
    .await?;
    crate::screen_preview::validate(std::str::from_utf8(&bytes)?)
}
async fn git_capture(
    session: &Session,
    stop: &CancellationToken,
    output: &mpsc::Sender<Message>,
    query: &crate::git_inspect::Query,
) -> Result<String> {
    let result = async {
        let bytes = bounded_capture(session, stop, output, query.command()?, 48 * 1024).await?;
        query.parse(&bytes)
    }
    .await;
    match result {Ok(text)=>Ok(text),Err(error)=>Ok(serde_json::json!({"version":1,"kind":query.kind,"error_code":if let Some(error)=error.downcast_ref::<crate::tool_failure::Failure>() {error.0}else if error.downcast_ref::<tokio::time::error::Elapsed>().is_some(){"timeout"}else{"query_rejected"}}).to_string())}
}

fn windows_metrics_command() -> &'static str {
    // Fixed read-only operation over pinned SSH. No caller-supplied path or script.
    r#"powershell.exe -NoProfile -NonInteractive -Command "$ErrorActionPreference='Stop'; $dirs=@(Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'ORIUM\versions') -Directory | Select-Object -First 65); if ($dirs.Count -gt 64) { exit 1 }; $p=$dirs | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | ForEach-Object { Get-Item -LiteralPath (Join-Path $_.FullName 'orium-host.exe') -ErrorAction SilentlyContinue } | Where-Object { -not $_.PSIsContainer -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1; if (-not $p) { exit 1 }; & $p.FullName monitor-snapshot; exit $LASTEXITCODE""#
}

async fn snapshot(
    session: &Session,
    output: &mpsc::Sender<Message>,
    ports: bool,
    docker: bool,
    processes: bool,
    history: Option<MetricRange>,
    native: Option<NativeQuery>,
) -> Result<String> {
    let command = if let Some(query) = &native {
        query.command()?
    } else {
        (if let Some(range) = history {range.command()} else if processes {
                r#"LC_ALL=C /bin/ps -U "$(/usr/bin/id -u)" -o pid,pcpu,rss,comm -r | /usr/bin/awk 'NR <= 41 {print} END {if (NR == 0) exit 1}' "#
            } else if docker {
                "/Applications/Docker.app/Contents/Resources/bin/docker --context desktop-linux container ls -a --format 'table {{.Names}}\t{{.State}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}'"
            } else if ports {
                "LC_ALL=C /usr/sbin/lsof -nP -iTCP -sTCP:LISTEN"
            } else {
                "LC_ALL=C /usr/bin/uptime && LC_ALL=C /usr/bin/top -l 2 -s 1 -n 0"
}).to_owned()
    };
    let mut channel = open_command_channel(session).await?;
    channel.exec(true, command).await?;
    let mut bytes = Vec::new();
    let mut success = false;
    while let Some(message) = channel.wait().await {
        match message {
            ChannelMsg::Data { data } => {
                session
                    .traffic
                    .tools_received
                    .fetch_add(data.len() as u64, std::sync::atomic::Ordering::Relaxed);
                ensure!(
                    bytes.len() + data.len()
                        <= if history.is_some() || native.is_some() {
                            32 * 1024
                        } else {
                            8 * 1024
                        },
                    "monitor output limit"
                );
                bytes.extend_from_slice(&data);
            }
            ChannelMsg::Failure => bail!("monitor rejected"),
            ChannelMsg::ExitStatus { exit_status } => {
                ensure!(exit_status == 0, "monitor failed");
                success = true;
            }
            ChannelMsg::Close => {
                // Only an explicit peer close proves cleanup. Never refund
                // on local timeout, EOF, cancellation, or a dropped reader.
                output.send(Message::PeerClosed).await?;
                break;
            }
            _ => {}
        }
    }
    ensure!(success, "monitor did not complete");
    if matches!(native, Some(NativeQuery::Processes(None))) {
        let inventory: orium_monitor::ProcessInventory = serde_json::from_slice(&bytes)?;
        inventory.validate()?;
    }
    if matches!(native, Some(NativeQuery::Processes(Some(_)))) {
        let page: orium_monitor::ProcessPage = serde_json::from_slice(&bytes)?;
        page.validate()?;
    }
    if matches!(native, Some(NativeQuery::MemoryProcesses)) {
        let inventory: orium_monitor::MemoryProcessInventory = serde_json::from_slice(&bytes)?;
        inventory.validate()?;
    }
    if matches!(native, Some(NativeQuery::HostInformation)) {
        let info: zvyaz_protocol::device::HostInformation = serde_json::from_slice(&bytes)?;
        info.negotiate(
            1,
            1,
            &[
                "monitor.native.v1",
                "monitor.processes.page.v1",
                "monitor.history.v2",
                "monitor.alerts.read.v1",
            ],
        )?;
    }
    if matches!(native, Some(NativeQuery::WindowsMetrics)) {
        let snapshot: orium_monitor::windows::Snapshot = serde_json::from_slice(&bytes)?;
        snapshot.validate()?;
    }
    if matches!(native, Some(NativeQuery::Platform)) {
        return Ok(match std::str::from_utf8(&bytes)?.trim() {
            "Darwin" => "macos",
            "Linux" => "linux",
            "windows" => "windows",
            _ => "unknown",
        }
        .into());
    }
    Ok(String::from_utf8(bytes)?)
}

#[cfg(test)]
mod tests {
    #[test]
    fn windows_monitor_is_fixed_read_only_and_rejects_parameters() {
        assert!(serde_json::from_str::<super::Command>(r#"{"type":"windows_metrics"}"#).is_ok());
        assert!(
            serde_json::from_str::<super::Command>(
                r#"{"type":"windows_metrics","command":"arbitrary"}"#
            )
            .is_err()
        );
        let cmd = super::NativeQuery::WindowsMetrics.command().unwrap();
        assert!(cmd.contains("monitor-snapshot"));
        assert!(!cmd.contains("Invoke-Expression"));
        assert!(!cmd.contains("Start-Service"));
        assert!(matches!(
            super::NativeQuery::WindowsMetrics.event("{}".into()),
            super::Event::WindowsMetrics { .. }
        ));
    }
    #[test]
    fn memory_review_command_is_fixed_and_read_only() {
        assert!(serde_json::from_str::<super::Command>(r#"{"type":"memory_processes"}"#).is_ok());
        assert!(
            serde_json::from_str::<super::Command>(
                r#"{"type":"memory_processes","command":"kill"}"#
            )
            .is_err()
        );
        let command = super::NativeQuery::MemoryProcesses.command().unwrap();
        assert!(command.ends_with("processes-memory"));
        assert!(!command.contains("terminate"));
    }
    #[test]
    fn linux_tool_requests_reject_arbitrary_commands_and_paths() {
        assert!(
            serde_json::from_str::<super::Command>(
                r#"{"type":"linux_inspect","kind":"processes"}"#
            )
            .is_ok()
        );
        for text in [
            r#"{"type":"linux_inspect","kind":"../../command"}"#,
            r#"{"type":"linux_inspect","kind":"ports","command":"arbitrary"}"#,
        ] {
            assert!(serde_json::from_str::<super::Command>(text).is_err());
        }
        assert!(
            super::LinuxTool::Docker
                .command()
                .contains("unix:///var/run/docker.sock")
        );
    }
    use super::*;
    #[test]
    fn bounded_unique_slots_and_names() {
        let mut registry = BTreeMap::new();
        for id in 0..4 {
            insert(
                &mut registry,
                TerminalSpec {
                    id,
                    name: format!("tab_{id}"),
                    cols: 80,
                    rows: 24,
                },
            )
            .unwrap();
        }
        for (id, name) in [(4, "fifth"), (0, "duplicate"), (2, "tab_1"), (1, "x; id")] {
            assert!(
                insert(
                    &mut registry,
                    TerminalSpec {
                        id,
                        name: name.into(),
                        cols: 80,
                        rows: 24
                    }
                )
                .is_err()
            );
        }
        offline(&mut registry, Command::TerminalClose { id: 1 }).unwrap();
        assert!(!registry.contains_key(&1));
        offline(
            &mut registry,
            Command::TerminalInput {
                id: 0,
                epoch: 1,
                data: "never stored".into(),
            },
        )
        .unwrap();
        assert_eq!(registry.len(), 3);
    }

    #[tokio::test]
    async fn cancellation_interrupts_full_workspace_event_queue() {
        let identity = crate::generate_identity().unwrap();
        let config = ClientConfig {
            direct_address: None,
            relay_fallback: false,
            relay: zvyaz_protocol::RelayCredentials {
                relay_url: "ws://127.0.0.1:9".into(),
                route: "a".repeat(32),
                token: "b".repeat(64),
            },
            username: "tester".into(),
            host_fingerprint: format!("SHA256:{}", "A".repeat(43)),
            private_key: identity.private_key.clone(),
            allowed_ports: vec![],
            tmux_session: Some("zvyaz".into()),
        };
        let (_commands, rx) = mpsc::channel(32);
        let (events, _not_polling) = mpsc::channel(1);
        events
            .send(Event::State {
                value: "occupied".into(),
            })
            .await
            .unwrap();
        let (_path, network) = watch::channel(true);
        let stop = CancellationToken::new();
        let task = tokio::spawn(run(
            Request {
                version: 1,
                config,
                terminals: vec![],
            },
            rx,
            events,
            stop.clone(),
            network,
        ));
        tokio::task::yield_now().await;
        stop.cancel();
        tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap();
    }
}
