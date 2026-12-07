use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use tokio::{io::AsyncWriteExt, sync::mpsc};
use tokio_util::sync::CancellationToken;
use zvyaz_core::{ClientConfig, Command, Event};

struct RawTerminal;
impl Drop for RawTerminal {
    fn drop(&mut self) {
        let _ = crossterm::terminal::disable_raw_mode();
    }
}

#[cfg(unix)]
async fn terminal_read(
    tty: &tokio::io::unix::AsyncFd<std::fs::File>,
    buffer: &mut [u8],
) -> std::io::Result<usize> {
    use std::io::Read;
    loop {
        let mut ready = tty.readable().await?;
        match ready.try_io(|fd| {
            let mut file = fd.get_ref();
            file.read(buffer)
        }) {
            Ok(result) => return result,
            Err(_) => continue,
        }
    }
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("keygen") if args.len() == 2 => {
            let identity = zvyaz_core::generate_identity()?;
            zvyaz_protocol::write_secret(
                std::path::Path::new(&args[1]),
                &serde_json::to_vec_pretty(&identity)?,
            )?;
            println!("{}", identity.public_key);
        }
        Some("attach") if args.len() == 2 => attach(zvyaz_protocol::read_json(&args[1])?).await?,
        _ => bail!("usage: zvyaz-cli keygen NEW_IDENTITY_SECRET_JSON | attach CLIENT_CONFIG_JSON"),
    }
    Ok(())
}
async fn attach(config: ClientConfig) -> Result<()> {
    config.validate()?;
    use std::io::IsTerminal;
    ensure!(
        std::io::stdin().is_terminal(),
        "attach requires an interactive TTY"
    );
    crossterm::terminal::enable_raw_mode()?;
    let _raw = RawTerminal;
    // Tokio stdin uses a non-cancellable blocking read and can keep the process
    // alive after remote EOF. A nonblocking TTY fd is cancellation-safe.
    #[cfg(unix)]
    let tty = {
        use std::os::unix::fs::OpenOptionsExt;
        // Darwin's /dev/tty alias cannot be registered with kqueue. Open the
        // concrete device for the controlling terminal instead.
        let terminal_path =
            nix::unistd::ttyname(std::io::stdin()).context("resolve controlling TTY")?;
        let file = std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY)
            .open(terminal_path)
            .context("open controlling TTY")?;
        // SAFETY: AsyncFd exclusively owns this open std::fs::File. Its fd is
        // stable and never closed/exposed separately during registration.
        unsafe {
            tokio::io::unix::AsyncFd::register_with_interest(file, tokio::io::Interest::READABLE)
                .context("register controlling TTY")?
        }
    };
    eprintln!("Connecting; Ctrl-] disconnects\r");
    let (tx, rx) = mpsc::channel(32);
    let (events, mut output) = mpsc::channel(32);
    let stop = CancellationToken::new();
    let session = tokio::spawn(zvyaz_core::run(config, rx, events, stop.clone()));
    let input_tx = tx.clone();
    let input_stop = stop.clone();
    let ready = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let input_ready = ready.clone();
    let input = tokio::spawn(async move {
        #[cfg(not(unix))]
        let mut stdin = tokio::io::stdin();
        let mut buffer = [0; 4096];
        loop {
            #[cfg(unix)]
            let result = terminal_read(&tty, &mut buffer).await;
            #[cfg(not(unix))]
            let result = {
                use tokio::io::AsyncReadExt;
                stdin.read(&mut buffer).await
            };
            let Ok(n) = result else {
                input_stop.cancel();
                break;
            };
            if n == 0 || buffer[..n].contains(&0x1d) {
                input_stop.cancel();
                break;
            }
            if !input_ready.load(std::sync::atomic::Ordering::Relaxed) {
                eprintln!("Input unavailable until SSH is connected\r");
                continue;
            }
            if input_tx
                .send(Command::Input {
                    data: STANDARD.encode(&buffer[..n]),
                })
                .await
                .is_err()
            {
                break;
            }
        }
    });
    #[cfg(unix)]
    let resize = tokio::spawn(async move {
        let Ok(mut signal) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::window_change())
        else {
            return;
        };
        loop {
            if let Ok((cols, rows)) = crossterm::terminal::size()
                && tx
                    .send(Command::Resize {
                        cols: cols as u32,
                        rows: rows as u32,
                    })
                    .await
                    .is_err()
            {
                return;
            }
            if signal.recv().await.is_none() {
                return;
            }
        }
    });
    let mut stdout = tokio::io::stdout();
    loop {
        tokio::select! {
            _ = stop.cancelled() => break,
            event = output.recv() => match event {
                Some(Event::Output { data }) => { stdout.write_all(&STANDARD.decode(data)?).await?; stdout.flush().await?; }
                Some(Event::State { value }) => { ready.store(value == "connected", std::sync::atomic::Ordering::Relaxed); eprintln!("[{value}]\r"); }
                Some(Event::Error { message }) => { ready.store(false, std::sync::atomic::Ordering::Relaxed); eprintln!("{message}\r"); }
                Some(Event::Tunnel { remote_port, local_port }) => eprintln!("Mac localhost:{remote_port} → http://127.0.0.1:{local_port}\r"),
                None => break,
            }
        }
    }
    stop.cancel();
    session.abort();
    input.abort();
    #[cfg(unix)]
    resize.abort();
    Ok(())
}
