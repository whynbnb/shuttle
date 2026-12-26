pub mod client;
pub mod proto;
pub mod server;
pub mod tls;

#[cfg(test)]
mod tests;

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use tokio::runtime::Runtime;
use tokio::sync::oneshot;

use proto::{
    guess_mime, sanitize_file_name, DeviceInfo, FileDto, PrepareUploadRequest, PROTOCOL_VERSION,
};

/// The LocalSend compatibility implementation is completely isolated from the
/// main Shuttle core: it owns its own runtime, sockets, state and FFI entry
/// points, and only exists between `localsend_open` and `localsend_close`.
static RUNTIME: Mutex<Option<LsRuntime>> = Mutex::new(None);

struct LsRuntime {
    runtime: Runtime,
    state: Arc<Mutex<LsState>>,
    cancel: tokio::sync::watch::Sender<bool>,
    tasks: Vec<tokio::task::JoinHandle<()>>,
}

#[derive(Clone, Debug)]
pub struct LsConfig {
    pub alias: String,
    pub data_dir: String,
    pub download_dir: String,
    pub device_type: String,
    pub device_model: String,
    pub port: u16,
    pub discovery_port: u16,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LsConfigInput {
    #[serde(default)]
    alias: String,
    #[serde(default)]
    data_dir: String,
    #[serde(default)]
    download_dir: String,
    #[serde(default)]
    device_type: String,
    #[serde(default)]
    device_model: String,
    #[serde(default)]
    port: u16,
    #[serde(default)]
    discovery_port: u16,
}

#[derive(Clone)]
pub struct PeerEntry {
    pub info: DeviceInfo,
    pub address: String,
    pub port: u16,
    pub protocol: String,
    pub last_seen_ms: u64,
    pub manual: bool,
}

pub struct PendingIncoming {
    pub request_id: String,
    pub peer_ip: String,
    pub info: DeviceInfo,
    pub files: Vec<FileDto>,
    pub created_ms: u64,
    pub responder: Option<oneshot::Sender<PrepareDecision>>,
}

pub struct PrepareDecision {
    pub accepted: bool,
    pub session_id: String,
    pub tokens: HashMap<String, String>,
}

pub struct SessionFile {
    pub file: FileDto,
    pub token: String,
    pub status: String,
    pub transfer_id: Option<String>,
    pub temp_path: Option<PathBuf>,
    pub final_path: Option<PathBuf>,
}

pub struct IncomingSession {
    pub sender_ip: String,
    pub sender_alias: String,
    pub sender_fingerprint: String,
    pub files: HashMap<String, SessionFile>,
    pub created_ms: u64,
    pub remaining: usize,
}

pub struct TransferEntry {
    pub id: String,
    pub direction: String,
    pub peer_alias: String,
    pub peer_fingerprint: String,
    pub file_name: String,
    pub size: u64,
    pub done: u64,
    pub status: String,
    pub error: Option<String>,
    pub path: String,
    pub updated_ms: u64,
    pub batch_id: Option<String>,
    pub session_id: Option<String>,
    pub file_id: Option<String>,
    pub cancel: Arc<AtomicBool>,
}

pub struct LsState {
    pub cfg: LsConfig,
    pub info: DeviceInfo,
    pub fingerprint: String,
    pub identity: Arc<tls::Identity>,
    pub peers: HashMap<String, PeerEntry>,
    pub pending: Option<PendingIncoming>,
    pub sessions: HashMap<String, IncomingSession>,
    pub transfers: VecDeque<TransferEntry>,
    pub reserved_paths: HashSet<PathBuf>,
    pub temp_files: HashSet<PathBuf>,
    pub discovery_seen: HashMap<String, u64>,
}

pub fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

pub fn new_token() -> String {
    format!("{}{}", new_id(), new_id())
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn lock_state(state: &Arc<Mutex<LsState>>) -> std::sync::MutexGuard<'_, LsState> {
    state.lock().unwrap_or_else(|e| e.into_inner())
}

fn resolve_config(input: LsConfigInput) -> LsConfig {
    let port = if input.port == 0 {
        proto::DEFAULT_PORT
    } else {
        input.port
    };
    let discovery_port = if input.discovery_port == 0 {
        proto::DEFAULT_PORT
    } else {
        input.discovery_port
    };
    let alias = if input.alias.trim().is_empty() {
        crate::net::hostname()
    } else {
        input.alias.trim().to_string()
    };
    let data_dir = if input.data_dir.trim().is_empty() {
        dirs::data_local_dir()
            .unwrap_or_else(|| std::env::temp_dir())
            .join("shuttle")
            .to_string_lossy()
            .into_owned()
    } else {
        input.data_dir.trim().to_string()
    };
    let download_dir = if input.download_dir.trim().is_empty() {
        dirs::download_dir()
            .unwrap_or_else(|| std::env::temp_dir())
            .to_string_lossy()
            .into_owned()
    } else {
        input.download_dir.trim().to_string()
    };
    let device_type = if input.device_type.trim().is_empty() {
        if cfg!(target_os = "android") || cfg!(target_os = "ios") {
            "mobile".to_string()
        } else {
            "desktop".to_string()
        }
    } else {
        input.device_type.trim().to_ascii_lowercase()
    };
    let device_model = if input.device_model.trim().is_empty() {
        if cfg!(target_os = "macos") {
            "macOS".to_string()
        } else if cfg!(target_os = "android") {
            "Android".to_string()
        } else if cfg!(target_os = "windows") {
            "Windows".to_string()
        } else if cfg!(target_os = "linux") {
            "Linux".to_string()
        } else if cfg!(target_os = "ios") {
            "iOS".to_string()
        } else {
            std::env::consts::OS.to_string()
        }
    } else {
        input.device_model.trim().to_string()
    };
    LsConfig {
        alias,
        data_dir,
        download_dir,
        device_type,
        device_model,
        port,
        discovery_port,
    }
}

pub fn make_info(cfg: &LsConfig, fingerprint: &str) -> DeviceInfo {
    DeviceInfo {
        alias: cfg.alias.clone(),
        version: PROTOCOL_VERSION.to_string(),
        device_model: cfg.device_model.clone(),
        device_type: cfg.device_type.clone(),
        fingerprint: fingerprint.to_string(),
        port: cfg.port,
        protocol: "https".to_string(),
        download: false,
        announce: None,
    }
}

/// Insert or refresh a peer discovered via multicast, register or manual add.
pub fn upsert_peer(
    state: &Arc<Mutex<LsState>>,
    raw_info: &DeviceInfo,
    address: &str,
    fallback_port: u16,
    manual: bool,
) {
    let mut info = raw_info.clone().normalized();
    let mut st = lock_state(state);
    if info.fingerprint.trim().is_empty() {
        info.fingerprint = format!("{}:{}", address, info.port);
    }
    if info.fingerprint.eq_ignore_ascii_case(&st.fingerprint) {
        return;
    }
    let port = if info.port == 0 {
        if fallback_port == 0 {
            proto::DEFAULT_PORT
        } else {
            fallback_port
        }
    } else {
        info.port
    };
    info.port = port;
    let key = info.fingerprint.clone();
    let prev_manual = st.peers.get(&key).map(|p| p.manual).unwrap_or(false);
    let protocol = if info.protocol == "http" {
        "http".to_string()
    } else {
        "https".to_string()
    };
    let entry = PeerEntry {
        info,
        address: address.to_string(),
        port,
        protocol,
        last_seen_ms: now_ms(),
        manual: manual || prev_manual,
    };
    st.peers.insert(key, entry);
}

pub fn add_transfer_entry(st: &mut LsState, entry: TransferEntry) {
    while st.transfers.len() >= 100 {
        if let Some(pos) = st
            .transfers
            .iter()
            .position(|t| t.status != "waiting" && t.status != "active")
        {
            st.transfers.remove(pos);
        } else {
            st.transfers.pop_front();
        }
    }
    st.transfers.push_back(entry);
}

pub fn make_transfer(
    direction: &str,
    peer_alias: &str,
    peer_fingerprint: &str,
    file_name: &str,
    size: u64,
    status: &str,
    batch_id: Option<String>,
    session_id: Option<String>,
    file_id: Option<String>,
) -> TransferEntry {
    let now = now_ms();
    TransferEntry {
        id: new_id(),
        direction: direction.to_string(),
        peer_alias: peer_alias.to_string(),
        peer_fingerprint: peer_fingerprint.to_string(),
        file_name: file_name.to_string(),
        size,
        done: 0,
        status: status.to_string(),
        error: None,
        path: String::new(),
        updated_ms: now,
        batch_id,
        session_id,
        file_id,
        cancel: Arc::new(AtomicBool::new(false)),
    }
}

pub fn update_transfer(state: &Arc<Mutex<LsState>>, id: &str, f: impl FnOnce(&mut TransferEntry)) {
    let mut st = lock_state(state);
    if let Some(t) = st.transfers.iter_mut().find(|t| t.id == id) {
        f(t);
        t.updated_ms = now_ms();
    }
}

pub fn update_transfer_progress(
    state: &Arc<Mutex<LsState>>,
    id: &str,
    done: u64,
    last_update: &mut u64,
    force: bool,
) {
    let now = now_ms();
    if !force && now.saturating_sub(*last_update) < 120 {
        return;
    }
    *last_update = now;
    let mut st = lock_state(state);
    if let Some(t) = st.transfers.iter_mut().find(|t| t.id == id) {
        if t.status == "waiting" || t.status == "active" {
            t.done = done;
            t.updated_ms = now;
        }
    }
}

/// Accept or decline a pending incoming LocalSend request.
pub fn respond_pending(
    state: &Arc<Mutex<LsState>>,
    request_id: &str,
    accept: bool,
) -> Result<(), String> {
    let mut st = lock_state(state);
    let Some(pending) = st.pending.as_ref() else {
        return Err("no pending request".to_string());
    };
    if pending.request_id != request_id {
        return Err("request not found".to_string());
    }
    let pending = st.pending.take().unwrap();
    let mut decision = PrepareDecision {
        accepted: false,
        session_id: String::new(),
        tokens: HashMap::new(),
    };
    if accept {
        let session_id = new_id();
        let mut files = HashMap::new();
        let mut tokens = HashMap::new();
        let mut transfer_ids: Vec<(String, String)> = Vec::new();
        for raw_file in pending.files.iter() {
            let mut file = raw_file.clone();
            if file.id.is_empty() {
                file.id = new_id();
            }
            file.file_name = sanitize_file_name(&file.file_name);
            if file.file_name.is_empty() {
                file.file_name = "file".to_string();
            }
            let token = new_token();
            tokens.insert(file.id.clone(), token.clone());
            let transfer = make_transfer(
                "receive",
                &pending.info.alias,
                &pending.info.fingerprint,
                &file.file_name,
                file.size,
                "waiting",
                None,
                Some(session_id.clone()),
                Some(file.id.clone()),
            );
            let tid = transfer.id.clone();
            add_transfer_entry(&mut st, transfer);
            transfer_ids.push((file.id.clone(), tid));
            files.insert(
                file.id.clone(),
                SessionFile {
                    file,
                    token,
                    status: "pending".to_string(),
                    transfer_id: None,
                    temp_path: None,
                    final_path: None,
                },
            );
        }
        for (fid, tid) in transfer_ids {
            if let Some(sf) = files.get_mut(&fid) {
                sf.transfer_id = Some(tid);
            }
        }
        let remaining = files.len();
        st.sessions.insert(
            session_id.clone(),
            IncomingSession {
                sender_ip: pending.peer_ip.clone(),
                sender_alias: pending.info.alias.clone(),
                sender_fingerprint: pending.info.fingerprint.clone(),
                files,
                created_ms: now_ms(),
                remaining,
            },
        );
        decision.accepted = true;
        decision.session_id = session_id;
        decision.tokens = tokens;
    }
    drop(st);
    if let Some(tx) = pending.responder {
        let _ = tx.send(decision);
    }
    Ok(())
}

/// Cancel a receive session (called by the sender via /cancel, or by the UI).
pub fn cancel_session_internal(st: &mut LsState, session_id: &str) {
    if let Some(pending) = st.pending.as_ref() {
        if pending.request_id == session_id {
            let pending = st.pending.take().unwrap();
            if let Some(tx) = pending.responder {
                let _ = tx.send(PrepareDecision {
                    accepted: false,
                    session_id: String::new(),
                    tokens: HashMap::new(),
                });
            }
            return;
        }
    }
    if let Some(session) = st.sessions.remove(session_id) {
        for (_, sf) in session.files {
            if let Some(tid) = sf.transfer_id.as_deref() {
                if let Some(t) = st.transfers.iter_mut().find(|t| t.id == tid) {
                    t.cancel.store(true, Ordering::Release);
                    if t.status == "waiting" || t.status == "active" {
                        t.status = "cancelled".to_string();
                        t.updated_ms = now_ms();
                    }
                }
            }
            if let Some(p) = sf.temp_path {
                let _ = std::fs::remove_file(&p);
                st.temp_files.remove(&p);
            }
            if let Some(p) = sf.final_path {
                st.reserved_paths.remove(&p);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// FFI-facing API (JSON in / JSON out). Kept separate from the Shuttle core.
// ---------------------------------------------------------------------------

pub fn api_open(config_json: &str) -> String {
    let input: LsConfigInput = match serde_json::from_str(config_json) {
        Ok(c) => c,
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": format!("bad config: {}", e) })
                .to_string()
        }
    };
    api_close();
    let cfg = resolve_config(input);
    if let Err(e) = std::fs::create_dir_all(&cfg.download_dir) {
        return serde_json::json!({
            "ok": false,
            "error": format!("cannot create download directory: {}", e)
        })
        .to_string();
    }
    let identity = match tls::load_or_create_identity(&cfg.data_dir) {
        Ok(id) => Arc::new(id),
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": e }).to_string();
        }
    };
    let fingerprint = identity.fingerprint.clone();
    let tls_acceptor = match tls::server_config(&identity) {
        Ok(c) => tokio_rustls::TlsAcceptor::from(c),
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": e }).to_string();
        }
    };
    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .thread_name("shuttle-localsend")
        .build()
    {
        Ok(r) => r,
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": format!("runtime error: {}", e) })
                .to_string()
        }
    };

    let port = cfg.port;
    let discovery_port = cfg.discovery_port;
    let bind = runtime.block_on(async {
        let listener = tokio::net::TcpListener::bind((std::net::Ipv4Addr::UNSPECIFIED, port))
            .await
            .map_err(|e| format!("cannot bind TCP port {}: {}", port, e))?;
        let udp = client::bind_udp(discovery_port)
            .await
            .map_err(|e| format!("cannot bind UDP port {}: {}", discovery_port, e))?;
        Ok::<_, String>((listener, udp))
    });
    let (listener, udp) = match bind {
        Ok(v) => v,
        Err(e) => {
            runtime.shutdown_timeout(Duration::from_millis(100));
            return serde_json::json!({ "ok": false, "error": e }).to_string();
        }
    };

    let info = make_info(&cfg, &fingerprint);
    let state = Arc::new(Mutex::new(LsState {
        cfg,
        info,
        fingerprint: fingerprint.clone(),
        identity,
        peers: HashMap::new(),
        pending: None,
        sessions: HashMap::new(),
        transfers: VecDeque::new(),
        reserved_paths: HashSet::new(),
        temp_files: HashSet::new(),
        discovery_seen: HashMap::new(),
    }));

    let (cancel_tx, cancel_rx) = tokio::sync::watch::channel(false);
    let tasks = vec![
        runtime.spawn(server::run_server(
            listener,
            tls_acceptor,
            state.clone(),
            cancel_rx.clone(),
        )),
        runtime.spawn(client::run_discovery(
            udp,
            state.clone(),
            discovery_port,
            cancel_rx.clone(),
        )),
        runtime.spawn(client::run_maintenance(state.clone(), cancel_rx)),
    ];

    let (alias, download_dir) = {
        let st = lock_state(&state);
        (st.cfg.alias.clone(), st.cfg.download_dir.clone())
    };
    let result = serde_json::json!({
        "ok": true,
        "running": true,
        "alias": alias,
        "fingerprint": fingerprint,
        "port": port,
        "downloadDir": download_dir,
        "peers": [],
        "incoming": null,
        "transfers": [],
    })
    .to_string();
    let mut guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
    *guard = Some(LsRuntime {
        runtime,
        state,
        cancel: cancel_tx,
        tasks,
    });
    result
}

pub fn api_close() {
    let taken = {
        let mut guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
        guard.take()
    };
    if let Some(rt) = taken {
        let LsRuntime {
            runtime,
            state,
            cancel,
            tasks,
        } = rt;
        let temp_files: Vec<PathBuf> = {
            let st = lock_state(&state);
            st.temp_files.iter().cloned().collect()
        };
        let _ = cancel.send(true);
        runtime.block_on(async move {
            for mut h in tasks {
                if tokio::time::timeout(Duration::from_millis(600), &mut h)
                    .await
                    .is_err()
                {
                    h.abort();
                    let _ = h.await;
                }
            }
        });
        runtime.shutdown_timeout(Duration::from_millis(300));
        let remaining: Vec<PathBuf> = {
            let st = lock_state(&state);
            st.temp_files.iter().cloned().collect()
        };
        for p in temp_files.into_iter().chain(remaining) {
            let _ = std::fs::remove_file(p);
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PeerView {
    fingerprint: String,
    alias: String,
    device_model: String,
    device_type: String,
    address: String,
    port: u16,
    protocol: String,
    download: bool,
    last_seen: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IncomingFileView {
    id: String,
    file_name: String,
    size: u64,
    file_type: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IncomingView {
    request_id: String,
    alias: String,
    device_model: String,
    device_type: String,
    fingerprint: String,
    files: Vec<IncomingFileView>,
    total_size: u64,
    created_at: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TransferView {
    id: String,
    direction: String,
    peer_alias: String,
    file_name: String,
    size: u64,
    done: u64,
    status: String,
    error: Option<String>,
    path: String,
    updated_at: u64,
}

pub fn api_poll() -> String {
    let guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
    let Some(rt) = guard.as_ref() else {
        return serde_json::json!({
            "ok": true,
            "running": false,
            "peers": [],
            "incoming": null,
            "transfers": [],
        })
        .to_string();
    };
    let st = lock_state(&rt.state);
    let now = now_ms();
    let mut peers: Vec<PeerView> = st
        .peers
        .values()
        .filter(|p| p.manual || now.saturating_sub(p.last_seen_ms) <= 25_000)
        .map(|p| PeerView {
            fingerprint: p.info.fingerprint.clone(),
            alias: p.info.alias.clone(),
            device_model: p.info.device_model.clone(),
            device_type: p.info.device_type.clone(),
            address: p.address.clone(),
            port: p.port,
            protocol: p.protocol.clone(),
            download: p.info.download,
            last_seen: p.last_seen_ms,
        })
        .collect();
    peers.sort_by(|a, b| a.alias.to_lowercase().cmp(&b.alias.to_lowercase()));

    let incoming = st.pending.as_ref().map(|p| IncomingView {
        request_id: p.request_id.clone(),
        alias: p.info.alias.clone(),
        device_model: p.info.device_model.clone(),
        device_type: p.info.device_type.clone(),
        fingerprint: p.info.fingerprint.clone(),
        files: p
            .files
            .iter()
            .map(|f| IncomingFileView {
                id: f.id.clone(),
                file_name: sanitize_file_name(&f.file_name),
                size: f.size,
                file_type: f.file_type.clone().unwrap_or_default(),
            })
            .collect(),
        total_size: p
            .files
            .iter()
            .fold(0u64, |acc, f| acc.saturating_add(f.size)),
        created_at: p.created_ms,
    });

    let transfers: Vec<TransferView> = st
        .transfers
        .iter()
        .map(|t| TransferView {
            id: t.id.clone(),
            direction: t.direction.clone(),
            peer_alias: t.peer_alias.clone(),
            file_name: t.file_name.clone(),
            size: t.size,
            done: t.done,
            status: t.status.clone(),
            error: t.error.clone(),
            path: t.path.clone(),
            updated_at: t.updated_ms,
        })
        .collect();

    serde_json::json!({
        "ok": true,
        "running": true,
        "alias": st.cfg.alias,
        "fingerprint": st.fingerprint,
        "port": st.cfg.port,
        "downloadDir": st.cfg.download_dir,
        "peers": peers,
        "incoming": incoming,
        "transfers": transfers,
    })
    .to_string()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SendPayload {
    #[serde(default, alias = "peerFingerprint")]
    peer: String,
    #[serde(default)]
    paths: Vec<String>,
}

pub fn api_send(payload: &str) -> String {
    let payload: SendPayload = match serde_json::from_str(payload) {
        Ok(p) => p,
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) })
                .to_string()
        }
    };
    if payload.paths.is_empty() {
        return serde_json::json!({ "ok": false, "error": "no files" }).to_string();
    }
    let guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
    let Some(rt) = guard.as_ref() else {
        return serde_json::json!({ "ok": false, "error": "not running" }).to_string();
    };
    let peer = {
        let st = lock_state(&rt.state);
        st.peers.get(&payload.peer).map(|p| PeerEntry {
            info: p.info.clone(),
            address: p.address.clone(),
            port: p.port,
            protocol: p.protocol.clone(),
            last_seen_ms: p.last_seen_ms,
            manual: p.manual,
        })
    };
    let Some(peer) = peer else {
        return serde_json::json!({ "ok": false, "error": "device not found" }).to_string();
    };
    if peer.protocol != "https" {
        return serde_json::json!({ "ok": false, "error": "only HTTPS peers are supported" })
            .to_string();
    }

    let mut files = Vec::new();
    for raw_path in &payload.paths {
        let path = PathBuf::from(raw_path);
        let meta = match std::fs::metadata(&path) {
            Ok(m) => m,
            Err(e) => {
                return serde_json::json!({ "ok": false, "error": format!("cannot read {}: {}", raw_path, e) })
                    .to_string()
            }
        };
        if !meta.is_file() {
            return serde_json::json!({ "ok": false, "error": "only files are supported" })
                .to_string();
        }
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("file")
            .to_string();
        files.push(client::SendFileInput {
            path,
            file_name: name,
            size: meta.len(),
        });
    }

    let batch_id = new_id();
    let mut client_files = Vec::new();
    let mut ids = Vec::new();
    {
        let mut st = lock_state(&rt.state);
        for f in files {
            let mime = guess_mime(&f.file_name);
            let entry = make_transfer(
                "send",
                &peer.info.alias,
                &peer.info.fingerprint,
                &f.file_name,
                f.size,
                "waiting",
                Some(batch_id.clone()),
                None,
                None,
            );
            let tid = entry.id.clone();
            let cancel = entry.cancel.clone();
            let file_id = new_id();
            add_transfer_entry(&mut st, entry);
            ids.push(tid.clone());
            client_files.push(client::SendFile {
                transfer_id: tid,
                file_id,
                path: f.path,
                file_name: f.file_name,
                size: f.size,
                mime,
                cancel,
            });
        }
    }
    rt.runtime.spawn(client::send_batch(
        rt.state.clone(),
        peer,
        batch_id.clone(),
        client_files,
    ));
    serde_json::json!({ "ok": true, "batchId": batch_id, "ids": ids }).to_string()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RespondPayload {
    request_id: String,
    #[serde(default)]
    accept: bool,
}

pub fn api_respond(payload: &str) -> String {
    let payload: RespondPayload = match serde_json::from_str(payload) {
        Ok(p) => p,
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) })
                .to_string()
        }
    };
    let guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
    let Some(rt) = guard.as_ref() else {
        return serde_json::json!({ "ok": false, "error": "not running" }).to_string();
    };
    match respond_pending(&rt.state, &payload.request_id, payload.accept) {
        Ok(()) => serde_json::json!({ "ok": true }).to_string(),
        Err(e) => serde_json::json!({ "ok": false, "error": e }).to_string(),
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CancelPayload {
    id: String,
}

pub fn api_cancel(payload: &str) -> String {
    let payload: CancelPayload = match serde_json::from_str(payload) {
        Ok(p) => p,
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) })
                .to_string()
        }
    };
    let guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
    let Some(rt) = guard.as_ref() else {
        return serde_json::json!({ "ok": false, "error": "not running" }).to_string();
    };
    let mut cancel_remotes: Vec<(PeerEntry, String, Arc<tls::Identity>)> = Vec::new();
    {
        let mut st = lock_state(&rt.state);
        let Some(target) = st.transfers.iter().find(|t| t.id == payload.id) else {
            return serde_json::json!({ "ok": false, "error": "transfer not found" }).to_string();
        };
        let batch_id = target.batch_id.clone();
        let direction = target.direction.clone();
        let peer_fp = target.peer_fingerprint.clone();
        let session_id = target.session_id.clone();
        if direction == "receive" {
            if let Some(sid) = session_id {
                cancel_session_internal(&mut st, &sid);
            } else {
                if let Some(t) = st.transfers.iter_mut().find(|t| t.id == payload.id) {
                    t.cancel.store(true, Ordering::Release);
                    t.status = "cancelled".to_string();
                    t.updated_ms = now_ms();
                }
            }
        } else {
            let mut sessions = HashSet::new();
            for t in st.transfers.iter_mut() {
                let same_batch = match (&batch_id, &t.batch_id) {
                    (Some(a), Some(b)) => a == b,
                    _ => t.id == payload.id,
                };
                if same_batch && t.direction == "send" {
                    t.cancel.store(true, Ordering::Release);
                    if t.status == "waiting" || t.status == "active" {
                        t.status = "cancelled".to_string();
                        t.updated_ms = now_ms();
                    }
                    if let Some(sid) = &t.session_id {
                        sessions.insert(sid.clone());
                    }
                }
            }
            let identity = st.identity.clone();
            if let Some(peer) = st.peers.get(&peer_fp) {
                let p = PeerEntry {
                    info: peer.info.clone(),
                    address: peer.address.clone(),
                    port: peer.port,
                    protocol: peer.protocol.clone(),
                    last_seen_ms: peer.last_seen_ms,
                    manual: peer.manual,
                };
                for sid in sessions {
                    cancel_remotes.push((p.clone(), sid, identity.clone()));
                }
            }
        }
    }
    for (peer, sid, identity) in cancel_remotes {
        rt.runtime.spawn(async move {
            let expected = if peer.info.fingerprint.len() == 64 {
                Some(peer.info.fingerprint.clone())
            } else {
                None
            };
            let _ = client::cancel_remote(&peer, &sid, identity, expected).await;
        });
    }
    serde_json::json!({ "ok": true }).to_string()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AddPeerPayload {
    address: String,
    #[serde(default)]
    port: u16,
}

pub fn api_add_peer(payload: &str) -> String {
    let payload: AddPeerPayload = match serde_json::from_str(payload) {
        Ok(p) => p,
        Err(e) => {
            return serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) })
                .to_string()
        }
    };
    let raw = payload
        .address
        .trim()
        .trim_start_matches("https://")
        .trim_start_matches("http://")
        .trim_end_matches('/');
    if raw.is_empty() {
        return serde_json::json!({ "ok": false, "error": "invalid address" }).to_string();
    }
    let mut port = payload.port;
    let host = if raw.starts_with('[') {
        if let Some(end) = raw.find(']') {
            let h = raw[1..end].to_string();
            if let Some(rest) = raw[end + 1..].strip_prefix(':') {
                if let Ok(p) = rest.parse::<u16>() {
                    port = p;
                }
            }
            h
        } else {
            raw.to_string()
        }
    } else if raw.matches(':').count() == 1 {
        let (h, p) = raw.split_once(':').unwrap();
        if let Ok(parsed) = p.parse::<u16>() {
            port = parsed;
            h.to_string()
        } else {
            raw.to_string()
        }
    } else {
        raw.to_string()
    };
    if host.trim().is_empty() {
        return serde_json::json!({ "ok": false, "error": "invalid address" }).to_string();
    }
    if port == 0 {
        port = proto::DEFAULT_PORT;
    }
    let guard = RUNTIME.lock().unwrap_or_else(|e| e.into_inner());
    let Some(rt) = guard.as_ref() else {
        return serde_json::json!({ "ok": false, "error": "not running" }).to_string();
    };
    rt.runtime.spawn(client::manual_add_peer(
        rt.state.clone(),
        host.clone(),
        port,
    ));
    serde_json::json!({ "ok": true, "host": host, "port": port }).to_string()
}

// ---------------------------------------------------------------------------
// State helpers used by the server/client modules.
// ---------------------------------------------------------------------------

pub fn current_info(state: &Arc<Mutex<LsState>>, announce: Option<bool>) -> DeviceInfo {
    let mut info = lock_state(state).info.clone();
    info.announce = announce;
    info
}

pub fn prepare_request_parts(req: &PrepareUploadRequest) -> (DeviceInfo, Vec<FileDto>) {
    let mut info = req.info.clone().normalized();
    if info.alias.trim().is_empty() {
        info.alias = "LocalSend".to_string();
    }
    if info.fingerprint.trim().is_empty() {
        info.fingerprint = format!("unknown:{}", info.alias);
    }
    let mut files = Vec::new();
    for (id, file) in req.files.iter() {
        let mut f = file.clone();
        f.id = id.clone();
        if f.file_name.trim().is_empty() {
            f.file_name = "file".to_string();
        }
        files.push(f);
    }
    files.sort_by(|a, b| a.file_name.cmp(&b.file_name));
    (info, files)
}
