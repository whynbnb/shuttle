use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use socket2::{Domain, Protocol, Socket, Type};

use crate::net;
use crate::protocol::*;
use crate::state::{
    self, emit_peers, emit_transfer, now_ms, AppState, Event, PeerInfo, RecvFile, RecvSession,
    TextInfo, TransferFile, TransferInfo, TransferProgress, CHUNK_SIZE,
};
use crate::wire::{
    read_frame_header, read_frame_limited, read_frame_payload, write_json,
};
#[cfg(test)]
use crate::wire::read_frame;

type BufReadHalf = tokio::io::BufReader<crate::crypto::BoxRead>;
type BufWriteHalf = tokio::io::BufWriter<crate::crypto::BoxWrite>;

const MAX_SERVER_CONNECTIONS: usize = 128;
const MAX_ACTIVE_TRANSFERS: usize = 64;
const MAX_PENDING_PROMPTS: usize = 32;
const MAX_INCOMING_RESERVATIONS: usize = 96;
const MAX_DATA_CONNECTIONS_PER_TRANSFER: usize = 64;
const MAX_DATA_CHANNEL_INDEX: u32 = 63;
const TRANSFER_IDLE_TIMEOUT: Duration = Duration::from_secs(120);

pub fn bind_tcp(port: u16) -> std::io::Result<TcpListener> {
    // Dual-stack listener where possible, IPv4 fallback.
    let v6 = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP)).and_then(|s| {
        s.set_reuse_address(true)?;
        // If dual-stack cannot be enabled, an IPv6-only listener would silently
        // reject IPv4 peers, so fail this attempt and fall back to IPv4.
        s.set_only_v6(false)?;
        s.bind(&SocketAddr::from((std::net::Ipv6Addr::UNSPECIFIED, port)).into())?;
        s.listen(1024)?;
        s.set_nonblocking(true)?;
        Ok(s)
    });
    if let Ok(sock) = v6 {
        return TcpListener::from_std(sock.into());
    }
    let sock = Socket::new(Domain::IPV4, Type::STREAM, Some(Protocol::TCP))?;
    sock.set_reuse_address(true)?;
    sock.bind(&SocketAddr::from((std::net::Ipv4Addr::UNSPECIFIED, port)).into())?;
    sock.listen(1024)?;
    sock.set_nonblocking(true)?;
    TcpListener::from_std(sock.into())
}

pub async fn run_server(state: Arc<AppState>) -> anyhow::Result<()> {
    let port = state.config.read().await.tcp_port;
    let listener = bind_tcp(port)?;
    state::log(&state, "info", format!("transfer server listening on :{}", port));
    // Connections live in a JoinSet so shutting down the server task also
    // aborts every in-flight connection handler. A semaphore bounds slowloris
    // style connection floods without affecting normal transfers.
    let mut conns: tokio::task::JoinSet<()> = tokio::task::JoinSet::new();
    let permits = Arc::new(tokio::sync::Semaphore::new(MAX_SERVER_CONNECTIONS));
    loop {
        while conns.try_join_next().is_some() {}
        tokio::select! {
            accepted = listener.accept() => {
                match accepted {
                    Ok((stream, addr)) => {
                        let Ok(permit) = permits.clone().try_acquire_owned() else {
                            drop(stream);
                            continue;
                        };
                        let state = state.clone();
                        conns.spawn(async move {
                            let _permit = permit;
                            net::configure_tcp(&stream);
                            if let Err(e) = handle_conn(state.clone(), stream, addr).await {
                                state::log(&state, "error", format!("connection {addr} failed: {e:#}"));
                            }
                        });
                    }
                    Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
                }
            }
            _ = conns.join_next(), if !conns.is_empty() => {}
        }
    }
}

async fn handle_conn(state: Arc<AppState>, mut stream: TcpStream, addr: SocketAddr) -> anyhow::Result<()> {
    let (kind, payload) = tokio::time::timeout(
        Duration::from_secs(15),
        read_frame_limited(&mut stream, MAX_HANDSHAKE_FRAME),
    )
    .await
    .map_err(|_| anyhow::anyhow!("handshake timeout"))??;
    match kind {
        K_HELLO => handle_control(state, stream, payload, addr).await,
        K_DATA_HELLO => handle_data(state, stream, payload, addr).await,
        _ => Ok(()),
    }
}

async fn our_endpoint(state: &Arc<AppState>, pub_key: &str) -> Endpoint {
    let cfg = state.config.read().await;
    Endpoint {
        device_id: state.device_id.clone(),
        device_name: cfg.device_name.clone(),
        platform: cfg.platform.clone(),
        version: VERSION,
        tcp_port: cfg.tcp_port,
        discovery_port: cfg.discovery_port,
        room: cfg.room.clone(),
        capabilities: our_capabilities(),
        addresses: net::local_addresses(),
        pub_key: pub_key.to_string(),
    }
}

// ---------------------------------------------------------------------------
// Control channel (one per transfer)
// ---------------------------------------------------------------------------

async fn read_request_frame(r: &mut BufReadHalf) -> std::io::Result<(u8, Vec<u8>)> {
    let (kind, len) = read_frame_header(r).await?;
    let max = match kind {
        K_MANIFEST => MAX_MANIFEST_FRAME,
        K_TEXT => MAX_TEXT_FRAME,
        K_ROOM_DELETE => MAX_DELETE_FRAME,
        _ => MAX_HANDSHAKE_FRAME,
    };
    if len as usize > max {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "frame too large",
        ));
    }
    let payload = read_frame_payload(r, len).await?;
    Ok((kind, payload))
}

struct IncomingReservation {
    state: Arc<AppState>,
    id: String,
}

impl Drop for IncomingReservation {
    fn drop(&mut self) {
        if let Ok(mut set) = self.state.incoming_ids.lock() {
            set.remove(&self.id);
        }
    }
}

fn reserve_incoming(state: &Arc<AppState>, transfer_id: &str) -> Option<IncomingReservation> {
    let mut set = state.incoming_ids.lock().ok()?;
    if set.len() >= MAX_INCOMING_RESERVATIONS || !set.insert(transfer_id.to_string()) {
        return None;
    }
    Some(IncomingReservation {
        state: state.clone(),
        id: transfer_id.to_string(),
    })
}

async fn handle_control(
    state: Arc<AppState>,
    mut stream: TcpStream,
    payload: Vec<u8>,
    addr: SocketAddr,
) -> anyhow::Result<()> {
    let mut hello: Endpoint = match serde_json::from_slice(&payload) {
        Ok(h) => h,
        Err(_) => {
            let _ = write_json(
                &mut stream,
                K_ERROR,
                &ErrorMsg {
                    code: "bad_hello".into(),
                    message: "invalid hello".into(),
                },
            )
            .await;
            return Ok(());
        }
    };
    if !valid_device_id(&hello.device_id) {
        let _ = write_json(
            &mut stream,
            K_ERROR,
            &ErrorMsg {
                code: "bad_hello".into(),
                message: "invalid device id".into(),
            },
        )
        .await;
        return Ok(());
    }
    // Tolerate legacy/future peers: normalize optional fields instead of
    // rejecting, and ignore unknown capabilities.
    hello.addresses = net::sanitize_advertised_addresses(&hello.addresses);
    sanitize_endpoint(&mut hello);
    if hello.device_id == state.device_id {
        let _ = write_json(
            &mut stream,
            K_ERROR,
            &ErrorMsg {
                code: "bad_hello".into(),
                message: "invalid device id".into(),
            },
        )
        .await;
        return Ok(());
    }
    if hello.version == 0 {
        hello.version = VERSION;
    }
    // v1 remains the session baseline even if a peer advertises a newer
    // protocol; optional features are negotiated via capabilities instead.
    let _session_protocol = negotiated_version(VERSION, hello.version);
    let peer_ip = net::socket_ip_string(addr);

    // Incoming TCP proves the sender is reachable -> register/liveness it.
    if state::upsert_peer(&state, hello.clone(), peer_ip.clone()).await {
        emit_peers(&state).await;
    }

    // Negotiate optional E2EE after the plaintext HELLO/HELLO_ACK exchange.
    let wants_e2ee = supports_capability(&hello.capabilities, CAP_E2EE);
    let client_pub = if wants_e2ee {
        match crate::crypto::parse_pub_key_hex(&hello.pub_key) {
            Some(k) => Some(k),
            None => {
                let _ = write_json(
                    &mut stream,
                    K_ERROR,
                    &ErrorMsg {
                        code: "bad_e2ee_key".into(),
                        message: "invalid e2ee public key".into(),
                    },
                )
                .await;
                return Ok(());
            }
        }
    } else {
        None
    };
    let server_key = if client_pub.is_some() {
        Some(crate::crypto::HandshakeKey::generate()?)
    } else {
        None
    };
    let mut ack = our_endpoint(&state, "").await;
    let mut master: Option<[u8; 32]> = None;
    if let (Some(client_pub), Some(kp)) = (client_pub, server_key) {
        ack.pub_key = kp.public_hex();
        let server_pub = kp.public;
        master = Some(kp.derive_master(client_pub, client_pub, server_pub)?);
    }
    write_json(&mut stream, K_HELLO_ACK, &ack).await?;
    let (br, bw) = crate::crypto::boxed_halves(stream, master.as_ref(), "control", false);
    let mut r = tokio::io::BufReader::new(br);
    let mut w = tokio::io::BufWriter::new(bw);

    let (kind, payload) = tokio::time::timeout(Duration::from_secs(20), read_request_frame(&mut r))
        .await
        .map_err(|_| anyhow::anyhow!("timed out waiting for request"))??;

    // Text/clipboard messages share the HELLO handshake but skip the file flow.
    if kind == K_TEXT {
        let msg: TextMessage = match serde_json::from_slice(&payload) {
            Ok(m) => m,
            Err(_) => {
                let _ = write_json(
                    &mut w,
                    K_DONE,
                    &Done {
                        ok: false,
                        err: "bad text message".into(),
                    },
                )
                .await;
                return Ok(());
            }
        };
        let text_id = clean_text(&msg.id, MAX_MESSAGE_ID_LEN);
        if msg.id.trim().is_empty() || msg.id.len() > MAX_MESSAGE_ID_LEN || text_id.is_empty() {
            let _ = write_json(
                &mut w,
                K_DONE,
                &Done {
                    ok: false,
                    err: "invalid text id".into(),
                },
            )
            .await;
            return Ok(());
        }
        if msg.text.is_empty() {
            let _ = write_json(
                &mut w,
                K_DONE,
                &Done {
                    ok: false,
                    err: "empty text".into(),
                },
            )
            .await;
            return Ok(());
        }
        if msg.text.len() > MAX_TEXT_BYTES {
            let _ = write_json(
                &mut w,
                K_DONE,
                &Done {
                    ok: false,
                    err: "text too large".into(),
                },
            )
            .await;
            return Ok(());
        }
        if msg.room.len() > 128 {
            let _ = write_json(
                &mut w,
                K_DONE,
                &Done {
                    ok: false,
                    err: "room name too long".into(),
                },
            )
            .await;
            return Ok(());
        }
        state::emit(
            &state,
            Event::Text {
                text: TextInfo {
                    id: text_id,
                    direction: "receive".into(),
                    peer_id: hello.device_id.clone(),
                    peer_name: hello.device_name.clone(),
                    status: "received".into(),
                    text: msg.text,
                    error: None,
                    at: now_ms(),
                    room: msg.room,
                },
            },
        );
        let _ = write_json(
            &mut w,
            K_DONE,
            &Done {
                ok: true,
                err: String::new(),
            },
        )
        .await;
        return Ok(());
    }

    if kind == K_ROOM_DELETE {
        let del: RoomDelete = match serde_json::from_slice(&payload) {
            Ok(d) => d,
            Err(_) => {
                let _ = write_json(
                    &mut w,
                    K_DONE,
                    &Done {
                        ok: false,
                        err: "bad delete request".into(),
                    },
                )
                .await;
                return Ok(());
            }
        };
        let del_room = clean_text(&del.room, MAX_ROOM_LEN);
        let del_id = clean_text(&del.id, MAX_MESSAGE_ID_LEN);
        if del_id.is_empty()
            || del.room.trim().is_empty()
            || del.id.trim().is_empty()
            || del.id.len() > MAX_MESSAGE_ID_LEN
            || del.room.len() > MAX_ROOM_LEN
            || del_room.is_empty()
        {
            let _ = write_json(
                &mut w,
                K_DONE,
                &Done {
                    ok: false,
                    err: "invalid delete request".into(),
                },
            )
            .await;
            return Ok(());
        }
        state::emit(
            &state,
            Event::RoomDelete {
                room: del_room,
                id: del_id,
            },
        );
        let _ = write_json(
            &mut w,
            K_DONE,
            &Done {
                ok: true,
                err: String::new(),
            },
        )
        .await;
        return Ok(());
    }

    if kind != K_MANIFEST {
        let _ = write_json(
            &mut w,
            K_ERROR,
            &ErrorMsg {
                code: "unexpected_frame".into(),
                message: "expected manifest or text".into(),
            },
        )
        .await;
        return Ok(());
    }
    let manifest: Manifest = match serde_json::from_slice(&payload) {
        Ok(m) => m,
        Err(_) => {
            let _ = write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "bad_manifest".into(),
                    message: "invalid manifest".into(),
                },
            )
            .await;
            return Ok(());
        }
    };
    if let Err(msg) = validate_manifest(&manifest) {
        let _ = write_json(
            &mut w,
            K_ERROR,
            &ErrorMsg {
                code: "bad_manifest".into(),
                message: msg,
            },
        )
        .await;
        return Ok(());
    }
    // Reserve the transfer id atomically before touching the filesystem,
    // pending prompts or active transfer maps so two concurrent manifests for
    // the same id cannot race session creation.
    let Some(_reservation) = reserve_incoming(&state, &manifest.transfer_id) else {
        let _ = write_json(
            &mut w,
            K_ERROR,
            &ErrorMsg {
                code: "duplicate_transfer".into(),
                message: "transfer already active".into(),
            },
        )
        .await;
        return Ok(());
    };
    if state.active_recv.read().await.len() >= MAX_ACTIVE_TRANSFERS {
        let _ = write_json(
            &mut w,
            K_ERROR,
            &ErrorMsg {
                code: "busy".into(),
                message: "too many active transfers".into(),
            },
        )
        .await;
        return Ok(());
    }

    let cfg = state.config.read().await.clone();
    if cfg.max_receive_bytes > 0 {
        let total = manifest
            .files
            .iter()
            .try_fold(0u64, |acc, f| acc.checked_add(f.size))
            .unwrap_or(u64::MAX);
        if total > cfg.max_receive_bytes {
            let _ = write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "too_large".into(),
                    message: "transfer exceeds receiver size limit".into(),
                },
            )
            .await;
            return Ok(());
        }
    }
    let dest_root = if cfg.organize_by_sender {
        PathBuf::from(&cfg.download_dir).join(net::sanitize(&hello.device_name))
    } else {
        PathBuf::from(&cfg.download_dir)
    };

    // Approval happens *before* touching the filesystem: declining must not
    // create directories or sparse files on disk.
    let trusted = cfg
        .trusted_devices
        .iter()
        .any(|id| id == &hello.device_id);
    if !cfg.auto_accept && !trusted {
        if state.pending.lock().await.len() >= MAX_PENDING_PROMPTS {
            let _ = write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "busy".into(),
                    message: "too many pending requests".into(),
                },
            )
            .await;
            return Ok(());
        }
        let approved = ask_user(&state, &manifest, &hello, &peer_ip, &dest_root, &mut r).await;
        if !approved {
            let _ = write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "rejected".into(),
                    message: "receiver declined".into(),
                },
            )
            .await;
            return Ok(());
        }
    }

    let session = match build_session(&state, &manifest, &dest_root).await {
        Ok(s) => s,
        Err(e) => {
            let _ = write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "io_error".into(),
                    message: e.to_string(),
                },
            )
            .await;
            return Ok(());
        }
    };

    let need = compute_need(&session);
    let transfer_id = manifest.transfer_id.clone();

    // Register transfer + progress.
    let sizes: Vec<u64> = session.files.iter().map(|f| f.meta.size).collect();
    let initial: Vec<u64> = session.files.iter().map(|f| f.done_bytes).collect();
    let progress = Arc::new(TransferProgress::new(&sizes));
    for (i, v) in initial.iter().enumerate() {
        progress.files[i].store(*v, Ordering::Relaxed);
    }
    let total_initial: u64 = initial.iter().sum();
    progress.done.store(total_initial, Ordering::Relaxed);

    let recv_cancel = Arc::new(AtomicBool::new(false));
    let active = Arc::new(state::ActiveRecv {
        session: tokio::sync::Mutex::new(session),
        conns: AtomicUsize::new(0),
        cancel: recv_cancel.clone(),
        session_key: master,
        peer_ip: net::canonical_socket_addr(addr).ip(),
        data_indices: std::sync::Mutex::new(HashSet::new()),
    });
    {
        if state.active_recv.read().await.contains_key(&transfer_id) {
            let _ = write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "duplicate_transfer".into(),
                    message: "transfer already active".into(),
                },
            )
            .await;
            return Ok(());
        }
        state
            .active_recv
            .write()
            .await
            .insert(transfer_id.clone(), active.clone());
        state
            .progress
            .write()
            .await
            .insert(transfer_id.clone(), progress.clone());
        state
            .recv_cancel
            .write()
            .await
            .insert(transfer_id.clone(), recv_cancel.clone());
    }

    let tfiles: Vec<TransferFile> = {
        let s = active.session.lock().await;
        s.files
            .iter()
            .map(|f| TransferFile {
                id: f.meta.id,
                name: f.meta.name.clone(),
                size: f.meta.size,
                done: f.done_bytes,
                path: f.path.to_string_lossy().to_string(),
                status: if f.meta.size == 0 || f.done_bytes >= f.meta.size {
                    "done".into()
                } else {
                    "pending".into()
                },
            })
            .collect()
    };
    let info = TransferInfo {
        id: transfer_id.clone(),
        direction: "receive".into(),
        peer_id: hello.device_id.clone(),
        peer_name: hello.device_name.clone(),
        status: "pending".into(),
        total_bytes: sizes.iter().sum(),
        done_bytes: total_initial,
        speed: 0,
        files: tfiles,
        error: None,
        started_at: now_ms(),
        finished_at: 0,
        room: manifest.room.clone(),
        room_msg_id: manifest.room_msg_id.clone(),
    };
    {
        state
            .transfers
            .write()
            .await
            .insert(transfer_id.clone(), info.clone());
    }
    emit_transfer(&state, info).await;
    state::log(
        &state,
        "info",
        format!(
            "incoming transfer {} from {} ({} files, {})",
            transfer_id,
            hello.device_name,
            manifest.files.len(),
            need.ranges.len()
        ),
    );

    let need_sent = tokio::time::timeout(Duration::from_secs(15), write_json(&mut w, K_NEED, &need))
        .await;
    if !matches!(need_sent, Ok(Ok(()))) {
        finish(
            &state,
            &transfer_id,
            false,
            Some("failed to send chunk request".into()),
        )
        .await;
        return Ok(());
    }
    state::update_transfer(&state, &transfer_id, |t| t.status = "active".into()).await;

    // Wait for completion / cancellation. Polls the local cancel flag while
    // waiting so cancelling an incoming transfer works promptly.
    let mut ignored_control_frames = 0usize;
    loop {
        match read_control_frame_or_cancel(&mut r, &recv_cancel, &progress).await {
            None => {
                // Tell the sender before we let the data loops tear their
                // connections down, so it sees "cancelled" rather than a
                // generic connection error.
                let _ = tokio::time::timeout(
                    Duration::from_secs(2),
                    write_json(&mut w, K_CANCEL, &serde_json::json!({})),
                )
                .await;
                finish(&state, &transfer_id, false, Some("cancelled".into())).await;
                return Ok(());
            }
            Some(Err(e)) => {
                finish(
                    &state,
                    &transfer_id,
                    false,
                    Some(format!("connection lost: {e}")),
                )
                .await;
                return Ok(());
            }
            Some(Ok((K_COMPLETE, _))) => {
                // Wait for data workers to finish flushing and syncing.
                let drained = wait_for_conns(&active, &recv_cancel).await;
                if recv_cancel.load(Ordering::Relaxed) {
                    let _ = tokio::time::timeout(
                        Duration::from_secs(2),
                        write_json(&mut w, K_CANCEL, &serde_json::json!({})),
                    )
                    .await;
                    finish(&state, &transfer_id, false, Some("cancelled".into())).await;
                    return Ok(());
                }
                if !drained || active.conns.load(Ordering::Relaxed) != 0 {
                    let err = "timed out waiting for data connections".to_string();
                    finish(&state, &transfer_id, false, Some(err.clone())).await;
                    let _ = tokio::time::timeout(
                        Duration::from_secs(5),
                        write_json(
                            &mut w,
                            K_DONE,
                            &Done {
                                ok: false,
                                err,
                            },
                        ),
                    )
                    .await;
                    return Ok(());
                }
                match finalize(&state, &transfer_id).await {
                    Ok(()) => {
                        finish(&state, &transfer_id, true, None).await;
                        let _ = tokio::time::timeout(
                            Duration::from_secs(5),
                            write_json(
                                &mut w,
                                K_DONE,
                                &Done {
                                    ok: true,
                                    err: String::new(),
                                },
                            ),
                        )
                        .await;
                    }
                    Err(e) => {
                        let err = e.to_string();
                        finish(&state, &transfer_id, false, Some(err.clone())).await;
                        let _ = tokio::time::timeout(
                            Duration::from_secs(5),
                            write_json(
                                &mut w,
                                K_DONE,
                                &Done { ok: false, err },
                            ),
                        )
                        .await;
                    }
                }
                return Ok(());
            }
            Some(Ok((K_CANCEL, _))) => {
                finish(&state, &transfer_id, false, Some("cancelled".into())).await;
                return Ok(());
            }
            Some(Ok(_)) => {
                ignored_control_frames += 1;
                if ignored_control_frames > 64 {
                    finish(
                        &state,
                        &transfer_id,
                        false,
                        Some("too many control frames".into()),
                    )
                    .await;
                    return Ok(());
                }
                continue;
            }
        }
    }
}

/// Read one frame while remaining responsive to a cancellation flag. If the
/// flag is raised the partial read future is dropped because the caller is
/// closing the connection anyway.
async fn read_frame_or_cancel(
    r: &mut BufReadHalf,
    cancel: &Arc<AtomicBool>,
    max_len: usize,
) -> Option<std::io::Result<(u8, Vec<u8>)>> {
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    let fut = read_frame_limited(r, max_len);
    tokio::pin!(fut);
    let mut ticker = tokio::time::interval(Duration::from_millis(150));
    ticker.tick().await;
    loop {
        tokio::select! {
            res = &mut fut => return Some(res),
            _ = ticker.tick() => {
                if cancel.load(Ordering::Relaxed) {
                    return None;
                }
            }
        }
    }
}

/// Wait for the next control frame (K_COMPLETE / K_CANCEL) after K_NEED.
/// Progress updates from data connections refresh the idle deadline so long
/// transfers stay alive while a silently stalled sender is timed out.
async fn read_control_frame_or_cancel(
    r: &mut BufReadHalf,
    cancel: &Arc<AtomicBool>,
    progress: &Arc<TransferProgress>,
) -> Option<std::io::Result<(u8, Vec<u8>)>> {
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    let fut = read_frame_limited(r, MAX_CONTROL_REPLY_FRAME);
    tokio::pin!(fut);
    let mut ticker = tokio::time::interval(Duration::from_millis(200));
    ticker.tick().await;
    let mut last_done = progress.done.load(Ordering::Relaxed);
    let mut last_progress = tokio::time::Instant::now();
    loop {
        tokio::select! {
            res = &mut fut => return Some(res),
            _ = ticker.tick() => {
                if cancel.load(Ordering::Relaxed) {
                    return None;
                }
                let done = progress.done.load(Ordering::Relaxed);
                if done != last_done {
                    last_done = done;
                    last_progress = tokio::time::Instant::now();
                } else if last_progress.elapsed() >= TRANSFER_IDLE_TIMEOUT {
                    return Some(Err(std::io::Error::new(
                        std::io::ErrorKind::TimedOut,
                        "transfer idle timeout",
                    )));
                }
            }
        }
    }
}

async fn wait_for_conns(active: &state::ActiveRecv, cancel: &AtomicBool) -> bool {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
    while active.conns.load(Ordering::Relaxed) != 0 {
        if cancel.load(Ordering::Relaxed) {
            return false;
        }
        if tokio::time::Instant::now() >= deadline {
            return false;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    true
}

async fn ask_user(
    state: &Arc<AppState>,
    manifest: &Manifest,
    hello: &Endpoint,
    peer_ip: &str,
    dest_root: &Path,
    r: &mut BufReadHalf,
) -> bool {
    let transfer_id = manifest.transfer_id.clone();
    let (tx, rx) = tokio::sync::oneshot::channel();
    state.pending.lock().await.insert(transfer_id.clone(), tx);

    let files: Vec<TransferFile> = manifest
        .files
        .iter()
        .map(|m| TransferFile {
            id: m.id,
            name: m.name.clone(),
            size: m.size,
            done: 0,
            path: net::safe_join(dest_root, &m.rel).to_string_lossy().to_string(),
            status: "pending".into(),
        })
        .collect();
    let total: u64 = files.iter().map(|f| f.size).sum();
    let mut from_addresses = hello.addresses.clone();
    if !peer_ip.is_empty() && !from_addresses.iter().any(|a| a == peer_ip) {
        from_addresses.insert(0, peer_ip.to_string());
    }
    state::emit(
        state,
        Event::Incoming {
            transfer_id: transfer_id.clone(),
            from: PeerInfo {
                id: hello.device_id.clone(),
                name: hello.device_name.clone(),
                platform: hello.platform.clone(),
                tcp_port: hello.tcp_port,
                addresses: from_addresses,
                last_seen: now_ms(),
                online: true,
                room: hello.room.clone(),
                version: hello.version,
                capabilities: hello.capabilities.clone(),
            },
            files,
            total_bytes: total,
        },
    );

    // Also watch the control socket so a sender that cancels/disconnects while
    // the prompt is open resolves immediately instead of waiting for timeout.
    let rx_pinned = rx;
    tokio::pin!(rx_pinned);
    let approved = tokio::select! {
        res = &mut rx_pinned => matches!(res, Ok(true)),
        _ = read_frame_limited(r, MAX_CONTROL_REPLY_FRAME) => false,
        _ = tokio::time::sleep(Duration::from_secs(120)) => false,
    };
    state.pending.lock().await.remove(&transfer_id);
    state::emit(
        state,
        Event::IncomingClosed {
            transfer_id,
        },
    );
    approved
}

// ---------------------------------------------------------------------------
// Data channel (N per transfer)
// ---------------------------------------------------------------------------

async fn handle_data(
    state: Arc<AppState>,
    stream: TcpStream,
    payload: Vec<u8>,
    addr: SocketAddr,
) -> anyhow::Result<()> {
    let dh: DataHello = serde_json::from_slice(&payload)?;
    let Some(active) = state.active_recv.read().await.get(&dh.transfer_id).cloned() else {
        let mut stream = stream;
        let _ = write_json(
            &mut stream,
            K_CHUNK_ACK,
            &ChunkAck {
                ok: false,
                err: "unknown transfer".into(),
            },
        )
        .await;
        return Ok(());
    };
    // Data connections must come from the same peer IP that opened the control
    // connection, and each index may be used only once per transfer because
    // the index selects the per-connection encryption key/nonce stream.
    let remote_ip: IpAddr = net::canonical_socket_addr(addr).ip();
    if remote_ip != active.peer_ip {
        state::log(
            &state,
            "error",
            format!("rejecting data connection from {remote_ip}: peer mismatch"),
        );
        return Ok(());
    }
    if dh.index > MAX_DATA_CHANNEL_INDEX {
        return Ok(());
    }
    let (br, bw) = crate::crypto::boxed_halves(
        stream,
        active.session_key.as_ref(),
        &format!("data-{}", dh.index),
        false,
    );
    let mut r = tokio::io::BufReader::new(br);
    let mut w = tokio::io::BufWriter::new(bw);
    let index_ok = active
        .data_indices
        .lock()
        .map(|mut used| used.insert(dh.index))
        .unwrap_or(false);
    if !index_ok {
        let _ = write_json(
            &mut w,
            K_CHUNK_ACK,
            &ChunkAck {
                ok: false,
                err: "duplicate data channel".into(),
            },
        )
        .await;
        return Ok(());
    }
    let prev = active.conns.fetch_add(1, Ordering::Relaxed);
    if prev >= MAX_DATA_CONNECTIONS_PER_TRANSFER {
        active.conns.fetch_sub(1, Ordering::Relaxed);
        let _ = write_json(
            &mut w,
            K_CHUNK_ACK,
            &ChunkAck {
                ok: false,
                err: "too many data connections".into(),
            },
        )
        .await;
        return Ok(());
    }
    let result = data_loop(&state, &active, &mut r, &mut w).await;
    active.conns.fetch_sub(1, Ordering::Relaxed);
    result
}

async fn data_loop(
    state: &Arc<AppState>,
    active: &Arc<state::ActiveRecv>,
    r: &mut BufReadHalf,
    w: &mut BufWriteHalf,
) -> anyhow::Result<()> {
    let mut handles: HashMap<u32, tokio::fs::File> = HashMap::new();
    let mut buf: Vec<u8> = Vec::with_capacity(CHUNK_SIZE as usize);
    let (transfer_id, cancel) = {
        let s = active.session.lock().await;
        (s.transfer_id.clone(), active.cancel.clone())
    };
    let progress = state.progress.read().await.get(&transfer_id).cloned();
    let mut dirty = false;
    // Persist the first completed chunk immediately and then checkpoint every
    // ~500 ms so a hard kill (crash / process death) still resumes instead of
    // restarting from zero.
    let mut last_persist: Option<tokio::time::Instant> = None;

    loop {
        let read = tokio::time::timeout(
            Duration::from_secs(120),
            read_frame_or_cancel(r, &cancel, MAX_CHUNK_HEAD_FRAME),
        )
        .await;
        let (kind, payload) = match read {
            Err(_) => {
                state::log(state, "error", "timed out waiting for chunk header");
                break;
            }
            Ok(None) => break,
            Ok(Some(Ok(x))) => x,
            Ok(Some(Err(e))) => {
                // EOF is the normal way a sender closes a finished data stream.
                if e.kind() != std::io::ErrorKind::UnexpectedEof
                    && e.kind() != std::io::ErrorKind::ConnectionReset
                    && !cancel.load(Ordering::Relaxed)
                {
                    state::log(state, "error", format!("chunk read failed: {e}"));
                }
                break;
            }
        };
        if kind == K_CANCEL {
            break;
        }
        if kind != K_CHUNK {
            continue;
        }
        let head: ChunkHead = match serde_json::from_slice(&payload) {
            Ok(h) => h,
            Err(e) => {
                state::log(state, "error", format!("bad chunk header: {e}"));
                break;
            }
        };
        if head.len > CHUNK_SIZE {
            state::log(state, "error", format!("chunk too large: {}", head.len));
            break;
        }
        if head.transfer_id != transfer_id {
            state::log(state, "error", "chunk transfer id mismatch");
            break;
        }
        buf.resize(head.len as usize, 0);
        match tokio::time::timeout(Duration::from_secs(120), r.read_exact(&mut buf)).await {
            Ok(Ok(_)) => {}
            Ok(Err(e)) => {
                state::log(state, "error", format!("chunk body read failed: {e}"));
                break;
            }
            Err(_) => {
                state::log(state, "error", "chunk body read timed out");
                break;
            }
        }
        let got = net::hash_bytes(&buf);
        if got != head.hash {
            state::log(
                state,
                "error",
                format!(
                    "chunk {}@{} hash mismatch (got {got}, want {})",
                    head.file, head.offset, head.hash
                ),
            );
            let _ = write_json(
                w,
                K_CHUNK_ACK,
                &ChunkAck {
                    ok: false,
                    err: "hash mismatch".into(),
                },
            )
            .await;
            continue;
        }

        // Validate the chunk range before touching the destination file.
        let lookup: Result<(PathBuf, usize), String> = {
            let s = active.session.lock().await;
            match s.files.iter().find(|f| f.meta.id == head.file) {
                None => Err("no such file".to_string()),
                Some(f) => {
                    let size = f.meta.size;
                    if head.offset % CHUNK_SIZE != 0 || head.offset >= size {
                        Err("bad chunk offset".to_string())
                    } else {
                        let expected = (size - head.offset).min(CHUNK_SIZE);
                        if head.len != expected {
                            Err("bad chunk length".to_string())
                        } else {
                            let idx = (head.offset / CHUNK_SIZE) as usize;
                            if idx >= f.received.len() {
                                Err("chunk index out of range".to_string())
                            } else {
                                Ok((f.path.clone(), idx))
                            }
                        }
                    }
                }
            }
        };
        let (path, chunk_index) = match lookup {
            Ok(v) => v,
            Err(msg) => {
                let _ = write_json(
                    w,
                    K_CHUNK_ACK,
                    &ChunkAck {
                        ok: false,
                        err: msg,
                    },
                )
                .await;
                continue;
            }
        };

        // Write at offset.
        let write_ok: std::io::Result<()> = async {
            let file = match handles.entry(head.file) {
                std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                std::collections::hash_map::Entry::Vacant(e) => {
                    if let Some(parent) = path.parent() {
                        tokio::fs::create_dir_all(parent).await?;
                    }
                    let f = tokio::fs::OpenOptions::new()
                        .create(true)
                        .truncate(false)
                        .write(true)
                        .read(true)
                        .open(&path)
                        .await?;
                    let size = {
                        let s = active.session.lock().await;
                        s.files
                            .iter()
                            .find(|f| f.meta.id == head.file)
                            .map(|f| f.meta.size)
                            .unwrap_or(0)
                    };
                    if f.metadata().await.map(|m| m.len()).unwrap_or(0) != size {
                        f.set_len(size).await?;
                    }
                    e.insert(f)
                }
            };
            file.seek(std::io::SeekFrom::Start(head.offset)).await?;
            file.write_all(&buf).await?;
            Ok(())
        }
        .await;

        match write_ok {
            Ok(()) => {
                let newly = {
                    let mut s = active.session.lock().await;
                    if let Some(f) = s.file_mut(head.file) {
                        if chunk_index < f.received.len() && !f.received[chunk_index] {
                            f.received[chunk_index] = true;
                            f.done_bytes = (f.done_bytes + head.len).min(f.meta.size);
                            true
                        } else {
                            false
                        }
                    } else {
                        false
                    }
                };
                if newly {
                    if let Some(p) = &progress {
                        p.done.fetch_add(head.len, Ordering::Relaxed);
                        if let Some(a) = p.files.get(head.file as usize) {
                            a.fetch_add(head.len, Ordering::Relaxed);
                        }
                    }
                    dirty = true;
                    let due = last_persist
                        .map(|t| t.elapsed() >= Duration::from_millis(500))
                        .unwrap_or(true);
                    if due {
                        persist_session(state, active).await;
                        dirty = false;
                        last_persist = Some(tokio::time::Instant::now());
                    }
                }
                let _ = write_json(
                    w,
                    K_CHUNK_ACK,
                    &ChunkAck {
                        ok: true,
                        err: String::new(),
                    },
                )
                .await;
            }
            Err(e) => {
                let _ = write_json(
                    w,
                    K_CHUNK_ACK,
                    &ChunkAck {
                        ok: false,
                        err: e.to_string(),
                    },
                )
                .await;
            }
        }
    }

    // Flush before signalling we're done.
    for (_, mut f) in handles {
        let _ = f.flush().await;
        let _ = f.sync_all().await;
    }
    if dirty {
        persist_session(state, active).await;
    }
    Ok(())
}

/// Persist the per-chunk bitmap so an interrupted transfer can resume from the
/// chunks already written instead of starting over.
async fn persist_session(state: &Arc<AppState>, active: &Arc<state::ActiveRecv>) {
    // Keep snapshot + write atomic with respect to other data workers. Taking
    // the snapshot inside the lock also guarantees the newest bitmap wins.
    let _guard = state.resume_lock.lock().await;
    let (key, db) = {
        let s = active.session.lock().await;
        let key = resume_key(&s.manifest);
        let mut db = ResumeDb::default();
        for f in &s.files {
            db.files.insert(f.meta.rel.clone(), f.received.clone());
        }
        (key, db)
    };
    let data_dir = state.config.read().await.data_path();
    save_resume(&data_dir, &key, &db);
}

// ---------------------------------------------------------------------------
// Session building + resume
// ---------------------------------------------------------------------------

fn validate_manifest(m: &Manifest) -> Result<(), String> {
    if m.transfer_id.trim().is_empty() || m.transfer_id.len() > 128 {
        return Err("invalid transfer id".into());
    }
    if m.room.len() > MAX_ROOM_LEN
        || m.room_msg_id.len() > MAX_MESSAGE_ID_LEN
        || m.root_name.len() > MAX_MANIFEST_ROOT_LEN
    {
        return Err("room metadata too long".into());
    }
    if m.files.is_empty() {
        return Err("manifest has no files".into());
    }
    if m.files.len() > MAX_MANIFEST_FILES {
        return Err("too many files".into());
    }
    let mut total_bytes: u64 = 0;
    let mut paths: HashSet<PathBuf> = HashSet::new();
    for (i, f) in m.files.iter().enumerate() {
        if f.id != i as u32 {
            return Err("file ids must be sequential".into());
        }
        if f.rel.trim().is_empty() {
            return Err(format!("file {} has an empty path", i));
        }
        if f.name.trim().is_empty() {
            return Err(format!("file {} has an empty name", i));
        }
        if f.name.len() > 4096 || f.rel.len() > 4096 {
            return Err("file name too long".into());
        }
        if f.quick.len() > MAX_QUICK_LEN {
            return Err("file fingerprint too long".into());
        }
        total_bytes = total_bytes
            .checked_add(f.size)
            .filter(|v| *v <= MAX_MANIFEST_TOTAL_BYTES)
            .ok_or_else(|| "manifest size limit exceeded".to_string())?;
        let norm = net::safe_join(Path::new(""), &f.rel);
        if !paths.insert(norm) {
            return Err("duplicate destination path".into());
        }
    }
    let _ = total_bytes;
    // Reject a manifest where one entry is a file and another needs it as a
    // directory (e.g. "a" and "a/b").
    for p in &paths {
        let mut anc = p.parent();
        while let Some(a) = anc {
            if a.as_os_str().is_empty() {
                break;
            }
            if paths.contains(a) {
                return Err("conflicting file and directory paths".into());
            }
            anc = a.parent();
        }
    }
    Ok(())
}

fn ensure_no_symlink_components(root: &Path, path: &Path) -> anyhow::Result<()> {
    let rel = path
        .strip_prefix(root)
        .map_err(|_| anyhow::anyhow!("destination path escapes download directory"))?;
    let mut cur = root.to_path_buf();
    for comp in rel.components() {
        cur.push(comp.as_os_str());
        match std::fs::symlink_metadata(&cur) {
            Ok(md) => {
                if md.file_type().is_symlink() {
                    anyhow::bail!("refusing to write through symlink");
                }
            }
            Err(_) => break,
        }
    }
    Ok(())
}

fn resume_key(m: &Manifest) -> String {
    let mut h = crate::hash::Hasher::new();
    for f in &m.files {
        h.update(f.rel.as_bytes());
        h.update(&f.size.to_le_bytes());
        h.update(f.quick.as_bytes());
    }
    h.finalize()
}

fn chunk_count(size: u64) -> usize {
    if size == 0 {
        0
    } else {
        size.div_ceil(CHUNK_SIZE) as usize
    }
}

#[derive(Serialize, Deserialize, Default)]
struct ResumeDb {
    files: HashMap<String, Vec<bool>>,
}

fn load_resume(dir: &Path, key: &str) -> ResumeDb {
    std::fs::read_to_string(dir.join("resume").join(format!("{}.json", key)))
        .ok()
        .and_then(|s| serde_json::from_str::<ResumeDb>(&s).ok())
        .unwrap_or_default()
}

fn save_resume(dir: &Path, key: &str, db: &ResumeDb) {
    let p = dir.join("resume");
    let _ = std::fs::create_dir_all(&p);
    if let Ok(s) = serde_json::to_string(db) {
        let tmp = p.join(format!("{}.json.tmp", key));
        let dst = p.join(format!("{}.json", key));
        if std::fs::write(&tmp, s).is_ok() {
            let _ = std::fs::rename(&tmp, dst);
        }
    }
}

fn clear_resume(dir: &Path, key: &str) {
    let _ = std::fs::remove_file(dir.join("resume").join(format!("{}.json", key)));
}

async fn build_session(
    state: &Arc<AppState>,
    manifest: &Manifest,
    dest_root: &Path,
) -> anyhow::Result<RecvSession> {
    let data_dir = state.config.read().await.data_path();
    let key = resume_key(manifest);
    let mut db = load_resume(&data_dir, &key);

    // Files keep their relative path (e.g. "myFolder/sub/a.txt") under the
    // download directory, so dropping a folder preserves its structure.
    tokio::fs::create_dir_all(dest_root).await?;

    let mut files: Vec<RecvFile> = Vec::new();
    for meta in &manifest.files {
        let path = net::safe_join(dest_root, &meta.rel);
        ensure_no_symlink_components(dest_root, &path)?;
        if let Some(parent) = path.parent() {
            tokio::fs::create_dir_all(parent).await?;
        }
        let chunks = chunk_count(meta.size);
        let existing_md = std::fs::metadata(&path).ok();
        if let Some(md) = &existing_md {
            if !md.is_file() {
                anyhow::bail!(
                    "destination exists and is not a file: {}",
                    path.display()
                );
            }
        }
        let exists_file = existing_md.as_ref().map(|m| m.is_file()).unwrap_or(false);
        let existing_len = existing_md
            .as_ref()
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .unwrap_or(0);

        let had_record = db.files.contains_key(&meta.rel);
        let mut received = db
            .files
            .get(&meta.rel)
            .filter(|b| b.len() == chunks)
            .cloned()
            .unwrap_or_else(|| vec![false; chunks]);

        if !exists_file || existing_len != meta.size {
            // Destination vanished or changed size: any old resume bitmap is
            // stale and must not mark missing data as present.
            received = vec![false; chunks];
        } else if had_record {
            // If all chunks were supposedly present, make sure the file still
            // matches the manifest fingerprint (e.g. a crash before finalize).
            if received.iter().all(|b| *b) {
                let ok = net::quick_hash(&path)
                    .map(|q| q == meta.quick)
                    .unwrap_or(false);
                if !ok {
                    received = vec![false; chunks];
                }
            }
        } else if let Ok(q) = net::quick_hash(&path) {
            if q == meta.quick {
                received = vec![true; chunks];
            }
        }

        // Ensure the target exists and is the right size (sparse pre-allocation).
        if !exists_file || existing_len != meta.size {
            let f = tokio::fs::OpenOptions::new()
                .create(true)
                .truncate(false)
                .write(true)
                .read(true)
                .open(&path)
                .await?;
            f.set_len(meta.size).await?;
        }

        let done_bytes: u64 = received
            .iter()
            .enumerate()
            .map(|(i, b)| {
                if *b {
                    let off = i as u64 * CHUNK_SIZE;
                    (meta.size.saturating_sub(off)).min(CHUNK_SIZE)
                } else {
                    0
                }
            })
            .sum();

        db.files.insert(meta.rel.clone(), received.clone());
        files.push(RecvFile {
            meta: meta.clone(),
            path,
            received,
            done_bytes,
        });
    }
    save_resume(&data_dir, &key, &db);

    Ok(RecvSession {
        transfer_id: manifest.transfer_id.clone(),
        files,
        manifest: manifest.clone(),
    })
}

fn compute_need(session: &RecvSession) -> Need {
    let mut ranges = Vec::new();
    let mut existing = Vec::new();
    for f in &session.files {
        if f.meta.size == 0 {
            existing.push(f.meta.id);
            continue;
        }
        if f.received.iter().all(|b| *b) {
            existing.push(f.meta.id);
            continue;
        }
        for (idx, present) in f.received.iter().enumerate() {
            if *present {
                continue;
            }
            let offset = idx as u64 * CHUNK_SIZE;
            let end = ((idx as u64 + 1) * CHUNK_SIZE).min(f.meta.size);
            if end > offset {
                ranges.push(Range {
                    file: f.meta.id,
                    offset,
                    len: end - offset,
                });
            }
        }
    }
    Need {
        transfer_id: session.transfer_id.clone(),
        ranges,
        existing,
    }
}

async fn finalize(state: &Arc<AppState>, transfer_id: &str) -> anyhow::Result<()> {
    let active = state
        .active_recv
        .read()
        .await
        .get(transfer_id)
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("transfer no longer active"))?;

    let (key, checks): (String, Vec<(String, PathBuf, String)>) = {
        let s = active.session.lock().await;
        let missing: Vec<String> = s
            .files
            .iter()
            .filter(|f| !f.received.iter().all(|b| *b))
            .map(|f| f.meta.name.clone())
            .collect();
        if !missing.is_empty() {
            anyhow::bail!("incomplete files: {}", missing.join(", "));
        }
        (
            resume_key(&s.manifest),
            s.files
                .iter()
                .map(|f| (f.meta.name.clone(), f.path.clone(), f.meta.quick.clone()))
                .collect(),
        )
    };

    for (name, path, quick) in checks {
        if quick.is_empty() {
            continue;
        }
        match net::quick_hash(&path) {
            Ok(q) if q == quick => {}
            Ok(_) => anyhow::bail!("checksum mismatch: {}", name),
            Err(e) => anyhow::bail!("failed to verify {}: {}", name, e),
        }
    }

    let data_dir = state.config.read().await.data_path();
    clear_resume(&data_dir, &key);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::Config;
    use tokio::sync::RwLock;

    fn test_state(data_dir: &Path, download_dir: &Path) -> Arc<AppState> {
        let (tx, _rx) = tokio::sync::mpsc::unbounded_channel();
        Arc::new(AppState {
            device_id: "test-device".into(),
            data_dir: data_dir.to_path_buf(),
            config: RwLock::new(Config {
                device_name: "Test".into(),
                download_dir: download_dir.to_string_lossy().to_string(),
                tcp_port: 0,
                discovery_port: 0,
                auto_accept: true,
                max_connections: 8,
                data_dir: data_dir.to_string_lossy().to_string(),
                platform: "linux".into(),
                room: "shuttle".into(),
                scan_mode: "medium".into(),
                trusted_devices: Vec::new(),
                organize_by_sender: false,
                max_receive_bytes: 0,
            }),
            outbox: std::sync::Mutex::new(Vec::new()),
            text_outbox: std::sync::Mutex::new(Vec::new()),
            manual_peers: std::sync::Mutex::new(Vec::new()),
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
        })
    }

    fn manifest_for(rel: &str, path: &Path) -> Manifest {
        let md = std::fs::metadata(path).unwrap();
        Manifest {
            transfer_id: "t1".into(),
            files: vec![FileMeta {
                id: 0,
                name: rel.rsplit('/').next().unwrap_or(rel).to_string(),
                rel: rel.to_string(),
                size: md.len(),
                mtime: 0,
                quick: net::quick_hash(path).unwrap(),
            }],
            root_name: "files".into(),
            room: String::new(),
            room_msg_id: String::new(),
        }
    }

    #[test]
    fn validate_manifest_rejects_bad_shapes() {
        let good = Manifest {
            transfer_id: "t".into(),
            files: vec![FileMeta {
                id: 0,
                name: "a".into(),
                rel: "a.txt".into(),
                size: 1,
                mtime: 0,
                quick: "q".into(),
            }],
            root_name: String::new(),
            room: String::new(),
            room_msg_id: String::new(),
        };
        assert!(validate_manifest(&good).is_ok());
        let mut empty = good.clone();
        empty.files.clear();
        assert!(validate_manifest(&empty).is_err());
        let mut bad_id = good.clone();
        bad_id.files[0].id = 5;
        assert!(validate_manifest(&bad_id).is_err());
        let mut dup = good.clone();
        dup.files.push(FileMeta {
            id: 1,
            name: "a2".into(),
            rel: "a.txt".into(),
            size: 2,
            mtime: 0,
            quick: "q2".into(),
        });
        assert!(validate_manifest(&dup).is_err());

        let mut huge = good.clone();
        huge.files[0].size = MAX_MANIFEST_TOTAL_BYTES + 1;
        assert!(validate_manifest(&huge).is_err());
        let mut overflow = good.clone();
        overflow.files.push(FileMeta {
            id: 1,
            name: "b".into(),
            rel: "b.txt".into(),
            size: u64::MAX,
            mtime: 0,
            quick: "q".into(),
        });
        assert!(validate_manifest(&overflow).is_err());
        let mut long_quick = good.clone();
        long_quick.files[0].quick = "q".repeat(MAX_QUICK_LEN + 1);
        assert!(validate_manifest(&long_quick).is_err());
        let mut long_root = good.clone();
        long_root.root_name = "r".repeat(MAX_MANIFEST_ROOT_LEN + 1);
        assert!(validate_manifest(&long_root).is_err());
        let mut empty_name = good.clone();
        empty_name.files[0].name = "   ".into();
        assert!(validate_manifest(&empty_name).is_err());
    }

    #[test]
    fn incoming_transfer_ids_are_reserved_atomically() {
        let root = std::env::temp_dir().join(format!("shuttle_srv_res_{}", state::new_id()));
        let data_dir = root.join("data");
        let dl = root.join("dl");
        let state = test_state(&data_dir, &dl);
        let first = reserve_incoming(&state, "same-id").expect("first reservation succeeds");
        assert!(reserve_incoming(&state, "same-id").is_none());
        assert!(reserve_incoming(&state, "other-id").is_some());
        drop(first);
        assert!(reserve_incoming(&state, "same-id").is_some());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[tokio::test]
    async fn legacy_baseline_peer_can_send_file_without_capabilities() {
        use tokio::io::{BufReader, BufWriter};

        let root = std::env::temp_dir().join(format!("shuttle_srv_compat_{}", state::new_id()));
        let data_dir = root.join("data");
        let dl = root.join("dl");
        std::fs::create_dir_all(&data_dir).unwrap();
        std::fs::create_dir_all(&dl).unwrap();
        let source = root.join("source.txt");
        let content = b"hello";
        std::fs::write(&source, content).unwrap();
        let quick = net::quick_hash(&source).unwrap();
        let state = test_state(&data_dir, &dl);

        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let st = state.clone();
        let server = tokio::spawn(async move {
            let (s1, p1) = listener.accept().await.unwrap();
            let st1 = st.clone();
            let h1 = tokio::spawn(async move {
                let _ = handle_conn(st1, s1, p1).await;
            });
            let (s2, p2) = listener.accept().await.unwrap();
            let st2 = st.clone();
            let h2 = tokio::spawn(async move {
                let _ = handle_conn(st2, s2, p2).await;
            });
            let _ = h1.await;
            let _ = h2.await;
        });

        // Wire-format fixture for a protocol v1 baseline peer: no
        // capabilities, no room/discovery_port, and an unknown future field.
        let control = TcpStream::connect(addr).await.unwrap();
        let (r, w) = control.into_split();
        let mut r = BufReader::new(r);
        let mut w = BufWriter::new(w);
        write_json(
            &mut w,
            K_HELLO,
            &serde_json::json!({
                "device_id": "legacy-peer",
                "device_name": "Legacy Peer",
                "platform": "linux",
                "version": 1,
                "tcp_port": 1,
                "future_field": {"ignored": true}
            }),
        )
        .await
        .unwrap();
        let (kind, payload) = read_frame(&mut r).await.unwrap();
        assert_eq!(kind, K_HELLO_ACK);
        let ack: Endpoint = serde_json::from_slice(&payload).unwrap();
        assert_eq!(ack.version, VERSION);
        assert!(supports_capability(&ack.capabilities, CAP_TEXT));

        write_json(
            &mut w,
            K_MANIFEST,
            &serde_json::json!({
                "transfer_id": "legacy-transfer",
                "files": [{
                    "id": 0,
                    "name": "legacy.txt",
                    "rel": "legacy.txt",
                    "size": content.len(),
                    "mtime": 0,
                    "quick": quick
                }],
                "future_manifest_field": [1, 2, 3]
            }),
        )
        .await
        .unwrap();
        let (kind, payload) = read_frame(&mut r).await.unwrap();
        assert_eq!(kind, K_NEED);
        let need: Need = serde_json::from_slice(&payload).unwrap();
        assert_eq!(need.ranges.len(), 1);
        assert_eq!(need.ranges[0].len, content.len() as u64);

        let data = TcpStream::connect(addr).await.unwrap();
        let (dr, dw) = data.into_split();
        let mut dr = BufReader::new(dr);
        let mut dw = BufWriter::new(dw);
        write_json(
            &mut dw,
            K_DATA_HELLO,
            &DataHello {
                transfer_id: "legacy-transfer".into(),
                index: 0,
            },
        )
        .await
        .unwrap();
        let hash = net::hash_bytes(content);
        write_json(
            &mut dw,
            K_CHUNK,
            &ChunkHead {
                transfer_id: "legacy-transfer".into(),
                file: 0,
                offset: 0,
                len: content.len() as u64,
                hash,
            },
        )
        .await
        .unwrap();
        dw.write_all(content).await.unwrap();
        dw.flush().await.unwrap();
        let (kind, payload) = read_frame(&mut dr).await.unwrap();
        assert_eq!(kind, K_CHUNK_ACK);
        let ack: ChunkAck = serde_json::from_slice(&payload).unwrap();
        assert!(ack.ok, "{}", ack.err);
        drop(dw);
        drop(dr);

        write_json(
            &mut w,
            K_COMPLETE,
            &Complete {
                transfer_id: "legacy-transfer".into(),
            },
        )
        .await
        .unwrap();
        let (kind, payload) = read_frame(&mut r).await.unwrap();
        assert_eq!(kind, K_DONE);
        let done: Done = serde_json::from_slice(&payload).unwrap();
        assert!(done.ok, "{}", done.err);
        drop(w);
        drop(r);
        let _ = tokio::time::timeout(Duration::from_secs(5), server).await;

        let received = dl.join("legacy.txt");
        assert_eq!(std::fs::read(&received).unwrap(), content);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[tokio::test]
    async fn future_protocol_version_peer_is_accepted() {
        use tokio::io::{BufReader, BufWriter};

        let root = std::env::temp_dir().join(format!("shuttle_srv_future_{}", state::new_id()));
        let data_dir = root.join("data");
        let dl = root.join("dl");
        std::fs::create_dir_all(&data_dir).unwrap();
        std::fs::create_dir_all(&dl).unwrap();
        let state = test_state(&data_dir, &dl);

        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let st = state.clone();
        let server = tokio::spawn(async move {
            let (stream, peer) = listener.accept().await.unwrap();
            let _ = handle_conn(st, stream, peer).await;
        });
        let control = TcpStream::connect(addr).await.unwrap();
        let (r, w) = control.into_split();
        let mut r = BufReader::new(r);
        let mut w = BufWriter::new(w);
        write_json(
            &mut w,
            K_HELLO,
            &serde_json::json!({
                "device_id": "future-peer",
                "device_name": "Future Peer",
                "platform": "android",
                "version": 99,
                "tcp_port": 1,
                "room": "shuttle",
                "capabilities": ["text", "totally_new_feature"]
            }),
        )
        .await
        .unwrap();
        let (kind, payload) = read_frame(&mut r).await.unwrap();
        assert_eq!(kind, K_HELLO_ACK);
        let ack: Endpoint = serde_json::from_slice(&payload).unwrap();
        assert_eq!(ack.version, VERSION);

        write_json(
            &mut w,
            K_TEXT,
            &serde_json::json!({
                "id": "m-future",
                "text": "hello from the future",
                "room": "",
                "new_text_field": 42
            }),
        )
        .await
        .unwrap();
        let (kind, payload) = read_frame(&mut r).await.unwrap();
        assert_eq!(kind, K_DONE);
        let done: Done = serde_json::from_slice(&payload).unwrap();
        assert!(done.ok, "{}", done.err);
        drop(w);
        drop(r);
        let _ = tokio::time::timeout(Duration::from_secs(5), server).await;
        let _ = std::fs::remove_dir_all(&root);
    }

    #[tokio::test]
    async fn build_session_resets_stale_resume_bits() {
        let root = std::env::temp_dir().join(format!("shuttle_srv_test_{}", state::new_id()));
        let data_dir = root.join("data");
        let dl = root.join("dl");
        std::fs::create_dir_all(&data_dir).unwrap();
        std::fs::create_dir_all(&dl).unwrap();

        let source = root.join("source.txt");
        std::fs::write(&source, "helloworld").unwrap();
        let manifest = manifest_for("file.txt", &source);
        let dest = dl.join("file.txt");
        std::fs::write(&dest, "helloworld").unwrap();
        let state = test_state(&data_dir, &dl);

        // A stale all-true resume record pointing at a file whose content has
        // since changed must be discarded.
        let key = resume_key(&manifest);
        let mut db = ResumeDb::default();
        db.files.insert("file.txt".into(), vec![true]);
        save_resume(&data_dir, &key, &db);
        std::fs::write(&dest, "XXXXXXXXXX").unwrap();

        let session = build_session(&state, &manifest, &dl).await.unwrap();
        assert_eq!(session.files[0].received, vec![false]);

        // Same all-true record with matching content is accepted as dedupe.
        std::fs::write(&dest, "helloworld").unwrap();
        db.files.insert("file.txt".into(), vec![true]);
        save_resume(&data_dir, &key, &db);
        let session = build_session(&state, &manifest, &dl).await.unwrap();
        assert_eq!(session.files[0].received, vec![true]);
        assert_eq!(session.files[0].done_bytes, 10);

        // Missing destination resets resume bits as well.
        db.files.insert("file.txt".into(), vec![true]);
        save_resume(&data_dir, &key, &db);
        std::fs::remove_file(&dest).unwrap();
        let session = build_session(&state, &manifest, &dl).await.unwrap();
        assert_eq!(session.files[0].received, vec![false]);

        let _ = std::fs::remove_dir_all(&root);
    }
}

async fn finish(state: &Arc<AppState>, transfer_id: &str, ok: bool, err: Option<String>) {
    if !ok {
        if let Some(flag) = state.recv_cancel.read().await.get(transfer_id).cloned() {
            flag.store(true, Ordering::Relaxed);
        }
        if let Some(active) = state.active_recv.read().await.get(transfer_id).cloned() {
            persist_session(state, &active).await;
        }
    }
    state::update_transfer(state, transfer_id, |t| {
        t.status = if ok {
            "done".into()
        } else if err.as_deref() == Some("cancelled") {
            "cancelled".into()
        } else {
            "error".into()
        };
        t.error = err.clone();
        t.speed = 0;
        t.finished_at = now_ms();
        if ok {
            t.done_bytes = t.total_bytes;
            for f in t.files.iter_mut() {
                f.done = f.size;
                f.status = "done".into();
            }
        }
    })
    .await;
    state.active_recv.write().await.remove(transfer_id);
    state.progress.write().await.remove(transfer_id);
    state.recv_cancel.write().await.remove(transfer_id);
}
