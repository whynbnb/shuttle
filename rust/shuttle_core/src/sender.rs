use std::collections::{HashMap, VecDeque};
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::Mutex;

use crate::net;
use crate::protocol::*;
use crate::state::{
    self, emit_transfer, new_id, now_ms, AppState, Peer, TextInfo, TransferFile, TransferInfo,
    TransferProgress,
};
use crate::wire::{read_json, write_json};

fn candidates(peer: &Peer) -> Vec<SocketAddr> {
    let mut v4 = Vec::new();
    let mut v6 = Vec::new();
    for a in &peer.addresses {
        let Ok(ip) = a.parse::<IpAddr>() else { continue };
        if ip.is_unspecified() {
            continue;
        }
        match ip {
            IpAddr::V4(_) => v4.push(SocketAddr::new(ip, peer.endpoint.tcp_port)),
            IpAddr::V6(v6ip) => {
                if v6ip.is_unicast_link_local() {
                    continue;
                }
                v6.push(SocketAddr::new(ip, peer.endpoint.tcp_port));
            }
        }
    }
    v4.extend(v6);
    v4
}

async fn connect_any(cands: &[SocketAddr]) -> Option<TcpStream> {
    for a in cands {
        match tokio::time::timeout(Duration::from_secs(4), TcpStream::connect(a)).await {
            Ok(Ok(s)) => {
                let _ = s.set_nodelay(true);
                return Some(s);
            }
            Ok(Err(e)) => eprintln!("[shuttle] connect {a} failed: {e}"),
            Err(_) => eprintln!("[shuttle] connect {a} timed out"),
        }
    }
    None
}

pub async fn send_files(
    state: Arc<AppState>,
    transfer_id: String,
    target_id: String,
    paths: Vec<String>,
) -> anyhow::Result<()> {
    let peer = {
        let peers = state.peers.read().await;
        peers.get(&target_id).cloned()
    };
    let Some(peer) = peer else {
        return fail(&state, &transfer_id, "device not found").await;
    };

    let (inputs, root_name) = match net::collect_inputs(&paths) {
        Ok(x) => x,
        Err(e) => return fail(&state, &transfer_id, &format!("cannot read files: {}", e)).await,
    };
    if inputs.is_empty() {
        return fail(&state, &transfer_id, "no files selected").await;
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
    let total: u64 = metas.iter().map(|m| m.size).sum();
    let info = TransferInfo {
        id: transfer_id.clone(),
        direction: "send".into(),
        peer_id: peer.endpoint.device_id.clone(),
        peer_name: peer.endpoint.device_name.clone(),
        status: "pending".into(),
        total_bytes: total,
        done_bytes: 0,
        speed: 0,
        files: transfer_files,
        error: None,
        started_at: now_ms(),
        finished_at: 0,
    };
    {
        state.transfers.write().await.insert(transfer_id.clone(), info.clone());
    }
    emit_transfer(&state, info).await;

    let cancel = Arc::new(AtomicBool::new(false));
    state.cancel.write().await.insert(transfer_id.clone(), cancel.clone());

    let result = do_send(
        &state,
        &transfer_id,
        &peer,
        &root_name,
        &inputs,
        &metas,
        &cancel,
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
            if cancel.load(Ordering::Relaxed) {
                state::update_transfer(&state, &transfer_id, |t| {
                    t.status = "cancelled".into();
                    t.error = Some("cancelled".into());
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

/// Send a text/clipboard message to a peer. Emits a `Text` event for both
/// success and failure so the UI can keep a history.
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
    let Some(peer) = peer else {
        anyhow::bail!("device not found");
    };

    let result = if text.is_empty() {
        Err(anyhow::anyhow!("empty text"))
    } else if text.len() > MAX_TEXT_BYTES {
        Err(anyhow::anyhow!("text too large"))
    } else {
        do_send_text(&state, &id, &peer, &text).await
    };

    match result {
        Ok(()) => {
            if let Some(p) = state.peers.write().await.get_mut(&peer.endpoint.device_id) {
                p.last_seen = now_ms();
            }
            state::emit(
                &state,
                state::Event::Text {
                    text: TextInfo {
                        id,
                        direction: "send".into(),
                        peer_id: peer.endpoint.device_id.clone(),
                        peer_name: peer.endpoint.device_name.clone(),
                        status: "sent".into(),
                        text,
                        error: None,
                        at: now_ms(),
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
                        peer_id: peer.endpoint.device_id.clone(),
                        peer_name: peer.endpoint.device_name.clone(),
                        status: "error".into(),
                        text,
                        error: Some(e.to_string()),
                        at: now_ms(),
                    },
                },
            );
            Err(e)
        }
    }
}

async fn do_send_text(
    state: &Arc<AppState>,
    id: &str,
    peer: &Peer,
    text: &str,
) -> anyhow::Result<()> {
    let cands = candidates(peer);
    if cands.is_empty() {
        anyhow::bail!("no usable address for peer");
    }
    let control = connect_any(&cands)
        .await
        .ok_or_else(|| anyhow::anyhow!("cannot connect to peer"))?;
    let (r, w) = control.into_split();
    let mut r = tokio::io::BufReader::new(r);
    let mut w = tokio::io::BufWriter::new(w);

    write_json(&mut w, K_HELLO, &our_endpoint(state).await).await?;
    let (_k, _ack): (u8, Endpoint) = read_json(&mut r).await?;
    write_json(
        &mut w,
        K_TEXT,
        &TextMessage {
            id: id.to_string(),
            text: text.to_string(),
        },
    )
    .await?;
    let (_k, done): (u8, Done) = read_json(&mut r).await?;
    if !done.ok {
        anyhow::bail!(if done.err.is_empty() {
            "receiver rejected text".to_string()
        } else {
            done.err
        });
    }
    Ok(())
}

async fn fail(state: &Arc<AppState>, id: &str, msg: &str) -> anyhow::Result<()> {
    state::update_transfer(state, id, |t| {
        t.status = "error".into();
        t.error = Some(msg.to_string());
        t.finished_at = now_ms();
    })
    .await;
    state::log(state, "error", format!("send {} failed: {}", id, msg));
    Ok(())
}

async fn do_send(
    state: &Arc<AppState>,
    transfer_id: &str,
    peer: &Peer,
    root_name: &str,
    inputs: &[net::InputFile],
    metas: &[FileMeta],
    cancel: &Arc<AtomicBool>,
) -> anyhow::Result<()> {
    let cands = candidates(peer);
    if cands.is_empty() {
        anyhow::bail!("no usable address for peer");
    }
    let control = connect_any(&cands)
        .await
        .ok_or_else(|| anyhow::anyhow!("cannot connect to peer"))?;
    let (r, w) = control.into_split();
    let mut r = tokio::io::BufReader::new(r);
    let mut w = tokio::io::BufWriter::new(w);

    let our_ep = our_endpoint(state).await;
    write_json(&mut w, K_HELLO, &our_ep).await?;
    let (_k, _ack): (u8, Endpoint) = read_json(&mut r).await?;

    let manifest = Manifest {
        transfer_id: transfer_id.to_string(),
        files: metas.to_vec(),
        root_name: root_name.to_string(),
    };
    write_json(&mut w, K_MANIFEST, &manifest).await?;
    let (_k, need): (u8, Need) = read_json(&mut r).await?;

    // Progress accounting: bytes already present on the receiver count as done.
    let sizes: Vec<u64> = metas.iter().map(|m| m.size).collect();
    let progress = Arc::new(TransferProgress::new(&sizes));
    let mut missing_per_file = vec![0u64; metas.len()];
    for rg in &need.ranges {
        if let Some(slot) = missing_per_file.get_mut(rg.file as usize) {
            *slot += rg.len;
        }
    }
    let mut initial_total = 0u64;
    for (i, m) in metas.iter().enumerate() {
        let done = m.size.saturating_sub(missing_per_file[i]);
        progress.files[i].store(done, Ordering::Relaxed);
        initial_total += done;
    }
    progress.done.store(initial_total, Ordering::Relaxed);
    state.progress.write().await.insert(transfer_id.to_string(), progress.clone());

    state::update_transfer(state, transfer_id, |t| {
        t.status = "active".into();
        for (i, f) in t.files.iter_mut().enumerate() {
            f.done = f.size.saturating_sub(missing_per_file[i]);
            if f.done >= f.size && f.size > 0 {
                f.status = "done".into();
            } else {
                f.status = "active".into();
            }
        }
    })
    .await;

    let queue: Arc<Mutex<VecDeque<Range>>> = Arc::new(Mutex::new(need.ranges.iter().cloned().collect()));
    let total_ranges = need.ranges.len();

    let stop = Arc::new(AtomicBool::new(false));

    if total_ranges > 0 {
        let max_conns = state.config.read().await.max_connections.clamp(1, 32) as usize;
        let n = max_conns.min(total_ranges).max(1);
        let addr = cands[0];
        let mut joinset = tokio::task::JoinSet::new();
        for index in 0..n {
            let state = state.clone();
            let transfer_id = transfer_id.to_string();
            let cancel = cancel.clone();
            let stop = stop.clone();
            let queue = queue.clone();
            let progress = progress.clone();
            let inputs: Arc<Vec<PathBuf>> = Arc::new(inputs.iter().map(|f| f.path.clone()).collect());
            joinset.spawn(async move {
                worker(
                    state,
                    transfer_id,
                    index as u32,
                    addr,
                    cancel,
                    stop,
                    queue,
                    progress,
                    inputs,
                )
                .await
            });
        }
        let mut first_err: Option<String> = None;
        while let Some(joined) = joinset.join_next().await {
            match joined {
                Ok(Ok(())) => {}
                Ok(Err(e)) => {
                    state::log(state, "error", format!("data worker failed: {e:#}"));
                    if first_err.is_none() {
                        first_err = Some(format!("{e:#}"));
                    }
                    stop.store(true, Ordering::Relaxed);
                }
                Err(e) => {
                    state::log(state, "error", format!("data worker panicked: {e}"));
                    if first_err.is_none() {
                        first_err = Some(e.to_string());
                    }
                    stop.store(true, Ordering::Relaxed);
                }
            }
        }
        if let Some(e) = first_err {
            let _ = write_json(&mut w, K_CANCEL, &serde_json::json!({})).await;
            anyhow::bail!(e);
        }
    }

    if cancel.load(Ordering::Relaxed) {
        let _ = write_json(&mut w, K_CANCEL, &serde_json::json!({})).await;
        anyhow::bail!("cancelled");
    }

    write_json(&mut w, K_COMPLETE, &Complete { transfer_id: transfer_id.to_string() }).await?;
    let (_k, done): (u8, Done) = read_json(&mut r).await?;
    if !done.ok {
        anyhow::bail!(if done.err.is_empty() { "receiver reported failure".into() } else { done.err });
    }

    // Mark the peer lively on success.
    if let Some(p) = state.peers.write().await.get_mut(&peer.endpoint.device_id) {
        p.last_seen = now_ms();
    }
    Ok(())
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

#[allow(clippy::too_many_arguments)]
async fn worker(
    _state: Arc<AppState>,
    transfer_id: String,
    index: u32,
    addr: SocketAddr,
    cancel: Arc<AtomicBool>,
    stop: Arc<AtomicBool>,
    queue: Arc<Mutex<VecDeque<Range>>>,
    progress: Arc<TransferProgress>,
    inputs: Arc<Vec<PathBuf>>,
) -> anyhow::Result<()> {
    let stream = tokio::time::timeout(Duration::from_secs(4), TcpStream::connect(addr))
        .await
        .map_err(|_| anyhow::anyhow!("connect timeout"))?
        .map_err(|e| anyhow::anyhow!("connect failed: {}", e))?;
    let _ = stream.set_nodelay(true);
    let (r, w) = stream.into_split();
    let mut r = tokio::io::BufReader::new(r);
    let mut w = tokio::io::BufWriter::new(w);

    write_json(
        &mut w,
        K_DATA_HELLO,
        &DataHello {
            transfer_id: transfer_id.clone(),
            index,
        },
    )
    .await?;

    let mut handles: HashMap<u32, tokio::fs::File> = HashMap::new();
    let mut buf: Vec<u8> = Vec::new();

    loop {
        if cancel.load(Ordering::Relaxed) || stop.load(Ordering::Relaxed) {
            break;
        }
        let range = {
            let mut q = queue.lock().await;
            q.pop_front()
        };
        let Some(range) = range else { break };

        let mut attempts = 0;
        let mut current = range;
        loop {
            if cancel.load(Ordering::Relaxed) || stop.load(Ordering::Relaxed) {
                return Ok(());
            }
            let path = inputs
                .get(current.file as usize)
                .cloned()
                .ok_or_else(|| anyhow::anyhow!("bad file id"))?;
            let file = match handles.entry(current.file) {
                std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                std::collections::hash_map::Entry::Vacant(e) => {
                    let f = tokio::fs::File::open(&path).await?;
                    e.insert(f)
                }
            };
            file.seek(std::io::SeekFrom::Start(current.offset)).await?;
            buf.resize(current.len as usize, 0);
            file.read_exact(&mut buf).await?;
            let hash = net::hash_bytes(&buf);

            write_json(
                &mut w,
                K_CHUNK,
                &ChunkHead {
                    transfer_id: transfer_id.clone(),
                    file: current.file,
                    offset: current.offset,
                    len: current.len,
                    hash,
                },
            )
            .await?;
            w.write_all(&buf).await?;
            w.flush().await?;

            let (_k, ack): (u8, ChunkAck) = read_json(&mut r).await?;
            if ack.ok {
                progress.done.fetch_add(current.len, Ordering::Relaxed);
                if let Some(a) = progress.files.get(current.file as usize) {
                    a.fetch_add(current.len, Ordering::Relaxed);
                }
                break;
            }
            attempts += 1;
            if attempts >= 4 {
                anyhow::bail!("chunk rejected repeatedly: {}", ack.err);
            }
            if !ack.err.is_empty() {
                // keep the range for retry as-is
                current = Range {
                    file: current.file,
                    offset: current.offset,
                    len: current.len,
                };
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
