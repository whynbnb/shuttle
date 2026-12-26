use std::convert::Infallible;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::body::Incoming;
use hyper::service::service_fn;
use hyper::{Request, Response};
use hyper_util::rt::TokioIo;
use tokio::io::AsyncWriteExt;
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;

use super::proto::{
    parse_query, unique_path, DeviceInfo, PrepareUploadRequest, PrepareUploadResponse,
    PublicDeviceInfo,
};
use super::{
    add_transfer_entry, cancel_session_internal, current_info, lock_state, make_transfer, new_id,
    now_ms, prepare_request_parts, update_transfer_progress, upsert_peer, LsState, PendingIncoming,
    PrepareDecision,
};

fn empty_response(status: u16) -> Response<Full<Bytes>> {
    Response::builder()
        .status(status)
        .header("Content-Length", "0")
        .header("Connection", "close")
        .body(Full::new(Bytes::new()))
        .unwrap()
}

fn json_response<T: serde::Serialize>(status: u16, value: &T) -> Response<Full<Bytes>> {
    let bytes = serde_json::to_vec(value).unwrap_or_else(|_| b"{}".to_vec());
    Response::builder()
        .status(status)
        .header("Content-Type", "application/json")
        .header("Content-Length", bytes.len())
        .header("Connection", "close")
        .body(Full::new(Bytes::from(bytes)))
        .unwrap()
}

fn message_response(status: u16, message: impl Into<String>) -> Response<Full<Bytes>> {
    json_response(status, &serde_json::json!({ "message": message.into() }))
}

async fn collect_body(body: Incoming, limit: usize) -> Result<Bytes, String> {
    let mut body = body;
    let mut out: Vec<u8> = Vec::new();
    while let Some(frame) = body.frame().await {
        let frame = frame.map_err(|e| format!("body error: {}", e))?;
        if let Some(data) = frame.data_ref() {
            if out.len() + data.len() > limit {
                return Err("body too large".to_string());
            }
            out.extend_from_slice(data);
        }
    }
    Ok(Bytes::from(out))
}

const MAX_CONNECTIONS: usize = 128;

struct ConnectionGuard(Arc<AtomicUsize>);

impl Drop for ConnectionGuard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

pub async fn run_server(
    listener: TcpListener,
    acceptor: TlsAcceptor,
    state: Arc<Mutex<LsState>>,
    mut cancel: tokio::sync::watch::Receiver<bool>,
) {
    let active = Arc::new(AtomicUsize::new(0));
    loop {
        let accepted = tokio::select! {
            _ = cancel.changed() => break,
            res = listener.accept() => res,
        };
        let (tcp, peer) = match accepted {
            Ok(v) => v,
            Err(_) => {
                tokio::time::sleep(Duration::from_millis(50)).await;
                continue;
            }
        };
        let _ = tcp.set_nodelay(true);
        if active.fetch_add(1, Ordering::AcqRel) >= MAX_CONNECTIONS {
            active.fetch_sub(1, Ordering::AcqRel);
            drop(tcp);
            continue;
        }
        let guard = ConnectionGuard(active.clone());
        let acceptor = acceptor.clone();
        let state = state.clone();
        tokio::spawn(async move {
            let _guard = guard;
            let tls =
                match tokio::time::timeout(Duration::from_secs(10), acceptor.accept(tcp)).await {
                    Ok(Ok(stream)) => stream,
                    _ => return,
                };
            let io = TokioIo::new(tls);
            let service = service_fn(move |req| handle(req, peer, state.clone()));
            let _ = tokio::time::timeout(
                Duration::from_secs(900),
                hyper::server::conn::http1::Builder::new().serve_connection(io, service),
            )
            .await;
        });
    }
}

async fn handle(
    req: Request<Incoming>,
    peer: SocketAddr,
    state: Arc<Mutex<LsState>>,
) -> Result<Response<Full<Bytes>>, Infallible> {
    let method = req.method().as_str().to_string();
    let path = req.uri().path().to_string();
    let query = parse_query(req.uri().query());
    let response = match (method.as_str(), path.as_str()) {
        ("GET", "/api/localsend/v2/info") => {
            let info = current_info(&state, Some(false));
            json_response(200, &PublicDeviceInfo::from_info(&info))
        }
        ("POST", "/api/localsend/v2/register") => handle_register(req, peer, state).await,
        ("POST", "/api/localsend/v2/prepare-upload") => handle_prepare(req, peer, state).await,
        ("POST", "/api/localsend/v2/upload") => handle_upload(req, query, peer, state).await,
        ("POST", "/api/localsend/v2/cancel") => handle_cancel(query, peer, state),
        _ => message_response(404, "not found"),
    };
    Ok(response)
}

async fn handle_register(
    req: Request<Incoming>,
    peer: SocketAddr,
    state: Arc<Mutex<LsState>>,
) -> Response<Full<Bytes>> {
    let body = match collect_body(req.into_body(), 64 * 1024).await {
        Ok(b) => b,
        Err(e) => return message_response(400, e),
    };
    let info: DeviceInfo = match serde_json::from_slice(&body) {
        Ok(i) => i,
        Err(e) => return message_response(400, format!("invalid device info: {}", e)),
    };
    upsert_peer(&state, &info, &peer.ip().to_string(), 53317, true);
    let ours = current_info(&state, Some(false));
    json_response(200, &PublicDeviceInfo::from_info(&ours))
}

async fn handle_prepare(
    req: Request<Incoming>,
    peer: SocketAddr,
    state: Arc<Mutex<LsState>>,
) -> Response<Full<Bytes>> {
    let body = match collect_body(req.into_body(), 8 * 1024 * 1024).await {
        Ok(b) => b,
        Err(e) => return message_response(400, e),
    };
    let parsed: PrepareUploadRequest = match serde_json::from_slice(&body) {
        Ok(p) => p,
        Err(e) => return message_response(400, format!("invalid request: {}", e)),
    };
    let (mut info, files) = prepare_request_parts(&parsed);
    if files.is_empty() {
        return message_response(400, "no files");
    }
    if files.len() > 2000 {
        return message_response(400, "too many files");
    }
    if files
        .iter()
        .any(|f| f.id.is_empty() || f.id.len() > 256 || f.file_name.len() > 4096)
    {
        return message_response(400, "invalid file metadata");
    }
    if info.fingerprint.starts_with("unknown:") || info.fingerprint.trim().is_empty() {
        info.fingerprint = format!("{}:{}", peer.ip(), info.port);
    }
    upsert_peer(&state, &info, &peer.ip().to_string(), 53317, false);

    let request_id = new_id();
    let (tx, rx) = tokio::sync::oneshot::channel::<PrepareDecision>();
    {
        let mut st = lock_state(&state);
        if st.pending.is_some() || st.sessions.len() >= 8 {
            return message_response(409, "Blocked by another session");
        }
        st.pending = Some(PendingIncoming {
            request_id: request_id.clone(),
            peer_ip: peer.ip().to_string(),
            info,
            files,
            created_ms: now_ms(),
            responder: Some(tx),
        });
    }
    // Clean up the pending prompt after 90 s even if the HTTP handler future
    // was dropped because the sender disconnected.
    {
        let cleanup_state = state.clone();
        let cleanup_id = request_id.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs(90)).await;
            let mut st = lock_state(&cleanup_state);
            if st
                .pending
                .as_ref()
                .map(|p| p.request_id == cleanup_id)
                .unwrap_or(false)
            {
                if let Some(pending) = st.pending.take() {
                    if let Some(tx) = pending.responder {
                        let _ = tx.send(PrepareDecision {
                            accepted: false,
                            session_id: String::new(),
                            tokens: std::collections::HashMap::new(),
                        });
                    }
                }
            }
        });
    }
    let decision = match tokio::time::timeout(Duration::from_secs(90), rx).await {
        Ok(Ok(d)) => d,
        Ok(Err(_)) => return message_response(403, "declined"),
        Err(_) => {
            let mut st = lock_state(&state);
            if st
                .pending
                .as_ref()
                .map(|p| p.request_id == request_id)
                .unwrap_or(false)
            {
                st.pending = None;
            }
            return message_response(403, "timeout");
        }
    };
    if !decision.accepted {
        return message_response(403, "declined");
    }
    let response = PrepareUploadResponse {
        session_id: decision.session_id,
        files: decision.tokens,
    };
    json_response(200, &response)
}

fn handle_cancel(
    query: std::collections::HashMap<String, String>,
    peer: SocketAddr,
    state: Arc<Mutex<LsState>>,
) -> Response<Full<Bytes>> {
    let session_id = query.get("sessionId").cloned().unwrap_or_default();
    let mut st = lock_state(&state);
    if let Some(pending) = st.pending.as_ref() {
        if pending.peer_ip == peer.ip().to_string()
            && (session_id.is_empty() || session_id == pending.request_id)
        {
            let pending = st.pending.take().unwrap();
            if let Some(tx) = pending.responder {
                let _ = tx.send(PrepareDecision {
                    accepted: false,
                    session_id: String::new(),
                    tokens: std::collections::HashMap::new(),
                });
            }
            return empty_response(200);
        }
    }
    if session_id.is_empty() {
        return message_response(400, "missing sessionId");
    }
    let allowed = st
        .sessions
        .get(&session_id)
        .map(|s| s.sender_ip == peer.ip().to_string())
        .unwrap_or(false);
    if allowed {
        cancel_session_internal(&mut st, &session_id);
    }
    empty_response(200)
}

async fn handle_upload(
    req: Request<Incoming>,
    query: std::collections::HashMap<String, String>,
    peer: SocketAddr,
    state: Arc<Mutex<LsState>>,
) -> Response<Full<Bytes>> {
    let session_id = query.get("sessionId").cloned().unwrap_or_default();
    let file_id = query.get("fileId").cloned().unwrap_or_default();
    let token = query.get("token").cloned().unwrap_or_default();
    if session_id.is_empty() || file_id.is_empty() || token.is_empty() {
        return message_response(400, "missing parameters");
    }

    struct UploadPlan {
        final_path: PathBuf,
        temp_path: PathBuf,
        expected_size: u64,
        expected_sha256: Option<String>,
        transfer_id: String,
        cancel: Arc<std::sync::atomic::AtomicBool>,
    }

    let plan = {
        let mut st = lock_state(&state);
        let dir = PathBuf::from(st.cfg.download_dir.clone());
        let _ = std::fs::create_dir_all(&dir);
        let (file_name, expected_size, expected_sha256, existing_tid) = {
            let Some(session) = st.sessions.get(&session_id) else {
                return message_response(403, "Invalid token or IP address");
            };
            if session.sender_ip != peer.ip().to_string() {
                return message_response(403, "invalid token");
            }
            let Some(sf) = session.files.get(&file_id) else {
                return message_response(403, "Invalid token or IP address");
            };
            if sf.token != token {
                return message_response(403, "invalid token");
            }
            match sf.status.as_str() {
                "done" => return empty_response(200),
                "active" => return message_response(409, "file already uploading"),
                _ => {}
            }
            (
                sf.file.file_name.clone(),
                sf.file.size,
                sf.file
                    .sha256
                    .clone()
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty()),
                sf.transfer_id.clone(),
            )
        };
        let filename = super::proto::sanitize_file_name(&file_name);
        let final_path = unique_path(&dir, &filename, &st.reserved_paths);
        st.reserved_paths.insert(final_path.clone());
        let temp_path = dir.join(format!(".shuttle-localsend-{}.part", new_id()));
        st.temp_files.insert(temp_path.clone());

        let transfer_id = match existing_tid {
            Some(tid) if st.transfers.iter().any(|t| t.id == tid) => tid,
            _ => {
                let entry = make_transfer(
                    "receive",
                    &st.sessions
                        .get(&session_id)
                        .map(|s| s.sender_alias.clone())
                        .unwrap_or_else(|| "LocalSend".to_string()),
                    &st.sessions
                        .get(&session_id)
                        .map(|s| s.sender_fingerprint.clone())
                        .unwrap_or_default(),
                    &filename,
                    expected_size,
                    "active",
                    None,
                    Some(session_id.clone()),
                    Some(file_id.clone()),
                );
                let tid = entry.id.clone();
                add_transfer_entry(&mut st, entry);
                if let Some(session) = st.sessions.get_mut(&session_id) {
                    if let Some(sf) = session.files.get_mut(&file_id) {
                        sf.transfer_id = Some(tid.clone());
                    }
                }
                tid
            }
        };
        let cancel = st
            .transfers
            .iter()
            .find(|t| t.id == transfer_id)
            .map(|t| t.cancel.clone())
            .unwrap_or_else(|| Arc::new(std::sync::atomic::AtomicBool::new(false)));
        if let Some(t) = st.transfers.iter_mut().find(|t| t.id == transfer_id) {
            t.status = "active".to_string();
            t.done = 0;
            t.error = None;
            t.updated_ms = now_ms();
        }
        if let Some(session) = st.sessions.get_mut(&session_id) {
            session.created_ms = now_ms();
            if let Some(sf) = session.files.get_mut(&file_id) {
                sf.status = "active".to_string();
                sf.temp_path = Some(temp_path.clone());
                sf.final_path = Some(final_path.clone());
            }
        }
        UploadPlan {
            final_path,
            temp_path,
            expected_size,
            expected_sha256,
            transfer_id,
            cancel,
        }
    };

    let file = match tokio::fs::File::create(&plan.temp_path).await {
        Ok(f) => f,
        Err(e) => {
            return finish_failed(
                &state,
                &session_id,
                &file_id,
                &plan.transfer_id,
                &plan.temp_path,
                &plan.final_path,
                false,
                &format!("cannot create file: {}", e),
                400,
            )
            .await;
        }
    };
    let mut writer = tokio::io::BufWriter::with_capacity(1024 * 1024, file);
    let mut hasher = plan
        .expected_sha256
        .as_ref()
        .map(|_| ring::digest::Context::new(&ring::digest::SHA256));
    let mut body = req.into_body();
    let mut received: u64 = 0;
    let mut last_update = 0u64;
    let mut failure: Option<String> = None;
    let mut cancelled = false;
    while let Some(frame) = body.frame().await {
        if plan.cancel.load(Ordering::Acquire) {
            cancelled = true;
            failure = Some("cancelled".to_string());
            break;
        }
        match frame {
            Ok(frame) => {
                if let Ok(data) = frame.into_data() {
                    if data.is_empty() {
                        continue;
                    }
                    if data.len() as u64 > plan.expected_size.saturating_sub(received) {
                        failure = Some("size mismatch".to_string());
                        break;
                    }
                    if let Err(e) = writer.write_all(&data).await {
                        failure = Some(format!("write failed: {}", e));
                        break;
                    }
                    if let Some(h) = hasher.as_mut() {
                        h.update(&data);
                    }
                    received += data.len() as u64;
                    update_transfer_progress(
                        &state,
                        &plan.transfer_id,
                        received,
                        &mut last_update,
                        false,
                    );
                }
            }
            Err(e) => {
                failure = Some(format!("upload interrupted: {}", e));
                break;
            }
        }
    }
    if failure.is_none() {
        if let Err(e) = writer.flush().await {
            failure = Some(format!("flush failed: {}", e));
        }
    }
    drop(writer);
    if failure.is_none() && received != plan.expected_size {
        failure = Some("size mismatch".to_string());
    }
    if failure.is_none() && plan.cancel.load(Ordering::Acquire) {
        cancelled = true;
        failure = Some("cancelled".to_string());
    }
    if failure.is_none() {
        if let (Some(hasher), Some(expected)) = (hasher.take(), plan.expected_sha256.as_deref()) {
            let digest = hasher.finish();
            let mut actual = String::with_capacity(64);
            for b in digest.as_ref() {
                actual.push_str(&format!("{:02X}", b));
            }
            if !actual.eq_ignore_ascii_case(expected) {
                failure = Some("checksum mismatch".to_string());
            }
        }
    }
    if let Some(error) = failure {
        let status = if cancelled {
            403
        } else if error == "checksum mismatch" {
            422
        } else {
            400
        };
        return finish_failed(
            &state,
            &session_id,
            &file_id,
            &plan.transfer_id,
            &plan.temp_path,
            &plan.final_path,
            cancelled,
            &error,
            status,
        )
        .await;
    }
    if let Err(e) = tokio::fs::rename(&plan.temp_path, &plan.final_path).await {
        return finish_failed(
            &state,
            &session_id,
            &file_id,
            &plan.transfer_id,
            &plan.temp_path,
            &plan.final_path,
            false,
            &format!("cannot finalize file: {}", e),
            400,
        )
        .await;
    }
    let cancelled_now = {
        let mut st = lock_state(&state);
        let cancelled_now = st
            .transfers
            .iter()
            .find(|t| t.id == plan.transfer_id)
            .map(|t| t.cancel.load(Ordering::Acquire))
            .unwrap_or(false)
            || !st.sessions.contains_key(&session_id);
        st.temp_files.remove(&plan.temp_path);
        st.reserved_paths.remove(&plan.final_path);
        if cancelled_now {
            if let Some(t) = st.transfers.iter_mut().find(|t| t.id == plan.transfer_id) {
                if t.status == "active" || t.status == "waiting" {
                    t.status = "cancelled".to_string();
                    t.error = None;
                    t.updated_ms = now_ms();
                }
            }
        } else {
            if let Some(t) = st.transfers.iter_mut().find(|t| t.id == plan.transfer_id) {
                t.status = "completed".to_string();
                t.done = t.size;
                t.path = plan.final_path.to_string_lossy().into_owned();
                t.updated_ms = now_ms();
            }
            let mut remove_session = false;
            if let Some(session) = st.sessions.get_mut(&session_id) {
                session.created_ms = now_ms();
                if let Some(sf) = session.files.get_mut(&file_id) {
                    sf.status = "done".to_string();
                    sf.temp_path = None;
                    sf.final_path = Some(plan.final_path.clone());
                }
                session.remaining = session.remaining.saturating_sub(1);
                if session.remaining == 0 {
                    remove_session = true;
                }
            }
            if remove_session {
                st.sessions.remove(&session_id);
            }
        }
        cancelled_now
    };
    if cancelled_now {
        let _ = tokio::fs::remove_file(&plan.final_path).await;
        return message_response(403, "cancelled");
    }
    empty_response(200)
}

async fn finish_failed(
    state: &Arc<Mutex<LsState>>,
    session_id: &str,
    file_id: &str,
    transfer_id: &str,
    temp_path: &PathBuf,
    final_path: &PathBuf,
    cancelled: bool,
    error: &str,
    status: u16,
) -> Response<Full<Bytes>> {
    let _ = tokio::fs::remove_file(temp_path).await;
    let mut st = lock_state(state);
    st.temp_files.remove(temp_path);
    st.reserved_paths.remove(final_path);
    if let Some(session) = st.sessions.get_mut(session_id) {
        session.created_ms = now_ms();
        if let Some(sf) = session.files.get_mut(file_id) {
            if sf.status == "active" {
                sf.status = "pending".to_string();
                sf.temp_path = None;
                sf.final_path = None;
            }
        }
    }
    if let Some(t) = st.transfers.iter_mut().find(|t| t.id == transfer_id) {
        if t.status == "active" || t.status == "waiting" {
            t.status = if cancelled { "cancelled" } else { "failed" }.to_string();
            t.error = if cancelled {
                None
            } else {
                Some(error.to_string())
            };
            t.updated_ms = now_ms();
        }
    }
    if cancelled {
        message_response(403, "cancelled")
    } else {
        message_response(status, error)
    }
}
