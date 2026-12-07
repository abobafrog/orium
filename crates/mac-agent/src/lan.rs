//! Explicit opt-in numeric LAN bridge to one numeric loopback SSH destination.
use anyhow::{Result, ensure};
use std::{net::SocketAddr, time::Duration};
use tokio::{
    net::{TcpListener, TcpStream},
    task::JoinSet,
};
use tokio_util::sync::CancellationToken;
pub async fn serve(listen: SocketAddr, ssh: SocketAddr, stop: CancellationToken) -> Result<()> {
    ensure!(
        zvyaz_protocol::lan::permitted(listen),
        "LAN bind must be explicit private/loopback"
    );
    ensure!(
        ssh.ip().is_loopback() && ssh.port() != 0,
        "SSH target must be numeric loopback"
    );
    let listener = TcpListener::bind(listen).await?;
    serve_bound(listener, ssh, stop).await
}
/// Accept an already bound listener for deterministic loopback fixtures.
pub async fn serve_bound(
    listener: TcpListener,
    ssh: SocketAddr,
    stop: CancellationToken,
) -> Result<()> {
    ensure!(
        zvyaz_protocol::lan::permitted(listener.local_addr()?),
        "unsafe LAN listener"
    );
    ensure!(
        ssh.ip().is_loopback() && ssh.port() != 0,
        "unsafe SSH target"
    );
    let mut tasks = JoinSet::new();
    let mut budget = 8u32;
    let mut refill = tokio::time::Instant::now();
    loop {
        tokio::select! {biased;
            _=stop.cancelled()=>{tasks.abort_all();while tasks.join_next().await.is_some(){};return Ok(());},
            Some(_)=tasks.join_next(),if !tasks.is_empty()=>{},
            incoming=listener.accept()=>{
                let (mut client,peer)=incoming?;
                if refill.elapsed()>=Duration::from_secs(60) {budget=8;refill=tokio::time::Instant::now();}
                if !zvyaz_protocol::lan::permitted(peer)||tasks.len()>=4||budget==0 {continue;}
                budget-=1;let cancel=stop.clone();
                tasks.spawn(async move {
                    let work=async {
                        let mut local=tokio::time::timeout(Duration::from_secs(5),TcpStream::connect(ssh)).await??;
                        client.set_nodelay(true)?;local.set_nodelay(true)?;
                        tokio::io::copy_bidirectional(&mut client,&mut local).await?;
                        anyhow::Ok(())
                    };
                    // Bound unauthenticated/idle clients as well as total memory.
                    tokio::select!{_=cancel.cancelled()=>{},_=tokio::time::timeout(Duration::from_secs(3600),work)=>{}}
                });
            }
        }
    }
}
