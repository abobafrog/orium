//! Bounded Linux metric model shared by native Host and the legacy SSH adapter.
//! No daemon, database, privilege changes or synthetic fallback values.
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Snapshot {
    version: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    timestamp_ms: Option<u64>,
    cpu_percent: Option<f64>,
    cores: Vec<Option<f64>>,
    memory_total: Option<u64>,
    memory_available: Option<u64>,
    memory_cached: Option<u64>,
    swap_total: Option<u64>,
    swap_free: Option<u64>,
    disk_total: Option<u64>,
    disk_used: Option<u64>,
    disk_available: Option<u64>,
    load: Vec<f64>,
    uptime_seconds: Option<f64>,
    interfaces: Vec<Interface>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Interface {
    name: String,
    received: u64,
    sent: u64,
    receive_per_second: Option<f64>,
    send_per_second: Option<f64>,
}
fn section<'a>(text: &'a str, name: &str) -> Option<&'a str> {
    let marker = format!("@{name}\n");
    let start = text.find(&marker)? + marker.len();
    let rest = &text[start..];
    Some(rest.split("\n@").next()?.trim())
}
fn finite(value: &str) -> Option<f64> {
    value
        .parse::<f64>()
        .ok()
        .filter(|v| v.is_finite() && *v >= 0.0)
}
fn cpu(line: &str) -> Option<(u64, u64)> {
    let ticks: Vec<u64> = line
        .split_whitespace()
        .skip(1)
        .take(8)
        .map(str::parse)
        .collect::<Result<_, _>>()
        .ok()?;
    if ticks.len() < 4 {
        return None;
    }
    let total = ticks.iter().try_fold(0_u64, |sum, v| sum.checked_add(*v))?;
    let idle = ticks[3].checked_add(*ticks.get(4).unwrap_or(&0))?;
    Some((total, idle))
}
fn usage(a: &str, b: &str) -> Option<f64> {
    let (a_total, a_idle) = cpu(a)?;
    let (b_total, b_idle) = cpu(b)?;
    let total = b_total.checked_sub(a_total)?;
    let idle = b_idle.checked_sub(a_idle)?;
    if total == 0 || idle > total {
        return None;
    }
    Some(100.0 * (total - idle) as f64 / total as f64)
}
fn net(text: &str) -> Vec<(&str, u64, u64)> {
    text.lines()
        .filter_map(|line| {
            let (name, values) = line.split_once(':')?;
            let name = name.trim();
            if name.is_empty()
                || name.len() > 32
                || !name
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"_.-".contains(&c))
            {
                return None;
            }
            let fields: Vec<&str> = values.split_whitespace().take(16).collect();
            Some((
                name,
                fields.first()?.parse().ok()?,
                fields.get(8)?.parse().ok()?,
            ))
        })
        .take(64)
        .collect()
}
pub fn parse(text: &str) -> Option<Snapshot> {
    if text.len() > 32_768 || !text.is_ascii() {
        return None;
    }
    if text.trim_start().starts_with('{') {
        let snapshot: Snapshot = serde_json::from_str(text).ok()?;
        snapshot.validate().ok()?;
        return Some(snapshot);
    }
    let a: Vec<_> = section(text, "cpu_a")?
        .lines()
        .filter(|s| s.starts_with("cpu"))
        .take(129)
        .collect();
    let b: Vec<_> = section(text, "cpu_b")?
        .lines()
        .filter(|s| s.starts_with("cpu"))
        .take(129)
        .collect();
    let cpu_percent = usage(a.first()?, b.first()?);
    let cores = b
        .iter()
        .skip(1)
        .map(|line| {
            let name = line.split_whitespace().next()?;
            let before = a
                .iter()
                .find(|old| old.split_whitespace().next() == Some(name))?;
            usage(before, line)
        })
        .collect();
    let mem = section(text, "mem")?;
    let kb = |name: &str| -> Option<u64> {
        let line = mem
            .lines()
            .find(|line| line.split_whitespace().next() == Some(name))?;
        let mut fields = line.split_whitespace().skip(1);
        let value: u64 = fields.next()?.parse().ok()?;
        if fields.next()? != "kB" {
            return None;
        }
        value.checked_mul(1024)
    };
    let memory_total = kb("MemTotal:").filter(|v| *v > 0);
    let memory_available = kb("MemAvailable:").filter(|v| memory_total.is_some_and(|t| *v <= t));
    let memory_cached = kb("Cached:")
        .and_then(|v| v.checked_add(kb("SReclaimable:")?))
        .and_then(|v| v.checked_sub(kb("Shmem:")?));
    let disk: Vec<_> = section(text, "disk")?
        .lines()
        .nth(1)?
        .split_whitespace()
        .collect();
    let disk_total = disk.get(1)?.parse::<u64>().ok().filter(|v| *v > 0);
    let disk_used = disk
        .get(2)?
        .parse::<u64>()
        .ok()
        .filter(|v| disk_total.is_some_and(|t| *v <= t));
    let disk_available = disk
        .get(3)?
        .parse::<u64>()
        .ok()
        .filter(|v| disk_total.is_some_and(|t| *v <= t));
    let elapsed = finite(section(text, "time_b")?.split_whitespace().next()?)?
        - finite(section(text, "time_a")?.split_whitespace().next()?)?;
    let before = net(section(text, "net_a")?);
    let interfaces = net(section(text, "net_b")?)
        .into_iter()
        .map(|(name, received, sent)| {
            let old = before.iter().find(|(n, _, _)| *n == name);
            let rate = |now: u64, old: Option<u64>| -> Option<f64> {
                if !(0.05..=10.0).contains(&elapsed) {
                    return None;
                }
                Some(now.checked_sub(old?)? as f64 / elapsed)
            };
            Interface {
                name: name.to_string(),
                received,
                sent,
                receive_per_second: rate(received, old.map(|v| v.1)),
                send_per_second: rate(sent, old.map(|v| v.2)),
            }
        })
        .collect();
    Some(Snapshot {
        version: 1,
        timestamp_ms: None,
        cpu_percent,
        cores,
        memory_total,
        memory_available,
        memory_cached,
        swap_total: kb("SwapTotal:"),
        swap_free: kb("SwapFree:"),
        disk_total,
        disk_used,
        disk_available,
        load: section(text, "load")?
            .split_whitespace()
            .take(3)
            .filter_map(finite)
            .collect(),
        uptime_seconds: finite(section(text, "time_b")?.split_whitespace().next()?),
        interfaces,
    })
}

impl Snapshot {
    pub fn validate(&self) -> anyhow::Result<()> {
        use anyhow::ensure;
        let percent =
            |v: Option<f64>| v.is_none_or(|v| v.is_finite() && (0.0..=100.0).contains(&v));
        ensure!(
            self.version == 1
                && percent(self.cpu_percent)
                && self.cores.len() <= 128
                && self.cores.iter().all(|v| percent(*v)),
            "invalid Linux CPU sample"
        );
        ensure!(
            self.interfaces.len() <= 64
                && self.load.len() <= 3
                && self.load.iter().all(|v| v.is_finite() && *v >= 0.0),
            "invalid Linux sample bounds"
        );
        for interface in &self.interfaces {
            ensure!(
                !interface.name.is_empty()
                    && interface.name.len() <= 32
                    && interface
                        .name
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || b"_.-".contains(&c))
                    && [interface.receive_per_second, interface.send_per_second]
                        .iter()
                        .all(|v| v.is_none_or(|n| n.is_finite() && n >= 0.0)),
                "invalid Linux interface"
            );
        }
        ensure!(
            self.memory_available
                .is_none_or(|v| self.memory_total.is_some_and(|t| t > 0 && v <= t)),
            "invalid available RAM"
        );
        ensure!(
            self.disk_used
                .is_none_or(|v| self.disk_total.is_some_and(|t| v <= t))
                && self
                    .disk_available
                    .is_none_or(|v| self.disk_total.is_some_and(|t| v <= t)),
            "invalid disk capacity"
        );
        ensure!(
            self.swap_free
                .is_none_or(|v| self.swap_total.is_some_and(|t| v <= t)),
            "invalid swap"
        );
        Ok(())
    }
    pub fn essential(&mut self) {
        self.interfaces.clear();
        self.disk_total = None;
        self.disk_used = None;
        self.disk_available = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixture() -> String {
        "@time_a\n100.00 0\n@cpu_a\ncpu 100 0 100 800 0 0 0 0\ncpu0 100 0 100 800\n@net_a\neth0: 1000 0 0 0 0 0 0 0 500 0 0 0 0 0 0 0\n@time_b\n100.25 0\n@cpu_b\ncpu 110 0 110 880 0 0 0 0\ncpu0 110 0 110 880\n@net_b\neth0: 1100 0 0 0 0 0 0 0 550 0 0 0 0 0 0 0\n@mem\nMemTotal: 1000 kB\nMemAvailable: 600 kB\nCached: 200 kB\nSReclaimable: 50 kB\nShmem: 10 kB\nSwapTotal: 100 kB\nSwapFree: 90 kB\n@load\n0.1 0.2 0.3 1/100 200\n@disk\nFilesystem 1B-blocks Used Available Use% Mounted\n/dev/vda1 1000 400 500 40% /\n".to_string()
    }
    #[test]
    fn computes_real_deltas_and_keeps_available_distinct_from_free() {
        let p = parse(&fixture()).unwrap();
        assert_eq!(p.cpu_percent, Some(20.0));
        assert_eq!(p.cores, vec![Some(20.0)]);
        assert_eq!(p.memory_available, Some(614400));
        assert_eq!(p.memory_cached, Some(245760));
        assert_eq!(p.interfaces[0].receive_per_second, Some(400.0));
        assert_eq!(p.disk_available, Some(500));
    }
    #[test]
    fn missing_invalid_reset_values_are_not_zero_samples() {
        assert!(parse("invalid").is_none());
        let p = parse(
            &fixture()
                .replace("110 0 110 880", "1 0 1 1")
                .replace("1100 0", "1 0"),
        )
        .unwrap();
        assert!(p.cpu_percent.is_none());
        assert!(p.interfaces[0].receive_per_second.is_none());
        let p = parse(&fixture().replace("MemAvailable: 600 kB", "MemFree: 600 kB")).unwrap();
        assert!(p.memory_available.is_none());
        assert!(parse(&"x".repeat(32769)).is_none());
    }
}

#[cfg(all(target_os = "linux", feature = "collector"))]
pub mod native;
