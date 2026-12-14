use serde::{Deserialize, Serialize};

pub const VERSION: u32 = 1;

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

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Endpoint {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub version: u32,
    #[serde(default)]
    pub tcp_port: u16,
    #[serde(default = "default_discovery_port")]
    pub discovery_port: u16,
    #[serde(default = "default_room")]
    pub room: String,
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
    pub mtime: i64,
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
    pub code: String,
    pub message: String,
}

// ---- discovery datagram ----
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Announce {
    pub t: String, // "announce" | "probe"
    pub v: u32,
    pub id: String,
    pub name: String,
    pub platform: String,
    pub tcp_port: u16,
    #[serde(default = "default_discovery_port")]
    pub discovery_port: u16,
    #[serde(default)]
    pub reply: bool,
    #[serde(default = "default_room")]
    pub room: String,
}
