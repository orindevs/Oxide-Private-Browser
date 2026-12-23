//! Small, dependency-free cryptographic primitives for local data
//! (vault, LAN sync bundles). SHA-256, HMAC-SHA256, PBKDF2-HMAC-SHA256
//! and ChaCha20, composed as encrypt-then-MAC.
//!
//! Why hand-rolled: oxide-core deliberately depends only on serde_json
//! (see Cargo.toml) so the core stays trivially buildable offline and
//! engine-agnostic. These are textbook constructions verified against
//! published test vectors (FIPS 180-4, RFC 4231, RFC 7914, RFC 8439)
//! in the tests below — but they are NOT a substitute for an audited
//! library. Limits to know before shipping:
//! - No side-channel hardening beyond constant-time tag comparison;
//!   table-free ARX/hash code, but no formal constant-time guarantee.
//! - ChaCha20+HMAC is encrypt-then-MAC, not an AEAD standard; the
//!   composition here (independent subkeys, MAC over AAD+nonce+ct,
//!   verify-before-decrypt) is the safe textbook form.
//! - PBKDF2 is memory-soft; Argon2id would be preferable for the vault
//!   if a vetted crate is ever admitted. Iteration counts compensate.
//! - `random_bytes` uses the OS RNG on Unix (`/dev/urandom`). On other
//!   platforms it falls back to a time/pid-seeded xorshift, which is
//!   NOT cryptographic — the Windows shell must supply OS entropy
//!   (BCryptGenRandom) before vault/sync ship there.

use crate::error::{DataError, Result};

// ---------------------------------------------------------------- SHA-256

const SHA256_K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/// One-shot SHA-256 (FIPS 180-4).
pub fn sha256(data: &[u8]) -> [u8; 32] {
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut msg = Vec::with_capacity(data.len() + 72);
    msg.extend_from_slice(data);
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());

    for block in msg.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([block[4 * i], block[4 * i + 1], block[4 * i + 2], block[4 * i + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let (mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh) =
            (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]);
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(SHA256_K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g; g = f; f = e;
            e = d.wrapping_add(t1);
            d = c; c = b; b = a;
            a = t1.wrapping_add(t2);
        }
        for (slot, v) in h.iter_mut().zip([a, b, c, d, e, f, g, hh]) {
            *slot = slot.wrapping_add(v);
        }
    }
    let mut out = [0u8; 32];
    for (i, word) in h.iter().enumerate() {
        out[4 * i..4 * i + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

// ------------------------------------------------------------------- HMAC

/// HMAC-SHA256 (RFC 2104). Keys longer than the 64-byte block are hashed.
pub fn hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut block = [0u8; 64];
    if key.len() > 64 {
        block[..32].copy_from_slice(&sha256(key));
    } else {
        block[..key.len()].copy_from_slice(key);
    }
    let mut inner = Vec::with_capacity(64 + msg.len());
    inner.extend(block.iter().map(|b| b ^ 0x36));
    inner.extend_from_slice(msg);
    let inner_hash = sha256(&inner);
    let mut outer = Vec::with_capacity(64 + 32);
    outer.extend(block.iter().map(|b| b ^ 0x5c));
    outer.extend_from_slice(&inner_hash);
    sha256(&outer)
}

/// HMAC over concatenated parts without building one big buffer by hand.
pub fn hmac_sha256_parts(key: &[u8], parts: &[&[u8]]) -> [u8; 32] {
    let mut buf = Vec::new();
    for p in parts {
        buf.extend_from_slice(p);
    }
    hmac_sha256(key, &buf)
}

// ----------------------------------------------------------------- PBKDF2

/// PBKDF2-HMAC-SHA256 (RFC 8018). `iterations` must be >= 1 (clamped).
pub fn pbkdf2_hmac_sha256(password: &[u8], salt: &[u8], iterations: u32, out_len: usize) -> Vec<u8> {
    let iterations = iterations.max(1);
    let mut out = Vec::with_capacity(out_len);
    let mut block_index: u32 = 1;
    while out.len() < out_len {
        let mut msg = Vec::with_capacity(salt.len() + 4);
        msg.extend_from_slice(salt);
        msg.extend_from_slice(&block_index.to_be_bytes());
        let mut u = hmac_sha256(password, &msg);
        let mut t = u;
        for _ in 1..iterations {
            u = hmac_sha256(password, &u);
            for i in 0..32 {
                t[i] ^= u[i];
            }
        }
        out.extend_from_slice(&t);
        block_index += 1;
    }
    out.truncate(out_len);
    out
}

/// Derive a 32-byte key from a password + salt.
pub fn derive_key(password: &str, salt: &[u8], iterations: u32) -> [u8; 32] {
    let v = pbkdf2_hmac_sha256(password.as_bytes(), salt, iterations, 32);
    let mut k = [0u8; 32];
    k.copy_from_slice(&v);
    k
}

// ---------------------------------------------------------------- ChaCha20

fn quarter_round(s: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize) {
    s[a] = s[a].wrapping_add(s[b]); s[d] ^= s[a]; s[d] = s[d].rotate_left(16);
    s[c] = s[c].wrapping_add(s[d]); s[b] ^= s[c]; s[b] = s[b].rotate_left(12);
    s[a] = s[a].wrapping_add(s[b]); s[d] ^= s[a]; s[d] = s[d].rotate_left(8);
    s[c] = s[c].wrapping_add(s[d]); s[b] ^= s[c]; s[b] = s[b].rotate_left(7);
}

fn chacha20_block(key: &[u8; 32], nonce: &[u8; 12], counter: u32) -> [u8; 64] {
    let le = |b: &[u8]| u32::from_le_bytes([b[0], b[1], b[2], b[3]]);
    let mut state = [0u32; 16];
    state[0] = 0x6170_7865; state[1] = 0x3320_646e;
    state[2] = 0x7962_2d32; state[3] = 0x6b20_6574;
    for i in 0..8 {
        state[4 + i] = le(&key[4 * i..4 * i + 4]);
    }
    state[12] = counter;
    for i in 0..3 {
        state[13 + i] = le(&nonce[4 * i..4 * i + 4]);
    }
    let mut work = state;
    for _ in 0..10 {
        quarter_round(&mut work, 0, 4, 8, 12);
        quarter_round(&mut work, 1, 5, 9, 13);
        quarter_round(&mut work, 2, 6, 10, 14);
        quarter_round(&mut work, 3, 7, 11, 15);
        quarter_round(&mut work, 0, 5, 10, 15);
        quarter_round(&mut work, 1, 6, 11, 12);
        quarter_round(&mut work, 2, 7, 8, 13);
        quarter_round(&mut work, 3, 4, 9, 14);
    }
    let mut out = [0u8; 64];
    for i in 0..16 {
        out[4 * i..4 * i + 4].copy_from_slice(&work[i].wrapping_add(state[i]).to_le_bytes());
    }
    out
}

/// ChaCha20 stream XOR (RFC 8439, 96-bit nonce, 32-bit counter).
/// Encryption and decryption are the same operation. NEVER reuse a
/// (key, nonce) pair for two messages — `encrypt_then_mac` callers must
/// supply a fresh random nonce per message.
pub fn chacha20_xor(key: &[u8; 32], nonce: &[u8; 12], initial_counter: u32, data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len());
    let mut counter = initial_counter;
    for chunk in data.chunks(64) {
        let keystream = chacha20_block(key, nonce, counter);
        counter = counter.wrapping_add(1);
        out.extend(chunk.iter().zip(keystream.iter()).map(|(a, b)| a ^ b));
    }
    out
}

// ------------------------------------------------------- encrypt-then-MAC

/// Blob layout: `nonce(12) || ciphertext || tag(32)`.
pub const SEALED_OVERHEAD: usize = 12 + 32;

fn subkeys(key: &[u8; 32]) -> ([u8; 32], [u8; 32]) {
    (
        hmac_sha256(key, b"oxide-enc-v1"),
        hmac_sha256(key, b"oxide-mac-v1"),
    )
}

fn tag_for(mac_key: &[u8; 32], aad: &[u8], nonce: &[u8; 12], ciphertext: &[u8]) -> [u8; 32] {
    hmac_sha256_parts(
        mac_key,
        &[
            b"oxide-etm-v1",
            &(aad.len() as u64).to_be_bytes(),
            aad,
            nonce,
            &(ciphertext.len() as u64).to_be_bytes(),
            ciphertext,
        ],
    )
}

/// Seal `plaintext` under `key` with a caller-supplied fresh `nonce`.
/// `aad` is authenticated but not encrypted (bind blobs to a context,
/// e.g. b"oxide-vault-v1", so they can't be swapped between features).
pub fn encrypt_then_mac(key: &[u8; 32], nonce: &[u8; 12], plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
    let (enc_key, mac_key) = subkeys(key);
    let ciphertext = chacha20_xor(&enc_key, nonce, 0, plaintext);
    let tag = tag_for(&mac_key, aad, nonce, &ciphertext);
    let mut blob = Vec::with_capacity(SEALED_OVERHEAD + ciphertext.len());
    blob.extend_from_slice(nonce);
    blob.extend_from_slice(&ciphertext);
    blob.extend_from_slice(&tag);
    blob
}

/// Seal with a fresh OS-random nonce.
pub fn seal(key: &[u8; 32], plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
    let r = random_bytes(12);
    let mut nonce = [0u8; 12];
    nonce.copy_from_slice(&r);
    encrypt_then_mac(key, &nonce, plaintext, aad)
}

/// Open a sealed blob. The tag is verified (constant-time) BEFORE any
/// decryption; any tampering, wrong key or wrong AAD is one opaque
/// error so callers can't build a decryption oracle out of error kinds.
pub fn decrypt_then_mac(key: &[u8; 32], blob: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
    if blob.len() < SEALED_OVERHEAD {
        return Err(DataError::Invalid("sealed blob too short".into()));
    }
    let (nonce_bytes, rest) = blob.split_at(12);
    let (ciphertext, tag) = rest.split_at(rest.len() - 32);
    let mut nonce = [0u8; 12];
    nonce.copy_from_slice(nonce_bytes);
    let (enc_key, mac_key) = subkeys(key);
    let expected = tag_for(&mac_key, aad, &nonce, ciphertext);
    if !constant_time_eq(&expected, tag) {
        return Err(DataError::Invalid("authentication failed".into()));
    }
    Ok(chacha20_xor(&enc_key, &nonce, 0, ciphertext))
}

/// Lengths are not secret here (tags are fixed-size); contents are
/// compared without early exit.
pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for i in 0..a.len() {
        diff |= a[i] ^ b[i];
    }
    diff == 0
}

// ------------------------------------------------------------------- misc

/// OS randomness on Unix; see module docs for the non-Unix caveat.
pub fn random_bytes(n: usize) -> Vec<u8> {
    #[cfg(unix)]
    {
        use std::io::Read;
        let mut buf = vec![0u8; n];
        if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
            if f.read_exact(&mut buf).is_ok() {
                return buf;
            }
        }
    }
    // Fallback (non-Unix, or urandom unavailable): xorshift64* seeded
    // from time + pid + a stack address. NOT cryptographic; exists so
    // functionality degrades instead of crashing. See module docs.
    use std::time::{SystemTime, UNIX_EPOCH};
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0x9e37_79b9_7f4a_7c15);
    let stack = &n as *const usize as u64;
    let mut state = nanos ^ ((std::process::id() as u64) << 32) ^ stack.rotate_left(17) | 1;
    let mut out = Vec::with_capacity(n);
    while out.len() < n {
        state ^= state >> 12;
        state ^= state << 25;
        state ^= state >> 27;
        out.extend_from_slice(&state.wrapping_mul(0x2545_f491_4f6c_dd1d).to_le_bytes());
    }
    out.truncate(n);
    out
}

/// Best-effort overwrite of secret bytes before dropping them. (The
/// compiler may still have copied them; this is hygiene, not a proof.)
pub fn wipe(buf: &mut [u8]) {
    for b in buf.iter_mut() {
        // SAFETY: b is a valid, aligned u8 reference.
        unsafe { std::ptr::write_volatile(b, 0) }
    }
    std::hint::black_box(buf);
}

pub fn to_hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn from_hex(s: &str) -> Result<Vec<u8>> {
    let s = s.trim();
    if s.len() % 2 != 0 {
        return Err(DataError::Invalid("odd-length hex".into()));
    }
    let val = |c: u8| -> Result<u8> {
        match c {
            b'0'..=b'9' => Ok(c - b'0'),
            b'a'..=b'f' => Ok(c - b'a' + 10),
            b'A'..=b'F' => Ok(c - b'A' + 10),
            _ => Err(DataError::Invalid("non-hex character".into())),
        }
    };
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(s.len() / 2);
    for pair in bytes.chunks_exact(2) {
        out.push((val(pair[0])? << 4) | val(pair[1])?);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_vectors() {
        // FIPS 180-4 examples.
        assert_eq!(
            to_hex(&sha256(b"")),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            to_hex(&sha256(b"abc")),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        assert_eq!(
            to_hex(&sha256(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        );
        // One million 'a' (multi-block + length encoding).
        assert_eq!(
            to_hex(&sha256(&vec![b'a'; 1_000_000])),
            "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
        );
    }

    #[test]
    fn hmac_vectors() {
        // RFC 4231 test case 1.
        assert_eq!(
            to_hex(&hmac_sha256(&[0x0b; 20], b"Hi There")),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        );
        // RFC 4231 test case 2.
        assert_eq!(
            to_hex(&hmac_sha256(b"Jefe", b"what do ya want for nothing?")),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        );
        // RFC 4231 test case 6 (key longer than block size).
        assert_eq!(
            to_hex(&hmac_sha256(
                &[0xaa; 131],
                b"Test Using Larger Than Block-Size Key - Hash Key First"
            )),
            "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"
        );
    }

    #[test]
    fn pbkdf2_vectors() {
        // RFC 7914 §11 PBKDF2-HMAC-SHA256 vectors.
        assert_eq!(
            to_hex(&pbkdf2_hmac_sha256(b"password", b"salt", 1, 32)),
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
        );
        assert_eq!(
            to_hex(&pbkdf2_hmac_sha256(b"password", b"salt", 2, 32)),
            "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"
        );
        assert_eq!(
            to_hex(&pbkdf2_hmac_sha256(b"password", b"salt", 4096, 32)),
            "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a"
        );
        // Longer output extends, never changes the prefix.
        let long = pbkdf2_hmac_sha256(b"password", b"salt", 1, 64);
        assert_eq!(to_hex(&long[..32]), to_hex(&pbkdf2_hmac_sha256(b"password", b"salt", 1, 32)));
    }

    #[test]
    fn chacha20_vectors() {
        // All-zero key/nonce keystream (widely published vector).
        let ks = chacha20_xor(&[0; 32], &[0; 12], 0, &[0u8; 64]);
        assert_eq!(
            to_hex(&ks[..32]),
            "76b8e0ada0f13d90405d6ae55386bd28bdd219b8a08ded1aa836efcc8b770dc7"
        );
        // RFC 8439 §2.4.2 encryption example.
        let mut key = [0u8; 32];
        for (i, b) in key.iter_mut().enumerate() {
            *b = i as u8;
        }
        let nonce = [0, 0, 0, 0, 0, 0, 0, 0x4a, 0, 0, 0, 0];
        let plaintext = b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
        let ct = chacha20_xor(&key, &nonce, 1, plaintext);
        assert_eq!(to_hex(&ct[..16]), "6e2e359a2568f98041ba0728dd0d6981");
        assert_eq!(chacha20_xor(&key, &nonce, 1, &ct), plaintext.to_vec());
    }

    #[test]
    fn encrypt_then_mac_roundtrip_and_tamper() {
        let key = derive_key("correct horse", b"salt0123456789ab", 100);
        let blob = seal(&key, b"secret message", b"ctx");
        assert_eq!(decrypt_then_mac(&key, &blob, b"ctx").unwrap(), b"secret message");
        // Empty and multi-block plaintexts.
        for pt in [Vec::new(), vec![7u8; 5000]] {
            let b = seal(&key, &pt, b"");
            assert_eq!(decrypt_then_mac(&key, &b, b"").unwrap(), pt);
        }
        // Fresh nonce per seal: same plaintext seals differently.
        assert_ne!(seal(&key, b"x", b""), seal(&key, b"x", b""));
        // Tamper ciphertext, tag, nonce; wrong key; wrong AAD; truncation.
        for i in [0, 12, blob.len() - 1] {
            let mut bad = blob.clone();
            bad[i] ^= 1;
            assert!(decrypt_then_mac(&key, &bad, b"ctx").is_err(), "byte {i}");
        }
        let wrong = derive_key("wrong horse", b"salt0123456789ab", 100);
        assert!(decrypt_then_mac(&wrong, &blob, b"ctx").is_err());
        assert!(decrypt_then_mac(&key, &blob, b"other").is_err());
        assert!(decrypt_then_mac(&key, &blob[..20], b"ctx").is_err());
    }

    #[test]
    fn hex_and_random_and_wipe() {
        assert_eq!(from_hex("00ffAB").unwrap(), vec![0, 255, 171]);
        assert!(from_hex("0").is_err());
        assert!(from_hex("zz").is_err());
        assert_eq!(to_hex(&[0xde, 0xad]), "dead");
        let a = random_bytes(32);
        assert_eq!(a.len(), 32);
        assert_ne!(a, random_bytes(32));
        let mut secret = vec![1u8, 2, 3];
        wipe(&mut secret);
        assert_eq!(secret, vec![0, 0, 0]);
        assert!(constant_time_eq(b"abc", b"abc"));
        assert!(!constant_time_eq(b"abc", b"abd"));
        assert!(!constant_time_eq(b"abc", b"abcd"));
    }
}
