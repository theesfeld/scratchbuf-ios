// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Cryptographic primitives, zeroizing key wrappers, peer IDs, session PSK
//! derivation, and 6-word Short Authentication Strings (SAS) for `ScratchSync` v1.

use blake2::{Blake2b512, Blake2s256, Digest};
use core::fmt;
use ml_kem::{
    B32, Decapsulate, DecapsulationKey1024, EncapsulationKey1024, Key, KeyExport, Seed,
    ml_kem_1024::Ciphertext as MlKem1024Ciphertext,
};
use sha2::Sha256;
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, ZeroizeOnDrop};

use super::error::SyncError;
use super::wire::{MLKEM1024_CT_LEN, MLKEM1024_EK_LEN};
use super::wordlist::{SAS_WORDLIST, SAS_WORDLIST_LEN};

/// Exact byte length of X25519 keys, PSKs, pairing nonces, and BLAKE2s/SHA-256 digests.
pub const KEY_LEN: usize = 32;

/// Number of words in a `ScratchSync` v1 Short Authentication String (66 bits).
pub const SAS_WORD_COUNT: usize = 6;

/// Maximum bounded attempts for rejecting an all-zero CSPRNG/keypair draw.
const MAX_KEYGEN_ATTEMPTS: usize = 4;

/// Domain separation label for peer identifier derivation.
const DOMAIN_PEER_ID: &[u8] = b"SSY1-PEERID-v1";

/// Domain separation label for post-pairing session PSK derivation.
const DOMAIN_SESSION_PSK: &[u8] = b"SSY1-PSK-v1";

/// Domain separation label for 6-word SAS derivation.
const DOMAIN_SAS: &[u8] = b"SSY1-SAS-v1";

/// Domain separation label for symmetric 6-word identity safety words.
const DOMAIN_IDENTITY_SAS: &[u8] = b"SSY1-ID-SAS-v1";

/// Domain separation label for pairing confirmation tag derivation.
const DOMAIN_PAIR_CONFIRM: &[u8] = b"SSY1-CONFIRM-v1";

/// Domain separation label for hybrid PQ pairing confirmation tag (`BLAKE2b-512`).
const DOMAIN_PQ_PAIR_CONFIRM: &[u8] = b"SSY1-PQCONFIRM-v2";

/// Domain separation label for hybrid PQ pairwise session PSK (`BLAKE2b-512`).
const DOMAIN_PQ_SESSION_PSK: &[u8] = b"SSY1-PQPSK-v2";

/// Domain separation label for per-session PQ-PFS transport rekey (`BLAKE2b-512`).
const DOMAIN_PQ_TRANSPORT: &[u8] = b"SSY1-PQ-TRANSPORT-v2";

/// Noise pattern used solely to invoke `snow`'s X25519 keypair generator.
const KEYGEN_NOISE_PATTERN: &str = "Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s";

/// Zeroizing 32-byte secret key wrapper (X25519 static secret or CSPRNG seed).
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct SecretKey32([u8; KEY_LEN]);

/// Zeroizing 32-byte Pre-Shared Key wrapper (QR PSK or derived session PSK).
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct Psk32([u8; KEY_LEN]);

/// Zeroizing 32-byte pairing nonce wrapper (`R_i` / `R_r`).
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct Nonce32([u8; KEY_LEN]);

impl fmt::Debug for SecretKey32 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("SecretKey32([REDACTED])")
    }
}

impl fmt::Debug for Psk32 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Psk32([REDACTED])")
    }
}

impl fmt::Debug for Nonce32 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Nonce32([REDACTED])")
    }
}

impl SecretKey32 {
    /// Construct from a 32-byte array, rejecting all-zero keys.
    pub fn from_bytes(bytes: [u8; KEY_LEN]) -> Result<Self, SyncError> {
        if is_all_zero_32(&bytes) {
            return Err(SyncError::WeakKey);
        }
        Ok(Self(bytes))
    }

    /// Construct from a byte slice, rejecting wrong length or all-zero keys.
    pub fn try_from_slice(slice: &[u8]) -> Result<Self, SyncError> {
        let arr: [u8; KEY_LEN] = slice.try_into().map_err(|_| SyncError::InvalidLength)?;
        Self::from_bytes(arr)
    }

    /// Borrow the underlying 32 secret bytes.
    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

impl Psk32 {
    /// Construct from a 32-byte array, rejecting all-zero PSKs.
    pub fn from_bytes(bytes: [u8; KEY_LEN]) -> Result<Self, SyncError> {
        if is_all_zero_32(&bytes) {
            return Err(SyncError::WeakKey);
        }
        Ok(Self(bytes))
    }

    /// Construct from a byte slice, rejecting wrong length or all-zero PSKs.
    pub fn try_from_slice(slice: &[u8]) -> Result<Self, SyncError> {
        let arr: [u8; KEY_LEN] = slice.try_into().map_err(|_| SyncError::InvalidLength)?;
        Self::from_bytes(arr)
    }

    /// Borrow the underlying 32 PSK bytes.
    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

impl Nonce32 {
    /// Construct from a 32-byte array, rejecting all-zero nonces.
    pub fn from_bytes(bytes: [u8; KEY_LEN]) -> Result<Self, SyncError> {
        if is_all_zero_32(&bytes) {
            return Err(SyncError::WeakKey);
        }
        Ok(Self(bytes))
    }

    /// Construct from a byte slice, rejecting wrong length or all-zero nonces.
    pub fn try_from_slice(slice: &[u8]) -> Result<Self, SyncError> {
        let arr: [u8; KEY_LEN] = slice.try_into().map_err(|_| SyncError::InvalidLength)?;
        Self::from_bytes(arr)
    }

    /// Borrow the underlying 32 nonce bytes.
    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

/// Constant-time equality comparison over 32-byte arrays via `subtle`.
pub fn ct_eq_32(a: &[u8; KEY_LEN], b: &[u8; KEY_LEN]) -> bool {
    bool::from(a.ct_eq(b))
}

/// Constant-time check for an all-zero 32-byte key or nonce.
pub fn is_all_zero_32(k: &[u8; KEY_LEN]) -> bool {
    ct_eq_32(k, &[0u8; KEY_LEN])
}

/// Compute SHA-256 over arbitrary bytes.
pub fn sha256(data: &[u8]) -> [u8; KEY_LEN] {
    let mut hasher = Sha256::new();
    hasher.update(data);
    let digest = hasher.finalize();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&digest);
    out
}

/// Encode bytes as lowercase hexadecimal.
pub fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[usize::from(b >> 4)] as char);
        out.push(HEX[usize::from(b & 0x0f)] as char);
    }
    out
}

/// Generate 32 cryptographically secure random bytes from the OS CSPRNG.
pub fn generate_random_32() -> Result<SecretKey32, SyncError> {
    for _ in 0..MAX_KEYGEN_ATTEMPTS {
        let mut buf = [0u8; KEY_LEN];
        getrandom::fill(&mut buf).map_err(|_| SyncError::RngFailure)?;
        if !is_all_zero_32(&buf) {
            return Ok(SecretKey32(buf));
        }
    }
    Err(SyncError::RngFailure)
}

/// Generate an X25519 static identity keypair via `snow::Builder` and the OS CSPRNG.
/// Rejects any all-zero private or public key output.
pub fn generate_identity_keypair() -> Result<(SecretKey32, [u8; KEY_LEN]), SyncError> {
    let params: snow::params::NoiseParams = KEYGEN_NOISE_PATTERN
        .parse()
        .map_err(|_| SyncError::CryptoFailure)?;
    let builder = snow::Builder::new(params);
    for _ in 0..MAX_KEYGEN_ATTEMPTS {
        let mut kp = builder
            .generate_keypair()
            .map_err(|_| SyncError::RngFailure)?;
        let priv_res = SecretKey32::try_from_slice(&kp.private);
        let pub_res: Result<[u8; KEY_LEN], _> = kp.public.as_slice().try_into();
        kp.private.zeroize();
        if let (Ok(sk), Ok(pk)) = (priv_res, pub_res)
            && !is_all_zero_32(&pk)
        {
            return Ok((sk, pk));
        }
    }
    Err(SyncError::WeakKey)
}

/// Compute the canonical 32-char lowercase hex peer ID from a static X25519 public key:
/// `hex(BLAKE2s-256("SSY1-PEERID-v1" || static_pk)[..16])`.
pub fn compute_peer_id(static_pk: &[u8; KEY_LEN]) -> String {
    let mut hasher = Blake2s256::new();
    hasher.update(DOMAIN_PEER_ID);
    hasher.update(static_pk);
    let digest = hasher.finalize();
    hex_encode(&digest[..16])
}

/// Derive the long-lived pairwise session PSK after QR pairing:
/// `BLAKE2s-256("SSY1-PSK-v1" || handshake_hash || qr_psk || r_i || r_r)`.
pub fn derive_session_psk(
    handshake_hash: &[u8],
    qr_psk: &[u8; KEY_LEN],
    r_i: &[u8; KEY_LEN],
    r_r: &[u8; KEY_LEN],
) -> Result<Psk32, SyncError> {
    if handshake_hash.len() != KEY_LEN
        || is_all_zero_32(qr_psk)
        || is_all_zero_32(r_i)
        || is_all_zero_32(r_r)
    {
        return Err(SyncError::WeakKey);
    }
    let mut hasher = Blake2s256::new();
    hasher.update(DOMAIN_SESSION_PSK);
    hasher.update(handshake_hash);
    hasher.update(qr_psk);
    hasher.update(r_i);
    hasher.update(r_r);
    let digest = hasher.finalize();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&digest);
    Psk32::from_bytes(out)
}

/// Derive the 32-byte mutual pairing confirmation tag:
/// `BLAKE2s-256("SSY1-CONFIRM-v1" || handshake_hash || r_i || r_r)`.
pub fn derive_pair_confirm_tag(
    handshake_hash: &[u8],
    r_i: &[u8; KEY_LEN],
    r_r: &[u8; KEY_LEN],
) -> Result<[u8; KEY_LEN], SyncError> {
    if handshake_hash.len() != KEY_LEN || is_all_zero_32(r_i) || is_all_zero_32(r_r) {
        return Err(SyncError::WeakKey);
    }
    let mut hasher = Blake2s256::new();
    hasher.update(DOMAIN_PAIR_CONFIRM);
    hasher.update(handshake_hash);
    hasher.update(r_i);
    hasher.update(r_r);
    let digest = hasher.finalize();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&digest);
    Ok(out)
}

/// Extract 6 consecutive 11-bit big-endian indices from `digest[0..9]` into `SAS_WORDLIST`.
pub(crate) fn words_from_digest(digest: &[u8]) -> [String; SAS_WORD_COUNT] {
    assert!(digest.len() >= 9);
    assert_eq!(SAS_WORDLIST.len(), SAS_WORDLIST_LEN);

    core::array::from_fn(|word_idx| {
        let start_bit = word_idx * 11;
        let mut idx: usize = 0;
        for bit_offset in 0..11 {
            let bit = start_bit + bit_offset;
            let byte = digest[bit / 8];
            let shift = 7 - (bit % 8);
            let bit_val = usize::from((byte >> shift) & 1);
            idx = (idx << 1) | bit_val;
        }
        debug_assert!(idx < SAS_WORDLIST_LEN);
        SAS_WORDLIST[idx].to_owned()
    })
}

/// Derive a deterministic 6-word Short Authentication String (66 bits of entropy)
/// bound to the Noise handshake hash and ordered `(pk_initiator, pk_responder)`.
pub fn derive_sas_words(
    handshake_hash: &[u8],
    pk_i: &[u8; KEY_LEN],
    pk_r: &[u8; KEY_LEN],
) -> [String; SAS_WORD_COUNT] {
    assert_eq!(handshake_hash.len(), KEY_LEN);
    assert_eq!(SAS_WORDLIST.len(), SAS_WORDLIST_LEN);

    let mut hasher = Blake2s256::new();
    hasher.update(DOMAIN_SAS);
    hasher.update(handshake_hash);
    hasher.update(pk_i);
    hasher.update(pk_r);
    let digest = hasher.finalize();

    words_from_digest(&digest)
}

/// Derive symmetric, order-independent 6-word identity safety words over two
/// X25519 static public keys:
/// `BLAKE2s-256("SSY1-ID-SAS-v1" || min(pk_a, pk_b) || max(pk_a, pk_b))`.
pub fn compute_identity_safety_words(
    pk_a: &[u8; KEY_LEN],
    pk_b: &[u8; KEY_LEN],
) -> Result<String, SyncError> {
    if is_all_zero_32(pk_a) || is_all_zero_32(pk_b) {
        return Err(SyncError::WeakKey);
    }
    let (min_pk, max_pk) = if pk_a <= pk_b {
        (pk_a, pk_b)
    } else {
        (pk_b, pk_a)
    };
    let mut hasher = Blake2s256::new();
    hasher.update(DOMAIN_IDENTITY_SAS);
    hasher.update(min_pk);
    hasher.update(max_pk);
    let digest = hasher.finalize();
    Ok(words_from_digest(&digest).join(" "))
}

/// Generate an ephemeral FIPS 203 `ML-KEM-1024` keypair `(dk, ek_bytes)` using the OS CSPRNG.
/// The returned `DecapsulationKey1024` implements `ZeroizeOnDrop`.
pub fn mlkem1024_generate() -> Result<(Box<DecapsulationKey1024>, [u8; MLKEM1024_EK_LEN]), SyncError> {
    let mut raw_seed = [0u8; 64];
    for _ in 0..MAX_KEYGEN_ATTEMPTS {
        getrandom::fill(&mut raw_seed).map_err(|_| SyncError::RngFailure)?;
        if raw_seed.iter().any(|&b| b != 0) {
            let mut seed = Seed::from(raw_seed);
            raw_seed.zeroize();
            let dk = Box::new(DecapsulationKey1024::from_seed(seed));
            seed.zeroize();
            let ek_encoded = dk.encapsulation_key().to_bytes();
            let mut ek_out = [0u8; MLKEM1024_EK_LEN];
            if ek_encoded.len() != MLKEM1024_EK_LEN {
                return Err(SyncError::CryptoFailure);
            }
            ek_out.copy_from_slice(ek_encoded.as_slice());
            return Ok((dk, ek_out));
        }
    }
    raw_seed.zeroize();
    Err(SyncError::RngFailure)
}

/// Validate a 1568-byte FIPS 203 `ML-KEM-1024` encapsulation key and encapsulate a fresh
/// 32-byte shared secret using OS CSPRNG randomness.
pub fn mlkem1024_encapsulate(
    ek_bytes: &[u8],
) -> Result<([u8; MLKEM1024_CT_LEN], [u8; KEY_LEN]), SyncError> {
    if ek_bytes.len() != MLKEM1024_EK_LEN {
        return Err(SyncError::WireFormat);
    }
    let key_arr = Key::<EncapsulationKey1024>::try_from(ek_bytes)
        .map_err(|_| SyncError::WireFormat)?;
    let ek = EncapsulationKey1024::new(&key_arr).map_err(|_| SyncError::CryptoFailure)?;

    let mut m_raw = [0u8; KEY_LEN];
    let mut got_nonzero = false;
    for _ in 0..MAX_KEYGEN_ATTEMPTS {
        getrandom::fill(&mut m_raw).map_err(|_| SyncError::RngFailure)?;
        if !is_all_zero_32(&m_raw) {
            got_nonzero = true;
            break;
        }
    }
    if !got_nonzero {
        m_raw.zeroize();
        return Err(SyncError::RngFailure);
    }
    let mut m_arr = B32::from(m_raw);
    m_raw.zeroize();
    let (ct, mut ss) = ek.encapsulate_deterministic(&m_arr);
    m_arr.zeroize();

    let mut ct_out = [0u8; MLKEM1024_CT_LEN];
    ct_out.copy_from_slice(ct.as_slice());
    let mut ss_out = [0u8; KEY_LEN];
    ss_out.copy_from_slice(ss.as_slice());
    ss.zeroize();
    if is_all_zero_32(&ss_out) {
        return Err(SyncError::WeakKey);
    }
    Ok((ct_out, ss_out))
}

/// Decapsulate a 1568-byte FIPS 203 `ML-KEM-1024` ciphertext with `dk` (constant-time
/// implicit rejection on tampered ciphertext).
pub fn mlkem1024_decapsulate(
    dk: &DecapsulationKey1024,
    ct_bytes: &[u8],
) -> Result<[u8; KEY_LEN], SyncError> {
    if ct_bytes.len() != MLKEM1024_CT_LEN {
        return Err(SyncError::WireFormat);
    }
    let ct_arr = MlKem1024Ciphertext::try_from(ct_bytes).map_err(|_| SyncError::WireFormat)?;
    let mut ss = dk.decapsulate(&ct_arr);
    let mut ss_out = [0u8; KEY_LEN];
    ss_out.copy_from_slice(ss.as_slice());
    ss.zeroize();
    if is_all_zero_32(&ss_out) {
        return Err(SyncError::WeakKey);
    }
    Ok(ss_out)
}

/// Derive the hybrid PQ pairing confirmation tag (`BLAKE2b-512` truncated to 32 bytes):
/// `BLAKE2b-512("SSY1-PQCONFIRM-v2" || h || pq_ss || r_i || r_r)[..32]`.
pub fn derive_pq_pair_confirm_tag(
    handshake_hash: &[u8],
    pq_ss: &[u8; KEY_LEN],
    r_i: &[u8; KEY_LEN],
    r_r: &[u8; KEY_LEN],
) -> Result<[u8; KEY_LEN], SyncError> {
    if handshake_hash.len() != KEY_LEN
        || is_all_zero_32(pq_ss)
        || is_all_zero_32(r_i)
        || is_all_zero_32(r_r)
    {
        return Err(SyncError::WeakKey);
    }
    let mut hasher = Blake2b512::new();
    hasher.update(DOMAIN_PQ_PAIR_CONFIRM);
    hasher.update(handshake_hash);
    hasher.update(pq_ss);
    hasher.update(r_i);
    hasher.update(r_r);
    let mut digest = hasher.finalize();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&digest[..KEY_LEN]);
    digest.as_mut_slice().zeroize();
    Ok(out)
}

/// Derive the hybrid PQ long-lived pairwise session PSK (`BLAKE2b-512` truncated to 32 bytes):
/// `BLAKE2b-512("SSY1-PQPSK-v2" || h || qr_or_pake_psk || pq_ss || ek_sha || ct_sha || r_i || r_r)[..32]`.
pub fn derive_pq_session_psk(
    handshake_hash: &[u8],
    qr_or_pake_psk: &[u8; KEY_LEN],
    pq_ss: &[u8; KEY_LEN],
    ek_sha: &[u8; KEY_LEN],
    ct_sha: &[u8; KEY_LEN],
    r_i: &[u8; KEY_LEN],
    r_r: &[u8; KEY_LEN],
) -> Result<Psk32, SyncError> {
    if handshake_hash.len() != KEY_LEN
        || is_all_zero_32(qr_or_pake_psk)
        || is_all_zero_32(pq_ss)
        || is_all_zero_32(r_i)
        || is_all_zero_32(r_r)
    {
        return Err(SyncError::WeakKey);
    }
    let mut hasher = Blake2b512::new();
    hasher.update(DOMAIN_PQ_SESSION_PSK);
    hasher.update(handshake_hash);
    hasher.update(qr_or_pake_psk);
    hasher.update(pq_ss);
    hasher.update(ek_sha);
    hasher.update(ct_sha);
    hasher.update(r_i);
    hasher.update(r_r);
    let mut digest = hasher.finalize();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&digest[..KEY_LEN]);
    digest.as_mut_slice().zeroize();
    let res = Psk32::from_bytes(out);
    out.zeroize();
    res
}

/// Derive per-session directional PQ-PFS Noise transport cipher keys `(k_i2r, k_r2i)`:
/// `material[64] = BLAKE2b-512("SSY1-PQ-TRANSPORT-v2" || h || pq_ss || k_bind_i || k_bind_r || ek_sha || ct_sha)`.
pub fn derive_pq_transport_keys(
    handshake_hash: &[u8],
    pq_ss: &[u8; KEY_LEN],
    k_bind_i: &[u8; KEY_LEN],
    k_bind_r: &[u8; KEY_LEN],
    ek_sha: &[u8; KEY_LEN],
    ct_sha: &[u8; KEY_LEN],
) -> Result<([u8; KEY_LEN], [u8; KEY_LEN]), SyncError> {
    if handshake_hash.len() != KEY_LEN
        || is_all_zero_32(pq_ss)
        || is_all_zero_32(k_bind_i)
        || is_all_zero_32(k_bind_r)
    {
        return Err(SyncError::WeakKey);
    }
    let mut hasher = Blake2b512::new();
    hasher.update(DOMAIN_PQ_TRANSPORT);
    hasher.update(handshake_hash);
    hasher.update(pq_ss);
    hasher.update(k_bind_i);
    hasher.update(k_bind_r);
    hasher.update(ek_sha);
    hasher.update(ct_sha);
    let mut material = hasher.finalize();
    let mut k_i2r = [0u8; KEY_LEN];
    let mut k_r2i = [0u8; KEY_LEN];
    k_i2r.copy_from_slice(&material[..KEY_LEN]);
    k_r2i.copy_from_slice(&material[KEY_LEN..]);
    material.as_mut_slice().zeroize();
    if is_all_zero_32(&k_i2r) || is_all_zero_32(&k_r2i) {
        k_i2r.zeroize();
        k_r2i.zeroize();
        return Err(SyncError::WeakKey);
    }
    Ok((k_i2r, k_r2i))
}
