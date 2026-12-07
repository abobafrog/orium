//! Supervised broker + private IPC + actual pinned SSH through loopback relay.
use anyhow::Result;
use base64::{Engine, engine::general_purpose::STANDARD};
use russh::keys::{HashAlg, PublicKey};
use std::{
    io::{BufRead, BufReader, Read, Write},
    process::{Command, Stdio},
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio_util::sync::CancellationToken;
use zvyaz_core::{enrollment::Invitation, generate_identity, pairing::receive};
use zvyaz_relay::{AppState, Store};
#[tokio::test]
async fn supervised_broker_delivers_only_after_matching_owner_decision() -> Result<()> {
    check_broker(false).await
}
#[tokio::test]
async fn supervised_broker_rejection_never_delivers_profile() -> Result<()> {
    check_broker(true).await
}
async fn check_broker(reject: bool) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(10),async {
        let store=Arc::new(Store::open(":memory:")?);let temporary=store.provision_for(Duration::from_secs(60))?;let permanent=store.provision()?;
        let listener=tokio::net::TcpListener::bind("127.0.0.1:0").await?;let url=format!("ws://{}",listener.local_addr()?);
        let relay=tokio::spawn(axum::serve(listener,zvyaz_relay::router(AppState::new(store))).into_future());
        let host=generate_identity()?;let identity=generate_identity()?;
        let pin=PublicKey::from_openssh(&host.public_key)?.fingerprint(HashAlg::Sha256).to_string();
        let expected=PublicKey::from_openssh(&identity.public_key)?.fingerprint(HashAlg::Sha256).to_string();
        let config=serde_json::json!({"version":1,"enrollment_mac":{"relay_url":url,"route":temporary.route,"token":temporary.mac_token},"enrollment_phone":{"relay_url":url,"route":temporary.route,"token":temporary.phone_token},"expires_at":SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs()+60,"connection":{"version":1,"relay":{"relay_url":url,"route":permanent.route,"token":permanent.phone_token},"username":"tester","host_fingerprint":pin,"allowed_ports":[8000],"tmux_session":"zvyaz"}});
        let mut child=Command::new(env!("CARGO_BIN_EXE_zvyaz-pairing-agent")).arg("--supervised").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
        let mut input=child.stdin.take().unwrap();let data=serde_json::to_vec(&config)?;
        input.write_all(&(data.len() as u32).to_le_bytes())?;input.write_all(&data)?;
        let stdout=child.stdout.take().unwrap();let (events,mut incoming)=tokio::sync::mpsc::channel(4);
        std::thread::spawn(move || {let mut reader=BufReader::new(stdout);loop {let mut line=Vec::new();match reader.by_ref().take(16385).read_until(b'\n',&mut line) {Ok(n)if n>0&&n<=16384=>{if events.blocking_send(line).is_err(){break;}},_=>break}}});
        let first:serde_json::Value=serde_json::from_slice(&incoming.recv().await.unwrap())?;
        assert_eq!(first["type"],"invitation");let qr=first["qr"].as_str().unwrap();
        let invitation=Invitation::decode(&STANDARD.decode(qr.strip_prefix("ZVYAZ-PAIR-1:").unwrap())?,SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs())?;
        let phone=tokio::spawn(async move {receive(invitation,&identity.private_key,CancellationToken::new()).await});
        let candidate:serde_json::Value=serde_json::from_slice(&incoming.recv().await.unwrap())?;
        assert_eq!(candidate["type"],"candidate");assert_eq!(candidate["fingerprint"],expected);
        assert!(candidate["public_key"].as_str().unwrap().starts_with("ssh-ed25519 "));
        assert!(!phone.is_finished());
        let mut decision=serde_json::to_vec(&if reject {serde_json::json!({"type":"reject"})}else{serde_json::json!({"type":"approve","fingerprint":expected})})?;decision.push(b'\n');input.write_all(&decision)?;
        let result=phone.await?;if reject {assert!(result.is_err(),"rejected identity received bootstrap");}else{assert_eq!(result?.relay.route,permanent.route);}
        let final_event:serde_json::Value=serde_json::from_slice(&incoming.recv().await.unwrap())?;assert_eq!(final_event["type"],if reject {"failed"}else{"delivered"});
        drop(input);assert_eq!(child.wait()?.success(),!reject);relay.abort();
        anyhow::Ok(())
    }).await??;
    Ok(())
}
