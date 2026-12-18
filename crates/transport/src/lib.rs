use anyhow::{Result, bail, ensure};
use futures_util::{SinkExt, StreamExt};
use std::{
    fmt,
    net::{IpAddr, SocketAddr, ToSocketAddrs},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, DuplexStream},
    net::TcpStream,
    sync::{Semaphore, watch},
    task::JoinHandle,
    time::Instant,
};
use tokio_tungstenite::{
    client_async_with_config,
    tungstenite::{
        Error as WsError, Message, client::IntoClientRequest, protocol::WebSocketConfig,
    },
};
use tokio_util::sync::CancellationToken;
use zvyaz_protocol::{FRAME_LIMIT, READY, RelayCredentials, Role};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stage {
    Dns,
    Tcp,
    Tls,
    WebSocket,
    Peer,
    Stream,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FailureKind {
    Timeout,
    Network,
    Certificate,
    TlsAlert(rustls::AlertDescription),
    Protocol,
    Unauthorized,
    Busy,
    RateLimited,
    Closed,
}
/// Safe diagnostics: contains no request, URL, credentials, response body or SSH bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Failure {
    pub stage: Stage,
    pub kind: FailureKind,
}
impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "transport {:?}: {:?}", self.stage, self.kind)
    }
}
impl std::error::Error for Failure {}
impl Failure {
    pub fn retryable(self) -> bool {
        matches!(
            self.kind,
            FailureKind::Timeout
                | FailureKind::Network
                | FailureKind::Busy
                | FailureKind::RateLimited
                | FailureKind::Closed
        )
    }
}
pub fn retryable(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<Failure>()
        .is_none_or(|failure| failure.retryable())
}
fn failure(stage: Stage, kind: FailureKind) -> Failure {
    Failure { stage, kind }
}
fn ws_failure(stage: Stage, error: WsError) -> Failure {
    let kind = match error {
        WsError::Io(_) => FailureKind::Network,
        WsError::ConnectionClosed | WsError::AlreadyClosed => FailureKind::Closed,
        WsError::Protocol(
            tokio_tungstenite::tungstenite::error::ProtocolError::ResetWithoutClosingHandshake,
        ) => FailureKind::Closed,
        WsError::Http(response) => match response.status().as_u16() {
            401 | 403 => FailureKind::Unauthorized,
            409 => FailureKind::Busy,
            429 => FailureKind::RateLimited,
            500..=599 => FailureKind::Network,
            _ => FailureKind::Protocol,
        },
        _ => FailureKind::Protocol,
    };
    failure(stage, kind)
}

#[derive(Clone, Copy)]
struct Heartbeat {
    interval: Duration,
    timeout: Duration,
}
impl Default for Heartbeat {
    fn default() -> Self {
        Self {
            interval: Duration::from_secs(10),
            timeout: Duration::from_secs(30),
        }
    }
}

#[derive(Default)]
pub struct Metrics {
    direct: AtomicBool,
    received: AtomicU64,
    sent: AtomicU64,
    rtt_us: AtomicU64,
    rtt_valid: AtomicBool,
    tx_queued: AtomicU64,
    tx_drained: AtomicU64,
    rx_queued: AtomicU64,
    rx_drained: AtomicU64,
}
#[derive(Clone, Copy, Debug)]
pub struct MetricSnapshot {
    pub direct: bool,
    pub received_bytes: u64,
    pub sent_bytes: u64,
    pub relay_rtt_us: Option<u64>,
    pub queued_send_bytes: u64,
    pub queued_receive_bytes: u64,
}
impl Metrics {
    pub fn snapshot(&self) -> MetricSnapshot {
        MetricSnapshot {
            direct: self.direct.load(Ordering::Relaxed),
            received_bytes: if self.direct.load(Ordering::Relaxed) {
                self.rx_queued.load(Ordering::Relaxed)
            } else {
                self.received.load(Ordering::Relaxed)
            },
            sent_bytes: if self.direct.load(Ordering::Relaxed) {
                self.tx_drained.load(Ordering::Relaxed)
            } else {
                self.sent.load(Ordering::Relaxed)
            },
            queued_send_bytes: self
                .tx_queued
                .load(Ordering::Relaxed)
                .saturating_sub(self.tx_drained.load(Ordering::Relaxed))
                .min(65536),
            queued_receive_bytes: self
                .rx_queued
                .load(Ordering::Relaxed)
                .saturating_sub(self.rx_drained.load(Ordering::Relaxed))
                .min(65536),
            relay_rtt_us: self
                .rtt_valid
                .load(Ordering::Acquire)
                .then(|| self.rtt_us.load(Ordering::Relaxed)),
        }
    }
}
/// Counts bytes actually accepted/drained by each bounded duplex direction.
pub struct MeasuredStream {
    inner: DuplexStream,
    metrics: Arc<Metrics>,
    bridge: bool,
}
impl AsyncRead for MeasuredStream {
    fn poll_read(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        buffer: &mut tokio::io::ReadBuf<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        let before = buffer.filled().len();
        let result = std::pin::Pin::new(&mut self.inner).poll_read(cx, buffer);
        if matches!(result, std::task::Poll::Ready(Ok(()))) {
            let n = (buffer.filled().len() - before) as u64;
            if self.bridge {
                self.metrics.tx_drained.fetch_add(n, Ordering::Relaxed);
            } else {
                self.metrics.rx_drained.fetch_add(n, Ordering::Relaxed);
            }
        }
        result
    }
}
impl AsyncWrite for MeasuredStream {
    fn poll_write(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        bytes: &[u8],
    ) -> std::task::Poll<std::io::Result<usize>> {
        let result = std::pin::Pin::new(&mut self.inner).poll_write(cx, bytes);
        if let std::task::Poll::Ready(Ok(n)) = result {
            if self.bridge {
                self.metrics
                    .rx_queued
                    .fetch_add(n as u64, Ordering::Relaxed);
            } else {
                self.metrics
                    .tx_queued
                    .fetch_add(n as u64, Ordering::Relaxed);
            }
        }
        result
    }
    fn poll_flush(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.inner).poll_flush(cx)
    }
    fn poll_shutdown(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<std::io::Result<()>> {
        std::pin::Pin::new(&mut self.inner).poll_shutdown(cx)
    }
}
/// Bounded byte stream adapter. Dropping the owner cancels heartbeat and socket I/O.
pub struct Connection {
    pub stream: MeasuredStream,
    metrics: Arc<Metrics>,
    task: JoinHandle<()>,
    cancel: CancellationToken,
    failure: watch::Receiver<Option<Failure>>,
}
impl Drop for Connection {
    fn drop(&mut self) {
        self.cancel.cancel();
        self.task.abort();
    }
}

/// Explicit LAN transport. SSH performs encryption/authentication above this
/// stream; no interface binding, route changes, DNS or TLS downgrade is used.
pub async fn connect_direct(address: std::net::SocketAddr) -> Result<Connection> {
    anyhow::ensure!(
        zvyaz_protocol::lan::permitted(address),
        "direct endpoint must be numeric private/loopback"
    );
    let mut socket = tokio::time::timeout(
        std::time::Duration::from_secs(5),
        TcpStream::connect(address),
    )
    .await??;
    socket.set_nodelay(true)?;
    let (client, bridge) = tokio::io::duplex(64 * 1024);
    let metrics = Arc::new(Metrics::default());
    metrics.direct.store(true, Ordering::Relaxed);
    let stream = MeasuredStream {
        inner: client,
        metrics: metrics.clone(),
        bridge: false,
    };
    let mut bridge = MeasuredStream {
        inner: bridge,
        metrics: metrics.clone(),
        bridge: true,
    };
    let cancel = CancellationToken::new();
    let stop = cancel.clone();
    let (failure_tx, failure_rx) = watch::channel(None);
    let task = tokio::spawn(async move {
        let result = tokio::select! {biased;_=stop.cancelled()=>return,result=tokio::io::copy_bidirectional(&mut bridge,&mut socket)=>result};
        let _ = result;
        failure_tx.send_replace(Some(failure(Stage::Stream, FailureKind::Closed)));
    });
    Ok(Connection {
        stream,
        metrics,
        task,
        cancel,
        failure: failure_rx,
    })
}

pub async fn connect(c: &RelayCredentials, role: Role) -> Result<Connection> {
    connect_with_peer_wait(c, role, Duration::from_secs(60)).await
}
/// Enrollment may wait for a human scan up to its five-minute TTL. DNS/TCP/TLS
/// budgets, trust roots, frame/queue bounds and heartbeat policy are unchanged.
pub async fn connect_with_peer_wait(
    c: &RelayCredentials,
    role: Role,
    peer_wait: Duration,
) -> Result<Connection> {
    anyhow::ensure!(
        !peer_wait.is_zero() && peer_wait <= Duration::from_secs(300),
        "peer wait must be bounded by five minutes"
    );
    // Same provider and WebPKI roots as before; no TLS downgrade or trust bypass.
    let tls = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::aws_lc_rs::default_provider(),
    ))
    .with_safe_default_protocol_versions()?
    .with_root_certificates(rustls::RootCertStore::from_iter(
        webpki_roots::TLS_SERVER_ROOTS.iter().cloned(),
    ))
    .with_no_client_auth();
    connect_inner_with_peer_wait(c, role, Arc::new(tls), peer_wait).await
}

struct Resolver {
    slots: Arc<Semaphore>,
    budget: Duration,
}
impl Resolver {
    fn new(budget: Duration) -> Self {
        Self {
            slots: Arc::new(Semaphore::new(2)),
            budget,
        }
    }
    async fn lookup<F>(&self, query: F) -> Result<Vec<SocketAddr>>
    where
        F: FnOnce() -> std::io::Result<Vec<SocketAddr>> + Send + 'static,
    {
        // Never queue an unbounded number of OS resolver jobs after handoffs.
        let permit = self
            .slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| failure(Stage::Dns, FailureKind::Busy))?;
        let job = tokio::task::spawn_blocking(move || {
            let _permit = permit;
            query()
        });
        tokio::time::timeout(self.budget, job)
            .await
            .map_err(|_| failure(Stage::Dns, FailureKind::Timeout))?
            .map_err(|_| failure(Stage::Dns, FailureKind::Network))?
            .map_err(|_| failure(Stage::Dns, FailureKind::Network).into())
    }
}

trait Socket: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Socket for T {}

#[cfg(test)]
async fn connect_inner(
    c: &RelayCredentials,
    role: Role,
    tls: Arc<rustls::ClientConfig>,
) -> Result<Connection> {
    connect_inner_with_peer_wait(c, role, tls, Duration::from_secs(60)).await
}
async fn connect_inner_with_peer_wait(
    c: &RelayCredentials,
    role: Role,
    tls: Arc<rustls::ClientConfig>,
    peer_wait: Duration,
) -> Result<Connection> {
    let mut request = c.endpoint(role)?.into_client_request()?;
    request
        .headers_mut()
        .insert("authorization", format!("Bearer {}", c.token).parse()?);
    let host = request
        .uri()
        .host()
        .ok_or_else(|| failure(Stage::Dns, FailureKind::Protocol))?
        .trim_matches(['[', ']'])
        .to_owned();
    let secure = request.uri().scheme_str() == Some("wss");
    let port = request
        .uri()
        .port_u16()
        .unwrap_or(if secure { 443 } else { 80 });
    // OS/VPN resolver only, fresh for each attempt. A route handoff may need
    // longer than three seconds; timed-out blocking jobs still retain a slot.
    static DNS: OnceLock<Resolver> = OnceLock::new();
    let addresses = if let Ok(ip) = host.parse::<IpAddr>() {
        // A numeric address has no DNS work. TCP still uses the normal OS route.
        vec![SocketAddr::new(ip, port)]
    } else {
        let dns_host = host.clone();
        DNS.get_or_init(|| Resolver::new(Duration::from_secs(12)))
            .lookup(move || {
                (dns_host.as_str(), port)
                    .to_socket_addrs()
                    .map(|addresses| addresses.take(16).collect())
            })
            .await?
    };
    ensure!(
        !addresses.is_empty(),
        failure(Stage::Dns, FailureKind::Network)
    );
    let tcp = tokio::time::timeout(
        Duration::from_secs(4),
        TcpStream::connect(addresses.as_slice()),
    )
    .await
    .map_err(|_| failure(Stage::Tcp, FailureKind::Timeout))?
    .map_err(|_| failure(Stage::Tcp, FailureKind::Network))?;
    tcp.set_nodelay(true)?;
    let stream: Box<dyn Socket> = if secure {
        let name = rustls::pki_types::ServerName::try_from(host)
            .map_err(|_| failure(Stage::Tls, FailureKind::Protocol))?;
        let connector = tokio_rustls::TlsConnector::from(tls);
        let encrypted = tokio::time::timeout(Duration::from_secs(6), connector.connect(name, tcp))
            .await
            .map_err(|_| failure(Stage::Tls, FailureKind::Timeout))?
            .map_err(|error| {
                let kind = match error
                    .get_ref()
                    .and_then(|e| e.downcast_ref::<rustls::Error>())
                {
                    Some(rustls::Error::InvalidCertificate(_)) => FailureKind::Certificate,
                    Some(rustls::Error::AlertReceived(alert)) => FailureKind::TlsAlert(*alert),
                    Some(_) => FailureKind::Protocol,
                    None => FailureKind::Network,
                };
                failure(Stage::Tls, kind)
            })?;
        Box::new(encrypted)
    } else {
        Box::new(tcp)
    };
    let config = WebSocketConfig::default()
        .max_message_size(Some(FRAME_LIMIT))
        .max_frame_size(Some(FRAME_LIMIT))
        .write_buffer_size(0)
        .max_write_buffer_size(128 * 1024);
    let (mut ws, _) = tokio::time::timeout(
        Duration::from_secs(4),
        client_async_with_config(request, stream, Some(config)),
    )
    .await
    .map_err(|_| failure(Stage::WebSocket, FailureKind::Timeout))?
    .map_err(|error| ws_failure(Stage::WebSocket, error))?;
    tokio::time::timeout(peer_wait, async {
        while let Some(message) = ws.next().await {
            match message.map_err(|error| ws_failure(Stage::Peer, error))? {
                Message::Text(s) if s == READY => return Ok(()),
                Message::Ping(p) => ws
                    .send(Message::Pong(p))
                    .await
                    .map_err(|error| ws_failure(Stage::Peer, error))?,
                Message::Pong(_) => {}
                Message::Close(_) => bail!(failure(Stage::Peer, FailureKind::Closed)),
                _ => bail!(failure(Stage::Peer, FailureKind::Protocol)),
            }
        }
        bail!(failure(Stage::Peer, FailureKind::Closed))
    })
    .await
    .map_err(|_| failure(Stage::Peer, FailureKind::Timeout))??;
    Ok(bridge(ws, Heartbeat::default()))
}

fn bridge<S>(ws: tokio_tungstenite::WebSocketStream<S>, heartbeat: Heartbeat) -> Connection
where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let (stream, bridge) = tokio::io::duplex(64 * 1024);
    let cancel = CancellationToken::new();
    let stop = cancel.clone();
    let (failure_tx, failure_rx) = watch::channel(None);
    let metrics = Arc::new(Metrics::default());
    let stream = MeasuredStream {
        inner: stream,
        metrics: metrics.clone(),
        bridge: false,
    };
    let bridge = MeasuredStream {
        inner: bridge,
        metrics: metrics.clone(),
        bridge: true,
    };
    let observation = metrics.clone();
    let task = tokio::spawn(async move {
        let (mut sink, mut source) = ws.split();
        let (mut read, mut write) = tokio::io::split(bridge);
        let (pong_tx, mut pong_rx) = watch::channel(Instant::now());
        let pending = Mutex::new(None::<(Vec<u8>, Instant)>);
        let upload = async {
            let mut buffer = vec![0; FRAME_LIMIT];
            let mut ticks = tokio::time::interval(heartbeat.interval);
            ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            let mut ping_sequence = 0u64;
            loop {
                tokio::select! {
                    result = read.read(&mut buffer) => {
                        let n = result?;
                        if n == 0 { break; }
                        sink.send(Message::Binary(buffer[..n].to_vec().into())).await?;
                        observation.sent.fetch_add(n as u64,Ordering::Relaxed);
                    }
                    _ = ticks.tick() => {
                        let payload = {
                            let mut pending = pending.lock().unwrap();
                            // Keep one outstanding probe until its matching pong.
                            // Replacing it every interval rejects healthy delayed
                            // replies and falsely trips the independent watchdog.
                            if pending.is_some() {
                                None
                            } else {
                                ping_sequence = ping_sequence.wrapping_add(1);
                                let payload = ping_sequence.to_be_bytes().to_vec();
                                *pending = Some((payload.clone(), Instant::now()));
                                Some(payload)
                            }
                        };
                        if let Some(payload) = payload {
                            sink.send(Message::Ping(payload.into())).await?;
                        }
                    }
                }
            }
            anyhow::Ok(())
        };
        let download = async {
            while let Some(msg) = source.next().await {
                match msg? {
                    Message::Binary(b) => {
                        ensure!(b.len() <= FRAME_LIMIT, "frame too large");
                        observation
                            .received
                            .fetch_add(b.len() as u64, Ordering::Relaxed);
                        write.write_all(&b).await?;
                    }
                    Message::Pong(p) => {
                        let measured = {
                            let mut pending = pending.lock().unwrap();
                            if pending
                                .as_ref()
                                .is_some_and(|(expected, _)| expected.as_slice() == p.as_ref())
                            {
                                pending.take().map(|(_, started)| started.elapsed())
                            } else {
                                None
                            }
                        };
                        if let Some(duration) = measured {
                            observation.rtt_us.store(
                                duration.as_micros().min(u128::from(u64::MAX)) as u64,
                                Ordering::Relaxed,
                            );
                            observation.rtt_valid.store(true, Ordering::Release);
                            pong_tx.send_replace(Instant::now());
                        }
                    }
                    Message::Ping(_) => {}
                    Message::Close(_) => break,
                    _ => bail!(failure(Stage::Stream, FailureKind::Protocol)),
                }
            }
            anyhow::Ok(())
        };
        // Independent of blocked sink writes AND a stalled SSH consumer.
        let watchdog = async {
            loop {
                let deadline = *pong_rx.borrow_and_update() + heartbeat.timeout;
                tokio::select! {
                    biased;
                    result = pong_rx.changed() => { if result.is_err() { return failure(Stage::Stream, FailureKind::Closed); } }
                    _ = tokio::time::sleep_until(deadline) => {
                        // After OS suspension the timer can fire before the
                        // overdue upload tick and socket reader have run. Only
                        // allow a catch-up probe if none was outstanding at
                        // the deadline. A genuinely unanswered ping still fails
                        // at its original deadline. Never reset on wake alone.
                        let overdue = pending.lock().unwrap().as_ref()
                            .is_some_and(|(_,sent)| *sent < deadline);
                        if !overdue {
                            let budget = heartbeat.interval.min(Duration::from_secs(2));
                            if let Ok(Ok(())) = tokio::time::timeout(budget,pong_rx.changed()).await {
                                continue;
                            }
                        }
                        return failure(Stage::Stream, FailureKind::Timeout);
                    }
                }
            }
        };
        let ended = tokio::select! {
            _ = stop.cancelled() => None,
            result = upload => Some(stream_failure(result)),
            result = download => Some(stream_failure(result)),
            expired = watchdog => Some(expired),
        };
        failure_tx.send_replace(ended);
    });
    Connection {
        stream,
        task,
        cancel,
        failure: failure_rx,
        metrics,
    }
}

fn stream_failure(result: Result<()>) -> Failure {
    match result {
        Ok(()) => failure(Stage::Stream, FailureKind::Closed),
        Err(error) => {
            if let Some(value) = error.downcast_ref::<Failure>() {
                return *value;
            }
            match error.downcast::<WsError>() {
                Ok(error) => ws_failure(Stage::Stream, error),
                Err(_) => failure(Stage::Stream, FailureKind::Network),
            }
        }
    }
}

impl Connection {
    pub fn metrics(&self) -> MetricSnapshot {
        self.metrics.snapshot()
    }
    pub fn metrics_handle(&self) -> Arc<Metrics> {
        self.metrics.clone()
    }
    /// Keep this connection owner alive until the SSH session has ended.
    pub fn failure(&self) -> Option<Failure> {
        *self.failure.borrow()
    }

    pub fn take_stream(&mut self) -> MeasuredStream {
        std::mem::replace(
            &mut self.stream,
            MeasuredStream {
                inner: tokio::io::duplex(1).0,
                metrics: Arc::new(Metrics::default()),
                bridge: false,
            },
        )
    }
}

/// Full jitter; bounded even after days offline. No authorization depends on IP.
pub fn backoff(attempt: u32) -> Duration {
    use rand::Rng;
    Duration::from_millis(
        rand::thread_rng().gen_range(250..=500u64.saturating_mul(1 << attempt.min(6)).min(30_000)),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn duplex_buffer_usage_counts_actual_bytes_and_drain() -> Result<()> {
        let (a, b) = tokio::io::duplex(65536);
        let metrics = Arc::new(Metrics::default());
        let mut user = MeasuredStream {
            inner: a,
            metrics: metrics.clone(),
            bridge: false,
        };
        let mut bridge = MeasuredStream {
            inner: b,
            metrics: metrics.clone(),
            bridge: true,
        };
        user.write_all(b"abcd").await?;
        assert_eq!(metrics.snapshot().queued_send_bytes, 4);
        let mut bytes = [0; 4];
        bridge.read_exact(&mut bytes).await?;
        assert_eq!(metrics.snapshot().queued_send_bytes, 0);
        bridge.write_all(b"data").await?;
        assert_eq!(metrics.snapshot().queued_receive_bytes, 4);
        user.read_exact(&mut bytes).await?;
        assert_eq!(metrics.snapshot().queued_receive_bytes, 0);
        assert!(metrics.snapshot().relay_rtt_us.is_none());
        Ok(())
    }
    /// The test root is injected only into this private test path. The public
    /// production connect function always uses the built-in WebPKI root set.
    async fn tls_fixture(
        name: &str,
    ) -> Result<(
        RelayCredentials,
        rustls::pki_types::CertificateDer<'static>,
        JoinHandle<()>,
    )> {
        let rcgen::CertifiedKey { cert, signing_key } =
            rcgen::generate_simple_self_signed(vec![name.to_owned()])?;
        let der = cert.der().clone();
        let server = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(
            vec![der.clone()],
            rustls::pki_types::PrivatePkcs8KeyDer::from(signing_key.serialize_der()).into(),
        )?;
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let relay_url = format!("wss://{}", listener.local_addr()?);
        let task = tokio::spawn(async move {
            let Ok((tcp, _)) = listener.accept().await else {
                return;
            };
            let Ok(tls) = tokio_rustls::TlsAcceptor::from(Arc::new(server))
                .accept(tcp)
                .await
            else {
                return;
            };
            let Ok(mut ws) = tokio_tungstenite::accept_async(tls).await else {
                return;
            };
            if ws.send(Message::Text(READY.into())).await.is_err() {
                return;
            }
            while let Some(Ok(message)) = ws.next().await {
                if let Message::Binary(bytes) = message
                    && ws.send(Message::Binary(bytes)).await.is_err()
                {
                    break;
                }
            }
        });
        Ok((
            RelayCredentials {
                relay_url,
                route: "a".repeat(32),
                token: "b".repeat(64),
            },
            der,
            task,
        ))
    }
    fn test_trust(
        cert: rustls::pki_types::CertificateDer<'static>,
    ) -> Result<Arc<rustls::ClientConfig>> {
        let mut roots = rustls::RootCertStore::empty();
        roots.add(cert)?;
        let client = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_safe_default_protocol_versions()?
        .with_root_certificates(roots)
        .with_no_client_auth();
        Ok(Arc::new(client))
    }
    #[tokio::test]
    #[ignore = "real-time heartbeat and load check"]
    async fn lan_and_wss_idle_then_load() -> Result<()> {
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let addr = listener.local_addr()?;
        let lan = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let (mut rx, mut tx) = socket.split();
            let _ = tokio::io::copy(&mut rx, &mut tx).await;
        });
        let (credentials, cert, tls) = tls_fixture("127.0.0.1").await?;
        let direct = connect_direct(addr).await?;
        let relay = connect_inner(&credentials, Role::Phone, test_trust(cert)?).await?;
        async fn check(mut connection: Connection) -> Result<()> {
            tokio::time::sleep(Duration::from_secs(32)).await;
            let mut received = [0; 16384];
            for index in 0..512 {
                let payload = [index as u8; 16384];
                connection.stream.write_all(&payload).await?;
                connection.stream.read_exact(&mut received).await?;
                assert_eq!(received, payload);
                tokio::time::sleep(Duration::from_millis(22)).await;
            }
            assert!(connection.failure().is_none());
            Ok(())
        }
        tokio::time::timeout(Duration::from_secs(75), async {
            tokio::try_join!(check(direct), check(relay))
        })
        .await??;
        lan.abort();
        tls.abort();
        Ok(())
    }

    #[tokio::test]
    async fn wss_validates_certificate_and_transfers_bytes() -> Result<()> {
        let (credentials, cert, task) = tls_fixture("127.0.0.1").await?;
        let mut connection = connect_inner(&credentials, Role::Phone, test_trust(cert)?).await?;
        connection.stream.write_all(b"encrypted TLS bytes").await?;
        let mut received = [0; 19];
        tokio::time::timeout(
            Duration::from_secs(2),
            connection.stream.read_exact(&mut received),
        )
        .await??;
        assert_eq!(&received, b"encrypted TLS bytes");
        task.abort();
        Ok(())
    }
    #[tokio::test]
    async fn wss_rejects_unknown_certificate_with_production_roots() -> Result<()> {
        let (credentials, _, task) = tls_fixture("127.0.0.1").await?;
        let error = connect(&credentials, Role::Phone)
            .await
            .err()
            .expect("untrusted CA accepted");
        assert_eq!(
            error.downcast_ref::<Failure>(),
            Some(&failure(Stage::Tls, FailureKind::Certificate))
        );
        assert!(!retryable(&error));
        task.abort();
        Ok(())
    }
    #[tokio::test]
    async fn wss_rejects_wrong_hostname_even_with_trusted_root() -> Result<()> {
        let (credentials, cert, task) = tls_fixture("wrong.example").await?;
        let error = connect_inner(&credentials, Role::Phone, test_trust(cert)?)
            .await
            .err()
            .expect("wrong hostname accepted");
        assert_eq!(
            error.downcast_ref::<Failure>(),
            Some(&failure(Stage::Tls, FailureKind::Certificate))
        );
        assert!(!retryable(&error));
        task.abort();
        Ok(())
    }

    async fn raw_pair() -> (
        tokio_tungstenite::WebSocketStream<DuplexStream>,
        tokio_tungstenite::WebSocketStream<DuplexStream>,
    ) {
        use tokio_tungstenite::{WebSocketStream, tungstenite::protocol::Role as WsRole};
        let (client, server) = tokio::io::duplex(128);
        let client = WebSocketStream::from_raw_socket(client, WsRole::Client, None).await;
        let server = WebSocketStream::from_raw_socket(server, WsRole::Server, None).await;
        (client, server)
    }

    #[tokio::test]
    async fn silent_route_loss_closes_stream_and_unblocks_pending_write() -> Result<()> {
        let (client, _server_not_reading_or_sending_pongs) = raw_pair().await;
        let mut connection = bridge(
            client,
            Heartbeat {
                interval: Duration::from_millis(20),
                timeout: Duration::from_millis(200),
            },
        );
        let stream = connection.take_stream();
        let (mut read, mut write) = tokio::io::split(stream);
        let upload = tokio::spawn(async move { write.write_all(&vec![7; 256 * 1024]).await });
        let n = tokio::time::timeout(Duration::from_secs(2), read.read(&mut [0; 1])).await??;
        assert_eq!(n, 0, "dead route stayed open");
        assert!(
            tokio::time::timeout(Duration::from_secs(1), upload)
                .await??
                .is_err()
        );
        assert_eq!(
            connection.failure(),
            Some(failure(Stage::Stream, FailureKind::Timeout))
        );
        Ok(())
    }

    #[tokio::test]
    async fn delayed_pongs_beyond_ping_interval_keep_live_route_open() -> Result<()> {
        let (client, mut server) = raw_pair().await;
        let peer = tokio::spawn(async move {
            while let Some(Ok(message)) = server.next().await {
                let reply = match message {
                    Message::Ping(p) => {
                        // A healthy route may take longer than one ping interval.
                        tokio::time::sleep(Duration::from_millis(70)).await;
                        Message::Pong(p)
                    }
                    Message::Binary(b) => Message::Binary(b),
                    _ => continue,
                };
                if server.send(reply).await.is_err() {
                    break;
                }
            }
        });
        let mut connection = bridge(
            client,
            Heartbeat {
                interval: Duration::from_millis(20),
                timeout: Duration::from_millis(300),
            },
        );
        tokio::time::sleep(Duration::from_millis(700)).await;
        assert_eq!(
            connection.failure(),
            None,
            "healthy delayed pongs were lost"
        );
        assert!(connection.metrics().relay_rtt_us.is_some());
        connection.stream.write_all(b"alive").await?;
        let mut bytes = [0; 5];
        tokio::time::timeout(
            Duration::from_secs(1),
            connection.stream.read_exact(&mut bytes),
        )
        .await??;
        assert_eq!(&bytes, b"alive");
        drop(connection);
        tokio::time::timeout(Duration::from_secs(1), peer).await??;
        Ok(())
    }

    #[tokio::test]
    async fn unmatched_pongs_do_not_keep_route_alive() -> Result<()> {
        let (client, mut server) = raw_pair().await;
        let peer = tokio::spawn(async move {
            // Unsolicited pongs cannot satisfy the outstanding probe.
            loop {
                if server
                    .send(Message::Pong(b"wrong probe".to_vec().into()))
                    .await
                    .is_err()
                {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        });
        let mut connection = bridge(
            client,
            Heartbeat {
                interval: Duration::from_millis(20),
                timeout: Duration::from_millis(200),
            },
        );
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(2), connection.stream.read(&mut [0; 1]))
                .await??,
            0
        );
        assert_eq!(
            connection.failure(),
            Some(failure(Stage::Stream, FailureKind::Timeout))
        );
        assert_eq!(connection.metrics().relay_rtt_us, None);
        drop(connection);
        tokio::time::timeout(Duration::from_secs(1), peer).await??;
        Ok(())
    }

    #[tokio::test(flavor = "current_thread")]
    async fn scheduler_resume_checks_live_peer_once_then_times_out_silence() -> Result<()> {
        let (client, mut server) = raw_pair().await;
        let heartbeat = Heartbeat {
            interval: Duration::from_millis(80),
            timeout: Duration::from_millis(240),
        };
        let mut connection = bridge(client, heartbeat);
        // No real interface changes: suspend the entire fixture executor
        // after a verified response, before the next probe is due.
        for _ in 0..2 {
            let Some(Ok(Message::Ping(payload))) =
                tokio::time::timeout(Duration::from_secs(1), server.next()).await?
            else {
                bail!("missing probe");
            };
            server.send(Message::Pong(payload)).await?;
            tokio::time::sleep(Duration::from_millis(15)).await;
            assert_eq!(connection.failure(), None);
            std::thread::sleep(Duration::from_millis(330));
        }
        // The second wakeup gets no matching reply.
        let mut byte = [0];
        let count =
            tokio::time::timeout(heartbeat.timeout, connection.stream.read(&mut byte)).await??;
        assert_eq!(count, 0);
        assert_eq!(
            connection.failure(),
            Some(failure(Stage::Stream, FailureKind::Timeout))
        );
        Ok(())
    }

    #[tokio::test]
    async fn idle_peer_with_pongs_stays_connected_and_transfers_bytes() -> Result<()> {
        let (client, mut server) = raw_pair().await;
        let peer = tokio::spawn(async move {
            while let Some(Ok(message)) = server.next().await {
                let reply = match message {
                    Message::Ping(p) => Message::Pong(p),
                    Message::Binary(b) => Message::Binary(b),
                    _ => continue,
                };
                if server.send(reply).await.is_err() {
                    break;
                }
            }
        });
        let mut connection = bridge(
            client,
            Heartbeat {
                interval: Duration::from_millis(20),
                timeout: Duration::from_millis(200),
            },
        );
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(connection.failure(), None);
        connection.stream.write_all(b"still alive").await?;
        let mut bytes = [0; 11];
        tokio::time::timeout(
            Duration::from_secs(1),
            connection.stream.read_exact(&mut bytes),
        )
        .await??;
        assert_eq!(&bytes, b"still alive");
        drop(connection);
        tokio::time::timeout(Duration::from_secs(1), peer).await??;
        Ok(())
    }

    #[tokio::test]
    async fn dropping_owner_cancels_stalled_io_immediately() -> Result<()> {
        let (client, _server) = raw_pair().await;
        let mut connection = bridge(client, Heartbeat::default());
        let mut stream = connection.take_stream();
        drop(connection);
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(1), stream.read(&mut [0; 1])).await??,
            0
        );
        Ok(())
    }

    #[tokio::test]
    async fn unauthorized_websocket_is_permanent_and_diagnostics_are_redacted() -> Result<()> {
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let credentials = RelayCredentials {
            relay_url: format!("ws://{}", listener.local_addr()?),
            route: "a".repeat(32),
            token: "b".repeat(64),
        };
        let server = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let _ = stream.read(&mut [0; 4096]).await;
            stream
                .write_all(
                    b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .await
                .unwrap();
        });
        let error = connect(&credentials, Role::Phone)
            .await
            .err()
            .expect("unauthorized peer accepted");
        assert_eq!(
            error.downcast_ref::<Failure>(),
            Some(&failure(Stage::WebSocket, FailureKind::Unauthorized))
        );
        assert!(!retryable(&error));
        let text = format!("{error:?}");
        assert!(
            !text.contains(&credentials.token)
                && !text.contains(&credentials.route)
                && !text.contains(&credentials.relay_url)
        );
        server.await?;
        Ok(())
    }

    #[tokio::test]
    async fn peer_closing_before_ready_is_a_retryable_disconnect() -> Result<()> {
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let credentials = RelayCredentials {
            relay_url: format!("ws://{}", listener.local_addr()?),
            route: "a".repeat(32),
            token: "b".repeat(64),
        };
        let peer = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let mut socket = tokio_tungstenite::accept_async(stream).await.unwrap();
            socket.send(Message::Close(None)).await.unwrap();
        });
        let error = connect(&credentials, Role::Phone)
            .await
            .err()
            .expect("closed peer accepted");
        assert_eq!(
            error.downcast_ref::<Failure>(),
            Some(&failure(Stage::Peer, FailureKind::Closed))
        );
        assert!(retryable(&error));
        peer.await?;
        Ok(())
    }

    #[tokio::test]
    async fn timed_out_resolvers_keep_slots_and_cannot_accumulate_jobs() -> Result<()> {
        let resolver = Resolver::new(Duration::from_millis(50));
        let mut releases = Vec::new();
        for _ in 0..2 {
            let (release, wait) = tokio::sync::oneshot::channel();
            releases.push(release);
            let error = resolver
                .lookup(move || {
                    let _ = wait.blocking_recv();
                    Ok(vec!["127.0.0.1:443".parse().unwrap()])
                })
                .await
                .unwrap_err();
            assert_eq!(
                error.downcast_ref::<Failure>(),
                Some(&failure(Stage::Dns, FailureKind::Timeout))
            );
        }
        let error = resolver
            .lookup(|| panic!("a third resolver job must not be started"))
            .await
            .unwrap_err();
        assert_eq!(
            error.downcast_ref::<Failure>(),
            Some(&failure(Stage::Dns, FailureKind::Busy))
        );
        for release in releases {
            release.send(()).unwrap();
        }
        tokio::time::timeout(Duration::from_secs(2), async {
            while resolver.slots.available_permits() != 2 {
                tokio::task::yield_now().await;
            }
        })
        .await?;
        let addresses = resolver
            .lookup(|| Ok(vec!["127.0.0.1:443".parse().unwrap()]))
            .await?;
        assert_eq!(addresses.len(), 1);
        Ok(())
    }

    #[tokio::test]
    async fn slow_dns_can_finish_inside_the_budget() -> Result<()> {
        let resolver = Resolver::new(Duration::from_secs(1));
        let addresses = resolver
            .lookup(|| {
                std::thread::sleep(Duration::from_millis(100));
                Ok(vec!["127.0.0.1:443".parse().unwrap()])
            })
            .await?;
        assert_eq!(
            addresses,
            vec!["127.0.0.1:443".parse::<SocketAddr>().unwrap()]
        );
        Ok(())
    }
    #[tokio::test]
    async fn enrollment_peer_wait_is_explicit_and_bounded() -> Result<()> {
        async fn delayed(wait: Duration) -> Result<Connection> {
            let listener = TcpListener::bind("127.0.0.1:0").await?;
            let credentials = RelayCredentials {
                relay_url: format!("ws://{}", listener.local_addr()?),
                route: "a".repeat(32),
                token: "b".repeat(64),
            };
            let server = tokio::spawn(async move {
                let (stream, _) = listener.accept().await?;
                let mut ws = tokio_tungstenite::accept_async(stream).await?;
                tokio::time::sleep(Duration::from_millis(100)).await;
                let _ = ws.send(Message::Text(READY.into())).await;
                while ws.next().await.is_some() {}
                anyhow::Ok(())
            });
            let result = connect_with_peer_wait(&credentials, Role::Mac, wait).await;
            server.abort();
            result
        }
        let error = delayed(Duration::from_millis(20))
            .await
            .err()
            .expect("short wait ignored");
        assert_eq!(
            error.downcast_ref::<Failure>(),
            Some(&failure(Stage::Peer, FailureKind::Timeout))
        );
        assert!(delayed(Duration::from_millis(500)).await.is_ok());
        let invalid = RelayCredentials {
            relay_url: "wss://example.test".into(),
            route: "a".repeat(32),
            token: "b".repeat(64),
        };
        assert!(
            connect_with_peer_wait(&invalid, Role::Mac, Duration::from_secs(301))
                .await
                .is_err()
        );
        assert!(
            connect_with_peer_wait(&invalid, Role::Mac, Duration::ZERO)
                .await
                .is_err()
        );
        Ok(())
    }
}
