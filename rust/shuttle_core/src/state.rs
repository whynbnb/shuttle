use std::collections::{HashMap, HashSet};
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, oneshot, RwLock};

use crate::net;
use crate::protocol::Endpoint;

pub const CHUNK_SIZE: u64 = 4 * 1024 * 1024;
pub const DISCOVERY_PORT: u16 = 53318;
pub const TCP_PORT: u16 = 53319;
pub const MULTICAST_V4: [u8; 4] = [224, 0, 0, 167];
pub const MULTICAST_V6: &str = "ff02::167";

pub const SCAN_MODE_ALWAYS: &str = "always";
pub const SCAN_MODE_FAST: &str = "fast";
pub const SCAN_MODE_MEDIUM: &str = "medium";
pub const SCAN_MODE_SLOW: &str = "slow";

pub fn is_desktop_platform(platform: &str) -> bool {
    matches!(
        platform.trim().to_ascii_lowercase().as_str(),
        "macos" | "windows" | "linux"
    )
}

/// Desktop defaults to fast, mobile/default fallback to medium.
pub fn default_scan_mode_for_platform(platform: &str) -> String {
    if is_desktop_platform(platform) {
        SCAN_MODE_FAST.to_string()
    } else {
        SCAN_MODE_MEDIUM.to_string()
    }
}

/// Unknown/legacy values fall back to the platform default strategy.
pub fn normalize_scan_mode_for_platform(raw: &str, platform: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        SCAN_MODE_ALWAYS => SCAN_MODE_ALWAYS.to_string(),
        SCAN_MODE_FAST => SCAN_MODE_FAST.to_string(),
        SCAN_MODE_MEDIUM => SCAN_MODE_MEDIUM.to_string(),
        SCAN_MODE_SLOW => SCAN_MODE_SLOW.to_string(),
        _ => default_scan_mode_for_platform(platform),
    }
}

pub fn normalize_scan_mode(raw: &str) -> String {
    normalize_scan_mode_for_platform(raw, "")
}

pub fn normalize_trusted_devices(raw: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for id in raw {
        let id = id.trim();
        if id.is_empty() || id.len() > 128 {
            continue;
        }
        if !out.iter().any(|x: &String| x == id) {
            out.push(id.to_string());
        }
        if out.len() >= 256 {
            break;
        }
    }
    out
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub fn new_id() -> String {
    uuid::Uuid::new_v4().to_string()
}

pub fn load_or_create_identity(data_dir: &PathBuf) -> String {
    let _ = std::fs::create_dir_all(data_dir);
    let path = data_dir.join("identity.txt");
    if let Ok(s) = std::fs::read_to_string(&path) {
        let s = s.trim().to_string();
        if !s.is_empty() {
            return s;
        }
    }
    let id = new_id();
    let _ = std::fs::write(&path, &id);
    id
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Config {
    pub device_name: String,
    pub download_dir: String,
    pub tcp_port: u16,
    pub discovery_port: u16,
    pub auto_accept: bool,
    pub max_connections: u32,
    pub data_dir: String,
    #[serde(default)]
    pub platform: String,
    #[serde(default = "crate::protocol::default_room")]
    pub room: String,
    #[serde(default)]
    pub scan_mode: String,
    /// Device IDs allowed to skip the incoming-transfer prompt even when
    /// `auto_accept` is false.
    #[serde(default)]
    pub trusted_devices: Vec<String>,
    /// Save incoming files under a subfolder named after the sending device.
    #[serde(default)]
    pub organize_by_sender: bool,
    /// Maximum accepted total size of one incoming transfer (0 = unlimited).
    #[serde(default)]
    pub max_receive_bytes: u64,
}

impl Default for Config {
    fn default() -> Self {
        let host = crate::net::hostname();
        let platform = std::env::consts::OS.to_string();
        let scan_mode = default_scan_mode_for_platform(&platform);
        Config {
            device_name: host,
            download_dir: dirs::download_dir()
                .unwrap_or_else(|| PathBuf::from("."))
                .to_string_lossy()
                .to_string(),
            tcp_port: TCP_PORT,
            discovery_port: DISCOVERY_PORT,
            auto_accept: true,
            max_connections: 8,
            data_dir: dirs::data_dir()
                .unwrap_or_else(|| PathBuf::from("."))
                .join("shuttle")
                .to_string_lossy()
                .to_string(),
            platform,
            room: crate::protocol::default_room(),
            scan_mode,
            trusted_devices: Vec::new(),
            organize_by_sender: false,
            max_receive_bytes: 0,
        }
    }
}

impl Config {
    pub fn data_path(&self) -> PathBuf {
        PathBuf::from(&self.data_dir)
    }
}

/// A manually entered peer endpoint persisted so routed/VPN peers that cannot
/// be discovered by broadcast are probed on every scan.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub struct ManualPeer {
    pub address: String,
    #[serde(default = "crate::protocol::default_discovery_port")]
    pub discovery_port: u16,
}

/// Remembered success/failure recency for a connectable peer address. Used to
/// demote recently failed paths so retries fail over to other interfaces/IPs.
#[derive(Clone, Debug, Default)]
pub struct AddrHealth {
    pub last_success: u64,
    pub last_failure: u64,
    pub fail_count: u32,
    pub rtt_ms: u64,
}

const ADDR_FAIL_COOLDOWN_MS: u64 = 20_000;

impl AddrHealth {
    pub fn recently_failed(&self, now: u64) -> bool {
        self.last_failure > self.last_success
            && now.saturating_sub(self.last_failure) < ADDR_FAIL_COOLDOWN_MS
    }
}

#[derive(Clone, Debug)]
pub struct Peer {
    pub endpoint: Endpoint,
    pub addresses: Vec<String>,
    pub last_seen: u64,
    pub seen_count: u64,
}

impl Peer {
    pub fn online(&self) -> bool {
        now_ms().saturating_sub(self.last_seen) < 12_000
    }
}

#[derive(Serialize, Clone, Debug)]
pub struct PeerInfo {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub tcp_port: u16,
    pub addresses: Vec<String>,
    pub last_seen: u64,
    pub online: bool,
    pub room: String,
    pub version: u32,
    pub capabilities: Vec<String>,
}

impl From<&Peer> for PeerInfo {
    fn from(p: &Peer) -> Self {
        PeerInfo {
            id: p.endpoint.device_id.clone(),
            name: p.endpoint.device_name.clone(),
            platform: p.endpoint.platform.clone(),
            tcp_port: p.endpoint.tcp_port,
            addresses: p.addresses.clone(),
            last_seen: p.last_seen,
            online: p.online(),
            room: p.endpoint.room.clone(),
            version: p.endpoint.version,
            capabilities: p.endpoint.capabilities.clone(),
        }
    }
}

#[derive(Serialize, Clone, Debug)]
pub struct TransferFile {
    pub id: u32,
    pub name: String,
    pub size: u64,
    pub done: u64,
    pub path: String,
    pub status: String,
}

#[derive(Serialize, Clone, Debug)]
pub struct TransferInfo {
    pub id: String,
    pub direction: String, // "send" | "receive"
    pub peer_id: String,
    pub peer_name: String,
    pub status: String, // pending|active|done|error|cancelled
    pub total_bytes: u64,
    pub done_bytes: u64,
    pub speed: u64,
    pub files: Vec<TransferFile>,
    pub error: Option<String>,
    pub started_at: u64,
    pub finished_at: u64,
    /// Non-empty when this transfer belongs to a chat-room file message.
    pub room: String,
    pub room_msg_id: String,
}

#[derive(Serialize, Clone, Debug)]
pub struct TextInfo {
    pub id: String,
    pub direction: String, // "send" | "receive"
    pub peer_id: String,
    pub peer_name: String,
    pub status: String, // sent | received | error
    pub text: String,
    pub error: Option<String>,
    pub at: u64,
    /// Non-empty when this text was sent to a chat room.
    pub room: String,
}

/// A room text message waiting to be delivered to one room member. Persisted
/// so temporary disconnects and app restarts do not lose the message.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub struct TextOutboxJob {
    pub msg_id: String,
    pub room: String,
    pub text: String,
    pub target_id: String,
}

/// A room file delivery job persisted so it survives app restarts and can be
/// resumed after a temporary network disconnect.
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct OutboxJob {
    pub msg_id: String,
    pub transfer_id: String,
    pub target_id: String,
    pub peer_name: String,
    pub room: String,
    pub paths: Vec<String>,
}

#[derive(Serialize, Clone, Debug)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    Peers { peers: Vec<PeerInfo> },
    Transfer { transfer: TransferInfo },
    Text { text: TextInfo },
    Incoming {
        transfer_id: String,
        from: PeerInfo,
        files: Vec<TransferFile>,
        total_bytes: u64,
    },
    /// Sent when an incoming prompt is no longer valid (user declined, timed
    /// out, or the sender vanished), so the UI can drop queued prompts.
    IncomingClosed { transfer_id: String },
    /// Another room member deleted a chat history entry.
    RoomDelete { room: String, id: String },
    /// Discovery scan activity: `scanning` while the aggressive window is
    /// active; `timed_out` once it backed off without finding any online peer.
    Scan { scanning: bool, timed_out: bool },
    Log { level: String, message: String },
}

pub struct ActiveRecv {
    pub session: tokio::sync::Mutex<RecvSession>,
    pub conns: AtomicUsize,
    pub cancel: Arc<AtomicBool>,
    /// Per-transfer E2EE master key, present when the control connection
    /// negotiated the `e2ee` capability.
    pub session_key: Option<[u8; 32]>,
    /// Peer IP that opened the control connection; data connections must match.
    pub peer_ip: std::net::IpAddr,
    /// Data connection indexes already accepted for this transfer.
    pub data_indices: std::sync::Mutex<HashSet<u32>>,
}

pub struct RecvSession {
    pub transfer_id: String,
    pub files: Vec<RecvFile>,
    pub manifest: crate::protocol::Manifest,
}

pub struct RecvFile {
    pub meta: crate::protocol::FileMeta,
    pub path: PathBuf,
    pub received: Vec<bool>, // per chunk index
    pub done_bytes: u64,
}

impl RecvSession {
    pub fn file_mut(&mut self, id: u32) -> Option<&mut RecvFile> {
        self.files.iter_mut().find(|f| f.meta.id == id)
    }
}

pub struct TransferProgress {
    pub total: u64,
    pub done: AtomicU64,
    pub files: Vec<AtomicU64>,
}

impl TransferProgress {
    pub fn new(sizes: &[u64]) -> Self {
        TransferProgress {
            total: sizes.iter().sum(),
            done: AtomicU64::new(0),
            files: sizes.iter().map(|_| AtomicU64::new(0)).collect(),
        }
    }
}

pub struct AppState {
    pub device_id: String,
    pub data_dir: PathBuf,
    pub config: RwLock<Config>,
    pub outbox: std::sync::Mutex<Vec<OutboxJob>>,
    pub text_outbox: std::sync::Mutex<Vec<TextOutboxJob>>,
    pub manual_peers: std::sync::Mutex<Vec<ManualPeer>>,
    pub peers: RwLock<HashMap<String, Peer>>,
    pub addr_health: std::sync::Mutex<HashMap<String, AddrHealth>>,
    pub transfers: RwLock<HashMap<String, TransferInfo>>,
    pub progress: RwLock<HashMap<String, Arc<TransferProgress>>>,
    pub active_recv: RwLock<HashMap<String, Arc<ActiveRecv>>>,
    /// Cancellation flags for outgoing transfers.
    pub cancel: RwLock<HashMap<String, Arc<AtomicBool>>>,
    /// Cancellation flags for incoming transfers (kept separate so a remote
    /// transfer id can never overwrite a local outgoing transfer's flag).
    pub recv_cancel: RwLock<HashMap<String, Arc<AtomicBool>>>,
    pub pending: tokio::sync::Mutex<HashMap<String, oneshot::Sender<bool>>>,
    /// Serializes resume bitmap snapshots so concurrent data workers cannot
    /// overwrite a newer checkpoint with an older one.
    pub resume_lock: tokio::sync::Mutex<()>,
    /// Transfer IDs currently reserved by an incoming control handler. Held
    /// from manifest validation through completion so concurrent duplicate
    /// manifests cannot race filesystem/session setup.
    pub incoming_ids: std::sync::Mutex<HashSet<String>>,
    /// Wakes the discovery announcer for a user-triggered scan.
    pub scan_notify: tokio::sync::Notify,
    /// Wakes the announcer when a peer is newly seen so it can switch from
    /// low-frequency background probes to the normal online heartbeat.
    pub peer_notify: tokio::sync::Notify,
    pub event_tx: mpsc::UnboundedSender<Event>,
}

static STATE: std::sync::Mutex<Option<Arc<AppState>>> = std::sync::Mutex::new(None);
static EVENT_CB: AtomicUsize = AtomicUsize::new(0);

pub type EventCallback = unsafe extern "C" fn(*const std::os::raw::c_char, usize);

pub fn set_event_cb(cb: usize) {
    EVENT_CB.store(cb, Ordering::Release);
}

pub fn clear_event_cb() {
    EVENT_CB.store(0, Ordering::Release);
}

pub fn emit(state: &Arc<AppState>, ev: Event) {
    let _ = state.event_tx.send(ev);
}

pub fn outbox_path(data_dir: &std::path::Path) -> PathBuf {
    data_dir.join("room_outbox.json")
}

fn load_outbox(data_dir: &std::path::Path) -> Vec<OutboxJob> {
    std::fs::read_to_string(outbox_path(data_dir))
        .ok()
        .and_then(|s| serde_json::from_str::<Vec<OutboxJob>>(&s).ok())
        .unwrap_or_default()
}

fn persist_outbox(data_dir: &std::path::Path, jobs: &[OutboxJob]) {
    let _ = std::fs::create_dir_all(data_dir);
    let tmp = data_dir.join("room_outbox.json.tmp");
    if let Ok(s) = serde_json::to_string(jobs) {
        if std::fs::write(&tmp, s).is_ok() {
            let _ = std::fs::rename(&tmp, outbox_path(data_dir));
        }
    }
}

pub fn outbox_upsert(state: &Arc<AppState>, job: OutboxJob) {
    if let Ok(mut jobs) = state.outbox.lock() {
        jobs.retain(|j| j.transfer_id != job.transfer_id);
        jobs.push(job);
        persist_outbox(&state.data_dir, &jobs);
    }
}

pub fn outbox_remove(state: &Arc<AppState>, transfer_id: &str) {
    if let Ok(mut jobs) = state.outbox.lock() {
        let before = jobs.len();
        jobs.retain(|j| j.transfer_id != transfer_id);
        if jobs.len() != before {
            persist_outbox(&state.data_dir, &jobs);
        }
    }
}

pub fn outbox_jobs(state: &Arc<AppState>) -> Vec<OutboxJob> {
    state
        .outbox
        .lock()
        .map(|jobs| jobs.clone())
        .unwrap_or_default()
}

pub fn text_outbox_path(data_dir: &std::path::Path) -> PathBuf {
    data_dir.join("room_text_outbox.json")
}

fn load_text_outbox(data_dir: &std::path::Path) -> Vec<TextOutboxJob> {
    std::fs::read_to_string(text_outbox_path(data_dir))
        .ok()
        .and_then(|s| serde_json::from_str::<Vec<TextOutboxJob>>(&s).ok())
        .unwrap_or_default()
}

fn persist_text_outbox(data_dir: &std::path::Path, jobs: &[TextOutboxJob]) {
    let _ = std::fs::create_dir_all(data_dir);
    let tmp = data_dir.join("room_text_outbox.json.tmp");
    if let Ok(s) = serde_json::to_string(jobs) {
        if std::fs::write(&tmp, s).is_ok() {
            let _ = std::fs::rename(&tmp, text_outbox_path(data_dir));
        }
    }
}

pub fn text_outbox_upsert(state: &Arc<AppState>, job: TextOutboxJob) {
    if let Ok(mut jobs) = state.text_outbox.lock() {
        jobs.retain(|j| !(j.msg_id == job.msg_id && j.target_id == job.target_id));
        jobs.push(job);
        persist_text_outbox(&state.data_dir, &jobs);
    }
}

pub fn text_outbox_remove(state: &Arc<AppState>, msg_id: &str, target_id: &str) {
    if let Ok(mut jobs) = state.text_outbox.lock() {
        let before = jobs.len();
        jobs.retain(|j| !(j.msg_id == msg_id && j.target_id == target_id));
        if jobs.len() != before {
            persist_text_outbox(&state.data_dir, &jobs);
        }
    }
}

pub fn text_outbox_remove_message(state: &Arc<AppState>, msg_id: &str) {
    if let Ok(mut jobs) = state.text_outbox.lock() {
        let before = jobs.len();
        jobs.retain(|j| j.msg_id != msg_id);
        if jobs.len() != before {
            persist_text_outbox(&state.data_dir, &jobs);
        }
    }
}

pub fn text_outbox_has(state: &Arc<AppState>, msg_id: &str, target_id: &str) -> bool {
    state
        .text_outbox
        .lock()
        .map(|jobs| {
            jobs.iter()
                .any(|j| j.msg_id == msg_id && j.target_id == target_id)
        })
        .unwrap_or(false)
}

pub fn text_outbox_jobs(state: &Arc<AppState>) -> Vec<TextOutboxJob> {
    state
        .text_outbox
        .lock()
        .map(|jobs| jobs.clone())
        .unwrap_or_default()
}

fn manual_peers_path(data_dir: &std::path::Path) -> PathBuf {
    data_dir.join("manual_peers.json")
}

fn load_manual_peers(data_dir: &std::path::Path) -> Vec<ManualPeer> {
    std::fs::read_to_string(manual_peers_path(data_dir))
        .ok()
        .and_then(|s| serde_json::from_str::<Vec<ManualPeer>>(&s).ok())
        .unwrap_or_default()
}

fn persist_manual_peers(data_dir: &std::path::Path, list: &[ManualPeer]) {
    let _ = std::fs::create_dir_all(data_dir);
    let tmp = data_dir.join("manual_peers.json.tmp");
    if let Ok(s) = serde_json::to_string(list) {
        if std::fs::write(&tmp, s).is_ok() {
            let _ = std::fs::rename(&tmp, manual_peers_path(data_dir));
        }
    }
}

pub fn manual_peers_snapshot(state: &Arc<AppState>) -> Vec<ManualPeer> {
    state
        .manual_peers
        .lock()
        .map(|list| list.clone())
        .unwrap_or_default()
}

/// Persist and start probing a manually added peer. Returns true when the
/// entry was newly added (duplicates are still re-triggered by the caller).
pub fn add_manual_peer(state: &Arc<AppState>, peer: ManualPeer) -> bool {
    let address = peer.address.trim().to_string();
    if address.is_empty() || peer.discovery_port == 0 {
        return false;
    }
    let peer = ManualPeer {
        address,
        discovery_port: peer.discovery_port,
    };
    let mut list = match state.manual_peers.lock() {
        Ok(l) => l,
        Err(_) => return false,
    };
    if list.iter().any(|m| m == &peer) {
        return false;
    }
    list.push(peer);
    if list.len() > 64 {
        let drop_n = list.len() - 64;
        list.drain(0..drop_n);
    }
    persist_manual_peers(&state.data_dir, &list);
    true
}

pub fn init_state(cfg: Config) -> (Arc<AppState>, mpsc::UnboundedReceiver<Event>) {
    let (tx, rx) = mpsc::unbounded_channel::<Event>();
    let data_dir = cfg.data_path();
    let device_id = load_or_create_identity(&data_dir);
    let outbox = load_outbox(&data_dir);
    let text_outbox = load_text_outbox(&data_dir);
    let manual_peers = load_manual_peers(&data_dir);
    let state = Arc::new(AppState {
        device_id,
        data_dir,
        config: RwLock::new(cfg),
        outbox: std::sync::Mutex::new(outbox),
        text_outbox: std::sync::Mutex::new(text_outbox),
        manual_peers: std::sync::Mutex::new(manual_peers),
        peers: RwLock::new(HashMap::new()),
        addr_health: std::sync::Mutex::new(HashMap::new()),
        transfers: RwLock::new(HashMap::new()),
        progress: RwLock::new(HashMap::new()),
        active_recv: RwLock::new(HashMap::new()),
        cancel: RwLock::new(HashMap::new()),
        recv_cancel: RwLock::new(HashMap::new()),
        pending: tokio::sync::Mutex::new(HashMap::new()),
        resume_lock: tokio::sync::Mutex::new(()),
        incoming_ids: std::sync::Mutex::new(HashSet::new()),
        scan_notify: tokio::sync::Notify::new(),
        peer_notify: tokio::sync::Notify::new(),
        event_tx: tx,
    });
    if let Ok(mut slot) = STATE.lock() {
        *slot = Some(state.clone());
    }
    (state, rx)
}

pub fn clear_state() {
    if let Ok(mut slot) = STATE.lock() {
        *slot = None;
    }
}

pub fn state() -> Option<Arc<AppState>> {
    STATE.lock().ok().and_then(|slot| slot.clone())
}

/// Event pump: serialize events and hand them off to the Dart callback.
/// Peer updates are coalesced to keep the FFI bridge cheap.
pub async fn event_pump(mut rx: mpsc::UnboundedReceiver<Event>) {
    let mut dirty_peer: Option<Vec<PeerInfo>> = None;
    let mut ticker = tokio::time::interval(std::time::Duration::from_millis(400));
    loop {
        tokio::select! {
            maybe = rx.recv() => {
                match maybe {
                    Some(Event::Peers { peers }) => { dirty_peer = Some(peers); }
                    Some(ev) => { dispatch(&ev); }
                    None => break,
                }
            }
            _ = ticker.tick() => {
                if let Some(p) = dirty_peer.take() {
                    dispatch(&Event::Peers { peers: p });
                }
            }
        }
    }
}

fn dispatch(ev: &Event) {
    let cb = EVENT_CB.load(Ordering::Acquire);
    if cb == 0 {
        return;
    }
    let s = match serde_json::to_string(ev) {
        Ok(s) => s,
        Err(_) => return,
    };
    let c = match std::ffi::CString::new(s) {
        Ok(c) => c,
        Err(_) => return,
    };
    // `NativeCallable.listener` delivers asynchronously, so ownership of the
    // string is handed to Dart, which frees it via `shuttle_string_free`.
    let ptr = c.into_raw();
    unsafe {
        let f: EventCallback = std::mem::transmute(cb);
        f(ptr, 0);
    }
}

// ---- peer helpers ----

/// Merge the observed source address and any advertised local addresses into
/// a peer's address list.
///
/// * New peers advertise their complete local address set: use it (deduped and
///   bounded), appending the datagram source if it was not listed. This makes
///   dual-IP / multi-NIC hosts reachable via every address and drops stale
///   addresses after a network change.
/// * Legacy peers have no advertised list: keep previously learned addresses
///   and add the newly observed source at the front.
fn merge_peer_addresses(
    existing: &[String],
    observed: &str,
    advertised: &[String],
) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let push = |addr: &str, out: &mut Vec<String>, seen: &mut HashSet<String>| {
        let addr = addr.trim();
        if addr.is_empty() || out.len() >= net::MAX_PEER_ADDRESSES {
            return;
        }
        if seen.insert(addr.to_string()) {
            out.push(addr.to_string());
        }
    };

    let observed = observed.trim();
    if !advertised.is_empty() {
        for a in advertised {
            push(a, &mut out, &mut seen);
        }
        push(observed, &mut out, &mut seen);
    } else {
        // Most recent observed address first so a device that moved networks
        // tries its new address immediately, while keeping known alternates.
        if !observed.is_empty() && !existing.iter().any(|a| a == observed) {
            push(observed, &mut out, &mut seen);
        }
        for a in existing {
            push(a, &mut out, &mut seen);
        }
        push(observed, &mut out, &mut seen);
    }
    out
}

/// Maximum number of peer records kept in memory. Prevents spoofed discovery
/// floods with random device IDs from growing the map without bound.
pub const MAX_PEERS: usize = 512;

pub async fn upsert_peer(state: &Arc<AppState>, ep: Endpoint, addr: String) -> bool {
    // Returns whether the observable peer snapshot changed.
    let mut ep = ep;
    if !crate::protocol::valid_device_id(&ep.device_id) {
        return false;
    }
    crate::protocol::sanitize_endpoint(&mut ep);
    let raw_observed = addr.trim();
    let observed = if raw_observed.is_empty() {
        String::new()
    } else if net::peer_socket_addr(raw_observed, 1).is_some() {
        raw_observed.to_string()
    } else {
        return false;
    };
    let advertised = net::sanitize_advertised_addresses(&ep.addresses);
    ep.addresses = advertised.clone();

    let mut peers = state.peers.write().await;
    let mut changed = false;
    match peers.get_mut(&ep.device_id) {
        Some(p) => {
            let was_offline = !p.online();
            let merged = merge_peer_addresses(&p.addresses, &observed, &advertised);
            if merged != p.addresses {
                p.addresses = merged;
                changed = true;
            }
            if p.endpoint.device_name != ep.device_name
                || p.endpoint.platform != ep.platform
                || p.endpoint.tcp_port != ep.tcp_port
                || p.endpoint.discovery_port != ep.discovery_port
                || p.endpoint.version != ep.version
                || p.endpoint.room != ep.room
                || p.endpoint.capabilities != ep.capabilities
                || p.endpoint.addresses != ep.addresses
            {
                p.endpoint = ep;
                changed = true;
            }
            p.last_seen = now_ms();
            p.seen_count = p.seen_count.saturating_add(1);
            if was_offline {
                changed = true;
            }
        }
        None => {
            if peers.len() >= MAX_PEERS {
                // Drop the least-recently-seen entry to make room.
                if let Some(oldest) = peers
                    .iter()
                    .min_by_key(|(_, p)| p.last_seen)
                    .map(|(id, _)| id.clone())
                {
                    peers.remove(&oldest);
                }
                if peers.len() >= MAX_PEERS {
                    return false;
                }
            }
            let addresses = merge_peer_addresses(&[], &observed, &advertised);
            ep.addresses = advertised;
            peers.insert(
                ep.device_id.clone(),
                Peer {
                    endpoint: ep,
                    addresses,
                    last_seen: now_ms(),
                    seen_count: 1,
                },
            );
            changed = true;
        }
    }
    if changed {
        state.peer_notify.notify_one();
    }
    changed
}

pub fn addr_health_key(addr: SocketAddr) -> String {
    format!("{}|{}", net::socket_ip_string(addr), addr.port())
}

pub fn mark_addr_success(state: &Arc<AppState>, addr: SocketAddr, rtt_ms: u64) {
    if let Ok(mut map) = state.addr_health.lock() {
        let entry = map.entry(addr_health_key(addr)).or_default();
        entry.last_success = now_ms();
        entry.fail_count = 0;
        entry.rtt_ms = rtt_ms;
        if map.len() > 256 {
            let cutoff = now_ms().saturating_sub(300_000);
            map.retain(|_, h| h.last_success.max(h.last_failure) >= cutoff);
        }
    }
}

pub fn mark_addr_failure(state: &Arc<AppState>, addr: SocketAddr) {
    if let Ok(mut map) = state.addr_health.lock() {
        let entry = map.entry(addr_health_key(addr)).or_default();
        entry.last_failure = now_ms();
        entry.fail_count = entry.fail_count.saturating_add(1);
        if map.len() > 256 {
            let cutoff = now_ms().saturating_sub(300_000);
            map.retain(|_, h| h.last_success.max(h.last_failure) >= cutoff);
        }
    }
}

pub fn addr_health_snapshot(state: &Arc<AppState>) -> HashMap<String, AddrHealth> {
    state
        .addr_health
        .lock()
        .map(|map| map.clone())
        .unwrap_or_default()
}

pub async fn peer_snapshot(state: &Arc<AppState>) -> Vec<PeerInfo> {
    let peers = state.peers.read().await;
    let mut v: Vec<PeerInfo> = peers.values().map(PeerInfo::from).collect();
    v.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    v
}

pub async fn emit_peers(state: &Arc<AppState>) {
    let peers = peer_snapshot(state).await;
    emit(state, Event::Peers { peers });
}

pub async fn emit_transfer(state: &Arc<AppState>, t: TransferInfo) {
    emit(state, Event::Transfer { transfer: t });
}

pub async fn progress_pump(state: Arc<AppState>) {
    let mut meters: HashMap<String, SpeedMeter> = HashMap::new();
    let mut ticker = tokio::time::interval(std::time::Duration::from_millis(400));
    loop {
        ticker.tick().await;
        let entries: Vec<(String, Arc<TransferProgress>)> = state
            .progress
            .read()
            .await
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        if entries.is_empty() {
            meters.clear();
            continue;
        }
        meters.retain(|id, _| entries.iter().any(|(eid, _)| eid == id));
        let mut snapshots = Vec::new();
        {
            let mut transfers = state.transfers.write().await;
            for (id, p) in &entries {
                let Some(t) = transfers.get_mut(id) else { continue };
                if t.status != "active" && t.status != "pending" {
                    continue;
                }
                let done = p.done.load(Ordering::Relaxed).min(p.total);
                t.done_bytes = done;
                for (i, f) in t.files.iter_mut().enumerate() {
                    if let Some(a) = p.files.get(i) {
                        f.done = a.load(Ordering::Relaxed);
                    }
                    if f.done >= f.size {
                        if f.status != "done" {
                            f.status = "done".into();
                        }
                    } else if f.done > 0 {
                        f.status = "active".into();
                    }
                }
                let m = meters.entry(id.clone()).or_insert_with(|| {
                    // Seed with the already-present bytes so resumed/deduped
                    // transfers don't report a bogus initial speed spike.
                    let mut sm = SpeedMeter::new();
                    sm.last_bytes = done;
                    sm
                });
                t.speed = m.tick(done);
                snapshots.push(t.clone());
            }
        }
        for t in snapshots {
            emit_transfer(&state, t).await;
        }
    }
}

pub async fn update_transfer<F: FnOnce(&mut TransferInfo)>(
    state: &Arc<AppState>,
    id: &str,
    f: F,
) {
    let snapshot = {
        let mut map = state.transfers.write().await;
        if let Some(t) = map.get_mut(id) {
            f(t);
            t.clone()
        } else {
            return;
        }
    };
    emit_transfer(state, snapshot).await;
}

pub fn log(state: &Arc<AppState>, level: &str, message: impl Into<String>) {
    emit(
        state,
        Event::Log {
            level: level.into(),
            message: message.into(),
        },
    );
}

pub struct SpeedMeter {
    last_bytes: u64,
    last_t: u64,
    pub speed: u64,
}

impl SpeedMeter {
    pub fn new() -> Self {
        SpeedMeter {
            last_bytes: 0,
            last_t: now_ms(),
            speed: 0,
        }
    }
    pub fn tick(&mut self, total: u64) -> u64 {
        let t = now_ms();
        let dt = t.saturating_sub(self.last_t);
        if dt >= 250 {
            let db = total.saturating_sub(self.last_bytes);
            self.speed = if dt > 0 { db * 1000 / dt } else { 0 };
            self.last_bytes = total;
            self.last_t = t;
        }
        self.speed
    }
}



#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn advertised_multi_ip_addresses_are_merged_and_stale_ones_replaced() {
        let advertised = vec!["192.168.1.10".to_string(), "10.0.0.10".to_string()];
        // Source address is one of the advertised ones: keep stable order.
        let merged = merge_peer_addresses(&[], "192.168.1.10", &advertised);
        assert_eq!(merged, advertised);

        // Source from an older/different view is still kept as an extra path.
        let merged = merge_peer_addresses(&[], "172.16.0.10", &advertised);
        assert_eq!(merged, vec!["192.168.1.10", "10.0.0.10", "172.16.0.10"]);

        // A new advertised set replaces stale addresses instead of piling up.
        let next = vec!["192.168.2.10".to_string(), "10.0.0.10".to_string()];
        let merged = merge_peer_addresses(&merged, "192.168.2.10", &next);
        assert_eq!(merged, next);
    }

    #[test]
    fn trusted_devices_are_normalized_and_bounded() {
        let raw = vec![
            " peer-1 ".to_string(),
            "".to_string(),
            "peer-1".to_string(),
            "x".repeat(200),
            "peer-2".to_string(),
        ];
        let clean = normalize_trusted_devices(&raw);
        assert_eq!(clean, vec!["peer-1".to_string(), "peer-2".to_string()]);
    }

    #[test]
    fn text_outbox_persists_across_reloads() {
        let dir = std::env::temp_dir().join(format!("shuttle_text_outbox_test_{}", new_id()));
        let jobs = vec![TextOutboxJob {
            msg_id: "m1".into(),
            room: "team".into(),
            text: "hello offline".into(),
            target_id: "peer-1".into(),
        }];
        persist_text_outbox(&dir, &jobs);
        assert_eq!(load_text_outbox(&dir), jobs);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn manual_peers_persist_across_reloads() {
        let dir = std::env::temp_dir().join(format!("shuttle_manual_test_{}", new_id()));
        let peers = vec![
            ManualPeer {
                address: "192.168.1.50".into(),
                discovery_port: 53318,
            },
            ManualPeer {
                address: "fe80::1%en0".into(),
                discovery_port: 54444,
            },
        ];
        persist_manual_peers(&dir, &peers);
        assert_eq!(load_manual_peers(&dir), peers);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn legacy_peer_keeps_alternate_addresses_when_source_changes() {
        let existing = vec!["192.168.1.20".to_string(), "10.0.0.20".to_string()];
        let merged = merge_peer_addresses(&existing, "10.0.0.20", &[]);
        // Set is unchanged, so order stays stable (no peer event churn).
        assert_eq!(merged, existing);

        let merged = merge_peer_addresses(&existing, "172.16.0.20", &[]);
        assert_eq!(
            merged,
            vec!["172.16.0.20", "192.168.1.20", "10.0.0.20"]
        );

        let many: Vec<String> = (0..40).map(|i| format!("10.2.0.{}", i)).collect();
        let bounded = merge_peer_addresses(&many, "192.168.9.9", &[]);
        assert!(bounded.len() <= net::MAX_PEER_ADDRESSES);
        assert_eq!(bounded[0], "192.168.9.9");
    }
}
