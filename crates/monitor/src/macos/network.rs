//! Read-only routing statistics; never changes interfaces, routes, or VPN.
use crate::NetworkInterface;
use anyhow::{Result, ensure};
use std::{collections::BTreeMap, ffi::CStr, mem::size_of, time::Instant};

pub(super) fn counters() -> Result<Vec<NetworkInterface>> {
    let mut mib = [libc::CTL_NET, libc::PF_ROUTE, 0, 0, libc::NET_RT_IFLIST2, 0];
    let mut length = 0;
    // SAFETY: six initialized MIB integers; null output queries required size.
    let status = unsafe {
        libc::sysctl(
            mib.as_mut_ptr(),
            6,
            std::ptr::null_mut(),
            &mut length,
            std::ptr::null_mut(),
            0,
        )
    };
    ensure!(
        status == 0 && length <= 1024 * 1024,
        "interface statistics unavailable or oversized"
    );
    let mut bytes = vec![0u8; length];
    // SAFETY: writable buffer has length bytes; kernel returns actual size.
    let status = unsafe {
        libc::sysctl(
            mib.as_mut_ptr(),
            6,
            bytes.as_mut_ptr().cast(),
            &mut length,
            std::ptr::null_mut(),
            0,
        )
    };
    ensure!(
        status == 0 && length <= bytes.len(),
        "interface statistics changed during read"
    );
    bytes.truncate(length);
    parse(&bytes, |index| {
        let mut name = [0i8; libc::IF_NAMESIZE];
        // SAFETY: buffer is IF_NAMESIZE, as required by if_indextoname.
        if unsafe { libc::if_indextoname(u32::from(index), name.as_mut_ptr()) }.is_null() {
            return None;
        }
        // SAFETY: successful if_indextoname NUL-terminates within the buffer.
        let value = unsafe { CStr::from_ptr(name.as_ptr()) }.to_str().ok()?;
        if value.len() > 31
            || !value
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-')
        {
            return None;
        }
        Some(value.to_owned())
    })
}
fn parse(bytes: &[u8], name: impl Fn(u16) -> Option<String>) -> Result<Vec<NetworkInterface>> {
    let mut offset = 0;
    let mut result = Vec::new();
    while offset < bytes.len() {
        ensure!(bytes.len() - offset >= 4, "short route message");
        let length = u16::from_ne_bytes([bytes[offset], bytes[offset + 1]]) as usize;
        ensure!(
            length >= 4 && length <= bytes.len() - offset,
            "invalid route message length"
        );
        if bytes[offset + 2] == libc::RTM_VERSION as u8
            && bytes[offset + 3] == libc::RTM_IFINFO2 as u8
        {
            ensure!(
                length >= size_of::<libc::if_msghdr2>(),
                "short interface counters"
            );
            // SAFETY: sufficient initialized bytes checked above; packed message
            // is copied unaligned, never borrowed at a misaligned address.
            let header = unsafe {
                std::ptr::read_unaligned(bytes.as_ptr().add(offset).cast::<libc::if_msghdr2>())
            };
            if let Some(name) = name(header.ifm_index) {
                ensure!(result.len() < 64, "too many interfaces");
                result.push(NetworkInterface {
                    index: header.ifm_index,
                    name,
                    up: header.ifm_flags & libc::IFF_UP != 0,
                    loopback: header.ifm_flags & libc::IFF_LOOPBACK != 0,
                    received_bytes: header.ifm_data.ifi_ibytes,
                    sent_bytes: header.ifm_data.ifi_obytes,
                    receive_bytes_per_second: None,
                    send_bytes_per_second: None,
                    input_errors: header.ifm_data.ifi_ierrors,
                    output_errors: header.ifm_data.ifi_oerrors,
                });
            }
        }
        offset += length;
    }
    Ok(result)
}
pub(super) struct Rates {
    previous: BTreeMap<(u16, String), (u64, u64)>,
    instant: Option<Instant>,
}
impl Rates {
    pub fn new() -> Self {
        Self {
            previous: BTreeMap::new(),
            instant: None,
        }
    }
    pub fn update(&mut self, values: &mut [NetworkInterface]) {
        let now = Instant::now();
        let elapsed = self
            .instant
            .replace(now)
            .map(|p| now.duration_since(p).as_secs_f64());
        let mut next = BTreeMap::new();
        for value in values {
            let key = (value.index, value.name.clone());
            if let Some((rx, tx)) = self.previous.get(&key)
                && let Some(elapsed) = elapsed.filter(|v| *v > 0.0 && *v <= 120.0)
            {
                value.receive_bytes_per_second = value
                    .received_bytes
                    .checked_sub(*rx)
                    .map(|n| n as f64 / elapsed);
                value.send_bytes_per_second = value
                    .sent_bytes
                    .checked_sub(*tx)
                    .map(|n| n as f64 / elapsed);
            }
            next.insert(key, (value.received_bytes, value.sent_bytes));
        }
        self.previous = next;
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn refuses_truncated_and_zero_length_messages() {
        for bytes in [&[][..], &[0, 0, 5, 18], &[9, 0, 5, 18], &[4, 0, 5, 18]] {
            if bytes.is_empty() {
                assert!(parse(bytes, |_| None).unwrap().is_empty());
            } else {
                assert!(parse(bytes, |_| None).is_err());
            }
        }
    }
    #[test]
    fn counter_reset_does_not_create_spike() {
        let mut rates = Rates::new();
        let mut values = counters().unwrap();
        rates.update(&mut values);
        assert!(values.iter().all(|v| v.receive_bytes_per_second.is_none()));
        for v in &mut values {
            rates
                .previous
                .insert((v.index, v.name.clone()), (u64::MAX, u64::MAX));
        }
        rates.update(&mut values);
        assert!(
            values
                .iter()
                .all(|v| v.receive_bytes_per_second.is_none() && v.send_bytes_per_second.is_none())
        );
    }
}
