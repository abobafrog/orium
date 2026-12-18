//! ORIUM metric units and platform isolation. Unknown values are Option, never
//! invented zeroes. Collector counters stay separate from memory-pressure policy.
use serde::{Deserialize, Serialize};
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Cpu {
    pub user: f64,
    pub system: f64,
    pub idle: f64,
    pub busy: f64,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CpuSample {
    pub total: Cpu,
    pub cores: Vec<Cpu>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Memory {
    pub total_bytes: u64,
    pub free_bytes: u64,
    pub active_bytes: u64,
    pub inactive_bytes: u64,
    pub wired_bytes: u64,
    pub compressed_bytes: u64,
    pub purgeable_bytes: u64,
    pub file_backed_bytes: Option<u64>,
    pub available_estimate_bytes: Option<u64>,
    pub swap: Option<Swap>,
    pub pressure: Option<String>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Swap {
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub available_bytes: u64,
    pub encrypted: bool,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Volume {
    pub persistent_id: Option<String>,
    pub mount: String,
    pub filesystem: String,
    pub total_bytes: u64,
    pub available_bytes: u64,
    pub read_only: bool,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Disk {
    pub total_bytes: u64,
    pub available_bytes: u64,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NetworkInterface {
    pub index: u16,
    pub name: String,
    pub up: bool,
    pub loopback: bool,
    pub received_bytes: u64,
    pub sent_bytes: u64,
    pub receive_bytes_per_second: Option<f64>,
    pub send_bytes_per_second: Option<f64>,
    pub input_errors: u64,
    pub output_errors: u64,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Battery {
    pub charge_percent: Option<f64>,
    pub charging: Option<bool>,
    pub external_power: Option<bool>,
    pub health: Option<String>,
    pub cycle_count: Option<u32>,
    pub temperature_c: Option<f64>,
    pub voltage_mv: Option<i64>,
    pub current_ma: Option<i64>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DiskIo {
    pub id: u64,
    pub read_bytes: Option<u64>,
    pub written_bytes: Option<u64>,
    pub read_operations: Option<u64>,
    pub write_operations: Option<u64>,
    pub read_bytes_per_second: Option<f64>,
    pub write_bytes_per_second: Option<f64>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProcessMetric {
    pub pid: u32,
    pub name: String,
    pub start_time_us: u64,
    pub cpu_percent: Option<f64>,
    pub rss_bytes: u64,
    pub threads: Option<u32>,
    pub uptime_seconds: Option<u64>,
    pub state: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProcessInventory {
    pub version: u8,
    pub timestamp_ms: u64,
    pub observed_processes: u32,
    pub truncated: bool,
    pub processes: Vec<ProcessMetric>,
}
/// Bounded RSS ranking for explicit memory-recovery review, never automatic killing.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MemoryProcessInventory {
    pub version: u8,
    pub timestamp_ms: u64,
    pub observed_processes: u32,
    pub truncated: bool,
    pub processes: Vec<ProcessMetric>,
    pub sort_order: String,
    pub protected_pids: Vec<u32>,
}
impl MemoryProcessInventory {
    pub fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(
            self.sort_order == "rss" && self.processes.len() <= 50,
            "invalid memory ranking"
        );
        anyhow::ensure!(
            self.processes
                .windows(2)
                .all(|p| p[0].rss_bytes >= p[1].rss_bytes),
            "unordered memory ranking"
        );
        let ids: std::collections::BTreeSet<_> = self.processes.iter().map(|p| p.pid).collect();
        let protected: std::collections::BTreeSet<_> =
            self.protected_pids.iter().copied().collect();
        anyhow::ensure!(
            ids.len() == self.processes.len()
                && protected.len() == self.protected_pids.len()
                && protected.is_subset(&ids),
            "invalid protected identities"
        );
        ProcessInventory {
            version: self.version,
            timestamp_ms: self.timestamp_ms,
            observed_processes: self.observed_processes,
            truncated: self.truncated,
            processes: self.processes.clone(),
        }
        .validate()
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProcessPage {
    pub version: u8,
    pub timestamp_ms: u64,
    pub observed_processes: u32,
    pub truncated: bool,
    pub after_pid: u32,
    pub next_pid: Option<u32>,
    pub processes: Vec<ProcessMetric>,
}
impl ProcessPage {
    pub fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(self.processes.len() <= 80, "process page too large");
        let mut previous = self.after_pid;
        for process in &self.processes {
            anyhow::ensure!(process.pid > previous, "process cursor did not advance");
            previous = process.pid;
        }
        anyhow::ensure!(
            self.next_pid
                .is_none_or(|pid| pid == previous && pid > self.after_pid),
            "invalid next process cursor"
        );
        ProcessInventory {
            version: self.version,
            timestamp_ms: self.timestamp_ms,
            observed_processes: self.observed_processes,
            truncated: self.truncated,
            processes: self.processes.clone(),
        }
        .validate()
    }
}
impl ProcessInventory {
    pub fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(
            self.version == 1 && self.processes.len() <= 128,
            "invalid process inventory"
        );
        for p in &self.processes {
            anyhow::ensure!(
                p.pid > 0 && p.name.len() <= 256 && !p.name.chars().any(char::is_control),
                "invalid process identity"
            );
            if let Some(cpu) = p.cpu_percent {
                anyhow::ensure!(
                    cpu.is_finite() && (0.0..=12800.0).contains(&cpu),
                    "invalid process CPU"
                );
            }
        }
        Ok(())
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct HubResources {
    pub subscribers: u32,
    pub sample_count: u64,
    pub uptime_ms: u64,
    pub pending_history_samples: u32,
    pub history_database_bytes: Option<u64>,
    pub storage_healthy: bool,
    pub rules_healthy: bool,
}
/// Distinct memory concepts from public libproc; values are never added together.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CollectorResources {
    pub pid: u32,
    pub rss_bytes: u64,
    pub physical_footprint_bytes: Option<u64>,
    pub threads: Option<u32>,
    pub cpu_time_ns: u64,
    pub start_time_us: Option<u64>,
    pub cpu_percent: Option<f64>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct HostProcesses {
    pub gui: Option<CollectorResources>,
    pub helpers: Vec<CollectorResources>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Snapshot {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub linux: Option<linux_portable::Snapshot>,
    pub version: u8,
    pub timestamp_ms: u64,
    pub cpu: Option<CpuSample>,
    pub memory: Option<Memory>,
    pub root_disk: Option<Disk>,
    pub volumes: Option<Vec<Volume>>,
    pub disk_io: Option<Vec<DiskIo>>,
    pub load_average: Option<[f64; 3]>,
    pub network: Option<Vec<NetworkInterface>>,
    pub battery: Option<Battery>,
    pub collector_resources: Option<CollectorResources>,
    pub hub_resources: Option<HubResources>,
    pub host_processes: Option<HostProcesses>,
}
impl Snapshot {
    pub fn validate(&self) -> anyhow::Result<()> {
        if let Some(linux) = &self.linux {
            linux.validate()?;
        }
        anyhow::ensure!(self.version == 1, "unsupported monitor version");
        if let Some(devices) = &self.disk_io {
            anyhow::ensure!(devices.len() <= 16, "too many storage devices");
            for device in devices {
                for rate in [device.read_bytes_per_second, device.write_bytes_per_second]
                    .into_iter()
                    .flatten()
                {
                    anyhow::ensure!(rate.is_finite() && rate >= 0.0, "invalid storage rate");
                }
            }
        }
        if let Some(volumes) = &self.volumes {
            anyhow::ensure!(volumes.len() <= 16, "too many volumes");
            for v in volumes {
                anyhow::ensure!(
                    v.mount.len() <= 256
                        && !v.mount.chars().any(char::is_control)
                        && v.filesystem.len() <= 32
                        && v.available_bytes <= v.total_bytes,
                    "invalid volume"
                );
            }
        }
        if let Some(network) = &self.network {
            anyhow::ensure!(network.len() <= 64, "too many network interfaces");
            for interface in network {
                anyhow::ensure!(
                    !interface.name.is_empty()
                        && interface.name.len() <= 31
                        && interface
                            .name
                            .bytes()
                            .all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-'),
                    "invalid interface name"
                );
                for rate in [
                    interface.receive_bytes_per_second,
                    interface.send_bytes_per_second,
                ]
                .into_iter()
                .flatten()
                {
                    anyhow::ensure!(rate.is_finite() && rate >= 0.0, "invalid network rate");
                }
            }
        }
        if let Some(battery) = &self.battery {
            if let Some(value) = battery.charge_percent {
                anyhow::ensure!(
                    value.is_finite() && (0.0..=100.0).contains(&value),
                    "invalid battery charge"
                );
            }
            if let Some(health) = &battery.health {
                anyhow::ensure!(
                    ["Good", "Fair", "Poor", "Check Battery"].contains(&health.as_str()),
                    "invalid battery health"
                );
            }
        }
        if let Some(cpu) = &self.cpu {
            anyhow::ensure!(
                !cpu.cores.is_empty() && cpu.cores.len() <= 128,
                "CPU count out of bounds"
            );
            for value in std::iter::once(&cpu.total).chain(cpu.cores.iter()) {
                for n in [value.user, value.system, value.idle, value.busy] {
                    anyhow::ensure!(
                        n.is_finite() && (0.0..=100.001).contains(&n),
                        "invalid CPU percentage"
                    );
                }
                anyhow::ensure!(
                    (value.user + value.system + value.idle - 100.0).abs() < 0.1,
                    "CPU fractions inconsistent"
                );
            }
        }
        if let Some(memory) = &self.memory {
            if let Some(level) = &memory.pressure {
                anyhow::ensure!(
                    ["normal", "warning", "critical"].contains(&level.as_str()),
                    "invalid pressure"
                );
            }
            if let Some(swap) = &memory.swap {
                anyhow::ensure!(
                    swap.used_bytes <= swap.total_bytes && swap.available_bytes <= swap.total_bytes,
                    "invalid swap"
                );
            }
            anyhow::ensure!(
                memory.total_bytes > 0 && memory.free_bytes <= memory.total_bytes,
                "invalid memory counters"
            );
        }
        if let Some(disk) = &self.root_disk {
            anyhow::ensure!(
                disk.available_bytes <= disk.total_bytes,
                "invalid disk capacity"
            );
        }
        if let Some(load) = self.load_average {
            anyhow::ensure!(
                load.iter().all(|n| n.is_finite() && *n >= 0.0),
                "invalid load average"
            );
        }
        Ok(())
    }
}
/// A counter reset/core-count change has no trustworthy rate for that interval.
pub fn cpu_delta(before: &[[u32; 4]], after: &[[u32; 4]]) -> Option<CpuSample> {
    if before.is_empty() || before.len() != after.len() || before.len() > 128 {
        return None;
    }
    let mut sum = [0u64; 4];
    let mut cores = Vec::new();
    for (old, new) in before.iter().zip(after) {
        let mut delta = [0u64; 4];
        for i in 0..4 {
            let value = new[i].wrapping_sub(old[i]);
            if value > i32::MAX as u32 {
                return None;
            }
            delta[i] = u64::from(value);
            sum[i] += delta[i];
        }
        cores.push(percent(delta)?);
    }
    Some(CpuSample {
        total: percent(sum)?,
        cores,
    })
}
fn percent(ticks: [u64; 4]) -> Option<Cpu> {
    let total = ticks.iter().sum::<u64>() as f64;
    if total == 0.0 {
        return None;
    }
    let user = (ticks[0] + ticks[3]) as f64 * 100.0 / total;
    let system = ticks[1] as f64 * 100.0 / total;
    let idle = ticks[2] as f64 * 100.0 / total;
    Some(Cpu {
        user,
        system,
        idle,
        busy: user + system,
    })
}
#[cfg(feature = "store")]
pub mod history;
#[cfg(all(target_os = "macos", feature = "collector"))]
pub mod macos;

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn memory_review_rejects_unsorted_duplicate_and_unknown_protected_pids() {
        let row = ProcessMetric {
            pid: 10,
            name: "fixture".into(),
            start_time_us: 1,
            cpu_percent: None,
            rss_bytes: 1024,
            threads: None,
            uptime_seconds: None,
            state: "sleeping".into(),
        };
        let mut inventory = MemoryProcessInventory {
            version: 1,
            timestamp_ms: 1,
            observed_processes: 1,
            truncated: false,
            processes: vec![row.clone()],
            sort_order: "rss".into(),
            protected_pids: vec![10],
        };
        inventory.validate().unwrap();
        inventory.protected_pids = vec![99];
        assert!(inventory.validate().is_err());
        inventory.protected_pids = vec![10, 10];
        assert!(inventory.validate().is_err());
        inventory.protected_pids.clear();
        inventory.processes.push(row.clone());
        assert!(inventory.validate().is_err());
        inventory.processes[1].pid = 11;
        inventory.processes[1].rss_bytes = 2048;
        assert!(inventory.validate().is_err());
        inventory.processes.reverse();
        inventory.validate().unwrap();
        inventory.sort_order = "cpu".into();
        assert!(inventory.validate().is_err());
        inventory.processes = vec![row; 51];
        assert!(inventory.validate().is_err());
    }
    #[test]
    fn deltas_and_resets() {
        assert!(cpu_delta(&[], &[]).is_none());
        assert!(cpu_delta(&[[1, 2, 3, 4]], &[[1, 2, 3, 4]]).is_none());
        let value = cpu_delta(&[[0; 4]], &[[2, 1, 7, 0]]).unwrap();
        assert_eq!(value.total.busy, 30.0);
        assert_eq!(value.total.idle, 70.0);
        assert!(cpu_delta(&[[100, 0, 0, 0]], &[[1, 0, 1, 0]]).is_none());
        assert!(cpu_delta(&[[0; 4]], &[[1; 4], [2; 4]]).is_none());
        assert!(cpu_delta(&[[u32::MAX, 0, 0, 0]], &[[1, 0, 2, 0]]).is_some());
    }
}

#[cfg(all(
    any(target_os = "macos", target_os = "linux"),
    feature = "collector",
    feature = "store"
))]
pub mod hub;

pub mod wire;

pub mod alerts;
pub mod series;

#[cfg(all(target_os = "macos", feature = "collector", feature = "store"))]
pub mod host_information;

pub mod linux_portable;

pub mod windows;
