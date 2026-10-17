use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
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
use crate::wire::{read_frame, write_json};

pub fn bind_tcp(port: u16) -> std::io::Result<TcpListener> {
    // Dual-stack listener where possible, IPv4 fallback.
    let v6 = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP)).and_then(|s| {
        s.set_reuse_address(true)?;
        let _ = s.set_only_v6(false);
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
    loop {
        match listener.accept().await {
            Ok((stream, addr)) => {
                let state = state.clone();
                tokio::spawn(async move {
                    let _ = stream.set_nodelay(true);
                    if let Err(e) = handle_conn(state.clone(), stream, addr).await {
                        state::log(&state, "error", format!("connection {addr} failed: {e:#}"));
                    }
                });
            }
            Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
        }
    }
}

async fn handle_conn(state: Arc<AppState>, stream: TcpStream, addr: SocketAddr) -> anyhow::Result<()> {
    let (r, w) = stream.into_split();
    let mut r = tokio::io::BufReader::new(r);
    let w = tokio::io::BufWriter::new(w);
    let (kind, payload) = read_frame(&mut r).await?;
    match kind {
        K_HELLO => handle_control(state, r, w, payload, addr).await,
        K_DATA_HELLO => handle_data(state, r, w, payload, addr).await,
        _ => Ok(()),
    }
}

async fn our_endpoint(state: &Arc<AppState>) -> Endpoint {
    let cfg = state.config.read().await;
    Endpoint {
        device_id: state.device_id.clone(),
        device_name: cfg.device_name.clone(),
        platform: cfg.platform.clone(),
        version: VERSION,
        tcp_port: cfg.tcp_port,
        discovery_port: cfg.discovery_port,
    }
}

// ---------------------------------------------------------------------------
// Control channel (one per transfer)
// ---------------------------------------------------------------------------

async fn handle_control(
    state: Arc<AppState>,
    mut r: tokio::io::BufReader<tokio::net::tcp::OwnedReadHalf>,
    mut w: tokio::io::BufWriter<tokio::net::tcp::OwnedWriteHalf>,
    payload: Vec<u8>,
    addr: SocketAddr,
) -> anyhow::Result<()> {
    let hello: Endpoint = serde_json::from_slice(&payload)?;

    // Incoming TCP proves the sender is reachable -> register/liveness it.
    let (changed, _) = state::upsert_peer(&state, hello.clone(), addr.ip().to_string(), false).await;
    if changed {
        emit_peers(&state).await;
    }

    write_json(&mut w, K_HELLO_ACK, &our_endpoint(&state).await).await?;

    let (kind, payload) = read_frame(&mut r).await?;

    // Text/clipboard messages share the HELLO handshake but skip the file flow.
    if kind == K_TEXT {
        let msg: TextMessage = match serde_json::from_slice(&payload) {
            Ok(m) => m,
            Err(_) => {
                write_json(
                    &mut w,
                    K_DONE,
                    &Done { ok: false, err: "bad text message".into() },
                )
                .await?;
                return Ok(());
            }
        };
        if msg.text.len() > MAX_TEXT_BYTES {
            write_json(
                &mut w,
                K_DONE,
                &Done { ok: false, err: "text too large".into() },
            )
            .await?;
            return Ok(());
        }
        state::emit(
            &state,
            Event::Text {
                text: TextInfo {
                    id: msg.id,
                    direction: "receive".into(),
                    peer_id: hello.device_id.clone(),
                    peer_name: hello.device_name.clone(),
                    status: "received".into(),
                    text: msg.text,
                    error: None,
                    at: now_ms(),
                },
            },
        );
        write_json(
            &mut w,
            K_DONE,
            &Done { ok: true, err: String::new() },
        )
        .await?;
        return Ok(());
    }

    if kind != K_MANIFEST {
        return Ok(());
    }
    let manifest: Manifest = serde_json::from_slice(&payload)?;

    // Account for duplicates / resume.
    let session = build_session(&state, &manifest, &hello).await?;

    // Approval
    if !state.config.read().await.auto_accept {
        let approved = ask_user(&state, &session, &hello, addr).await;
        if !approved {
            write_json(
                &mut w,
                K_ERROR,
                &ErrorMsg {
                    code: "rejected".into(),
                    message: "receiver declined".into(),
                },
            )
            .await?;
            return Ok(());
        }
    }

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

    let active = Arc::new(state::ActiveRecv {
        session: tokio::sync::Mutex::new(session),
        conns: AtomicUsize::new(0),
    });
    {
        state.active_recv.write().await.insert(transfer_id.clone(), active.clone());
        state.progress.write().await.insert(transfer_id.clone(), progress.clone());
    }

    let peer_info = PeerInfo {
        id: hello.device_id.clone(),
        name: hello.device_name.clone(),
        platform: hello.platform.clone(),
        tcp_port: hello.tcp_port,
        addresses: vec![addr.ip().to_string()],
        last_seen: now_ms(),
        online: true,
    };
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
                status: if f.meta.size > 0 && f.done_bytes >= f.meta.size {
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
    };
    {
        state.transfers.write().await.insert(transfer_id.clone(), info.clone());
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

    write_json(&mut w, K_NEED, &need).await?;
    state::update_transfer(&state, &transfer_id, |t| t.status = "active".into()).await;
    drop(peer_info);

    // Wait for completion / cancellation.
    loop {
        match read_frame(&mut r).await {
            Ok((K_COMPLETE, _)) => {
                // Wait for data workers to finish flushing.
                for _ in 0..100 {
                    if active.conns.load(Ordering::Relaxed) == 0 {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
                if let Some(flag) = state.cancel.read().await.get(&transfer_id) {
                    if flag.load(Ordering::Relaxed) {
                        finish(&state, &transfer_id, false, Some("cancelled".into())).await;
                        write_json(
                            &mut w,
                            K_DONE,
                            &Done {
                                ok: false,
                                err: "cancelled".into(),
                            },
                        )
                        .await?;
                        return Ok(());
                    }
                }
                let result = finalize(&state, &transfer_id).await;
                match result {
                    Ok(()) => {
                        finish(&state, &transfer_id, true, None).await;
                        write_json(&mut w, K_DONE, &Done { ok: true, err: String::new() }).await?;
                    }
                    Err(e) => {
                        finish(&state, &transfer_id, false, Some(e.to_string())).await;
                        write_json(
                            &mut w,
                            K_DONE,
                            &Done {
                                ok: false,
                                err: e.to_string(),
                            },
                        )
                        .await?;
                    }
                }
                return Ok(());
            }
            Ok((K_CANCEL, _)) => {
                finish(&state, &transfer_id, false, Some("cancelled".into())).await;
                return Ok(());
            }
            Ok(_) => continue,
            Err(_) => {
                // Sender vanished. If not already finished, mark interrupted.
                let status = state.transfers.read().await.get(&transfer_id).map(|t| t.status.clone());
                if matches!(status.as_deref(), Some("pending") | Some("active")) {
                    finish(&state, &transfer_id, false, Some("connection lost".into())).await;
                }
                return Ok(());
            }
        }
    }
}

async fn ask_user(
    state: &Arc<AppState>,
    session: &RecvSession,
    hello: &Endpoint,
    addr: SocketAddr,
) -> bool {
    let (tx, rx) = tokio::sync::oneshot::channel();
    let transfer_id = session.manifest.transfer_id.clone();
    state.pending.lock().await.insert(transfer_id.clone(), tx);
    let files: Vec<TransferFile> = session
        .files
        .iter()
        .map(|f| TransferFile {
            id: f.meta.id,
            name: f.meta.name.clone(),
            size: f.meta.size,
            done: 0,
            path: f.path.to_string_lossy().to_string(),
            status: "pending".into(),
        })
        .collect();
    let total: u64 = files.iter().map(|f| f.size).sum();
    state::emit(
        state,
        Event::Incoming {
            transfer_id: transfer_id.clone(),
            from: PeerInfo {
                id: hello.device_id.clone(),
                name: hello.device_name.clone(),
                platform: hello.platform.clone(),
                tcp_port: hello.tcp_port,
                addresses: vec![addr.ip().to_string()],
                last_seen: now_ms(),
                online: true,
            },
            files,
            total_bytes: total,
        },
    );
    match tokio::time::timeout(Duration::from_secs(120), rx).await {
        Ok(Ok(v)) => v,
        _ => false,
    }
}

// ---------------------------------------------------------------------------
// Data channel (N per transfer)
// ---------------------------------------------------------------------------

async fn handle_data(
    state: Arc<AppState>,
    mut r: tokio::io::BufReader<tokio::net::tcp::OwnedReadHalf>,
    mut w: tokio::io::BufWriter<tokio::net::tcp::OwnedWriteHalf>,
    payload: Vec<u8>,
    _addr: SocketAddr,
) -> anyhow::Result<()> {
    let dh: DataHello = serde_json::from_slice(&payload)?;
    let Some(active) = state.active_recv.read().await.get(&dh.transfer_id).cloned() else {
        write_json(
            &mut w,
            K_CHUNK_ACK,
            &ChunkAck { ok: false, err: "unknown transfer".into() },
        )
        .await?;
        return Ok(());
    };
    active.conns.fetch_add(1, Ordering::Relaxed);
    let result = data_loop(&state, &active, &mut r, &mut w).await;
    active.conns.fetch_sub(1, Ordering::Relaxed);
    result
}

async fn data_loop(
    state: &Arc<AppState>,
    active: &Arc<state::ActiveRecv>,
    r: &mut tokio::io::BufReader<tokio::net::tcp::OwnedReadHalf>,
    w: &mut tokio::io::BufWriter<tokio::net::tcp::OwnedWriteHalf>,
) -> anyhow::Result<()> {
    let mut handles: HashMap<u32, tokio::fs::File> = HashMap::new();
    let mut buf: Vec<u8> = Vec::with_capacity(CHUNK_SIZE as usize);
    let transfer_id = active.session.lock().await.transfer_id.clone();
    let progress = state.progress.read().await.get(&transfer_id).cloned();

    loop {
        let frame = read_frame(r).await;
        let (kind, payload) = match frame {
            Ok(x) => x,
            Err(_) => break,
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
        buf.resize(head.len as usize, 0);
        if let Err(e) = r.read_exact(&mut buf).await {
            state::log(state, "error", format!("chunk body read failed: {e}"));
            break;
        }
        let got = net::hash_bytes(&buf);
        if got != head.hash {
            state::log(
                state,
                "error",
                format!("chunk {}@{} hash mismatch (got {got}, want {})", head.file, head.offset, head.hash),
            );
            write_json(
                w,
                K_CHUNK_ACK,
                &ChunkAck { ok: false, err: "hash mismatch".into() },
            )
            .await?;
            continue;
        }

        // Locate destination + bitmap chunk index.
        let (path, chunk_index, size) = {
            let mut s = active.session.lock().await;
            let Some(f) = s.file_mut(head.file) else {
                write_json(
                    w,
                    K_CHUNK_ACK,
                    &ChunkAck { ok: false, err: "no such file".into() },
                )
                .await?;
                continue;
            };
            let idx = (head.offset / CHUNK_SIZE) as usize;
            (f.path.clone(), idx, f.meta.size)
        };

        // Write at offset.
        let file = match handles.entry(head.file) {
            std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
            std::collections::hash_map::Entry::Vacant(e) => {
                if let Some(parent) = path.parent() {
                    tokio::fs::create_dir_all(parent).await?;
                }
                let f = tokio::fs::OpenOptions::new()
                    .create(true)
                    .write(true)
                    .read(true)
                    .open(&path)
                    .await?;
                if f.metadata().await.map(|m| m.len()).unwrap_or(0) != size {
                    f.set_len(size).await?;
                }
                e.insert(f)
            }
        };

        let write_ok = async {
            file.seek(std::io::SeekFrom::Start(head.offset)).await?;
            file.write_all(&buf).await?;
            Ok::<(), std::io::Error>(())
        }
        .await;

        match write_ok {
            Ok(()) => {
                {
                    let mut s = active.session.lock().await;
                    if let Some(f) = s.file_mut(head.file) {
                        if chunk_index < f.received.len() && !f.received[chunk_index] {
                            f.received[chunk_index] = true;
                            f.done_bytes = (f.done_bytes + head.len).min(f.meta.size);
                        }
                    }
                }
                if let Some(p) = &progress {
                    p.done.fetch_add(head.len, Ordering::Relaxed);
                    if let Some(a) = p.files.get(head.file as usize) {
                        a.fetch_add(head.len, Ordering::Relaxed);
                    }
                }
                write_json(w, K_CHUNK_ACK, &ChunkAck { ok: true, err: String::new() }).await?;
            }
            Err(e) => {
                write_json(
                    w,
                    K_CHUNK_ACK,
                    &ChunkAck { ok: false, err: e.to_string() },
                )
                .await?;
            }
        }
    }

    // Flush before signalling we're done.
    for (_, mut f) in handles {
        let _ = f.flush().await;
        let _ = f.sync_all().await;
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// Session building + resume
// ---------------------------------------------------------------------------

fn resume_key(m: &Manifest) -> String {
    let mut h = crate::hash::Hasher::new();
    for f in &m.files {
        h.update(f.rel.as_bytes());
        h.update(&f.size.to_le_bytes());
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
        let _ = std::fs::write(p.join(format!("{}.json", key)), s);
    }
}

fn clear_resume(dir: &Path, key: &str) {
    let _ = std::fs::remove_file(dir.join("resume").join(format!("{}.json", key)));
}

async fn build_session(
    state: &Arc<AppState>,
    manifest: &Manifest,
    _hello: &Endpoint,
) -> anyhow::Result<RecvSession> {
    let cfg = state.config.read().await.clone();
    let data_dir = cfg.data_path();
    let key = resume_key(manifest);
    let mut db = load_resume(&data_dir, &key);

    // Files keep their relative path (e.g. "myFolder/sub/a.txt") under the
    // download directory, so dropping a folder preserves its structure.
    let dest_root = PathBuf::from(&cfg.download_dir);
    tokio::fs::create_dir_all(&dest_root).await?;

    let mut files: Vec<RecvFile> = Vec::new();
    for meta in &manifest.files {
        let path = net::safe_join(&dest_root, &meta.rel);
        if let Some(parent) = path.parent() {
            tokio::fs::create_dir_all(parent).await?;
        }
        let chunks = chunk_count(meta.size);
        let exists = path.exists();
        let existing_len = std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0);

        let mut received = db
            .files
            .get(&meta.rel)
            .filter(|b| b.len() == chunks)
            .cloned()
            .unwrap_or_else(|| vec![false; chunks]);

        // If the destination is untouched by a resume record, dedupe by quick hash.
        if !db.files.contains_key(&meta.rel) && exists && existing_len == meta.size {
            if let Ok(q) = net::quick_hash(&path) {
                if q == meta.quick {
                    received = vec![true; chunks];
                }
            }
        }

        // Ensure the target exists and is the right size (sparse pre-allocation).
        if !exists || existing_len != meta.size {
            let f = tokio::fs::OpenOptions::new()
                .create(true)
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
                    (meta.size - off).min(CHUNK_SIZE)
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

    let missing: Vec<String> = {
        let s = active.session.lock().await;
        s.files
            .iter()
            .filter(|f| !f.received.iter().all(|b| *b))
            .map(|f| f.meta.name.clone())
            .collect()
    };
    if !missing.is_empty() {
        anyhow::bail!("incomplete files: {}", missing.join(", "));
    }

    let key = resume_key(&active.session.lock().await.manifest);
    let data_dir = state.config.read().await.data_path();
    clear_resume(&data_dir, &key);

    state.active_recv.write().await.remove(transfer_id);
    state.progress.write().await.remove(transfer_id);
    Ok(())
}

async fn finish(state: &Arc<AppState>, transfer_id: &str, ok: bool, err: Option<String>) {
    state::update_transfer(state, transfer_id, |t| {
        t.status = if ok {
            "done".into()
        } else if err.as_deref() == Some("cancelled") {
            "cancelled".into()
        } else {
            "error".into()
        };
        t.error = err.clone();
        t.finished_at = now_ms();
        if ok {
            t.done_bytes = t.total_bytes;
            t.speed = 0;
            for f in t.files.iter_mut() {
                f.done = f.size;
                f.status = "done".into();
            }
        }
    })
    .await;
}
