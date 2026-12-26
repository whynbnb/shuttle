use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tokio::net::UdpSocket;
use tokio::task::JoinSet;

use crate::net;
use crate::protocol::{self, Announce, Endpoint, VERSION};
use crate::state::{self, emit_peers, upsert_peer, AppState, Event, MULTICAST_V4, MULTICAST_V6};

/// Active discovery cadence.
const ACTIVE_SCAN_INTERVAL: Duration = Duration::from_secs(1);
/// Once peers are online, a relaxed heartbeat keeps their presence fresh.
const PEER_SCAN_INTERVAL: Duration = Duration::from_secs(5);
/// Fast: scan aggressively for 1 minute, then every 5 s.
const FAST_ACTIVE_WINDOW: Duration = Duration::from_secs(60);
const FAST_IDLE_INTERVAL: Duration = Duration::from_secs(5);
/// Medium (mobile default): scan aggressively for 30 s, then every 15 s.
const MEDIUM_ACTIVE_WINDOW: Duration = Duration::from_secs(30);
const MEDIUM_IDLE_INTERVAL: Duration = Duration::from_secs(15);
/// Slow: 15 s active window, then every 30 s.
const SLOW_ACTIVE_WINDOW: Duration = Duration::from_secs(15);
const SLOW_IDLE_INTERVAL: Duration = Duration::from_secs(30);
const KNOWN_REFRESH_INTERVAL: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ScanMode {
    /// Always scan at 1 Hz.
    Always,
    /// 1 minute active window, then every 5 s.
    Fast,
    /// 30 s active window, then every 15 s.
    Medium,
    /// 15 s active window, then every 30 s.
    Slow,
}

impl ScanMode {
    fn parse(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            state::SCAN_MODE_ALWAYS => ScanMode::Always,
            state::SCAN_MODE_FAST => ScanMode::Fast,
            state::SCAN_MODE_SLOW => ScanMode::Slow,
            _ => ScanMode::Medium,
        }
    }

    fn active_window(self) -> Duration {
        match self {
            ScanMode::Always => Duration::ZERO,
            ScanMode::Fast => FAST_ACTIVE_WINDOW,
            ScanMode::Medium => MEDIUM_ACTIVE_WINDOW,
            ScanMode::Slow => SLOW_ACTIVE_WINDOW,
        }
    }

    fn idle_interval(self) -> Duration {
        match self {
            ScanMode::Always => ACTIVE_SCAN_INTERVAL,
            ScanMode::Fast => FAST_IDLE_INTERVAL,
            ScanMode::Medium => MEDIUM_IDLE_INTERVAL,
            ScanMode::Slow => SLOW_IDLE_INTERVAL,
        }
    }
}

struct ScanPolicy {
    mode: ScanMode,
    active_until: Instant,
}

impl ScanPolicy {
    fn new(now: Instant, mode: ScanMode) -> Self {
        ScanPolicy {
            mode,
            active_until: now + mode.active_window(),
        }
    }

    fn set_mode(&mut self, mode: ScanMode, now: Instant) {
        if self.mode != mode {
            self.mode = mode;
            self.active_until = now + mode.active_window();
        }
    }

    fn trigger(&mut self, now: Instant) {
        self.active_until = now + self.mode.active_window();
    }

    fn is_active(&self, now: Instant) -> bool {
        self.mode == ScanMode::Always || now < self.active_until
    }

    fn state(&self, now: Instant, has_online_peers: bool) -> (bool, bool) {
        if self.mode == ScanMode::Always {
            return (true, false);
        }
        let scanning = self.is_active(now);
        (scanning, !scanning && !has_online_peers)
    }

    fn interval(&self, now: Instant, has_online_peers: bool) -> Duration {
        if self.mode == ScanMode::Always || self.is_active(now) {
            ACTIVE_SCAN_INTERVAL
        } else if has_online_peers {
            PEER_SCAN_INTERVAL
        } else {
            self.mode.idle_interval()
        }
    }
}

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
    let mut peers: Vec<KnownPeer> = std::fs::read_to_string(known_path(data_dir))
        .ok()
        .and_then(|s| serde_json::from_str::<Vec<KnownPeer>>(&s).ok())
        .unwrap_or_default();
    peers.retain(|p| protocol::valid_device_id(&p.id));
    for p in &mut peers {
        p.name = protocol::clean_text(&p.name, protocol::MAX_DEVICE_NAME_LEN);
        p.platform = protocol::clean_text(&p.platform, protocol::MAX_PLATFORM_LEN);
        p.room = protocol::clean_text(&p.room, protocol::MAX_ROOM_LEN);
        p.capabilities = protocol::sanitize_capabilities(&p.capabilities);
        p.addresses.truncate(net::MAX_PEER_ADDRESSES * 4);
        for a in &mut p.addresses {
            *a = protocol::clean_text(a, protocol::MAX_ADDR_TEXT_LEN);
        }
        if p.discovery_port == 0 {
            p.discovery_port = protocol::default_discovery_port();
        }
    }
    if peers.len() > 200 {
        peers.drain(0..peers.len() - 200);
    }
    peers
}

fn save_known(data_dir: &std::path::Path, peers: &[KnownPeer]) {
    let p = known_path(data_dir);
    if let Some(dir) = p.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    if let Ok(s) = serde_json::to_string(peers) {
        let tmp = data_dir.join("peers.json.tmp");
        if std::fs::write(&tmp, s).is_ok() {
            let _ = std::fs::rename(&tmp, &p);
        }
    }
}

fn known_to_addrs(known: &[KnownPeer]) -> Vec<SocketAddr> {
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for k in known {
        let dp = if k.discovery_port == 0 {
            crate::state::DISCOVERY_PORT
        } else {
            k.discovery_port
        };
        for a in &k.addresses {
            if let Some(addr) = net::peer_socket_addr(a, dp) {
                if seen.insert(addr) {
                    out.push(addr);
                }
            }
        }
    }
    out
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
        addresses: ep.addresses.clone(),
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
        addresses: net::local_addresses(),
        pub_key: String::new(),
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
    if data.len() > 8192 {
        return;
    }
    let Ok(a) = serde_json::from_slice::<Announce>(data) else {
        return;
    };
    if a.t != "announce" && a.t != "probe" {
        return;
    }
    let id = protocol::clean_device_id(&a.id);
    if id.is_empty() || id == state.device_id || !protocol::valid_device_id(&id) {
        return;
    }
    if a.tcp_port == 0 {
        return;
    }
    let mut ep = Endpoint {
        device_id: id,
        device_name: protocol::clean_text(&a.name, protocol::MAX_DEVICE_NAME_LEN),
        platform: protocol::clean_text(&a.platform, protocol::MAX_PLATFORM_LEN),
        version: a.v,
        tcp_port: a.tcp_port,
        discovery_port: if a.discovery_port == 0 {
            protocol::default_discovery_port()
        } else {
            a.discovery_port
        },
        room: protocol::clean_text(&a.room, protocol::MAX_ROOM_LEN),
        capabilities: a.capabilities,
        addresses: net::sanitize_advertised_addresses(&a.addresses),
        pub_key: String::new(),
    };
    protocol::sanitize_endpoint(&mut ep);
    let addr = net::socket_ip_string(src);
    if upsert_peer(state, ep, addr).await {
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
    let initial_mode = {
        let cfg = state.config.read().await;
        ScanMode::parse(&cfg.scan_mode)
    };
    let mut policy = ScanPolicy::new(Instant::now(), initial_mode);
    let mut last_scan_state: Option<(bool, bool)> = None;
    let mut known_list = known;
    let mut known_addrs: Vec<SocketAddr> = known_to_addrs(&known_list);
    let mut last_known_refresh: Option<Instant> = None;

    loop {
        let cfg = state.config.read().await.clone();
        policy.set_mode(ScanMode::parse(&cfg.scan_mode), Instant::now());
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
            addresses: net::local_addresses(),
            pub_key: String::new(),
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
        // Probe each remembered peer address (IPv4, IPv6 and every multi-IP
        // address) on its own discovery port, so peers using custom ports,
        // routed/VPN subnets, or a second instance on the same host still link
        // up even when broadcast/multicast cannot cross the topology.
        let mut probe_addrs = known_addrs.clone();
        for manual in state::manual_peers_snapshot(&state) {
            if let Some(addr) = net::peer_socket_addr(&manual.address, manual.discovery_port) {
                if !probe_addrs.contains(&addr) {
                    probe_addrs.push(addr);
                }
            }
        }
        for addr in &probe_addrs {
            match addr {
                SocketAddr::V4(_) => {
                    let _ = v4.send_to(&pkt, *addr).await;
                }
                SocketAddr::V6(_) => {
                    if let Some(s) = &v6 {
                        let _ = s.send_to(&pkt, *addr).await;
                    }
                }
            }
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
        let now_after_send = Instant::now();
        if last_known_refresh
            .map(|t| now_after_send.duration_since(t) >= KNOWN_REFRESH_INTERVAL)
            .unwrap_or(true)
        {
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
            if last_known_refresh.is_some() || !known_list.is_empty() {
                save_known(&cfg.data_path(), &known_list);
            }
            known_addrs = known_to_addrs(&known_list);
            last_known_refresh = Some(now_after_send);
        }

        let now = Instant::now();
        let has_online_peers = {
            let peers = state.peers.read().await;
            peers.values().any(|p| p.online())
        };
        let scan_state = policy.state(now, has_online_peers);
        if last_scan_state != Some(scan_state) {
            let (scanning, timed_out) = scan_state;
            last_scan_state = Some(scan_state);
            state::emit(&state, Event::Scan { scanning, timed_out });
            if timed_out {
                state::log(
                    &state,
                    "info",
                    format!(
                        "discovery timeout ({} mode): no devices found, slowing scan frequency",
                        state::normalize_scan_mode(&cfg.scan_mode)
                    ),
                );
            }
        }
        let interval = policy.interval(now, has_online_peers);
        let sent_at = now;
        let mut deadline = sent_at + interval;
        loop {
            let wait_now = Instant::now();
            if wait_now >= deadline {
                break;
            }
            let sleep = tokio::time::sleep(deadline - wait_now);
            tokio::pin!(sleep);
            tokio::select! {
                _ = &mut sleep => break,
                _ = state.scan_notify.notified() => {
                    // Manual scan / strategy change: send immediately and
                    // reopen the aggressive discovery window.
                    policy.trigger(Instant::now());
                    break;
                }
                _ = state.peer_notify.notified() => {
                    // A peer was just discovered passively. Do not send
                    // immediately (that would ping-pong announces); just
                    // shorten the wait to the normal online heartbeat so the
                    // 12 s online TTL never expires between background probes.
                    let has_online = {
                        let peers = state.peers.read().await;
                        peers.values().any(|p| p.online())
                    };
                    let candidate = sent_at + policy.interval(Instant::now(), has_online);
                    if candidate < deadline {
                        deadline = candidate;
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fast_scan_policy_is_1m_then_5s() {
        let now = Instant::now();
        let mut policy = ScanPolicy::new(now, ScanMode::Fast);
        assert_eq!(policy.state(now, false), (true, false));
        assert_eq!(policy.interval(now, false), ACTIVE_SCAN_INTERVAL);
        assert_eq!(policy.state(now + Duration::from_secs(59), false), (true, false));

        let expired = now + FAST_ACTIVE_WINDOW;
        assert_eq!(policy.state(expired, false), (false, true));
        assert_eq!(policy.interval(expired, false), Duration::from_secs(5));
        assert_eq!(policy.interval(expired, true), PEER_SCAN_INTERVAL);

        // A manual scan reopens the full active window.
        policy.trigger(expired);
        assert_eq!(policy.state(expired, false), (true, false));
        assert_eq!(policy.interval(expired, false), ACTIVE_SCAN_INTERVAL);
        assert!(!policy.is_active(expired + FAST_ACTIVE_WINDOW));
    }

    #[test]
    fn medium_scan_policy_is_30s_then_15s() {
        let now = Instant::now();
        let policy = ScanPolicy::new(now, ScanMode::Medium);
        assert_eq!(policy.state(now + Duration::from_secs(29), false), (true, false));

        let expired = now + MEDIUM_ACTIVE_WINDOW;
        assert_eq!(policy.state(expired, false), (false, true));
        assert_eq!(policy.interval(expired, false), Duration::from_secs(15));
        assert_eq!(policy.state(expired, true), (false, false));
        assert_eq!(policy.interval(expired, true), PEER_SCAN_INTERVAL);
    }

    #[test]
    fn always_and_slow_scan_policies_match_their_definitions() {
        let now = Instant::now();

        // Always: keep scanning at 1 Hz forever.
        let always = ScanPolicy::new(now, ScanMode::Always);
        let later = now + Duration::from_secs(3600);
        assert_eq!(always.state(later, false), (true, false));
        assert_eq!(always.interval(later, false), ACTIVE_SCAN_INTERVAL);

        // Slow: 15 s active window, then 30 s background probes.
        let mut slow = ScanPolicy::new(now, ScanMode::Slow);
        assert_eq!(slow.state(now + Duration::from_secs(14), false), (true, false));
        let expired = now + SLOW_ACTIVE_WINDOW;
        assert_eq!(slow.state(expired, false), (false, true));
        assert_eq!(slow.interval(expired, false), Duration::from_secs(30));

        // Switching strategy resets the active window for the new mode.
        slow.set_mode(ScanMode::Medium, expired);
        assert_eq!(slow.state(expired, false), (true, false));
        assert_eq!(slow.interval(expired, false), ACTIVE_SCAN_INTERVAL);
        slow.set_mode(ScanMode::Fast, expired);
        assert_eq!(slow.state(expired, false), (true, false));
        assert_eq!(
            slow.state(expired + FAST_ACTIVE_WINDOW, false),
            (false, true)
        );
        assert_eq!(
            slow.interval(expired + FAST_ACTIVE_WINDOW, false),
            Duration::from_secs(5)
        );

        // Platform defaults: desktop -> fast, mobile -> medium.
        assert_eq!(state::default_scan_mode_for_platform("macos"), "fast");
        assert_eq!(state::default_scan_mode_for_platform("windows"), "fast");
        assert_eq!(state::default_scan_mode_for_platform("linux"), "fast");
        assert_eq!(state::default_scan_mode_for_platform("android"), "medium");
        assert_eq!(state::default_scan_mode_for_platform("ios"), "medium");
    }

    #[tokio::test]
    async fn announce_advertises_and_merges_multiple_host_addresses() {
        let dir = std::env::temp_dir().join(format!("shuttle_disc_test_{}", state::new_id()));
        let (tx, _rx) = tokio::sync::mpsc::unbounded_channel();
        let state = Arc::new(AppState {
            device_id: "self-device".into(),
            data_dir: dir.clone(),
            config: tokio::sync::RwLock::new(state::Config {
                device_name: "Test".into(),
                download_dir: dir.to_string_lossy().to_string(),
                tcp_port: 0,
                discovery_port: 0,
                auto_accept: true,
                max_connections: 8,
                data_dir: dir.to_string_lossy().to_string(),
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
            peers: tokio::sync::RwLock::new(std::collections::HashMap::new()),
            addr_health: std::sync::Mutex::new(std::collections::HashMap::new()),
            transfers: tokio::sync::RwLock::new(std::collections::HashMap::new()),
            progress: tokio::sync::RwLock::new(std::collections::HashMap::new()),
            active_recv: tokio::sync::RwLock::new(std::collections::HashMap::new()),
            cancel: tokio::sync::RwLock::new(std::collections::HashMap::new()),
            recv_cancel: tokio::sync::RwLock::new(std::collections::HashMap::new()),
            pending: tokio::sync::Mutex::new(std::collections::HashMap::new()),
            resume_lock: tokio::sync::Mutex::new(()),
            incoming_ids: std::sync::Mutex::new(std::collections::HashSet::new()),
            scan_notify: tokio::sync::Notify::new(),
            peer_notify: tokio::sync::Notify::new(),
            event_tx: tx,
        });
        let sock = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let fake = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let src = fake.local_addr().unwrap();

        let modern = serde_json::json!({
            "t": "announce",
            "v": VERSION,
            "id": "multi-peer",
            "name": "Multi",
            "tcp_port": 53319,
            "discovery_port": 53318,
            "reply": true,
            "addresses": ["192.168.1.10", "10.0.0.10"]
        });
        handle_packet(&state, modern.to_string().as_bytes(), src, &sock).await;
        {
            let peers = state.peers.read().await;
            let p = peers.get("multi-peer").expect("peer stored");
            assert_eq!(p.addresses[0], "192.168.1.10");
            assert_eq!(p.addresses[1], "10.0.0.10");
            assert!(p.addresses.contains(&"127.0.0.1".to_string()));
            assert_eq!(p.endpoint.addresses.len(), 2);
        }

        // A legacy peer packet (no addresses field) must not drop the extra
        // addresses we already learned from an earlier modern packet.
        let legacy = serde_json::json!({
            "t": "announce",
            "v": VERSION,
            "id": "multi-peer",
            "name": "Multi",
            "tcp_port": 53319,
            "discovery_port": 53318,
            "reply": true
        });
        handle_packet(&state, legacy.to_string().as_bytes(), src, &sock).await;
        {
            let peers = state.peers.read().await;
            let p = peers.get("multi-peer").expect("peer stored");
            assert!(p.addresses.contains(&"192.168.1.10".to_string()));
            assert!(p.addresses.contains(&"10.0.0.10".to_string()));
        }

        // Malformed/spoofed announcements are rejected or bounded.
        let bad_id = serde_json::json!({
            "t": "announce", "id": "bad\nid", "tcp_port": 53319
        });
        handle_packet(&state, bad_id.to_string().as_bytes(), src, &sock).await;
        assert!(!state.peers.read().await.contains_key("bad\nid"));

        let zero_port = serde_json::json!({
            "t": "announce", "id": "zero-port", "tcp_port": 0
        });
        handle_packet(&state, zero_port.to_string().as_bytes(), src, &sock).await;
        assert!(!state.peers.read().await.contains_key("zero-port"));

        let mut noisy = serde_json::json!({
            "t": "announce", "id": "noisy-peer", "tcp_port": 53319,
            "reply": true, "name": "n".repeat(1000), "platform": "p".repeat(300),
            "room": "r".repeat(300)
        });
        noisy["reply"] = serde_json::json!(true);
        handle_packet(&state, noisy.to_string().as_bytes(), src, &sock).await;
        {
            let peers = state.peers.read().await;
            let p = peers.get("noisy-peer").expect("bounded peer stored");
            assert!(p.endpoint.device_name.chars().count() <= protocol::MAX_DEVICE_NAME_LEN);
            assert!(p.endpoint.platform.chars().count() <= protocol::MAX_PLATFORM_LEN);
            assert!(p.endpoint.room.chars().count() <= protocol::MAX_ROOM_LEN);
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn known_peer_probes_cover_multiple_ips_and_ipv6() {
        let known = vec![KnownPeer {
            id: "multi".into(),
            name: "Multi".into(),
            platform: "linux".into(),
            tcp_port: 53319,
            discovery_port: 53318,
            addresses: vec![
                "192.168.1.10".into(),
                "10.0.0.10".into(),
                "fe80::1%7".into(),
                "::1".into(),
                "192.168.1.10".into(),
            ],
            room: "shuttle".into(),
            capabilities: vec![],
        }];
        let addrs = known_to_addrs(&known);
        assert_eq!(addrs.len(), 4);
        assert!(addrs.contains(&SocketAddr::from(([192, 168, 1, 10], 53318))));
        assert!(addrs.contains(&SocketAddr::from(([10, 0, 0, 10], 53318))));
        assert!(addrs.iter().any(|a| matches!(a, SocketAddr::V6(v6) if v6.scope_id() == 7 && v6.port() == 53318)));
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
