use anyhow::{Result, ensure};
use tokio_util::sync::CancellationToken;

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    ensure!(
        args.len() == 1,
        "usage: zvyaz-mac-agent CONFIG_JSON_OR_DASH | --supervised"
    );
    let stop = CancellationToken::new();
    let credentials = if args[0] == "--supervised" {
        use std::io::Read;
        let mut length = [0; 4];
        std::io::stdin().read_exact(&mut length)?;
        let length = u32::from_le_bytes(length) as usize;
        ensure!(
            length <= zvyaz_protocol::CONFIG_LIMIT,
            "configuration too large"
        );
        let mut bytes = zeroize::Zeroizing::new(vec![0; length]);
        std::io::stdin().read_exact(&mut bytes)?;
        let config =
            serde_json::from_slice(&bytes).map_err(|_| anyhow::anyhow!("invalid configuration"))?;
        // The menu app retains the write end. Force-quit/crash closes it and
        // revokes this helper's transport, even without app termination hooks.
        let parent = stop.clone();
        std::thread::spawn(move || {
            let _ = std::io::stdin().read(&mut [0; 1]);
            parent.cancel();
        });
        config
    } else {
        zvyaz_protocol::read_json(&args[0])?
    };
    let signal = stop.clone();
    tokio::spawn(async move {
        let _ = tokio::signal::ctrl_c().await;
        signal.cancel();
    });
    if args[0] == "--supervised" {
        let (status, mut updates) =
            tokio::sync::watch::channel(zvyaz_mac_agent::Status::Connecting);
        let runtime = tokio::runtime::Handle::current();
        let observation = std::sync::Arc::new(zvyaz_mac_agent::observation::Observation::default());
        let observer = observation.clone();
        let started = std::time::Instant::now();
        std::thread::spawn(move || {
            use std::io::Write;
            runtime.block_on(async move {
                let mut tick=tokio::time::interval(std::time::Duration::from_secs(10));
                loop {
                    let code=updates.borrow_and_update().code();
                    let snapshot=observer.snapshot(started,tokio::runtime::Handle::current().metrics().num_alive_tasks());
                    let mut line=serde_json::to_vec(&serde_json::json!({"version":1,"state":code,"metrics":snapshot})).unwrap_or_default();
                    if line.len()>1024 {break;}line.push(b'\n');
                    if std::io::stdout().write_all(&line).is_err(){break;}
                    tokio::select!{_=tick.tick()=>{},changed=updates.changed()=>{if changed.is_err(){break;}}}
                }
            });
        });
        zvyaz_mac_agent::run_observed(
            credentials,
            "127.0.0.1:22".parse()?,
            stop,
            Some(status),
            Some(observation),
        )
        .await
    } else {
        zvyaz_mac_agent::run(credentials, "127.0.0.1:22".parse()?, stop).await
    }
}
