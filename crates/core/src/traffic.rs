//! Feature payload counters, distinct from encrypted transport/TLS byte totals.
use std::{
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicU32, AtomicU64, Ordering},
    },
    task::{Context, Poll},
};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
#[derive(Default)]
pub(crate) struct Counters {
    pub terminal_sent: AtomicU64,
    pub terminal_received: AtomicU64,
    pub monitor_received: AtomicU64,
    pub tools_received: AtomicU64,
    project_sent: AtomicU64,
    project_received: AtomicU64,
    project_channels: AtomicU32,
}
#[derive(Clone, Copy, Debug, serde::Serialize)]
pub struct Snapshot {
    pub terminal_sent_bytes: u64,
    pub terminal_received_bytes: u64,
    pub monitoring_received_bytes: u64,
    pub tools_received_bytes: u64,
    pub project_sent_bytes: u64,
    pub project_received_bytes: u64,
    pub project_channels: u32,
}
impl Counters {
    pub fn snapshot(&self) -> Snapshot {
        Snapshot {
            terminal_sent_bytes: self.terminal_sent.load(Ordering::Relaxed),
            terminal_received_bytes: self.terminal_received.load(Ordering::Relaxed),
            monitoring_received_bytes: self.monitor_received.load(Ordering::Relaxed),
            tools_received_bytes: self.tools_received.load(Ordering::Relaxed),
            project_sent_bytes: self.project_sent.load(Ordering::Relaxed),
            project_received_bytes: self.project_received.load(Ordering::Relaxed),
            project_channels: self.project_channels.load(Ordering::Relaxed),
        }
    }
}
pub(crate) struct ProjectStream<S> {
    inner: S,
    counters: Arc<Counters>,
}
impl<S> ProjectStream<S> {
    pub fn new(inner: S, counters: Arc<Counters>) -> Self {
        counters.project_channels.fetch_add(1, Ordering::Relaxed);
        Self { inner, counters }
    }
}
impl<S> Drop for ProjectStream<S> {
    fn drop(&mut self) {
        self.counters
            .project_channels
            .fetch_sub(1, Ordering::Relaxed);
    }
}
impl<S: AsyncRead + Unpin> AsyncRead for ProjectStream<S> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buffer: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let before = buffer.filled().len();
        let result = Pin::new(&mut self.inner).poll_read(cx, buffer);
        if matches!(result, Poll::Ready(Ok(()))) {
            self.counters
                .project_sent
                .fetch_add((buffer.filled().len() - before) as u64, Ordering::Relaxed);
        }
        result
    }
}
impl<S: AsyncWrite + Unpin> AsyncWrite for ProjectStream<S> {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bytes: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        let result = Pin::new(&mut self.inner).poll_write(cx, bytes);
        if let Poll::Ready(Ok(n)) = result {
            self.counters
                .project_received
                .fetch_add(n as u64, Ordering::Relaxed);
        }
        result
    }
    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.inner).poll_flush(cx)
    }
    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.inner).poll_shutdown(cx)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    #[tokio::test]
    async fn payload_counts_and_drop_release_channel() {
        let (a, mut b) = tokio::io::duplex(16);
        let counters = Arc::new(Counters::default());
        let mut a = ProjectStream::new(a, counters.clone());
        assert_eq!(counters.snapshot().project_channels, 1);
        a.write_all(b"abc").await.unwrap();
        let mut bytes = [0; 3];
        b.read_exact(&mut bytes).await.unwrap();
        b.write_all(b"def").await.unwrap();
        a.read_exact(&mut bytes).await.unwrap();
        assert_eq!(counters.snapshot().project_received_bytes, 3);
        assert_eq!(counters.snapshot().project_sent_bytes, 3);
        drop(a);
        assert_eq!(counters.snapshot().project_channels, 0);
    }
}
