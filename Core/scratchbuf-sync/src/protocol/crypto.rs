// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Cryptographic primitives, zeroizing key wrappers, peer IDs, session PSK
//! derivation, and 6-word Short Authentication Strings (SAS) for `ScratchSync` v1.

use blake2::{Blake2s256, Digest};
use core::fmt;
use sha2::Sha256;
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, ZeroizeOnDrop};

use super::error::SyncError;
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

/// Domain separation label for pairing confirmation tag derivation.
const DOMAIN_PAIR_CONFIRM: &[u8] = b"SSY1-CONFIRM-v1";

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

    // Extract 6 consecutive 11-bit big-endian indices (66 bits from digest[0..9]).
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
