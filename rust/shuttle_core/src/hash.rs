//! A fast, streaming, non-cryptographic 128-bit hash used for chunk integrity
//! and quick file fingerprints. TCP + Ethernet already provide link/transport
//! checksums, so this only needs to be sensitive, not collision-resistant
//! against adversaries.

const K1: u64 = 0x9E37_79B1_85EB_CA87;
const K2: u64 = 0xC2B2_AE3D_27D4_EB4F;

#[inline]
fn round(h: u64, k: u64) -> u64 {
    let mut h = h ^ k.wrapping_mul(K2);
    h = h.rotate_left(31);
    h = h.wrapping_mul(K1);
    h ^= h >> 29;
    h
}

#[derive(Clone)]
pub struct Hasher {
    s: [u64; 4],
    buf: [u8; 32],
    buf_len: usize,
    total: u64,
}

impl Default for Hasher {
    fn default() -> Self {
        Self::new()
    }
}

impl Hasher {
    pub fn new() -> Self {
        Hasher {
            s: [K1, K2, K1 ^ K2, K1.wrapping_add(K2)],
            buf: [0u8; 32],
            buf_len: 0,
            total: 0,
        }
    }

    pub fn update(&mut self, mut data: &[u8]) {
        self.total = self.total.wrapping_add(data.len() as u64);

        if self.buf_len > 0 {
            let need = 32 - self.buf_len;
            let take = need.min(data.len());
            self.buf[self.buf_len..self.buf_len + take].copy_from_slice(&data[..take]);
            self.buf_len += take;
            data = &data[take..];
            if self.buf_len == 32 {
                let block = self.buf;
                self.absorb(&block);
                self.buf_len = 0;
            }
        }

        while data.len() >= 32 {
            let mut block = [0u8; 32];
            block.copy_from_slice(&data[..32]);
            self.absorb(&block);
            data = &data[32..];
        }

        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.buf_len = data.len();
        }
    }

    #[inline]
    fn absorb(&mut self, block: &[u8; 32]) {
        for i in 0..4 {
            let mut w = [0u8; 8];
            w.copy_from_slice(&block[i * 8..i * 8 + 8]);
            self.s[i] = round(self.s[i], u64::from_le_bytes(w));
        }
    }

    pub fn finalize(&self) -> String {
        let mut h = self.s[0] ^ self.s[1].rotate_left(13) ^ self.s[2].rotate_left(27)
            ^ self.s[3].rotate_left(37);
        h = round(h, self.total);
        let mut tail = 0u64;
        for (i, b) in self.buf[..self.buf_len].iter().enumerate() {
            tail ^= (*b as u64).rotate_left((i as u32 % 8) * 8);
        }
        h = round(h, tail);
        let mut g = h ^ K2;
        g = round(g, self.s[0] ^ self.s[3]);
        g = round(g, self.total.rotate_left(17));
        g ^= g >> 33;
        format!("{:016x}{:016x}", h, g)
    }
}

pub fn hash_bytes(data: &[u8]) -> String {
    let mut h = Hasher::new();
    h.update(data);
    h.finalize()
}
