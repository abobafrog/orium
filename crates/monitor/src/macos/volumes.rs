//! Cached filesystem statistics; do not wake/remount remote volumes.
use crate::Volume;
use anyhow::{Result, ensure};
use std::{
    ffi::CStr,
    mem::{MaybeUninit, size_of},
};
pub(super) fn sample() -> Result<Vec<Volume>> {
    const LIMIT: usize = 64;
    let mut buffer = vec![MaybeUninit::<libc::statfs>::zeroed(); LIMIT];
    // SAFETY: fully sized output storage; MNT_NOWAIT avoids synchronous refresh.
    let count = unsafe {
        libc::getfsstat(
            buffer.as_mut_ptr().cast(),
            (LIMIT * size_of::<libc::statfs>()) as i32,
            libc::MNT_NOWAIT,
        )
    };
    ensure!(
        count >= 0 && count as usize <= LIMIT,
        "volume list unavailable/oversized"
    );
    let session = super::power::Owned(unsafe { DASessionCreate(std::ptr::null()) });
    let mut result = Vec::new();
    for value in buffer.into_iter().take(count as usize) {
        // SAFETY: getfsstat initialized exactly count entries.
        let value = unsafe { value.assume_init() };
        if value.f_flags & libc::MNT_LOCAL as u32 == 0
            || value.f_flags & libc::MNT_DONTBROWSE as u32 != 0
        {
            continue;
        }
        fn text(bytes: &[i8]) -> Option<String> {
            let end = bytes.iter().position(|v| *v == 0)?;
            let bytes = bytes[..end].iter().map(|v| *v as u8).collect::<Vec<_>>();
            let text = std::str::from_utf8(&bytes).ok()?;
            (!text.chars().any(char::is_control) && text.len() <= 256).then(|| text.to_owned())
        }
        let Some(mount) = text(&value.f_mntonname) else {
            continue;
        };
        // No device paths/serial numbers. Mount points stay RAM-only in snapshots.
        let filesystem = unsafe { CStr::from_ptr(value.f_fstypename.as_ptr()) }
            .to_str()
            .unwrap_or("unknown")
            .to_owned();
        let persistent_id = persistent_id(session.0, &mount);
        result.push(Volume {
            persistent_id,
            mount,
            filesystem,
            total_bytes: value.f_blocks.saturating_mul(u64::from(value.f_bsize)),
            available_bytes: value.f_bavail.saturating_mul(u64::from(value.f_bsize)),
            read_only: value.f_flags & libc::MNT_RDONLY as u32 != 0,
        });
        if result.len() == 16 {
            break;
        }
    }
    Ok(result)
}

#[link(name = "DiskArbitration", kind = "framework")]
unsafe extern "C" {
    static kDADiskDescriptionVolumeUUIDKey: super::power::Ref;
    fn DASessionCreate(allocator: super::power::Ref) -> super::power::Ref;
    fn DADiskCreateFromVolumePath(
        allocator: super::power::Ref,
        session: super::power::Ref,
        path: super::power::Ref,
    ) -> super::power::Ref;
    fn DADiskCopyDescription(disk: super::power::Ref) -> super::power::Ref;
}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFURLCreateFromFileSystemRepresentation(
        allocator: super::power::Ref,
        path: *const u8,
        length: isize,
        is_directory: u8,
    ) -> super::power::Ref;
    fn CFDictionaryGetValue(
        dictionary: super::power::Ref,
        key: super::power::Ref,
    ) -> super::power::Ref;
    fn CFUUIDGetTypeID() -> usize;
    fn CFGetTypeID(value: super::power::Ref) -> usize;
    fn CFUUIDCreateString(
        allocator: super::power::Ref,
        uuid: super::power::Ref,
    ) -> super::power::Ref;
}
fn persistent_id(session: super::power::Ref, mount: &str) -> Option<String> {
    use super::power::Owned;
    if session.is_null() {
        return None;
    }
    let url = Owned(unsafe {
        CFURLCreateFromFileSystemRepresentation(
            std::ptr::null(),
            mount.as_ptr(),
            mount.len() as isize,
            1,
        )
    });
    if url.0.is_null() {
        return None;
    }
    let disk = Owned(unsafe { DADiskCreateFromVolumePath(std::ptr::null(), session, url.0) });
    if disk.0.is_null() {
        return None;
    }
    let description = Owned(unsafe { DADiskCopyDescription(disk.0) });
    if description.0.is_null() {
        return None;
    }
    let uuid = unsafe { CFDictionaryGetValue(description.0, kDADiskDescriptionVolumeUUIDKey) };
    if uuid.is_null() || unsafe { CFGetTypeID(uuid) != CFUUIDGetTypeID() } {
        return None;
    }
    let text = Owned(unsafe { CFUUIDCreateString(std::ptr::null(), uuid) });
    let text = super::power::text(text.0)?;
    (text.len() == 36 && text.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-'))
        .then(|| text.to_ascii_lowercase())
}
