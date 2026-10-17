use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use once_cell::sync::OnceCell;
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, oneshot, RwLock};

use crate::protocol::Endpoint;

pub const CHUNK_SIZE: u64 = 4 * 1024 * 1024;
pub const DISCOVERY_PORT: u16 = 53318;
pub const TCP_PORT: u16 = 53319;
pub const MULTICAST_V4: [u8; 4] = [224, 0, 0, 167];
pub const MULTICAST_V6: &str = "ff02::167";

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
}

impl Default for Config {
    fn default() -> Self {
        let host = crate::net::hostname();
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
            platform: std::env::consts::OS.to_string(),
        }
    }
}

impl Config {
    pub fn data_path(&self) -> PathBuf {
        PathBuf::from(&self.data_dir)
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
    Log { level: String, message: String },
}

pub struct ActiveRecv {
    pub session: tokio::sync::Mutex<RecvSession>,
    pub conns: AtomicUsize,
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
    pub config: RwLock<Config>,
    pub peers: RwLock<HashMap<String, Peer>>,
    pub transfers: RwLock<HashMap<String, TransferInfo>>,
    pub progress: RwLock<HashMap<String, Arc<TransferProgress>>>,
    pub active_recv: RwLock<HashMap<String, Arc<ActiveRecv>>>,
    pub cancel: RwLock<HashMap<String, Arc<AtomicBool>>>,
    pub pending: tokio::sync::Mutex<HashMap<String, oneshot::Sender<bool>>>,
    pub event_tx: mpsc::UnboundedSender<Event>,
}

static STATE: OnceCell<Arc<AppState>> = OnceCell::new();
static EVENT_CB: OnceCell<usize> = OnceCell::new();

pub type EventCallback = unsafe extern "C" fn(*const std::os::raw::c_char, usize);

pub fn set_event_cb(cb: usize) {
    let _ = EVENT_CB.set(cb);
}

pub fn emit(state: &Arc<AppState>, ev: Event) {
    let _ = state.event_tx.send(ev);
}

pub fn init_state(cfg: Config) -> Arc<AppState> {
    let (tx, mut rx) = mpsc::unbounded_channel::<Event>();
    let device_id = load_or_create_identity(&cfg.data_path());
    let state = Arc::new(AppState {
        device_id,
        config: RwLock::new(cfg),
        peers: RwLock::new(HashMap::new()),
        transfers: RwLock::new(HashMap::new()),
        progress: RwLock::new(HashMap::new()),
        active_recv: RwLock::new(HashMap::new()),
        cancel: RwLock::new(HashMap::new()),
        pending: tokio::sync::Mutex::new(HashMap::new()),
        event_tx: tx,
    });

    // Event pump: serialize and hand off to the Dart callback.
    tokio::spawn(async move {
        // Coalesce peer updates.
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
    });

    let _ = STATE.set(state.clone());
    state
}

pub fn state() -> Option<Arc<AppState>> {
    STATE.get().cloned()
}

fn dispatch(ev: &Event) {
    let Some(cb) = EVENT_CB.get() else {
        return;
    };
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
        let f: EventCallback = std::mem::transmute(*cb);
        f(ptr, 0);
    }
}

// ---- peer helpers ----

pub async fn upsert_peer(
    state: &Arc<AppState>,
    ep: Endpoint,
    addr: String,
    reply_requested: bool,
) -> (bool, bool) {
    // returns (changed, should_reply)
    let mut peers = state.peers.write().await;
    let mut changed = false;
    let should_reply;
    match peers.get_mut(&ep.device_id) {
        Some(p) => {
            if !p.addresses.contains(&addr) {
                p.addresses.push(addr.clone());
                changed = true;
            }
            if p.endpoint.device_name != ep.device_name || p.endpoint.tcp_port != ep.tcp_port {
                p.endpoint = ep.clone();
                changed = true;
            }
            let was_offline = !p.online();
            p.last_seen = now_ms();
            p.seen_count = p.seen_count.saturating_add(1);
            if was_offline {
                changed = true;
            }
            should_reply = false;
        }
        None => {
            peers.insert(
                ep.device_id.clone(),
                Peer {
                    endpoint: ep,
                    addresses: vec![addr],
                    last_seen: now_ms(),
                    seen_count: 1,
                },
            );
            changed = true;
            should_reply = true;
        }
    }
    let _ = reply_requested;
    (changed, should_reply)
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
                    if f.size > 0 && f.done >= f.size {
                        if f.status != "done" {
                            f.status = "done".into();
                        }
                    } else if f.done > 0 {
                        f.status = "active".into();
                    }
                }
                let m = meters.entry(id.clone()).or_insert_with(SpeedMeter::new);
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

