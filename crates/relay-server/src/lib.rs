pub mod backup;
pub mod metrics;
use anyhow::{Result, ensure};
use axum::{
    Router,
    extract::{
        Path, State, WebSocketUpgrade,
        ws::{Message, WebSocket},
    },
    http::{HeaderMap, StatusCode},
    response::Response,
    routing::get,
};
use futures_util::{SinkExt, StreamExt};
use rusqlite::{Connection, OptionalExtension, params};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::sync::{Semaphore, mpsc};
use tokio_util::sync::CancellationToken;
use zvyaz_protocol::{FRAME_LIMIT, QUEUE_DEPTH, READY, Role, random_secret, token_hash};

pub struct Store(Mutex<Connection>);
impl Store {
    pub fn open(path: &str) -> Result<Self> {
        // SQLite contains only token hashes and routing metadata, no SSH secrets.
        if path != ":memory:" && !std::path::Path::new(path).exists() {
            zvyaz_protocol::write_secret(std::path::Path::new(path), &[])?;
        }
        let db = Connection::open(path)?;
        db.busy_timeout(Duration::from_secs(2))?;
        db.execute_batch("PRAGMA journal_mode=DELETE; CREATE TABLE IF NOT EXISTS routes (id TEXT PRIMARY KEY, mac_hash TEXT NOT NULL, phone_hash TEXT NOT NULL, revoked INTEGER NOT NULL DEFAULT 0);")?;
        db.execute_batch("CREATE TABLE IF NOT EXISTS route_lifetimes (route_id TEXT PRIMARY KEY, expires_at INTEGER NOT NULL);")?;
        Ok(Self(Mutex::new(db)))
    }
    pub fn provision(&self) -> Result<Provisioned> {
        self.provision_for(Duration::from_secs(30 * 86400))
    }
    pub fn provision_for(&self, lifetime: Duration) -> Result<Provisioned> {
        ensure!(
            lifetime.subsec_nanos() == 0 && (1..=90 * 86400).contains(&lifetime.as_secs()),
            "route lifetime must be 1..7776000 whole seconds"
        );
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_secs();
        let expires_at = i64::try_from(
            now.checked_add(lifetime.as_secs())
                .ok_or_else(|| anyhow::anyhow!("timestamp overflow"))?,
        )?;
        let p = Provisioned {
            route: random_secret()[..32].to_string(),
            mac_token: random_secret(),
            phone_token: random_secret(),
            expires_at: Some(expires_at),
        };
        let mut db = self
            .0
            .lock()
            .map_err(|_| anyhow::anyhow!("database unavailable"))?;
        let tx = db.transaction()?;
        tx.execute(
            "INSERT INTO routes(id,mac_hash,phone_hash) VALUES(?1,?2,?3)",
            params![
                p.route,
                token_hash(&p.mac_token),
                token_hash(&p.phone_token)
            ],
        )?;
        tx.execute(
            "INSERT INTO route_lifetimes(route_id,expires_at) VALUES(?1,?2)",
            params![p.route, expires_at],
        )?;
        tx.commit()?;
        Ok(p)
    }
    pub fn rotate(&self, route: &str) -> Result<Provisioned> {
        ensure!(route.len() == 32, "invalid route");
        let mut db = self
            .0
            .lock()
            .map_err(|_| anyhow::anyhow!("database unavailable"))?;
        let tx = db.transaction()?;
        let lifetime: Option<Option<i64>>=tx.query_row("SELECT l.expires_at FROM routes r LEFT JOIN route_lifetimes l ON l.route_id=r.id WHERE r.id=?1 AND r.revoked=0 AND (l.expires_at IS NULL OR l.expires_at>unixepoch('now'))",[route],|row|row.get(0)).optional()?;
        let expires_at =
            lifetime.ok_or_else(|| anyhow::anyhow!("route unavailable, revoked or expired"))?;
        let value = Provisioned {
            route: route.into(),
            mac_token: random_secret(),
            phone_token: random_secret(),
            expires_at,
        };
        ensure!(
            tx.execute(
                "UPDATE routes SET mac_hash=?2,phone_hash=?3 WHERE id=?1",
                params![
                    route,
                    token_hash(&value.mac_token),
                    token_hash(&value.phone_token)
                ]
            )? == 1,
            "route unavailable"
        );
        tx.commit()?;
        Ok(value)
    }
    pub fn revoke(&self, route: &str) -> Result<()> {
        ensure!(
            self.0
                .lock()
                .map_err(|_| anyhow::anyhow!("database unavailable"))?
                .execute("UPDATE routes SET revoked=1 WHERE id=?1", [route])?
                == 1,
            "unknown route"
        );
        Ok(())
    }
    pub fn authorize(&self, route: &str, role: Role, token: &str) -> Result<bool> {
        use subtle::ConstantTimeEq;
        if route.len() != 32 || token.len() != 64 {
            return Ok(false);
        }
        let db = self
            .0
            .lock()
            .map_err(|_| anyhow::anyhow!("database unavailable"))?;
        let hash: Option<String> = db.query_row("SELECT CASE WHEN ?2='mac' THEN mac_hash ELSE phone_hash END FROM routes WHERE id=?1 AND revoked=0 AND NOT EXISTS (SELECT 1 FROM route_lifetimes WHERE route_id=routes.id AND expires_at <= unixepoch('now'))", params![route, role.as_str()], |row| row.get(0)).optional()?;
        Ok(hash.is_some_and(|expected| {
            bool::from(expected.as_bytes().ct_eq(token_hash(token).as_bytes()))
        }))
    }
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct Provisioned {
    #[serde(default)]
    pub expires_at: Option<i64>,
    pub route: String,
    pub mac_token: String,
    pub phone_token: String,
}

#[derive(Clone)]
struct Peer {
    tx: mpsc::Sender<Message>,
    stop: CancellationToken,
    generation: u64,
}
type Rooms = HashMap<(String, Role), Peer>;
#[derive(Clone)]
pub struct AppState {
    observation: Arc<metrics::Observation>,
    pub store: Arc<Store>,
    rooms: Arc<Mutex<Rooms>>,
    slots: Arc<Semaphore>,
    // Global token bucket bounds authentication work without an unbounded IP map.
    attempts: Arc<Mutex<(Instant, u32)>>,
    generation: Arc<std::sync::atomic::AtomicU64>,
}
impl AppState {
    pub fn new(store: Arc<Store>) -> Self {
        Self {
            store,
            observation: Default::default(),
            rooms: Default::default(),
            slots: Arc::new(Semaphore::new(128)),
            attempts: Arc::new(Mutex::new((Instant::now(), 120))),
            generation: Default::default(),
        }
    }
}
pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/healthz", get(|| async { "ok" }))
        .route("/v1/stream/{route}/{role}", get(upgrade))
        .with_state(state)
}
async fn upgrade(
    State(state): State<AppState>,
    Path((route, role)): Path<(String, String)>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Result<Response, StatusCode> {
    {
        let mut rate = state
            .attempts
            .lock()
            .map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
        if rate.0.elapsed() >= Duration::from_secs(60) {
            *rate = (Instant::now(), 120);
        }
        if rate.1 == 0 {
            return Err(StatusCode::TOO_MANY_REQUESTS);
        }
        rate.1 -= 1;
    }
    let role = match role.as_str() {
        "mac" => Role::Mac,
        "phone" => Role::Phone,
        _ => return Err(StatusCode::NOT_FOUND),
    };
    let token = headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .ok_or_else(|| {
            metrics::increment(&state.observation.counters.auth_failures, 1);
            StatusCode::UNAUTHORIZED
        })?
        .to_owned();
    let db = state.store.clone();
    let id = route.clone();
    let credential = token.clone();
    let allowed = tokio::task::spawn_blocking(move || db.authorize(&id, role, &credential))
        .await
        .map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?
        .map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
    if !allowed {
        metrics::increment(&state.observation.counters.auth_failures, 1);
        return Err(StatusCode::UNAUTHORIZED);
    }
    let permit = state
        .slots
        .clone()
        .try_acquire_owned()
        .map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
    Ok(ws
        .max_message_size(FRAME_LIMIT)
        .max_frame_size(FRAME_LIMIT)
        .write_buffer_size(0)
        .max_write_buffer_size(128 * 1024)
        .on_upgrade(move |socket| async move {
            let _permit = permit;
            let _ = serve_peer(socket, state, route, role, token).await;
            // Do not log request headers, payloads, credentials or application errors.
        }))
}

struct Lease {
    state: AppState,
    route: String,
    role: Role,
    generation: u64,
}
impl Drop for Lease {
    fn drop(&mut self) {
        if let Ok(mut rooms) = self.state.rooms.lock() {
            let key = (self.route.clone(), self.role);
            if rooms
                .get(&key)
                .is_some_and(|p| p.generation == self.generation)
            {
                rooms.remove(&key);
                if let Some(peer) = rooms.get(&(self.route.clone(), self.role.other())) {
                    peer.stop.cancel();
                }
            }
        }
    }
}

async fn serve_peer(
    socket: WebSocket,
    state: AppState,
    route: String,
    role: Role,
    token: String,
) -> Result<()> {
    let (tx, mut rx) = mpsc::channel(QUEUE_DEPTH);
    let stop = CancellationToken::new();
    let generation = state
        .generation
        .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    let other = {
        let mut rooms = state
            .rooms
            .lock()
            .map_err(|_| anyhow::anyhow!("rooms unavailable"))?;
        ensure!(
            !rooms.contains_key(&(route.clone(), role)),
            "device already connected"
        );
        let other = rooms.get(&(route.clone(), role.other())).cloned();
        if let Some(ref p) = other {
            ensure!(!p.stop.is_cancelled(), "peer closing");
        }
        rooms.insert(
            (route.clone(), role),
            Peer {
                tx: tx.clone(),
                stop: stop.clone(),
                generation,
            },
        );
        other
    };
    state.connection_observed(&route, role);
    let _lease = Lease {
        state: state.clone(),
        route: route.clone(),
        role,
        generation,
    };
    // The first half's generation identifies the pair within this process.
    // Never log route identifiers or credentials.
    let session_id = other.as_ref().map_or(generation, |peer| peer.generation);
    let joined = Instant::now();
    if let Some(other) = other {
        other.tx.try_send(Message::Text(READY.into()))?;
        tx.try_send(Message::Text(READY.into()))?;
    }
    // Run authorization alongside the entire forwarding future, so a blocked
    // socket/queue cannot postpone revocation until its I/O timeout expires.
    let authorization = async {
        let mut tick = tokio::time::interval(Duration::from_millis(250));
        loop {
            tick.tick().await;
            let db = state.store.clone();
            let id = route.clone();
            let credential = token.clone();
            if !tokio::task::spawn_blocking(move || db.authorize(&id, role, &credential)).await?? {
                return anyhow::Ok(());
            }
        }
    };
    let forwarding = async {
        let (mut sink, mut source) = socket.split();
        let mut heartbeat = tokio::time::interval(Duration::from_secs(10));
        let mut last_seen = Instant::now();
        let started = Instant::now();
        let mut ready = false;
        let reason = loop {
            tokio::select! {
                _ = heartbeat.tick() => {
                    if last_seen.elapsed() > Duration::from_secs(35) { break "heartbeat_expired"; }
                    if !ready && started.elapsed() > Duration::from_secs(55) { break "pair_wait_expired"; }
                    tokio::time::timeout(Duration::from_secs(10), sink.send(Message::Ping(Vec::new().into()))).await??;
                }
                outgoing = rx.recv() => {
                    let Some(message) = outgoing else { break "queue_closed"; };
                    if matches!(message, Message::Text(_)) { ready = true; }
                    let bytes=if let Message::Binary(ref data)=message {data.len() as u64}else{0};
                    tokio::time::timeout(Duration::from_secs(10), sink.send(message)).await??;
                    metrics::increment(&state.observation.counters.outgoing,bytes);
                }
                incoming = source.next() => {
                    let Some(message) = incoming else { break "websocket_eof"; };
                    last_seen = Instant::now();
                    match message? {
                        Message::Binary(data) => {
                            ensure!(data.len() <= FRAME_LIMIT, "invalid data frame");
                            let peer = state.rooms.lock().map_err(|_| anyhow::anyhow!("rooms unavailable"))?.get(&(route.clone(), role.other())).cloned();
                            let Some(peer) = peer else { break "peer_missing"; };
                            metrics::increment(&state.observation.counters.incoming,data.len() as u64);
                            if peer.tx.capacity()==0 {metrics::increment(&state.observation.counters.queue_full,1);}
                            // Bounded queue + bounded stall. Never accumulate whole files.
                            match tokio::time::timeout(Duration::from_secs(10), peer.tx.send(Message::Binary(data))).await {
                                Err(_) => break "peer_queue_stalled",
                                Ok(sent) => sent?,
                            }
                        }
                        Message::Ping(p) => { tokio::time::timeout(Duration::from_secs(10), sink.send(Message::Pong(p))).await??; }
                        Message::Pong(_) => {},
                        Message::Close(_) => break "websocket_close",
                        _ => anyhow::bail!("only binary SSH data accepted"),
                    }
                }
            }
        };
        anyhow::Ok(reason)
    };
    let result = tokio::select! {
        _ = stop.cancelled() => Ok("peer_cancelled"),
        result = authorization => result.map(|_| "authorization_ended"),
        result = forwarding => result,
    };
    let reason = match &result {
        Ok(reason) => *reason,
        Err(error) if error.is::<tokio::time::error::Elapsed>() => "websocket_write_stalled",
        Err(_) => "relay_error",
    };
    use std::io::Write;
    let _ = writeln!(
        std::io::stderr(),
        "{}",
        serde_json::json!({
            "event":"relay_end","session_id":session_id,"generation":generation,
            "role":if role==Role::Mac {"mac"}else{"phone"},"transport":"relay",
            "disconnect_reason":reason,"lifetime_ms":joined.elapsed().as_millis()
        })
    );
    if reason == "peer_queue_stalled" {
        anyhow::bail!("peer queue stalled");
    }
    result.map(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn credentials_are_separate_and_revocable() -> Result<()> {
        let db = Store::open(":memory:")?;
        let p = db.provision()?;
        assert!(db.authorize(&p.route, Role::Mac, &p.mac_token)?);
        assert!(!db.authorize(&p.route, Role::Phone, &p.mac_token)?);
        assert!(!db.authorize(&p.route, Role::Phone, "wrong")?);
        db.revoke(&p.route)?;
        assert!(!db.authorize(&p.route, Role::Phone, &p.phone_token)?);
        Ok(())
    }
    #[test]
    fn rotation_invalidates_old_tokens_and_cannot_renew_expired_or_revoked_routes() -> Result<()> {
        let db = Store::open(":memory:")?;
        let old = db.provision()?;
        let rotated = db.rotate(&old.route)?;
        assert_eq!(old.expires_at, rotated.expires_at);
        assert!(!db.authorize(&old.route, Role::Mac, &old.mac_token)?);
        assert!(!db.authorize(&old.route, Role::Phone, &old.phone_token)?);
        assert!(db.authorize(&rotated.route, Role::Mac, &rotated.mac_token)?);
        assert!(db.authorize(&rotated.route, Role::Phone, &rotated.phone_token)?);
        assert!(!db.authorize(&rotated.route, Role::Mac, &rotated.phone_token)?);
        db.revoke(&old.route)?;
        assert!(db.rotate(&old.route).is_err());
        let expired = db.provision()?;
        db.0.lock().unwrap().execute(
            "UPDATE route_lifetimes SET expires_at=0 WHERE route_id=?1",
            [&expired.route],
        )?;
        assert!(db.rotate(&expired.route).is_err());
        Ok(())
    }
    #[test]
    fn legacy_database_routes_keep_their_existing_lifetime() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("legacy.db");
        let db = Connection::open(&path)?;
        db.execute_batch("CREATE TABLE routes (id TEXT PRIMARY KEY, mac_hash TEXT NOT NULL, phone_hash TEXT NOT NULL, revoked INTEGER NOT NULL DEFAULT 0)")?;
        db.execute(
            "INSERT INTO routes(id,mac_hash,phone_hash) VALUES(?1,?2,?3)",
            params![
                "a".repeat(32),
                token_hash(&"b".repeat(64)),
                token_hash(&"c".repeat(64))
            ],
        )?;
        drop(db);
        let store = Store::open(path.to_str().unwrap())?;
        assert!(store.authorize(&"a".repeat(32), Role::Phone, &"c".repeat(64))?);
        store.revoke(&"a".repeat(32))?;
        assert!(!store.authorize(&"a".repeat(32), Role::Phone, &"c".repeat(64))?);
        Ok(())
    }
    #[test]
    fn expiry_is_persistent_and_role_independent() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("expiry.db");
        let db = Store::open(path.to_str().unwrap())?;
        let p = db.provision_for(Duration::from_secs(86400))?;
        assert!(p.expires_at.is_some());
        assert!(db.authorize(&p.route, Role::Mac, &p.mac_token)?);
        assert!(db.authorize(&p.route, Role::Phone, &p.phone_token)?);
        db.0.lock().unwrap().execute(
            "UPDATE route_lifetimes SET expires_at=unixepoch('now') WHERE route_id=?1",
            [&p.route],
        )?;
        assert!(!db.authorize(&p.route, Role::Mac, &p.mac_token)?);
        assert!(!db.authorize(&p.route, Role::Phone, &p.phone_token)?);
        drop(db);
        let reopened = Store::open(path.to_str().unwrap())?;
        assert!(!reopened.authorize(&p.route, Role::Mac, &p.mac_token)?);
        assert!(reopened.provision_for(Duration::ZERO).is_err());
        assert!(
            reopened
                .provision_for(Duration::from_secs(91 * 86400))
                .is_err()
        );
        assert!(reopened.provision_for(Duration::from_millis(1500)).is_err());
        Ok(())
    }
    #[tokio::test]
    async fn opaque_bytes_and_live_revocation() -> Result<()> {
        live_authorization_change(0).await
    }
    #[tokio::test]
    async fn expiry_closes_live_stream_and_rejects_reconnect() -> Result<()> {
        live_authorization_change(1).await
    }
    #[tokio::test]
    async fn rotation_closes_old_live_stream() -> Result<()> {
        live_authorization_change(2).await
    }
    async fn live_authorization_change(mode: u8) -> Result<()> {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use zvyaz_protocol::RelayCredentials;
        let store = Arc::new(Store::open(":memory:")?);
        let p = store.provision()?;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let relay_url = format!("ws://{}", listener.local_addr()?);
        let task =
            tokio::spawn(axum::serve(listener, router(AppState::new(store.clone()))).into_future());
        let mac = RelayCredentials {
            relay_url: relay_url.clone(),
            route: p.route.clone(),
            token: p.mac_token.clone(),
        };
        let phone = RelayCredentials {
            relay_url,
            route: p.route.clone(),
            token: p.phone_token.clone(),
        };
        let (mac, phone) = tokio::join!(
            zvyaz_transport::connect(&mac, Role::Mac),
            zvyaz_transport::connect(&phone, Role::Phone)
        );
        let mut mac = mac?;
        let mut phone = phone?;
        phone.stream.write_all(b"opaque SSH bytes").await?;
        let mut b = [0; 16];
        mac.stream.read_exact(&mut b).await?;
        assert_eq!(&b, b"opaque SSH bytes");
        if mode == 1 {
            store.0.lock().unwrap().execute(
                "UPDATE route_lifetimes SET expires_at=unixepoch('now') WHERE route_id=?1",
                [&p.route],
            )?;
        } else if mode == 2 {
            let rotated = store.rotate(&p.route)?;
            assert!(store.authorize(&rotated.route, Role::Phone, &rotated.phone_token)?);
        } else {
            store.revoke(&p.route)?;
        }
        assert!(!store.authorize(&p.route, Role::Phone, &p.phone_token)?);
        let n = tokio::time::timeout(Duration::from_secs(2), phone.stream.read(&mut b)).await??;
        assert_eq!(n, 0);
        task.abort();
        Ok(())
    }

    #[tokio::test]
    async fn upgrade_rejects_missing_wrong_role_and_revoked_credentials() -> Result<()> {
        use tokio_tungstenite::{
            connect_async,
            tungstenite::{Error, client::IntoClientRequest},
        };
        let store = Arc::new(Store::open(":memory:")?);
        let p = store.provision()?;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let endpoint = format!(
            "ws://{}/v1/stream/{}/phone",
            listener.local_addr()?,
            p.route
        );
        let router = router(AppState::new(store.clone()));
        let task = tokio::spawn(async move {
            let _ = axum::serve(listener, router).await;
        });
        for token in [None, Some("a".repeat(64)), Some(p.mac_token.clone())] {
            let mut request = endpoint.clone().into_client_request()?;
            if let Some(token) = token {
                request
                    .headers_mut()
                    .insert("authorization", format!("Bearer {token}").parse()?);
            }
            match connect_async(request).await {
                Err(Error::Http(response)) => assert_eq!(response.status(), 401),
                _ => panic!("unauthorized upgrade accepted"),
            }
        }
        store.revoke(&p.route)?;
        let mut request = endpoint.into_client_request()?;
        request.headers_mut().insert(
            "authorization",
            format!("Bearer {}", p.phone_token).parse()?,
        );
        assert!(
            matches!(connect_async(request).await,Err(Error::Http(response)) if response.status()==401)
        );
        task.abort();
        Ok(())
    }

    #[tokio::test]
    async fn oversized_websocket_frame_closes_both_peers() -> Result<()> {
        use tokio::io::AsyncReadExt;
        use tokio_tungstenite::{
            connect_async,
            tungstenite::{Message as ClientMessage, client::IntoClientRequest},
        };
        let store = Arc::new(Store::open(":memory:")?);
        let p = store.provision()?;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let relay_url = format!("ws://{}", listener.local_addr()?);
        let router = router(AppState::new(store));
        let task = tokio::spawn(async move {
            let _ = axum::serve(listener, router).await;
        });
        let mac = zvyaz_protocol::RelayCredentials {
            relay_url: relay_url.clone(),
            route: p.route.clone(),
            token: p.mac_token.clone(),
        };
        let mut request =
            format!("{relay_url}/v1/stream/{}/phone", p.route).into_client_request()?;
        request.headers_mut().insert(
            "authorization",
            format!("Bearer {}", p.phone_token).parse()?,
        );
        let (mac, phone) = tokio::join!(
            zvyaz_transport::connect(&mac, Role::Mac),
            connect_async(request)
        );
        let mut mac = mac?;
        let (mut phone, _) = phone?;
        while let Some(message) = phone.next().await {
            if matches!(message?, ClientMessage::Text(_)) {
                break;
            }
        }
        phone
            .send(ClientMessage::Binary(vec![0; FRAME_LIMIT + 1].into()))
            .await?;
        let count =
            tokio::time::timeout(Duration::from_secs(2), mac.stream.read(&mut [0; 1])).await??;
        assert_eq!(count, 0);
        task.abort();
        Ok(())
    }
}
