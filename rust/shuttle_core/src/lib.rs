mod crypto;
mod discovery;
mod hash;
mod localsend;
mod net;
mod protocol;
mod sender;
mod server;
mod state;
mod wire;

use std::ffi::{c_char, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

use tokio::runtime::Runtime;
use tokio::task::{JoinHandle, JoinSet};

use crate::state::{init_state, Config};

static RT: OnceLock<Runtime> = OnceLock::new();
static RUNNING: AtomicBool = AtomicBool::new(false);
static TASKS: Mutex<Vec<JoinHandle<()>>> = Mutex::new(Vec::new());

fn rt() -> &'static Runtime {
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(4)
            .enable_all()
            .thread_name("shuttle-core")
            .build()
            .expect("failed to build tokio runtime")
    })
}

fn to_c_string(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => CString::new("{}").unwrap().into_raw(),
    }
}

unsafe fn cstr_to_string(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    CStr::from_ptr(p).to_string_lossy().into_owned()
}

async fn start_all(
    state: std::sync::Arc<state::AppState>,
    rx: tokio::sync::mpsc::UnboundedReceiver<state::Event>,
) {
    state::log(&state, "info", "Shuttle core starting");
    let mut tasks = JoinSet::new();
    tasks.spawn(async move { state::event_pump(rx).await });
    {
        let st = state.clone();
        tasks.spawn(async move { state::progress_pump(st).await });
    }
    {
        let st = state.clone();
        if let Err(e) = discovery::start(st.clone(), &mut tasks).await {
            state::log(&st, "error", format!("discovery failed: {}", e));
        }
    }
    {
        let st = state.clone();
        tasks.spawn(async move {
            if let Err(e) = server::run_server(st.clone()).await {
                state::log(&st, "error", format!("transfer server failed: {}", e));
            }
        });
    }
    // Resume room file deliveries that were still in flight when the app last
    // exited / was killed. They wait for their target peer and resume chunks.
    for job in state::outbox_jobs(&state) {
        let st = state.clone();
        spawn_tracked(async move {
            if let Err(e) = sender::send_files_reliable(
                st,
                job.transfer_id,
                job.target_id,
                job.paths,
                job.room,
                job.msg_id,
                job.peer_name,
            )
            .await
            {
                eprintln!("[shuttle] resume room send error: {e}");
            }
        });
    }
    for job in state::text_outbox_jobs(&state) {
        let st = state.clone();
        spawn_tracked(async move {
            if let Err(e) = sender::send_room_text_reliable(
                st,
                job.msg_id,
                job.room,
                job.text,
                job.target_id,
            )
            .await
            {
                eprintln!("[shuttle] resume room text error: {e}");
            }
        });
    }
    // Keep all child tasks alive together; aborting this supervisor drops the
    // JoinSet, which aborts every child task and releases all sockets.
    while let Some(res) = tasks.join_next().await {
        if let Err(e) = res {
            if !e.is_cancelled() {
                state::log(&state, "error", format!("core task failed: {e}"));
            }
        }
    }
}

fn spawn_tracked<F>(fut: F)
where
    F: std::future::Future<Output = ()> + Send + 'static,
{
    let handle = rt().spawn(fut);
    if let Ok(mut tasks) = TASKS.lock() {
        tasks.retain(|h| !h.is_finished());
        tasks.push(handle);
    }
}

fn stop_internal(clear_cb: bool) {
    RUNNING.store(false, Ordering::Release);
    let handles = TASKS
        .lock()
        .map(|mut guard| std::mem::take(&mut *guard))
        .unwrap_or_default();
    for h in &handles {
        h.abort();
    }
    if !handles.is_empty() {
        let _ = rt().block_on(async move {
            for h in handles {
                let _ = h.await;
            }
        });
    }
    state::clear_state();
    if clear_cb {
        state::clear_event_cb();
    }
}

// ---------------------------------------------------------------------------
// LocalSend compatibility FFI (isolated from the main Shuttle core)
// ---------------------------------------------------------------------------

#[no_mangle]
pub extern "C" fn localsend_open(config_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(config_json) };
    to_c_string(localsend::api_open(&json))
}

#[no_mangle]
pub extern "C" fn localsend_close() {
    localsend::api_close();
}

#[no_mangle]
pub extern "C" fn localsend_poll() -> *mut c_char {
    to_c_string(localsend::api_poll())
}

#[no_mangle]
pub extern "C" fn localsend_send(payload: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload) };
    to_c_string(localsend::api_send(&json))
}

#[no_mangle]
pub extern "C" fn localsend_respond(payload: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload) };
    to_c_string(localsend::api_respond(&json))
}

#[no_mangle]
pub extern "C" fn localsend_cancel(payload: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload) };
    to_c_string(localsend::api_cancel(&json))
}

#[no_mangle]
pub extern "C" fn localsend_add_peer(payload: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload) };
    to_c_string(localsend::api_add_peer(&json))
}

/// Register the Dart event callback. `cb` is the native function pointer
/// obtained from `NativeCallable.listener(...).nativeFunction`.
#[no_mangle]
pub extern "C" fn shuttle_init(cb: usize) -> i32 {
    if cb == 0 {
        return -1;
    }
    // A hot restart may register a new callback while the old core instance is
    // still alive. Tear it down before swapping callbacks so the old tasks can
    // never invoke the previous isolate's callable.
    if RUNNING.load(Ordering::Acquire) {
        state::clear_event_cb();
        stop_internal(false);
    }
    state::set_event_cb(cb);
    0
}

/// Start the core. `config_json` is a serialized `Config`. Returns a JSON
/// object `{"ok":true,"deviceId":"..."}` or `{"ok":false,"error":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_start(config_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(config_json) };
    let mut cfg: Config = match serde_json::from_str(&json) {
        Ok(c) => c,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad config: {}", e) }).to_string(),
            )
        }
    };
    if cfg.tcp_port == 0 || cfg.discovery_port == 0 {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "ports must be non-zero" }).to_string(),
        );
    }
    cfg.device_name = crate::net::normalize_device_name(&cfg.device_name);
    cfg.device_name = protocol::clean_text(&cfg.device_name, protocol::MAX_DEVICE_NAME_LEN);
    if cfg.device_name.is_empty() {
        cfg.device_name = crate::net::hostname();
    }
    cfg.download_dir = cfg.download_dir.trim().to_string();
    if cfg.download_dir.is_empty() {
        cfg.download_dir = Config::default().download_dir;
    }
    cfg.data_dir = cfg.data_dir.trim().to_string();
    if cfg.data_dir.is_empty() {
        cfg.data_dir = Config::default().data_dir;
    }
    cfg.platform = cfg.platform.trim().to_string();
    if cfg.platform.is_empty() {
        cfg.platform = std::env::consts::OS.to_string();
    }
    cfg.room = protocol::clean_text(&cfg.room, protocol::MAX_ROOM_LEN);
    if cfg.room.is_empty() {
        cfg.room = protocol::default_room();
    }
    cfg.scan_mode = state::normalize_scan_mode_for_platform(&cfg.scan_mode, &cfg.platform);
    cfg.trusted_devices = state::normalize_trusted_devices(&cfg.trusted_devices);
    cfg.max_connections = cfg.max_connections.clamp(1, 64);

    // Support hot restart / repeated start calls cleanly: stop the previous
    // instance first, but keep the freshly registered Dart callback.
    stop_internal(false);

    let _guard = rt().enter();
    let (state, rx) = init_state(cfg);
    let device_id = state.device_id.clone();
    RUNNING.store(true, Ordering::Release);
    spawn_tracked(async move { start_all(state, rx).await });
    to_c_string(serde_json::json!({ "ok": true, "deviceId": device_id }).to_string())
}

#[no_mangle]
pub extern "C" fn shuttle_stop() {
    stop_internal(true);
}

#[no_mangle]
pub extern "C" fn shuttle_running() -> i32 {
    if RUNNING.load(Ordering::Acquire) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn shuttle_get_peers() -> *mut c_char {
    let Some(state) = state::state() else {
        return to_c_string("[]".into());
    };
    let peers = rt().block_on(async move { state::peer_snapshot(&state).await });
    to_c_string(serde_json::to_string(&peers).unwrap_or_else(|_| "[]".into()))
}

#[no_mangle]
pub extern "C" fn shuttle_get_transfers() -> *mut c_char {
    let Some(state) = state::state() else {
        return to_c_string("[]".into());
    };
    let list = rt().block_on(async move {
        let map = state.transfers.read().await;
        let mut v: Vec<_> = map.values().cloned().collect();
        v.sort_by(|a, b| b.started_at.cmp(&a.started_at));
        v
    });
    to_c_string(serde_json::to_string(&list).unwrap_or_else(|_| "[]".into()))
}

/// `payload_json` = `{"targetId":"...","files":["/abs/path", ...]}`.
/// Returns `{"ok":true,"transferId":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_send(payload_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload_json) };
    #[derive(serde::Deserialize)]
    struct Req {
        #[serde(rename = "targetId")]
        target_id: String,
        files: Vec<String>,
    }
    let req: Req = match serde_json::from_str(&json) {
        Ok(r) => r,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) }).to_string(),
            )
        }
    };
    let Some(state) = state::state() else {
        return to_c_string(serde_json::json!({ "ok": false, "error": "core not started" }).to_string());
    };
    let transfer_id = state::new_id();
    let id_clone = transfer_id.clone();
    spawn_tracked(async move {
        if let Err(e) = sender::send_files(state, id_clone, req.target_id, req.files).await {
            eprintln!("[shuttle] send error: {}", e);
        }
    });
    to_c_string(serde_json::json!({ "ok": true, "transferId": transfer_id }).to_string())
}

/// `payload_json` = `{"targetId":"...","text":"..."}`.
/// Returns `{"ok":true,"id":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_send_text(payload_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload_json) };
    #[derive(serde::Deserialize)]
    struct Req {
        #[serde(rename = "targetId")]
        target_id: String,
        text: String,
    }
    let req: Req = match serde_json::from_str(&json) {
        Ok(r) => r,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) }).to_string(),
            )
        }
    };
    let Some(state) = state::state() else {
        return to_c_string(serde_json::json!({ "ok": false, "error": "core not started" }).to_string());
    };
    let id = state::new_id();
    let id_clone = id.clone();
    spawn_tracked(async move {
        if let Err(e) = sender::send_text(state, id_clone, req.target_id, req.text).await {
            eprintln!("[shuttle] send text error: {e}");
        }
    });
    to_c_string(serde_json::json!({ "ok": true, "id": id }).to_string())
}

/// Broadcast a text message to all online members of a chat room.
/// `payload_json` = `{"room":"...","text":"..."}` -> `{"ok":true,"id":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_send_room_text(payload_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload_json) };
    #[derive(serde::Deserialize)]
    struct Req {
        room: String,
        text: String,
    }
    let req: Req = match serde_json::from_str(&json) {
        Ok(r) => r,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) }).to_string(),
            )
        }
    };
    let room = req.room.trim().to_string();
    if room.is_empty() || room.len() > 128 {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "invalid room" }).to_string(),
        );
    }
    if req.text.is_empty() {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "empty text" }).to_string(),
        );
    }
    if req.text.len() > protocol::MAX_TEXT_BYTES {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "text too large" }).to_string(),
        );
    }
    let Some(state) = state::state() else {
        return to_c_string(serde_json::json!({ "ok": false, "error": "core not started" }).to_string());
    };
    let targets = {
        let st = state.clone();
        let room = room.clone();
        rt().block_on(async move {
            let peers = st.peers.read().await;
            peers
                .values()
                .filter(|p| p.endpoint.device_id != st.device_id && p.endpoint.room == room)
                .map(|p| p.endpoint.device_id.clone())
                .collect::<Vec<_>>()
        })
    };
    if targets.is_empty() {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "no online devices in room" }).to_string(),
        );
    }
    let id = state::new_id();
    // Show the message in the local room timeline immediately; it becomes
    // "sent" once at least one target accepts it, while unreachable targets
    // stay in the persistent text outbox.
    state::emit(
        &state,
        state::Event::Text {
            text: state::TextInfo {
                id: id.clone(),
                direction: "send".into(),
                peer_id: String::new(),
                peer_name: room.clone(),
                status: "waiting".into(),
                text: req.text.clone(),
                error: None,
                at: state::now_ms(),
                room: room.clone(),
            },
        },
    );
    for target_id in targets {
        state::text_outbox_upsert(
            &state,
            state::TextOutboxJob {
                msg_id: id.clone(),
                room: room.clone(),
                text: req.text.clone(),
                target_id: target_id.clone(),
            },
        );
        let st = state.clone();
        let id_clone = id.clone();
        let room_clone = room.clone();
        let text_clone = req.text.clone();
        spawn_tracked(async move {
            if let Err(e) = sender::send_room_text_reliable(
                st,
                id_clone,
                room_clone,
                text_clone,
                target_id,
            )
            .await
            {
                eprintln!("[shuttle] send room text error: {e}");
            }
        });
    }
    to_c_string(serde_json::json!({ "ok": true, "id": id }).to_string())
}

/// Broadcast files to every device currently in a chat room. Delivery is
/// reliable: each target gets its own resumable transfer with persistent
/// outbox state.
/// `payload_json` = `{"room":"...","files":[...]}` -> `{"ok":true,"msgId":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_send_room_files(payload_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload_json) };
    #[derive(serde::Deserialize)]
    struct Req {
        room: String,
        files: Vec<String>,
    }
    let req: Req = match serde_json::from_str(&json) {
        Ok(r) => r,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) }).to_string(),
            )
        }
    };
    let room = req.room.trim().to_string();
    if room.is_empty() || room.len() > 128 {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "invalid room" }).to_string(),
        );
    }
    if req.files.is_empty() {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "no files selected" }).to_string(),
        );
    }
    let Some(state) = state::state() else {
        return to_c_string(serde_json::json!({ "ok": false, "error": "core not started" }).to_string());
    };
    let targets = {
        let st = state.clone();
        let room = room.clone();
        rt().block_on(async move {
            let peers = st.peers.read().await;
            peers
                .values()
                .filter(|p| {
                    p.endpoint.device_id != st.device_id && p.endpoint.room == room
                })
                .map(|p| {
                    (
                        p.endpoint.device_id.clone(),
                        p.endpoint.device_name.clone(),
                    )
                })
                .collect::<Vec<_>>()
        })
    };
    if targets.is_empty() {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "no devices in room" }).to_string(),
        );
    }
    let msg_id = state::new_id();
    for (target_id, peer_name) in targets {
        let transfer_id = state::new_id();
        state::outbox_upsert(
            &state,
            state::OutboxJob {
                msg_id: msg_id.clone(),
                transfer_id: transfer_id.clone(),
                target_id: target_id.clone(),
                peer_name: peer_name.clone(),
                room: room.clone(),
                paths: req.files.clone(),
            },
        );
        let st = state.clone();
        let paths = req.files.clone();
        let room_clone = room.clone();
        let msg_clone = msg_id.clone();
        spawn_tracked(async move {
            if let Err(e) = sender::send_files_reliable(
                st,
                transfer_id,
                target_id,
                paths,
                room_clone,
                msg_clone,
                peer_name,
            )
            .await
            {
                eprintln!("[shuttle] room file send error: {e}");
            }
        });
    }
    to_c_string(serde_json::json!({ "ok": true, "msgId": msg_id }).to_string())
}

/// Delete a chat-room history entry and propagate the deletion to every
/// currently online member of that room.
/// `payload_json` = `{"room":"...","msgId":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_delete_room_message(payload_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload_json) };
    #[derive(serde::Deserialize)]
    struct Req {
        room: String,
        #[serde(rename = "msgId")]
        msg_id: String,
    }
    let req: Req = match serde_json::from_str(&json) {
        Ok(r) => r,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) }).to_string(),
            )
        }
    };
    let room = req.room.trim().to_string();
    let msg_id = req.msg_id.trim().to_string();
    if room.is_empty() || msg_id.is_empty() || room.len() > 128 || msg_id.len() > 128 {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "invalid delete request" }).to_string(),
        );
    }
    let Some(state) = state::state() else {
        return to_c_string(serde_json::json!({ "ok": false, "error": "core not started" }).to_string());
    };
    state::text_outbox_remove_message(&state, &msg_id);
    let targets = {
        let st = state.clone();
        let room = room.clone();
        rt().block_on(async move {
            let peers = st.peers.read().await;
            peers
                .values()
                .filter(|p| {
                    p.online()
                        && p.endpoint.device_id != st.device_id
                        && p.endpoint.room == room
                })
                .map(|p| p.endpoint.device_id.clone())
                .collect::<Vec<_>>()
        })
    };
    if !targets.is_empty() {
        spawn_tracked(async move {
            if let Err(e) = sender::send_room_delete(state, room, msg_id, targets).await {
                eprintln!("[shuttle] send room delete error: {e}");
            }
        });
    }
    to_c_string(serde_json::json!({ "ok": true }).to_string())
}

/// Manually add a peer address (IP or IP:port) to probe over unicast.
/// `payload_json` = `{"address":"192.168.1.5"}` or `{"address":"192.168.1.5:53318"}`.
/// Returns `{"ok":true,"address":"...","port":53318}` or `{"ok":false,"error":"..."}`.
/// Return the local interface addresses for QR pairing display.
/// `{"addresses":["192.168.1.5","10.0.0.5"]}`.
#[no_mangle]
pub extern "C" fn shuttle_local_addresses() -> *mut c_char {
    to_c_string(serde_json::json!({ "addresses": net::local_addresses() }).to_string())
}

#[no_mangle]
pub extern "C" fn shuttle_add_peer(payload_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(payload_json) };
    #[derive(serde::Deserialize)]
    struct Req {
        address: String,
        #[serde(default)]
        port: Option<u16>,
    }
    let req: Req = match serde_json::from_str(&json) {
        Ok(r) => r,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad request: {}", e) }).to_string(),
            )
        }
    };
    let Some(state) = state::state() else {
        return to_c_string(serde_json::json!({ "ok": false, "error": "core not started" }).to_string());
    };
    let default_port = req
        .port
        .filter(|p| *p != 0)
        .unwrap_or(state::DISCOVERY_PORT);
    if req.address.len() > 512 {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "invalid address or port" }).to_string(),
        );
    }
    let Some((host, port)) = net::parse_host_port(&req.address, default_port) else {
        return to_c_string(
            serde_json::json!({ "ok": false, "error": "invalid address or port" }).to_string(),
        );
    };
    state::add_manual_peer(
        &state,
        state::ManualPeer {
            address: host.clone(),
            discovery_port: port,
        },
    );
    state.scan_notify.notify_one();
    to_c_string(
        serde_json::json!({ "ok": true, "address": host, "port": port }).to_string(),
    )
}

#[no_mangle]
pub extern "C" fn shuttle_cancel(transfer_id: *const c_char) -> i32 {
    let id = unsafe { cstr_to_string(transfer_id) };
    let Some(state) = state::state() else { return -1 };
    let flag = rt().block_on(async move {
        if let Some(f) = state.cancel.read().await.get(&id).cloned() {
            Some(f)
        } else {
            state.recv_cancel.read().await.get(&id).cloned()
        }
    });
    match flag {
        Some(f) => {
            f.store(true, Ordering::Relaxed);
            0
        }
        None => -1,
    }
}

/// Answer a pending incoming-transfer prompt. `accept` is 0/1.
#[no_mangle]
pub extern "C" fn shuttle_respond(transfer_id: *const c_char, accept: i32) -> i32 {
    let id = unsafe { cstr_to_string(transfer_id) };
    let Some(state) = state::state() else { return -1 };
    let tx = rt().block_on(async move { state.pending.lock().await.remove(&id) });
    match tx {
        Some(tx) => {
            let _ = tx.send(accept != 0);
            0
        }
        None => -1,
    }
}

/// Trigger an immediate discovery scan and reopen the aggressive scan window.
/// Returns 0 on success, -1 if the core is not running.
#[no_mangle]
pub extern "C" fn shuttle_scan_now() -> i32 {
    let Some(state) = state::state() else { return -1 };
    state.scan_notify.notify_one();
    0
}

#[no_mangle]
pub extern "C" fn shuttle_set_device_name(name: *const c_char) -> i32 {
    let name = unsafe { cstr_to_string(name) };
    let name = protocol::clean_text(&name, protocol::MAX_DEVICE_NAME_LEN);
    let Some(state) = state::state() else { return -1 };
    if name.is_empty() {
        return -1;
    }
    rt().block_on(async {
        state.config.write().await.device_name = name;
        state::emit_peers(&state).await;
    });
    0
}

/// Replace runtime-tunable settings (name, accept policy, connections, dir).
/// Listening ports are fixed for the lifetime of the core.
#[no_mangle]
pub extern "C" fn shuttle_set_config(config_json: *const c_char) -> i32 {
    let json = unsafe { cstr_to_string(config_json) };
    let Ok(new_cfg) = serde_json::from_str::<Config>(&json) else {
        return -1;
    };
    let Some(state) = state::state() else { return -1 };
    let name = protocol::clean_text(&new_cfg.device_name, protocol::MAX_DEVICE_NAME_LEN);
    let dir = new_cfg.download_dir.trim().to_string();
    let room = protocol::clean_text(&new_cfg.room, protocol::MAX_ROOM_LEN);
    if name.is_empty() || dir.is_empty() || room.is_empty() {
        return -1;
    }
    let platform = if new_cfg.platform.trim().is_empty() {
        std::env::consts::OS.to_string()
    } else {
        new_cfg.platform.clone()
    };
    let scan_mode = state::normalize_scan_mode_for_platform(&new_cfg.scan_mode, &platform);
    let trusted_devices = state::normalize_trusted_devices(&new_cfg.trusted_devices);
    let mut scan_mode_changed = false;
    rt().block_on(async {
        {
            let mut cfg = state.config.write().await;
            scan_mode_changed = cfg.scan_mode != scan_mode;
            cfg.device_name = name;
            cfg.download_dir = dir;
            cfg.auto_accept = new_cfg.auto_accept;
            cfg.max_connections = new_cfg.max_connections.clamp(1, 64);
            cfg.room = room;
            cfg.scan_mode = scan_mode;
            cfg.trusted_devices = trusted_devices;
            cfg.organize_by_sender = new_cfg.organize_by_sender;
            cfg.max_receive_bytes = new_cfg.max_receive_bytes;
            // tcp_port / discovery_port stay bound to the sockets opened at
            // startup, so changing them here would desynchronize listeners.
        }
        if scan_mode_changed {
            state.scan_notify.notify_one();
        }
        state::emit_peers(&state).await;
    });
    0
}

#[no_mangle]
pub extern "C" fn shuttle_string_free(p: *mut c_char) {
    if p.is_null() {
        return;
    }
    unsafe {
        let _ = CString::from_raw(p);
    }
}

#[no_mangle]
pub extern "C" fn shuttle_version() -> *mut c_char {
    to_c_string(
        serde_json::json!({
            "name": "Shuttle",
            "version": env!("CARGO_PKG_VERSION"),
            "protocol": protocol::VERSION,
            "min_protocol": protocol::MIN_SUPPORTED_VERSION,
            "capabilities": protocol::our_capabilities(),
        })
        .to_string(),
    )
}
