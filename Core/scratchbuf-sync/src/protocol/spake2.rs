// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! RFC 9382 SPAKE2 over `edwards25519` for 6-digit PIN pairing in `ScratchSync` v1.
//!
//! Derives a 32-byte `pake_psk` and an 83-byte Noise prologue binding the SPAKE2
//! transcript `(pA, pB)` directly into the subsequent `Noise_XXpsk3` handshake.

#![forbid(unsafe_code)]

use core::fmt;

use curve25519_dalek::edwards::{CompressedEdwardsY, EdwardsPoint};
use curve25519_dalek::scalar::Scalar;
use curve25519_dalek::traits::IsIdentity;
use sha2::{Digest, Sha256};
use zeroize::{Zeroize, ZeroizeOnDrop};

use super::crypto::{KEY_LEN, Psk32};
use super::error::SyncError;

/// Exact ASCII digit length of a `ScratchSync` pairing PIN.
pub const PAKE_PIN_LEN: usize = 6;

/// Wire tag prefixing a 33-byte SPAKE2 public share message (`0x03 || 32B point`).
pub const PAKE_FRAME_TAG: u8 = 0x03;

/// Exact wire byte length of a SPAKE2 message (`1B tag + 32B CompressedEdwardsY`).
pub const PAKE_MSG_LEN: usize = 33;

/// Fixed 19-byte prefix of the 83-byte PAKE-bound `Noise_XXpsk3` v2 prologue.
pub const PAKE_NOISE_PROLOGUE_PREFIX: &[u8] = b"ScratchSync-v2-pake";

/// Exact byte length of the PAKE-bound Noise prologue (`19B prefix + 32B pA + 32B pB`).
pub const PAKE_PROLOGUE_LEN: usize = 83;

/// Role-bound RFC 9382 Initiator identity (`ID_A`).
const ID_A: &[u8] = b"ScratchSync-v1-PAKE-I";

/// Role-bound RFC 9382 Responder identity (`ID_B`).
const ID_B: &[u8] = b"ScratchSync-v1-PAKE-R";

/// Domain labels for expanding a 6-digit PIN into a 64-byte wide scalar input.
const DOMAIN_PIN_W0: &[u8] = b"SSY1-SPAKE2-w-0";
const DOMAIN_PIN_W1: &[u8] = b"SSY1-SPAKE2-w-1";

/// Rejection-sampling upper bound for uniform 6-digit PINs (`4_294 * 1_000_000 <= u32::MAX`).
const PIN_REJECTION_LIMIT: u32 = 4_294_000_000;

/// Maximum bounded CSPRNG attempts for rejection sampling or non-zero scalar draw.
const MAX_RNG_ATTEMPTS: usize = 64;

/// RFC 9382 Appendix A compressed `edwards25519` generator point `M`.
const RFC9382_M_BYTES: [u8; KEY_LEN] = [
    0xd0, 0x48, 0x03, 0x2c, 0x6e, 0xa0, 0xb6, 0xd6,
    0x97, 0xdd, 0xc2, 0xe8, 0x6b, 0xda, 0x85, 0xa3,
    0x3a, 0xda, 0xc9, 0x20, 0xf1, 0xbf, 0x18, 0xe1,
    0xb0, 0xc6, 0xd1, 0x66, 0xa5, 0xce, 0xcd, 0xaf,
];

/// RFC 9382 Appendix A compressed `edwards25519` generator point `N`.
const RFC9382_N_BYTES: [u8; KEY_LEN] = [
    0xd3, 0xbf, 0xb5, 0x18, 0xf4, 0x4f, 0x34, 0x30,
    0xf2, 0x9d, 0x0c, 0x92, 0xaf, 0x50, 0x38, 0x65,
    0xa1, 0xed, 0x32, 0x81, 0xdc, 0x69, 0xb3, 0x5d,
    0xd8, 0x68, 0xba, 0x85, 0xf8, 0x86, 0xc4, 0xab,
];

/// Generate a uniform CSPRNG 6-digit ASCII pairing PIN with zero modulo bias.
pub fn generate_pairing_pin() -> Result<[u8; PAKE_PIN_LEN], SyncError> {
    let mut raw = [0u8; 4];
    for _ in 0..MAX_RNG_ATTEMPTS {
        getrandom::fill(&mut raw).map_err(|_| SyncError::RngFailure)?;
        let candidate = u32::from_le_bytes(raw);
        if candidate < PIN_REJECTION_LIMIT {
            let mut val = candidate % 1_000_000;
            let mut out = [b'0'; PAKE_PIN_LEN];
            for idx in (0..PAKE_PIN_LEN).rev() {
                out[idx] = b'0' + (val % 10) as u8;
                val /= 10;
            }
            raw.zeroize();
            return Ok(out);
        }
    }
    raw.zeroize();
    Err(SyncError::RngFailure)
}

/// Validate that `pin` consists of exactly 6 ASCII digits (`'0'..='9'`).
pub fn validate_pin(pin: &[u8]) -> Result<(), SyncError> {
    if pin.len() != PAKE_PIN_LEN || !pin.iter().all(u8::is_ascii_digit) {
        return Err(SyncError::InvalidArgument);
    }
    Ok(())
}

/// Derive a non-zero `edwards25519` scalar `w` from a validated 6-digit ASCII PIN
/// using two domain-separated SHA-256 blocks reduced mod `L`.
fn pin_to_scalar(pin: &[u8]) -> Result<Scalar, SyncError> {
    validate_pin(pin)?;
    let mut wide = [0u8; 64];

    let mut h0 = Sha256::new();
    h0.update(DOMAIN_PIN_W0);
    h0.update(pin);
    wide[..32].copy_from_slice(&h0.finalize());

    let mut h1 = Sha256::new();
    h1.update(DOMAIN_PIN_W1);
    h1.update(pin);
    wide[32..].copy_from_slice(&h1.finalize());

    let w = Scalar::from_bytes_mod_order_wide(&wide);
    wide.zeroize();
    if w == Scalar::ZERO {
        return Err(SyncError::WeakKey);
    }
    Ok(w)
}

/// Draw a uniform non-zero `edwards25519` scalar from 64 CSPRNG bytes.
fn random_nonzero_scalar() -> Result<Scalar, SyncError> {
    let mut wide = [0u8; 64];
    for _ in 0..MAX_RNG_ATTEMPTS {
        getrandom::fill(&mut wide).map_err(|_| SyncError::RngFailure)?;
        let s = Scalar::from_bytes_mod_order_wide(&wide);
        wide.zeroize();
        if s != Scalar::ZERO {
            return Ok(s);
        }
    }
    Err(SyncError::RngFailure)
}

/// Decompress and sanity-check RFC 9382 constant point `M`.
fn point_m() -> Result<EdwardsPoint, SyncError> {
    let pt = CompressedEdwardsY(RFC9382_M_BYTES)
        .decompress()
        .ok_or(SyncError::CryptoFailure)?;
    assert!(!pt.is_small_order());
    Ok(pt)
}

/// Decompress and sanity-check RFC 9382 constant point `N`.
fn point_n() -> Result<EdwardsPoint, SyncError> {
    let pt = CompressedEdwardsY(RFC9382_N_BYTES)
        .decompress()
        .ok_or(SyncError::CryptoFailure)?;
    assert!(!pt.is_small_order());
    Ok(pt)
}

/// Parse a 33-byte wire PAKE share (`0x03 || CompressedEdwardsY`) and reject
/// invalid encodings or small-order points per RFC 9382 §3.2.
fn decode_and_validate_peer_share(peer_msg: &[u8]) -> Result<([u8; KEY_LEN], EdwardsPoint), SyncError> {
    if peer_msg.len() != PAKE_MSG_LEN || peer_msg[0] != PAKE_FRAME_TAG {
        return Err(SyncError::WireFormat);
    }
    let mut share_bytes = [0u8; KEY_LEN];
    share_bytes.copy_from_slice(&peer_msg[1..PAKE_MSG_LEN]);
    let peer_pt = CompressedEdwardsY(share_bytes)
        .decompress()
        .ok_or(SyncError::CryptoFailure)?;
    if peer_pt.is_small_order() {
        return Err(SyncError::CryptoFailure);
    }
    Ok((share_bytes, peer_pt))
}

/// Append `len(item) as u64 LE || item` to the RFC 9382 §3.3 transcript hasher.
fn hash_lp(hasher: &mut Sha256, item: &[u8]) {
    let len_le = (item.len() as u64).to_le_bytes();
    hasher.update(len_le);
    hasher.update(item);
}

/// Compute `SHA-256(TT)` per RFC 9382 §3.3 over `(ID_A, ID_B, pA, pB, K, w_be)`.
fn derive_pake_psk(
    p_a: &[u8; KEY_LEN],
    p_b: &[u8; KEY_LEN],
    k_bytes: &[u8; KEY_LEN],
    w: &Scalar,
) -> Result<[u8; KEY_LEN], SyncError> {
    let mut w_be = w.to_bytes();
    w_be.reverse();

    let mut hasher = Sha256::new();
    hash_lp(&mut hasher, ID_A);
    hash_lp(&mut hasher, ID_B);
    hash_lp(&mut hasher, p_a);
    hash_lp(&mut hasher, p_b);
    hash_lp(&mut hasher, k_bytes);
    hash_lp(&mut hasher, &w_be);
    w_be.zeroize();

    let digest = hasher.finalize();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&digest);
    // Validate non-zero PSK.
    let _ = Psk32::from_bytes(out)?;
    Ok(out)
}

/// Build the 83-byte Noise prologue `b"ScratchSync-v1-pake" || pA || pB`.
fn build_pake_prologue(p_a: &[u8; KEY_LEN], p_b: &[u8; KEY_LEN]) -> [u8; PAKE_PROLOGUE_LEN] {
    assert_eq!(PAKE_NOISE_PROLOGUE_PREFIX.len() + KEY_LEN + KEY_LEN, PAKE_PROLOGUE_LEN);
    let mut prologue = [0u8; PAKE_PROLOGUE_LEN];
    let prefix_len = PAKE_NOISE_PROLOGUE_PREFIX.len();
    prologue[..prefix_len].copy_from_slice(PAKE_NOISE_PROLOGUE_PREFIX);
    prologue[prefix_len..prefix_len + KEY_LEN].copy_from_slice(p_a);
    prologue[prefix_len + KEY_LEN..].copy_from_slice(p_b);
    prologue
}

/// Encode a 32-byte compressed point with the `0x03` wire tag prefix.
fn encode_pake_msg(share: &[u8; KEY_LEN]) -> [u8; PAKE_MSG_LEN] {
    let mut msg = [0u8; PAKE_MSG_LEN];
    msg[0] = PAKE_FRAME_TAG;
    msg[1..PAKE_MSG_LEN].copy_from_slice(share);
    msg
}

/// RFC 9382 SPAKE2 (`edwards25519`) session state, explicitly zeroizing all
/// secret scalars and derived key material on drop.
#[derive(Zeroize, ZeroizeOnDrop)]
pub struct PakeState {
    is_initiator: bool,
    consumed: bool,
    has_result: bool,
    ephemeral: Scalar,
    w: Scalar,
    local_share: [u8; KEY_LEN],
    derived_psk: [u8; KEY_LEN],
    derived_prologue: [u8; PAKE_PROLOGUE_LEN],
}

impl fmt::Debug for PakeState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("PakeState([REDACTED])")
    }
}

impl PakeState {
    /// Start an Initiator SPAKE2 exchange from a 6-digit ASCII PIN.
    ///
    /// Returns `(state, msg33)` where `msg33 = 0x03 || compress(x*G + w*M)`.
    pub fn new_initiator(pin: &[u8]) -> Result<(Self, [u8; PAKE_MSG_LEN]), SyncError> {
        let w = pin_to_scalar(pin)?;
        let x = random_nonzero_scalar()?;
        let m_pt = point_m()?;
        let p_a = (EdwardsPoint::mul_base(&x) + w * m_pt).compress().to_bytes();
        let msg = encode_pake_msg(&p_a);
        let state = Self {
            is_initiator: true,
            consumed: false,
            has_result: false,
            ephemeral: x,
            w,
            local_share: p_a,
            derived_psk: [0u8; KEY_LEN],
            derived_prologue: [0u8; PAKE_PROLOGUE_LEN],
        };
        Ok((state, msg))
    }

    /// Complete an Initiator SPAKE2 exchange using the Responder's 33-byte share `msg_b`.
    ///
    /// Returns `(pake_psk, prologue_83)` and immediately scrubs ephemeral scalars.
    pub fn finish_initiator(
        &mut self,
        peer_msg: &[u8],
    ) -> Result<(Psk32, [u8; PAKE_PROLOGUE_LEN]), SyncError> {
        if !self.is_initiator || self.consumed {
            return Err(SyncError::InvalidState);
        }
        let (p_b, peer_pt) = decode_and_validate_peer_share(peer_msg)?;
        let n_pt = point_n()?;
        let unblinded = peer_pt - self.w * n_pt;
        if unblinded.is_small_order() {
            return Err(SyncError::CryptoFailure);
        }
        let k_pt = (self.ephemeral * unblinded).mul_by_cofactor();
        if k_pt.is_identity() {
            return Err(SyncError::CryptoFailure);
        }
        let mut k_bytes = k_pt.compress().to_bytes();
        let psk_res = derive_pake_psk(&self.local_share, &p_b, &k_bytes, &self.w);
        k_bytes.zeroize();
        let mut psk_bytes = psk_res?;
        let psk = Psk32::from_bytes(psk_bytes)?;
        psk_bytes.zeroize();

        let prologue = build_pake_prologue(&self.local_share, &p_b);

        // Immediately zeroize secret scalars after single use.
        self.ephemeral.zeroize();
        self.w.zeroize();
        self.consumed = true;
        Ok((psk, prologue))
    }

    /// Start and compute a Responder SPAKE2 exchange from a 6-digit ASCII PIN
    /// and the Initiator's 33-byte share `peer_msg`.
    ///
    /// Returns `(state, msg33)` where `msg33 = 0x03 || compress(y*G + w*N)`.
    /// Retrieve `(pake_psk, prologue_83)` via [`Self::finish_responder`].
    pub fn new_responder(
        pin: &[u8],
        peer_msg: &[u8],
    ) -> Result<(Self, [u8; PAKE_MSG_LEN]), SyncError> {
        let mut w = pin_to_scalar(pin)?;
        let (p_a, peer_pt) = decode_and_validate_peer_share(peer_msg)?;
        let m_pt = point_m()?;
        let unblinded = peer_pt - w * m_pt;
        if unblinded.is_small_order() {
            w.zeroize();
            return Err(SyncError::CryptoFailure);
        }

        let mut y = random_nonzero_scalar()?;
        let n_pt = point_n()?;
        let p_b = (EdwardsPoint::mul_base(&y) + w * n_pt).compress().to_bytes();
        let k_pt = (y * unblinded).mul_by_cofactor();
        if k_pt.is_identity() {
            y.zeroize();
            w.zeroize();
            return Err(SyncError::CryptoFailure);
        }
        let mut k_bytes = k_pt.compress().to_bytes();
        let psk_res = derive_pake_psk(&p_a, &p_b, &k_bytes, &w);
        k_bytes.zeroize();
        y.zeroize();
        w.zeroize();
        let derived_psk = psk_res?;
        let derived_prologue = build_pake_prologue(&p_a, &p_b);
        let msg = encode_pake_msg(&p_b);

        let state = Self {
            is_initiator: false,
            consumed: false,
            has_result: true,
            ephemeral: Scalar::ZERO,
            w: Scalar::ZERO,
            local_share: p_b,
            derived_psk,
            derived_prologue,
        };
        Ok((state, msg))
    }

    /// Retrieve the Responder's derived `(pake_psk, prologue_83)` once and scrub
    /// the stored PSK from the state.
    pub fn finish_responder(&mut self) -> Result<(Psk32, [u8; PAKE_PROLOGUE_LEN]), SyncError> {
        if self.is_initiator || !self.has_result || self.consumed {
            return Err(SyncError::InvalidState);
        }
        let psk = Psk32::from_bytes(self.derived_psk)?;
        let prologue = self.derived_prologue;
        self.derived_psk.zeroize();
        self.has_result = false;
        self.consumed = true;
        Ok((psk, prologue))
    }
}
