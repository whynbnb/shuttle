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

/// Enumerate every non-loopback address on every interface (IPv4 + IPv6).
/// Implemented directly on top of `getifaddrs(3)` so we depend on nothing but
/// libc — this is the foundation of "announce on all NICs at once".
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
                    if !ip.is_loopback() && !ip.is_link_local() && !ip.is_unspecified() {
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
                    if !ip.is_loopback() && !ip.is_unspecified() {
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
    fn safe_join_blocks_traversal_and_sanitizes_parts() {
        let base = Path::new("/base");
        assert_eq!(safe_join(base, "../../etc/passwd"), Path::new("/base/etc/passwd"));
        assert_eq!(safe_join(base, "a/../b"), Path::new("/base/a/b"));
        assert_eq!(safe_join(base, ""), Path::new("/base/unnamed"));
        assert_eq!(safe_join(base, "dir/con:txt"), Path::new("/base/dir/con_txt"));
    }
}
