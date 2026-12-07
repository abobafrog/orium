//! Numeric, per-process diagnostics. No config, URL, token or plaintext SSH.
use serde::Serialize;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicU64, Ordering},
};
use std::time::Instant;
#[derive(Default)]
pub struct Observation {
    active: Mutex<Option<Arc<zvyaz_transport::Metrics>>>,
    attempts: AtomicU64,
    errors: AtomicU64,
    received: AtomicU64,
    sent: AtomicU64,
}
#[derive(Serialize)]
pub struct Snapshot {
    pub connection_attempts: u64,
    pub transport_errors: u64,
    pub received_bytes: u64,
    pub sent_bytes: u64,
    pub relay_rtt_us: Option<u64>,
    pub queued_send_bytes: Option<u64>,
    pub queued_receive_bytes: Option<u64>,
    pub active_tokio_tasks: usize,
    pub uptime_seconds: u64,
}
impl Observation {
    pub(crate) fn attempt(&self) {
        self.attempts.fetch_add(1, Ordering::Relaxed);
    }
    pub(crate) fn error(&self) {
        self.errors.fetch_add(1, Ordering::Relaxed);
    }
    pub(crate) fn attach(&self, metrics: Arc<zvyaz_transport::Metrics>) {
        *self.active.lock().unwrap() = Some(metrics);
    }
    pub(crate) fn finish(&self) {
        if let Some(active) = self.active.lock().unwrap().take() {
            let value = active.snapshot();
            self.received
                .fetch_add(value.received_bytes, Ordering::Relaxed);
            self.sent.fetch_add(value.sent_bytes, Ordering::Relaxed);
        }
    }
    pub fn snapshot(&self, started: Instant, active_tasks: usize) -> Snapshot {
        let active = self.active.lock().unwrap();
        let value = active.as_ref().map(|m| m.snapshot());
        Snapshot {
            connection_attempts: self.attempts.load(Ordering::Relaxed),
            transport_errors: self.errors.load(Ordering::Relaxed),
            received_bytes: self
                .received
                .load(Ordering::Relaxed)
                .saturating_add(value.map(|v| v.received_bytes).unwrap_or(0)),
            sent_bytes: self
                .sent
                .load(Ordering::Relaxed)
                .saturating_add(value.map(|v| v.sent_bytes).unwrap_or(0)),
            relay_rtt_us: value.and_then(|v| v.relay_rtt_us),
            queued_send_bytes: value.map(|v| v.queued_send_bytes),
            queued_receive_bytes: value.map(|v| v.queued_receive_bytes),
            active_tokio_tasks: active_tasks,
            uptime_seconds: started.elapsed().as_secs(),
        }
    }
}
