//! Bounded, read-only inventory of the current account; no argv/environment.
use crate::{ProcessInventory, ProcessMetric};
use anyhow::{Result, ensure};
use std::{
    collections::BTreeMap,
    mem::{MaybeUninit, size_of},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
struct Row {
    metric: ProcessMetric,
    cpu_ns: u64,
}
fn read_after(after_pid: u32) -> Result<(Vec<Row>, bool)> {
    let mut pids = vec![0i32; 4096];
    // SAFETY: writable PID array, bounded buffer size passed in bytes.
    let count = unsafe {
        libc::proc_listallpids(
            pids.as_mut_ptr().cast(),
            (pids.len() * size_of::<i32>()) as i32,
        )
    };
    ensure!(
        count >= 0 && count as usize <= pids.len(),
        "process enumeration failed"
    );
    let truncated = count as usize == pids.len();
    pids.truncate(count as usize);
    pids.sort_unstable();
    // SAFETY: geteuid reads only calling account identity.
    let uid = unsafe { libc::geteuid() };
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let mut result = Vec::new();
    for pid in pids.into_iter().filter(|v| *v > 0 && *v as u32 > after_pid) {
        let mut bsd = MaybeUninit::<libc::proc_bsdinfo>::zeroed();
        // SAFETY: exact public flavor/size and initialized writable buffer.
        let count = unsafe {
            libc::proc_pidinfo(
                pid,
                libc::PROC_PIDTBSDINFO,
                0,
                bsd.as_mut_ptr().cast(),
                size_of::<libc::proc_bsdinfo>() as i32,
            )
        };
        if count != size_of::<libc::proc_bsdinfo>() as i32 {
            continue;
        }
        // SAFETY: exact successful result size checked above.
        let bsd = unsafe { bsd.assume_init() };
        if bsd.pbi_uid != uid {
            continue;
        }
        let mut task = MaybeUninit::<libc::proc_taskinfo>::zeroed();
        // SAFETY: exact public flavor/size, checked before reading below.
        let count = unsafe {
            libc::proc_pidinfo(
                pid,
                libc::PROC_PIDTASKINFO,
                0,
                task.as_mut_ptr().cast(),
                size_of::<libc::proc_taskinfo>() as i32,
            )
        };
        if count != size_of::<libc::proc_taskinfo>() as i32 {
            continue;
        }
        let task = unsafe { task.assume_init() };
        let raw = if bsd.pbi_name[0] != 0 {
            &bsd.pbi_name[..]
        } else {
            &bsd.pbi_comm[..]
        };
        let name = String::from_utf8_lossy(
            &raw.iter()
                .take_while(|v| **v != 0)
                .map(|v| *v as u8)
                .collect::<Vec<_>>(),
        )
        .chars()
        .filter(|c| !c.is_control())
        .take(64)
        .collect::<String>();
        let start = bsd
            .pbi_start_tvsec
            .saturating_mul(1000000)
            .saturating_add(bsd.pbi_start_tvusec);
        result.push(Row {
            cpu_ns: super::mach_nanoseconds(
                task.pti_total_user.saturating_add(task.pti_total_system),
            )
            .ok_or_else(|| anyhow::anyhow!("timebase unavailable"))?,
            metric: ProcessMetric {
                pid: pid as u32,
                name,
                start_time_us: start,
                cpu_percent: None,
                rss_bytes: task.pti_resident_size,
                threads: u32::try_from(task.pti_threadnum).ok(),
                uptime_seconds: now.checked_sub(bsd.pbi_start_tvsec),
                state: match bsd.pbi_status {
                    1 => "idle",
                    2 => "running",
                    3 => "sleeping",
                    4 => "stopped",
                    5 => "zombie",
                    _ => "unknown",
                }
                .into(),
            },
        });
        if result.len() == 1024 {
            return Ok((result, true));
        }
    }
    Ok((result, truncated))
}
fn sample(after_pid: u32) -> Result<(Vec<Row>, bool)> {
    let (before, truncated) = read_after(after_pid)?;
    let start = Instant::now();
    let previous: BTreeMap<_, _> = before
        .into_iter()
        .map(|r| ((r.metric.pid, r.metric.start_time_us), r.cpu_ns))
        .collect();
    std::thread::sleep(Duration::from_millis(500));
    let (mut current, next_truncated) = read_after(after_pid)?;
    let elapsed = start.elapsed().as_secs_f64();
    for row in &mut current {
        // CPU counters converted from Mach absolute time units before deltas.
        // PID plus start timestamp prevents reuse from producing a false rate.
        row.metric.cpu_percent = previous
            .get(&(row.metric.pid, row.metric.start_time_us))
            .and_then(|old| row.cpu_ns.checked_sub(*old))
            .map(|n| n as f64 / 1e9 / elapsed * 100.0);
    }
    Ok((current, truncated || next_truncated))
}
pub fn inventory() -> Result<ProcessInventory> {
    let (mut current, truncated) = sample(0)?;
    current.sort_by(|a, b| {
        b.metric
            .cpu_percent
            .unwrap_or(-1.0)
            .total_cmp(&a.metric.cpu_percent.unwrap_or(-1.0))
            .then_with(|| b.metric.rss_bytes.cmp(&a.metric.rss_bytes))
    });
    let observed = current.len();
    current.truncate(80);
    Ok(ProcessInventory {
        version: 1,
        timestamp_ms: SystemTime::now()
            .duration_since(UNIX_EPOCH)?
            .as_millis()
            .try_into()?,
        observed_processes: observed as u32,
        truncated: truncated || observed > 80,
        processes: current.into_iter().map(|r| r.metric).collect(),
    })
}

pub fn memory_inventory() -> Result<crate::MemoryProcessInventory> {
    let (mut current, truncated) = sample(0)?;
    current.sort_by(|a, b| {
        b.metric
            .rss_bytes
            .cmp(&a.metric.rss_bytes)
            .then_with(|| a.metric.pid.cmp(&b.metric.pid))
    });
    let observed = current.len();
    current.truncate(50);
    let protected_pids = current
        .iter()
        .filter(|row| super::control::protected_for_review(row.metric.pid))
        .map(|row| row.metric.pid)
        .collect();
    let inventory = crate::MemoryProcessInventory {
        version: 1,
        timestamp_ms: SystemTime::now()
            .duration_since(UNIX_EPOCH)?
            .as_millis()
            .try_into()?,
        observed_processes: observed as u32,
        truncated: truncated || observed > 50,
        processes: current.into_iter().map(|row| row.metric).collect(),
        sort_order: "rss".into(),
        protected_pids,
    };
    inventory.validate()?;
    Ok(inventory)
}

pub fn page(after_pid: u32) -> Result<crate::ProcessPage> {
    let (current, truncated) = sample(after_pid)?;
    let observed = current.len();
    let mut processes: Vec<_> = current.into_iter().map(|r| r.metric).collect();
    processes.sort_by_key(|r| r.pid);
    processes.truncate(50);
    let next_pid = if observed > 50 || truncated {
        processes.last().map(|p| p.pid)
    } else {
        None
    };
    let page = crate::ProcessPage {
        version: 1,
        timestamp_ms: SystemTime::now()
            .duration_since(UNIX_EPOCH)?
            .as_millis()
            .try_into()?,
        observed_processes: observed as u32,
        truncated,
        after_pid,
        next_pid,
        processes,
    };
    page.validate()?;
    Ok(page)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn memory_review_is_bounded_sorted_and_only_advisory() -> Result<()> {
        let result = memory_inventory()?;
        result.validate()?;
        let bytes = serde_json::to_vec(&result)?;
        ensure!(bytes.len() <= 32768, "memory review output too large");
        let roundtrip: crate::MemoryProcessInventory = serde_json::from_slice(&bytes)?;
        roundtrip.validate()?;
        ensure!(
            super::super::control::protected_for_review(std::process::id()),
            "collector not protected"
        );
        let mut bad = roundtrip;
        bad.protected_pids = vec![u32::MAX];
        ensure!(bad.validate().is_err(), "unknown protected PID accepted");
        Ok(())
    }
    #[test]
    fn cursor_pages_cover_real_current_process_without_reusing_cursor() -> Result<()> {
        let mut after = 0;
        let mut found = false;
        for _ in 0..64 {
            let page = page(after)?;
            page.validate()?;
            found |= page.processes.iter().any(|p| p.pid == std::process::id());
            if let Some(next) = page.next_pid {
                ensure!(next > after, "cursor repeated");
                after = next;
            } else {
                ensure!(found, "current process absent across native pages");
                return Ok(());
            }
        }
        anyhow::bail!("native inventory exceeded bounded test pagination")
    }
    #[test]
    fn process_cpu_units_and_read_only_identity() -> Result<()> {
        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let cancelled = stop.clone();
        let busy = std::thread::spawn(move || {
            let mut n = 1u64;
            while !cancelled.load(std::sync::atomic::Ordering::Relaxed) {
                n = std::hint::black_box(n.wrapping_mul(3).wrapping_add(1));
            }
            n
        });
        // The global inventory scans at most 1024 user processes. A new
        // test PID can fall outside that window on a busy simulator host.
        let result = page(std::process::id().saturating_sub(1));
        stop.store(true, std::sync::atomic::Ordering::Relaxed);
        let _ = busy.join();
        let result = result?;
        result.validate()?;
        let own = result
            .processes
            .iter()
            .find(|p| p.pid == std::process::id())
            .ok_or_else(|| anyhow::anyhow!("busy own process missing"))?;
        ensure!(
            own.cpu_percent
                .is_some_and(|cpu| (10.0..=200.0).contains(&cpu)),
            "CPU units inconsistent with a busy thread"
        );
        ensure!(
            own.rss_bytes > 0 && own.threads.is_some_and(|n| n > 0),
            "native process counters missing"
        );
        Ok(())
    }
}
