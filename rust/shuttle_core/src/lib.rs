mod discovery;
mod hash;
mod net;
mod protocol;
mod sender;
mod server;
mod state;
mod wire;

use std::ffi::{c_char, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;

use tokio::runtime::Runtime;

use crate::state::{init_state, Config};

static RT: OnceLock<Runtime> = OnceLock::new();
static RUNNING: AtomicBool = AtomicBool::new(false);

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

async fn start_all(state: std::sync::Arc<state::AppState>) {
    RUNNING.store(true, Ordering::Relaxed);
    state::log(&state, "info", "Shuttle core starting");
    {
        let st = state.clone();
        tokio::spawn(async move { state::progress_pump(st).await });
    }
    {
        let st = state.clone();
        tokio::spawn(async move {
            if let Err(e) = discovery::start(st.clone()).await {
                state::log(&st, "error", format!("discovery failed: {}", e));
            }
        });
    }
    if let Err(e) = server::run_server(state.clone()).await {
        state::log(&state, "error", format!("transfer server failed: {}", e));
    }
}

/// Register the Dart event callback. `cb` is the native function pointer
/// obtained from `NativeCallable.listener(...).nativeFunction`.
#[no_mangle]
pub extern "C" fn shuttle_init(cb: usize) -> i32 {
    state::set_event_cb(cb);
    0
}

/// Start the core. `config_json` is a serialized `Config`. Returns a JSON
/// object `{"ok":true,"deviceId":"..."}` or `{"ok":false,"error":"..."}`.
#[no_mangle]
pub extern "C" fn shuttle_start(config_json: *const c_char) -> *mut c_char {
    let json = unsafe { cstr_to_string(config_json) };
    let cfg: Config = match serde_json::from_str(&json) {
        Ok(c) => c,
        Err(e) => {
            return to_c_string(
                serde_json::json!({ "ok": false, "error": format!("bad config: {}", e) }).to_string(),
            )
        }
    };
    let device_id;
    {
        let _guard = rt().enter();
        let state = init_state(cfg);
        device_id = state.device_id.clone();
        rt().spawn(async move { start_all(state).await });
    }
    to_c_string(serde_json::json!({ "ok": true, "deviceId": device_id }).to_string())
}

#[no_mangle]
pub extern "C" fn shuttle_stop() {
    RUNNING.store(false, Ordering::Relaxed);
    if let Some(state) = state::state() {
        let st = state.clone();
        let _ = rt().block_on(async move {
            st.peers.write().await.clear();
            state::emit_peers(&st).await;
        });
    }
}

#[no_mangle]
pub extern "C" fn shuttle_running() -> i32 {
    if RUNNING.load(Ordering::Relaxed) {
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
    rt().spawn(async move {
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
    rt().spawn(async move {
        if let Err(e) = sender::send_text(state, id_clone, req.target_id, req.text).await {
            eprintln!("[shuttle] send text error: {e}");
        }
    });
    to_c_string(serde_json::json!({ "ok": true, "id": id }).to_string())
}

#[no_mangle]
pub extern "C" fn shuttle_cancel(transfer_id: *const c_char) -> i32 {
    let id = unsafe { cstr_to_string(transfer_id) };
    let Some(state) = state::state() else { return -1 };
    let flag = rt().block_on(async move { state.cancel.read().await.get(&id).cloned() });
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

#[no_mangle]
pub extern "C" fn shuttle_set_device_name(name: *const c_char) -> i32 {
    let name = unsafe { cstr_to_string(name) };
    let Some(state) = state::state() else { return -1 };
    if name.trim().is_empty() {
        return -1;
    }
    rt().block_on(async {
        state.config.write().await.device_name = name;
        state::emit_peers(&state).await;
    });
    0
}

/// Replace runtime-tunable settings (name, accept policy, connections, dir).
#[no_mangle]
pub extern "C" fn shuttle_set_config(config_json: *const c_char) -> i32 {
    let json = unsafe { cstr_to_string(config_json) };
    let Ok(new_cfg) = serde_json::from_str::<Config>(&json) else {
        return -1;
    };
    let Some(state) = state::state() else { return -1 };
    rt().block_on(async {
        {
            let mut cfg = state.config.write().await;
            cfg.device_name = new_cfg.device_name;
            cfg.download_dir = new_cfg.download_dir;
            cfg.auto_accept = new_cfg.auto_accept;
            cfg.max_connections = new_cfg.max_connections.clamp(1, 64);
            cfg.tcp_port = new_cfg.tcp_port;
            cfg.discovery_port = new_cfg.discovery_port;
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
        })
        .to_string(),
    )
}
