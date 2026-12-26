use serde::{Deserialize, Serialize};

/// Wire protocol version. Shutter is still pre-1.0 and the protocol is NOT
/// frozen yet: this value identifies the current draft protocol. It will be
/// frozen as a compatibility baseline at a formal release (planned 1.0.0).
/// See `docs/COMPATIBILITY.md` for the draft rules.
pub const VERSION: u32 = 1;
/// Oldest wire protocol version this build still speaks. Compatibility is
/// best-effort until the baseline is frozen; optional features are gated by
/// capabilities so small feature differences do not block core transfer.
pub const MIN_SUPPORTED_VERSION: u32 = 1;

// ---- wire frame kinds ----
pub const K_HELLO: u8 = 1;
pub const K_HELLO_ACK: u8 = 2;
pub const K_MANIFEST: u8 = 3;
pub const K_NEED: u8 = 4;
pub const K_COMPLETE: u8 = 5;
pub const K_DONE: u8 = 6;
pub const K_ERROR: u8 = 7;
pub const K_DATA_HELLO: u8 = 8;
pub const K_CHUNK: u8 = 9;
pub const K_CHUNK_ACK: u8 = 10;
pub const K_CANCEL: u8 = 11;
pub const K_TEXT: u8 = 12;
pub const K_ROOM_DELETE: u8 = 13;

pub const MAX_FRAME: u32 = 64 * 1024 * 1024;
/// Maximum size of a single text/clipboard message (UTF-8 bytes).
pub const MAX_TEXT_BYTES: usize = 1024 * 1024;

// ---- ingress limits ----
// Frames are allocated from the declared length, so each protocol phase gets a
// tight upper bound instead of a blanket 64 MiB allocation from untrusted data.
pub const MAX_HANDSHAKE_FRAME: usize = 64 * 1024;
pub const MAX_CHUNK_HEAD_FRAME: usize = 16 * 1024;
pub const MAX_CONTROL_REPLY_FRAME: usize = 64 * 1024;
/// JSON escaping can expand text up to ~6x; keep the wire budget bounded.
pub const MAX_TEXT_FRAME: usize = 8 * 1024 * 1024;
pub const MAX_DELETE_FRAME: usize = 64 * 1024;
pub const MAX_MANIFEST_FRAME: usize = 16 * 1024 * 1024;
pub const MAX_NEED_FRAME: usize = 16 * 1024 * 1024;

pub const MAX_DEVICE_ID_LEN: usize = 128;
pub const MAX_DEVICE_NAME_LEN: usize = 256;
pub const MAX_PLATFORM_LEN: usize = 64;
pub const MAX_ROOM_LEN: usize = 128;
pub const MAX_MESSAGE_ID_LEN: usize = 128;
pub const MAX_ADDR_TEXT_LEN: usize = 256;

pub const MAX_MANIFEST_FILES: usize = 100_000;
/// Upper bound on total bytes accepted in a single manifest (16 TiB).
/// Keeps chunk bitmaps bounded and prevents u64 overflow / absurd sparse files.
pub const MAX_MANIFEST_TOTAL_BYTES: u64 = 16 * 1024 * 1024 * 1024 * 1024;
pub const MAX_MANIFEST_ROOT_LEN: usize = 4096;
pub const MAX_QUICK_LEN: usize = 128;

/// Trim whitespace, drop control characters and bound by character count.
pub fn clean_text(raw: &str, max_chars: usize) -> String {
    raw.trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(max_chars)
        .collect()
}

pub fn clean_device_id(raw: &str) -> String {
    clean_text(raw, MAX_DEVICE_ID_LEN)
}

pub fn valid_device_id(id: &str) -> bool {
    let id = id.trim();
    !id.is_empty()
        && id.len() <= MAX_DEVICE_ID_LEN
        && !id.chars().any(|c| c.is_control() || c.is_whitespace())
}

/// Normalize untrusted endpoint metadata before storing it in peer state.
pub fn sanitize_endpoint(ep: &mut Endpoint) {
    ep.device_id = clean_device_id(&ep.device_id);
    let name = clean_text(&ep.device_name, MAX_DEVICE_NAME_LEN);
    ep.device_name = if name.is_empty() {
        "Unknown".into()
    } else {
        name
    };
    ep.platform = clean_text(&ep.platform, MAX_PLATFORM_LEN);
    let room = clean_text(&ep.room, MAX_ROOM_LEN);
    ep.room = if room.is_empty() {
        default_room()
    } else {
        room
    };
    ep.capabilities = sanitize_capabilities(&ep.capabilities);
    ep.pub_key = ep
        .pub_key
        .trim()
        .chars()
        .filter(|c| c.is_ascii_hexdigit())
        .take(128)
        .collect();
}

// ---- optional feature capabilities ----
// Core discovery + file/folder transfer is the baseline transfer path and
// needs no capability flag. Optional features must advertise a capability and
// must never gate the baseline transfer path.
pub const CAP_FOLDER: &str = "folder";
pub const CAP_RESUME: &str = "resume";
pub const CAP_TEXT: &str = "text";
pub const CAP_ROOM: &str = "room";
pub const CAP_ROOM_FILES: &str = "room_files";
pub const CAP_ROOM_DELETE: &str = "room_delete";
/// Optional authenticated-encrypted transport (X25519 + AES-256-GCM) after
/// the TCP HELLO handshake. Baseline plaintext peers remain supported.
pub const CAP_E2EE: &str = "e2ee";

pub const MAX_CAPABILITIES: usize = 64;
pub const MAX_CAPABILITY_LEN: usize = 64;

/// Capabilities advertised by this build.
pub fn our_capabilities() -> Vec<String> {
    vec![
        CAP_FOLDER.to_string(),
        CAP_RESUME.to_string(),
        CAP_TEXT.to_string(),
        CAP_ROOM.to_string(),
        CAP_ROOM_FILES.to_string(),
        CAP_ROOM_DELETE.to_string(),
        CAP_E2EE.to_string(),
    ]
}

/// Normalize capabilities received from peers: drop empty/oversized entries,
/// deduplicate, and bound the list so malformed peers cannot blow up state.
pub fn sanitize_capabilities(raw: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for cap in raw {
        let cap = cap.trim();
        if cap.is_empty() || cap.len() > MAX_CAPABILITY_LEN {
            continue;
        }
        if out.len() >= MAX_CAPABILITIES {
            break;
        }
        if !out.iter().any(|existing| existing == cap) {
            out.push(cap.to_string());
        }
    }
    out
}

pub fn supports_capability(capabilities: &[String], capability: &str) -> bool {
    capabilities.iter().any(|cap| cap == capability)
}

/// Protocol version to use for a session. Unknown/newer versions still use the
/// v1 baseline handshake; optional features are negotiated via capabilities.
pub fn negotiated_version(local: u32, remote: u32) -> u32 {
    match (local, remote) {
        (0, other) | (other, 0) => other,
        (a, b) => a.min(b),
    }
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Endpoint {
    pub device_id: String,
    #[serde(default)]
    pub device_name: String,
    #[serde(default)]
    pub platform: String,
    #[serde(default = "default_protocol_version")]
    pub version: u32,
    #[serde(default)]
    pub tcp_port: u16,
    #[serde(default = "default_discovery_port")]
    pub discovery_port: u16,
    #[serde(default = "default_room")]
    pub room: String,
    /// Optional feature flags. Missing/empty means "baseline peer" (core
    /// discovery + file transfer only); unknown entries must be ignored.
    #[serde(default)]
    pub capabilities: Vec<String>,
    /// Local interface addresses advertised by the peer. Optional and empty
    /// for legacy peers; when present allows a multi-homed host to be reached
    /// through every one of its addresses, not just the packet's source IP.
    #[serde(default)]
    pub addresses: Vec<String>,
    /// Hex-encoded ephemeral X25519 public key for encrypted control
    /// connections. Empty on discovery packets and legacy peers.
    #[serde(default)]
    pub pub_key: String,
}

pub fn default_protocol_version() -> u32 {
    VERSION
}

pub fn default_discovery_port() -> u16 {
    crate::state::DISCOVERY_PORT
}

pub fn default_room() -> String {
    "shuttle".to_string()
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct FileMeta {
    pub id: u32,
    pub name: String,
    pub rel: String,
    pub size: u64,
    #[serde(default)]
    pub mtime: i64,
    #[serde(default)]
    pub quick: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Manifest {
    pub transfer_id: String,
    pub files: Vec<FileMeta>,
    #[serde(default)]
    pub root_name: String,
    #[serde(default)]
    pub room: String,
    #[serde(default)]
    pub room_msg_id: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Range {
    pub file: u32,
    pub offset: u64,
    pub len: u64,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Need {
    pub transfer_id: String,
    pub ranges: Vec<Range>,
    #[serde(default)]
    pub existing: Vec<u32>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct DataHello {
    pub transfer_id: String,
    pub index: u32,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ChunkHead {
    pub transfer_id: String,
    pub file: u32,
    pub offset: u64,
    pub len: u64,
    pub hash: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ChunkAck {
    pub ok: bool,
    #[serde(default)]
    pub err: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Complete {
    pub transfer_id: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct TextMessage {
    pub id: String,
    pub text: String,
    #[serde(default)]
    pub room: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct RoomDelete {
    pub room: String,
    pub id: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Done {
    pub ok: bool,
    #[serde(default)]
    pub err: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ErrorMsg {
    #[serde(default)]
    pub code: String,
    #[serde(default)]
    pub message: String,
}

// ---- discovery datagram ----
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Announce {
    pub t: String, // "announce" | "probe"
    #[serde(default = "default_protocol_version")]
    pub v: u32,
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub platform: String,
    #[serde(default)]
    pub tcp_port: u16,
    #[serde(default = "default_discovery_port")]
    pub discovery_port: u16,
    #[serde(default)]
    pub reply: bool,
    #[serde(default = "default_room")]
    pub room: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
    /// All local addresses of the announcing host. Older peers omit this
    /// field; receivers then fall back to the datagram source address.
    #[serde(default)]
    pub addresses: Vec<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_v1_hello_without_capabilities_decodes() {
        // Wire fixture from the first protocol baseline: no `capabilities`,
        // no `room`, no `discovery_port`, plus an unknown future field.
        let raw = r#"{
            "device_id": "legacy-peer",
            "device_name": "Legacy",
            "platform": "linux",
            "version": 1,
            "tcp_port": 53319,
            "future_extension": {"ignored": true}
        }"#;
        let ep: Endpoint = serde_json::from_str(raw).unwrap();
        assert_eq!(ep.device_id, "legacy-peer");
        assert_eq!(ep.version, VERSION);
        assert_eq!(ep.discovery_port, default_discovery_port());
        assert_eq!(ep.room, "shuttle");
        assert!(ep.capabilities.is_empty());
        assert!(!supports_capability(&ep.capabilities, CAP_TEXT));
    }

    #[test]
    fn baseline_messages_ignore_unknown_fields_and_default_new_ones() {
        let announce: Announce = serde_json::from_str(
            r#"{"t":"announce","v":1,"id":"p1","name":"Old","platform":"linux","tcp_port":53319,"reply":false,"unknown":1}"#,
        )
        .unwrap();
        assert_eq!(announce.room, "shuttle");
        assert_eq!(announce.discovery_port, default_discovery_port());
        assert!(announce.capabilities.is_empty());
        assert!(announce.addresses.is_empty());

        let multi: Announce = serde_json::from_str(
            r#"{"t":"announce","id":"p2","addresses":["192.168.1.5","10.0.0.5","::ffff:192.168.1.9"],"future":true}"#,
        )
        .unwrap();
        assert_eq!(multi.addresses.len(), 3);

        let ep: Endpoint = serde_json::from_str(
            r#"{"device_id":"p2","device_name":"Multi","addresses":["192.168.1.5","10.0.0.5"]}"#,
        )
        .unwrap();
        assert_eq!(ep.addresses, vec!["192.168.1.5", "10.0.0.5"]);
        let legacy: Endpoint =
            serde_json::from_str(r#"{"device_id":"old","device_name":"Old"}"#).unwrap();
        assert!(legacy.addresses.is_empty());

        let manifest: Manifest = serde_json::from_str(
            r#"{"transfer_id":"t1","files":[{"id":0,"name":"a.txt","rel":"a.txt","size":3}],"unknown_future":[1,2]}"#,
        )
        .unwrap();
        assert_eq!(manifest.files.len(), 1);
        assert_eq!(manifest.files[0].quick, "");
        assert_eq!(manifest.root_name, "");
        assert_eq!(manifest.room, "");
        assert_eq!(manifest.room_msg_id, "");

        let need: Need =
            serde_json::from_str(r#"{"transfer_id":"t1","ranges":[],"future":true}"#).unwrap();
        assert!(need.existing.is_empty());

        let text: TextMessage =
            serde_json::from_str(r#"{"id":"m1","text":"hi","future":"x"}"#).unwrap();
        assert_eq!(text.room, "");
        assert_eq!(text.text, "hi");

        let done: Done = serde_json::from_str(r#"{"ok":true}"#).unwrap();
        assert!(done.ok);
        assert_eq!(done.err, "");
    }

    #[test]
    fn capabilities_gate_optional_features_not_core_transfer() {
        let mut caps = our_capabilities();
        caps.push("some_future_feature".into());
        let clean = sanitize_capabilities(&caps);
        assert!(supports_capability(&clean, CAP_TEXT));
        assert!(supports_capability(&clean, CAP_ROOM_DELETE));
        assert!(
            !supports_capability(&clean, "not_advertised"),
            "unknown capability names must not be treated as supported"
        );

        let mut noisy = vec!["".into(), "x".repeat(MAX_CAPABILITY_LEN + 1), "text".into()];
        noisy.extend((0..MAX_CAPABILITIES + 10).map(|i| format!("cap_{i}")));
        let clean = sanitize_capabilities(&noisy);
        assert!(clean.len() <= MAX_CAPABILITIES);
        assert!(clean.contains(&"text".to_string()));

        // Legacy peers without any capability list still work for baseline
        // file transfer; optional features are simply not attempted.
        assert!(!supports_capability(&[], CAP_ROOM_DELETE));
        assert_eq!(negotiated_version(VERSION, 99), 1);
        assert_eq!(negotiated_version(VERSION, 0), 1);
    }

    #[test]
    fn endpoint_sanitization_bounds_untrusted_metadata() {
        assert!(!valid_device_id(""));
        assert!(!valid_device_id("bad\nid"));
        assert!(!valid_device_id("bad id"));
        assert!(!valid_device_id(&"x".repeat(MAX_DEVICE_ID_LEN + 1)));
        assert!(valid_device_id("peer-1234"));

        let mut ep: Endpoint = serde_json::from_str(
            r#"{"device_id":"peer-1","device_name":"  bad\nname  ","platform":"x","room":"","capabilities":["e2ee"]}"#,
        )
        .unwrap();
        ep.device_name = format!("  bad\n{}  ", "n".repeat(500));
        ep.platform = "p".repeat(200);
        ep.pub_key = "zzzz".into();
        sanitize_endpoint(&mut ep);
        assert!(!ep.device_name.contains('\n'));
        assert!(ep.device_name.chars().count() <= MAX_DEVICE_NAME_LEN);
        assert!(ep.platform.chars().count() <= MAX_PLATFORM_LEN);
        assert_eq!(ep.room, default_room());
        assert!(ep.pub_key.is_empty());
        assert!(supports_capability(&ep.capabilities, CAP_E2EE));
    }
}
