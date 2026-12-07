//! Real child process/listener lifecycle, no system service or routes changed.
use anyhow::{Result, ensure};
use std::{
    io::Write,
    process::{Command, Stdio},
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::{
    io::AsyncReadExt,
    net::{TcpListener, TcpStream},
};
struct ChildGuard(std::process::Child);
impl Drop for ChildGuard {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
async fn lifecycle(expire: bool) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(8),async {
        let ssh=TcpListener::bind("127.0.0.1:0").await?;let ssh_address=ssh.local_addr()?;
        let reserve=TcpListener::bind("127.0.0.1:0").await?;let lan=reserve.local_addr()?;drop(reserve);
        let now=SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
        let config=serde_json::to_vec(&serde_json::json!({"version":1,"ssh":ssh_address,"lan":lan,"expires_at":now+if expire{3}else{30}}))?;
        let mut child=ChildGuard(Command::new(env!("CARGO_BIN_EXE_orium-host")).arg("--supervised").stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null()).spawn()?);
        let mut input=child.0.stdin.take().unwrap();input.write_all(&(config.len() as u32).to_le_bytes())?;input.write_all(&config)?;input.flush()?;
        let mut client=loop {
            match TcpStream::connect(lan).await {Ok(stream)=>break stream,Err(_)=>{ensure!(child.0.try_wait()?.is_none(),"child exited before bind");tokio::time::sleep(Duration::from_millis(20)).await;}}
        };
        let (_peer,_)=ssh.accept().await?;
        if !expire {drop(input);}
        loop {if let Some(exit)=child.0.try_wait()? {ensure!(exit.success(),"child exit failed");break;}tokio::time::sleep(Duration::from_millis(20)).await;}
        let mut byte=[0;1];ensure!(client.read(&mut byte).await?==0,"blocked stream survived parent/deadline");
        ensure!(TcpStream::connect(lan).await.is_err(),"listener survived child exit");
        anyhow::Ok(())
    }).await??;
    Ok(())
}
#[tokio::test]
async fn parent_eof_closes_listener_and_blocked_stream() -> Result<()> {
    lifecycle(false).await
}
#[tokio::test]
async fn expiry_closes_listener_and_blocked_stream() -> Result<()> {
    lifecycle(true).await
}
