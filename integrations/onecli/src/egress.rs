// SPDX-License-Identifier: Apache-2.0
// Copyright 2025-present ChartDB, Inc.
// Source: https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/proxy/src/egress.rs
// KeyPort: Extract address classification and its tests; runtime endpoint policy stays in KeyPort.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// Why an address is not public.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Restricted {
    /// Loopback, unspecified, private, CGNAT, ULA, multicast, reserved…
    /// Opened by any matching allowlist entry.
    Internal,
    /// Link-local and cloud instance-metadata ranges. Opened only by an
    /// allowlist entry naming the exact address.
    Metadata,
}

/// If `v6` carries an IPv4 address (mapped, compatible, NAT64, 6to4), return
/// it — that is the address the traffic effectively reaches.
fn embedded_v4(v6: &Ipv6Addr) -> Option<Ipv4Addr> {
    let s = v6.segments();
    let tail = Ipv4Addr::new((s[6] >> 8) as u8, s[6] as u8, (s[7] >> 8) as u8, s[7] as u8);
    // ::ffff:a.b.c.d (mapped)
    if s[..5] == [0, 0, 0, 0, 0] && s[5] == 0xffff {
        return Some(tail);
    }
    // ::a.b.c.d (deprecated compatible) — but `::` and `::1` are their own thing.
    if s[..6] == [0, 0, 0, 0, 0, 0] && (s[6] != 0 || s[7] > 1) {
        return Some(tail);
    }
    // 64:ff9b::/96 (well-known NAT64 prefix)
    if s[..6] == [0x64, 0xff9b, 0, 0, 0, 0] {
        return Some(tail);
    }
    // 2002::/16 (6to4): the IPv4 sits in bits 16..48.
    if s[0] == 0x2002 {
        return Some(Ipv4Addr::new(
            (s[1] >> 8) as u8,
            s[1] as u8,
            (s[2] >> 8) as u8,
            s[2] as u8,
        ));
    }
    None
}

/// Normalize: an IPv6 that embeds an IPv4 becomes that IPv4.
pub fn canonical(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v6) => embedded_v4(&v6).map(IpAddr::V4).unwrap_or(ip),
        v4 => v4,
    }
}

fn in_v4(ip: Ipv4Addr, net: [u8; 4], prefix: u8) -> bool {
    let mask = if prefix == 0 {
        0
    } else {
        u32::MAX << (32 - prefix)
    };
    (u32::from(ip) & mask) == (u32::from(Ipv4Addr::from(net)) & mask)
}

fn in_v6(ip: Ipv6Addr, net: Ipv6Addr, prefix: u8) -> bool {
    let mask = if prefix == 0 {
        0
    } else {
        u128::MAX << (128 - prefix)
    };
    (u128::from(ip) & mask) == (u128::from(net) & mask)
}

fn classify_v4(ip: Ipv4Addr) -> Option<Restricted> {
    if in_v4(ip, [169, 254, 0, 0], 16) {
        return Some(Restricted::Metadata);
    }
    const INTERNAL: &[([u8; 4], u8)] = &[
        ([0, 0, 0, 0], 8),       // "this network" / unspecified
        ([10, 0, 0, 0], 8),      // private
        ([100, 64, 0, 0], 10),   // CGNAT
        ([127, 0, 0, 0], 8),     // loopback
        ([172, 16, 0, 0], 12),   // private
        ([192, 0, 0, 0], 24),    // IETF protocol assignments
        ([192, 0, 2, 0], 24),    // documentation
        ([192, 88, 99, 0], 24),  // deprecated 6to4 relay anycast
        ([192, 168, 0, 0], 16),  // private
        ([198, 18, 0, 0], 15),   // benchmarking
        ([198, 51, 100, 0], 24), // documentation
        ([203, 0, 113, 0], 24),  // documentation
        ([224, 0, 0, 0], 4),     // multicast
        ([240, 0, 0, 0], 4),     // reserved + broadcast
    ];
    INTERNAL
        .iter()
        .any(|(net, p)| in_v4(ip, *net, *p))
        .then_some(Restricted::Internal)
}

fn classify_v6(ip: Ipv6Addr) -> Option<Restricted> {
    // Link-local, and AWS's IPv6 metadata / pod-identity endpoints.
    const METADATA: [(Ipv6Addr, u8); 2] = [
        (Ipv6Addr::new(0xfe80, 0, 0, 0, 0, 0, 0, 0), 10),
        (Ipv6Addr::new(0xfd00, 0x0ec2, 0, 0, 0, 0, 0, 0), 32),
    ];
    if METADATA.iter().any(|(n, p)| in_v6(ip, *n, *p)) {
        return Some(Restricted::Metadata);
    }
    if ip.is_unspecified() || ip.is_loopback() {
        return Some(Restricted::Internal);
    }
    // (IPv4-embedding forms never reach here: `classify` canonicalizes them.)
    const INTERNAL: [(Ipv6Addr, u8); 8] = [
        (Ipv6Addr::new(0x100, 0, 0, 0, 0, 0, 0, 0), 64), // discard-only
        (Ipv6Addr::new(0x64, 0xff9b, 1, 0, 0, 0, 0, 0), 48), // local-use NAT64
        (Ipv6Addr::new(0x2001, 0, 0, 0, 0, 0, 0, 0), 32), // Teredo
        (Ipv6Addr::new(0x2001, 0xdb8, 0, 0, 0, 0, 0, 0), 32), // documentation
        (Ipv6Addr::new(0x3fff, 0, 0, 0, 0, 0, 0, 0), 20), // documentation
        (Ipv6Addr::new(0xfc00, 0, 0, 0, 0, 0, 0, 0), 7), // unique local
        (Ipv6Addr::new(0xfec0, 0, 0, 0, 0, 0, 0, 0), 10), // deprecated site-local
        (Ipv6Addr::new(0xff00, 0, 0, 0, 0, 0, 0, 0), 8), // multicast
    ];
    INTERNAL
        .iter()
        .any(|(n, p)| in_v6(ip, *n, *p))
        .then_some(Restricted::Internal)
}

/// `None` when the address is public; otherwise why it is restricted.
pub fn classify(ip: IpAddr) -> Option<Restricted> {
    match canonical(ip) {
        IpAddr::V4(v4) => classify_v4(v4),
        IpAddr::V6(v6) => classify_v6(v6),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ip(addr: &str) -> IpAddr { addr.parse().unwrap() }

    #[test]
    fn public_addresses_pass() {
        for a in [
            "8.8.8.8",
            "1.1.1.1",
            "140.82.112.3",
            "2606:4700::1111",
            "2a00:1450::1",
        ] {
            assert_eq!(classify(ip(a)), None, "{a}");
        }
    }

    #[test]
    fn loopback_and_internal_v4_are_refused() {
        for a in [
            "127.0.0.1",
            "127.0.0.2",
            "127.255.255.254",
            "0.0.0.0",
            "0.1.2.3",
            "10.0.0.1",
            "172.16.0.1",
            "172.31.255.255",
            "192.168.1.1",
            "100.64.0.1",
            "224.0.0.1",
            "255.255.255.255",
            "240.0.0.1",
            "198.18.0.1",
            "192.0.0.8",
        ] {
            assert_eq!(classify(ip(a)), Some(Restricted::Internal), "{a}");
        }
        // Boundaries just outside the private ranges stay public.
        for a in [
            "172.15.255.255",
            "172.32.0.0",
            "100.63.255.255",
            "100.128.0.0",
            "11.0.0.0",
        ] {
            assert_eq!(classify(ip(a)), None, "{a}");
        }
    }

    #[test]
    fn metadata_ranges_are_their_own_class() {
        for a in [
            "169.254.169.254",
            "169.254.170.2",
            "169.254.0.1",
            "fe80::1",
            "fd00:ec2::254",
        ] {
            assert_eq!(classify(ip(a)), Some(Restricted::Metadata), "{a}");
        }
    }

    #[test]
    fn internal_v6_is_refused() {
        for a in [
            "::1",
            "::",
            "fc00::1",
            "fd12:3456::1",
            "ff02::1",
            "2001:db8::1",
            "fec0::1",
        ] {
            assert!(classify(ip(a)).is_some(), "{a}");
        }
    }

    #[test]
    fn ipv6_embeddings_are_judged_by_their_ipv4() {
        // The report's bypass: IPv4-mapped loopback.
        for a in [
            "::ffff:127.0.0.1",
            "::ffff:7f00:1",
            "::127.0.0.1",
            "64:ff9b::127.0.0.1",
            "2002:7f00:1::",
            "::ffff:10.0.0.1",
            "::ffff:169.254.169.254",
        ] {
            assert!(classify(ip(a)).is_some(), "{a}");
        }
        assert_eq!(
            classify(ip("::ffff:169.254.169.254")),
            Some(Restricted::Metadata)
        );
        // An embedded PUBLIC address is public.
        assert_eq!(classify(ip("::ffff:8.8.8.8")), None);
        assert_eq!(classify(ip("64:ff9b::8.8.8.8")), None);
    }
}
