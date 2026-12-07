//! Optional owner-only Unix socket exporter. Never added to the public router.
use std::{
    sync::atomic::{AtomicU64, Ordering},
    time::Instant,
};
#[cfg(unix)]
mod unix;
#[cfg(unix)]
pub use unix::serve;
#[derive(Default)]
pub(crate) struct Counters {
    pub auth_failures: AtomicU64,
    pub admitted: AtomicU64,
    pub incoming: AtomicU64,
    pub outgoing: AtomicU64,
    pub queue_full: AtomicU64,
    pub repeat_connections: AtomicU64,
}
pub(crate) fn increment(value: &AtomicU64, n: u64) {
    let _ = value.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |v| {
        Some(v.saturating_add(n))
    });
}
type SeenConnections = (
    std::collections::HashSet<(String, zvyaz_protocol::Role)>,
    std::collections::VecDeque<(String, zvyaz_protocol::Role)>,
);
pub(crate) struct Observation {
    pub started: Instant,
    pub counters: Counters,
    pub seen: std::sync::Mutex<SeenConnections>,
}
impl Default for Observation {
    fn default() -> Self {
        Self {
            started: Instant::now(),
            counters: Default::default(),
            seen: Default::default(),
        }
    }
}
impl super::AppState {
    pub(crate) fn connection_observed(&self, route: &str, role: zvyaz_protocol::Role) {
        increment(&self.observation.counters.admitted, 1);
        if let Ok(mut seen) = self.observation.seen.lock() {
            let key = (route.to_owned(), role);
            if seen.0.contains(&key) {
                increment(&self.observation.counters.repeat_connections, 1);
            } else {
                if seen.0.len() >= 1024
                    && let Some(old) = seen.1.pop_front()
                {
                    seen.0.remove(&old);
                }
                seen.0.insert(key.clone());
                seen.1.push_back(key);
            }
        }
    }
    pub fn prometheus(&self) -> String {
        let c = &self.observation.counters;
        let load = |v: &AtomicU64| v.load(Ordering::Relaxed);
        let waiting = self
            .rooms
            .lock()
            .map(|rooms| {
                rooms
                    .keys()
                    .filter(|(route, role)| !rooms.contains_key(&(route.clone(), role.other())))
                    .count()
            })
            .unwrap_or(0);
        let mut output = format!(
            "# ORIUM Relay aggregate metrics; no identity labels\norium_relay_uptime_seconds {}\norium_relay_websocket_slots_in_use {}\norium_relay_waiting_peers {}\norium_relay_connections_total {}\norium_relay_transport_reconnections_observed_total {}\norium_relay_authorization_failures_total {}\norium_relay_received_bytes_total {}\norium_relay_sent_bytes_total {}\norium_relay_queue_full_observations_total {}\n",
            self.observation.started.elapsed().as_secs(),
            128 - self.slots.available_permits(),
            waiting,
            load(&c.admitted),
            load(&c.repeat_connections),
            load(&c.auth_failures),
            load(&c.incoming),
            load(&c.outgoing),
            load(&c.queue_full)
        );
        #[cfg(unix)]
        {
            let mut usage = std::mem::MaybeUninit::<libc::rusage>::zeroed();
            // SAFETY: public process resource query with correctly sized output.
            if unsafe { libc::getrusage(libc::RUSAGE_SELF, usage.as_mut_ptr()) } == 0 {
                let u = unsafe { usage.assume_init() };
                let seconds = u.ru_utime.tv_sec as f64
                    + u.ru_utime.tv_usec as f64 / 1e6
                    + u.ru_stime.tv_sec as f64
                    + u.ru_stime.tv_usec as f64 / 1e6;
                output.push_str(&format!("process_cpu_seconds_total {seconds}\n"));
            }
        }
        #[cfg(target_os = "linux")]
        {
            use std::io::Read;
            let mut value = String::new();
            if std::fs::File::open("/proc/self/statm")
                .and_then(|f| f.take(256).read_to_string(&mut value))
                .is_ok()
                && let Some(pages) = value
                    .split_whitespace()
                    .nth(1)
                    .and_then(|v| v.parse::<u64>().ok())
            {
                let size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
                if size > 0 {
                    output.push_str(&format!(
                        "process_resident_memory_bytes {}\n",
                        pages.saturating_mul(size as u64)
                    ));
                }
            }
        }
        output
    }
}
