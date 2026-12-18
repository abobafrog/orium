//! Read-only Win32 snapshot. Missing counters stay absent; no WMI or process control.
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Snapshot {
    pub version: u8,
    pub timestamp_ms: u64,
    pub cpu_percent: Option<f64>,
    pub memory_total: Option<u64>,
    pub memory_available: Option<u64>,
    pub disk_total: Option<u64>,
    pub disk_available: Option<u64>,
    pub disk_root: Option<String>,
    pub uptime_seconds: u64,
}
impl Snapshot {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.version == 1 && self.timestamp_ms <= 253402300799000,
            "invalid Windows snapshot"
        );
        ensure!(
            self.cpu_percent
                .is_none_or(|v| v.is_finite() && (0.0..=100.0).contains(&v)),
            "invalid CPU"
        );
        for (total, available) in [
            (self.memory_total, self.memory_available),
            (self.disk_total, self.disk_available),
        ] {
            ensure!(
                match (total, available) {
                    (Some(t), Some(a)) => t > 0 && a <= t,
                    (None, None) => true,
                    _ => false,
                },
                "invalid byte counters"
            );
        }
        ensure!(
            self.disk_root.as_ref().is_none_or(|s| {
                let b = s.as_bytes();
                b.len() == 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && b[2] == b'\\'
            }),
            "invalid system volume"
        );
        Ok(())
    }
}
// FILETIME values are cumulative. Kernel time includes idle time.
#[cfg(any(windows, test))]
fn cpu_delta(before: [u64; 3], after: [u64; 3]) -> Option<f64> {
    let idle = after[0].checked_sub(before[0])?;
    let total = after[1]
        .checked_sub(before[1])?
        .checked_add(after[2].checked_sub(before[2])?)?;
    (total > 0 && idle <= total).then(|| 100.0 * (total - idle) as f64 / total as f64)
}
#[cfg(windows)]
pub fn collect() -> Result<Snapshot> {
    use std::{
        mem::size_of,
        time::{Duration, SystemTime, UNIX_EPOCH},
    };
    #[repr(C)]
    #[derive(Default, Clone, Copy)]
    struct FileTime {
        low: u32,
        high: u32,
    }
    #[repr(C)]
    #[derive(Default)]
    struct Memory {
        length: u32,
        load: u32,
        total_phys: u64,
        avail_phys: u64,
        total_page: u64,
        avail_page: u64,
        total_virtual: u64,
        avail_virtual: u64,
        avail_extended: u64,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetSystemTimes(idle: *mut FileTime, kernel: *mut FileTime, user: *mut FileTime) -> i32;
        fn GlobalMemoryStatusEx(memory: *mut Memory) -> i32;
        fn GetWindowsDirectoryW(buffer: *mut u16, size: u32) -> u32;
        fn GetDiskFreeSpaceExW(
            path: *const u16,
            available: *mut u64,
            total: *mut u64,
            free: *mut u64,
        ) -> i32;
        fn GetTickCount64() -> u64;
    }
    fn times() -> Option<[u64; 3]> {
        let (mut idle, mut kernel, mut user) = (
            FileTime::default(),
            FileTime::default(),
            FileTime::default(),
        );
        // SAFETY: three writable FILETIME buffers with the documented C layout.
        if unsafe { GetSystemTimes(&mut idle, &mut kernel, &mut user) } == 0 {
            return None;
        }
        Some([idle, kernel, user].map(|t| (u64::from(t.high) << 32) | u64::from(t.low)))
    }

    let before = times();
    std::thread::sleep(Duration::from_millis(250));
    let cpu_percent = before.zip(times()).and_then(|(a, b)| cpu_delta(a, b));
    let mut memory = Memory {
        length: size_of::<Memory>() as u32,
        ..Default::default()
    };
    // SAFETY: initialized writable MEMORYSTATUSEX including dwLength.
    let memory_ok = unsafe { GlobalMemoryStatusEx(&mut memory) } != 0;
    let mut path = [0u16; 260];
    // SAFETY: bounded UTF-16 output buffer; return length checked below.
    let length = unsafe { GetWindowsDirectoryW(path.as_mut_ptr(), path.len() as u32) } as usize;
    let mut total = 0;
    let mut available = 0;
    let mut free = 0;
    let root = if length >= 3
        && length < path.len()
        && path[0] <= 127
        && (path[0] as u8).is_ascii_alphabetic()
        && path[1] == 58
        && path[2] == 92
    {
        path[3] = 0;
        Some(String::from_utf16(&path[..3])?)
    } else {
        None
    };
    // SAFETY: root is a null-terminated local drive path; output pointers are writable.
    let disk_ok = root.is_some()
        && unsafe { GetDiskFreeSpaceExW(path.as_ptr(), &mut available, &mut total, &mut free) }
            != 0;
    let snapshot = Snapshot {
        version: 1,
        timestamp_ms: SystemTime::now()
            .duration_since(UNIX_EPOCH)?
            .as_millis()
            .try_into()?,
        cpu_percent,
        memory_total: memory_ok.then_some(memory.total_phys),
        memory_available: memory_ok.then_some(memory.avail_phys),
        disk_total: disk_ok.then_some(total),
        disk_available: disk_ok.then_some(available),
        disk_root: root,
        // SAFETY: no arguments or caller-owned memory.
        uptime_seconds: unsafe { GetTickCount64() } / 1000,
    };
    snapshot.validate()?;
    Ok(snapshot)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(windows)]
    #[test]
    fn native_snapshot_has_real_memory_and_monotonic_uptime() {
        let a = collect().unwrap();
        let b = collect().unwrap();
        assert!(a.memory_total.is_some_and(|v| v > 0));
        assert!(b.uptime_seconds >= a.uptime_seconds);
        assert!(serde_json::to_vec(&b).unwrap().len() < 8192);
    }
    #[test]
    fn kernel_includes_idle_and_reset_is_unavailable() {
        assert_eq!(cpu_delta([10, 20, 10], [30, 70, 60]), Some(80.0));
        assert_eq!(cpu_delta([0, 0, 0], [0, 0, 0]), None);
        assert_eq!(cpu_delta([10, 20, 10], [9, 70, 60]), None);
        assert_eq!(cpu_delta([0, 0, 0], [101, 50, 50]), None);
    }
    #[test]
    fn missing_metrics_remain_missing_and_invalid_counters_fail() {
        let mut s = Snapshot {
            version: 1,
            timestamp_ms: 1,
            cpu_percent: None,
            memory_total: None,
            memory_available: None,
            disk_total: None,
            disk_available: None,
            disk_root: None,
            uptime_seconds: 1,
        };
        s.validate().unwrap();
        s.memory_total = Some(100);
        assert!(s.validate().is_err());
        s.memory_available = Some(101);
        assert!(s.validate().is_err());
        s.memory_available = Some(90);
        s.validate().unwrap();
        s.cpu_percent = Some(f64::NAN);
        assert!(s.validate().is_err());
    }
}
