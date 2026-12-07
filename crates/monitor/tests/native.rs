#![cfg(all(target_os = "macos", feature = "collector", feature = "store"))]
use anyhow::{Result, ensure};
use std::{
    os::unix::fs::MetadataExt,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};
struct Process(Child);
impl Drop for Process {
    fn drop(&mut self) {
        drop(self.0.stdin.take());
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
fn stop(child: &mut Child) -> Result<()> {
    drop(child.stdin.take());
    let deadline = Instant::now() + Duration::from_secs(4);
    loop {
        if child.try_wait()?.is_some() {
            break;
        }
        if Instant::now() > deadline {
            let _ = child.kill();
            anyhow::bail!("monitor survived parent EOF");
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    Ok(())
}
// A socket filename can exist before listen() or belong to an unreaped stale
// fixture. Wait for the actual newly spawned collector, never just the path.
fn ready_socket(path: &str, process: &mut Child) -> Result<std::os::unix::net::UnixStream> {
    use std::{os::fd::AsRawFd, os::unix::net::UnixStream};
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(status) = process.try_wait()? {
            anyhow::bail!("fixture collector exited before ready: {status}");
        }
        if let Ok(stream) = UnixStream::connect(path) {
            let mut pid: libc::pid_t = 0;
            let mut size = std::mem::size_of::<libc::pid_t>() as libc::socklen_t;
            // SAFETY: connected Unix fd and correctly sized writable PID output.
            if unsafe {
                libc::getsockopt(
                    stream.as_raw_fd(),
                    libc::SOL_LOCAL,
                    libc::LOCAL_PEERPID,
                    (&mut pid as *mut libc::pid_t).cast(),
                    &mut size,
                )
            } == 0
                && pid == process.id() as libc::pid_t
            {
                return Ok(stream);
            }
        }
        ensure!(
            Instant::now() < deadline,
            "fixture collector did not become ready"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn shared_native_stream_history_and_parent_eof() -> Result<()> {
    for mode in ["stream", "record"] {
        let home = tempfile::tempdir()?;
        let error_path = home.path().join("collector-stderr.log");
        let error_file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&error_path)?;
        let mut hub = Process(
            Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
                .arg("serve")
                .env("HOME", home.path())
                .stdin(Stdio::piped())
                .stderr(error_file)
                .spawn()?,
        );
        let metadata = home.path().metadata()?;
        let socket = format!(
            "/tmp/orium-monitor-{}/{}-{}.sock",
            unsafe { libc::geteuid() },
            metadata.dev(),
            metadata.ino()
        );
        let deadline = Instant::now() + Duration::from_secs(3);
        while !std::path::Path::new(&socket).exists() {
            ensure!(
                Instant::now() < deadline,
                "shared collector failed to start"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
        drop(ready_socket(&socket, &mut hub.0)?);
        let mut child = Process(
            Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
                .arg(mode)
                .env("HOME", home.path())
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()?,
        );
        // Wait for observed samples instead of assuming collection plus process
        // scheduling fits inside 400 ms on a machine running concurrent builds.
        let reader = if mode == "stream" {
            let stdout = child.0.stdout.take().unwrap();
            let (sender, receiver) = std::sync::mpsc::channel();
            let reader = std::thread::spawn(move || -> Result<String> {
                use std::io::BufRead;
                let mut output = String::new();
                for line in std::io::BufReader::new(stdout).lines() {
                    let line = line?;
                    ensure!(line.len() <= 32768, "oversized native frame");
                    ensure!(
                        output.len() + line.len() < 262144,
                        "unbounded native output"
                    );
                    output.push_str(&line);
                    output.push('\n');
                    let _ = sender.send(());
                }
                Ok(output)
            });
            for _ in 0..2 {
                if let Err(error) = receiver.recv_timeout(Duration::from_secs(12)) {
                    let child_status = child.0.try_wait()?;
                    let collector_status = hub.0.try_wait()?;
                    use std::io::Read;
                    let mut details = String::new();
                    std::fs::File::open(&error_path)?
                        .take(4096)
                        .read_to_string(&mut details)?;
                    anyhow::bail!(
                        "native sample {error}; proxy={child_status:?}; collector={collector_status:?}; collector error={details}"
                    );
                }
            }
            Some(reader)
        } else {
            std::thread::sleep(Duration::from_millis(2400));
            None
        };
        stop(&mut child.0)?;
        let mut output = String::new();
        use std::io::Read;
        if let Some(reader) = reader {
            output = reader.join().expect("native reader panicked")?;
        } else {
            child.0.stdout.take().unwrap().read_to_string(&mut output)?;
        }
        ensure!(child.0.wait()?.success(), "proxy failed");
        stop(&mut hub.0)?;
        ensure!(hub.0.wait()?.success(), "collector failed");
        ensure!(
            !std::path::Path::new(&socket).exists(),
            "stale private socket"
        );
        let path = home
            .path()
            .join("Library/Application Support/ORIUM/Monitor/history.sqlite");
        if mode == "stream" {
            let points = output
                .lines()
                .map(serde_json::from_str::<orium_monitor::Snapshot>)
                .collect::<Result<Vec<_>, _>>()?;
            ensure!(
                points.len() >= 2 && points.iter().any(|p| p.cpu.is_some()),
                "native stream missing samples"
            );
            for point in points {
                point.validate()?;
                ensure!(
                    point.collector_resources.unwrap().pid == hub.0.id(),
                    "a second collector was spawned"
                );
            }
            ensure!(!path.exists(), "stream silently enabled history");
        } else {
            ensure!(
                path.metadata()?.mode() & 0o777 == 0o600,
                "history permissions"
            );
            let history = orium_monitor::history::History::open(&path)?;
            ensure!(
                history.range(0, u64::MAX / 2, 100)?.len() == 1,
                "partial batch missing"
            );
        }
    }
    Ok(())
}

#[test]
fn concurrent_consumers_share_pid_and_clear_cannot_replay_pending_batch() -> Result<()> {
    let home = tempfile::tempdir()?;
    let mut hub = Process(
        Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
            .arg("serve")
            .env("HOME", home.path())
            .stdin(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?,
    );
    let metadata = home.path().metadata()?;
    let socket = format!(
        "/tmp/orium-monitor-{}/{}-{}.sock",
        unsafe { libc::geteuid() },
        metadata.dev(),
        metadata.ino()
    );
    let deadline = Instant::now() + Duration::from_secs(3);
    while !std::path::Path::new(&socket).exists() {
        ensure!(Instant::now() < deadline, "hub startup");
        std::thread::sleep(Duration::from_millis(10));
    }
    drop(ready_socket(&socket, &mut hub.0)?);
    let spawn = |mode| -> Result<Process> {
        Ok(Process(
            Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
                .arg(mode)
                .env("HOME", home.path())
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()?,
        ))
    };
    let mut record = spawn("record")?;
    let mut first = spawn("stream")?;
    let mut second = spawn("stream")?;
    // Observe real frames before clearing instead of assuming process startup
    // and Mach collection complete within a fixed sleep during parallel builds.
    let mut readers = Vec::new();
    for child in [&mut first, &mut second] {
        let stdout = child.0.stdout.take().unwrap();
        let (ready, received) = std::sync::mpsc::sync_channel(2);
        let reader = std::thread::spawn(move || -> Result<Vec<orium_monitor::Snapshot>> {
            use std::io::BufRead;
            let mut points = Vec::new();
            for line in std::io::BufReader::new(stdout).lines() {
                let line = line?;
                ensure!(line.len() <= 32768, "oversized sample");
                ensure!(
                    points.len() < 16,
                    "test output exceeded bounded observation window"
                );
                points.push(serde_json::from_str(&line)?);
                let _ = ready.try_send(());
            }
            Ok(points)
        });
        readers.push((received, reader));
    }
    for (received, _) in &readers {
        for _ in 0..2 {
            received.recv_timeout(Duration::from_secs(12))?;
        }
    }
    let cleared = Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
        .arg("clear")
        .env("HOME", home.path())
        .output()?;
    ensure!(cleared.status.success(), "clear not acknowledged");
    stop(&mut record.0)?;
    let mut timestamps = Vec::new();
    for (child, (_, reader)) in [&mut first, &mut second].into_iter().zip(readers) {
        stop(&mut child.0)?;
        let points = reader
            .join()
            .map_err(|_| anyhow::anyhow!("sample reader failed"))??;
        ensure!(!points.is_empty(), "consumer missing shared sample");
        let mut seen = std::collections::BTreeSet::new();
        for point in points {
            ensure!(
                point.collector_resources.unwrap().pid == hub.0.id(),
                "duplicate collector"
            );
            seen.insert(point.timestamp_ms);
        }
        timestamps.push(seen);
    }
    ensure!(
        timestamps[0].intersection(&timestamps[1]).next().is_some(),
        "consumers did not receive the same collection"
    );
    stop(&mut hub.0)?;
    let history = orium_monitor::history::History::open(
        &home
            .path()
            .join("Library/Application Support/ORIUM/Monitor/history.sqlite"),
    )?;
    ensure!(
        history.range(0, u64::MAX / 2, 128)?.is_empty(),
        "old pending batch reappeared after clear"
    );
    ensure!(
        history
            .metric_series("memory.total_bytes", 0, u64::MAX / 2, 128)?
            .is_empty(),
        "extended history reappeared after clear"
    );
    Ok(())
}

#[test]
fn live_delta_subscription_and_real_alert_event() -> Result<()> {
    use std::{
        io::{BufRead, Write},
        os::unix::fs::OpenOptionsExt,
    };
    let home = tempfile::tempdir()?;
    let directory = home
        .path()
        .join("Library/Application Support/ORIUM/Monitor");
    std::fs::create_dir_all(&directory)?;
    let mut rules = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(directory.join("rules.json"))?;
    rules.write_all(br#"{"version":1,"rules":[{"id":"actual-ram","metric":"memory.total_bytes","direction":"above","threshold":0,"hysteresis":0,"duration_seconds":0,"cooldown_seconds":30,"recovery":true}]}"#)?;
    drop(rules);
    let mut hub = Process(
        Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
            .arg("serve")
            .env("HOME", home.path())
            .stdin(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?,
    );
    let metadata = home.path().metadata()?;
    let path = format!(
        "/tmp/orium-monitor-{}/{}-{}.sock",
        unsafe { libc::geteuid() },
        metadata.dev(),
        metadata.ino()
    );
    let deadline = Instant::now() + Duration::from_secs(5);
    while !std::path::Path::new(&path).exists() {
        ensure!(Instant::now() < deadline, "collector startup");
        std::thread::sleep(Duration::from_millis(10));
    }
    let mut stream = ready_socket(&path, &mut hub.0)?;
    stream.set_read_timeout(Some(Duration::from_secs(12)))?;
    stream.write_all(b"{\"version\":1,\"mode\":\"emergency\",\"delta\":true}\n")?;
    let mut reader = std::io::BufReader::new(stream.try_clone()?);
    let mut decoder = orium_monitor::wire::Decoder::default();
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let first = decoder.decode(line.trim_end().as_bytes())?;
    ensure!(
        first.memory.is_some()
            && first.network.is_none()
            && first.volumes.is_none()
            && first.root_disk.is_none(),
        "essential subscription collected optional groups"
    );
    stream.write_all(b"{\"version\":1,\"mode\":\"live\",\"delta\":true}\n")?;
    line.clear();
    reader.read_line(&mut line)?;
    let next = decoder.decode(line.trim_end().as_bytes())?;
    ensure!(
        next.timestamp_ms > first.timestamp_ms && next.network.is_some(),
        "live policy did not restore actual counters"
    );
    ensure!(
        serde_json::from_str::<serde_json::Value>(&line)?["base"].is_number(),
        "policy change reopened stream instead of applying delta"
    );
    let mut alert = Process(
        Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
            .arg("alerts")
            .env("HOME", home.path())
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .spawn()?,
    );
    let deadline = Instant::now() + Duration::from_secs(12);
    loop {
        let output = Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
            .arg("events")
            .env("HOME", home.path())
            .output()?;
        if output.status.success() {
            let events: Vec<orium_monitor::alerts::Event> = serde_json::from_slice(&output.stdout)?;
            if events
                .iter()
                .any(|e| e.rule_id == "actual-ram" && e.value > 0.0 && e.state == "triggered")
            {
                break;
            }
        }
        ensure!(
            Instant::now() < deadline,
            "real RAM rule event not persisted"
        );
        std::thread::sleep(Duration::from_millis(100));
    }
    stop(&mut alert.0)?;
    stream.shutdown(std::net::Shutdown::Both)?;
    stop(&mut hub.0)?;
    ensure!(
        !std::path::Path::new(&path).exists(),
        "subscription endpoint survived parent EOF"
    );
    Ok(())
}

#[test]
fn host_installation_identity_is_stable_private_and_never_repaired_by_rotation() -> Result<()> {
    let home = tempfile::tempdir()?;
    let query = || {
        Command::new(env!("CARGO_BIN_EXE_orium-monitor"))
            .arg("capabilities")
            .env("HOME", home.path())
            .output()
    };
    let first = query()?;
    ensure!(first.status.success(), "host metadata unavailable");
    let first: zvyaz_protocol::device::HostInformation = serde_json::from_slice(&first.stdout)?;
    first.validate()?;
    let second = query()?;
    ensure!(second.status.success(), "second metadata request failed");
    let second: zvyaz_protocol::device::HostInformation = serde_json::from_slice(&second.stdout)?;
    ensure!(
        first.device_id == second.device_id && second.operating_system == "macos",
        "host identity was regenerated"
    );
    let path = home
        .path()
        .join("Library/Application Support/ORIUM/Monitor/host-device-id");
    ensure!(
        path.metadata()?.mode() & 0o777 == 0o600,
        "host identity file not private"
    );
    std::fs::write(&path, [b'g'; 32])?;
    ensure!(
        !query()?.status.success(),
        "corrupt identity silently rotated"
    );
    ensure!(
        std::fs::read(&path)? == vec![b'g'; 32],
        "existing identity overwritten"
    );
    Ok(())
}
