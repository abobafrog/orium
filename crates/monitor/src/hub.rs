//! One unprivileged collector shared by local GUI, SSH clients and history.
//! Private UDS + same-eUID checks at both ends; no TCP/admin internet endpoint.
#[cfg(target_os = "linux")]
use crate::linux_portable::native::HubCollector as Collector;
#[cfg(target_os = "macos")]
use crate::macos::Collector;
use crate::{Snapshot, history::History};
use anyhow::{Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    io::{Read, Write},
    os::{
        fd::AsRawFd,
        unix::{
            fs::{FileTypeExt, MetadataExt, PermissionsExt},
            net::{UnixListener, UnixStream},
        },
    },
    path::PathBuf,
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    Live,
    Home,
    Weak,
    Emergency,
    Record,
    Alerts,
    Clear,
}
impl Mode {
    pub fn interval(self) -> Duration {
        Duration::from_secs(match self {
            Self::Live => 2,
            Self::Home => 8,
            Self::Weak => 15,
            Self::Emergency => 60,
            Self::Record | Self::Alerts | Self::Clear => 30,
        })
    }
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    version: u8,
    mode: Mode,
    #[serde(default)]
    delta: bool,
}
struct State {
    leases: BTreeMap<usize, Mode>,
    latest: Option<Snapshot>,
    sequence: u64,
    stopped: bool,
    clear_requested: u64,
    clear_completed: u64,
    clear_ok: bool,
}
struct Shared {
    state: Mutex<State>,
    changed: Condvar,
}
fn uid() -> u32 {
    unsafe { libc::geteuid() }
}
pub fn directory() -> Result<PathBuf> {
    let home =
        PathBuf::from(std::env::var_os("HOME").ok_or_else(|| anyhow::anyhow!("home missing"))?);
    #[cfg(target_os = "macos")]
    let directory = home.join("Library/Application Support/ORIUM/Monitor");
    #[cfg(target_os = "linux")]
    let directory = home.join(".local/share/orium-host/monitor");
    std::fs::create_dir_all(&directory)?;
    let metadata = std::fs::symlink_metadata(&directory)?;
    ensure!(
        metadata.is_dir() && !metadata.file_type().is_symlink() && metadata.uid() == uid(),
        "private monitor directory required"
    );
    std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o700))?;
    Ok(directory)
}
pub fn socket_path() -> Result<PathBuf> {
    let home =
        PathBuf::from(std::env::var_os("HOME").ok_or_else(|| anyhow::anyhow!("home missing"))?);
    let metadata = home.metadata()?;
    let directory = {
        #[cfg(target_os = "linux")]
        {
            let runtime = PathBuf::from(format!("/run/user/{}", uid()));
            match std::fs::symlink_metadata(&runtime) {
                Ok(info) => {
                    ensure!(
                        info.is_dir()
                            && !info.file_type().is_symlink()
                            && info.uid() == uid()
                            && info.mode() & 0o077 == 0,
                        "unsafe user runtime directory"
                    );
                    runtime.join("orium-monitor")
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                    PathBuf::from(format!("/tmp/orium-monitor-{}", uid()))
                }
                Err(error) => return Err(error.into()),
            }
        }
        #[cfg(not(target_os = "linux"))]
        {
            PathBuf::from(format!("/tmp/orium-monitor-{}", uid()))
        }
    };
    match std::fs::create_dir(&directory) {
        Ok(()) => std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o700))?,
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(e) => return Err(e.into()),
    }
    let info = std::fs::symlink_metadata(&directory)?;
    ensure!(
        info.is_dir()
            && !info.file_type().is_symlink()
            && info.uid() == uid()
            && info.mode() & 0o077 == 0,
        "unsafe monitor socket directory"
    );
    Ok(directory.join(format!("{}-{}.sock", metadata.dev(), metadata.ino())))
}
fn same_user(stream: &UnixStream) -> Result<()> {
    #[cfg(target_os = "macos")]
    {
        let (mut user, mut group) = (0, 0);
        // SAFETY: live socket and correctly sized output IDs.
        ensure!(
            unsafe { libc::getpeereid(stream.as_raw_fd(), &mut user, &mut group) } == 0
                && user == uid(),
            "monitor peer identity refused"
        );
    }
    #[cfg(target_os = "linux")]
    {
        let mut credentials = std::mem::MaybeUninit::<libc::ucred>::uninit();
        let mut size = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
        // SAFETY: live Unix socket, valid SO_PEERCRED output allocation/length.
        ensure!(
            unsafe {
                libc::getsockopt(
                    stream.as_raw_fd(),
                    libc::SOL_SOCKET,
                    libc::SO_PEERCRED,
                    credentials.as_mut_ptr().cast(),
                    &mut size,
                )
            } == 0
                && size as usize == std::mem::size_of::<libc::ucred>(),
            "monitor credentials unavailable"
        );
        // SAFETY: successful getsockopt initialized the validated-size output.
        ensure!(
            unsafe { credentials.assume_init() }.uid == uid(),
            "monitor peer identity refused"
        );
    }
    Ok(())
}

struct SocketFile {
    path: PathBuf,
    inode: u64,
}
impl Drop for SocketFile {
    fn drop(&mut self) {
        if std::fs::symlink_metadata(&self.path)
            .is_ok_and(|m| m.ino() == self.inode && m.file_type().is_socket())
        {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}
struct Lease {
    shared: Arc<Shared>,
    id: usize,
    slots: Arc<AtomicUsize>,
    sockets: Arc<Mutex<BTreeMap<usize, UnixStream>>>,
}
impl Drop for Lease {
    fn drop(&mut self) {
        if let Ok(mut state) = self.shared.state.lock() {
            state.leases.remove(&self.id);
            self.shared.changed.notify_all();
        }
        if let Ok(mut sockets) = self.sockets.lock() {
            sockets.remove(&self.id);
        }
        self.slots.fetch_sub(1, Ordering::Relaxed);
    }
}
fn now() -> Result<u64> {
    Ok(SystemTime::now()
        .duration_since(UNIX_EPOCH)?
        .as_millis()
        .try_into()?)
}
fn collect(shared: Arc<Shared>) -> Result<()> {
    let mut collector = Collector::new()?;
    let path = directory()?.join("history.sqlite");
    let mut history: Option<History> = None;
    let mut batch = Vec::with_capacity(4);
    let started = Instant::now();
    let mut samples = 0;
    let mut engine = crate::alerts::Engine::default();
    let mut alert_leases = Vec::new();
    let mut storage_healthy = true;
    let mut rules_healthy = true;
    let mut last_write_sample: Option<Instant> = None;
    let mut last_sample: Option<Instant> = None;
    let mut was_recording = false;
    loop {
        let mut state = shared
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
        if state.clear_requested > state.clear_completed {
            let generation = state.clear_requested;
            drop(state);
            batch.clear();
            if history.is_none() {
                match History::open(&path) {
                    Ok(store) => history = Some(store),
                    Err(_) => storage_healthy = false,
                }
            }
            let ok = history
                .as_mut()
                .is_some_and(|history| history.clear().is_ok());
            storage_healthy &= ok;
            last_write_sample = None;
            state = shared
                .state
                .lock()
                .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
            state.clear_completed = generation;
            state.clear_ok = ok;
            shared.changed.notify_all();
            continue;
        }
        let record = state.leases.values().any(|mode| *mode == Mode::Record);
        if record && !was_recording {
            // A new history lease must get its first real sample immediately,
            // even after the last interactive subscriber has left.
            last_sample = None;
            last_write_sample = None;
        }
        was_recording = record;
        let alerts = state.leases.values().any(|mode| *mode == Mode::Alerts);
        let next_alert_leases: Vec<_> = state
            .leases
            .iter()
            .filter_map(|(id, mode)| (*mode == Mode::Alerts).then_some(*id))
            .collect();
        if next_alert_leases != alert_leases {
            engine = crate::alerts::Engine::default();
            alert_leases = next_alert_leases;
        }
        if !record && !batch.is_empty() {
            drop(state);
            if let Some(h) = history.as_mut()
                && h.append(&batch, now()?).is_err()
            {
                storage_healthy = false;
            }
            batch.clear();
            if !alerts {
                history = None;
            }
            continue;
        }
        if state.stopped {
            break;
        }
        let interval = state.leases.values().map(|mode| mode.interval()).min();
        let Some(interval) = interval else {
            drop(
                shared
                    .changed
                    .wait(state)
                    .map_err(|_| anyhow::anyhow!("monitor wait failed"))?,
            );
            continue;
        };
        let remaining = last_sample.and_then(|last| interval.checked_sub(last.elapsed()));
        if let Some(remaining) = remaining {
            drop(
                shared
                    .changed
                    .wait_timeout(state, remaining)
                    .map_err(|_| anyhow::anyhow!("monitor wait failed"))?,
            );
            continue;
        }
        let essential = state.leases.values().all(|m| matches!(m, Mode::Emergency));
        drop(state);
        let mut sample = collector.sample_scoped(essential)?;
        last_sample = Some(Instant::now());
        if essential {
            if let Some(linux) = &mut sample.linux {
                linux.essential();
            }
            sample.network = None;
            sample.disk_io = None;
            sample.volumes = None;
            sample.battery = None;
            sample.root_disk = None;
        }
        if record && last_write_sample.is_none_or(|last| last.elapsed() >= Duration::from_secs(30))
        {
            if history.is_none() {
                match History::open(&path) {
                    Ok(store) => history = Some(store),
                    Err(_) => storage_healthy = false,
                }
            }
            batch.push(sample.clone());
            last_write_sample = Some(Instant::now());
            if batch.len() == 4 {
                if let Some(history) = history.as_mut()
                    && history.append(&batch, now()?).is_err()
                {
                    storage_healthy = false;
                }
                batch.clear();
            }
        }
        if alerts {
            match read_rules() {
                Ok(rules) => {
                    rules_healthy = true;
                    let events = engine.evaluate(
                        &rules,
                        &crate::series::values(&sample)?,
                        started.elapsed().as_millis().try_into()?,
                        sample.timestamp_ms,
                    )?;
                    if !events.is_empty() {
                        if history.is_none() {
                            match History::open(&path) {
                                Ok(store) => history = Some(store),
                                Err(_) => storage_healthy = false,
                            }
                        }
                        if let Some(history) = history.as_mut()
                            && history.append_events(&events, sample.timestamp_ms).is_err()
                        {
                            storage_healthy = false;
                        }
                    }
                }
                Err(_) => rules_healthy = false,
            }
        }
        samples += 1;
        state = shared
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
        sample.hub_resources = Some(crate::HubResources {
            subscribers: state.leases.len() as u32,
            sample_count: samples,
            uptime_ms: started.elapsed().as_millis().try_into()?,
            pending_history_samples: batch.len() as u32,
            history_database_bytes: std::fs::metadata(&path).ok().map(|m| m.len()),
            storage_healthy,
            rules_healthy,
        });
        state.latest = Some(sample);
        state.sequence = state.sequence.wrapping_add(1);
    }
    if let Some(history) = history.as_mut() {
        history.append(&batch, now()?)?;
    }
    Ok(())
}
fn frame(stream: &mut UnixStream) -> Result<Vec<u8>> {
    let mut result = Vec::new();
    let mut byte = [0];
    loop {
        ensure!(result.len() < 1024, "monitor request too large");
        stream.read_exact(&mut byte)?;
        if byte[0] == b'\n' {
            return Ok(result);
        }
        result.push(byte[0]);
    }
}
// Darwin inherits O_NONBLOCK from the listening socket. These bounded worker
// threads use blocking reads with deadlines; a timeout alone does not clear it.
fn configure_stream(stream: &UnixStream) -> Result<()> {
    same_user(stream)?;
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(Duration::from_secs(2)))?;
    stream.set_write_timeout(Some(Duration::from_secs(1)))?;
    Ok(())
}
fn connection(mut stream: UnixStream, lease: Lease) -> Result<()> {
    configure_stream(&stream)?;
    let mut request: Request = serde_json::from_slice(&frame(&mut stream)?)?;
    ensure!(request.version == 1, "monitor version refused");
    if request.mode == Mode::Clear {
        let mut state = lease
            .shared
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
        state.clear_requested = state
            .clear_requested
            .checked_add(1)
            .ok_or_else(|| anyhow::anyhow!("clear generation exhausted"))?;
        let generation = state.clear_requested;
        lease.shared.changed.notify_all();
        let deadline = Instant::now() + Duration::from_secs(3);
        while state.clear_completed < generation {
            let remaining = deadline
                .checked_duration_since(Instant::now())
                .ok_or_else(|| anyhow::anyhow!("clear timed out"))?;
            state = lease
                .shared
                .changed
                .wait_timeout(state, remaining)
                .map_err(|_| anyhow::anyhow!("clear failed"))?
                .0;
        }
        let ok = state.clear_ok;
        drop(state);
        stream.write_all(if ok {
            b"{\"success\":true}\n"
        } else {
            b"{\"success\":false}\n"
        })?;
        return Ok(());
    }
    {
        let mut state = lease
            .shared
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
        state.leases.insert(lease.id, request.mode);
        lease.shared.changed.notify_all();
    }
    let mut sequence = u64::MAX;
    let mut encoder = crate::wire::Encoder::default();
    loop {
        let value = {
            let state = lease
                .shared
                .state
                .lock()
                .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
            if state.stopped {
                return Ok(());
            }
            if matches!(request.mode, Mode::Record | Mode::Alerts) {
                Some(b"{\"recording\":true}".to_vec())
            } else if state.sequence != sequence {
                if state.latest.is_some() {
                    sequence = state.sequence;
                }
                state
                    .latest
                    .as_ref()
                    .map(|sample| {
                        let mut essential;
                        let sample = if request.mode == Mode::Emergency {
                            essential = sample.clone();
                            if let Some(linux) = &mut essential.linux {
                                linux.essential();
                            }
                            essential.network = None;
                            essential.volumes = None;
                            essential.disk_io = None;
                            essential.battery = None;
                            essential.root_disk = None;
                            &essential
                        } else {
                            sample
                        };
                        if request.delta {
                            encoder.encode(state.sequence, sample)
                        } else {
                            Ok(serde_json::to_vec(sample)?)
                        }
                    })
                    .transpose()?
            } else {
                None
            }
        };
        if let Some(mut value) = value {
            ensure!(value.len() <= 32 * 1024, "monitor frame too large");
            value.push(b'\n');
            stream.write_all(&value)?;
        }
        // poll sleeps until client EOF or its requested transmission interval.
        let mut poll = libc::pollfd {
            fd: stream.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let result = unsafe {
            libc::poll(
                &mut poll,
                1,
                if sequence == u64::MAX && !matches!(request.mode, Mode::Record | Mode::Alerts) {
                    20
                } else {
                    request.mode.interval().as_millis() as i32
                },
            )
        };
        if result < 0 {
            bail!("monitor poll failed");
        }
        if result > 0 {
            let next = match frame(&mut stream)
                .ok()
                .and_then(|bytes| serde_json::from_slice::<Request>(&bytes).ok())
            {
                Some(next) => next,
                None => return Ok(()),
            };
            ensure!(
                next.version == 1
                    && next.delta == request.delta
                    && matches!(
                        next.mode,
                        Mode::Live | Mode::Home | Mode::Weak | Mode::Emergency
                    )
                    && matches!(
                        request.mode,
                        Mode::Live | Mode::Home | Mode::Weak | Mode::Emergency
                    ),
                "subscription change refused"
            );
            request = next;
            let mut state = lease
                .shared
                .state
                .lock()
                .map_err(|_| anyhow::anyhow!("monitor state unavailable"))?;
            state.leases.insert(lease.id, request.mode);
            lease.shared.changed.notify_all();
        }
    }
}
pub fn serve() -> Result<()> {
    let path = socket_path()?;
    if let Ok(metadata) = std::fs::symlink_metadata(&path) {
        ensure!(
            metadata.file_type().is_socket() && metadata.uid() == uid(),
            "unsafe existing monitor endpoint"
        );
        let deadline = Instant::now() + Duration::from_secs(3);
        while UnixStream::connect(&path).is_ok() {
            ensure!(Instant::now() < deadline, "monitor already running");
            thread::sleep(Duration::from_millis(40));
        }
        std::fs::remove_file(&path)?;
    }
    let listener = UnixListener::bind(&path)?;
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    let _file = SocketFile {
        path: path.clone(),
        inode: std::fs::symlink_metadata(&path)?.ino(),
    };
    listener.set_nonblocking(true)?;
    let shared = Arc::new(Shared {
        state: Mutex::new(State {
            leases: BTreeMap::new(),
            latest: None,
            sequence: 0,
            stopped: false,
            clear_requested: 0,
            clear_completed: 0,
            clear_ok: true,
        }),
        changed: Condvar::new(),
    });
    let backend = shared.clone();
    let notify = path.clone();
    let collector = thread::spawn(move || {
        let result = collect(backend);
        let _ = UnixStream::connect(notify);
        result
    });
    let slots = Arc::new(AtomicUsize::new(0));
    let mut id = 0;
    let sockets = Arc::new(Mutex::new(BTreeMap::<usize, UnixStream>::new()));
    loop {
        if collector.is_finished() {
            break;
        }
        let mut poll = [
            libc::pollfd {
                fd: listener.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: 0,
                events: libc::POLLIN,
                revents: 0,
            },
        ];
        // Both listener and parent pipe are event-driven. No idle polling timer.
        if unsafe { libc::poll(poll.as_mut_ptr(), 2, -1) } < 0 {
            break;
        }
        if poll[1].revents != 0 {
            let mut byte = [0];
            if std::io::stdin().read(&mut byte).unwrap_or(0) == 0 {
                break;
            }
        }
        if poll[0].revents != 0
            && let Ok((stream, _)) = listener.accept()
        {
            if slots.load(Ordering::Relaxed) >= 8 {
                continue;
            }
            slots.fetch_add(1, Ordering::Relaxed);
            id += 1;
            if let Ok(clone) = stream.try_clone() {
                sockets.lock().unwrap().insert(id, clone);
            }
            let lease = Lease {
                shared: shared.clone(),
                id,
                slots: slots.clone(),
                sockets: sockets.clone(),
            };
            thread::spawn(move || {
                let _ = connection(stream, lease);
            });
        }
        if collector.is_finished() {
            break;
        }
    }
    {
        let mut state = shared
            .state
            .lock()
            .map_err(|_| anyhow::anyhow!("monitor shutdown failed"))?;
        state.stopped = true;
        shared.changed.notify_all();
    }
    for socket in sockets.lock().unwrap().values() {
        let _ = socket.shutdown(std::net::Shutdown::Both);
    }
    collector
        .join()
        .map_err(|_| anyhow::anyhow!("collector failed"))??;
    Ok(())
}
pub fn proxy(mode: Mode, delta: bool) -> Result<()> {
    let path = socket_path()?;
    let deadline = Instant::now() + Duration::from_secs(2);
    let mut socket = loop {
        match UnixStream::connect(&path) {
            Ok(socket) => break socket,
            Err(error) => {
                if Instant::now() >= deadline {
                    return Err(error.into());
                }
                std::thread::sleep(Duration::from_millis(40));
            }
        }
    };
    same_user(&socket)?;
    socket.set_write_timeout(Some(Duration::from_secs(1)))?;
    let mut request = serde_json::to_vec(&Request {
        version: 1,
        mode,
        delta,
    })?;
    request.push(b'\n');
    socket.write_all(&request)?;
    let mut cancel = socket.try_clone()?;
    thread::spawn(move || {
        let mut line = Vec::new();
        let mut byte = [0];
        while std::io::stdin().read(&mut byte).is_ok_and(|n| n > 0) {
            if byte[0] == b'\n' {
                let update = serde_json::from_slice::<Request>(&line);
                if let Ok(update) = update
                    && update.version == 1
                    && update.delta == delta
                    && matches!(
                        update.mode,
                        Mode::Live | Mode::Home | Mode::Weak | Mode::Emergency
                    )
                {
                    line.push(b'\n');
                    if cancel.write_all(&line).is_err() {
                        break;
                    }
                } else {
                    break;
                }
                line.clear();
            } else {
                if line.len() >= 1024 {
                    break;
                }
                line.push(byte[0]);
            }
        }
        let _ = cancel.shutdown(std::net::Shutdown::Both);
    });
    let mut buffer = [0; 4096];
    let mut line = Vec::with_capacity(4096);
    let mut output = std::io::stdout().lock();
    loop {
        let count = socket.read(&mut buffer)?;
        if count == 0 {
            break;
        }
        for byte in &buffer[..count] {
            ensure!(line.len() <= 32 * 1024, "monitor frame overflow");
            if *byte == b'\n' {
                if !matches!(mode, Mode::Record | Mode::Alerts) {
                    if !delta {
                        let snapshot: Snapshot = serde_json::from_slice(&line)?;
                        snapshot.validate()?;
                    }
                    output.write_all(&line)?;
                    output.write_all(b"\n")?;
                    output.flush()?;
                }
                line.clear();
            } else {
                line.push(*byte);
            }
        }
    }
    Ok(())
}

fn read_rules() -> Result<crate::alerts::Rules> {
    use std::os::unix::fs::OpenOptionsExt;
    let path = directory()?.join("rules.json");
    let metadata = std::fs::symlink_metadata(&path)?;
    ensure!(
        metadata.is_file()
            && !metadata.file_type().is_symlink()
            && metadata.uid() == uid()
            && metadata.mode() & 0o077 == 0
            && metadata.len() <= 16384,
        "private bounded rules required"
    );
    let mut bytes = Vec::new();
    std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path)?
        .take(16385)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= 16384, "rules too large");
    let rules: crate::alerts::Rules = serde_json::from_slice(&bytes)?;
    rules.validate()?;
    Ok(rules)
}

pub fn clear_history() -> Result<()> {
    let path = socket_path()?;
    if let Ok(mut socket) = UnixStream::connect(&path) {
        same_user(&socket)?;
        socket.set_read_timeout(Some(Duration::from_secs(4)))?;
        socket.set_write_timeout(Some(Duration::from_secs(1)))?;
        let mut request = serde_json::to_vec(&Request {
            version: 1,
            mode: Mode::Clear,
            delta: false,
        })?;
        request.push(b'\n');
        socket.write_all(&request)?;
        let mut bytes = Vec::new();
        socket.take(1024).read_to_end(&mut bytes)?;
        let reply: serde_json::Value = serde_json::from_slice(&bytes)?;
        ensure!(
            reply.get("success").and_then(serde_json::Value::as_bool) == Some(true),
            "clear not acknowledged"
        );
        return Ok(());
    }
    History::open(&directory()?.join("history.sqlite"))?.clear()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn accepted_nonblocking_socket_waits_for_the_bounded_request() -> Result<()> {
        let directory = tempfile::tempdir()?;
        let path = directory.path().join("listener.sock");
        let listener = UnixListener::bind(&path)?;
        listener.set_nonblocking(true)?;
        let mut client = UnixStream::connect(&path)?;
        let (mut accepted, _) = listener.accept()?;
        // Force inherited Darwin behaviour, making this regression portable.
        accepted.set_nonblocking(true)?;
        configure_stream(&accepted)?;
        let writer = thread::spawn(move || {
            thread::sleep(Duration::from_millis(40));
            client.write_all(b"{\"version\":1,\"mode\":\"live\"}\n")
        });
        let request: Request = serde_json::from_slice(&frame(&mut accepted)?)?;
        writer.join().expect("fixture writer failed")?;
        ensure!(
            request.version == 1 && request.mode == Mode::Live,
            "delayed request lost"
        );
        Ok(())
    }
}
