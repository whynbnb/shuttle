use std::collections::{HashMap, HashSet, VecDeque};
use std::future::Future;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, Mutex};
use tokio::task::JoinSet;

use crate::net;
use crate::protocol::*;
use crate::state::{
    self, emit_transfer, new_id, now_ms, AppState, Peer, TextInfo, TransferFile, TransferInfo,
    TransferProgress, CHUNK_SIZE,
};
use crate::wire::{read_frame_limited, write_frame, write_json};

fn candidates(peer: &Peer, health: &HashMap<String, state::AddrHealth>) -> Vec<SocketAddr> {
    let mut all = Vec::new();
    let mut seen = HashSet::new();
    for a in &peer.addresses {
        let Some(addr) = net::peer_socket_addr(a, peer.endpoint.tcp_port) else {
            continue;
        };
        if seen.insert(addr) {
            all.push(addr);
        }
    }
    if all.is_empty() {
        return all;
    }
    let now = now_ms();
    let is_bad = |addr: &SocketAddr| {
        health
            .get(&state::addr_health_key(*addr))
            .map(|h| h.recently_failed(now))
            .unwrap_or(false)
    };
    // When a previous attempt failed recently for one address but alternative
    // addresses exist, skip the failed one on the immediate retry so traffic
    // actually fails over to another interface/IP. If every address failed
    // recently, keep all of them (sorted) so a transient outage can recover.
    if all.iter().any(|a| !is_bad(a)) {
        all.retain(|a| !is_bad(a));
    }
    let rank = |addr: &SocketAddr| -> (u8, u8, u64) {
        let h = health.get(&state::addr_health_key(*addr));
        let fam = match addr {
            SocketAddr::V4(_) => 0u8,
            SocketAddr::V6(_) => 1u8,
        };
        match h {
            Some(h) if h.last_success > h.last_failure => (0, fam, u64::MAX - h.last_success),
            Some(h) if h.last_failure > h.last_success => (2, fam, h.last_failure),
            _ => (1, fam, 0),
        }
    };
    all.sort_by_key(rank);
    all
}

async fn connect_any(cands: &[SocketAddr]) -> Option<TcpStream> {
    if cands.is_empty() {
        return None;
    }
    let mut set = JoinSet::new();
    for &a in cands {
        set.spawn(async move {
            match tokio::time::timeout(Duration::from_secs(4), TcpStream::connect(a)).await {
                Ok(Ok(s)) => {
                    net::configure_tcp(&s);
                    Some(s)
                }
                Ok(Err(e)) => {
                    eprintln!("[shuttle] connect {a} failed: {e}");
                    None
                }
                Err(_) => {
                    eprintln!("[shuttle] connect {a} timed out");
                    None
                }
            }
        });
    }
    while let Some(res) = set.join_next().await {
        if let Ok(Some(s)) = res {
            return Some(s);
        }
    }
    None
}

async fn connect_any_cancel(
    cands: &[SocketAddr],
    cancel: &Arc<AtomicBool>,
) -> anyhow::Result<Option<TcpStream>> {
    if cands.is_empty() {
        return Ok(None);
    }
    let mut set = JoinSet::new();
    for &a in cands {
        set.spawn(async move {
            match tokio::time::timeout(Duration::from_secs(4), TcpStream::connect(a)).await {
                Ok(Ok(s)) => {
                    net::configure_tcp(&s);
                    Some(s)
                }
                Ok(Err(e)) => {
                    eprintln!("[shuttle] connect {a} failed: {e}");
                    None
                }
                Err(_) => {
                    eprintln!("[shuttle] connect {a} timed out");
                    None
                }
            }
        });
    }
    loop {
        if cancel.load(Ordering::Relaxed) {
            anyhow::bail!("cancelled");
        }
        tokio::select! {
            res = set.join_next() => {
                match res {
                    Some(Ok(Some(s))) => return Ok(Some(s)),
                    Some(Ok(None)) => {}
                    Some(Err(e)) => { eprintln!("[shuttle] connect task failed: {e}"); }
                    None => return Ok(None),
                }
            }
            _ = tokio::time::sleep(Duration::from_millis(100)) => {}
        }
    }
}

/// Await an I/O future while polling a cancellation predicate and enforcing a
/// deadline. The future is never dropped unless we are aborting the operation.
async fn io_wait<T, F, C>(is_cancelled: C, secs: u64, fut: F) -> anyhow::Result<T>
where
    F: Future<Output = std::io::Result<T>>,
    C: Fn() -> bool,
{
    let deadline = tokio::time::Instant::now() + Duration::from_secs(secs);
    tokio::pin!(fut);
    loop {
        if is_cancelled() {
            anyhow::bail!("cancelled");
        }
        let now = tokio::time::Instant::now();
        if now >= deadline {
            anyhow::bail!("connection timed out");
        }
        let step = (deadline - now).min(Duration::from_millis(100));
        tokio::select! {
            res = &mut fut => return res.map_err(anyhow::Error::from),
            _ = tokio::time::sleep(step) => {}
        }
    }
}

fn parse_error_payload(payload: &[u8]) -> String {
    match serde_json::from_slice::<ErrorMsg>(payload) {
        Ok(e) if !e.message.is_empty() => e.message,
        Ok(e) if !e.code.is_empty() => e.code,
        _ => "remote error".to_string(),
    }
}

fn parse_done_payload(payload: &[u8]) -> anyhow::Result<Done> {
    Ok(serde_json::from_slice::<Done>(payload)?)
}

/// Adopt the peer's endpoint from K_HELLO_ACK. The ack carries the peer's full
/// local address list, so even when discovery only saw one of its interfaces
/// we learn the rest and future retries can use any working path.
async fn adopt_hello_ack(
    state: &Arc<AppState>,
    payload: &[u8],
    connected_addr: SocketAddr,
    expected_device_id: &str,
) -> anyhow::Result<Endpoint> {
    let mut ep: Endpoint = serde_json::from_slice(payload)?;
    if !valid_device_id(&ep.device_id) {
        anyhow::bail!("invalid hello reply");
    }
    ep.addresses = net::sanitize_advertised_addresses(&ep.addresses);
    sanitize_endpoint(&mut ep);
    if ep.device_id != expected_device_id {
        anyhow::bail!("unexpected peer identity");
    }
    let observed = net::socket_ip_string(connected_addr);
    if state::upsert_peer(state, ep.clone(), observed).await {
        state::emit_peers(state).await;
    }
    Ok(ep)
}

struct ControlHandshake {
    r: tokio::io::BufReader<crate::crypto::BoxRead>,
    w: tokio::io::BufWriter<crate::crypto::BoxWrite>,
    master: Option<[u8; 32]>,
}

/// Plaintext HELLO/HELLO_ACK exchange, then wrap the stream with E2EE when both
/// sides advertise the capability and exchange valid ephemeral keys.
async fn perform_handshake(
    state: &Arc<AppState>,
    mut stream: TcpStream,
    control_addr: SocketAddr,
    cancel: Option<&Arc<AtomicBool>>,
    expected_device_id: &str,
) -> anyhow::Result<ControlHandshake> {
    let live = || {
        cancel
            .map(|c| c.load(Ordering::Relaxed))
            .unwrap_or(false)
    };
    let kp = crate::crypto::HandshakeKey::generate()?;
    let our_ep = our_endpoint(state, &kp.public_hex()).await;
    io_wait(live, 15, write_json(&mut stream, K_HELLO, &our_ep)).await?;
    let (kind, payload) = io_wait(
        live,
        15,
        read_frame_limited(&mut stream, MAX_HANDSHAKE_FRAME),
    )
    .await?;
    let ack: Endpoint = match kind {
        K_HELLO_ACK => adopt_hello_ack(state, &payload, control_addr, expected_device_id).await?,
        K_ERROR => anyhow::bail!(parse_error_payload(&payload)),
        other => anyhow::bail!("unexpected hello reply frame {other}"),
    };
    let master = if supports_capability(&ack.capabilities, CAP_E2EE) {
        match crate::crypto::parse_pub_key_hex(&ack.pub_key) {
            Some(server_pub) => {
                let client_pub = kp.public;
                Some(kp.derive_master(server_pub, client_pub, server_pub)?)
            }
            None => anyhow::bail!("invalid e2ee public key"),
        }
    } else {
        None
    };
    let (br, bw) = crate::crypto::boxed_halves(stream, master.as_ref(), "control", true);
    Ok(ControlHandshake {
        r: tokio::io::BufReader::new(br),
        w: tokio::io::BufWriter::new(bw),
        master,
    })
}

struct SendOptions {
    room: String,
    room_msg_id: String,
    reliable: bool,
    peer_name_hint: String,
}

impl SendOptions {
    fn direct() -> Self {
        SendOptions {
            room: String::new(),
            room_msg_id: String::new(),
            reliable: false,
            peer_name_hint: String::new(),
        }
    }
}

pub async fn send_files(
    state: Arc<AppState>,
    transfer_id: String,
    target_id: String,
    paths: Vec<String>,
) -> anyhow::Result<()> {
    send_files_impl(
        state,
        transfer_id,
        target_id,
        paths,
        SendOptions::direct(),
    )
    .await
}

/// Reliable room delivery: retries transient network failures, waits for an
/// offline peer to come back, and relies on receiver-side resume bitmaps so
/// already transferred chunks are never re-sent.
#[allow(clippy::too_many_arguments)]
pub async fn send_files_reliable(
    state: Arc<AppState>,
    transfer_id: String,
    target_id: String,
    paths: Vec<String>,
    room: String,
    room_msg_id: String,
    peer_name_hint: String,
) -> anyhow::Result<()> {
    let result = send_files_impl(
        state.clone(),
        transfer_id.clone(),
        target_id,
        paths,
        SendOptions {
            room,
            room_msg_id,
            reliable: true,
            peer_name_hint,
        },
    )
    .await;
    // Reached on success, cancel, or permanent failure. If the task is aborted
    // by app shutdown the entry stays on disk for the next launch.
    state::outbox_remove(&state, &transfer_id);
    result
}

async fn send_files_impl(
    state: Arc<AppState>,
    transfer_id: String,
    target_id: String,
    paths: Vec<String>,
    opts: SendOptions,
) -> anyhow::Result<()> {
    let peer = {
        let peers = state.peers.read().await;
        peers.get(&target_id).cloned()
    };
    if !opts.reliable && peer.is_none() {
        return fail_new(
            &state,
            &transfer_id,
            &target_id,
            &target_id,
            &opts.room,
            &opts.room_msg_id,
            "device not found",
        )
        .await;
    }
    let peer_id = peer
        .as_ref()
        .map(|p| p.endpoint.device_id.clone())
        .unwrap_or_else(|| target_id.clone());
    let peer_name = peer
        .as_ref()
        .map(|p| p.endpoint.device_name.clone())
        .unwrap_or_else(|| {
            if opts.peer_name_hint.trim().is_empty() {
                target_id.clone()
            } else {
                opts.peer_name_hint.clone()
            }
        });

    let (inputs, root_name) = match net::collect_inputs(&paths) {
        Ok(x) => x,
        Err(e) => {
            return fail_new(
                &state,
                &transfer_id,
                &peer_id,
                &peer_name,
                &opts.room,
                &opts.room_msg_id,
                &format!("cannot read files: {}", e),
            )
            .await
        }
    };
    if inputs.is_empty() {
        return fail_new(
            &state,
            &transfer_id,
            &peer_id,
            &peer_name,
            &opts.room,
            &opts.room_msg_id,
            "no files selected",
        )
        .await;
    }
    if inputs.len() > MAX_MANIFEST_FILES {
        return fail_new(
            &state,
            &transfer_id,
            &peer_id,
            &peer_name,
            &opts.room,
            &opts.room_msg_id,
            "too many files",
        )
        .await;
    }
    let total_input_bytes = inputs
        .iter()
        .try_fold(0u64, |acc, f| acc.checked_add(f.size))
        .unwrap_or(u64::MAX);
    if total_input_bytes > MAX_MANIFEST_TOTAL_BYTES {
        return fail_new(
            &state,
            &transfer_id,
            &peer_id,
            &peer_name,
            &opts.room,
            &opts.room_msg_id,
            "transfer too large",
        )
        .await;
    }

    let mut metas = Vec::with_capacity(inputs.len());
    for (i, f) in inputs.iter().enumerate() {
        let quick = net::quick_hash(&f.path).unwrap_or_default();
        metas.push(FileMeta {
            id: i as u32,
            name: f.name.clone(),
            rel: f.rel.clone(),
            size: f.size,
            mtime: f.mtime,
            quick,
        });
    }

    let transfer_files: Vec<TransferFile> = metas
        .iter()
        .map(|m| TransferFile {
            id: m.id,
            name: m.name.clone(),
            size: m.size,
            done: 0,
            path: String::new(),
            status: "pending".into(),
        })
        .collect();
    let total: u64 = metas
        .iter()
        .fold(0u64, |acc, m| acc.saturating_add(m.size));
    let info = TransferInfo {
        id: transfer_id.clone(),
        direction: "send".into(),
        peer_id: peer_id.clone(),
        peer_name: peer_name.clone(),
        status: "pending".into(),
        total_bytes: total,
        done_bytes: 0,
        speed: 0,
        files: transfer_files,
        error: None,
        started_at: now_ms(),
        finished_at: 0,
        room: opts.room.clone(),
        room_msg_id: opts.room_msg_id.clone(),
    };
    {
        state
            .transfers
            .write()
            .await
            .insert(transfer_id.clone(), info.clone());
    }
    emit_transfer(&state, info).await;

    let cancel = Arc::new(AtomicBool::new(false));
    state
        .cancel
        .write()
        .await
        .insert(transfer_id.clone(), cancel.clone());

    let result = send_loop(
        &state,
        &transfer_id,
        &target_id,
        &root_name,
        &inputs,
        &metas,
        &opts.room,
        &opts.room_msg_id,
        &cancel,
        opts.reliable,
    )
    .await;

    state.cancel.write().await.remove(&transfer_id);
    state.progress.write().await.remove(&transfer_id);

    match result {
        Ok(()) => {
            state::update_transfer(&state, &transfer_id, |t| {
                t.status = "done".into();
                t.done_bytes = t.total_bytes;
                t.speed = 0;
                t.finished_at = now_ms();
                for f in t.files.iter_mut() {
                    f.done = f.size;
                    f.status = "done".into();
                }
            })
            .await;
            Ok(())
        }
        Err(e) => {
            if cancel.load(Ordering::Relaxed) || e.to_string() == "cancelled" {
                state::update_transfer(&state, &transfer_id, |t| {
                    t.status = "cancelled".into();
                    t.error = Some("cancelled".into());
                    t.speed = 0;
                    t.finished_at = now_ms();
                })
                .await;
                Ok(())
            } else {
                fail(&state, &transfer_id, &e.to_string()).await
            }
        }
    }
}

async fn mark_waiting(state: &Arc<AppState>, transfer_id: &str) {
    state::update_transfer(state, transfer_id, |t| {
        t.status = "waiting".into();
        t.error = None;
        t.speed = 0;
    })
    .await;
}

async fn sleep_cancelable(cancel: &Arc<AtomicBool>, dur: Duration) -> bool {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        if cancel.load(Ordering::Relaxed) {
            return true;
        }
        let now = tokio::time::Instant::now();
        if now >= deadline {
            return false;
        }
        let step = (deadline - now).min(Duration::from_millis(100));
        tokio::time::sleep(step).await;
    }
}

fn is_permanent_send_error(msg: &str) -> bool {
    let m = msg.to_ascii_lowercase();
    const PATTERNS: &[&str] = &[
        "cancelled",
        "receiver declined",
        "receiver reported failure",
        "checksum mismatch",
        "incomplete files",
        "cannot read files",
        "no files selected",
        "failed to fill whole buffer",
        "no such file or directory",
        "permission denied",
        "no space left",
        "read-only file system",
        "invalid manifest",
        "bad manifest",
        "bad hello",
        "bad config",
        "refusing to write through symlink",
        "destination exists and is not a file",
        "duplicate destination path",
        "conflicting file and directory",
        "file name too long",
        "too many files",
        "manifest has no files",
        "invalid transfer id",
        "receiver requested",
        "bad chunk",
        "chunk too large",
        "chunk transfer id mismatch",
        "exceeds receiver size limit",
        "manifest too large",
        "frame too large",
    ];
    PATTERNS.iter().any(|p| m.contains(p))
}

#[allow(clippy::too_many_arguments)]
async fn send_loop(
    state: &Arc<AppState>,
    transfer_id: &str,
    target_id: &str,
    root_name: &str,
    inputs: &[net::InputFile],
    metas: &[FileMeta],
    room: &str,
    room_msg_id: &str,
    cancel: &Arc<AtomicBool>,
    reliable: bool,
) -> anyhow::Result<()> {
    let mut attempt = 0u32;
    loop {
        if cancel.load(Ordering::Relaxed) {
            anyhow::bail!("cancelled");
        }
        let peer = {
            let peers = state.peers.read().await;
            peers.get(target_id).cloned()
        };
        let Some(peer) = peer else {
            if reliable {
                mark_waiting(state, transfer_id).await;
                if sleep_cancelable(cancel, Duration::from_millis(500)).await {
                    anyhow::bail!("cancelled");
                }
                continue;
            }
            anyhow::bail!("device not found");
        };
        if peer.endpoint.tcp_port == 0 || peer.addresses.is_empty() {
            if reliable {
                mark_waiting(state, transfer_id).await;
                if sleep_cancelable(cancel, Duration::from_millis(500)).await {
                    anyhow::bail!("cancelled");
                }
                continue;
            }
            anyhow::bail!("no usable address for peer");
        }
        if reliable && !peer.online() {
            mark_waiting(state, transfer_id).await;
            if sleep_cancelable(cancel, Duration::from_millis(500)).await {
                anyhow::bail!("cancelled");
            }
            continue;
        }

        let used_addr: Arc<std::sync::Mutex<Option<SocketAddr>>> =
            Arc::new(std::sync::Mutex::new(None));
        let res = do_send(
            state,
            transfer_id,
            &peer,
            root_name,
            inputs,
            metas,
            room,
            room_msg_id,
            cancel,
            &used_addr,
        )
        .await;
        state.progress.write().await.remove(transfer_id);

        match res {
            Ok(()) => return Ok(()),
            Err(e) => {
                if cancel.load(Ordering::Relaxed) {
                    anyhow::bail!("cancelled");
                }
                let msg = e.to_string();
                let permanent = is_permanent_send_error(&msg);
                if !permanent {
                    if let Some(addr) = used_addr.lock().ok().and_then(|g| *g) {
                        state::mark_addr_failure(state, addr);
                    }
                }
                if permanent {
                    return Err(e);
                }
                attempt = attempt.saturating_add(1);
                // Direct transfers get a few quick failover retries (e.g.
                // switch to another IP of the same peer); room outbox jobs
                // keep waiting until the peer comes back.
                if !reliable && attempt >= 4 {
                    return Err(e);
                }
                mark_waiting(state, transfer_id).await;
                let delay_ms = (500 + (attempt.min(5) as u64) * 500).min(3000);
                if sleep_cancelable(cancel, Duration::from_millis(delay_ms)).await {
                    anyhow::bail!("cancelled");
                }
            }
        }
    }
}

/// Send a text/clipboard message to a peer. Emits a `Text` event for every
/// outcome (including immediate validation/lookup errors) so the UI always
/// records the attempt.
pub async fn send_text(
    state: Arc<AppState>,
    id: String,
    target_id: String,
    text: String,
) -> anyhow::Result<()> {
    let peer = {
        let peers = state.peers.read().await;
        peers.get(&target_id).cloned()
    };
    let peer_id = peer
        .as_ref()
        .map(|p| p.endpoint.device_id.clone())
        .unwrap_or_else(|| target_id.clone());
    let peer_name = peer
        .as_ref()
        .map(|p| p.endpoint.device_name.clone())
        .unwrap_or_else(|| target_id.clone());

    let result = match &peer {
        None => Err(anyhow::anyhow!("device not found")),
        Some(peer) => {
            if text.is_empty() {
                Err(anyhow::anyhow!("empty text"))
            } else if text.len() > MAX_TEXT_BYTES {
                Err(anyhow::anyhow!("text too large"))
            } else {
                do_send_text(&state, &id, peer, &text, "").await
            }
        }
    };

    match result {
        Ok(()) => {
            if let Some(p) = state.peers.write().await.get_mut(&peer_id) {
                p.last_seen = now_ms();
            }
            state::emit(
                &state,
                state::Event::Text {
                    text: TextInfo {
                        id,
                        direction: "send".into(),
                        peer_id,
                        peer_name,
                        status: "sent".into(),
                        text,
                        error: None,
                        at: now_ms(),
                        room: String::new(),
                    },
                },
            );
            Ok(())
        }
        Err(e) => {
            state::emit(
                &state,
                state::Event::Text {
                    text: TextInfo {
                        id,
                        direction: "send".into(),
                        peer_id,
                        peer_name,
                        status: "error".into(),
                        text,
                        error: Some(e.to_string()),
                        at: now_ms(),
                        room: String::new(),
                    },
                },
            );
            Err(e)
        }
    }
}

/// Reliable per-target room text delivery. The job stays in
/// `room_text_outbox.json` until the peer is online and accepts the message,
/// so temporary disconnects and app restarts retry automatically. The receiver
/// deduplicates by message id, making retries idempotent.
pub async fn send_room_text_reliable(
    state: Arc<AppState>,
    id: String,
    room: String,
    text: String,
    target_id: String,
) -> anyhow::Result<()> {
    loop {
        if !state::text_outbox_has(&state, &id, &target_id) {
            return Ok(());
        }
        let peer = {
            let peers = state.peers.read().await;
            peers.get(&target_id).cloned()
        };
        if let Some(p) = peer {
            if p.online() && p.endpoint.room == room {
                if !supports_capability(&p.endpoint.capabilities, CAP_TEXT) {
                    state::text_outbox_remove(&state, &id, &target_id);
                    return Ok(());
                }
                match do_send_text(&state, &id, &p, &text, &room).await {
                    Ok(()) => {
                        state::text_outbox_remove(&state, &id, &target_id);
                        state::emit(
                            &state,
                            state::Event::Text {
                                text: TextInfo {
                                    id,
                                    direction: "send".into(),
                                    peer_id: target_id,
                                    peer_name: p.endpoint.device_name,
                                    status: "sent".into(),
                                    text,
                                    error: None,
                                    at: now_ms(),
                                    room,
                                },
                            },
                        );
                        return Ok(());
                    }
                    Err(e) => {
                        let msg = e.to_string();
                        if msg.contains("does not support text")
                            || msg.contains("too large")
                            || msg.contains("invalid text")
                            || msg.contains("receiver rejected")
                            || msg.contains("room name too long")
                        {
                            state::text_outbox_remove(&state, &id, &target_id);
                            return Err(e);
                        }
                    }
                }
            }
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
}

async fn do_send_text(
    state: &Arc<AppState>,
    id: &str,
    peer: &Peer,
    text: &str,
    room: &str,
) -> anyhow::Result<()> {
    // Text is an optional feature: never send K_TEXT to a baseline-only peer
    // that did not advertise it. Core file transfer remains unaffected.
    if !supports_capability(&peer.endpoint.capabilities, CAP_TEXT) {
        anyhow::bail!("peer does not support text messages");
    }
    let health = state::addr_health_snapshot(state);
    let cands = candidates(peer, &health);
    if cands.is_empty() {
        anyhow::bail!("no usable address for peer");
    }
    let connect_started = Instant::now();
    let control = match connect_any(&cands).await {
        Some(s) => s,
        None => {
            for a in &cands {
                state::mark_addr_failure(state, *a);
            }
            anyhow::bail!("cannot connect to peer");
        }
    };
    let control_addr = control
        .peer_addr()
        .map(net::canonical_socket_addr)
        .unwrap_or(cands[0]);
    state::mark_addr_success(
        state,
        control_addr,
        connect_started.elapsed().as_millis() as u64,
    );
    let hs = perform_handshake(
        state,
        control,
        control_addr,
        None,
        &peer.endpoint.device_id,
    )
    .await?;
    let mut r = hs.r;
    let mut w = hs.w;
    // Text sends have no cancellation flag; this closure only satisfies the
    // shared I/O timeout helper.
    let live = || false;

    io_wait(
        live,
        15,
        write_json(
            &mut w,
            K_TEXT,
            &TextMessage {
                id: id.to_string(),
                text: text.to_string(),
                room: room.to_string(),
            },
        ),
    )
    .await?;

    let (kind, payload) = io_wait(
        live,
        15,
        read_frame_limited(&mut r, MAX_CONTROL_REPLY_FRAME),
    )
    .await?;
    match kind {
        K_DONE => {
            let done = parse_done_payload(&payload)?;
            if !done.ok {
                anyhow::bail!(if done.err.is_empty() {
                    "receiver rejected text".to_string()
                } else {
                    done.err
                });
            }
        }
        K_ERROR => anyhow::bail!(parse_error_payload(&payload)),
        other => anyhow::bail!("unexpected text reply frame {other}"),
    }
    Ok(())
}

/// Broadcast a room history deletion to all currently online room members.
pub async fn send_room_delete(
    state: Arc<AppState>,
    room: String,
    id: String,
    target_ids: Vec<String>,
) -> anyhow::Result<()> {
    let mut set = JoinSet::new();
    for target in target_ids {
        let st = state.clone();
        let room = room.clone();
        let id = id.clone();
        set.spawn(async move {
            let peer = {
                let peers = st.peers.read().await;
                peers.get(&target).cloned()
            };
            match peer {
                Some(p) if p.online() => {
                    // Deletion sync is optional; silently skip peers that do
                    // not advertise support instead of producing failures.
                    if !supports_capability(&p.endpoint.capabilities, CAP_ROOM_DELETE) {
                        return Ok(());
                    }
                    do_send_room_delete(&st, &p, &room, &id).await
                }
                Some(_) => Err(anyhow::anyhow!("device offline")),
                None => Err(anyhow::anyhow!("device not found")),
            }
        });
    }
    while let Some(res) = set.join_next().await {
        if let Ok(Err(e)) = res {
            eprintln!("[shuttle] room delete delivery failed: {e}");
        }
    }
    Ok(())
}

async fn do_send_room_delete(
    state: &Arc<AppState>,
    peer: &Peer,
    room: &str,
    id: &str,
) -> anyhow::Result<()> {
    let health = state::addr_health_snapshot(state);
    let cands = candidates(peer, &health);
    if cands.is_empty() {
        anyhow::bail!("no usable address for peer");
    }
    let connect_started = Instant::now();
    let control = match connect_any(&cands).await {
        Some(s) => s,
        None => {
            for a in &cands {
                state::mark_addr_failure(state, *a);
            }
            anyhow::bail!("cannot connect to peer");
        }
    };
    let control_addr = control
        .peer_addr()
        .map(net::canonical_socket_addr)
        .unwrap_or(cands[0]);
    state::mark_addr_success(
        state,
        control_addr,
        connect_started.elapsed().as_millis() as u64,
    );
    let hs = perform_handshake(
        state,
        control,
        control_addr,
        None,
        &peer.endpoint.device_id,
    )
    .await?;
    let mut r = hs.r;
    let mut w = hs.w;
    let live = || false;

    io_wait(
        live,
        15,
        write_json(
            &mut w,
            K_ROOM_DELETE,
            &RoomDelete {
                room: room.to_string(),
                id: id.to_string(),
            },
        ),
    )
    .await?;

    let (kind, payload) = io_wait(
        live,
        15,
        read_frame_limited(&mut r, MAX_CONTROL_REPLY_FRAME),
    )
    .await?;
    match kind {
        K_DONE => {
            let done = parse_done_payload(&payload)?;
            if !done.ok {
                anyhow::bail!(if done.err.is_empty() {
                    "receiver rejected delete".to_string()
                } else {
                    done.err
                });
            }
        }
        K_ERROR => anyhow::bail!(parse_error_payload(&payload)),
        other => anyhow::bail!("unexpected delete reply frame {other}"),
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn fail_new(
    state: &Arc<AppState>,
    id: &str,
    peer_id: &str,
    peer_name: &str,
    room: &str,
    room_msg_id: &str,
    msg: &str,
) -> anyhow::Result<()> {
    let snapshot = {
        let mut map = state.transfers.write().await;
        let t = map.entry(id.to_string()).or_insert_with(|| TransferInfo {
            id: id.to_string(),
            direction: "send".into(),
            peer_id: peer_id.to_string(),
            peer_name: peer_name.to_string(),
            status: "error".into(),
            total_bytes: 0,
            done_bytes: 0,
            speed: 0,
            files: Vec::new(),
            error: None,
            started_at: now_ms(),
            finished_at: 0,
            room: room.to_string(),
            room_msg_id: room_msg_id.to_string(),
        });
        t.status = "error".into();
        t.error = Some(msg.to_string());
        t.speed = 0;
        t.finished_at = now_ms();
        t.clone()
    };
    emit_transfer(state, snapshot).await;
    state::log(state, "error", format!("send {} failed: {}", id, msg));
    Ok(())
}

async fn fail(state: &Arc<AppState>, id: &str, msg: &str) -> anyhow::Result<()> {
    state::update_transfer(state, id, |t| {
        t.status = "error".into();
        t.error = Some(msg.to_string());
        t.speed = 0;
        t.finished_at = now_ms();
    })
    .await;
    state::log(state, "error", format!("send {} failed: {}", id, msg));
    Ok(())
}

fn validate_ranges(ranges: &[Range], metas: &[FileMeta]) -> anyhow::Result<Vec<Range>> {
    let mut out = Vec::with_capacity(ranges.len());
    let mut seen: HashSet<(u32, u64)> = HashSet::new();
    for rg in ranges {
        let Some(meta) = metas.get(rg.file as usize) else {
            anyhow::bail!("receiver requested unknown file id {}", rg.file);
        };
        if meta.id != rg.file {
            anyhow::bail!("receiver requested mismatched file id {}", rg.file);
        }
        if rg.offset % CHUNK_SIZE != 0 {
            anyhow::bail!("receiver requested misaligned offset {}", rg.offset);
        }
        if rg.offset >= meta.size {
            anyhow::bail!("receiver requested out-of-bounds offset {}", rg.offset);
        }
        let expected = (meta.size - rg.offset).min(CHUNK_SIZE);
        if rg.len != expected {
            anyhow::bail!(
                "receiver requested wrong length {} (expected {})",
                rg.len,
                expected
            );
        }
        if seen.insert((rg.file, rg.offset)) {
            out.push(rg.clone());
        }
    }
    Ok(out)
}

#[allow(clippy::too_many_arguments)]
async fn do_send(
    state: &Arc<AppState>,
    transfer_id: &str,
    peer: &Peer,
    root_name: &str,
    inputs: &[net::InputFile],
    metas: &[FileMeta],
    room: &str,
    room_msg_id: &str,
    cancel: &Arc<AtomicBool>,
    used_addr: &Arc<std::sync::Mutex<Option<SocketAddr>>>,
) -> anyhow::Result<()> {
    let health = state::addr_health_snapshot(state);
    let cands = candidates(peer, &health);
    if cands.is_empty() {
        anyhow::bail!("no usable address for peer");
    }
    let connect_started = Instant::now();
    let control = match connect_any_cancel(&cands, cancel).await? {
        Some(s) => s,
        None => {
            for a in &cands {
                state::mark_addr_failure(state, *a);
            }
            anyhow::bail!("cannot connect to peer");
        }
    };
    let control_addr = control
        .peer_addr()
        .map(net::canonical_socket_addr)
        .unwrap_or(cands[0]);
    if let Ok(mut slot) = used_addr.lock() {
        *slot = Some(control_addr);
    }
    state::mark_addr_success(
        state,
        control_addr,
        connect_started.elapsed().as_millis() as u64,
    );
    let hs = perform_handshake(
        state,
        control,
        control_addr,
        Some(cancel),
        &peer.endpoint.device_id,
    )
    .await?;
    let mut r = hs.r;
    let mut w = hs.w;
    let session_key = hs.master;
    let cancelled = || cancel.load(Ordering::Relaxed);

    let manifest = Manifest {
        transfer_id: transfer_id.to_string(),
        files: metas.to_vec(),
        root_name: root_name.to_string(),
        room: room.to_string(),
        room_msg_id: room_msg_id.to_string(),
    };
    let manifest_payload = serde_json::to_vec(&manifest)?;
    if manifest_payload.len() > MAX_MANIFEST_FRAME {
        anyhow::bail!("manifest too large");
    }
    io_wait(
        cancelled,
        15,
        write_frame(&mut w, K_MANIFEST, &manifest_payload),
    )
    .await?;
    // Receivers may wait up to 120s for the user to approve the transfer.
    let (kind, payload) = io_wait(
        cancelled,
        150,
        read_frame_limited(&mut r, MAX_NEED_FRAME),
    )
    .await?;
    let need: Need = match kind {
        K_NEED => serde_json::from_slice(&payload)?,
        K_ERROR => anyhow::bail!(parse_error_payload(&payload)),
        other => anyhow::bail!("unexpected manifest reply frame {other}"),
    };
    let ranges = validate_ranges(&need.ranges, metas)?;

    // Progress accounting: bytes already present on the receiver count as done.
    let sizes: Vec<u64> = metas.iter().map(|m| m.size).collect();
    let progress = Arc::new(TransferProgress::new(&sizes));
    let mut missing_per_file = vec![0u64; metas.len()];
    for rg in &ranges {
        if let Some(slot) = missing_per_file.get_mut(rg.file as usize) {
            *slot = slot.saturating_add(rg.len);
        }
    }
    let mut initial_total = 0u64;
    for (i, m) in metas.iter().enumerate() {
        let done = m.size.saturating_sub(missing_per_file[i]);
        progress.files[i].store(done, Ordering::Relaxed);
        initial_total = initial_total.saturating_add(done);
    }
    progress.done.store(initial_total, Ordering::Relaxed);
    state
        .progress
        .write()
        .await
        .insert(transfer_id.to_string(), progress.clone());

    state::update_transfer(state, transfer_id, |t| {
        t.status = "active".into();
        t.done_bytes = initial_total;
        for (i, f) in t.files.iter_mut().enumerate() {
            f.done = f.size.saturating_sub(missing_per_file[i]);
            if f.done >= f.size {
                f.status = "done".into();
            } else {
                f.status = "active".into();
            }
        }
    })
    .await;

    let queue: Arc<Mutex<VecDeque<Range>>> =
        Arc::new(Mutex::new(ranges.iter().cloned().collect()));
    let total_ranges = ranges.len();

    // Read the control channel in the background while data connections run:
    // this lets us notice a receiver-side cancel/reject promptly and also
    // preserves the final K_DONE frame after COMPLETE is sent.
    let (ctrl_tx, mut ctrl_rx) = mpsc::channel::<std::io::Result<(u8, Vec<u8>)>>(32);
    let ctrl_task = tokio::spawn(async move {
        loop {
            let res = read_frame_limited(&mut r, MAX_CONTROL_REPLY_FRAME).await;
            let is_err = res.is_err();
            if ctrl_tx.send(res).await.is_err() {
                break;
            }
            if is_err {
                break;
            }
        }
    });

    let result: anyhow::Result<()> = async {
        let stop = Arc::new(AtomicBool::new(false));
        let mut first_err: Option<String> = None;
        let mut ctrl_open = true;

        if total_ranges > 0 {
            let max_conns = state.config.read().await.max_connections.clamp(1, 32) as usize;
            let n = max_conns.min(total_ranges).max(1);
            let mut joinset = JoinSet::new();
            for index in 0..n {
                let transfer_id = transfer_id.to_string();
                let cancel = cancel.clone();
                let stop = stop.clone();
                let queue = queue.clone();
                let progress = progress.clone();
                let inputs: Arc<Vec<PathBuf>> =
                    Arc::new(inputs.iter().map(|f| f.path.clone()).collect());
                joinset.spawn(async move {
                    worker(
                        transfer_id,
                        index as u32,
                        control_addr,
                        cancel,
                        stop,
                        queue,
                        progress,
                        inputs,
                        session_key,
                    )
                    .await
                });
            }

            while !joinset.is_empty() {
                tokio::select! {
                    joined = joinset.join_next() => {
                        match joined {
                            Some(Ok(Ok(()))) => {}
                            Some(Ok(Err(e))) => {
                                state::log(state, "error", format!("data worker failed: {e:#}"));
                                if first_err.is_none() {
                                    first_err = Some(format!("{e:#}"));
                                }
                                stop.store(true, Ordering::Relaxed);
                            }
                            Some(Err(e)) => {
                                state::log(state, "error", format!("data worker panicked: {e}"));
                                if first_err.is_none() {
                                    first_err = Some(e.to_string());
                                }
                                stop.store(true, Ordering::Relaxed);
                            }
                            None => {}
                        }
                    }
                    frame = ctrl_rx.recv(), if ctrl_open => {
                        match frame {
                            Some(Ok((kind, payload))) => {
                                if kind == K_CANCEL {
                                    // Receiver cancelled; reflect it as a local
                                    // cancellation so the status becomes cancelled.
                                    cancel.store(true, Ordering::Relaxed);
                                    stop.store(true, Ordering::Relaxed);
                                } else if kind == K_ERROR {
                                    if first_err.is_none() {
                                        first_err = Some(parse_error_payload(&payload));
                                    }
                                    stop.store(true, Ordering::Relaxed);
                                }
                            }
                            Some(Err(e)) => {
                                ctrl_open = false;
                                if first_err.is_none() {
                                    first_err = Some(format!("connection lost: {e}"));
                                }
                                stop.store(true, Ordering::Relaxed);
                            }
                            None => {
                                ctrl_open = false;
                                if first_err.is_none() && !cancel.load(Ordering::Relaxed) {
                                    first_err = Some("connection lost".into());
                                }
                                stop.store(true, Ordering::Relaxed);
                            }
                        }
                    }
                }
            }
        }

        if first_err.is_some() {
            // Drain any already-queued control frames (a receiver-side cancel
            // may have raced ahead of the data connection errors).
            while let Ok(frame) = ctrl_rx.try_recv() {
                if let Ok((K_CANCEL, _)) = frame {
                    cancel.store(true, Ordering::Relaxed);
                    break;
                }
            }
            if !cancel.load(Ordering::Relaxed) {
                let deadline = tokio::time::Instant::now() + Duration::from_millis(500);
                while let Ok(Some(res)) =
                    tokio::time::timeout_at(deadline, ctrl_rx.recv()).await
                {
                    if let Ok((K_CANCEL, _)) = res {
                        cancel.store(true, Ordering::Relaxed);
                        break;
                    }
                }
            }
        }
        if let Some(e) = first_err {
            if cancel.load(Ordering::Relaxed) {
                let _ = tokio::time::timeout(
                    Duration::from_secs(2),
                    write_json(&mut w, K_CANCEL, &serde_json::json!({})),
                )
                .await;
                anyhow::bail!("cancelled");
            }
            let _ = tokio::time::timeout(
                Duration::from_secs(2),
                write_json(&mut w, K_CANCEL, &serde_json::json!({})),
            )
            .await;
            anyhow::bail!(e);
        }
        if cancel.load(Ordering::Relaxed) {
            let _ = tokio::time::timeout(
                Duration::from_secs(2),
                write_json(&mut w, K_CANCEL, &serde_json::json!({})),
            )
            .await;
            anyhow::bail!("cancelled");
        }

        io_wait(
            cancelled,
            15,
            write_json(
                &mut w,
                K_COMPLETE,
                &Complete {
                    transfer_id: transfer_id.to_string(),
                },
            ),
        )
        .await?;

        expect_done(&mut ctrl_rx, 60, cancel).await?;

        // Mark the peer lively on success.
        if let Some(p) = state.peers.write().await.get_mut(&peer.endpoint.device_id) {
            p.last_seen = now_ms();
        }
        Ok(())
    }
    .await;

    ctrl_task.abort();
    result
}

async fn expect_done(
    ctrl_rx: &mut mpsc::Receiver<std::io::Result<(u8, Vec<u8>)>>,
    secs: u64,
    cancel: &AtomicBool,
) -> anyhow::Result<()> {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(secs);
    loop {
        let now = tokio::time::Instant::now();
        if now >= deadline {
            anyhow::bail!("timed out waiting for receiver");
        }
        let frame = match tokio::time::timeout(deadline - now, ctrl_rx.recv()).await {
            Err(_) => anyhow::bail!("timed out waiting for receiver"),
            Ok(None) => anyhow::bail!("connection lost while waiting for receiver"),
            Ok(Some(Err(e))) => anyhow::bail!("connection lost while waiting for receiver: {e}"),
            Ok(Some(Ok(frame))) => frame,
        };
        match frame {
            (K_DONE, payload) => {
                let done = parse_done_payload(&payload)?;
                if !done.ok {
                    anyhow::bail!(if done.err.is_empty() {
                        "receiver reported failure".to_string()
                    } else {
                        done.err
                    });
                }
                return Ok(());
            }
            (K_ERROR, payload) => anyhow::bail!(parse_error_payload(&payload)),
            (K_CANCEL, _) => {
                cancel.store(true, Ordering::Relaxed);
                anyhow::bail!("cancelled");
            }
            _ => continue,
        }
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

#[allow(clippy::too_many_arguments)]
async fn worker(
    transfer_id: String,
    index: u32,
    addr: SocketAddr,
    cancel: Arc<AtomicBool>,
    stop: Arc<AtomicBool>,
    queue: Arc<Mutex<VecDeque<Range>>>,
    progress: Arc<TransferProgress>,
    inputs: Arc<Vec<PathBuf>>,
    session_key: Option<[u8; 32]>,
) -> anyhow::Result<()> {
    let aborted = || cancel.load(Ordering::Relaxed) || stop.load(Ordering::Relaxed);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(4);
    let connect_fut = TcpStream::connect(addr);
    tokio::pin!(connect_fut);
    let stream = loop {
        if aborted() {
            anyhow::bail!("cancelled");
        }
        let now = tokio::time::Instant::now();
        if now >= deadline {
            anyhow::bail!("connect timeout");
        }
        let step = (deadline - now).min(Duration::from_millis(100));
        tokio::select! {
            res = &mut connect_fut => {
                let s = res.map_err(|e| anyhow::anyhow!("connect failed: {e}"))?;
                net::configure_tcp(&s);
                break s;
            }
            _ = tokio::time::sleep(step) => {}
        }
    };
    // K_DATA_HELLO is read before decryption starts so the server can locate
    // the active transfer and derive the same per-connection key.
    let mut stream = stream;
    io_wait(
        aborted,
        15,
        write_json(
            &mut stream,
            K_DATA_HELLO,
            &DataHello {
                transfer_id: transfer_id.clone(),
                index,
            },
        ),
    )
    .await?;
    let (br, bw) = crate::crypto::boxed_halves(
        stream,
        session_key.as_ref(),
        &format!("data-{index}"),
        true,
    );
    let mut r = tokio::io::BufReader::new(br);
    let mut w = tokio::io::BufWriter::new(bw);

    let mut handles: HashMap<u32, tokio::fs::File> = HashMap::new();
    let mut buf: Vec<u8> = Vec::new();

    loop {
        if aborted() {
            break;
        }
        let range = {
            let mut q = queue.lock().await;
            q.pop_front()
        };
        let Some(range) = range else { break };

        let mut attempts = 0;
        loop {
            if aborted() {
                return Ok(());
            }
            let path = inputs
                .get(range.file as usize)
                .cloned()
                .ok_or_else(|| anyhow::anyhow!("bad file id"))?;
            let file = match handles.entry(range.file) {
                std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                std::collections::hash_map::Entry::Vacant(e) => {
                    let f = tokio::fs::File::open(&path).await?;
                    e.insert(f)
                }
            };
            io_wait(
                aborted,
                30,
                file.seek(std::io::SeekFrom::Start(range.offset)),
            )
            .await?;
            buf.resize(range.len as usize, 0);
            io_wait(aborted, 60, file.read_exact(&mut buf)).await?;
            let hash = net::hash_bytes(&buf);

            io_wait(
                aborted,
                30,
                write_json(
                    &mut w,
                    K_CHUNK,
                    &ChunkHead {
                        transfer_id: transfer_id.clone(),
                        file: range.file,
                        offset: range.offset,
                        len: range.len,
                        hash,
                    },
                ),
            )
            .await?;
            io_wait(aborted, 30, w.write_all(&buf)).await?;
            io_wait(aborted, 15, w.flush()).await?;

            let (kind, payload) = io_wait(
                aborted,
                30,
                read_frame_limited(&mut r, MAX_CONTROL_REPLY_FRAME),
            )
            .await?;
            let ack: ChunkAck = match kind {
                K_CHUNK_ACK => serde_json::from_slice(&payload)?,
                K_ERROR => anyhow::bail!("receiver error: {}", parse_error_payload(&payload)),
                other => anyhow::bail!("unexpected chunk reply frame {other}"),
            };
            if ack.ok {
                progress.done.fetch_add(range.len, Ordering::Relaxed);
                if let Some(a) = progress.files.get(range.file as usize) {
                    a.fetch_add(range.len, Ordering::Relaxed);
                }
                break;
            }
            attempts += 1;
            if attempts >= 4 {
                anyhow::bail!("chunk rejected repeatedly: {}", ack.err);
            }
        }
    }

    // Flush and let the stream drop so the receiver sees EOF on this channel.
    let _ = w.flush().await;
    Ok(())
}

#[allow(dead_code)]
pub fn next_id() -> String {
    new_id()
}


#[cfg(test)]
mod tests {
    use super::*;

    fn peer_with(addresses: &[&str]) -> Peer {
        Peer {
            endpoint: Endpoint {
                device_id: "p".into(),
                device_name: "Peer".into(),
                platform: "linux".into(),
                version: VERSION,
                tcp_port: 53319,
                discovery_port: 53318,
                room: "shuttle".into(),
                capabilities: vec![],
                addresses: vec![],
                pub_key: String::new(),
            },
            addresses: addresses.iter().map(|s| s.to_string()).collect(),
            last_seen: 0,
            seen_count: 1,
        }
    }

    #[test]
    fn candidates_try_every_host_address_including_scoped_ipv6() {
        let peer = peer_with(&[
            "192.168.1.5",
            "10.0.0.5",
            "192.168.1.5",
            "fe80::1%7",
            "bad",
            "",
        ]);
        let c = candidates(&peer, &HashMap::new());
        assert_eq!(c.len(), 3);
        assert!(c.contains(&SocketAddr::from(([192, 168, 1, 5], 53319))));
        assert!(c.contains(&SocketAddr::from(([10, 0, 0, 5], 53319))));
        assert!(c.iter().any(|a| matches!(a, SocketAddr::V6(v6) if v6.scope_id() == 7)));
    }

    #[test]
    fn candidates_are_empty_for_zero_port_or_no_valid_address() {
        let mut peer = peer_with(&["192.168.1.5"]);
        peer.endpoint.tcp_port = 0;
        assert!(candidates(&peer, &HashMap::new()).is_empty());
        let peer = peer_with(&["224.0.0.1", "not-an-ip"]);
        assert!(candidates(&peer, &HashMap::new()).is_empty());
    }

    #[test]
    fn recently_failed_address_is_demoted_for_failover() {
        let peer = peer_with(&["192.168.1.5", "10.0.0.5"]);
        let a = SocketAddr::from(([192, 168, 1, 5], 53319));
        let b = SocketAddr::from(([10, 0, 0, 5], 53319));
        let mut health = HashMap::new();
        health.insert(
            state::addr_health_key(a),
            state::AddrHealth {
                last_failure: crate::state::now_ms(),
                fail_count: 1,
                ..Default::default()
            },
        );
        let c = candidates(&peer, &health);
        assert_eq!(c, vec![b]);
        // Once the address succeeds again it comes back into rotation.
        health.insert(
            state::addr_health_key(a),
            state::AddrHealth {
                last_success: crate::state::now_ms(),
                ..Default::default()
            },
        );
        let c = candidates(&peer, &health);
        assert_eq!(c.len(), 2);
        assert_eq!(c[0], a);
    }
}
