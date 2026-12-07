use anyhow::{Result, bail};
#[cfg(target_os = "macos")]
fn run() -> Result<()> {
    use orium_monitor::{history::History, macos::Collector};
    use std::{
        io::{self, Read, Write},
        sync::mpsc,
        time::{Duration, SystemTime, UNIX_EPOCH},
    };
    let args: Vec<String> = std::env::args().skip(1).collect();
    let command = args.first().map(String::as_str).unwrap_or("");
    if command == "capabilities" && args.len() == 1 {
        println!(
            "{}",
            serde_json::to_string(&orium_monitor::host_information::read()?)?
        );
        return Ok(());
    }
    if command == "processes-memory" && args.len() == 1 {
        let inventory = orium_monitor::macos::processes::memory_inventory()?;
        println!("{}", serde_json::to_string(&inventory)?);
        return Ok(());
    }
    if command == "processes-page" && args.len() == 2 {
        let page = orium_monitor::macos::processes::page(args[1].parse()?)?;
        println!("{}", serde_json::to_string(&page)?);
        return Ok(());
    }
    if command == "processes" && args.len() == 1 {
        let inventory = orium_monitor::macos::processes::inventory()?;
        inventory.validate()?;
        println!("{}", serde_json::to_string(&inventory)?);
        return Ok(());
    }
    if args.len() == 1 {
        match command {
            "serve" => return orium_monitor::hub::serve(),
            "clear" => return orium_monitor::hub::clear_history(),
            "stream"
            | "stream-home"
            | "stream-emergency"
            | "stream-delta"
            | "record"
            | "alerts"
            | "stream-home-delta"
            | "stream-weak-delta"
            | "stream-emergency-delta" => {
                let mode = match command {
                    "stream-home" | "stream-home-delta" => orium_monitor::hub::Mode::Home,
                    "stream-emergency" | "stream-emergency-delta" => {
                        orium_monitor::hub::Mode::Emergency
                    }
                    "stream-weak-delta" => orium_monitor::hub::Mode::Weak,
                    "record" => orium_monitor::hub::Mode::Record,
                    "alerts" => orium_monitor::hub::Mode::Alerts,
                    _ => orium_monitor::hub::Mode::Live,
                };
                let _stdout_mode = if command != "record" {
                    Some(NonblockingStdout::new()?)
                } else {
                    None
                };
                return orium_monitor::hub::proxy(mode, command.ends_with("-delta"));
            }
            _ => {}
        }
    }
    if args.len() == 2
        && command.starts_with("series-")
        && ["hour", "day", "week", "month"].contains(&command.trim_start_matches("series-"))
    {
        let duration = match command {
            "series-hour" => 3600000,
            "series-day" => 86400000,
            "series-week" => 7 * 86400000,
            _ => 30 * 86400000,
        };
        let end: u64 = SystemTime::now()
            .duration_since(UNIX_EPOCH)?
            .as_millis()
            .try_into()?;
        let history = History::open(&orium_monitor::hub::directory()?.join("history.sqlite"))?;
        println!(
            "{}",
            serde_json::to_string(&history.metric_series(
                &args[1],
                end.saturating_sub(duration),
                end,
                128
            )?)?
        );
        return Ok(());
    }
    if args.len() == 1 && command == "events" {
        let history = History::open(&orium_monitor::hub::directory()?.join("history.sqlite"))?;
        println!("{}", serde_json::to_string(&history.events()?)?);
        return Ok(());
    }
    if args.len() == 3 && command == "terminate" {
        let result = orium_monitor::macos::control::terminate(args[1].parse()?, args[2].parse()?);
        println!(
            "{}",
            serde_json::json!({"success":result.is_ok(),"error_code":if result.is_err(){Some("policy_or_identity_refused")}else{None}})
        );
        return Ok(());
    }
    if args.len() == 1 && ["metrics-json", "metrics-csv"].contains(&command) {
        let history = History::open(&orium_monitor::hub::directory()?.join("history.sqlite"))?;
        let text = if command == "metrics-json" {
            serde_json::to_string(&history.export_metrics(5000)?)?
        } else {
            history.metrics_csv(5000)?
        };
        anyhow::ensure!(text.len() <= 2 * 1024 * 1024, "metric export too large");
        println!("{text}");
        return Ok(());
    }
    let directory = || -> Result<std::path::PathBuf> {
        let path = std::path::PathBuf::from(
            std::env::var_os("HOME").ok_or_else(|| anyhow::anyhow!("home unavailable"))?,
        )
        .join("Library/Application Support/ORIUM/Monitor");
        std::fs::create_dir_all(&path)?;
        use std::os::unix::fs::PermissionsExt;
        anyhow::ensure!(
            !path.symlink_metadata()?.file_type().is_symlink(),
            "monitor directory symlink refused"
        );
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700))?;
        Ok(path.join("history.sqlite"))
    };
    let now = || -> Result<u64> {
        Ok(SystemTime::now()
            .duration_since(UNIX_EPOCH)?
            .as_millis()
            .try_into()?)
    };
    if args.len() == 1
        && [
            "history-hour",
            "history-day",
            "history-week",
            "history-month",
        ]
        .contains(&command)
    {
        let duration = match command {
            "history-hour" => 3600000,
            "history-day" => 86400000,
            "history-week" => 7 * 86400000,
            _ => 30 * 86400000,
        };
        let end = now()?;
        let history = History::open(&directory()?)?;
        println!(
            "{}",
            serde_json::to_string(&history.series(end.saturating_sub(duration), end, 128)?)?
        );
        return Ok(());
    }
    if matches!(command, "history" | "csv" | "clear") && args.len() == 1 {
        let mut history = History::open(&directory()?)?;
        let end = now()?;
        let start = end.saturating_sub(30 * 86400000);
        if command == "clear" {
            history.clear()?;
        } else if command == "csv" {
            print!("{}", history.csv(start, end, 5000)?);
        } else {
            println!(
                "{}",
                serde_json::to_string(&history.range(start, end, 5000)?)?
            );
        }
        return Ok(());
    }
    if matches!(command, "snapshot" | "stream" | "record") && args.len() == 1 {
        let mut collector = Collector::new()?;
        let _ = collector.sample()?;
        std::thread::sleep(Duration::from_millis(500));
        if command == "snapshot" {
            println!("{}", serde_json::to_string(&collector.sample()?)?);
            return Ok(());
        }
        let (cancelled, stop) = mpsc::sync_channel::<()>(1);
        // Blocking parent pipe plus recv_timeout: no periodic cancellation wakeups.
        std::thread::spawn(move || {
            let mut byte = [0];
            while io::stdin().read(&mut byte).is_ok_and(|n| n > 0) {}
            let _ = cancelled.send(());
        });
        let mut history = if command == "record" {
            Some(History::open(&directory()?)?)
        } else {
            None
        };
        let mut batch = Vec::with_capacity(4);
        let interval = if history.is_some() {
            Duration::from_secs(30)
        } else {
            Duration::from_secs(2)
        };
        // A stalled parent/SSH pipe must not trap the collector in a blocking
        // write. On backpressure fail closed; the client may re-subscribe.
        let _stdout_mode = if command == "stream" {
            Some(NonblockingStdout::new()?)
        } else {
            None
        };
        let mut output = io::stdout().lock();
        loop {
            let sample = collector.sample()?;
            if let Some(history) = history.as_mut() {
                batch.push(sample);
                if batch.len() == 4 {
                    history.append(&batch, now()?)?;
                    batch.clear();
                }
            } else {
                serde_json::to_writer(&mut output, &sample)?;
                output.write_all(b"\n")?;
                output.flush()?;
            }
            if !matches!(
                stop.recv_timeout(interval),
                Err(mpsc::RecvTimeoutError::Timeout)
            ) {
                break;
            }
        }
        if let Some(history) = history.as_mut() {
            history.append(&batch, now()?)?;
        }
        return Ok(());
    }
    bail!("usage: orium-monitor snapshot|stream|record|history|csv|clear")
}
#[cfg(target_os = "linux")]
fn run() -> Result<()> {
    use orium_monitor::{history::History, hub};
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args == ["serve"] {
        return hub::serve();
    }
    if args.len() == 1 {
        let command = args[0].as_str();
        let mode = match command {
            "stream" | "stream-delta" => Some(hub::Mode::Live),
            "stream-home" | "stream-home-delta" => Some(hub::Mode::Home),
            "stream-weak-delta" => Some(hub::Mode::Weak),
            "stream-emergency" | "stream-emergency-delta" => Some(hub::Mode::Emergency),
            "record" => Some(hub::Mode::Record),
            "alerts" => Some(hub::Mode::Alerts),
            _ => None,
        };
        if let Some(mode) = mode {
            let _stdout = if command != "record" && command != "alerts" {
                Some(NonblockingStdout::new()?)
            } else {
                None
            };
            return hub::proxy(mode, command.ends_with("-delta"));
        }
        if command == "clear" {
            return hub::clear_history();
        }
        if command == "metrics-json" || command == "metrics-csv" {
            let history = History::open(&hub::directory()?.join("history.sqlite"))?;
            if command == "metrics-json" {
                println!("{}", serde_json::to_string(&history.export_metrics(5000)?)?)
            } else {
                print!("{}", history.metrics_csv(5000)?)
            };
            return Ok(());
        }
        if command == "probe" {
            let mut collector = orium_monitor::linux_portable::native::Collector::new()?;
            std::thread::sleep(std::time::Duration::from_millis(250));
            let bytes = serde_json::to_vec(&collector.sample()?)?;
            anyhow::ensure!(bytes.len() <= 32768, "native sample too large");
            use std::io::Write;
            let mut output = std::io::stdout().lock();
            output.write_all(&bytes)?;
            output.write_all(b"\n")?;
            return Ok(());
        }
    }
    if args.len() == 2
        && ["series-hour", "series-day", "series-week", "series-month"].contains(&args[0].as_str())
    {
        let duration = match args[0].as_str() {
            "series-hour" => 3600000,
            "series-day" => 86400000,
            "series-week" => 7 * 86400000,
            _ => 30 * 86400000,
        };
        let end: u64 = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_millis()
            .try_into()?;
        let history = History::open(&hub::directory()?.join("history.sqlite"))?;
        println!(
            "{}",
            serde_json::to_string(&history.metric_series(
                &args[1],
                end.saturating_sub(duration),
                end,
                128
            )?)?
        );
        return Ok(());
    }
    bail!(
        "usage: orium-monitor serve|stream-delta|record|series-hour KEY|metrics-json|metrics-csv|clear|probe"
    )
}
#[cfg(not(any(target_os = "macos", target_os = "linux")))]
fn run() -> Result<()> {
    bail!("native collection unavailable on this platform")
}
fn main() -> Result<()> {
    run()
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
struct NonblockingStdout(i32);
#[cfg(any(target_os = "macos", target_os = "linux"))]
impl NonblockingStdout {
    fn new() -> Result<Self> {
        // SAFETY: fd1 is this process's inherited stdout. Refuse terminal use;
        // never change a shared interactive terminal's file status flags.
        anyhow::ensure!(
            unsafe { libc::isatty(1) } == 0,
            "stream requires a pipe; use snapshot in a terminal"
        );
        let flags = unsafe { libc::fcntl(1, libc::F_GETFL) };
        anyhow::ensure!(
            flags >= 0 && unsafe { libc::fcntl(1, libc::F_SETFL, flags | libc::O_NONBLOCK) } == 0,
            "stdout mode unavailable"
        );
        Ok(Self(flags))
    }
}
#[cfg(any(target_os = "macos", target_os = "linux"))]
impl Drop for NonblockingStdout {
    fn drop(&mut self) {
        // SAFETY: restore only the original flags of our inherited stdout.
        unsafe {
            libc::fcntl(1, libc::F_SETFL, self.0);
        }
    }
}
