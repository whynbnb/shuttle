use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use socket2::{Domain, Protocol, SockRef, Socket, Type};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpStream, UdpSocket};
use tokio::task::JoinSet;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;

use super::proto::{
    find_subslice, host_header, percent_encode, DeviceInfo, FileDto, PrepareUploadRequest,
    PrepareUploadResponse, PROTOCOL_VERSION,
};
use super::tls::{self, Identity};
use super::{
    lock_state, now_ms, update_transfer, update_transfer_progress, upsert_peer, LsState, PeerEntry,
};

// ---------------------------------------------------------------------------
// Multicast UDP discovery
// ---------------------------------------------------------------------------

pub async fn bind_udp(port: u16) -> Result<UdpSocket, String> {
    let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))
        .map_err(|e| format!("udp socket: {}", e))?;
    socket
        .set_reuse_address(true)
        .map_err(|e| format!("udp reuse: {}", e))?;
    socket
        .set_nonblocking(true)
        .map_err(|e| format!("udp nonblocking: {}", e))?;
    socket
        .bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, port).into())
        .map_err(|e| format!("udp bind: {}", e))?;
    let _ = socket.set_multicast_loop_v4(true);
    let _ = socket.set_multicast_ttl_v4(1);
    let group = Ipv4Addr::from(super::proto::MULTICAST_V4);
    for iface in crate::net::interfaces() {
        if let IpAddr::V4(ip) = iface.ip {
            let _ = socket.join_multicast_v4(&group, &ip);
        }
    }
    let std_udp: std::net::UdpSocket = socket.into();
    UdpSocket::from_std(std_udp).map_err(|e| format!("udp tokio: {}", e))
}

pub async fn run_discovery(
    socket: UdpSocket,
    state: Arc<Mutex<LsState>>,
    multicast_port: u16,
    mut cancel: tokio::sync::watch::Receiver<bool>,
) {
    let socket = Arc::new(socket);
    let iface_ips: Vec<Ipv4Addr> = crate::net::interfaces()
        .into_iter()
        .filter_map(|i| match i.ip {
            IpAddr::V4(ip) => Some(ip),
            _ => None,
        })
        .collect();
    let dest = SocketAddrV4::new(Ipv4Addr::from(super::proto::MULTICAST_V4), multicast_port);
    let mut interval = tokio::time::interval(Duration::from_secs(2));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut buf = vec![0u8; 65535];

    loop {
        tokio::select! {
            _ = cancel.changed() => break,
            _ = interval.tick() => {
                let info = super::current_info(&state, Some(true));
                let Ok(payload) = serde_json::to_vec(&info) else { continue };
                if iface_ips.is_empty() {
                    let _ = socket.send_to(&payload, dest).await;
                } else {
                    for ip in &iface_ips {
                        {
                            let handle = SockRef::from(socket.as_ref());
                            let _ = handle.set_multicast_if_v4(ip);
                        }
                        let _ = socket.send_to(&payload, dest).await;
                    }
                }
            }
            res = socket.recv_from(&mut buf) => {
                let Ok((n, src)) = res else { continue };
                if n == 0 || n > 128 * 1024 {
                    continue;
                }
                let Ok(info) = serde_json::from_slice::<DeviceInfo>(&buf[..n]) else {
                    continue;
                };
                let fp = info.fingerprint.trim().to_string();
                if fp.is_empty() {
                    continue;
                }
                let own = lock_state(&state).fingerprint.clone();
                if fp.eq_ignore_ascii_case(&own) {
                    continue;
                }
                let announce = info.announce.unwrap_or(true);
                if !announce {
                    // Legacy fallback reply: the peer answered our announcement
                    // directly over UDP.
                    upsert_peer(
                        &state,
                        &info,
                        &src.ip().to_string(),
                        super::proto::DEFAULT_PORT,
                        false,
                    );
                    continue;
                }
                // LocalSend v2.2 requires an HTTP register request to the
                // announcing device as the primary response. Older versions
                // also accept the UDP reply, used here as a fallback.
                let key = format!("{}:{}", src.ip(), info.port);
                let now = now_ms();
                let should_register = {
                    let mut st = lock_state(&state);
                    let recent = st
                        .discovery_seen
                        .get(&key)
                        .map(|t| now.saturating_sub(*t) < 1000)
                        .unwrap_or(false);
                    if !recent {
                        st.discovery_seen.insert(key, now);
                    }
                    !recent
                };
                if !should_register {
                    continue;
                }
                let state_task = state.clone();
                let socket_task = socket.clone();
                let host = src.ip().to_string();
                tokio::spawn(async move {
                    match register_peer(&state_task, &host, info.port, Some(&info), false).await {
                        Ok(_) => {}
                        Err(_) => {
                            upsert_peer(
                                &state_task,
                                &info,
                                &host,
                                super::proto::DEFAULT_PORT,
                                false,
                            );
                            let reply = super::current_info(&state_task, Some(false));
                            if let Ok(bytes) = serde_json::to_vec(&reply) {
                                let _ = socket_task.send_to(&bytes, src).await;
                            }
                        }
                    }
                });
            }
        }
    }
}

pub async fn run_maintenance(
    state: Arc<Mutex<LsState>>,
    mut cancel: tokio::sync::watch::Receiver<bool>,
) {
    let mut ticker = tokio::time::interval(Duration::from_secs(15));
    ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tokio::select! {
            _ = cancel.changed() => break,
            _ = ticker.tick() => {}
        }
        let now = now_ms();
        let mut expired_sessions = Vec::new();
        {
            let mut st = lock_state(&state);
            st.peers
                .retain(|_, p| p.manual || now.saturating_sub(p.last_seen_ms) <= 60_000);
            st.discovery_seen
                .retain(|_, t| now.saturating_sub(*t) <= 60_000);
            for (sid, session) in st.sessions.iter() {
                let active = session.files.values().any(|f| f.status == "active");
                if !active && now.saturating_sub(session.created_ms) > 10 * 60_000 {
                    expired_sessions.push(sid.clone());
                }
            }
            if let Some(pending) = &st.pending {
                if now.saturating_sub(pending.created_ms) > 120_000 {
                    expired_sessions.push(pending.request_id.clone());
                }
            }
            for sid in expired_sessions {
                super::cancel_session_internal(&mut st, &sid);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Minimal HTTP/1.1 client over TLS (self-signed LocalSend certificates)
// ---------------------------------------------------------------------------

pub struct HttpResponse {
    pub status: u16,
    pub body: Vec<u8>,
    pub peer_fingerprint: Option<String>,
}

async fn tls_connect(
    host: &str,
    port: u16,
    identity: &Identity,
    expected_fingerprint: Option<&str>,
) -> Result<(TlsStream<TcpStream>, Option<String>), String> {
    let connect = async {
        match host.parse::<IpAddr>() {
            Ok(ip) => TcpStream::connect(SocketAddr::new(ip, port)).await,
            Err(_) => TcpStream::connect((host, port)).await,
        }
    };
    let tcp = tokio::time::timeout(Duration::from_secs(6), connect)
        .await
        .map_err(|_| "connection timed out".to_string())?
        .map_err(|e| format!("connection failed: {}", e))?;
    let _ = tcp.set_nodelay(true);
    let config = tls::client_config(identity, expected_fingerprint)?;
    let connector = TlsConnector::from(config);
    let server_name = rustls::pki_types::ServerName::try_from("localhost").unwrap();
    let stream = tokio::time::timeout(Duration::from_secs(8), connector.connect(server_name, tcp))
        .await
        .map_err(|_| "TLS handshake timed out".to_string())?
        .map_err(|e| format!("TLS handshake failed: {}", e))?;
    let peer_fingerprint = stream
        .get_ref()
        .1
        .peer_certificates()
        .and_then(|certs| certs.first())
        .map(|cert| tls::sha256_hex(cert.as_ref()));
    Ok((stream, peer_fingerprint))
}

async fn read_more<R: AsyncRead + Unpin>(
    stream: &mut R,
    buf: &mut Vec<u8>,
    tmp: &mut [u8],
) -> Result<usize, String> {
    let n = stream
        .read(tmp)
        .await
        .map_err(|e| format!("read failed: {}", e))?;
    buf.extend_from_slice(&tmp[..n]);
    Ok(n)
}

const MAX_RESPONSE_BODY: usize = 16 * 1024 * 1024;

async fn read_http_response<R: AsyncRead + Unpin>(
    stream: &mut R,
    peer_fingerprint: Option<String>,
    max_body: usize,
) -> Result<HttpResponse, String> {
    let mut raw = Vec::with_capacity(2048);
    let mut tmp = [0u8; 8192];
    let header_end = loop {
        if let Some(pos) = find_subslice(&raw, b"\r\n\r\n") {
            break pos;
        }
        if raw.len() > 128 * 1024 {
            return Err("response headers too large".to_string());
        }
        let n = read_more(stream, &mut raw, &mut tmp).await?;
        if n == 0 {
            return Err("connection closed before response".to_string());
        }
    };
    let head = String::from_utf8_lossy(&raw[..header_end]).to_string();
    let mut rest = raw[header_end + 4..].to_vec();
    let mut lines = head.split("\r\n");
    let status_line = lines.next().unwrap_or("");
    let status = status_line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| "invalid HTTP status line".to_string())?;
    let mut content_length: Option<usize> = None;
    let mut chunked = false;
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_ascii_lowercase();
            let value = v.trim();
            if key == "content-length" {
                content_length = value.parse::<usize>().ok();
            } else if key == "transfer-encoding" && value.to_ascii_lowercase().contains("chunked") {
                chunked = true;
            }
        }
    }
    let body = if chunked {
        let mut out = Vec::new();
        loop {
            let line_end = loop {
                if let Some(pos) = find_subslice(&rest, b"\r\n") {
                    break pos;
                }
                let n = read_more(stream, &mut rest, &mut tmp).await?;
                if n == 0 {
                    return Err("truncated chunked response".to_string());
                }
            };
            let size_text = String::from_utf8_lossy(&rest[..line_end]);
            let size_text = size_text.split(';').next().unwrap_or("").trim();
            let size = usize::from_str_radix(size_text, 16)
                .map_err(|_| "invalid chunk size".to_string())?;
            rest.drain(..line_end + 2);
            if size == 0 {
                break;
            }
            if size > max_body || out.len().saturating_add(size) > max_body {
                return Err("response body too large".to_string());
            }
            while rest.len() < size + 2 {
                let n = read_more(stream, &mut rest, &mut tmp).await?;
                if n == 0 {
                    return Err("truncated chunk body".to_string());
                }
            }
            out.extend_from_slice(&rest[..size]);
            rest.drain(..size + 2);
        }
        out
    } else if let Some(len) = content_length {
        if len > max_body {
            return Err("response body too large".to_string());
        }
        while rest.len() < len {
            let n = read_more(stream, &mut rest, &mut tmp).await?;
            if n == 0 {
                break;
            }
        }
        rest.truncate(len);
        rest
    } else {
        loop {
            let n = read_more(stream, &mut rest, &mut tmp).await?;
            if n == 0 {
                break;
            }
            if rest.len() > max_body {
                return Err("response body too large".to_string());
            }
        }
        rest
    };
    Ok(HttpResponse {
        status,
        body,
        peer_fingerprint,
    })
}

pub async fn http_request(
    host: &str,
    port: u16,
    method: &str,
    path: &str,
    json_body: Option<&[u8]>,
    identity: &Identity,
    expected_fingerprint: Option<&str>,
) -> Result<HttpResponse, String> {
    let (mut stream, peer_fingerprint) =
        tls_connect(host, port, identity, expected_fingerprint).await?;
    let mut head = format!(
        "{} {} HTTP/1.1\r\nHost: {}\r\nUser-Agent: Shuttle-LocalSend/0.1\r\nAccept: */*\r\nConnection: close\r\n",
        method,
        path,
        host_header(host, port)
    );
    if let Some(body) = json_body {
        head.push_str("Content-Type: application/json\r\n");
        head.push_str(&format!("Content-Length: {}\r\n", body.len()));
    } else if method == "POST" {
        head.push_str("Content-Length: 0\r\n");
    }
    head.push_str("\r\n");
    stream
        .write_all(head.as_bytes())
        .await
        .map_err(|e| format!("write failed: {}", e))?;
    if let Some(body) = json_body {
        stream
            .write_all(body)
            .await
            .map_err(|e| format!("write failed: {}", e))?;
    }
    stream
        .flush()
        .await
        .map_err(|e| format!("flush failed: {}", e))?;
    read_http_response(&mut stream, peer_fingerprint, MAX_RESPONSE_BODY).await
}

async fn upload_file_stream(
    host: &str,
    port: u16,
    path: &str,
    file_path: &PathBuf,
    size: u64,
    transfer_id: &str,
    state: &Arc<Mutex<LsState>>,
    cancel: &AtomicBool,
    identity: &Identity,
    expected_fingerprint: Option<&str>,
) -> Result<HttpResponse, String> {
    if cancel.load(Ordering::Acquire) {
        return Err("cancelled".to_string());
    }
    let mut file = tokio::fs::File::open(file_path)
        .await
        .map_err(|e| format!("open failed: {}", e))?;
    let (mut stream, peer_fingerprint) =
        tls_connect(host, port, identity, expected_fingerprint).await?;
    let head = format!(
        "POST {} HTTP/1.1\r\nHost: {}\r\nUser-Agent: Shuttle-LocalSend/0.1\r\nAccept: */*\r\nConnection: close\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\n\r\n",
        path,
        host_header(host, port),
        size
    );
    stream
        .write_all(head.as_bytes())
        .await
        .map_err(|e| format!("write failed: {}", e))?;

    let mut buf = vec![0u8; 1024 * 1024];
    let mut sent: u64 = 0;
    let mut remaining = size;
    let mut last_update = 0u64;
    while remaining > 0 {
        if cancel.load(Ordering::Acquire) {
            return Err("cancelled".to_string());
        }
        let want = remaining.min(buf.len() as u64) as usize;
        let n = file
            .read(&mut buf[..want])
            .await
            .map_err(|e| format!("read file failed: {}", e))?;
        if n == 0 {
            return Err("file changed while sending".to_string());
        }
        stream
            .write_all(&buf[..n])
            .await
            .map_err(|e| format!("upload failed: {}", e))?;
        sent += n as u64;
        remaining -= n as u64;
        update_transfer_progress(state, transfer_id, sent, &mut last_update, false);
    }
    if cancel.load(Ordering::Acquire) {
        return Err("cancelled".to_string());
    }
    stream
        .flush()
        .await
        .map_err(|e| format!("upload flush failed: {}", e))?;
    update_transfer_progress(state, transfer_id, sent, &mut last_update, true);
    tokio::time::timeout(
        Duration::from_secs(60),
        read_http_response(&mut stream, peer_fingerprint, 1024 * 1024),
    )
    .await
    .map_err(|_| "upload response timed out".to_string())?
}

// ---------------------------------------------------------------------------
// Discovery registration and manual peer add
// ---------------------------------------------------------------------------

fn parse_peer_device(body: &[u8]) -> Option<DeviceInfo> {
    if let Ok(info) = serde_json::from_slice::<DeviceInfo>(body) {
        if !info.alias.trim().is_empty() || !info.fingerprint.trim().is_empty() {
            return Some(info);
        }
    }
    if let Ok(value) = serde_json::from_slice::<serde_json::Value>(body) {
        if let Some(inner) = value.get("info") {
            if let Ok(info) = serde_json::from_value::<DeviceInfo>(inner.clone()) {
                return Some(info);
            }
        }
    }
    None
}

pub async fn register_peer(
    state: &Arc<Mutex<LsState>>,
    host: &str,
    port: u16,
    fallback: Option<&DeviceInfo>,
    manual: bool,
) -> Result<DeviceInfo, String> {
    let (info, identity) = {
        let st = lock_state(state);
        (st.info.clone(), st.identity.clone())
    };
    let body = serde_json::to_vec(&info).map_err(|e| format!("encode error: {}", e))?;
    let resp = tokio::time::timeout(
        Duration::from_secs(12),
        http_request(
            host,
            port,
            "POST",
            "/api/localsend/v2/register",
            Some(&body),
            &identity,
            None,
        ),
    )
    .await
    .map_err(|_| "register timed out".to_string())??;
    if resp.status != 200 {
        return Err(format!("HTTP {}", resp.status));
    }
    let mut peer_info = parse_peer_device(&resp.body).unwrap_or_default();
    if let Some(fb) = fallback {
        if peer_info.alias.trim().is_empty() {
            peer_info.alias = fb.alias.clone();
        }
        if peer_info.device_model.trim().is_empty() {
            peer_info.device_model = fb.device_model.clone();
        }
        if peer_info.device_type.trim().is_empty() {
            peer_info.device_type = fb.device_type.clone();
        }
        if peer_info.version.trim().is_empty() {
            peer_info.version = fb.version.clone();
        }
        peer_info.download = peer_info.download || fb.download;
    }
    if peer_info.alias.trim().is_empty() {
        peer_info.alias = host.to_string();
    }
    if let Some(cert_fp) = resp.peer_fingerprint.filter(|fp| !fp.is_empty()) {
        peer_info.fingerprint = cert_fp;
    } else if peer_info.fingerprint.trim().is_empty() {
        peer_info.fingerprint = format!("manual:{}:{}", host, port);
    }
    peer_info.port = port;
    peer_info.protocol = "https".to_string();
    peer_info.announce = None;
    peer_info.alias = peer_info.alias.trim().to_string();
    if peer_info.version.trim().is_empty() {
        peer_info.version = PROTOCOL_VERSION.to_string();
    }
    upsert_peer(state, &peer_info, host, port, manual);
    Ok(peer_info)
}

pub async fn manual_add_peer(state: Arc<Mutex<LsState>>, host: String, port: u16) {
    let _ = register_peer(&state, &host, port, None, true).await;
}

// ---------------------------------------------------------------------------
// Outgoing transfer
// ---------------------------------------------------------------------------

pub struct SendFileInput {
    pub path: PathBuf,
    pub file_name: String,
    pub size: u64,
}

pub struct SendFile {
    pub transfer_id: String,
    pub file_id: String,
    pub path: PathBuf,
    pub file_name: String,
    pub size: u64,
    pub mime: String,
    pub cancel: Arc<AtomicBool>,
}

fn mark_failed(state: &Arc<Mutex<LsState>>, ids: &[String], error: &str) {
    for id in ids {
        update_transfer(state, id, |t| {
            if t.status == "waiting" || t.status == "active" {
                t.status = "failed".to_string();
                t.error = Some(error.to_string());
            }
        });
    }
}

fn mark_cancelled(state: &Arc<Mutex<LsState>>, ids: &[String]) {
    for id in ids {
        update_transfer(state, id, |t| {
            if t.status == "waiting" || t.status == "active" {
                t.status = "cancelled".to_string();
                t.updated_ms = now_ms();
            }
        });
    }
}

pub async fn send_batch(
    state: Arc<Mutex<LsState>>,
    peer: PeerEntry,
    batch_id: String,
    files: Vec<SendFile>,
) {
    let transfer_ids: Vec<String> = files.iter().map(|f| f.transfer_id.clone()).collect();
    if files.is_empty() {
        return;
    }
    let (info, identity) = {
        let st = lock_state(&state);
        (st.info.clone(), st.identity.clone())
    };
    let expected = if peer.info.fingerprint.len() == 64
        && peer.info.fingerprint.chars().all(|c| c.is_ascii_hexdigit())
    {
        Some(peer.info.fingerprint.clone())
    } else {
        None
    };
    let mut file_map = HashMap::new();
    for f in &files {
        file_map.insert(
            f.file_id.clone(),
            FileDto {
                id: f.file_id.clone(),
                file_name: f.file_name.clone(),
                size: f.size,
                file_type: Some(f.mime.clone()),
                sha256: None,
                preview: None,
                metadata: None,
            },
        );
    }
    let req = PrepareUploadRequest {
        info,
        files: file_map,
    };
    let body = match serde_json::to_vec(&req) {
        Ok(b) => b,
        Err(e) => {
            mark_failed(&state, &transfer_ids, &format!("encode error: {}", e));
            return;
        }
    };
    let request_fut = http_request(
        &peer.address,
        peer.port,
        "POST",
        "/api/localsend/v2/prepare-upload",
        Some(&body),
        &identity,
        expected.as_deref(),
    );
    tokio::pin!(request_fut);
    let wait_cancel = async {
        loop {
            if files.iter().any(|f| f.cancel.load(Ordering::Acquire)) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    };
    let resp = tokio::select! {
        _ = wait_cancel => {
            mark_cancelled(&state, &transfer_ids);
            let peer_cancel = peer.clone();
            let identity_cancel = identity.clone();
            let expected_cancel = expected.clone();
            tokio::spawn(async move {
                let _ = cancel_pending_remote(&peer_cancel, identity_cancel, expected_cancel).await;
            });
            return;
        }
        result = tokio::time::timeout(Duration::from_secs(120), &mut request_fut) => result,
    };
    let resp = match resp {
        Ok(Ok(r)) => r,
        Ok(Err(e)) => {
            if files.iter().any(|f| f.cancel.load(Ordering::Acquire)) {
                mark_cancelled(&state, &transfer_ids);
            } else {
                mark_failed(&state, &transfer_ids, &e);
            }
            return;
        }
        Err(_) => {
            mark_failed(&state, &transfer_ids, "prepare timed out");
            return;
        }
    };
    match resp.status {
        200 => {}
        204 => {
            for id in &transfer_ids {
                update_transfer(&state, id, |t| {
                    if t.status == "waiting" {
                        t.status = "completed".to_string();
                        t.done = t.size;
                    }
                });
            }
            return;
        }
        401 => {
            mark_failed(&state, &transfer_ids, "pin_required");
            return;
        }
        403 => {
            mark_failed(&state, &transfer_ids, "declined");
            return;
        }
        409 => {
            mark_failed(&state, &transfer_ids, "busy");
            return;
        }
        429 => {
            mark_failed(&state, &transfer_ids, "busy");
            return;
        }
        other => {
            mark_failed(&state, &transfer_ids, &format!("HTTP {}", other));
            return;
        }
    }
    let parsed: PrepareUploadResponse = match serde_json::from_slice(&resp.body) {
        Ok(p) => p,
        Err(_) => {
            mark_failed(&state, &transfer_ids, "invalid response");
            return;
        }
    };
    let session_id = parsed.session_id.trim().to_string();
    if session_id.is_empty() {
        mark_failed(&state, &transfer_ids, "invalid response");
        return;
    }
    let mut accepted = Vec::new();
    for f in files {
        if parsed.files.contains_key(&f.file_id) {
            update_transfer(&state, &f.transfer_id, |t| {
                if t.status == "waiting" {
                    t.status = "active".to_string();
                }
                t.session_id = Some(session_id.clone());
                t.file_id = Some(f.file_id.clone());
            });
            accepted.push(f);
        } else {
            update_transfer(&state, &f.transfer_id, |t| {
                if t.status == "waiting" {
                    t.status = "failed".to_string();
                    t.error = Some("declined".to_string());
                    t.updated_ms = now_ms();
                }
            });
        }
    }
    let _ = batch_id;
    if accepted.is_empty() {
        return;
    }

    let mut queue = accepted.into_iter();
    let mut set: JoinSet<()> = JoinSet::new();
    loop {
        while set.len() < 4 {
            let Some(f) = queue.next() else { break };
            if f.cancel.load(Ordering::Acquire) {
                update_transfer(&state, &f.transfer_id, |t| {
                    t.status = "cancelled".to_string();
                    t.updated_ms = now_ms();
                });
                continue;
            }
            let Some(token) = parsed.files.get(&f.file_id).cloned() else {
                continue;
            };
            let state = state.clone();
            let host = peer.address.clone();
            let port = peer.port;
            let session = session_id.clone();
            let identity = identity.clone();
            let expected = expected.clone();
            set.spawn(async move {
                let path = format!(
                    "/api/localsend/v2/upload?sessionId={}&fileId={}&token={}",
                    percent_encode(&session),
                    percent_encode(&f.file_id),
                    percent_encode(&token)
                );
                let result = upload_file_stream(
                    &host,
                    port,
                    &path,
                    &f.path,
                    f.size,
                    &f.transfer_id,
                    &state,
                    &f.cancel,
                    &identity,
                    expected.as_deref(),
                )
                .await;
                match result {
                    Ok(resp) if (200..300).contains(&resp.status) => {
                        update_transfer(&state, &f.transfer_id, |t| {
                            t.status = "completed".to_string();
                            t.done = t.size;
                            t.updated_ms = now_ms();
                        });
                    }
                    Ok(resp) => {
                        let error = match resp.status {
                            403 => "rejected".to_string(),
                            409 => "busy".to_string(),
                            422 => "checksum mismatch".to_string(),
                            other => format!("HTTP {}", other),
                        };
                        update_transfer(&state, &f.transfer_id, |t| {
                            if t.cancel.load(Ordering::Acquire) {
                                t.status = "cancelled".to_string();
                            } else {
                                t.status = "failed".to_string();
                                t.error = Some(error.clone());
                            }
                            t.updated_ms = now_ms();
                        });
                    }
                    Err(e) => {
                        update_transfer(&state, &f.transfer_id, |t| {
                            if t.cancel.load(Ordering::Acquire) || e == "cancelled" {
                                t.status = "cancelled".to_string();
                            } else {
                                t.status = "failed".to_string();
                                t.error = Some(e.clone());
                            }
                            t.updated_ms = now_ms();
                        });
                    }
                }
            });
        }
        if set.is_empty() {
            break;
        }
        if set.join_next().await.is_none() {
            break;
        }
    }
}

async fn cancel_request(
    peer: &PeerEntry,
    session_id: Option<&str>,
    identity: &Identity,
    expected_fingerprint: Option<&str>,
) -> Result<(), String> {
    let path = match session_id {
        Some(session_id) => format!(
            "/api/localsend/v2/cancel?sessionId={}",
            percent_encode(session_id)
        ),
        None => "/api/localsend/v2/cancel".to_string(),
    };
    let _ = tokio::time::timeout(
        Duration::from_secs(8),
        http_request(
            &peer.address,
            peer.port,
            "POST",
            &path,
            None,
            identity,
            expected_fingerprint,
        ),
    )
    .await
    .map_err(|_| "cancel timed out".to_string())??;
    Ok(())
}

pub async fn cancel_remote(
    peer: &PeerEntry,
    session_id: &str,
    identity: Arc<Identity>,
    expected_fingerprint: Option<String>,
) -> Result<(), String> {
    cancel_request(
        peer,
        Some(session_id),
        &identity,
        expected_fingerprint.as_deref(),
    )
    .await
}

pub async fn cancel_pending_remote(
    peer: &PeerEntry,
    identity: Arc<Identity>,
    expected_fingerprint: Option<String>,
) -> Result<(), String> {
    cancel_request(peer, None, &identity, expected_fingerprint.as_deref()).await
}
