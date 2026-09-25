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

pub fn hostname() -> String {
    let mut buf = [0u8; 256];
    let r = unsafe { libc::gethostname(buf.as_mut_ptr() as *mut std::os::raw::c_char, buf.len()) };
    if r != 0 {
        return "Shuttle Device".into();
    }
    let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    let s = String::from_utf8_lossy(&buf[..end]).trim().to_string();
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
    Some(Ipv4Addr::from((ip_u & m) | !m))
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

pub fn collect_inputs(paths: &[String]) -> io::Result<(Vec<InputFile>, String)> {
    let mut files = Vec::new();
    let mut roots: Vec<String> = Vec::new();
    for p in paths {
        let path = PathBuf::from(p);
        let md = std::fs::symlink_metadata(&path)?;
        if md.is_dir() {
            let root = path
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "folder".into());
            roots.push(root.clone());
            walk_dir(&path, &root, &mut files)?;
        } else {
            let root = "files".to_string();
            roots.push(root.clone());
            let name = path
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "file".into());
            files.push(InputFile {
                path: path.clone(),
                name: name.clone(),
                rel: name,
                size: md.len(),
                mtime: mtime_secs(&md),
            });
        }
    }
    let root_name = if roots.iter().all(|r| *r == roots[0]) && roots[0] == "files" {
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
