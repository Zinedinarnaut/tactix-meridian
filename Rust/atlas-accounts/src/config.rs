use std::net::{IpAddr, Ipv4Addr};

pub fn is_private_address(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => is_private_v4(v),
        IpAddr::V6(v) => v.to_ipv4_mapped().map(is_private_v4).unwrap_or_else(|| {
            v.is_loopback()
                || (v.segments()[0] & 0xfe00) == 0xfc00
                || (v.segments()[0] & 0xffc0) == 0xfe80
        }),
    }
}
fn is_private_v4(ip: Ipv4Addr) -> bool {
    ip.is_loopback() || ip.is_private() || ip.is_link_local()
}
pub fn is_local_host(host: &str) -> bool {
    host == "localhost"
        || host.ends_with(".local")
        || host
            .trim_matches(['[', ']'])
            .parse::<IpAddr>()
            .is_ok_and(is_private_address)
}
