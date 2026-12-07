pub mod control;
mod network;
mod power;
mod pressure;
pub mod processes;
mod storage;
mod volumes;
// Public Mach/sysctl/statvfs APIs only. All platform FFI lives in this module.
use crate::{Disk, Memory, Snapshot, cpu_delta};
use anyhow::{Result, ensure};
use std::{
    mem::{MaybeUninit, size_of},
    time::{SystemTime, UNIX_EPOCH},
};
unsafe extern "C" {
    fn mach_timebase_info(info: *mut MachTimebase) -> i32;
    fn mach_host_self() -> libc::mach_port_t;
    static mach_task_self_: libc::mach_port_t;
    fn mach_port_deallocate(
        task: libc::mach_port_t,
        name: libc::mach_port_t,
    ) -> libc::kern_return_t;
}
#[repr(C)]
struct MachTimebase {
    numer: u32,
    denom: u32,
}
struct Host(libc::mach_port_t);
impl Drop for Host {
    fn drop(&mut self) {
        // SAFETY: this is the one send right owned by Host from mach_host_self.
        unsafe {
            mach_port_deallocate(mach_task_self_, self.0);
        }
    }
}
struct CpuBuffer {
    address: libc::processor_info_array_t,
    count: libc::mach_msg_type_number_t,
}
impl Drop for CpuBuffer {
    fn drop(&mut self) {
        if !self.address.is_null() {
            // SAFETY: Mach allocated exactly count integer_t elements; release that mapping.
            unsafe {
                libc::vm_deallocate(
                    mach_task_self_,
                    self.address as libc::vm_address_t,
                    self.count as usize * size_of::<libc::integer_t>(),
                );
            }
        }
    }
}
pub struct Collector {
    host: Host,
    previous: Option<Vec<[u32; 4]>>,
    last_cpu: Option<std::time::Instant>,
    network: network::Rates,
    power: Option<crate::Battery>,
    power_sampled: Option<std::time::Instant>,
    pressure: Option<pressure::Pressure>,
    volumes: Option<Vec<crate::Volume>>,
    volumes_sampled: Option<std::time::Instant>,
    storage: storage::Rates,
    resource_rates: std::collections::BTreeMap<(u32, u64), (u64, std::time::Instant)>,
}
impl Collector {
    pub fn new() -> Result<Self> {
        // SAFETY: mach_host_self returns an owned send right, released by Host.
        let port = unsafe { mach_host_self() };
        ensure!(port != 0, "host port unavailable");
        Ok(Self {
            host: Host(port),
            previous: None,
            last_cpu: None,
            network: network::Rates::new(),
            power: None,
            power_sampled: None,
            pressure: pressure::Pressure::new(),
            volumes: None,
            volumes_sampled: None,
            storage: storage::Rates::new(),
            resource_rates: Default::default(),
        })
    }
    fn ticks(&self) -> Result<Vec<[u32; 4]>> {
        let mut cores = 0;
        let mut address = std::ptr::null_mut();
        let mut count = 0;
        // SAFETY: output pointers are writable and initialized; result validated below.
        let result = unsafe {
            libc::host_processor_info(
                self.host.0,
                libc::PROCESSOR_CPU_LOAD_INFO,
                &mut cores,
                &mut address,
                &mut count,
            )
        };
        ensure!(result == 0, "CPU counters unavailable");
        let allocation = CpuBuffer { address, count };
        ensure!(
            (1..=128).contains(&cores) && count == cores * 4 && !allocation.address.is_null(),
            "unexpected CPU counter shape"
        );
        // SAFETY: API returned count initialized integers in the owned mapping.
        let values = unsafe { std::slice::from_raw_parts(allocation.address, count as usize) };
        Ok(values
            .chunks_exact(4)
            .map(|p| [p[0] as u32, p[1] as u32, p[2] as u32, p[3] as u32])
            .collect())
    }
    fn memory(&self) -> Result<Memory> {
        let mut total = 0u64;
        let mut length = size_of::<u64>();
        // SAFETY: fixed NUL-terminated sysctl name and correctly sized writable u64.
        let result = unsafe {
            libc::sysctlbyname(
                c"hw.memsize".as_ptr(),
                (&mut total as *mut u64).cast(),
                &mut length,
                std::ptr::null_mut(),
                0,
            )
        };
        ensure!(
            result == 0 && length == size_of::<u64>(),
            "memory size unavailable"
        );
        let mut info = MaybeUninit::<libc::vm_statistics64>::zeroed();
        let mut count = libc::HOST_VM_INFO64_COUNT;
        // SAFETY: buffer has the struct's declared size; count is its integer_t count.
        let result = unsafe {
            libc::host_statistics64(
                self.host.0,
                libc::HOST_VM_INFO64,
                info.as_mut_ptr().cast(),
                &mut count,
            )
        };
        ensure!(result == 0, "VM statistics unavailable");
        ensure!(
            count as usize * size_of::<libc::integer_t>()
                >= std::mem::offset_of!(libc::vm_statistics64, compressor_page_count)
                    + size_of::<u32>(),
            "VM statistics too short"
        );
        // SAFETY: buffer starts zeroed, successful API call initialized returned prefix.
        let info = unsafe { info.assume_init() };
        // SAFETY: sysconf has no borrowed pointer and only reads the page-size constant.
        let page = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
        ensure!(page > 0, "page size unavailable");
        let page = page as u64;
        Ok(Memory {
            total_bytes: total,
            free_bytes: u64::from(info.free_count) * page,
            active_bytes: u64::from(info.active_count) * page,
            inactive_bytes: u64::from(info.inactive_count) * page,
            wired_bytes: u64::from(info.wire_count) * page,
            compressed_bytes: u64::from(info.compressor_page_count) * page,
            purgeable_bytes: u64::from(info.purgeable_count) * page,
            file_backed_bytes: Some(u64::from(info.external_page_count) * page),
            available_estimate_bytes: Some(
                (u64::from(info.free_count) + u64::from(info.inactive_count))
                    .saturating_mul(page)
                    .min(total),
            ),
            swap: swap(),
            pressure: self.pressure.as_ref().and_then(|p| p.level()),
        })
    }
    pub fn sample(&mut self) -> Result<Snapshot> {
        self.sample_scoped(false)
    }
    pub fn sample_scoped(&mut self, essential: bool) -> Result<Snapshot> {
        let ticks = self.ticks().ok();
        let cpu_interval = self
            .last_cpu
            .replace(std::time::Instant::now())
            .map(|t| t.elapsed());
        let cpu = self
            .previous
            .as_ref()
            .zip(ticks.as_ref())
            .and_then(|(old, new)| {
                if cpu_interval
                    .is_some_and(|elapsed| elapsed <= std::time::Duration::from_secs(120))
                {
                    cpu_delta(old, new)
                } else {
                    None
                }
            });
        self.previous = ticks;
        let memory = self.memory().ok();
        let mut load = [0.0; 3];
        // SAFETY: array is writable for exactly three doubles.
        let load_average = if unsafe { libc::getloadavg(load.as_mut_ptr(), 3) } == 3 {
            Some(load)
        } else {
            None
        };
        let mut fs = MaybeUninit::<libc::statfs>::zeroed();
        // SAFETY: literal root path and a full writable statvfs output struct.
        let root_disk =
            if !essential && unsafe { libc::statfs(c"/".as_ptr(), fs.as_mut_ptr()) } == 0 {
                // SAFETY: successful statvfs initialized the struct.
                let fs = unsafe { fs.assume_init() };
                Some(Disk {
                    total_bytes: fs.f_blocks.saturating_mul(u64::from(fs.f_bsize)),
                    available_bytes: fs.f_bavail.saturating_mul(u64::from(fs.f_bsize)),
                })
            } else {
                None
            };
        let network = (!essential)
            .then(network::counters)
            .and_then(Result::ok)
            .map(|mut values| {
                self.network.update(&mut values);
                values
            });
        if !essential
            && self
                .power_sampled
                .is_none_or(|last| last.elapsed() >= std::time::Duration::from_secs(30))
        {
            self.power = power::sample();
            self.power_sampled = Some(std::time::Instant::now());
        }
        if !essential
            && self
                .volumes_sampled
                .is_none_or(|t| t.elapsed() >= std::time::Duration::from_secs(30))
        {
            self.volumes = volumes::sample().ok();
            self.volumes_sampled = Some(std::time::Instant::now());
        }
        let mut own = resources_for(unsafe { libc::getpid() });
        let mut host = host_processes();
        let moment = std::time::Instant::now();
        let mut next = std::collections::BTreeMap::new();
        let mut update = |value: &mut crate::CollectorResources| {
            if let Some(start) = value.start_time_us {
                let key = (value.pid, start);
                if let Some((old, instant)) = self.resource_rates.get(&key) {
                    let seconds = moment.duration_since(*instant).as_secs_f64();
                    if seconds > 0.0 && seconds <= 120.0 {
                        value.cpu_percent = value
                            .cpu_time_ns
                            .checked_sub(*old)
                            .map(|n| n as f64 / 1e9 / seconds * 100.0);
                    }
                }
                next.insert(key, (value.cpu_time_ns, moment));
            }
        };
        if let Some(value) = own.as_mut() {
            update(value);
        }
        if let Some(host) = host.as_mut() {
            if let Some(value) = host.gui.as_mut() {
                update(value);
            }
            for value in &mut host.helpers {
                update(value);
            }
        }
        self.resource_rates = next;
        let sample = Snapshot {
            linux: None,
            version: 1,
            timestamp_ms: u64::try_from(SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis())?,
            cpu,
            memory,
            root_disk,
            volumes: (!essential).then(|| self.volumes.clone()).flatten(),
            disk_io: (!essential)
                .then(storage::sample)
                .and_then(Result::ok)
                .map(|mut devices| {
                    self.storage.update(&mut devices);
                    devices
                }),
            load_average,
            network,
            battery: (!essential).then(|| self.power.clone()).flatten(),
            collector_resources: own,
            host_processes: host,
            hub_resources: None,
        };
        sample.validate()?;
        Ok(sample)
    }
}

fn resources_for(pid: i32) -> Option<crate::CollectorResources> {
    // SAFETY: getpid reads the calling process identity; all buffers are sized to
    // their documented public libproc flavor from the installed macOS SDK.

    let mut usage = MaybeUninit::<libc::rusage_info_v2>::zeroed();
    let result =
        unsafe { libc::proc_pid_rusage(pid, libc::RUSAGE_INFO_V2, usage.as_mut_ptr().cast()) };
    if result != 0 {
        return None;
    }
    // SAFETY: successful proc_pid_rusage initialized the v2 output buffer.
    let usage = unsafe { usage.assume_init() };
    let mut task = MaybeUninit::<libc::proc_taskinfo>::zeroed();
    // SAFETY: fixed flavor, owned output buffer, size exactly matches the SDK.
    let count = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDTASKINFO,
            0,
            task.as_mut_ptr().cast(),
            size_of::<libc::proc_taskinfo>() as i32,
        )
    };
    let threads = if count == size_of::<libc::proc_taskinfo>() as i32 {
        // SAFETY: exact successful output size checked above.
        u32::try_from(unsafe { task.assume_init() }.pti_threadnum).ok()
    } else {
        None
    };
    Some(crate::CollectorResources {
        pid: pid as u32,
        rss_bytes: usage.ri_resident_size,
        physical_footprint_bytes: Some(usage.ri_phys_footprint),
        threads,
        cpu_time_ns: mach_nanoseconds(usage.ri_user_time.saturating_add(usage.ri_system_time))?,
        start_time_us: process_start(pid),
        cpu_percent: None,
    })
}

fn mach_nanoseconds(ticks: u64) -> Option<u64> {
    let mut info = MachTimebase { numer: 0, denom: 0 };
    // SAFETY: pointer addresses a full writable timebase struct.
    if unsafe { mach_timebase_info(&mut info) } != 0 || info.denom == 0 {
        return None;
    }
    u64::try_from(u128::from(ticks) * u128::from(info.numer) / u128::from(info.denom)).ok()
}

fn swap() -> Option<crate::Swap> {
    let mut value = MaybeUninit::<libc::xsw_usage>::zeroed();
    let mut size = size_of::<libc::xsw_usage>();
    // SAFETY: documented vm.swapusage key and exactly sized output struct.
    let status = unsafe {
        libc::sysctlbyname(
            c"vm.swapusage".as_ptr(),
            value.as_mut_ptr().cast(),
            &mut size,
            std::ptr::null_mut(),
            0,
        )
    };
    if status != 0 || size != size_of::<libc::xsw_usage>() {
        return None;
    }
    let v = unsafe { value.assume_init() };
    Some(crate::Swap {
        total_bytes: v.xsu_total,
        used_bytes: v.xsu_used,
        available_bytes: v.xsu_avail,
        encrypted: v.xsu_encrypted != 0,
    })
}

fn process_start(pid: i32) -> Option<u64> {
    let mut info = MaybeUninit::<libc::proc_bsdinfo>::zeroed();
    let size = size_of::<libc::proc_bsdinfo>();
    if unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDTBSDINFO,
            0,
            info.as_mut_ptr().cast(),
            size as i32,
        )
    } != size as i32
    {
        return None;
    }
    let info = unsafe { info.assume_init() };
    Some(
        info.pbi_start_tvsec
            .saturating_mul(1000000)
            .saturating_add(info.pbi_start_tvusec),
    )
}
fn host_processes() -> Option<crate::HostProcesses> {
    fn executable(pid: i32) -> Option<String> {
        let mut buffer = [0u8; 4096];
        if unsafe { libc::proc_pidpath(pid, buffer.as_mut_ptr().cast(), 4096) } <= 0 {
            return None;
        }
        let end = buffer.iter().position(|v| *v == 0)?;
        Some(std::str::from_utf8(&buffer[..end]).ok()?.into())
    }
    let parent = unsafe { libc::getppid() };
    let path = executable(parent)?;
    if !path.ends_with(".app/Contents/MacOS/ZvyazMac") {
        return None;
    }
    let prefix = path.strip_suffix("ZvyazMac")?;
    let mut pids = [0i32; 32];
    unsafe extern "C" {
        fn proc_listchildpids(pid: i32, buffer: *mut std::ffi::c_void, size: i32) -> i32;
    }
    let count = unsafe {
        proc_listchildpids(
            parent,
            pids.as_mut_ptr().cast(),
            (pids.len() * size_of::<i32>()) as i32,
        )
    };
    let mut helpers = Vec::new();
    if count >= 0 {
        for pid in pids.into_iter().filter(|pid| *pid > 0) {
            if executable(pid).as_deref() == Some(&format!("{prefix}zvyaz-mac-agent"))
                && let Some(value) = resources_for(pid)
            {
                helpers.push(value);
                if helpers.len() == 4 {
                    break;
                }
            }
        }
    }
    Some(crate::HostProcesses {
        gui: resources_for(parent),
        helpers,
    })
}
