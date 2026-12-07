//! Explicit numeric endpoints only; never bind wildcard/public interfaces.
use std::net::{IpAddr, SocketAddr};
pub fn permitted(address: SocketAddr) -> bool {
    address.port() != 0
        && match address.ip() {
            IpAddr::V4(ip) => ip.is_loopback() || ip.is_private(),
            IpAddr::V6(ip) => ip.is_loopback() || (ip.segments()[0] & 0xfe00) == 0xfc00,
        }
}
#[cfg(test)]
mod tests {
    #[test]
    fn endpoints_are_explicit_private_and_not_mapped_public() {
        for value in [
            "127.0.0.1:22",
            "192.168.1.20:19231",
            "10.0.0.2:19231",
            "172.16.0.1:22",
            "[fd12::1]:22",
            "[::1]:22",
        ] {
            assert!(super::permitted(value.parse().unwrap()));
        }
        for value in [
            "0.0.0.0:22",
            "8.8.8.8:22",
            "100.64.0.1:22",
            "[::]:22",
            "[::ffff:8.8.8.8]:22",
            "[fe80::1]:22",
            "192.168.0.1:0",
        ] {
            assert!(!super::permitted(value.parse().unwrap()));
        }
    }
}
