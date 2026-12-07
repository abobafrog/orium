//! Public IOBlockStorageDriver statistics; never sends SMART/device commands.
use super::power::{Owned, Ref, get, number};
use anyhow::{Result, ensure};
use std::{collections::BTreeMap, ffi::c_char, time::Instant};
#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOServiceMatching(name: *const c_char) -> Ref;
    fn IOServiceGetMatchingServices(port: u32, matching: Ref, iterator: *mut u32) -> i32;
    fn IOIteratorNext(iterator: u32) -> u32;
    fn IOObjectRelease(object: u32) -> i32;
    fn IORegistryEntryGetRegistryEntryID(entry: u32, id: *mut u64) -> i32;
    fn IORegistryEntryCreateCFProperty(entry: u32, key: Ref, allocator: Ref, options: u32) -> Ref;
}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFStringCreateWithCString(allocator: Ref, text: *const c_char, encoding: u32) -> Ref;
    fn CFGetTypeID(value: Ref) -> usize;
    fn CFDictionaryGetTypeID() -> usize;
}
struct Object(u32);
impl Drop for Object {
    fn drop(&mut self) {
        if self.0 != 0 {
            unsafe {
                IOObjectRelease(self.0);
            }
        }
    }
}
pub(super) fn sample() -> Result<Vec<crate::DiskIo>> {
    // Matching consumes the created dictionary, even when lookup fails.
    let matching = unsafe { IOServiceMatching(c"IOBlockStorageDriver".as_ptr()) };
    ensure!(!matching.is_null(), "storage matching unavailable");
    let mut iterator = 0;
    ensure!(
        unsafe { IOServiceGetMatchingServices(0, matching, &mut iterator) } == 0,
        "storage registry unavailable"
    );
    let iterator = Object(iterator);
    let key = Owned(unsafe {
        CFStringCreateWithCString(std::ptr::null(), c"Statistics".as_ptr(), 0x08000100)
    });
    ensure!(!key.0.is_null(), "storage key unavailable");
    let mut devices = Vec::new();
    for _ in 0..32 {
        let object = Object(unsafe { IOIteratorNext(iterator.0) });
        if object.0 == 0 {
            break;
        }
        let stats =
            Owned(unsafe { IORegistryEntryCreateCFProperty(object.0, key.0, std::ptr::null(), 0) });
        if stats.0.is_null() || unsafe { CFGetTypeID(stats.0) != CFDictionaryGetTypeID() } {
            continue;
        }
        let mut id = 0;
        if unsafe { IORegistryEntryGetRegistryEntryID(object.0, &mut id) } != 0 {
            continue;
        }
        let value = |key| {
            get(stats.0, key)
                .and_then(number)
                .and_then(|v| v.try_into().ok())
        };
        devices.push(crate::DiskIo {
            id,
            read_bytes: value(c"Bytes (Read)"),
            written_bytes: value(c"Bytes (Write)"),
            read_operations: value(c"Operations (Read)"),
            write_operations: value(c"Operations (Write)"),
            read_bytes_per_second: None,
            write_bytes_per_second: None,
        });
        if devices.len() == 16 {
            break;
        }
    }
    Ok(devices)
}
pub(super) struct Rates {
    previous: BTreeMap<u64, (Option<u64>, Option<u64>)>,
    last: Option<Instant>,
}
impl Rates {
    pub fn new() -> Self {
        Self {
            previous: BTreeMap::new(),
            last: None,
        }
    }
    pub fn update(&mut self, devices: &mut [crate::DiskIo]) {
        let now = Instant::now();
        let elapsed = self
            .last
            .replace(now)
            .map(|v| now.duration_since(v).as_secs_f64())
            .filter(|v| *v > 0.0 && *v <= 120.0);
        let mut next = BTreeMap::new();
        for device in devices {
            if let Some((old_read, old_write)) = self.previous.get(&device.id)
                && let Some(seconds) = elapsed
            {
                device.read_bytes_per_second = device
                    .read_bytes
                    .zip(*old_read)
                    .and_then(|(a, b)| a.checked_sub(b))
                    .map(|n| n as f64 / seconds);
                device.write_bytes_per_second = device
                    .written_bytes
                    .zip(*old_write)
                    .and_then(|(a, b)| a.checked_sub(b))
                    .map(|n| n as f64 / seconds);
            }
            next.insert(device.id, (device.read_bytes, device.written_bytes));
        }
        self.previous = next;
    }
}
