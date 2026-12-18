//! Bounded SFTP v3 on the existing pinned SSH session. No shell/path interpolation.
use crate::Session;
use anyhow::{Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use russh_sftp::{
    client::{RawSftpSession, error::Error as SftpError},
    protocol::{FileAttributes, OpenFlags, SftpHandle, StatusCode},
};
use serde::{Deserialize, Serialize};
use std::{sync::Arc, time::Duration};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::mpsc,
};
use tokio_util::sync::CancellationToken;

pub const CHUNK: usize = 16 * 1024;
pub const MAX_FILE: u64 = 1024 * 1024 * 1024;
const MAX_ENTRIES: usize = 128;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Operation {
    List { path: String },
    Download { path: String },
    Next,
    Upload { path: String, size: u64 },
    Chunk { data: String },
    Finish,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub id: u64,
    pub operation: Operation,
}
#[derive(Debug, Serialize)]
pub struct Entry {
    pub name: String,
    pub kind: &'static str,
    pub size: Option<u64>,
    pub modified: Option<u32>,
}
#[derive(Debug, Serialize, Default)]
pub struct Response {
    #[serde(skip)]
    pub generation: u64,
    pub id: u64,
    pub kind: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub entries: Option<Vec<Entry>>,
    pub truncated: bool,
    pub offset: u64,
    pub size: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<&'static str>,
}
impl Response {
    pub fn error(id: u64, error: &'static str) -> Self {
        Self {
            id,
            kind: "error",
            error: Some(error),
            ..Default::default()
        }
    }
}
fn valid_path(path: &str) -> bool {
    !path.is_empty() && path.len() <= 1024 && !path.chars().any(|c| c.is_control())
}
fn valid_name(name: &str) -> bool {
    valid_path(name)
        && name.len() <= 255
        && !matches!(name, "." | "..")
        && !name.contains(['/', '\\'])
}
impl Request {
    pub fn valid(&self) -> bool {
        self.id > 0
            && match &self.operation {
                Operation::List { path } | Operation::Download { path } => valid_path(path),
                Operation::Upload { path, size } => {
                    valid_path(path) && path.len() <= 900 && *size <= MAX_FILE
                }
                Operation::Chunk { data } => data.len() <= CHUNK.div_ceil(3) * 4,
                _ => true,
            }
    }
}
fn eof(error: &SftpError) -> bool {
    matches!(error,SftpError::Status(s) if s.status_code==StatusCode::Eof)
}
fn safe_error(error: &anyhow::Error) -> &'static str {
    match error.downcast_ref::<SftpError>() {
        Some(SftpError::Status(s)) if s.status_code == StatusCode::PermissionDenied => {
            "permission_denied"
        }
        Some(SftpError::Status(s)) if s.status_code == StatusCode::NoSuchFile => "not_found",
        Some(SftpError::Timeout) => "timeout",
        _ => "request_failed",
    }
}
struct Transfer {
    handle: SftpHandle,
    size: u64,
    offset: u64,
    upload: Option<(String, String)>,
}
struct Browser {
    sftp: RawSftpSession,
    transfer: Option<Transfer>,
}
impl Browser {
    async fn execute(&mut self, request: Request) -> Result<Response> {
        ensure!(request.valid(), "invalid request");
        let mut response = Response {
            id: request.id,
            ..Default::default()
        };
        match request.operation {
            Operation::List { path } => {
                ensure!(self.transfer.is_none(), "transfer active");
                let names = self.sftp.realpath(path).await?.files;
                ensure!(
                    names.len() == 1 && valid_path(&names[0].filename),
                    "invalid canonical path"
                );
                let path = names[0].filename.clone();
                let handle = self.sftp.opendir(path.clone()).await?.handle;
                let mut entries = Vec::new();
                let mut batches = 0;
                let result = async {
                    loop {
                        batches += 1;
                        ensure!(batches <= 128, "directory batch limit");
                        match self.sftp.readdir(handle.clone()).await {
                            Ok(batch) => {
                                ensure!(!batch.files.is_empty(), "empty directory batch");
                                for file in batch.files {
                                    if !valid_name(&file.filename) {
                                        continue;
                                    }
                                    if entries.len() == MAX_ENTRIES {
                                        response.truncated = true;
                                        break;
                                    }
                                    let mode = file.attrs.permissions.unwrap_or(0) & 0o170000;
                                    entries.push(Entry {
                                        name: file.filename,
                                        kind: match mode {
                                            0o040000 => "directory",
                                            0o100000 => "file",
                                            0o120000 => "symlink",
                                            _ => "other",
                                        },
                                        size: file.attrs.size,
                                        modified: file.attrs.mtime,
                                    });
                                }
                                if response.truncated {
                                    break;
                                }
                            }
                            Err(error) if eof(&error) => break,
                            Err(error) => return Err(error.into()),
                        }
                    }
                    anyhow::Ok(())
                }
                .await;
                self.sftp.close(handle).await?;
                result?;
                entries.sort_by(|a, b| {
                    (a.kind != "directory", &a.name).cmp(&(b.kind != "directory", &b.name))
                });
                while serde_json::to_vec(&entries)?.len() > 48 * 1024 {
                    entries.pop();
                    response.truncated = true;
                }
                response.kind = "list";
                response.path = Some(path);
                response.entries = Some(entries);
            }
            Operation::Download { path } => {
                ensure!(self.transfer.is_none(), "transfer active");
                let attrs = self.sftp.lstat(path.clone()).await?.attrs;
                ensure!(
                    attrs.permissions.is_some_and(|p| p & 0o170000 == 0o100000),
                    "regular files only"
                );
                let handle = self
                    .sftp
                    .open(path, OpenFlags::READ, FileAttributes::default())
                    .await?
                    .handle;
                // Retain the handle before any fallible operation for cleanup.
                self.transfer = Some(Transfer {
                    handle: handle.clone(),
                    size: 0,
                    offset: 0,
                    upload: None,
                });
                let attrs = self.sftp.fstat(handle).await?.attrs;
                ensure!(
                    attrs.permissions.is_some_and(|p| p & 0o170000 == 0o100000),
                    "regular files only"
                );
                let size = attrs
                    .size
                    .ok_or_else(|| anyhow::anyhow!("unknown file size"))?;
                ensure!(size <= MAX_FILE, "file size limit");
                self.transfer.as_mut().unwrap().size = size;
                response.kind = "download";
                response.size = size;
            }
            Operation::Next => {
                let t = self
                    .transfer
                    .as_mut()
                    .ok_or_else(|| anyhow::anyhow!("no transfer"))?;
                ensure!(t.upload.is_none(), "upload active");
                response.size = t.size;
                if t.offset == t.size {
                    self.sftp.close(t.handle.clone()).await?;
                    self.transfer = None;
                    response.kind = "done";
                    response.offset = response.size;
                } else {
                    let len = (t.size - t.offset).min(CHUNK as u64) as u32;
                    let bytes = self.sftp.read(t.handle.clone(), t.offset, len).await?.data;
                    ensure!(
                        !bytes.is_empty() && bytes.len() <= len as usize,
                        "invalid download chunk"
                    );
                    t.offset += bytes.len() as u64;
                    response.kind = "chunk";
                    response.offset = t.offset;
                    response.data = Some(STANDARD.encode(bytes));
                }
            }
            Operation::Upload { path, size } => {
                ensure!(self.transfer.is_none(), "transfer active");
                // SFTP v3 rename refuses existing targets; no overwrite extension.
                match self.sftp.lstat(path.clone()).await {
                    Err(SftpError::Status(s)) if s.status_code == StatusCode::NoSuchFile => {}
                    _ => bail!("target exists or unavailable"),
                }
                let parent = path.rsplit_once('/').map_or("", |(parent, _)| parent);
                let temporary = format!("{parent}/.orium-{}.part", zvyaz_protocol::random_secret());
                let temporary = if parent.is_empty() && !path.starts_with('/') {
                    temporary.trim_start_matches('/').to_owned()
                } else {
                    temporary
                };
                let attrs = FileAttributes {
                    permissions: Some(0o600),
                    ..Default::default()
                };
                let handle = self
                    .sftp
                    .open(
                        temporary.clone(),
                        OpenFlags::CREATE | OpenFlags::EXCLUDE | OpenFlags::WRITE,
                        attrs,
                    )
                    .await?
                    .handle;
                self.transfer = Some(Transfer {
                    handle,
                    size,
                    offset: 0,
                    upload: Some((temporary, path)),
                });
                response.kind = "upload";
                response.size = size;
            }
            Operation::Chunk { data } => {
                let t = self
                    .transfer
                    .as_mut()
                    .ok_or_else(|| anyhow::anyhow!("no transfer"))?;
                let bytes = STANDARD.decode(data)?;
                ensure!(
                    t.upload.is_some()
                        && !bytes.is_empty()
                        && bytes.len() <= CHUNK
                        && t.offset + bytes.len() as u64 <= t.size,
                    "invalid upload chunk"
                );
                let count = bytes.len() as u64;
                self.sftp.write(t.handle.clone(), t.offset, bytes).await?;
                t.offset += count;
                response.kind = "ack";
                response.offset = t.offset;
                response.size = t.size;
            }
            Operation::Finish => {
                let t = self
                    .transfer
                    .as_ref()
                    .ok_or_else(|| anyhow::anyhow!("no transfer"))?;
                let (temporary, path) = t
                    .upload
                    .as_ref()
                    .ok_or_else(|| anyhow::anyhow!("not upload"))?;
                ensure!(t.offset == t.size, "incomplete upload");
                self.sftp.close(t.handle.clone()).await?;
                self.sftp.rename(temporary.clone(), path.clone()).await?;
                response.kind = "done";
                response.offset = t.offset;
                response.size = t.size;
                self.transfer = None;
            }
        }
        Ok(response)
    }
    async fn cleanup(&mut self) {
        if let Some(t) = self.transfer.take() {
            let _ =
                tokio::time::timeout(Duration::from_millis(500), self.sftp.close(t.handle)).await;
            if let Some((temporary, _)) = t.upload {
                let _ = self.sftp.remove(temporary).await;
            }
        }
    }
}
// Keep the bridge in this future so cancellation releases both halves.
async fn serve_stream<S>(
    stream: S,
    mut requests: mpsc::Receiver<Request>,
    events: mpsc::Sender<Response>,
    stop: CancellationToken,
    generation: u64,
) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin + Send,
{
    let (library, mut bridge) = tokio::io::duplex(64 * 1024);
    let mut stream = stream;
    let transfer = async {
        let sftp = RawSftpSession::new_with_config(
            library,
            russh_sftp::client::Config {
                max_packet_len: 64 * 1024,
                max_concurrent_reads: 1,
                max_concurrent_writes: 1,
                max_write_packet_len: 32 * 1024,
                request_timeout_secs: 15,
            },
        );
        let mut browser = Browser {
            sftp,
            transfer: None,
        };
        let mut cleanup_deadline = None;
        let result = async {
            let Some(init) = stop.run_until_cancelled(browser.sftp.init()).await else {
                return Ok(());
            };
            init?;
            let lifetime = tokio::time::Instant::now() + Duration::from_secs(3600);
            loop {
                let receive = tokio::time::timeout(Duration::from_secs(90), requests.recv());
                let Some(request) = stop.run_until_cancelled(receive).await else {
                    break;
                };
                let Some(request) = request? else { break };
                let id = request.id;
                ensure!(tokio::time::Instant::now() < lifetime, "session lifetime");
                let opening = matches!(request.operation, Operation::Upload { .. });
                let execute =
                    tokio::time::timeout(Duration::from_secs(30), browser.execute(request));
                tokio::pin!(execute);
                let result = tokio::select! {
                    biased;
                    _ = stop.cancelled() => {
                        // OPEN may have succeeded on the peer. Allow its handle to
                        // arrive within the existing cleanup budget. Never guess a path.
                        if opening {
                            let now = tokio::time::Instant::now();
                            cleanup_deadline = Some(now + Duration::from_secs(2));
                            let _ = tokio::time::timeout(Duration::from_secs(1), execute).await;
                        }
                        break;
                    }
                    result = &mut execute => result,
                };
                let mut response = match result {
                    Ok(Ok(r)) => r,
                    Ok(Err(e)) => Response::error(id, safe_error(&e)),
                    Err(_) => Response::error(id, "timeout"),
                };
                response.generation = generation;
                let failed = response.error.is_some();
                let send = tokio::time::timeout(Duration::from_secs(5), events.send(response));
                let Some(sent) = stop.run_until_cancelled(send).await else {
                    break;
                };
                sent??;
                if failed {
                    break;
                }
            }
            anyhow::Ok(())
        }
        .await;
        let deadline = cleanup_deadline
            .unwrap_or_else(|| tokio::time::Instant::now() + Duration::from_secs(2));
        let _ = tokio::time::timeout_at(deadline, browser.cleanup()).await;
        result
    };
    tokio::select! {
        biased;
        result = transfer => result,
        result = tokio::io::copy_bidirectional(&mut bridge, &mut stream) => {
            result?;
            bail!("SFTP bridge ended")
        }
    }
}

// Only an explicit peer close releases the renewal budget.
pub async fn run(
    session: Arc<Session>,
    requests: mpsc::Receiver<Request>,
    events: mpsc::Sender<Response>,
    stop: CancellationToken,
    generation: u64,
) -> bool {
    let mut released = false;
    let work = async {
        if stop.is_cancelled() {
            released = true; // No open was submitted.
            return anyhow::Ok(());
        }
        let open = session.handle.channel_open_session();
        let mut channel = tokio::select! {
            biased;
            _ = stop.cancelled() => return anyhow::Ok(()),
            result = tokio::time::timeout(Duration::from_secs(15), open) => result??,
        };
        let request = tokio::time::timeout(
            Duration::from_secs(15),
            channel.request_subsystem(true, "sftp"),
        );
        let start = tokio::select! {
            _ = stop.cancelled() => None,
            result = request => Some(result),
        };
        let result = if matches!(start, Some(Ok(Ok(())))) {
            let writer = channel.make_writer();
            let stream = tokio::io::join(channel.make_reader(), writer);
            serve_stream(stream, requests, events.clone(), stop.clone(), generation).await
        } else {
            Err(anyhow::anyhow!("SFTP setup interrupted"))
        };
        released = crate::workspace::finish_channel(&mut channel).await;
        result
    };
    if !matches!(
        tokio::time::timeout(Duration::from_secs(3700), work).await,
        Ok(Ok(()))
    ) && !stop.is_cancelled()
    {
        let mut response = Response::error(0, "sftp_unavailable");
        response.generation = generation;
        let _ = events.try_send(response);
    }
    released
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    #[test]
    fn bounds_and_literal_names() {
        assert!(valid_path("/folder with spaces/'$(touch nope)'"));
        for name in ["..", ".", "/tmp/file", "a/b", "a\\b", "\nfile", ""] {
            assert!(!valid_name(name));
        }
        assert!(!valid_path(&"x".repeat(1025)));
        assert!(
            !Request {
                id: 1,
                operation: Operation::Upload {
                    path: "x".into(),
                    size: MAX_FILE + 1
                }
            }
            .valid()
        );
        assert!(
            !Request {
                id: 1,
                operation: Operation::Chunk {
                    data: "x".repeat(32 * 1024)
                }
            }
            .valid()
        );
        assert!(
            Request {
                id: 1,
                operation: Operation::Upload {
                    path: "empty".into(),
                    size: 0
                }
            }
            .valid()
        );
    }

    #[tokio::test]
    async fn cancellation_interrupts_a_silent_subsystem() -> Result<()> {
        let (client, mut peer) = tokio::io::duplex(128);
        let (_tx, rx) = mpsc::channel(1);
        let (events, _) = mpsc::channel(1);
        let stop = CancellationToken::new();
        let task = tokio::spawn(serve_stream(client, rx, events, stop.clone(), 1));
        // Observe init, then never reply. Cancellation must not wait 15 seconds.
        let mut bytes = [0; 9];
        peer.read_exact(&mut bytes).await?;
        stop.cancel();
        tokio::time::timeout(Duration::from_secs(1), task).await???;
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(1), peer.read(&mut [0; 1])).await??,
            0
        );
        Ok(())
    }

    #[tokio::test]
    async fn oversized_packet_closes_bounded_stream() -> Result<()> {
        let (client, mut peer) = tokio::io::duplex(128);
        let sftp = RawSftpSession::new_with_config(
            client,
            russh_sftp::client::Config {
                max_packet_len: 65536,
                request_timeout_secs: 1,
                ..Default::default()
            },
        );
        let server = tokio::spawn(async move {
            let mut init = [0; 9];
            peer.read_exact(&mut init).await?;
            peer.write_all(&u32::MAX.to_be_bytes()).await?;
            anyhow::Ok(())
        });
        assert!(
            tokio::time::timeout(Duration::from_secs(2), sftp.init())
                .await?
                .is_err()
        );
        server.await??;
        Ok(())
    }

    #[cfg(target_os = "macos")]
    struct StockServer(std::process::Child);
    #[cfg(target_os = "macos")]
    impl Drop for StockServer {
        fn drop(&mut self) {
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }
    #[cfg(target_os = "macos")]
    fn stock(root: &std::path::Path) -> Result<(StockServer, tokio::net::UnixStream)> {
        use std::{
            os::fd::OwnedFd,
            os::unix::net::UnixStream,
            process::{Command, Stdio},
        };
        let (client, server) = UnixStream::pair()?;
        let stdin: OwnedFd = server.try_clone()?.into();
        let stdout: OwnedFd = server.into();
        let child = Command::new("/usr/libexec/sftp-server")
            .arg("-d")
            .arg(root)
            .stdin(Stdio::from(stdin))
            .stdout(Stdio::from(stdout))
            .stderr(Stdio::null())
            .spawn()?;
        client.set_nonblocking(true)?;
        Ok((
            StockServer(child),
            tokio::net::UnixStream::from_std(client)?,
        ))
    }
    #[cfg(target_os = "macos")]
    async fn ask(browser: &mut Browser, id: u64, operation: Operation) -> Result<Response> {
        browser.execute(Request { id, operation }).await
    }
    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn interrupted_upload_never_publishes_or_reuses_partial_file() -> Result<()> {
        let root = tempfile::tempdir()?;
        let path = "retry.bin";
        let target = root.path().join(path);
        let open = |stream| async move {
            let sftp = RawSftpSession::new_with_config(stream, Default::default());
            sftp.init().await?;
            anyhow::Ok(Browser {
                sftp,
                transfer: None,
            })
        };
        let (server, stream) = stock(root.path())?;
        let mut first = open(stream).await?;
        ask(
            &mut first,
            1,
            Operation::Upload {
                path: path.into(),
                size: 2,
            },
        )
        .await?;
        ask(
            &mut first,
            2,
            Operation::Chunk {
                data: STANDARD.encode(b"x"),
            },
        )
        .await?;
        drop(server);
        assert!(
            ask(
                &mut first,
                3,
                Operation::Chunk {
                    data: STANDARD.encode(b"y")
                }
            )
            .await
            .is_err()
        );
        first.cleanup().await;
        assert!(!target.exists());
        let partial = std::fs::read_dir(root.path())?.next().unwrap()?.path();
        assert_eq!(partial.extension().unwrap(), "part");

        // A new connection cannot establish ownership of an old temporary file.
        let (_server, stream) = stock(root.path())?;
        let mut retry = open(stream).await?;
        ask(
            &mut retry,
            4,
            Operation::Upload {
                path: path.into(),
                size: 1,
            },
        )
        .await?;
        ask(
            &mut retry,
            5,
            Operation::Chunk {
                data: STANDARD.encode(b"z"),
            },
        )
        .await?;
        ask(&mut retry, 6, Operation::Finish).await?;
        assert_eq!(std::fs::read(target)?, b"z");
        assert_eq!(std::fs::read(partial)?, b"x");
        Ok(())
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn stock_openssh_lists_streams_and_never_overwrites() -> Result<()> {
        use std::os::unix::fs::{PermissionsExt, symlink};
        let root = tempfile::tempdir()?;
        std::fs::create_dir(root.path().join("folder"))?;
        symlink("folder", root.path().join("link"))?;
        let payload = (0..CHUNK * 3 + 7)
            .map(|i| (i % 251) as u8)
            .collect::<Vec<_>>();
        std::fs::write(root.path().join("source 'quoted'.bin"), &payload)?;
        let (_server, stream) = stock(root.path())?;
        let sftp = RawSftpSession::new_with_config(
            stream,
            russh_sftp::client::Config {
                max_packet_len: 65536,
                max_concurrent_reads: 1,
                max_concurrent_writes: 1,
                ..Default::default()
            },
        );
        sftp.init().await?;
        let mut browser = Browser {
            sftp,
            transfer: None,
        };
        let list = ask(&mut browser, 1, Operation::List { path: ".".into() }).await?;
        let entries = list.entries.unwrap();
        assert!(
            entries
                .iter()
                .any(|e| e.name == "folder" && e.kind == "directory")
        );
        assert!(
            entries
                .iter()
                .any(|e| e.name == "link" && e.kind == "symlink")
        );
        let r = ask(
            &mut browser,
            2,
            Operation::Download {
                path: "source 'quoted'.bin".into(),
            },
        )
        .await?;
        assert_eq!(r.size, payload.len() as u64);
        let mut received = Vec::new();
        loop {
            let r = ask(&mut browser, 3, Operation::Next).await?;
            if r.kind == "done" {
                break;
            }
            received.extend(STANDARD.decode(r.data.unwrap())?);
        }
        assert_eq!(received, payload);
        ask(
            &mut browser,
            4,
            Operation::Upload {
                path: "uploaded.bin".into(),
                size: payload.len() as u64,
            },
        )
        .await?;
        assert!(!root.path().join("uploaded.bin").exists());
        for bytes in payload.chunks(CHUNK) {
            ask(
                &mut browser,
                5,
                Operation::Chunk {
                    data: STANDARD.encode(bytes),
                },
            )
            .await?;
        }
        ask(&mut browser, 6, Operation::Finish).await?;
        assert_eq!(std::fs::read(root.path().join("uploaded.bin"))?, payload);
        assert_eq!(
            std::fs::metadata(root.path().join("uploaded.bin"))?
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
        assert!(
            ask(
                &mut browser,
                7,
                Operation::Upload {
                    path: "uploaded.bin".into(),
                    size: 0
                }
            )
            .await
            .is_err()
        );
        assert!(
            ask(
                &mut browser,
                8,
                Operation::Download {
                    path: "link".into()
                }
            )
            .await
            .is_err()
        );
        ask(
            &mut browser,
            9,
            Operation::Upload {
                path: "empty".into(),
                size: 0,
            },
        )
        .await?;
        ask(&mut browser, 10, Operation::Finish).await?;
        assert_eq!(std::fs::metadata(root.path().join("empty"))?.len(), 0);
        // A target appearing during transfer must survive final rename unchanged.
        ask(
            &mut browser,
            11,
            Operation::Upload {
                path: "race".into(),
                size: 0,
            },
        )
        .await?;
        std::fs::write(root.path().join("race"), b"keep")?;
        assert!(ask(&mut browser, 12, Operation::Finish).await.is_err());
        browser.cleanup().await;
        assert_eq!(std::fs::read(root.path().join("race"))?, b"keep");
        // Bounds are visible rather than silently presenting a complete listing.
        for i in 0..140 {
            std::fs::write(root.path().join(format!("entry-{i}")), b"")?;
        }
        let list = ask(&mut browser, 13, Operation::List { path: ".".into() }).await?;
        assert!(list.truncated);
        assert_eq!(list.entries.unwrap().len(), 128);
        Ok(())
    }
}
