use std::collections::HashSet;
use std::ffi::CString;
use std::io::{self, Read, Seek, SeekFrom};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6};
use std::path::{Path, PathBuf};

use socket2::{Domain, Protocol, SockRef, Socket, Type};
use tokio::net::UdpSocket;

#[derive(Clone, Debug)]
pub struct Iface {
    pub ip: IpAddr,
    pub index: u32,
    pub broadcast: Option<Ipv4Addr>,
}

/// Enumerate every usable address on every interface (IPv4 + IPv6).
/// Implemented directly on top of `getifaddrs(3)` so we depend on nothing but
/// libc — this is the foundation of "announce on all NICs at once".
///
/// A host may have several addresses on one NIC (aliases / secondary IPs) or
/// several NICs; every one of them is kept and advertised so peers can reach
/// the host through whichever network path is available. IPv4 link-local
/// (169.254/16) is intentionally included: direct-link / ad-hoc networks rely
/// on it and have no router.
pub fn interfaces() -> Vec<Iface> {
    let mut out = Vec::new();
    unsafe {
        let mut ifap: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut ifap) != 0 {
            return out;
        }
        let mut cur = ifap;
        while !cur.is_null() {
            let ifa = &*cur;
            let flags = ifa.ifa_flags;
            if flags & (libc::IFF_UP as u32) == 0
                || flags & (libc::IFF_LOOPBACK as u32) != 0
            {
                cur = ifa.ifa_next;
                continue;
            }
            let name = if ifa.ifa_name.is_null() {
                String::new()
            } else {
                std::ffi::CStr::from_ptr(ifa.ifa_name)
                    .to_string_lossy()
                    .into_owned()
            };
            let index = if_nametoindex(&name);
            if !ifa.ifa_addr.is_null() {
                let family = (*ifa.ifa_addr).sa_family as i32;
                if family == libc::AF_INET {
                    let sin = ifa.ifa_addr as *const libc::sockaddr_in;
                    let ip = Ipv4Addr::from(u32::from_be((*sin).sin_addr.s_addr));
                    if !ip.is_loopback() && !ip.is_unspecified() {
                        let mask = if !ifa.ifa_netmask.is_null() {
                            let m = ifa.ifa_netmask as *const libc::sockaddr_in;
                            Ipv4Addr::from(u32::from_be((*m).sin_addr.s_addr))
                        } else {
                            Ipv4Addr::UNSPECIFIED
                        };
                        out.push(Iface {
                            ip: IpAddr::V4(ip),
                            index,
                            broadcast: subnet_broadcast(ip, mask),
                        });
                    }
                } else if family == libc::AF_INET6 {
                    let sin6 = ifa.ifa_addr as *const libc::sockaddr_in6;
                    let ip = Ipv6Addr::from((*sin6).sin6_addr.s6_addr);
                    if !ip.is_loopback() && !ip.is_unspecified() && !ip.is_multicast() {
                        out.push(Iface {
                            ip: IpAddr::V6(ip),
                            index,
                            broadcast: None,
                        });
                    }
                }
            }
            cur = ifa.ifa_next;
        }
        libc::freeifaddrs(ifap);
    }
    out
}

/// Maximum number of addresses kept for one peer. Multi-homed hosts can easily
/// have IPv4 + IPv6 + VPN + virtual bridge addresses; the list is bounded so a
/// malicious/misbehaving peer cannot make future connects unbounded.
pub const MAX_PEER_ADDRESSES: usize = 16;

/// Local addresses to advertise in discovery packets and handshakes. This is
/// what lets a peer on network A connect to our address on network B even if
/// the announcement itself only crossed one interface. Loopback and IPv6
/// link-local are omitted because they cannot be routed/used without a scope.
pub fn local_addresses() -> Vec<String> {
    let mut v4: Vec<String> = Vec::new();
    let mut v6: Vec<String> = Vec::new();
    for iface in interfaces() {
        let ip = iface.ip.to_canonical();
        let usable = match ip {
            IpAddr::V4(addr) => {
                !addr.is_loopback() && !addr.is_unspecified() && !addr.is_multicast()
            }
            IpAddr::V6(addr) => {
                !addr.is_loopback()
                    && !addr.is_unspecified()
                    && !addr.is_multicast()
                    && !addr.is_unicast_link_local()
            }
        };
        if !usable {
            continue;
        }
        let s = ip.to_string();
        let target = match ip {
            IpAddr::V4(_) => &mut v4,
            IpAddr::V6(_) => &mut v6,
        };
        if !target.contains(&s) {
            target.push(s);
        }
    }
    // IPv4 first so a host with many IPv6 privacy addresses never pushes its
    // secondary IPv4 addresses past the advertised-address limit.
    v4.extend(v6);
    v4
}

/// Filter addresses received from the wire before storing them. Invalid,
/// loopback, multicast, broadcast and unscoped IPv6 link-local addresses are
/// dropped; duplicates are removed and the list is bounded.
pub fn sanitize_advertised_addresses(raw: &[String]) -> Vec<String> {
    let mut v4: Vec<String> = Vec::new();
    let mut v6: Vec<String> = Vec::new();
    for item in raw {
        let Ok(ip) = item.trim().parse::<IpAddr>() else {
            continue;
        };
        let ip = ip.to_canonical();
        let usable = match ip {
            IpAddr::V4(addr) => {
                !addr.is_loopback()
                    && !addr.is_unspecified()
                    && !addr.is_multicast()
                    && !addr.is_broadcast()
            }
            IpAddr::V6(addr) => {
                !addr.is_loopback()
                    && !addr.is_unspecified()
                    && !addr.is_multicast()
                    && !addr.is_unicast_link_local()
            }
        };
        if !usable {
            continue;
        }
        let s = ip.to_string();
        let target = match ip {
            IpAddr::V4(_) => &mut v4,
            IpAddr::V6(_) => &mut v6,
        };
        if !target.contains(&s) {
            target.push(s);
        }
    }
    // IPv4 addresses are the most universally reachable; keep them first when
    // bounding the list.
    v4.extend(v6);
    v4.truncate(MAX_PEER_ADDRESSES);
    v4
}

/// Format the observed source address of a UDP/TCP packet for storage. IPv6
/// link-local addresses carry their interface scope id (`fe80::1%3`) so they
/// can still be dialed back on the same link.
pub fn socket_ip_string(src: SocketAddr) -> String {
    match src {
        SocketAddr::V4(v4) => v4.ip().to_string(),
        SocketAddr::V6(v6) => match IpAddr::V6(*v6.ip()).to_canonical() {
            IpAddr::V4(v4) => v4.to_string(),
            IpAddr::V6(ip) => {
                if ip.is_unicast_link_local() && v6.scope_id() != 0 {
                    format!("{ip}%{}", v6.scope_id())
                } else {
                    ip.to_string()
                }
            }
        },
    }
}

/// Canonicalize a socket address without losing the IPv6 scope id (needed for
/// link-local data connections).
pub fn canonical_socket_addr(addr: SocketAddr) -> SocketAddr {
    match addr {
        SocketAddr::V4(v4) => SocketAddr::V4(v4),
        SocketAddr::V6(v6) => match IpAddr::V6(*v6.ip()).to_canonical() {
            IpAddr::V4(v4) => SocketAddr::new(IpAddr::V4(v4), v6.port()),
            IpAddr::V6(ip) => SocketAddr::V6(SocketAddrV6::new(
                ip,
                v6.port(),
                v6.flowinfo(),
                v6.scope_id(),
            )),
        },
    }
}

/// Parse a stored peer address (IPv4, IPv6, or scoped IPv6 like `fe80::1%en0`
/// / `fe80::1%3`) into a connectable socket address.
pub fn peer_socket_addr(raw: &str, port: u16) -> Option<SocketAddr> {
    let s = raw.trim();
    if s.is_empty() || port == 0 {
        return None;
    }
    let (ip_part, scope_part) = match s.rsplit_once('%') {
        Some((ip, scope)) => (ip, Some(scope)),
        None => (s, None),
    };
    let ip = ip_part.parse::<IpAddr>().ok()?.to_canonical();
    if ip.is_unspecified() || ip.is_multicast() {
        return None;
    }
    match ip {
        IpAddr::V4(v4) => {
            if v4.is_broadcast() {
                None
            } else {
                Some(SocketAddr::new(IpAddr::V4(v4), port))
            }
        }
        IpAddr::V6(v6) => {
            if v6.is_unicast_link_local() {
                let scope = scope_part?.trim();
                let scope_id = scope
                    .parse::<u32>()
                    .ok()
                    .filter(|id| *id != 0)
                    .or_else(|| {
                        let idx = if_nametoindex(scope);
                        if idx != 0 {
                            Some(idx)
                        } else {
                            None
                        }
                    })?;
                Some(SocketAddr::V6(SocketAddrV6::new(v6, port, 0, scope_id)))
            } else {
                Some(SocketAddr::new(IpAddr::V6(v6), port))
            }
        }
    }
}

/// Parse a manually entered `host` or `host:port` / `[ipv6]:port` string.
/// Host must be an IP literal (optionally scoped IPv6); the default discovery
/// port is used when no port is supplied.
pub fn parse_host_port(raw: &str, default_port: u16) -> Option<(String, u16)> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    let (host, port) = if let Some(rest) = s.strip_prefix('[') {
        let end = rest.find(']')?;
        let host = &rest[..end];
        let tail = &rest[end + 1..];
        let port = if tail.is_empty() {
            default_port
        } else {
            let p = tail.strip_prefix(':')?;
            p.parse::<u16>().ok()?
        };
        (host.to_string(), port)
    } else if s.matches(':').count() == 1 {
        let (h, p) = s.split_once(':')?;
        if let Ok(parsed) = p.parse::<u16>() {
            (h.to_string(), parsed)
        } else {
            (s.to_string(), default_port)
        }
    } else {
        // Unbracketed IPv6 (including %scope) without a port.
        (s.to_string(), default_port)
    };
    let host = host.trim().to_string();
    if host.is_empty() || port == 0 {
        return None;
    }
    // Validate as a connectable/usable peer address.
    peer_socket_addr(&host, port)?;
    Some((host, port))
}

/// Trim a device name and drop loopback placeholders (Android's `gethostname`
/// often returns "localhost"). Returns an empty string when unusable so
/// callers can pick their own fallback.
pub fn normalize_device_name(raw: &str) -> String {
    let s = raw.trim();
    if s.is_empty() {
        return String::new();
    }
    let lower = s.to_ascii_lowercase();
    if matches!(
        lower.as_str(),
        "localhost" | "localhost.localdomain" | "127.0.0.1" | "::1"
    ) {
        return String::new();
    }
    s.to_string()
}

pub fn hostname() -> String {
    let mut buf = [0u8; 256];
    let r = unsafe { libc::gethostname(buf.as_mut_ptr() as *mut std::os::raw::c_char, buf.len()) };
    if r != 0 {
        return "Shuttle Device".into();
    }
    let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    let s = normalize_device_name(&String::from_utf8_lossy(&buf[..end]));
    if s.is_empty() {
        "Shuttle Device".into()
    } else {
        s
    }
}

fn subnet_broadcast(ip: Ipv4Addr, mask: Ipv4Addr) -> Option<Ipv4Addr> {
    let ip_u = u32::from(ip);
    let m = u32::from(mask);
    if m == 0 {
        return None;
    }
    let b = Ipv4Addr::from((ip_u & m) | !m);
    // A /32 has no broadcast address distinct from the host itself.
    if b == ip {
        None
    } else {
        Some(b)
    }
}

pub fn if_nametoindex(name: &str) -> u32 {
    let Ok(c) = CString::new(name) else { return 0 };
    unsafe { libc::if_nametoindex(c.as_ptr()) }
}

pub fn bind_v4_udp(port: u16) -> io::Result<UdpSocket> {
    let sock = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    sock.set_reuse_address(true)?;
    #[cfg(not(windows))]
    {
        let _ = sock.set_reuse_port(true);
    }
    sock.set_broadcast(true)?;
    sock.bind(&SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)).into())?;
    sock.set_nonblocking(true)?;
    UdpSocket::from_std(sock.into())
}

pub fn bind_v6_udp(port: u16) -> io::Result<UdpSocket> {
    let sock = Socket::new(Domain::IPV6, Type::DGRAM, Some(Protocol::UDP))?;
    sock.set_reuse_address(true)?;
    #[cfg(not(windows))]
    {
        let _ = sock.set_reuse_port(true);
    }
    sock.set_only_v6(true)?;
    sock.bind(&SocketAddr::from((Ipv6Addr::UNSPECIFIED, port)).into())?;
    sock.set_nonblocking(true)?;
    UdpSocket::from_std(sock.into())
}

pub fn join_v4(sock: &UdpSocket, group: Ipv4Addr, iface: Ipv4Addr) -> io::Result<()> {
    SockRef::from(sock).join_multicast_v4(&group, &iface)
}

pub fn join_v6(sock: &UdpSocket, group: Ipv6Addr, index: u32) -> io::Result<()> {
    SockRef::from(sock).join_multicast_v6(&group, index)
}

pub fn set_mcast_if_v4(sock: &UdpSocket, iface: Ipv4Addr) {
    let _ = SockRef::from(sock).set_multicast_if_v4(&iface);
    let _ = SockRef::from(sock).set_multicast_loop_v4(true);
    let _ = SockRef::from(sock).set_multicast_ttl_v4(4);
}

pub fn set_mcast_if_v6(sock: &UdpSocket, index: u32) {
    let _ = SockRef::from(sock).set_multicast_if_v6(index);
    let _ = SockRef::from(sock).set_multicast_loop_v6(true);
}

pub fn v4_socket_addr(ip: Ipv4Addr, port: u16) -> SocketAddr {
    SocketAddr::V4(SocketAddrV4::new(ip, port))
}

pub fn v6_socket_addr(ip: Ipv6Addr, port: u16, index: u32) -> SocketAddr {
    SocketAddr::V6(SocketAddrV6::new(ip, port, 0, index))
}

/// Apply common TCP hardening options to both outgoing and accepted streams.
pub fn configure_tcp(stream: &tokio::net::TcpStream) {
    let _ = stream.set_nodelay(true);
    let keepalive = socket2::TcpKeepalive::new()
        .with_time(std::time::Duration::from_secs(30))
        .with_interval(std::time::Duration::from_secs(10));
    let _ = SockRef::from(stream).set_tcp_keepalive(&keepalive);
}

// ---- hashing ----

pub use crate::hash::hash_bytes;

const QUICK_WINDOW: u64 = 64 * 1024;

/// Fingerprint = hash(size + first window + last window). Cheap even for
/// multi-GB files yet sensitive enough for skip-if-already-present logic.
pub fn quick_hash(path: &Path) -> io::Result<String> {
    let mut f = std::fs::File::open(path)?;
    let len = f.metadata()?.len();
    let mut hasher = crate::hash::Hasher::new();
    hasher.update(&len.to_le_bytes());
    let mut buf = vec![0u8; QUICK_WINDOW as usize];
    let n = f.read(&mut buf)?;
    hasher.update(&buf[..n]);
    if len > QUICK_WINDOW {
        f.seek(SeekFrom::Start(len.saturating_sub(QUICK_WINDOW)))?;
        let n2 = f.read(&mut buf)?;
        hasher.update(&buf[..n2]);
    }
    Ok(hasher.finalize())
}

// ---- input collection ----

#[derive(Clone, Debug)]
pub struct InputFile {
    pub path: PathBuf,
    pub name: String,
    pub rel: String,
    pub size: u64,
    pub mtime: i64,
}

fn mtime_secs(md: &std::fs::Metadata) -> i64 {
    md.modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn unique_top_name(base: &str, used: &mut HashSet<String>) -> String {
    let mut candidate = base.to_string();
    let mut n = 2u32;
    loop {
        if used.insert(candidate.to_lowercase()) {
            return candidate;
        }
        candidate = format!("{base} ({n})");
        n += 1;
    }
}

fn unique_file_name(base: &str, used: &mut HashSet<String>) -> String {
    let (stem, ext) = match base.rfind('.') {
        Some(i) if i > 0 => (&base[..i], &base[i..]),
        _ => (base, ""),
    };
    let mut candidate = base.to_string();
    let mut n = 2u32;
    loop {
        if used.insert(candidate.to_lowercase()) {
            return candidate;
        }
        candidate = format!("{stem} ({n}){ext}");
        n += 1;
    }
}

pub fn collect_inputs(paths: &[String]) -> io::Result<(Vec<InputFile>, String)> {
    let mut files = Vec::new();
    let mut roots: Vec<String> = Vec::new();
    // Two selected inputs with the same base name (e.g. two folders called
    // "photos" from different parents, or same-named loose files) must not
    // collide and overwrite each other at the receiver.
    let mut used_top: HashSet<String> = HashSet::new();
    for p in paths {
        let path = PathBuf::from(p);
        let md = std::fs::metadata(&path)?;
        if md.is_dir() {
            let base = path
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "folder".into());
            let root = unique_top_name(&base, &mut used_top);
            roots.push(root.clone());
            walk_dir(&path, &root, &mut files)?;
        } else {
            let base = path
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "file".into());
            let name = unique_file_name(&base, &mut used_top);
            roots.push("files".to_string());
            files.push(InputFile {
                path,
                name: name.clone(),
                rel: name,
                size: md.len(),
                mtime: mtime_secs(&md),
            });
        }
    }
    let root_name = if roots.is_empty() || (roots.iter().all(|r| r == &roots[0]) && roots[0] == "files") {
        "files".to_string()
    } else if roots.len() == 1 {
        roots[0].clone()
    } else {
        format!("Shuttle {}", chrono_stamp())
    };
    Ok((files, root_name))
}

fn walk_dir(dir: &Path, rel: &str, out: &mut Vec<InputFile>) -> io::Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let p = entry.path();
        let md = std::fs::symlink_metadata(&p)?;
        if md.file_type().is_symlink() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().to_string();
        let new_rel = format!("{}/{}", rel, name);
        if md.is_dir() {
            walk_dir(&p, &new_rel, out)?;
        } else if md.is_file() {
            out.push(InputFile {
                path: p,
                name,
                rel: new_rel,
                size: md.len(),
                mtime: mtime_secs(&md),
            });
        }
    }
    Ok(())
}

fn chrono_stamp() -> u64 {
    crate::state::now_ms() / 1000
}

pub fn sanitize(name: &str) -> String {
    let mut s: String = name
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0' => '_',
            c => c,
        })
        .collect();
    while s.starts_with('.') {
        s.remove(0);
    }
    if s.is_empty() {
        s = "unnamed".into();
    }
    s
}

pub fn safe_join(base: &Path, rel: &str) -> PathBuf {
    let mut out = base.to_path_buf();
    for part in rel.split(['/', '\\']) {
        if part.is_empty() || part == "." {
            continue;
        }
        if part == ".." {
            continue;
        }
        out.push(sanitize(part));
    }
    if out == base {
        out.push("unnamed");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn collect_inputs_keeps_duplicate_basenames_distinct() {
        let root = std::env::temp_dir().join(format!("shuttle_net_test_{}", crate::state::new_id()));
        let dir_a = root.join("a");
        let dir_b = root.join("b");
        let pics_a = dir_a.join("pics");
        let pics_b = dir_b.join("pics");
        for d in [&pics_a, &pics_b] {
            std::fs::create_dir_all(d).unwrap();
        }
        let f1 = dir_a.join("dup.txt");
        let f2 = dir_b.join("dup.txt");
        std::fs::write(&f1, "one").unwrap();
        std::fs::write(&f2, "two").unwrap();
        std::fs::write(pics_a.join("x.txt"), "a").unwrap();
        std::fs::write(pics_b.join("x.txt"), "b").unwrap();

        let paths = vec![
            f1.to_string_lossy().to_string(),
            f2.to_string_lossy().to_string(),
            pics_a.to_string_lossy().to_string(),
            pics_b.to_string_lossy().to_string(),
        ];
        let (files, _) = collect_inputs(&paths).unwrap();
        assert_eq!(files.len(), 4);
        let rels: HashSet<String> = files.iter().map(|f| f.rel.clone()).collect();
        assert_eq!(rels.len(), 4, "relative paths must be unique: {rels:?}");
        assert!(rels.contains("dup.txt"));
        assert!(rels.contains("dup (2).txt"));
        assert!(rels.contains("pics/x.txt"));
        assert!(rels.contains("pics (2)/x.txt"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn device_name_rejects_loopback_placeholders() {
        assert_eq!(normalize_device_name("localhost"), "");
        assert_eq!(normalize_device_name("  LOCALHOST.localdomain "), "");
        assert_eq!(normalize_device_name("127.0.0.1"), "");
        assert_eq!(normalize_device_name("::1"), "");
        assert_eq!(normalize_device_name("   "), "");
        assert_eq!(normalize_device_name(" Pixel 7 "), "Pixel 7");
    }

    #[test]
    fn peer_address_parsing_supports_multihomed_and_scoped_ipv6() {
        assert_eq!(
            peer_socket_addr("192.168.1.5", 53319),
            Some(SocketAddr::from(([192, 168, 1, 5], 53319)))
        );
        assert_eq!(
            peer_socket_addr("10.0.0.8", 53319),
            Some(SocketAddr::from(([10, 0, 0, 8], 53319)))
        );
        assert_eq!(
            peer_socket_addr("::ffff:192.168.1.9", 53319),
            Some(SocketAddr::from(([192, 168, 1, 9], 53319)))
        );
        let v6 = peer_socket_addr("fe80::1%7", 53319).unwrap();
        match v6 {
            SocketAddr::V6(a) => {
                assert_eq!(a.scope_id(), 7);
                assert_eq!(a.port(), 53319);
            }
            _ => panic!("expected IPv6 socket address"),
        }
        assert!(peer_socket_addr("fe80::1", 53319).is_none());
        assert!(peer_socket_addr("224.0.0.167", 53319).is_none());
        assert!(peer_socket_addr("255.255.255.255", 53319).is_none());
        assert!(peer_socket_addr("", 53319).is_none());

        let scoped = socket_ip_string(SocketAddr::V6(SocketAddrV6::new(
            "fe80::1".parse().unwrap(),
            53318,
            0,
            5,
        )));
        assert_eq!(scoped, "fe80::1%5");

        assert_eq!(
            parse_host_port("192.168.1.5", 53318),
            Some(("192.168.1.5".into(), 53318))
        );
        assert_eq!(
            parse_host_port(" 192.168.1.5:12345 ", 53318),
            Some(("192.168.1.5".into(), 12345))
        );
        assert_eq!(
            parse_host_port("[fe80::1%7]:9999", 53318),
            Some(("fe80::1%7".into(), 9999))
        );
        assert_eq!(
            parse_host_port("::1", 53318),
            Some(("::1".into(), 53318))
        );
        assert!(parse_host_port("", 53318).is_none());
        assert!(parse_host_port("192.168.1.5:0", 53318).is_none());
        assert!(parse_host_port("not-an-ip", 53318).is_none());
        assert!(parse_host_port("fe80::1", 53318).is_none());
    }

    #[test]
    fn advertised_addresses_are_filtered_deduped_and_bounded() {
        let mut raw = vec![
            "192.168.1.10".into(),
            "192.168.1.10".into(),
            "10.0.0.10".into(),
            "::1".into(),
            "127.0.0.1".into(),
            "fe80::1".into(),
            "224.0.0.1".into(),
            "not-an-ip".into(),
            "256.1.1.1".into(),
        ];
        raw.extend((0..40).map(|i| format!("10.1.{}.{}", i, i)));
        let clean = sanitize_advertised_addresses(&raw);
        assert_eq!(clean[0], "192.168.1.10");
        assert_eq!(clean[1], "10.0.0.10");
        assert!(!clean.iter().any(|a| a == "::1" || a.starts_with("127.")));
        assert!(!clean.iter().any(|a| a.starts_with("fe80:")));
        assert!(clean.len() <= MAX_PEER_ADDRESSES);
    }

    #[test]
    fn safe_join_blocks_traversal_and_sanitizes_parts() {
        let base = Path::new("/base");
        assert_eq!(safe_join(base, "../../etc/passwd"), Path::new("/base/etc/passwd"));
        assert_eq!(safe_join(base, "a/../b"), Path::new("/base/a/b"));
        assert_eq!(safe_join(base, ""), Path::new("/base/unnamed"));
        assert_eq!(safe_join(base, "dir/con:txt"), Path::new("/base/dir/con_txt"));
    }
}
