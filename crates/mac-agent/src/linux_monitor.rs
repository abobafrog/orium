//! One Host-owned shared Linux collector, plus an optional history lease.
#[cfg(not(target_os = "linux"))]
use anyhow::Result;
#[cfg(target_os = "linux")]
mod platform {
    use anyhow::{Result, ensure};
    use std::{
        os::{fd::AsRawFd, unix::fs::MetadataExt},
        path::PathBuf,
        process::{Child, Command, Stdio},
        time::{Duration, Instant},
    };
    struct Owned(Child);
    impl Drop for Owned {
        fn drop(&mut self) {
            drop(self.0.stdin.take());
            let end = Instant::now() + Duration::from_secs(3);
            while self.0.try_wait().is_ok_and(|v| v.is_none()) && Instant::now() < end {
                std::thread::sleep(Duration::from_millis(10));
            }
            if self.0.try_wait().is_ok_and(|v| v.is_none()) {
                let _ = self.0.kill();
            }
            let _ = self.0.wait();
        }
    }
    pub struct Runtime {
        recorder: Option<Owned>,
        server: Option<Owned>,
    }
    impl Drop for Runtime {
        fn drop(&mut self) {
            drop(self.recorder.take());
            drop(self.server.take());
        }
    }
    impl Runtime {
        pub fn start(history: bool) -> Result<Self> {
            let home = PathBuf::from(
                std::env::var_os("HOME").ok_or_else(|| anyhow::anyhow!("home missing"))?,
            );
            ensure!(home.is_absolute(), "absolute home required");
            let binary = home.join(".local/share/orium-host/bin/orium-monitor");
            let metadata = std::fs::symlink_metadata(&binary)?;
            ensure!(
                metadata.is_file()
                    && !metadata.file_type().is_symlink()
                    && metadata.mode() & 0o022 == 0,
                "private native monitor binary required"
            );
            let mut server = Owned(
                Command::new(&binary)
                    .arg("serve")
                    .stdin(Stdio::piped())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .spawn()?,
            );
            let home_meta = home.metadata()?;
            let runtime = PathBuf::from(format!("/run/user/{}", home_meta.uid()));
            let directory = match std::fs::symlink_metadata(&runtime) {
                Ok(info) => {
                    ensure!(
                        info.is_dir()
                            && !info.file_type().is_symlink()
                            && info.uid() == home_meta.uid()
                            && info.mode() & 0o077 == 0,
                        "unsafe user runtime directory"
                    );
                    runtime.join("orium-monitor")
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                    PathBuf::from(format!("/tmp/orium-monitor-{}", home_meta.uid()))
                }
                Err(error) => return Err(error.into()),
            };
            let socket = directory.join(format!("{}-{}.sock", home_meta.dev(), home_meta.ino()));
            let end = Instant::now() + Duration::from_secs(3);
            loop {
                ensure!(
                    server.0.try_wait()?.is_none(),
                    "shared monitor failed before readiness"
                );
                if let Ok(stream) = std::os::unix::net::UnixStream::connect(&socket) {
                    let mut credentials = std::mem::MaybeUninit::<libc::ucred>::uninit();
                    let mut size = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
                    // SAFETY: live Unix socket and validated-size writable kernel credentials.
                    let valid = unsafe {
                        libc::getsockopt(
                            stream.as_raw_fd(),
                            libc::SOL_SOCKET,
                            libc::SO_PEERCRED,
                            credentials.as_mut_ptr().cast(),
                            &mut size,
                        )
                    } == 0
                        && size as usize == std::mem::size_of::<libc::ucred>();
                    if valid {
                        // SAFETY: getsockopt initialized the correctly sized output above.
                        let credentials = unsafe { credentials.assume_init() };
                        if credentials.pid == server.0.id() as libc::pid_t
                            && credentials.uid == home_meta.uid()
                        {
                            drop(stream);
                            break;
                        }
                    }
                }
                ensure!(Instant::now() < end, "native collector readiness timeout");
                std::thread::sleep(Duration::from_millis(20));
            }
            let recorder = if history {
                Some(Owned(
                    Command::new(&binary)
                        .arg("record")
                        .stdin(Stdio::piped())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .spawn()?,
                ))
            } else {
                None
            };
            Ok(Self {
                recorder,
                server: Some(server),
            })
        }
    }
}
#[cfg(target_os = "linux")]
pub use platform::Runtime;
#[cfg(not(target_os = "linux"))]
pub struct Runtime;
#[cfg(not(target_os = "linux"))]
impl Runtime {
    pub fn start(_: bool) -> Result<Self> {
        anyhow::bail!("native Linux monitor requires Linux")
    }
}
