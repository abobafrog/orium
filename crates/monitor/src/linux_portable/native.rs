//! Read-only Linux kernel APIs. No shell, external command, invented Mach fields or route changes.
use super::{Interface, Snapshot, finite, net, usage};
use anyhow::{Result, ensure};
use std::{
    io::Read,
    time::{Instant, SystemTime, UNIX_EPOCH},
};
fn read(path: &str, limit: usize) -> Result<String> {
    let mut bytes = Vec::new();
    std::fs::File::open(path)?
        .take((limit + 1) as u64)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= limit, "kernel counter input too large");
    Ok(String::from_utf8(bytes)?)
}
struct Counters {
    cpu: String,
    net: String,
    at: Instant,
}
impl Counters {
    fn read(essential: bool) -> Result<Self> {
        let raw = read("/proc/stat", 256 * 1024)?;
        let cpu = raw
            .lines()
            .take_while(|line| line.starts_with("cpu"))
            .take(129)
            .collect::<Vec<_>>()
            .join("\n");
        ensure!(
            !cpu.is_empty() && cpu.len() <= 24576,
            "invalid CPU counters"
        );
        Ok(Self {
            cpu,
            net: if essential {
                String::new()
            } else {
                read("/proc/net/dev", 65536)?
            },
            at: Instant::now(),
        })
    }
}
fn kb(mem: &str, name: &str) -> Option<u64> {
    let mut fields = mem
        .lines()
        .find(|line| line.split_whitespace().next() == Some(name))?
        .split_whitespace()
        .skip(1);
    let value: u64 = fields.next()?.parse().ok()?;
    if fields.next()? != "kB" {
        return None;
    };
    value.checked_mul(1024)
}
fn disk() -> Option<(u64, u64, u64)> {
    let mut value = std::mem::MaybeUninit::<libc::statvfs>::uninit();
    // SAFETY: static NUL-terminated root path, writable statvfs output initialized on success.
    if unsafe { libc::statvfs(c"/".as_ptr(), value.as_mut_ptr()) } != 0 {
        return None;
    }
    // SAFETY: statvfs reported successful initialization.
    let value = unsafe { value.assume_init() };
    let block = value.f_frsize;
    Some((
        value.f_blocks.checked_mul(block)?,
        value
            .f_blocks
            .checked_sub(value.f_bfree)?
            .checked_mul(block)?,
        value.f_bavail.checked_mul(block)?,
    ))
}
pub struct Collector {
    previous: Counters,
}
impl Collector {
    pub fn new() -> Result<Self> {
        Ok(Self {
            previous: Counters::read(true)?,
        })
    }
    pub fn sample(&mut self) -> Result<Snapshot> {
        self.sample_scoped(false)
    }
    pub fn sample_scoped(&mut self, essential: bool) -> Result<Snapshot> {
        let current = Counters::read(essential)?;
        let elapsed = current.at.duration_since(self.previous.at).as_secs_f64();
        let before: Vec<_> = self.previous.cpu.lines().collect();
        let now: Vec<_> = current.cpu.lines().collect();
        let cpu_percent = usage(
            before
                .first()
                .ok_or_else(|| anyhow::anyhow!("CPU unavailable"))?,
            now.first()
                .ok_or_else(|| anyhow::anyhow!("CPU unavailable"))?,
        );
        let cores = now
            .iter()
            .skip(1)
            .map(|line| {
                let name = line.split_whitespace().next()?;
                let old = before
                    .iter()
                    .find(|old| old.split_whitespace().next() == Some(name))?;
                usage(old, line)
            })
            .collect();
        let oldnet = net(&self.previous.net);
        let interfaces = net(&current.net)
            .into_iter()
            .map(|(name, received, sent)| {
                let old = oldnet.iter().find(|(old, _, _)| *old == name);
                let rate = |now: u64, previous: Option<u64>| {
                    if !(0.05..=120.0).contains(&elapsed) {
                        return None;
                    }
                    Some(now.checked_sub(previous?)? as f64 / elapsed)
                };
                Interface {
                    name: name.into(),
                    received,
                    sent,
                    receive_per_second: rate(received, old.map(|v| v.1)),
                    send_per_second: rate(sent, old.map(|v| v.2)),
                }
            })
            .collect();
        let memory = read("/proc/meminfo", 32768)?;
        let total = kb(&memory, "MemTotal:").filter(|v| *v > 0);
        let space = if essential { None } else { disk() };
        let snapshot = Snapshot {
            version: 1,
            timestamp_ms: Some(
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)?
                    .as_millis()
                    .try_into()?,
            ),
            cpu_percent,
            cores,
            memory_total: total,
            memory_available: kb(&memory, "MemAvailable:")
                .filter(|v| total.is_some_and(|t| *v <= t)),
            memory_cached: kb(&memory, "Cached:")
                .and_then(|v| v.checked_add(kb(&memory, "SReclaimable:")?))
                .and_then(|v| v.checked_sub(kb(&memory, "Shmem:")?)),
            swap_total: kb(&memory, "SwapTotal:"),
            swap_free: kb(&memory, "SwapFree:"),
            disk_total: space.map(|v| v.0),
            disk_used: space.map(|v| v.1),
            disk_available: space.map(|v| v.2),
            load: read("/proc/loadavg", 1024)?
                .split_whitespace()
                .take(3)
                .filter_map(finite)
                .collect(),
            uptime_seconds: read("/proc/uptime", 1024)?
                .split_whitespace()
                .next()
                .and_then(finite),
            interfaces,
        };
        self.previous = current;
        Ok(snapshot)
    }
}
/// Adapter for the shared hub; unavailable Mach-only groups stay None.
pub struct HubCollector {
    collector: Collector,
}
impl HubCollector {
    pub fn new() -> Result<Self> {
        Ok(Self {
            collector: Collector::new()?,
        })
    }
    pub fn sample_scoped(&mut self, essential: bool) -> Result<crate::Snapshot> {
        let mut sample = self.collector.sample_scoped(essential)?;
        if essential {
            sample.essential();
        }
        sample.validate()?;
        Ok(crate::Snapshot {
            version: 1,
            timestamp_ms: sample
                .timestamp_ms
                .ok_or_else(|| anyhow::anyhow!("timestamp missing"))?,
            linux: Some(sample),
            cpu: None,
            memory: None,
            root_disk: None,
            volumes: None,
            disk_io: None,
            load_average: None,
            network: None,
            battery: None,
            collector_resources: None,
            hub_resources: None,
            host_processes: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn real_kernel_collection_has_no_mach_fallbacks() -> Result<()> {
        let mut collector = Collector::new()?;
        std::thread::sleep(std::time::Duration::from_millis(100));
        let sample = collector.sample()?;
        ensure!(sample.memory_total.is_some_and(|v| v > 0), "no native RAM");
        ensure!(sample.memory_available.is_some(), "no native available RAM");
        ensure!(sample.cpu_percent.is_some(), "no CPU delta");
        ensure!(
            sample.disk_total.is_some_and(|v| v > 0),
            "no statvfs root volume"
        );
        ensure!(
            serde_json::to_vec(&sample)?.len() <= 32768,
            "wire size exceeded"
        );
        Ok(())
    }
}
