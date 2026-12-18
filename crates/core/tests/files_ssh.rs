//! Stock SFTP inside real pinned SSH. Unprivileged child, temporary files only.
#![cfg(target_os = "macos")]
use anyhow::Result;
use russh::{
    Channel, ChannelId,
    keys::{Algorithm, HashAlg, PrivateKey, PublicKey},
    server::{self, ChannelOpenHandle, Msg, VerifiedPublicKey},
};
use std::{
    collections::HashMap,
    os::{fd::OwnedFd, unix::net::UnixStream},
    process::{Command, Stdio},
    sync::Arc,
    time::Duration,
};
use tokio::{
    net::TcpListener,
    sync::{mpsc, watch},
};
use tokio_util::sync::CancellationToken;
use zvyaz_core::{
    ClientConfig,
    files::{Operation, Request, Response},
    generate_identity,
    workspace::{self, Command as Control, Event},
};
struct Child(std::process::Child);
impl Drop for Child {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
struct Fixture {
    key: PublicKey,
    root: std::path::PathBuf,
    channels: HashMap<ChannelId, Channel<Msg>>,
}
impl server::Handler for Fixture {
    type Error = anyhow::Error;
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: VerifiedPublicKey<'_>,
    ) -> Result<server::Auth> {
        Ok(if user == "tester" && key.public_key == &self.key {
            server::Auth::Accept
        } else {
            server::Auth::reject()
        })
    }
    async fn channel_open_session(
        &mut self,
        channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _: &mut server::Session,
    ) -> Result<()> {
        self.channels.insert(channel.id(), channel);
        reply.accept().await;
        Ok(())
    }
    async fn subsystem_request(
        &mut self,
        id: ChannelId,
        name: &str,
        session: &mut server::Session,
    ) -> Result<()> {
        if name != "sftp" {
            session.channel_failure(id)?;
            return Ok(());
        }
        let (client, server) = UnixStream::pair()?;
        let input: OwnedFd = server.try_clone()?.into();
        let output: OwnedFd = server.into();
        let child = Child(
            Command::new("/usr/libexec/sftp-server")
                .arg("-d")
                .arg(&self.root)
                .stdin(Stdio::from(input))
                .stdout(Stdio::from(output))
                .stderr(Stdio::null())
                .spawn()?,
        );
        client.set_nonblocking(true)?;
        let mut pipe = tokio::net::UnixStream::from_std(client)?;
        let mut channel = self.channels.remove(&id).unwrap().into_stream();
        session.channel_success(id)?;
        tokio::spawn(async move {
            let _child = child;
            let _ = tokio::io::copy_bidirectional(&mut channel, &mut pipe).await;
        });
        Ok(())
    }
    async fn channel_close(&mut self, id: ChannelId, session: &mut server::Session) -> Result<()> {
        self.channels.remove(&id);
        session.close(id)?;
        Ok(())
    }
}
struct Task(tokio::task::JoinHandle<()>);
impl Drop for Task {
    fn drop(&mut self) {
        self.0.abort();
    }
}
async fn response(events: &mut mpsc::Receiver<Event>, id: u64) -> Result<Response> {
    tokio::time::timeout(Duration::from_secs(5), async {
        while let Some(event) = events.recv().await {
            if let Event::Files { response } = event
                && response.id == id
            {
                return Ok(response);
            }
        }
        anyhow::bail!("file response missing")
    })
    .await?
}
#[tokio::test]
async fn workspace_sftp_reuses_pinned_ssh_and_cancels_without_closing_session() -> Result<()> {
    let root = tempfile::tempdir()?;
    std::fs::write(root.path().join("file.txt"), b"inside pinned SSH")?;
    let identity = generate_identity()?;
    let public = PublicKey::from_openssh(&identity.public_key)?;
    let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
    let pin = host.public_key().fingerprint(HashAlg::Sha256).to_string();
    let config = Arc::new(server::Config {
        keys: vec![host],
        auth_rejection_time: Duration::ZERO,
        ..Default::default()
    });
    let listener = TcpListener::bind("127.0.0.1:0").await?;
    let address = listener.local_addr()?;
    let path = root.path().to_owned();
    let _server = Task(tokio::spawn(async move {
        if let Ok((socket, _)) = listener.accept().await
            && let Ok(session) = server::run_stream(
                config,
                socket,
                Fixture {
                    key: public,
                    root: path,
                    channels: HashMap::new(),
                },
            )
            .await
        {
            let _ = session.await;
        }
    }));
    let request = workspace::Request {
        version: 1,
        config: ClientConfig {
            relay: zvyaz_protocol::RelayCredentials {
                relay_url: "".into(),
                route: "".into(),
                token: "".into(),
            },
            direct_address: Some(address),
            relay_fallback: false,
            username: "tester".into(),
            host_fingerprint: pin,
            private_key: identity.private_key.clone(),
            allowed_ports: vec![],
            tmux_session: Some("files".into()),
        },
        terminals: vec![],
    };
    let (commands, rx) = mpsc::channel(8);
    let (events, mut output) = mpsc::channel(8);
    let (_network, path) = watch::channel(true);
    let stop = CancellationToken::new();
    let mut core = Task(tokio::spawn(workspace::run(
        request,
        rx,
        events,
        stop.clone(),
        path,
    )));
    tokio::time::timeout(Duration::from_secs(5), async {
        while let Some(event) = output.recv().await {
            if matches!(event,Event::State{value} if value=="connected") {
                break;
            }
        }
    })
    .await?;
    commands
        .send(Control::Files {
            request: Request {
                id: 1,
                operation: Operation::List { path: ".".into() },
            },
        })
        .await?;
    let listing = response(&mut output, 1).await?;
    assert!(listing.error.is_none());
    assert!(
        listing
            .entries
            .unwrap()
            .iter()
            .any(|e| e.name == "file.txt")
    );
    commands
        .send(Control::Files {
            request: Request {
                id: 2,
                operation: Operation::Download {
                    path: "file.txt".into(),
                },
            },
        })
        .await?;
    assert_eq!(response(&mut output, 2).await?.size, 17);
    commands
        .send(Control::Files {
            request: Request {
                id: 3,
                operation: Operation::Next,
            },
        })
        .await?;
    let data = response(&mut output, 3).await?;
    assert_eq!(data.kind, "chunk");
    assert_eq!(data.offset, 17);
    commands.send(Control::FilesCancel).await?;
    // A fresh worker on the SAME SSH connection must still list files.
    commands
        .send(Control::Files {
            request: Request {
                id: 4,
                operation: Operation::List { path: ".".into() },
            },
        })
        .await?;
    assert_eq!(response(&mut output, 4).await?.kind, "list");
    let resources = || -> Result<(usize, usize)> {
        Ok((
            std::fs::read_dir("/dev/fd")?.count(),
            tokio::runtime::Handle::current()
                .metrics()
                .num_alive_tasks(),
        ))
    };
    tokio::time::sleep(Duration::from_millis(50)).await;
    let before = resources()?;
    for id in 5..105 {
        commands.send(Control::FilesCancel).await?;
        commands
            .send(Control::Files {
                request: Request {
                    id,
                    operation: Operation::List { path: ".".into() },
                },
            })
            .await?;
        let reply = response(&mut output, id).await?;
        assert_eq!(reply.kind, "list", "reopen {id}: {:?}", reply.error);
    }
    tokio::time::sleep(Duration::from_millis(50)).await;
    let after = resources()?;
    eprintln!("100 SFTP cycles (fd, tasks): {before:?} -> {after:?}");
    assert!(after.0 <= before.0 && after.1 <= before.1);
    for id in [105, 108] {
        commands
            .send(Control::Files {
                request: Request {
                    id,
                    operation: Operation::Upload {
                        path: "unfinished".into(),
                        size: 10,
                    },
                },
            })
            .await?;
        assert!(response(&mut output, id).await?.error.is_none());
        assert!(std::fs::read_dir(root.path())?.count() > 1);
        if id == 105 {
            commands.send(Control::FilesCancel).await?;
        } else {
            commands
                .send(Control::Files {
                    request: Request {
                        id: id + 1,
                        operation: Operation::Finish,
                    },
                })
                .await?;
            assert!(response(&mut output, id + 1).await?.error.is_some());
        }
        commands
            .send(Control::Files {
                request: Request {
                    id: id + 2,
                    operation: Operation::List { path: ".".into() },
                },
            })
            .await?;
        assert_eq!(response(&mut output, id + 2).await?.kind, "list");
        assert_eq!(std::fs::read_dir(root.path())?.count(), 1);
        assert!(!root.path().join("unfinished").exists());
    }
    commands
        .send(Control::Files {
            request: Request {
                id: 111,
                operation: Operation::Upload {
                    path: "disconnect".into(),
                    size: 10,
                },
            },
        })
        .await?;
    assert_eq!(response(&mut output, 111).await?.kind, "upload");
    assert_eq!(std::fs::read_dir(root.path())?.count(), 2);
    stop.cancel();
    tokio::time::timeout(Duration::from_secs(5), &mut core.0).await??;
    assert_eq!(std::fs::read_dir(root.path())?.count(), 1);
    Ok(())
}
