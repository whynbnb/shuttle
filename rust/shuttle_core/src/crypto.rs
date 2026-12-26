use anyhow::anyhow;
use hkdf::Hkdf;
use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM};
use ring::agreement::{self, EphemeralPrivateKey, UnparsedPublicKey, X25519};
use ring::rand::SystemRandom;
use sha2::Sha256;
use tokio::io::{
    AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt,
};
use tokio::net::TcpStream;
use tokio::sync::watch;

pub type BoxRead = Box<dyn AsyncRead + Unpin + Send>;
pub type BoxWrite = Box<dyn AsyncWrite + Unpin + Send>;

const RECORD_OVERHEAD: usize = 16; // AES-GCM tag
const RECORD_PLAIN_MAX: usize = 16 * 1024;

pub fn to_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

pub fn from_hex(s: &str) -> Option<Vec<u8>> {
    let s = s.trim();
    if s.is_empty() || s.len() % 2 != 0 {
        return None;
    }
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.chunks_exact(2) {
        let hi = (pair[0] as char).to_digit(16)?;
        let lo = (pair[1] as char).to_digit(16)?;
        out.push(((hi << 4) | lo) as u8);
    }
    Some(out)
}

pub fn parse_pub_key_hex(raw: &str) -> Option<[u8; 32]> {
    let bytes = from_hex(raw)?;
    if bytes.len() != 32 {
        return None;
    }
    let mut out = [0u8; 32];
    out.copy_from_slice(&bytes);
    Some(out)
}

/// One ephemeral X25519 keypair for a single TCP connection handshake.
pub struct HandshakeKey {
    private: EphemeralPrivateKey,
    pub public: [u8; 32],
}

impl HandshakeKey {
    pub fn generate() -> anyhow::Result<Self> {
        let rng = SystemRandom::new();
        let private = EphemeralPrivateKey::generate(&X25519, &rng)
            .map_err(|_| anyhow!("failed to generate ephemeral key"))?;
        let public_bytes = private
            .compute_public_key()
            .map_err(|_| anyhow!("failed to compute public key"))?;
        let mut public = [0u8; 32];
        public.copy_from_slice(public_bytes.as_ref());
        Ok(HandshakeKey { private, public })
    }

    pub fn public_hex(&self) -> String {
        to_hex(&self.public)
    }

    /// Derive the shared master key. Salt binds both ephemeral public keys in
    /// a fixed role order (client first, server second) so both sides compute
    /// the same transcript regardless of who calls this.
    pub fn derive_master(
        self,
        peer_public: [u8; 32],
        client_public: [u8; 32],
        server_public: [u8; 32],
    ) -> anyhow::Result<[u8; 32]> {
        let peer = UnparsedPublicKey::new(&X25519, peer_public);
        let secret = agreement::agree_ephemeral(self.private, &peer, |secret| {
            secret.to_vec()
        })
        .map_err(|_| anyhow!("key agreement failed"))?;
        let mut salt = [0u8; 64];
        salt[..32].copy_from_slice(&client_public);
        salt[32..].copy_from_slice(&server_public);
        let hk = Hkdf::<Sha256>::new(Some(&salt), &secret);
        let mut out = [0u8; 32];
        hk.expand(b"shuttle-e2ee-v1", &mut out)
            .map_err(|_| anyhow!("key derivation failed"))?;
        Ok(out)
    }
}

fn derive_connection_key(master: &[u8; 32], info: &str) -> [u8; 32] {
    let hk = Hkdf::<Sha256>::new(None, master);
    let mut out = [0u8; 32];
    let _ = hk.expand(info.as_bytes(), &mut out);
    out
}

fn nonce_for(seq: u64) -> [u8; 12] {
    let mut nonce = [0u8; 12];
    nonce[4..].copy_from_slice(&seq.to_be_bytes());
    nonce
}

fn seal_record(key: &[u8; 32], seq: u64, mut plaintext: Vec<u8>) -> anyhow::Result<Vec<u8>> {
    let unbound = UnboundKey::new(&AES_256_GCM, key)
        .map_err(|_| anyhow!("bad encryption key"))?;
    let key = LessSafeKey::new(unbound);
    key.seal_in_place_append_tag(
        Nonce::assume_unique_for_key(nonce_for(seq)),
        Aad::empty(),
        &mut plaintext,
    )
    .map_err(|_| anyhow!("encryption failed"))?;
    Ok(plaintext)
}

fn open_record(key: &[u8; 32], seq: u64, mut ciphertext: Vec<u8>) -> anyhow::Result<Vec<u8>> {
    let unbound = UnboundKey::new(&AES_256_GCM, key)
        .map_err(|_| anyhow!("bad encryption key"))?;
    let key = LessSafeKey::new(unbound);
    let plain = key
        .open_in_place(
            Nonce::assume_unique_for_key(nonce_for(seq)),
            Aad::empty(),
            &mut ciphertext,
        )
        .map_err(|_| anyhow!("decryption failed"))?;
    Ok(plain.to_vec())
}

/// Split a plain TCP stream into boxed read/write halves without encryption.
pub fn plain_halves(stream: TcpStream) -> (BoxRead, BoxWrite) {
    let (r, w) = stream.into_split();
    (Box::new(r), Box::new(w))
}

/// Wrap a TCP stream with encryption when `master` is present, otherwise split
/// it as plaintext. `label` separates control/data connection key material.
pub fn boxed_halves(
    stream: TcpStream,
    master: Option<&[u8; 32]>,
    label: &str,
    is_client: bool,
) -> (BoxRead, BoxWrite) {
    match master {
        Some(m) => secure_halves(stream, m, label, is_client),
        None => plain_halves(stream),
    }
}

/// Split a TCP stream into authenticated-encrypted read/write halves derived
/// from `master` and a connection label (e.g. "control" or "data-0").
/// Encryption is record-based and transparent to all higher-level frame code.
pub fn secure_halves(
    stream: TcpStream,
    master: &[u8; 32],
    label: &str,
    is_client: bool,
) -> (BoxRead, BoxWrite) {
    let c2s = derive_connection_key(master, &format!("{label}-c2s"));
    let s2c = derive_connection_key(master, &format!("{label}-s2c"));
    let (send_key, recv_key) = if is_client { (c2s, s2c) } else { (s2c, c2s) };

    let (mut net_r, mut net_w) = stream.into_split();
    let (app, bridge) = tokio::io::duplex(256 * 1024);
    let (mut bridge_r, mut bridge_w) = tokio::io::split(bridge);
    // Tie the two pump tasks together: when either side of the connection
    // closes, the other half must stop promptly and release its socket half.
    let (close_tx, close_rx) = watch::channel(false);
    let mut close_rx_w = close_rx.clone();
    let mut close_rx_r = close_rx;
    let close_tx_w = close_tx.clone();
    let close_tx_r = close_tx;

    // App -> network: read plaintext written by app, encrypt record, send.
    tokio::spawn(async move {
        let mut seq = 0u64;
        let mut buf = vec![0u8; RECORD_PLAIN_MAX];
        loop {
            let n = tokio::select! {
                res = bridge_r.read(&mut buf) => match res {
                    Ok(0) | Err(_) => break,
                    Ok(n) => n,
                },
                _ = close_rx_w.changed() => break,
            };
            let ciphertext = match seal_record(&send_key, seq, buf[..n].to_vec()) {
                Ok(c) => c,
                Err(_) => break,
            };
            seq = seq.wrapping_add(1);
            let len = (ciphertext.len() as u32).to_be_bytes();
            if net_w.write_all(&len).await.is_err()
                || net_w.write_all(&ciphertext).await.is_err()
                || net_w.flush().await.is_err()
            {
                break;
            }
        }
        let _ = close_tx_w.send(true);
        let _ = net_w.shutdown().await;
    });

    // Network -> app: read encrypted records, decrypt, expose plaintext bytes.
    tokio::spawn(async move {
        let mut seq = 0u64;
        loop {
            let mut head = [0u8; 4];
            let header_ok = tokio::select! {
                res = net_r.read_exact(&mut head) => res.is_ok(),
                _ = close_rx_r.changed() => false,
            };
            if !header_ok {
                break;
            }
            let len = u32::from_be_bytes(head) as usize;
            // Our writer never emits records larger than RECORD_PLAIN_MAX;
            // rejecting larger declared records prevents an untrusted peer from
            // forcing a huge allocation with a forged 4-byte length.
            if len < RECORD_OVERHEAD || len > RECORD_PLAIN_MAX + RECORD_OVERHEAD {
                break;
            }
            let mut ciphertext = vec![0u8; len];
            let body_ok = tokio::select! {
                res = net_r.read_exact(&mut ciphertext) => res.is_ok(),
                _ = close_rx_r.changed() => false,
            };
            if !body_ok {
                break;
            }
            let plaintext = match open_record(&recv_key, seq, ciphertext) {
                Ok(p) => p,
                Err(_) => break,
            };
            seq = seq.wrapping_add(1);
            let write_ok = tokio::select! {
                res = bridge_w.write_all(&plaintext) => res.is_ok(),
                _ = close_rx_r.changed() => false,
            };
            if !write_ok {
                break;
            }
            let flush_ok = tokio::select! {
                res = bridge_w.flush() => res.is_ok(),
                _ = close_rx_r.changed() => false,
            };
            if !flush_ok {
                break;
            }
        }
        let _ = close_tx_r.send(true);
        let _ = bridge_w.shutdown().await;
    });

    let (app_r, app_w) = tokio::io::split(app);
    (Box::new(app_r), Box::new(app_w))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn x25519_handshake_derives_same_master_and_records_roundtrip() {
        let client = HandshakeKey::generate().unwrap();
        let server = HandshakeKey::generate().unwrap();
        let client_pub = client.public;
        let server_pub = server.public;
        let c_master = client
            .derive_master(server_pub, client_pub, server_pub)
            .unwrap();
        let s_master = server
            .derive_master(client_pub, client_pub, server_pub)
            .unwrap();
        assert_eq!(c_master, s_master);

        let key = derive_connection_key(&c_master, "control-c2s");
        let ct = seal_record(&key, 5, b"hello shuttle".to_vec()).unwrap();
        assert_ne!(ct, b"hello shuttle");
        let pt = open_record(&key, 5, ct.clone()).unwrap();
        assert_eq!(pt, b"hello shuttle");
        // Wrong sequence / tampered ciphertext must fail authentication.
        assert!(open_record(&key, 6, ct).is_err());
    }

    #[test]
    fn hex_roundtrip_and_key_validation() {
        let bytes: Vec<u8> = (0..32).collect();
        let hex = to_hex(&bytes);
        assert_eq!(from_hex(&hex).unwrap(), bytes);
        assert_eq!(parse_pub_key_hex(&hex), Some(bytes.as_slice().try_into().unwrap()));
        assert!(parse_pub_key_hex("abcd").is_none());
        assert!(from_hex("zz").is_none());
    }
}
