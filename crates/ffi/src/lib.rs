//! Stable, bounded C ABI; Swift owns Keychain and all platform integration.
use std::{
    collections::HashMap,
    sync::{
        Mutex, OnceLock,
        atomic::{AtomicU64, AtomicUsize, Ordering},
    },
};
use tokio::{
    runtime::Runtime,
    sync::{mpsc, watch},
    task::JoinHandle,
};
use tokio_util::sync::CancellationToken;
use zeroize::{Zeroize, Zeroizing};
use zvyaz_core::{ClientConfig, Command, Event, workspace};
use zvyaz_protocol::CONFIG_LIMIT;

const ABI_BUFFER: usize = 64 * 1024;
struct Client {
    commands: Commands,
    events: Mutex<Events>,
    stop: CancellationToken,
    task: JoinHandle<()>,
    network: watch::Sender<bool>,
}
enum Commands {
    Legacy(mpsc::Sender<Command>),
    Workspace(mpsc::Sender<workspace::Command>),
}
enum Events {
    Legacy(mpsc::Receiver<Event>),
    Workspace(mpsc::Receiver<workspace::Event>),
}
impl Events {
    fn poll(&mut self) -> Option<Vec<u8>> {
        match self {
            Self::Legacy(rx) => serde_json::to_vec(&rx.try_recv().ok()?).ok(),
            Self::Workspace(rx) => serde_json::to_vec(&rx.try_recv().ok()?).ok(),
        }
    }
}
static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static CLIENTS: OnceLock<Mutex<HashMap<u64, Client>>> = OnceLock::new();
// Closing workspaces keep their slot until bounded SFTP cleanup finishes.
static DRAINING: AtomicUsize = AtomicUsize::new(0);
static NEXT_ID: AtomicU64 = AtomicU64::new(1);
fn clients() -> &'static Mutex<HashMap<u64, Client>> {
    CLIENTS.get_or_init(Default::default)
}
fn runtime() -> Option<&'static Runtime> {
    if let Some(rt) = RUNTIME.get() {
        return Some(rt);
    }
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(4)
        .enable_all()
        .build()
        .ok()?;
    let _ = RUNTIME.set(rt);
    RUNTIME.get()
}

/// # Safety
/// `bytes` must point to `len` readable bytes for the duration of this call.
/// Configuration is copied/parsed synchronously. No borrowed pointer is retained.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_open(bytes: *const u8, len: usize) -> u64 {
    std::panic::catch_unwind(|| {
        if bytes.is_null() || len == 0 || len > CONFIG_LIMIT {
            return 0;
        }
        // SAFETY: caller provides a readable buffer; size checked above.
        let data = unsafe { std::slice::from_raw_parts(bytes, len) };
        let Ok(config) = serde_json::from_slice::<ClientConfig>(data) else {
            return 0;
        };
        if config.validate().is_err() {
            return 0;
        }
        let Some(rt) = runtime() else {
            return 0;
        };
        let Ok(mut map) = clients().lock() else {
            return 0;
        };
        if map.len() + DRAINING.load(Ordering::Acquire) >= 4 {
            return 0;
        }
        let (tx, rx) = mpsc::channel(32);
        let (events, queue) = mpsc::channel(32);
        let stop = CancellationToken::new();
        let (network, path) = watch::channel(true);
        let task = rt.spawn(zvyaz_core::run_with_network(
            config,
            rx,
            events,
            stop.clone(),
            path,
        ));
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        map.insert(
            id,
            Client {
                commands: Commands::Legacy(tx),
                events: Mutex::new(Events::Legacy(queue)),
                stop,
                task,
                network,
            },
        );
        id
    })
    .unwrap_or(0)
}

/// Open version 1 named-terminal workspace; uses the same send/poll/close ABI.
/// # Safety
/// `bytes` must point to `len` readable bytes during this synchronous call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_workspace_open(bytes: *const u8, len: usize) -> u64 {
    std::panic::catch_unwind(|| {
        if bytes.is_null() || len == 0 || len > CONFIG_LIMIT {
            return 0;
        }
        // SAFETY: caller provides a readable buffer; size checked above.
        let data = unsafe { std::slice::from_raw_parts(bytes, len) };
        let Ok(request) = serde_json::from_slice::<workspace::Request>(data) else {
            return 0;
        };
        if request.validate().is_err() {
            return 0;
        }
        let Some(rt) = runtime() else {
            return 0;
        };
        let Ok(mut map) = clients().lock() else {
            return 0;
        };
        if map.len() + DRAINING.load(Ordering::Acquire) >= 4 {
            return 0;
        }
        let (tx, rx) = mpsc::channel(32);
        let (events, queue) = mpsc::channel(32);
        let stop = CancellationToken::new();
        let (network, path) = watch::channel(true);
        let task = rt.spawn(workspace::run(request, rx, events, stop.clone(), path));
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        map.insert(
            id,
            Client {
                commands: Commands::Workspace(tx),
                events: Mutex::new(Events::Workspace(queue)),
                stop,
                task,
                network,
            },
        );
        id
    })
    .unwrap_or(0)
}

/// Report OS path availability; coalesces updates without queuing commands.
/// No addresses or route policy are supplied by the platform adapter.
#[unsafe(no_mangle)]
pub extern "C" fn zvyaz_network_changed(id: u64, available: i32) -> i32 {
    std::panic::catch_unwind(|| {
        if !matches!(available, 0 | 1) {
            return -1;
        }
        let Ok(map) = clients().lock() else {
            return -1;
        };
        let Some(client) = map.get(&id) else {
            return -1;
        };
        if client.network.send(available == 1).is_ok() {
            0
        } else {
            -1
        }
    })
    .unwrap_or(-1)
}

/// # Safety
/// `bytes` must point to `len` readable bytes. Returns 0 accepted, -1 invalid,
/// -2 backpressure. Caller must not silently discard input after -2.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_send(id: u64, bytes: *const u8, len: usize) -> i32 {
    std::panic::catch_unwind(|| {
        if bytes.is_null() || len == 0 || len > 32 * 1024 {
            return -1;
        }
        // SAFETY: pointer validity is the caller's contract; length is bounded.
        let data = unsafe { std::slice::from_raw_parts(bytes, len) };
        let Ok(map) = clients().lock() else {
            return -1;
        };
        let Some(client) = map.get(&id) else {
            return -1;
        };
        macro_rules! send {
            ($tx:expr, $kind:ty) => {{
                let Ok(command) = serde_json::from_slice::<$kind>(data) else {
                    return -1;
                };
                match $tx.try_send(command) {
                    Ok(()) => 0,
                    Err(mpsc::error::TrySendError::Full(_)) => -2,
                    Err(_) => -1,
                }
            }};
        }
        match &client.commands {
            Commands::Legacy(tx) => send!(tx, Command),
            Commands::Workspace(tx) => send!(tx, workspace::Command),
        }
    })
    .unwrap_or(-1)
}

/// # Safety
/// `out` must point to `capacity` writable bytes. Capacity must be >=65536.
/// Returns bytes written, 0 for no event, -1 invalid handle/buffer. No NUL added.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_poll(id: u64, out: *mut u8, capacity: usize) -> isize {
    std::panic::catch_unwind(|| {
        if out.is_null() || capacity < ABI_BUFFER {
            return -1;
        }
        let Ok(map) = clients().lock() else {
            return -1;
        };
        let Some(client) = map.get(&id) else {
            return -1;
        };
        let Ok(mut queue) = client.events.lock() else {
            return -1;
        };
        let Some(data) = queue.poll() else {
            return 0;
        };
        if data.len() > capacity {
            return -1;
        }
        // SAFETY: caller supplies writable capacity; output doesn't alias Rust data.
        unsafe {
            std::ptr::copy_nonoverlapping(data.as_ptr(), out, data.len());
        }
        data.len() as isize
    })
    .unwrap_or(-1)
}

#[unsafe(no_mangle)]
pub extern "C" fn zvyaz_close(id: u64) {
    let _ = std::panic::catch_unwind(|| {
        if let Ok(mut map) = clients().lock()
            && let Some(client) = map.remove(&id)
        {
            client.stop.cancel();
            if matches!(client.commands, Commands::Workspace(_)) {
                if let Some(rt) = RUNTIME.get() {
                    DRAINING.fetch_add(1, Ordering::AcqRel);
                    rt.spawn(async move {
                        let _ = client.task.await;
                        DRAINING.fetch_sub(1, Ordering::Release);
                    });
                }
            } else {
                client.task.abort();
            }
        }
    });
}

/// # Safety
/// `out` must be a writable buffer of at least 65536 bytes. Run off the main actor.
/// Output contains a private key and must immediately go to platform Keychain.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_generate_identity(out: *mut u8, capacity: usize) -> isize {
    std::panic::catch_unwind(|| {
        if out.is_null() || capacity < ABI_BUFFER {
            return -1;
        }
        let Ok(identity) = zvyaz_core::generate_identity() else {
            return -1;
        };
        let Ok(data) = serde_json::to_vec(&identity) else {
            return -1;
        };
        let data = Zeroizing::new(data);
        if data.len() > capacity {
            return -1;
        }
        // SAFETY: writable buffer contract checked for null and capacity above.
        unsafe {
            std::ptr::copy_nonoverlapping(data.as_ptr(), out, data.len());
        }
        data.len() as isize
    })
    .unwrap_or(-1)
}

struct PairingClient {
    result: tokio::sync::oneshot::Receiver<Result<zvyaz_core::pairing::Bootstrap, isize>>,
    stop: CancellationToken,
    task: JoinHandle<()>,
}
static PAIRINGS: OnceLock<Mutex<HashMap<u64, PairingClient>>> = OnceLock::new();
fn pairings() -> &'static Mutex<HashMap<u64, PairingClient>> {
    PAIRINGS.get_or_init(Default::default)
}
#[derive(serde::Deserialize, zeroize::Zeroize)]
#[zeroize(drop)]
#[serde(deny_unknown_fields)]
struct PairingRequest {
    invitation: zvyaz_core::enrollment::Invitation,
    private_key: String,
}
/// # Safety
/// Input must be readable for len bytes. Contains device key; never logged.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_pairing_open(bytes: *const u8, len: usize) -> u64 {
    std::panic::catch_unwind(|| {
        if bytes.is_null() || len == 0 || len > CONFIG_LIMIT {
            return 0;
        }
        // SAFETY: caller supplies readable bytes, bounded above.
        let data = unsafe { std::slice::from_raw_parts(bytes, len) };
        let Ok(request) = serde_json::from_slice::<PairingRequest>(data) else {
            return 0;
        };
        let Some(rt) = runtime() else {
            return 0;
        };
        let Ok(mut map) = pairings().lock() else {
            return 0;
        };
        if !map.is_empty() {
            return 0;
        }
        let stop = CancellationToken::new();
        let cancel = stop.clone();
        let (sender, result) = tokio::sync::oneshot::channel();
        let task = rt.spawn(async move {
            let value = zvyaz_core::pairing::receive(
                request.invitation.clone(),
                &request.private_key,
                cancel,
            )
            .await
            .map_err(|error| {
                match error.downcast_ref::<zvyaz_core::pairing::ReceiveStage>() {
                    Some(zvyaz_core::pairing::ReceiveStage::Transport) => -10,
                    Some(zvyaz_core::pairing::ReceiveStage::Identity) => -11,
                    Some(zvyaz_core::pairing::ReceiveStage::Approval) => -12,
                    Some(zvyaz_core::pairing::ReceiveStage::Profile) => -13,
                    Some(zvyaz_core::pairing::ReceiveStage::Deadline) => -14,
                    None => -2,
                }
            });
            let _ = sender.send(value);
        });
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        map.insert(id, PairingClient { result, stop, task });
        id
    })
    .unwrap_or(0)
}
/// # Safety
/// Writable out capacity>=65536. 0 pending, positive keyless profile, -2 failed; -10 transport, -11 host identity,
/// -12 owner approval, -13 delivery, -14 deadline. No secret diagnostic text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zvyaz_pairing_poll(id: u64, out: *mut u8, capacity: usize) -> isize {
    std::panic::catch_unwind(|| {
        if out.is_null() || capacity < ABI_BUFFER {
            return -1;
        }
        let Ok(mut map) = pairings().lock() else {
            return -1;
        };
        let Some(client) = map.get_mut(&id) else {
            return -1;
        };
        let value = match client.result.try_recv() {
            Ok(Ok(value)) => value,
            Ok(Err(code)) => return code,
            Err(tokio::sync::oneshot::error::TryRecvError::Empty) => return 0,
            Err(_) => return -2,
        };
        let Ok(data) = serde_json::to_vec(&value) else {
            return -2;
        };
        let data = Zeroizing::new(data);
        if data.len() > capacity {
            return -2;
        }
        // SAFETY: caller provides writable nonaliasing capacity.
        unsafe {
            std::ptr::copy_nonoverlapping(data.as_ptr(), out, data.len());
        }
        data.len() as isize
    })
    .unwrap_or(-1)
}
#[unsafe(no_mangle)]
pub extern "C" fn zvyaz_pairing_close(id: u64) {
    if let Ok(mut map) = pairings().lock()
        && let Some(client) = map.remove(&id)
    {
        client.stop.cancel();
        client.task.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn closing_workspace_allows_cleanup_but_rejects_input() {
        let (tx, _) = mpsc::channel(1);
        let (_, events) = mpsc::channel(1);
        let (network, _) = watch::channel(true);
        let stop = CancellationToken::new();
        let token = stop.clone();
        let (cleaned, done) = std::sync::mpsc::channel();
        let task = runtime().unwrap().spawn(async move {
            token.cancelled().await;
            tokio::task::yield_now().await;
            cleaned.send(()).unwrap();
        });
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        clients().lock().unwrap().insert(
            id,
            Client {
                commands: Commands::Workspace(tx),
                events: Mutex::new(Events::Workspace(events)),
                network,
                stop,
                task,
            },
        );
        zvyaz_close(id);
        assert_ne!(zvyaz_network_changed(id, 1), 0);
        done.recv_timeout(std::time::Duration::from_secs(2))
            .unwrap();
    }

    #[test]
    fn rejects_invalid_handles_and_lengths() {
        let mut buffer = vec![0; ABI_BUFFER];
        // SAFETY: allocated buffers have the stated capacity; null is rejected.
        unsafe {
            assert_eq!(zvyaz_open(std::ptr::null(), 1), 0);
            assert_eq!(zvyaz_open(b"{}".as_ptr(), 2), 0);
            assert_eq!(zvyaz_send(999, b"{}".as_ptr(), 2), -1);
            assert_eq!(zvyaz_poll(999, buffer.as_mut_ptr(), buffer.len()), -1);
            assert_eq!(zvyaz_poll(999, buffer.as_mut_ptr(), 1), -1);
        }
        zvyaz_close(999);
        assert_eq!(zvyaz_network_changed(999, 1), -1);
        assert_eq!(zvyaz_network_changed(999, 2), -1);
    }
    #[test]
    fn identity_is_valid_ed25519() {
        let mut buffer = vec![0; ABI_BUFFER];
        // SAFETY: buffer is allocated for the full ABI size.
        let len = unsafe { zvyaz_generate_identity(buffer.as_mut_ptr(), buffer.len()) };
        assert!(len > 0);
        let identity: zvyaz_core::Identity =
            serde_json::from_slice(&buffer[..len as usize]).unwrap();
        assert!(identity.public_key.starts_with("ssh-ed25519 "));
    }

    #[test]
    fn path_notifications_are_coalesced_and_closed_handles_reject_them() {
        let identity = zvyaz_core::generate_identity().unwrap();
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
            tmux_session: Some("test".into()),
        };
        let bytes = serde_json::to_vec(&config).unwrap();
        // SAFETY: the live allocated buffer is valid for this synchronous call.
        let id = unsafe { zvyaz_open(bytes.as_ptr(), bytes.len()) };
        assert_ne!(id, 0);
        for _ in 0..100 {
            assert_eq!(zvyaz_network_changed(id, 0), 0);
        }
        assert_eq!(zvyaz_network_changed(id, 9), -1);
        assert_eq!(zvyaz_network_changed(id, 1), 0);
        zvyaz_close(id);
        assert_eq!(zvyaz_network_changed(id, 1), -1);
    }
}
