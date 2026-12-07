use anyhow::{Result, bail, ensure};
use std::{net::SocketAddr, sync::Arc};
use zvyaz_relay::{AppState, Store, router};

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().is_some_and(|s| s == "healthcheck") {
        ensure!(
            args.len() == 2,
            "usage: zvyaz-relay healthcheck 127.0.0.1:9230"
        );
        return healthcheck(&args[1]);
    }
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(4)
        .enable_all()
        .build()?
        .block_on(run())
}

fn healthcheck(address: &str) -> Result<()> {
    use std::{
        io::{Read, Write},
        net::TcpStream,
        time::Duration,
    };
    let address: SocketAddr = address.parse()?;
    ensure!(
        address.ip().is_loopback(),
        "healthcheck target must be loopback"
    );
    let mut socket = TcpStream::connect_timeout(&address, Duration::from_secs(2))?;
    socket.set_read_timeout(Some(Duration::from_secs(2)))?;
    socket.set_write_timeout(Some(Duration::from_secs(2)))?;
    socket.write_all(b"GET /healthz HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")?;
    let mut response = Vec::new();
    socket.take(1024).read_to_end(&mut response)?;
    ensure!(
        response.starts_with(b"HTTP/1.1 200 "),
        "relay is not healthy"
    );
    Ok(())
}
async fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("serve") if args.len() == 3 || (args.len() == 5 && args[3] == "--metrics-unix") => {
            let addr: SocketAddr = args[2].parse()?;
            ensure!(
                addr.ip().is_loopback(),
                "relay HTTP listener must be loopback; terminate TLS with Caddy"
            );
            let state = AppState::new(Arc::new(Store::open(&args[1])?));
            let metrics_stop = tokio_util::sync::CancellationToken::new();
            let metrics_task = if args.len() == 5 {
                let state = state.clone();
                let path = std::path::PathBuf::from(&args[4]);
                let stop = metrics_stop.clone();
                Some(tokio::spawn(async move {
                    zvyaz_relay::metrics::serve(state, &path, stop).await
                }))
            } else {
                None
            };
            let listener = tokio::net::TcpListener::bind(addr).await?;
            eprintln!(
                "Relay listening on {}; TLS proxy required for remote access",
                listener.local_addr()?
            );
            axum::serve(listener, router(state))
                .with_graceful_shutdown(async {
                    let _ = tokio::signal::ctrl_c().await;
                })
                .await?;
            metrics_stop.cancel();
            if let Some(task) = metrics_task {
                task.await??;
            }
        }
        Some("backup") if args.len() == 3 => {
            zvyaz_relay::backup::create(
                std::path::Path::new(&args[1]),
                std::path::Path::new(&args[2]),
            )?;
            eprintln!(
                "Private consistent SQLite backup created and checked; source opened read-only"
            );
        }
        Some("provision") if args.len() == 3 || args.len() == 4 => {
            let db = Store::open(&args[1])?;
            let p = if args.len() == 4 {
                db.provision_for(std::time::Duration::from_secs(args[3].parse()?))?
            } else {
                db.provision()?
            };
            zvyaz_protocol::write_secret(
                std::path::Path::new(&args[2]),
                &serde_json::to_vec_pretty(&p)?,
            )?;
            eprintln!("Route provisioned; credentials written with mode 0600");
        }
        Some("rotate") if args.len() == 4 => {
            use std::io::Write;
            use std::os::unix::fs::OpenOptionsExt;
            let mut output = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&args[3])?;
            let value = Store::open(&args[1])?.rotate(&args[2])?;
            output.write_all(&serde_json::to_vec_pretty(&value)?)?;
            output.sync_all()?;
            eprintln!(
                "Route tokens rotated; expiry preserved, old connections will close. Update both device profiles through a trusted channel."
            );
        }
        Some("revoke") if args.len() == 3 => {
            Store::open(&args[1])?.revoke(&args[2])?;
            eprintln!("Route revoked");
        }
        _ => bail!(
            "usage: zvyaz-relay serve DB 127.0.0.1:9230 | provision DB NEW_SECRET_FILE [TTL_SECONDS] | revoke DB ROUTE | rotate DB ROUTE NEW_SECRET_FILE"
        ),
    }
    Ok(())
}
