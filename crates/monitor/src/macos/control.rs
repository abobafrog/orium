//! Explicit owner SIGTERM only, with kernel audit-token PID-version matching.
//! No plain kill(pid), force kill, process groups, root, or private API fallback.
use anyhow::{Result, ensure};
use std::{
    ffi::{CStr, c_void},
    mem::{MaybeUninit, size_of},
};
#[repr(C)]
struct AuditToken {
    values: [u32; 8],
}
unsafe extern "C" {
    fn task_name_for_pid(task: u32, pid: i32, name: *mut u32) -> i32;
}
fn bsd(pid: i32) -> Result<libc::proc_bsdinfo> {
    let mut value = MaybeUninit::<libc::proc_bsdinfo>::zeroed();
    let count = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDTBSDINFO,
            0,
            value.as_mut_ptr().cast(),
            size_of::<libc::proc_bsdinfo>() as i32,
        )
    };
    ensure!(
        count == size_of::<libc::proc_bsdinfo>() as i32,
        "process no longer available"
    );
    Ok(unsafe { value.assume_init() })
}
fn path(pid: i32) -> Result<String> {
    let mut buffer = [0u8; 4096];
    let length = unsafe { libc::proc_pidpath(pid, buffer.as_mut_ptr().cast(), 4096) };
    ensure!(length > 0, "process executable unavailable");
    let end = buffer
        .iter()
        .position(|v| *v == 0)
        .ok_or_else(|| anyhow::anyhow!("invalid executable path"))?;
    Ok(std::str::from_utf8(&buffer[..end])?.into())
}
fn protected_ancestor(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    let name = lower.rsplit('/').next().unwrap_or("");
    lower.contains("happ")
        || lower.contains("/orium host.app/")
        || lower.contains("/zvyaz.app/")
        || [
            "orium-monitor",
            "orium-host",
            "zvyazmac",
            "orium-git",
            "orium-screen",
            "zvyaz-mac-agent",
            "zvyaz-pairing-agent",
            "sshd",
            "ssh",
            "tmux",
            "sing-box",
            "xray",
            "mihomo",
            "clash",
            "clash-meta",
            "happ-tun",
            "happ-proxy",
        ]
        .contains(&name)
}
fn protected(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    let name = lower.rsplit('/').next().unwrap_or("");
    protected_ancestor(path)
        || lower.contains("happ")
        || lower.contains("/orium host.app/")
        || lower.contains("/zvyaz.app/")
        || lower.starts_with("/system/")
        || [
            "orium-monitor",
            "zvyaz-mac-agent",
            "zvyaz-pairing-agent",
            "sshd",
            "ssh",
            "tmux",
            "zsh",
            "bash",
            "sh",
            "launchd",
            "loginwindow",
            "windowserver",
            "finder",
            "dock",
            "systemuiserver",
            "sing-box",
            "xray",
            "mihomo",
            "clash",
            "clash-meta",
            "happ-tun",
            "happ-proxy",
        ]
        .contains(&name)
}
// Read-only advice for the cleanup UI. Final termination still repeats all
// identity, UID, ancestry and audit-token checks below; this flag grants no access.
pub(super) fn protected_for_review(pid: u32) -> bool {
    if pid <= 1 || pid == std::process::id() {
        return true;
    }
    let Ok(pid) = i32::try_from(pid) else {
        return true;
    };
    let Ok(executable) = path(pid) else {
        return true;
    };
    if protected(&executable) {
        return true;
    }
    let Ok(info) = bsd(pid) else {
        return true;
    };
    let Ok(mut current) = i32::try_from(info.pbi_ppid) else {
        return true;
    };
    for _ in 0..64 {
        if current <= 1 {
            return false;
        }
        let Ok(executable) = path(current) else {
            return true;
        };
        if protected_ancestor(&executable) {
            return true;
        }
        let Ok(info) = bsd(current) else {
            return true;
        };
        if info.pbi_ppid <= 1 {
            return false;
        }
        if info.pbi_ppid == current as u32 {
            return true;
        }
        let Ok(parent) = i32::try_from(info.pbi_ppid) else {
            return true;
        };
        current = parent;
    }
    true
}

pub fn terminate(pid: u32, start_time_us: u64) -> Result<()> {
    ensure!(pid > 1 && pid != std::process::id(), "protected process");
    let pid = i32::try_from(pid)?;
    let original = bsd(pid)?;
    ensure!(
        original.pbi_uid == unsafe { libc::geteuid() }
            && original.pbi_ruid == unsafe { libc::getuid() },
        "only current account processes allowed"
    );
    ensure!(
        original
            .pbi_start_tvsec
            .saturating_mul(1000000)
            .saturating_add(original.pbi_start_tvusec)
            == start_time_us,
        "stale process identity"
    );
    ensure!(!protected(&path(pid)?), "protected executable");
    // Protect VPN and ORIUM descendants; own SSH ancestors are always protected.
    let mut ancestor = original.pbi_ppid;
    for _ in 0..64 {
        if ancestor <= 1 {
            break;
        }
        let parent = path(ancestor as i32)?;
        ensure!(
            !protected_ancestor(&parent),
            "protected application descendant"
        );
        let info = bsd(ancestor as i32)?;
        ensure!(info.pbi_ppid != ancestor, "invalid process ancestry");
        ancestor = info.pbi_ppid;
    }
    let mut current = unsafe { libc::getpid() };
    for _ in 0..64 {
        ensure!(current != pid, "caller ancestor protected");
        if current <= 1 {
            break;
        }
        current = bsd(current)?.pbi_ppid as i32;
    }
    let mut port = 0;
    // SAFETY: public name-port API, owned send right released by Host RAII.
    ensure!(
        unsafe { task_name_for_pid(super::mach_task_self_, pid, &mut port) } == 0 && port != 0,
        "kernel process identity access denied"
    );
    let port = super::Host(port);
    let mut token = AuditToken { values: [0; 8] };
    let mut count = 8;
    ensure!(
        unsafe { libc::task_info(port.0, 15, token.values.as_mut_ptr().cast(), &mut count) } == 0
            && count == 8
            && token.values[5] == pid as u32,
        "audit token unavailable"
    );
    let latest = bsd(pid)?;
    ensure!(
        latest.pbi_start_tvsec == original.pbi_start_tvsec
            && latest.pbi_start_tvusec == original.pbi_start_tvusec
            && latest.pbi_uid == original.pbi_uid,
        "process changed before confirmation"
    );
    // Public libproc symbols are resolved at runtime for older macOS releases.
    // The audit-aware path query binds policy to the exact kernel PID version.
    let lookup = unsafe { libc::dlsym(libc::RTLD_DEFAULT, c"proc_pidpath_audittoken".as_ptr()) };
    let signal =
        unsafe { libc::dlsym(libc::RTLD_DEFAULT, c"proc_signal_with_audittoken".as_ptr()) };
    ensure!(
        !lookup.is_null() && !signal.is_null(),
        "audit-aware process control unsupported"
    );
    type Lookup = unsafe extern "C" fn(*mut AuditToken, *mut c_void, u32) -> i32;
    type Signal = unsafe extern "C" fn(*mut AuditToken, i32) -> i32;
    let lookup: Lookup = unsafe { std::mem::transmute(lookup) };
    let signal: Signal = unsafe { std::mem::transmute(signal) };
    let mut buffer = [0i8; 4096];
    ensure!(
        unsafe { lookup(&mut token, buffer.as_mut_ptr().cast(), 4096) } > 0,
        "process identity changed"
    );
    let executable = unsafe { CStr::from_ptr(buffer.as_ptr()) }.to_str()?;
    ensure!(!protected(executable), "protected executable");
    ensure!(
        unsafe { signal(&mut token, libc::SIGTERM) } == 0,
        "termination refused by operating system"
    );
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn audit_bound_termination_of_disposable_child() -> Result<()> {
        let mut child = std::process::Command::new("/bin/sleep").arg("30").spawn()?;
        let info = bsd(child.id() as i32)?;
        let start = info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec;
        let result = terminate(child.id(), start);
        if let Err(error) = result {
            let _ = child.kill();
            let _ = child.wait();
            return Err(error);
        }
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
        while child.try_wait()?.is_none() {
            if std::time::Instant::now() > deadline {
                let _ = child.kill();
                let _ = child.wait();
                anyhow::bail!("SIGTERM did not end disposable child");
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        Ok(())
    }
    #[test]
    fn protected_and_stale_identity_never_signal() -> Result<()> {
        for path in [
            "/Applications/Happ.app/Contents/MacOS/Happ",
            "/opt/happ/sing-box",
            "/System/Library/CoreServices/Finder.app/Finder",
            "/usr/sbin/sshd",
            "/opt/homebrew/bin/tmux",
            "/private/bin/orium-host",
            "/private/bin/orium-git",
            "/private/bin/orium-screen",
            "/Applications/ORIUM Host.app/Contents/MacOS/ZvyazMac",
        ] {
            assert!(protected(path));
        }
        assert!(protected_ancestor(
            "/Applications/Happ.app/Contents/MacOS/Happ"
        ));
        assert!(protected_ancestor("/opt/bin/sing-box"));
        assert!(
            !protected_ancestor("/bin/zsh"),
            "ordinary shell children are individually reviewable"
        );
        let mut child = std::process::Command::new("/bin/sleep").arg("30").spawn()?;
        let result = terminate(child.id(), 1);
        assert!(result.is_err());
        assert!(child.try_wait()?.is_none());
        child.kill()?;
        child.wait()?;
        Ok(())
    }
}
