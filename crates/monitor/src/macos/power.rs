//! Public IOPowerSources API with CoreFoundation create/get ownership rules.
use crate::Battery;
use std::{
    ffi::{CStr, c_char, c_void},
    ptr,
};
pub(super) type Ref = *const c_void;
#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOServiceMatching(name: *const c_char) -> Ref;
    fn IOServiceGetMatchingService(port: u32, matching: Ref) -> u32;
    fn IOObjectRelease(object: u32) -> i32;
    fn IORegistryEntryCreateCFProperty(entry: u32, key: Ref, allocator: Ref, options: u32) -> Ref;
    fn IOPSCopyPowerSourcesInfo() -> Ref;
    fn IOPSCopyPowerSourcesList(info: Ref) -> Ref;
    fn IOPSGetPowerSourceDescription(info: Ref, source: Ref) -> Ref;
}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(value: Ref);
    fn CFGetTypeID(value: Ref) -> usize;
    fn CFArrayGetTypeID() -> usize;
    fn CFDictionaryGetTypeID() -> usize;
    fn CFStringGetTypeID() -> usize;
    fn CFBooleanGetTypeID() -> usize;
    fn CFNumberGetTypeID() -> usize;
    fn CFStringCreateWithCString(allocator: Ref, text: *const c_char, encoding: u32) -> Ref;
    fn CFStringGetCString(value: Ref, buffer: *mut c_char, size: isize, encoding: u32) -> u8;
    fn CFArrayGetCount(value: Ref) -> isize;
    fn CFArrayGetValueAtIndex(value: Ref, index: isize) -> Ref;
    fn CFDictionaryGetValue(value: Ref, key: Ref) -> Ref;
    fn CFNumberGetValue(value: Ref, kind: isize, output: *mut c_void) -> u8;
    fn CFBooleanGetValue(value: Ref) -> u8;
}
pub(super) struct Owned(pub(super) Ref);
impl Drop for Owned {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { CFRelease(self.0) }
        }
    }
}
const UTF8: u32 = 0x08000100;
pub(super) fn get(dictionary: Ref, key: &CStr) -> Option<Ref> {
    // SAFETY: fixed static NUL-terminated key; owned key released after lookup.
    let key = Owned(unsafe { CFStringCreateWithCString(ptr::null(), key.as_ptr(), UTF8) });
    if key.0.is_null() {
        return None;
    }
    let value = unsafe { CFDictionaryGetValue(dictionary, key.0) };
    (!value.is_null()).then_some(value)
}
pub(super) fn text(value: Ref) -> Option<String> {
    if value.is_null() || unsafe { CFGetTypeID(value) != CFStringGetTypeID() } {
        return None;
    }
    let mut buffer = [0i8; 128];
    if unsafe { CFStringGetCString(value, buffer.as_mut_ptr(), 128, UTF8) } == 0 {
        return None;
    }
    // SAFETY: successful CFStringGetCString NUL-terminated within buffer.
    Some(
        unsafe { CStr::from_ptr(buffer.as_ptr()) }
            .to_str()
            .ok()?
            .to_owned(),
    )
}
pub(super) fn number(value: Ref) -> Option<i64> {
    if unsafe { CFGetTypeID(value) != CFNumberGetTypeID() } {
        return None;
    }
    let mut result = 0i64;
    // kCFNumberSInt64Type = 4, verified against public CFNumber.h.
    (unsafe { CFNumberGetValue(value, 4, (&mut result as *mut i64).cast()) } != 0).then_some(result)
}
pub(super) fn sample() -> Option<Battery> {
    // SAFETY: public Copy APIs return retained CF objects; RAII releases both.
    let info = Owned(unsafe { IOPSCopyPowerSourcesInfo() });
    if info.0.is_null() {
        return None;
    }
    let list = Owned(unsafe { IOPSCopyPowerSourcesList(info.0) });
    if list.0.is_null() || unsafe { CFGetTypeID(list.0) != CFArrayGetTypeID() } {
        return None;
    }
    let count = unsafe { CFArrayGetCount(list.0) };
    if !(0..=16).contains(&count) {
        return None;
    }
    for i in 0..count {
        let source = unsafe { CFArrayGetValueAtIndex(list.0, i) };
        // Get returns borrowed dictionary, valid while info is retained.
        let dictionary = unsafe { IOPSGetPowerSourceDescription(info.0, source) };
        if dictionary.is_null() || unsafe { CFGetTypeID(dictionary) != CFDictionaryGetTypeID() } {
            continue;
        }
        if get(dictionary, c"Type").and_then(text).as_deref() != Some("InternalBattery") {
            continue;
        }
        let current = get(dictionary, c"Current Capacity").and_then(number);
        let maximum = get(dictionary, c"Max Capacity").and_then(number);
        let charge_percent = current
            .zip(maximum)
            .filter(|(c, m)| *m > 0 && *c >= 0 && c <= m)
            .map(|(c, m)| c as f64 * 100.0 / m as f64);
        let charging = get(dictionary, c"Is Charging").and_then(|v| {
            if unsafe { CFGetTypeID(v) == CFBooleanGetTypeID() } {
                Some(unsafe { CFBooleanGetValue(v) } != 0)
            } else {
                None
            }
        });
        let external_power = get(dictionary, c"Power Source State")
            .and_then(text)
            .and_then(|v| match v.as_str() {
                "AC Power" => Some(true),
                "Battery Power" => Some(false),
                _ => None,
            });
        let health = get(dictionary, c"BatteryHealth")
            .and_then(text)
            .filter(|v| ["Good", "Fair", "Poor", "Check Battery"].contains(&v.as_str()));
        return Some(Battery {
            charge_percent,
            charging,
            external_power,
            health,
            cycle_count: cycle_count(),
            temperature_c: get(dictionary, c"Temperature")
                .and_then(number)
                .map(|v| v as f64)
                .filter(|v| (-40.0..=125.0).contains(v)),
            voltage_mv: get(dictionary, c"Voltage")
                .and_then(number)
                .filter(|v| *v > 0 && *v <= 100000),
            current_ma: get(dictionary, c"Current")
                .and_then(number)
                .filter(|v| (-100000..=100000).contains(v)),
        });
    }
    None
}

fn cycle_count() -> Option<u32> {
    // Public IOPM.h keys: BatteryInstalled and CycleCount, not private SMC data.
    let matching = unsafe { IOServiceMatching(c"IOPMPowerSource".as_ptr()) };
    if matching.is_null() {
        return None;
    }
    let object = unsafe { IOServiceGetMatchingService(0, matching) };
    if object == 0 {
        return None;
    }
    struct Object(u32);
    impl Drop for Object {
        fn drop(&mut self) {
            unsafe {
                IOObjectRelease(self.0);
            }
        }
    }
    let object = Object(object);
    let property = |name: &CStr| {
        let key = Owned(unsafe { CFStringCreateWithCString(ptr::null(), name.as_ptr(), UTF8) });
        if key.0.is_null() {
            return None;
        }
        let value =
            Owned(unsafe { IORegistryEntryCreateCFProperty(object.0, key.0, ptr::null(), 0) });
        (!value.0.is_null()).then_some(value)
    };
    let installed = property(c"BatteryInstalled")?;
    if unsafe {
        CFGetTypeID(installed.0) != CFBooleanGetTypeID() || CFBooleanGetValue(installed.0) == 0
    } {
        return None;
    }
    let cycles = property(c"CycleCount")?;
    number(cycles.0)
        .and_then(|v| u32::try_from(v).ok())
        .filter(|v| *v <= 1000000)
}
