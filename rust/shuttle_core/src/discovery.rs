use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::net::UdpSocket;
use tokio::task::JoinSet;

use crate::net;
use crate::protocol::{self, Announce, Endpoint, VERSION};
use crate::state::{self, emit_peers, upsert_peer, AppState, MULTICAST_V4, MULTICAST_V6};

#[derive(Serialize, Deserialize, Clone, Debug)]
struct KnownPeer {
    id: String,
    name: String,
    platform: String,
    tcp_port: u16,
    #[serde(default = "crate::protocol::default_discovery_port")]
    discovery_port: u16,
    addresses: Vec<String>,
    #[serde(default = "crate::protocol::default_room")]
    room: String,
    #[serde(default)]
    capabilities: Vec<String>,
}

fn known_path(data_dir: &std::path::Path) -> std::path::PathBuf {
    data_dir.join("peers.json")
}

fn load_known(data_dir: &std::path::Path) -> Vec<KnownPeer> {
    std::fs::read_to_string(known_path(data_dir))
        .ok()
        .and_then(|s| serde_json::from_str::<Vec<KnownPeer>>(&s).ok())
        .unwrap_or_default()
}

fn save_known(data_dir: &std::path::Path, peers: &[KnownPeer]) {
    let p = known_path(data_dir);
    if let Some(dir) = p.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    if let Ok(s) = serde_json::to_string(peers) {
        let _ = std::fs::write(p, s);
    }
}

fn known_to_addrs(known: &[KnownPeer]) -> Vec<(Ipv4Addr, u16)> {
    known
        .iter()
        .flat_map(|k| {
            let dp = if k.discovery_port == 0 {
                crate::state::DISCOVERY_PORT
            } else {
                k.discovery_port
            };
            k.addresses
                .iter()
                .filter_map(move |a| a.parse::<Ipv4Addr>().ok().map(|ip| (ip, dp)))
        })
        .collect()
}

fn announce_packet(ep: &Endpoint, reply: bool) -> Vec<u8> {
    let a = Announce {
        t: "announce".into(),
        v: VERSION,
        id: ep.device_id.clone(),
        name: ep.device_name.clone(),
        platform: ep.platform.clone(),
        tcp_port: ep.tcp_port,
        discovery_port: ep.discovery_port,
        reply,
        room: ep.room.clone(),
        capabilities: ep.capabilities.clone(),
    };
    serde_json::to_vec(&a).unwrap_or_default()
}

async fn endpoint_of(state: &Arc<AppState>) -> Endpoint {
    let cfg = state.config.read().await;
    Endpoint {
        device_id: state.device_id.clone(),
        device_name: cfg.device_name.clone(),
        platform: cfg.platform.clone(),
        version: VERSION,
        tcp_port: cfg.tcp_port,
        discovery_port: cfg.discovery_port,
        room: cfg.room.clone(),
        capabilities: protocol::our_capabilities(),
    }
}

pub async fn start(state: Arc<AppState>, tasks: &mut JoinSet<()>) -> anyhow::Result<()> {
    let port = state.config.read().await.discovery_port;

    let v4 = Arc::new(net::bind_v4_udp(port)?);
    let v6 = net::bind_v6_udp(port).ok().map(Arc::new);

    // Join multicast groups on every usable interface so we *receive* on all NICs.
    for iface in net::interfaces() {
        if let IpAddr::V4(ip) = iface.ip {
            let _ = net::join_v4(&v4, Ipv4Addr::from(MULTICAST_V4), ip);
        }
        if let (Some(s), IpAddr::V6(_)) = (&v6, iface.ip) {
            if let Ok(group) = MULTICAST_V6.parse::<Ipv6Addr>() {
                let _ = net::join_v6(s, group, iface.index);
            }
        }
    }

    let data_dir = state.config.read().await.data_path();
    let known = load_known(&data_dir);

    {
        let state = state.clone();
        let v4 = v4.clone();
        tasks.spawn(async move { recv_loop_v4(state, v4).await });
    }
    if let Some(v6) = v6.clone() {
        let state = state.clone();
        tasks.spawn(async move { recv_loop_v6(state, v6).await });
    }

    {
        let state = state.clone();
        tasks.spawn(async move { announcer(state, v4, v6, known).await });
    }
    tasks.spawn(async move { expire_loop(state).await });
    Ok(())
}

async fn recv_loop_v4(state: Arc<AppState>, sock: Arc<UdpSocket>) {
    let mut buf = vec![0u8; 8192];
    loop {
        match sock.recv_from(&mut buf).await {
            Ok((n, src)) => {
                handle_packet(&state, &buf[..n], src, &sock).await;
            }
            Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
        }
    }
}

async fn recv_loop_v6(state: Arc<AppState>, sock: Arc<UdpSocket>) {
    let mut buf = vec![0u8; 8192];
    loop {
        match sock.recv_from(&mut buf).await {
            Ok((n, src)) => {
                handle_packet(&state, &buf[..n], src, &sock).await;
            }
            Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
        }
    }
}

async fn handle_packet(state: &Arc<AppState>, data: &[u8], src: SocketAddr, sock: &Arc<UdpSocket>) {
    let Ok(a) = serde_json::from_slice::<Announce>(data) else {
        return;
    };
    if a.t != "announce" && a.t != "probe" {
        return;
    }
    if a.id == state.device_id || a.id.is_empty() {
        return;
    }
    let ep = Endpoint {
        device_id: a.id.clone(),
        device_name: if a.name.trim().is_empty() {
            "Unknown".into()
        } else {
            a.name.clone()
        },
        platform: a.platform.clone(),
        version: a.v,
        tcp_port: a.tcp_port,
        discovery_port: a.discovery_port,
        room: if a.room.trim().is_empty() {
            protocol::default_room()
        } else {
            a.room.clone()
        },
        capabilities: protocol::sanitize_capabilities(&a.capabilities),
    };
    let addr = src.ip().to_canonical().to_string();
    if upsert_peer(state, ep.clone(), addr).await {
        emit_peers(state).await;
    }

    // ---- Bidirectional guarantee ----
    // Whenever we hear an unsolicited announce/probe, answer with a *unicast*
    // announce straight back at the sender. Even if the network drops incoming
    // multicast/broadcast in one direction (the classic LocalSend symptom of
    // "A sees B but B cannot see A"), this unicast reply makes the sender learn
    // about us as long as exactly one direction works.
    if !a.reply {
        let reply = announce_packet(&endpoint_of(state).await, true);
        let _ = sock.send_to(&reply, src).await;
    }
}

async fn announcer(
    state: Arc<AppState>,
    v4: Arc<UdpSocket>,
    v6: Option<Arc<UdpSocket>>,
    known: Vec<KnownPeer>,
) {
    let mut tick: u64 = 0;
    let mut known_list = known;
    let mut known_addrs: Vec<(Ipv4Addr, u16)> = known_to_addrs(&known_list);

    loop {
        let cfg = state.config.read().await.clone();
        let port = cfg.discovery_port;
        let ep = Endpoint {
            device_id: state.device_id.clone(),
            device_name: cfg.device_name.clone(),
            platform: cfg.platform.clone(),
            version: VERSION,
            tcp_port: cfg.tcp_port,
            discovery_port: cfg.discovery_port,
            room: cfg.room.clone(),
            capabilities: protocol::our_capabilities(),
        };
        let pkt = announce_packet(&ep, false);

        // ---- IPv4: multicast + global broadcast + per-interface broadcast ----
        for iface in net::interfaces() {
            if let IpAddr::V4(ip) = iface.ip {
                net::set_mcast_if_v4(&v4, ip);
                let _ = v4
                    .send_to(&pkt, net::v4_socket_addr(Ipv4Addr::from(MULTICAST_V4), port))
                    .await;
                let _ = v4
                    .send_to(&pkt, SocketAddr::from((Ipv4Addr::BROADCAST, port)))
                    .await;
                if let Some(b) = iface.broadcast {
                    let _ = v4.send_to(&pkt, net::v4_socket_addr(b, port)).await;
                }
            }
        }

        // ---- Fast retry at startup + known-peer unicast probes ----
        // Probe each remembered peer on *its own* discovery port, so peers using
        // custom ports (or a second instance on the same host) still link up.
        for (ip, dport) in &known_addrs {
            let _ = v4.send_to(&pkt, net::v4_socket_addr(*ip, *dport)).await;
        }

        // ---- IPv6: all-nodes and our multicast group on each interface ----
        if let Some(s) = &v6 {
            for iface in net::interfaces() {
                if let IpAddr::V6(_) = iface.ip {
                    net::set_mcast_if_v6(s, iface.index);
                    let _ = s
                        .send_to(
                            &pkt,
                            net::v6_socket_addr(Ipv6Addr::from([0xff, 2, 0, 0, 0, 0, 0, 1]), port, iface.index),
                        )
                        .await;
                    if let Ok(group) = MULTICAST_V6.parse::<Ipv6Addr>() {
                        let _ = s
                            .send_to(&pkt, net::v6_socket_addr(group, port, iface.index))
                            .await;
                    }
                }
            }
        }

        // Merge live peers into the remembered list instead of replacing it:
        // an initial empty live table must never wipe persisted peers, and
        // offline peers stay probe-able so they can reconnect after a restart.
        if tick == 0 || tick % 6 == 0 {
            let peers = state.peers.read().await;
            for p in peers.values() {
                let kp = KnownPeer {
                    id: p.endpoint.device_id.clone(),
                    name: p.endpoint.device_name.clone(),
                    platform: p.endpoint.platform.clone(),
                    tcp_port: p.endpoint.tcp_port,
                    discovery_port: p.endpoint.discovery_port,
                    addresses: p.addresses.clone(),
                    room: p.endpoint.room.clone(),
                    capabilities: p.endpoint.capabilities.clone(),
                };
                known_list.retain(|k| k.id != kp.id);
                known_list.push(kp);
            }
            drop(peers);
            if known_list.len() > 100 {
                let drop_n = known_list.len() - 100;
                known_list.drain(0..drop_n);
            }
            // Do not persist an empty list at startup before discovery had a
            // chance to see any peer; keep the file from the previous run.
            if tick > 0 || !known_list.is_empty() {
                save_known(&cfg.data_path(), &known_list);
            }
            known_addrs = known_to_addrs(&known_list);
        }

        tick += 1;
        // Aggressive for the first ~15s, then relaxed.
        let interval = if tick < 15 { 1 } else { 5 };
        tokio::time::sleep(Duration::from_secs(interval)).await;
    }
}

async fn expire_loop(state: Arc<AppState>) {
    let mut last: std::collections::HashMap<String, bool> = std::collections::HashMap::new();
    loop {
        tokio::time::sleep(Duration::from_secs(3)).await;
        let mut changed = false;
        {
            let mut peers = state.peers.write().await;
            let now = state::now_ms();
            peers.retain(|_, p| now.saturating_sub(p.last_seen) < 90_000);
        }
        let snapshot = state::peer_snapshot(&state).await;
        for p in &snapshot {
            match last.get(&p.id) {
                Some(prev) if *prev == p.online => {}
                _ => {
                    changed = true;
                    last.insert(p.id.clone(), p.online);
                }
            }
        }
        for id in last.keys() {
            if !snapshot.iter().any(|p| &p.id == id) {
                changed = true;
            }
        }
        last.retain(|id, _| snapshot.iter().any(|p| &p.id == id));
        if changed {
            emit_peers(&state).await;
        }
    }
}
