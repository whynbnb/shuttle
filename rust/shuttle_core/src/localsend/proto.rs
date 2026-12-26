use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Deserializer, Serialize};

pub const PROTOCOL_VERSION: &str = "2.0";
pub const DEFAULT_PORT: u16 = 53317;
pub const MULTICAST_V4: [u8; 4] = [224, 0, 0, 167];

fn default_version() -> String {
    PROTOCOL_VERSION.to_string()
}

fn null_default<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de> + Default,
{
    Ok(Option::<T>::deserialize(deserializer)?.unwrap_or_default())
}

fn default_protocol() -> String {
    "https".to_string()
}

/// Device information exchanged by LocalSend v2 (discovery, register and
/// prepare-upload). Field names follow the LocalSend camelCase JSON format.
#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfo {
    #[serde(default, deserialize_with = "null_default")]
    pub alias: String,
    #[serde(default = "default_version", deserialize_with = "null_default")]
    pub version: String,
    #[serde(default, deserialize_with = "null_default")]
    pub device_model: String,
    #[serde(default, deserialize_with = "null_default")]
    pub device_type: String,
    #[serde(default, deserialize_with = "null_default")]
    pub fingerprint: String,
    #[serde(default, deserialize_with = "null_default")]
    pub port: u16,
    #[serde(default = "default_protocol", deserialize_with = "null_default")]
    pub protocol: String,
    #[serde(default, deserialize_with = "null_default")]
    pub download: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub announce: Option<bool>,
}

impl Default for DeviceInfo {
    fn default() -> Self {
        Self {
            alias: String::new(),
            version: default_version(),
            device_model: String::new(),
            device_type: String::new(),
            fingerprint: String::new(),
            port: DEFAULT_PORT,
            protocol: default_protocol(),
            download: false,
            announce: None,
        }
    }
}

impl DeviceInfo {
    pub fn normalized(mut self) -> Self {
        self.alias = self.alias.trim().to_string();
        if self.alias.is_empty() {
            self.alias = "LocalSend".to_string();
        }
        self.version = if self.version.trim().is_empty() {
            PROTOCOL_VERSION.to_string()
        } else {
            self.version.trim().to_string()
        };
        self.device_model = self.device_model.trim().to_string();
        self.device_type = match self.device_type.trim().to_ascii_lowercase().as_str() {
            "mobile" => "mobile".to_string(),
            "headless" => "headless".to_string(),
            "server" => "server".to_string(),
            "desktop" => "desktop".to_string(),
            _ => {
                if self.device_type.trim().is_empty() {
                    "desktop".to_string()
                } else {
                    self.device_type.trim().to_ascii_lowercase()
                }
            }
        };
        if self.port == 0 {
            self.port = DEFAULT_PORT;
        }
        let proto = self.protocol.trim().to_ascii_lowercase();
        self.protocol = if proto == "http" {
            "http".to_string()
        } else {
            "https".to_string()
        };
        self
    }
}

/// Device fields returned by `/register` and `/info` responses, matching the
/// LocalSend `RegisterResponseDtoV2` / `InfoResponseDtoV2` shapes.
#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PublicDeviceInfo {
    pub alias: String,
    pub version: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub device_model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub device_type: Option<String>,
    pub fingerprint: String,
    pub download: bool,
}

impl PublicDeviceInfo {
    pub fn from_info(info: &DeviceInfo) -> Self {
        Self {
            alias: info.alias.clone(),
            version: if info.version.trim().is_empty() {
                PROTOCOL_VERSION.to_string()
            } else {
                info.version.clone()
            },
            device_model: if info.device_model.trim().is_empty() {
                None
            } else {
                Some(info.device_model.clone())
            },
            device_type: if info.device_type.trim().is_empty() {
                None
            } else {
                Some(info.device_type.clone())
            },
            fingerprint: info.fingerprint.clone(),
            download: info.download,
        }
    }
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct FileDto {
    #[serde(default, deserialize_with = "null_default")]
    pub id: String,
    #[serde(default, deserialize_with = "null_default")]
    pub file_name: String,
    #[serde(default, deserialize_with = "null_default")]
    pub size: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file_type: Option<String>,
    #[serde(default, alias = "hash", skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preview: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub metadata: Option<serde_json::Value>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PrepareUploadRequest {
    #[serde(default)]
    pub info: DeviceInfo,
    #[serde(default)]
    pub files: HashMap<String, FileDto>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PrepareUploadResponse {
    pub session_id: String,
    pub files: HashMap<String, String>,
}

/// Decode a single `%XX`-encoded URL component.
pub fn percent_decode(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => {
                let hi = hex_val(bytes[i + 1]);
                let lo = hex_val(bytes[i + 2]);
                if let (Some(hi), Some(lo)) = (hi, lo) {
                    out.push((hi << 4) | lo);
                    i += 3;
                } else {
                    out.push(bytes[i]);
                    i += 1;
                }
            }
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            b => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// Percent-encode a query component value.
pub fn percent_encode(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for b in raw.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*b as char)
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

pub fn parse_query(raw: Option<&str>) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let Some(raw) = raw else {
        return out;
    };
    for pair in raw.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (k, v) = match pair.split_once('=') {
            Some((k, v)) => (k, v),
            None => (pair, ""),
        };
        out.insert(percent_decode(k), percent_decode(v));
    }
    out
}

pub fn host_header(host: &str, port: u16) -> String {
    if host.contains(':') && !host.starts_with('[') {
        format!("[{}]:{}", host, port)
    } else {
        format!("{}:{}", host, port)
    }
}

/// Pick a safe base file name (never escapes the destination directory).
pub fn sanitize_file_name(raw: &str) -> String {
    let base = raw
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("")
        .trim()
        .trim_matches('\0');
    let cleaned: String = base
        .chars()
        .map(|c| {
            if c.is_control() {
                ' '
            } else if matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*') {
                '_'
            } else {
                c
            }
        })
        .collect();
    let trimmed = cleaned.trim().trim_end_matches([' ', '.']).trim();
    if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        return "file".to_string();
    }
    if trimmed.chars().count() <= 180 {
        return trimmed.to_string();
    }
    // Keep the extension when truncating very long names.
    let path = Path::new(trimmed);
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .filter(|e| !e.is_empty() && e.len() <= 16);
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or(trimmed);
    let mut out: String = stem.chars().take(160).collect();
    if let Some(ext) = ext {
        out.push('.');
        out.push_str(ext);
    }
    if out.trim().is_empty() {
        "file".to_string()
    } else {
        out
    }
}

/// Find a non-colliding destination path within `dir`, also avoiding paths
/// already reserved by concurrent uploads.
pub fn unique_path(dir: &Path, file_name: &str, reserved: &HashSet<PathBuf>) -> PathBuf {
    let name = sanitize_file_name(file_name);
    let candidate = dir.join(&name);
    if !candidate.exists() && !reserved.contains(&candidate) {
        return candidate;
    }
    let path = Path::new(&name);
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or(&name);
    let ext = path.extension().and_then(|e| e.to_str());
    for i in 1..=9999u32 {
        let candidate_name = match ext {
            Some(ext) if !ext.is_empty() => format!("{} ({}).{}", stem, i, ext),
            _ => format!("{} ({})", stem, i),
        };
        let candidate = dir.join(candidate_name);
        if !candidate.exists() && !reserved.contains(&candidate) {
            return candidate;
        }
    }
    dir.join(format!(
        "{}-{}",
        crate::localsend::new_id(),
        sanitize_file_name(&name)
    ))
}

pub fn guess_mime(file_name: &str) -> String {
    let ext = Path::new(file_name)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let mime = match ext.as_str() {
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "heic" => "image/heic",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "mkv" => "video/x-matroska",
        "webm" => "video/webm",
        "avi" => "video/x-msvideo",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "wav" => "audio/wav",
        "flac" => "audio/flac",
        "ogg" => "audio/ogg",
        "pdf" => "application/pdf",
        "txt" => "text/plain",
        "md" => "text/markdown",
        "csv" => "text/csv",
        "json" => "application/json",
        "xml" => "application/xml",
        "html" | "htm" => "text/html",
        "zip" => "application/zip",
        "tar" => "application/x-tar",
        "gz" => "application/gzip",
        "7z" => "application/x-7z-compressed",
        "rar" => "application/vnd.rar",
        "apk" => "application/vnd.android.package-archive",
        "dmg" => "application/x-apple-diskimage",
        "exe" => "application/vnd.microsoft.portable-executable",
        "doc" => "application/msword",
        "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls" => "application/vnd.ms-excel",
        "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt" => "application/vnd.ms-powerpoint",
        "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        _ => "application/octet-stream",
    };
    mime.to_string()
}

pub fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || haystack.len() < needle.len() {
        return None;
    }
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}
