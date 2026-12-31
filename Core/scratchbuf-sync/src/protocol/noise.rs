// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Noise Protocol Framework state machines for `ScratchSync` v1:
//! - `PairingSession`: `Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s` (QR pairing + SAS + PSK derivation)
//! - `SyncSession`: `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s` (zero 0-RTT, deferred PSK, rekeying)

use std::time::{Duration, Instant};

use curve25519_dalek::montgomery::MontgomeryPoint;
use ml_kem::DecapsulationKey1024;
use snow::{HandshakeState, TransportState};
use zeroize::{Zeroize, ZeroizeOnDrop};

pub use super::crypto::compute_identity_safety_words;
use super::crypto::{
    KEY_LEN, Nonce32, Psk32, SAS_WORD_COUNT, SecretKey32, compute_peer_id, ct_eq_32,
    derive_pq_pair_confirm_tag, derive_pq_session_psk, derive_pq_transport_keys, derive_sas_words,
    generate_random_32, is_all_zero_32, mlkem1024_decapsulate, mlkem1024_encapsulate,
    mlkem1024_generate, sha256,
};
use super::error::SyncError;
use super::spake2::{PAKE_NOISE_PROLOGUE_PREFIX, PAKE_PROLOGUE_LEN};
use super::wire::{
    MAX_HANDSHAKE_FRAME_BYTES, MAX_SESSION_BYTES, MAX_TRANSPORT_FRAME_BYTES,
    MIN_HANDSHAKE_FRAME_BYTES, MIN_TRANSPORT_FRAME_BYTES, MLKEM1024_CT_LEN, MLKEM1024_EK_LEN,
    MsgType, NOISE_TAG_LEN, PQ_KEM_MSG_LEN, REKEY_BYTE_THRESHOLD, REKEY_FRAME_THRESHOLD,
    SSY1_HEADER_LEN, Ssy1Header, decode_ssy1_frame, encode_ssy1_frame,
};

/// Noise pattern for initial QR or SPAKE2 pairing.
pub const NOISE_PAIR_PATTERN: &str = "Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s";

/// Noise prologue binding the pairing handshake to `ScratchSync` v2 (hybrid PQ mandatory).
pub const NOISE_PAIR_PROLOGUE: &[u8] = b"ScratchSync-v2-pair";

/// Noise pattern for recurring paired-peer sync sessions.
pub const NOISE_SYNC_PATTERN: &str = "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s";

/// Noise prologue binding sync sessions to `ScratchSync` v2 (per-session PQ-PFS mandatory).
pub const NOISE_SYNC_PROLOGUE: &[u8] = b"ScratchSync-v2-sync";

/// Exact encrypted wire length of a `PAIR_PQ_EK` or `PAIR_PQ_CT` frame (`20 + 1568 + 16`).
pub const PAIR_PQ_FRAME_LEN: usize = SSY1_HEADER_LEN + MLKEM1024_EK_LEN + NOISE_TAG_LEN;

/// Exact encrypted wire length of a `PQ_KEM_EK` or `PQ_KEM_CT` frame (`20 + 1600 + 16`).
pub const SYNC_PQ_FRAME_LEN: usize = SSY1_HEADER_LEN + PQ_KEM_MSG_LEN + NOISE_TAG_LEN;

/// PSK modifier slot for `XXpsk3` in `snow`.
const XXPSK3_SLOT: u8 = 3;

/// PSK modifier slot for `IKpsk2` in `snow`.
const IKPSK2_SLOT_U8: u8 = 2;

/// PSK modifier slot for `IKpsk2` `HandshakeState::set_psk` in `snow`.
const IKPSK2_SLOT_USIZE: usize = 2;

/// Monotonic lifetime of a QR pairing session (120 seconds).
pub const PAIRING_TTL_SECS: u64 = 120;

/// Maximum failed handshake/verification attempts before a pairing session locks out.
pub const PAIRING_MAX_FAILURES: u8 = 3;

/// Role of a peer in a Noise handshake.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// Initiator (QR scanner during pairing; outbound dialer during sync).
    Initiator,
    /// Responder (QR displayer during pairing; inbound listener during sync).
    Responder,
}

/// Finalized credentials emitted upon mutually confirmed QR pairing.
#[derive(Debug, Clone)]
pub struct PairedPeerCredentials {
    /// Canonical 32-char lowercase hex peer ID.
    pub peer_id: String,
    /// Remote peer's static X25519 public key.
    pub remote_pk: [u8; KEY_LEN],
    /// Derived long-lived pairwise session PSK (zeroized on drop; distinct from `qr_psk`).
    pub session_psk: Psk32,
    /// 6-word Short Authentication String (66 bits of entropy).
    pub sas_words: [String; SAS_WORD_COUNT],
}

enum PairNoiseState {
    Handshake(Box<HandshakeState>),
    Transport(Box<TransportState>),
    Completed,
    Failed,
}

/// Ephemeral secrets inside `PairingSession` explicitly zeroized on drop.
#[derive(Zeroize, ZeroizeOnDrop)]
struct PairSecrets {
    qr_psk: Psk32,
    handshake_hash: [u8; KEY_LEN],
    local_nonce: Nonce32,
    remote_nonce: Option<Nonce32>,
    pq_ss: [u8; KEY_LEN],
    pq_ek_sha: [u8; KEY_LEN],
    pq_ct_sha: [u8; KEY_LEN],
}

/// Type alias for [`PairingSession`] matching PAKE/QR pairing terminology.
pub type PairSession = PairingSession;

/// QR or SPAKE2 PIN Pairing session using `Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`
/// upgraded with mandatory ephemeral FIPS 203 `ML-KEM-1024` hybrid key agreement.
pub struct PairingSession {
    role: Role,
    created_at: Instant,
    failed_attempts: u8,
    local_pk: [u8; KEY_LEN],
    expected_remote_pk: Option<[u8; KEY_LEN]>,
    remote_pk: Option<[u8; KEY_LEN]>,
    secrets: PairSecrets,
    pq_dk: Option<Box<DecapsulationKey1024>>,
    pq_completed: bool,
    local_confirmed: bool,
    remote_confirmed: bool,
    send_seq: u64,
    recv_seq: u64,
    state: PairNoiseState,
}

impl PairingSession {
    /// Construct a QR pairing Initiator (the device scanning the QR code).
    pub fn new_initiator(
        local_priv: &SecretKey32,
        local_pub: &[u8; KEY_LEN],
        expected_remote_pk: &[u8; KEY_LEN],
        qr_psk: &Psk32,
    ) -> Result<Self, SyncError> {
        if is_all_zero_32(local_pub) || is_all_zero_32(expected_remote_pk) {
            return Err(SyncError::WeakKey);
        }
        if ct_eq_32(local_pub, expected_remote_pk) {
            return Err(SyncError::CryptoFailure);
        }
        let params: snow::params::NoiseParams = NOISE_PAIR_PATTERN
            .parse()
            .map_err(|_| SyncError::CryptoFailure)?;
        let hs = snow::Builder::new(params)
            .prologue(NOISE_PAIR_PROLOGUE)
            .map_err(|_| SyncError::CryptoFailure)?
            .local_private_key(local_priv.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .psk(XXPSK3_SLOT, qr_psk.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .build_initiator()
            .map_err(|_| SyncError::CryptoFailure)?;
        let local_nonce = Nonce32::from_bytes(*generate_random_32()?.as_bytes())?;
        Ok(Self {
            role: Role::Initiator,
            created_at: Instant::now(),
            failed_attempts: 0,
            local_pk: *local_pub,
            expected_remote_pk: Some(*expected_remote_pk),
            remote_pk: None,
            secrets: PairSecrets {
                qr_psk: qr_psk.clone(),
                handshake_hash: [0u8; KEY_LEN],
                local_nonce,
                remote_nonce: None,
                pq_ss: [0u8; KEY_LEN],
                pq_ek_sha: [0u8; KEY_LEN],
                pq_ct_sha: [0u8; KEY_LEN],
            },
            pq_dk: None,
            pq_completed: false,
            local_confirmed: false,
            remote_confirmed: false,
            send_seq: 0,
            recv_seq: 0,
            state: PairNoiseState::Handshake(Box::new(hs)),
        })
    }

    /// Construct a QR pairing Responder (the device displaying the QR code).
    pub fn new_responder(
        local_priv: &SecretKey32,
        local_pub: &[u8; KEY_LEN],
        qr_psk: &Psk32,
    ) -> Result<Self, SyncError> {
        if is_all_zero_32(local_pub) {
            return Err(SyncError::WeakKey);
        }
        let params: snow::params::NoiseParams = NOISE_PAIR_PATTERN
            .parse()
            .map_err(|_| SyncError::CryptoFailure)?;
        let hs = snow::Builder::new(params)
            .prologue(NOISE_PAIR_PROLOGUE)
            .map_err(|_| SyncError::CryptoFailure)?
            .local_private_key(local_priv.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .psk(XXPSK3_SLOT, qr_psk.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .build_responder()
            .map_err(|_| SyncError::CryptoFailure)?;
        let local_nonce = Nonce32::from_bytes(*generate_random_32()?.as_bytes())?;
        Ok(Self {
            role: Role::Responder,
            created_at: Instant::now(),
            failed_attempts: 0,
            local_pk: *local_pub,
            expected_remote_pk: None,
            remote_pk: None,
            secrets: PairSecrets {
                qr_psk: qr_psk.clone(),
                handshake_hash: [0u8; KEY_LEN],
                local_nonce,
                remote_nonce: None,
                pq_ss: [0u8; KEY_LEN],
                pq_ek_sha: [0u8; KEY_LEN],
                pq_ct_sha: [0u8; KEY_LEN],
            },
            pq_dk: None,
            pq_completed: false,
            local_confirmed: false,
            remote_confirmed: false,
            send_seq: 0,
            recv_seq: 0,
            state: PairNoiseState::Handshake(Box::new(hs)),
        })
    }

    /// Construct a SPAKE2-bound pairing Initiator (`Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`).
    ///
    /// Unlike QR pairing, the remote static public key is not known ahead of time;
    /// authentication is enforced by the SPAKE2-derived `pake_psk` and 83-byte transcript
    /// prologue `b"ScratchSync-v1-pake" || pA || pB`.
    pub fn new_pake_initiator(
        local_sk: &[u8; KEY_LEN],
        pake_psk: &[u8; KEY_LEN],
        prologue: &[u8],
    ) -> Result<Self, SyncError> {
        Self::new_pake_session(Role::Initiator, local_sk, pake_psk, prologue)
    }

    /// Construct a SPAKE2-bound pairing Responder (`Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`).
    pub fn new_pake_responder(
        local_sk: &[u8; KEY_LEN],
        pake_psk: &[u8; KEY_LEN],
        prologue: &[u8],
    ) -> Result<Self, SyncError> {
        Self::new_pake_session(Role::Responder, local_sk, pake_psk, prologue)
    }

    /// Shared constructor for SPAKE2-bound `XXpsk3` sessions.
    fn new_pake_session(
        role: Role,
        local_sk: &[u8; KEY_LEN],
        pake_psk: &[u8; KEY_LEN],
        prologue: &[u8],
    ) -> Result<Self, SyncError> {
        if prologue.len() != PAKE_PROLOGUE_LEN {
            return Err(SyncError::InvalidLength);
        }
        if !prologue.starts_with(PAKE_NOISE_PROLOGUE_PREFIX) {
            return Err(SyncError::InvalidArgument);
        }
        let sk = SecretKey32::from_bytes(*local_sk)?;
        let psk = Psk32::from_bytes(*pake_psk)?;
        let local_pub = MontgomeryPoint::mul_base_clamped(*sk.as_bytes()).to_bytes();
        if is_all_zero_32(&local_pub) {
            return Err(SyncError::WeakKey);
        }
        let params: snow::params::NoiseParams = NOISE_PAIR_PATTERN
            .parse()
            .map_err(|_| SyncError::CryptoFailure)?;
        let builder = snow::Builder::new(params)
            .prologue(prologue)
            .map_err(|_| SyncError::CryptoFailure)?
            .local_private_key(sk.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .psk(XXPSK3_SLOT, psk.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?;
        let hs = match role {
            Role::Initiator => builder
                .build_initiator()
                .map_err(|_| SyncError::CryptoFailure)?,
            Role::Responder => builder
                .build_responder()
                .map_err(|_| SyncError::CryptoFailure)?,
        };
        let local_nonce = Nonce32::from_bytes(*generate_random_32()?.as_bytes())?;
        Ok(Self {
            role,
            created_at: Instant::now(),
            failed_attempts: 0,
            local_pk: local_pub,
            expected_remote_pk: None,
            remote_pk: None,
            secrets: PairSecrets {
                qr_psk: psk,
                handshake_hash: [0u8; KEY_LEN],
                local_nonce,
                remote_nonce: None,
                pq_ss: [0u8; KEY_LEN],
                pq_ek_sha: [0u8; KEY_LEN],
                pq_ct_sha: [0u8; KEY_LEN],
            },
            pq_dk: None,
            pq_completed: false,
            local_confirmed: false,
            remote_confirmed: false,
            send_seq: 0,
            recv_seq: 0,
            state: PairNoiseState::Handshake(Box::new(hs)),
        })
    }

    /// Check TTL and failure budget before any pairing operation.
    fn check_active(&self) -> Result<(), SyncError> {
        if matches!(self.state, PairNoiseState::Failed | PairNoiseState::Completed) {
            return Err(SyncError::InvalidState);
        }
        if self.failed_attempts >= PAIRING_MAX_FAILURES {
            return Err(SyncError::TooManyAttempts);
        }
        if self.created_at.elapsed() > Duration::from_secs(PAIRING_TTL_SECS) {
            return Err(SyncError::HandshakeExpired);
        }
        Ok(())
    }

    /// Record a failed attempt and transition to `Failed` when the limit is reached.
    fn record_failure(&mut self, err: SyncError) -> SyncError {
        self.failed_attempts = self.failed_attempts.saturating_add(1);
        if self.failed_attempts >= PAIRING_MAX_FAILURES {
            self.state = PairNoiseState::Failed;
            return SyncError::TooManyAttempts;
        }
        err
    }

    /// Return `true` when the `XXpsk3` handshake is complete and transport is active.
    pub fn is_handshake_done(&self) -> bool {
        matches!(self.state, PairNoiseState::Transport(_))
    }

    /// Write the next Noise `XXpsk3` handshake message (empty payload).
    pub fn write_handshake(&mut self, out: &mut [u8]) -> Result<usize, SyncError> {
        self.check_active()?;
        let PairNoiseState::Handshake(hs) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        if !hs.is_my_turn() {
            return Err(SyncError::InvalidState);
        }
        // Initiator verifies remote static PK before sending msg 3:
        // - QR pairing enforces exact match against `expected_remote_pk`.
        // - PAKE pairing has `expected_remote_pk == None` and enforces non-zero, non-self PK.
        if self.role == Role::Initiator
            && let Some(rs) = hs.get_remote_static()
        {
            let rs_arr: [u8; KEY_LEN] = rs.try_into().map_err(|_| SyncError::CryptoFailure)?;
            if is_all_zero_32(&rs_arr) || ct_eq_32(&rs_arr, &self.local_pk) {
                self.state = PairNoiseState::Failed;
                return Err(SyncError::CryptoFailure);
            }
            if let Some(expected) = self.expected_remote_pk
                && !ct_eq_32(&rs_arr, &expected)
            {
                self.state = PairNoiseState::Failed;
                return Err(SyncError::CryptoFailure);
            }
        }
        let n = hs
            .write_message(&[], out)
            .map_err(|_| SyncError::BufferTooSmall)?;
        if hs.is_handshake_finished() {
            self.promote_to_transport()?;
        }
        Ok(n)
    }

    /// Read the next Noise `XXpsk3` handshake message and verify expected QR PK immediately.
    pub fn read_handshake(&mut self, msg: &[u8]) -> Result<(), SyncError> {
        self.check_active()?;
        if msg.len() < MIN_HANDSHAKE_FRAME_BYTES || msg.len() > MAX_HANDSHAKE_FRAME_BYTES {
            return Err(self.record_failure(SyncError::WireFormat));
        }
        let mut payload_buf = [0u8; MAX_HANDSHAKE_FRAME_BYTES];
        let (finished, maybe_rs) = {
            let PairNoiseState::Handshake(hs) = &mut self.state else {
                return Err(SyncError::InvalidState);
            };
            if hs.is_my_turn() {
                return Err(SyncError::InvalidState);
            }
            let Ok(payload_len) = hs.read_message(msg, &mut payload_buf) else {
                return Err(self.record_failure(SyncError::CryptoFailure));
            };
            if payload_len != 0 {
                return Err(self.record_failure(SyncError::WireFormat));
            }
            let rs_opt = match hs.get_remote_static() {
                Some(rs) => {
                    let arr: [u8; KEY_LEN] = match rs.try_into() {
                        Ok(a) => a,
                        Err(_) => return Err(self.record_failure(SyncError::CryptoFailure)),
                    };
                    Some(arr)
                }
                None => None,
            };
            (hs.is_handshake_finished(), rs_opt)
        };

        if let Some(rs_arr) = maybe_rs {
            if is_all_zero_32(&rs_arr) || ct_eq_32(&rs_arr, &self.local_pk) {
                self.state = PairNoiseState::Failed;
                return Err(SyncError::CryptoFailure);
            }
            // Initiator verifies remote_static == expected_qr_pk right after msg 2 (before msg 3).
            if let Some(expected) = self.expected_remote_pk
                && !ct_eq_32(&rs_arr, &expected)
            {
                self.state = PairNoiseState::Failed;
                return Err(SyncError::CryptoFailure);
            }
            self.remote_pk = Some(rs_arr);
        }

        if finished {
            self.promote_to_transport()?;
        }
        Ok(())
    }

    /// Capture the handshake hash and promote `HandshakeState` -> `TransportState`.
    fn promote_to_transport(&mut self) -> Result<(), SyncError> {
        let prev = core::mem::replace(&mut self.state, PairNoiseState::Failed);
        let PairNoiseState::Handshake(hs) = prev else {
            return Err(SyncError::InvalidState);
        };
        let rs_slice = hs.get_remote_static().ok_or(SyncError::CryptoFailure)?;
        let rs_arr: [u8; KEY_LEN] = rs_slice.try_into().map_err(|_| SyncError::CryptoFailure)?;
        if is_all_zero_32(&rs_arr) || ct_eq_32(&rs_arr, &self.local_pk) {
            return Err(SyncError::CryptoFailure);
        }
        if let Some(expected) = self.expected_remote_pk
            && !ct_eq_32(&rs_arr, &expected)
        {
            return Err(SyncError::CryptoFailure);
        }
        let hh = hs.get_handshake_hash();
        if hh.len() != KEY_LEN {
            return Err(SyncError::CryptoFailure);
        }
        self.secrets.handshake_hash.copy_from_slice(hh);
        self.remote_pk = Some(rs_arr);
        let transport = hs
            .into_transport_mode()
            .map_err(|_| SyncError::CryptoFailure)?;
        self.state = PairNoiseState::Transport(Box::new(transport));
        Ok(())
    }

    /// Compute the deterministic 6-word SAS once the `XXpsk3` handshake completes.
    pub fn sas_words(&self) -> Result<[String; SAS_WORD_COUNT], SyncError> {
        if !self.is_handshake_done() {
            return Err(SyncError::InvalidState);
        }
        let remote_pk = self.remote_pk.ok_or(SyncError::InvalidState)?;
        let (pk_i, pk_r) = match self.role {
            Role::Initiator => (&self.local_pk, &remote_pk),
            Role::Responder => (&remote_pk, &self.local_pk),
        };
        Ok(derive_sas_words(&self.secrets.handshake_hash, pk_i, pk_r))
    }

    /// Ordered `(r_i, r_r)` pairing nonces once `remote_nonce` has been received.
    fn ordered_nonces(&self) -> Result<(&[u8; KEY_LEN], &[u8; KEY_LEN]), SyncError> {
        let remote = self
            .secrets
            .remote_nonce
            .as_ref()
            .ok_or(SyncError::InvalidState)?;
        Ok(match self.role {
            Role::Initiator => (self.secrets.local_nonce.as_bytes(), remote.as_bytes()),
            Role::Responder => (remote.as_bytes(), self.secrets.local_nonce.as_bytes()),
        })
    }

    /// Initiator: generate ephemeral FIPS 203 `ML-KEM-1024` `(dk, ek)`, store `dk` and
    /// `SHA-256(ek)`, and return an encrypted `PAIR_PQ_EK` (`0x05`, 1568 B) frame.
    ///
    /// Must be called after `PAIR_NONCE` exchange and before `PAIR_CONFIRM`.
    pub fn build_pq_ek_frame(&mut self) -> Result<Vec<u8>, SyncError> {
        self.check_active()?;
        if !self.is_handshake_done()
            || self.role != Role::Initiator
            || self.pq_completed
            || self.pq_dk.is_some()
            || self.secrets.remote_nonce.is_none()
        {
            return Err(SyncError::InvalidState);
        }
        let (dk, ek) = mlkem1024_generate()?;
        let ek_sha = sha256(&ek);

        let mut ssy1_plain = Vec::with_capacity(SSY1_HEADER_LEN + MLKEM1024_EK_LEN);
        let mut out = vec![0u8; PAIR_PQ_FRAME_LEN];
        let enc_res: Result<usize, SyncError> = (|| {
            let PairNoiseState::Transport(transport) = &mut self.state else {
                return Err(SyncError::InvalidState);
            };
            encode_ssy1_frame(MsgType::PairPqEk, 0, self.send_seq, &ek, &mut ssy1_plain)?;
            transport
                .write_message(&ssy1_plain, &mut out)
                .map_err(|_| SyncError::CryptoFailure)
        })();
        ssy1_plain.zeroize();
        let n = enc_res?;
        out.truncate(n);
        self.pq_dk = Some(dk);
        self.secrets.pq_ek_sha = ek_sha;
        self.send_seq = self
            .send_seq
            .checked_add(1)
            .ok_or(SyncError::LimitExceeded)?;
        Ok(out)
    }

    /// Responder: decrypt `PAIR_PQ_EK` (`0x05`), validate FIPS 203 `ek`, encapsulate
    /// `(ct, pq_ss)`, mark `pq_completed = true`, and return encrypted `PAIR_PQ_CT` (`0x06`).
    pub fn process_pq_ek_and_build_ct_frame(
        &mut self,
        ek_frame: &[u8],
    ) -> Result<Vec<u8>, SyncError> {
        self.check_active()?;
        if !self.is_handshake_done()
            || self.role != Role::Responder
            || self.pq_completed
            || self.secrets.remote_nonce.is_none()
        {
            return Err(SyncError::InvalidState);
        }
        if ek_frame.len() < MIN_TRANSPORT_FRAME_BYTES || ek_frame.len() > MAX_TRANSPORT_FRAME_BYTES
        {
            return Err(self.record_failure(SyncError::WireFormat));
        }

        let mut plain_buf = vec![0u8; ek_frame.len()];
        let mut ssy1_plain = Vec::with_capacity(SSY1_HEADER_LEN + MLKEM1024_CT_LEN);
        let mut out = vec![0u8; PAIR_PQ_FRAME_LEN];

        let result: Result<usize, SyncError> = (|| {
            let plain_len = {
                let PairNoiseState::Transport(transport) = &mut self.state else {
                    return Err(SyncError::InvalidState);
                };
                match transport.read_message(ek_frame, &mut plain_buf) {
                    Ok(n) => n,
                    Err(_) => return Err(self.record_failure(SyncError::CryptoFailure)),
                }
            };
            let (header, payload) = decode_ssy1_frame(&plain_buf[..plain_len], self.recv_seq)?;
            self.recv_seq = self
                .recv_seq
                .checked_add(1)
                .ok_or(SyncError::LimitExceeded)?;
            if header.msg_type != MsgType::PairPqEk || payload.len() != MLKEM1024_EK_LEN {
                return Err(self.record_failure(SyncError::WireFormat));
            }
            let ek_sha = sha256(payload);
            let (ct, mut pq_ss) = match mlkem1024_encapsulate(payload) {
                Ok(v) => v,
                Err(e) => return Err(self.record_failure(e)),
            };
            let ct_sha = sha256(&ct);

            let write_res = {
                let PairNoiseState::Transport(transport) = &mut self.state else {
                    pq_ss.zeroize();
                    return Err(SyncError::InvalidState);
                };
                encode_ssy1_frame(MsgType::PairPqCt, 0, self.send_seq, &ct, &mut ssy1_plain)?;
                transport
                    .write_message(&ssy1_plain, &mut out)
                    .map_err(|_| SyncError::CryptoFailure)
            };
            let n = match write_res {
                Ok(n) => n,
                Err(e) => {
                    pq_ss.zeroize();
                    return Err(e);
                }
            };
            self.secrets.pq_ss = pq_ss;
            pq_ss.zeroize();
            self.secrets.pq_ek_sha = ek_sha;
            self.secrets.pq_ct_sha = ct_sha;
            self.pq_completed = true;
            self.send_seq = self
                .send_seq
                .checked_add(1)
                .ok_or(SyncError::LimitExceeded)?;
            Ok(n)
        })();

        plain_buf.zeroize();
        ssy1_plain.zeroize();
        let n = result?;
        out.truncate(n);
        Ok(out)
    }

    /// Initiator: decrypt `PAIR_PQ_CT` (`0x06`), decapsulate `pq_ss`, immediately zeroize `dk`,
    /// store `pq_ss` + `SHA-256(ct)`, and mark `pq_completed = true`.
    pub fn process_pq_ct_frame(&mut self, ct_frame: &[u8]) -> Result<(), SyncError> {
        self.check_active()?;
        if !self.is_handshake_done()
            || self.role != Role::Initiator
            || self.pq_completed
            || self.pq_dk.is_none()
        {
            return Err(SyncError::InvalidState);
        }
        if ct_frame.len() < MIN_TRANSPORT_FRAME_BYTES || ct_frame.len() > MAX_TRANSPORT_FRAME_BYTES
        {
            return Err(self.record_failure(SyncError::WireFormat));
        }

        let mut plain_buf = vec![0u8; ct_frame.len()];
        let result: Result<(), SyncError> = (|| {
            let plain_len = {
                let PairNoiseState::Transport(transport) = &mut self.state else {
                    return Err(SyncError::InvalidState);
                };
                match transport.read_message(ct_frame, &mut plain_buf) {
                    Ok(n) => n,
                    Err(_) => return Err(self.record_failure(SyncError::CryptoFailure)),
                }
            };
            let (header, payload) = decode_ssy1_frame(&plain_buf[..plain_len], self.recv_seq)?;
            self.recv_seq = self
                .recv_seq
                .checked_add(1)
                .ok_or(SyncError::LimitExceeded)?;
            if header.msg_type != MsgType::PairPqCt || payload.len() != MLKEM1024_CT_LEN {
                return Err(self.record_failure(SyncError::WireFormat));
            }
            let dk = self.pq_dk.take().ok_or(SyncError::InvalidState)?;
            let mut pq_ss = mlkem1024_decapsulate(&dk, payload)?;
            drop(dk);
            self.secrets.pq_ss = pq_ss;
            pq_ss.zeroize();
            self.secrets.pq_ct_sha = sha256(payload);
            self.pq_completed = true;
            Ok(())
        })();

        plain_buf.zeroize();
        result
    }

    /// Encrypt a post-handshake pairing `SSY1` frame (`PairNonce` or `PairConfirm`).
    ///
    /// - For `PairNonce`: pass an empty payload to transmit the internally generated
    ///   CSPRNG nonce, or a 32-byte non-zero nonce to override it.
    /// - For `PairConfirm`: requires `remote_nonce` AND completed `ML-KEM-1024` PQ exchange
    ///   (anti-downgrade gate), records local confirmation, and transmits the 32-byte
    ///   hybrid `BLAKE2b-512` confirmation tag.
    pub fn encrypt_frame(
        &mut self,
        msg_type: MsgType,
        flags: u16,
        payload: &[u8],
        out: &mut [u8],
    ) -> Result<usize, SyncError> {
        self.check_active()?;
        if !self.is_handshake_done() {
            return Err(SyncError::InvalidState);
        }
        let mut effective_payload: [u8; KEY_LEN] = match msg_type {
            MsgType::PairNonce => {
                if payload.is_empty() {
                    *self.secrets.local_nonce.as_bytes()
                } else {
                    let custom = Nonce32::try_from_slice(payload)?;
                    self.secrets.local_nonce = custom;
                    *self.secrets.local_nonce.as_bytes()
                }
            }
            MsgType::PairConfirm => {
                if !self.pq_completed {
                    return Err(SyncError::InvalidState);
                }
                let (r_i, r_r) = self.ordered_nonces()?;
                let tag = derive_pq_pair_confirm_tag(
                    &self.secrets.handshake_hash,
                    &self.secrets.pq_ss,
                    r_i,
                    r_r,
                )?;
                self.local_confirmed = true;
                tag
            }
            _ => return Err(SyncError::WireFormat),
        };

        let mut ssy1_plain = Vec::with_capacity(SSY1_HEADER_LEN + KEY_LEN);
        let result: Result<usize, SyncError> = (|| {
            let PairNoiseState::Transport(transport) = &mut self.state else {
                return Err(SyncError::InvalidState);
            };
            encode_ssy1_frame(msg_type, flags, self.send_seq, &effective_payload, &mut ssy1_plain)?;
            if out.len() < ssy1_plain.len() + NOISE_TAG_LEN {
                return Err(SyncError::BufferTooSmall);
            }
            let n = transport
                .write_message(&ssy1_plain, out)
                .map_err(|_| SyncError::CryptoFailure)?;
            self.send_seq = self
                .send_seq
                .checked_add(1)
                .ok_or(SyncError::LimitExceeded)?;
            Ok(n)
        })();
        effective_payload.zeroize();
        ssy1_plain.zeroize();
        result
    }

    /// Decrypt and validate an incoming post-handshake pairing `SSY1` frame (`PairNonce` or `PairConfirm`).
    pub fn decrypt_frame(
        &mut self,
        ciphertext: &[u8],
    ) -> Result<(Ssy1Header, Vec<u8>), SyncError> {
        self.check_active()?;
        if ciphertext.len() < MIN_TRANSPORT_FRAME_BYTES
            || ciphertext.len() > MAX_TRANSPORT_FRAME_BYTES
        {
            return Err(self.record_failure(SyncError::WireFormat));
        }
        let mut plain_buf = vec![0u8; ciphertext.len()];
        let result: Result<(Ssy1Header, Vec<u8>), SyncError> = (|| {
            let plain_len = {
                let PairNoiseState::Transport(transport) = &mut self.state else {
                    return Err(SyncError::InvalidState);
                };
                match transport.read_message(ciphertext, &mut plain_buf) {
                    Ok(n) => n,
                    Err(_) => return Err(self.record_failure(SyncError::CryptoFailure)),
                }
            };
            let (header, payload) = decode_ssy1_frame(&plain_buf[..plain_len], self.recv_seq)?;
            match header.msg_type {
                MsgType::PairNonce => {
                    if self.secrets.remote_nonce.is_some() {
                        return Err(SyncError::InvalidState);
                    }
                    let remote_nonce = Nonce32::try_from_slice(payload)?;
                    self.secrets.remote_nonce = Some(remote_nonce);
                }
                MsgType::PairConfirm => {
                    if !self.pq_completed {
                        return Err(SyncError::InvalidState);
                    }
                    let (r_i, r_r) = self.ordered_nonces()?;
                    let expected = derive_pq_pair_confirm_tag(
                        &self.secrets.handshake_hash,
                        &self.secrets.pq_ss,
                        r_i,
                        r_r,
                    )?;
                    let got: [u8; KEY_LEN] = payload.try_into().map_err(|_| SyncError::WireFormat)?;
                    if !ct_eq_32(&got, &expected) {
                        return Err(self.record_failure(SyncError::CryptoFailure));
                    }
                    self.remote_confirmed = true;
                }
                _ => return Err(SyncError::WireFormat),
            }
            self.recv_seq = self
                .recv_seq
                .checked_add(1)
                .ok_or(SyncError::LimitExceeded)?;
            Ok((header, payload.to_vec()))
        })();
        plain_buf.zeroize();
        result
    }

    /// Finalize pairing once nonces, `ML-KEM-1024` PQ key agreement, and mutual SAS
    /// confirmation have all completed. Zeroizes ephemeral pairing secrets.
    pub fn finalize_credentials(&mut self) -> Result<PairedPeerCredentials, SyncError> {
        self.check_active()?;
        if !self.is_handshake_done()
            || !self.pq_completed
            || !self.local_confirmed
            || !self.remote_confirmed
        {
            return Err(SyncError::InvalidState);
        }
        let remote_pk = self.remote_pk.ok_or(SyncError::InvalidState)?;
        let (r_i, r_r) = self.ordered_nonces()?;
        let session_psk = derive_pq_session_psk(
            &self.secrets.handshake_hash,
            self.secrets.qr_psk.as_bytes(),
            &self.secrets.pq_ss,
            &self.secrets.pq_ek_sha,
            &self.secrets.pq_ct_sha,
            r_i,
            r_r,
        )?;
        let sas_words = self.sas_words()?;
        let peer_id = compute_peer_id(&remote_pk);

        // Scrub ephemeral secrets and consume transport state.
        let _ = self.pq_dk.take();
        self.secrets.zeroize();
        self.state = PairNoiseState::Completed;

        Ok(PairedPeerCredentials {
            peer_id,
            remote_pk,
            session_psk,
            sas_words,
        })
    }

    #[cfg(test)]
    pub(crate) fn force_expire_for_test(&mut self) {
        if let Some(past) = Instant::now().checked_sub(Duration::from_secs(PAIRING_TTL_SECS + 5)) {
            self.created_at = past;
        }
    }

    #[cfg(test)]
    pub(crate) fn encrypt_raw_frame_for_test(
        &mut self,
        msg_type: MsgType,
        payload: &[u8],
    ) -> Result<Vec<u8>, SyncError> {
        let mut ssy1_plain = Vec::with_capacity(SSY1_HEADER_LEN + payload.len());
        encode_ssy1_frame(msg_type, 0, self.send_seq, payload, &mut ssy1_plain)?;
        let mut out = vec![0u8; ssy1_plain.len() + NOISE_TAG_LEN];
        let PairNoiseState::Transport(transport) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        let n = transport
            .write_message(&ssy1_plain, &mut out)
            .map_err(|_| SyncError::CryptoFailure)?;
        self.send_seq += 1;
        out.truncate(n);
        Ok(out)
    }

    #[cfg(test)]
    pub(crate) fn process_pq_ek_and_build_tampered_ct_for_test(
        &mut self,
        ek_frame: &[u8],
    ) -> Result<Vec<u8>, SyncError> {
        let mut plain_buf = vec![0u8; ek_frame.len()];
        let plain_len = {
            let PairNoiseState::Transport(transport) = &mut self.state else {
                return Err(SyncError::InvalidState);
            };
            transport
                .read_message(ek_frame, &mut plain_buf)
                .map_err(|_| SyncError::CryptoFailure)?
        };
        let (header, payload) = decode_ssy1_frame(&plain_buf[..plain_len], self.recv_seq)?;
        self.recv_seq += 1;
        if header.msg_type != MsgType::PairPqEk || payload.len() != MLKEM1024_EK_LEN {
            return Err(SyncError::WireFormat);
        }
        let ek_sha = sha256(payload);
        let (mut ct, pq_ss) = mlkem1024_encapsulate(payload)?;
        // Flip a ciphertext bit so Initiator hits FIPS 203 implicit rejection!
        ct[0] ^= 0x01;
        let ct_sha = sha256(&ct);
        self.secrets.pq_ss = pq_ss;
        self.secrets.pq_ek_sha = ek_sha;
        self.secrets.pq_ct_sha = ct_sha;
        self.pq_completed = true;
        self.encrypt_raw_frame_for_test(MsgType::PairPqCt, &ct)
    }
}

enum SyncNoiseState {
    InitiatorWriteMsg1(Box<HandshakeState>),
    InitiatorReadMsg2(Box<HandshakeState>),
    ResponderReadMsg1(Box<HandshakeState>),
    ResponderWriteMsg2(Box<HandshakeState>),
    Transport(Box<TransportState>),
    Failed,
}

/// Reusable plaintext scratch buffers inside `SyncSession`, zeroized on drop.
#[derive(Zeroize, ZeroizeOnDrop)]
struct SyncScratchBuffers {
    tx: Vec<u8>,
    rx: Vec<u8>,
}

/// Ephemeral per-session PQ-PFS secrets inside `SyncSession`, zeroized on drop.
#[derive(Zeroize, ZeroizeOnDrop)]
struct SyncPqSecrets {
    k_bind_i: [u8; KEY_LEN],
    ek_sha: [u8; KEY_LEN],
}

/// Recurring paired-peer sync session using `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`
/// upgraded with mandatory per-session ephemeral FIPS 203 `ML-KEM-1024` PQ-PFS.
pub struct SyncSession {
    role: Role,
    local_pk: [u8; KEY_LEN],
    remote_pk: Option<[u8; KEY_LEN]>,
    handshake_hash: [u8; KEY_LEN],
    pq_dk: Option<Box<DecapsulationKey1024>>,
    pq_secrets: SyncPqSecrets,
    pq_rekeyed: bool,
    hello_authenticated: bool,
    send_seq: u64,
    recv_seq: u64,
    tx_bytes_since_rekey: u64,
    tx_frames_since_rekey: u64,
    rx_bytes_since_rekey: u64,
    rx_frames_since_rekey: u64,
    total_session_bytes: u64,
    scratch: SyncScratchBuffers,
    state: SyncNoiseState,
}

impl SyncSession {
    /// Construct an `IKpsk2` Initiator knowing the paired remote static PK and derived session PSK.
    pub fn new_initiator(
        local_priv: &SecretKey32,
        local_pub: &[u8; KEY_LEN],
        remote_pub: &[u8; KEY_LEN],
        session_psk: &Psk32,
    ) -> Result<Self, SyncError> {
        if is_all_zero_32(local_pub) || is_all_zero_32(remote_pub) {
            return Err(SyncError::WeakKey);
        }
        if ct_eq_32(local_pub, remote_pub) {
            return Err(SyncError::CryptoFailure);
        }
        let params: snow::params::NoiseParams = NOISE_SYNC_PATTERN
            .parse()
            .map_err(|_| SyncError::CryptoFailure)?;
        let hs = snow::Builder::new(params)
            .prologue(NOISE_SYNC_PROLOGUE)
            .map_err(|_| SyncError::CryptoFailure)?
            .local_private_key(local_priv.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .remote_public_key(remote_pub)
            .map_err(|_| SyncError::CryptoFailure)?
            .psk(IKPSK2_SLOT_U8, session_psk.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .build_initiator()
            .map_err(|_| SyncError::CryptoFailure)?;
        Ok(Self {
            role: Role::Initiator,
            local_pk: *local_pub,
            remote_pk: Some(*remote_pub),
            handshake_hash: [0u8; KEY_LEN],
            pq_dk: None,
            pq_secrets: SyncPqSecrets {
                k_bind_i: [0u8; KEY_LEN],
                ek_sha: [0u8; KEY_LEN],
            },
            pq_rekeyed: false,
            hello_authenticated: true,
            send_seq: 0,
            recv_seq: 0,
            tx_bytes_since_rekey: 0,
            tx_frames_since_rekey: 0,
            rx_bytes_since_rekey: 0,
            rx_frames_since_rekey: 0,
            total_session_bytes: 0,
            scratch: SyncScratchBuffers {
                tx: Vec::new(),
                rx: Vec::new(),
            },
            state: SyncNoiseState::InitiatorWriteMsg1(Box::new(hs)),
        })
    }

    /// Construct an `IKpsk2` Responder with deferred PSK injection.
    pub fn new_responder(
        local_priv: &SecretKey32,
        local_pub: &[u8; KEY_LEN],
    ) -> Result<Self, SyncError> {
        if is_all_zero_32(local_pub) {
            return Err(SyncError::WeakKey);
        }
        let params: snow::params::NoiseParams = NOISE_SYNC_PATTERN
            .parse()
            .map_err(|_| SyncError::CryptoFailure)?;
        let hs = snow::Builder::new(params)
            .prologue(NOISE_SYNC_PROLOGUE)
            .map_err(|_| SyncError::CryptoFailure)?
            .local_private_key(local_priv.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?
            .build_responder()
            .map_err(|_| SyncError::CryptoFailure)?;
        Ok(Self {
            role: Role::Responder,
            local_pk: *local_pub,
            remote_pk: None,
            handshake_hash: [0u8; KEY_LEN],
            pq_dk: None,
            pq_secrets: SyncPqSecrets {
                k_bind_i: [0u8; KEY_LEN],
                ek_sha: [0u8; KEY_LEN],
            },
            pq_rekeyed: false,
            hello_authenticated: false,
            send_seq: 0,
            recv_seq: 0,
            tx_bytes_since_rekey: 0,
            tx_frames_since_rekey: 0,
            rx_bytes_since_rekey: 0,
            rx_frames_since_rekey: 0,
            total_session_bytes: 0,
            scratch: SyncScratchBuffers {
                tx: Vec::new(),
                rx: Vec::new(),
            },
            state: SyncNoiseState::ResponderReadMsg1(Box::new(hs)),
        })
    }

    /// Initiator: write `IKpsk2` msg 1 (`-> e, es, s, ss`) with an EMPTY payload (zero 0-RTT data).
    pub fn initiator_write_msg1(&mut self, out: &mut [u8]) -> Result<usize, SyncError> {
        let prev = core::mem::replace(&mut self.state, SyncNoiseState::Failed);
        let SyncNoiseState::InitiatorWriteMsg1(mut hs) = prev else {
            return Err(SyncError::InvalidState);
        };
        let n = hs
            .write_message(&[], out)
            .map_err(|_| SyncError::BufferTooSmall)?;
        self.state = SyncNoiseState::InitiatorReadMsg2(hs);
        Ok(n)
    }

    /// Responder: read `IKpsk2` msg 1 (`-> e, es, s, ss`), enforce empty 0-RTT payload,
    /// reject reflection (`rs == local_pk`) with a uniform `CryptoFailure`, and return `rs`
    /// so the caller can look up the peer's authorized `session_psk`.
    pub fn responder_read_msg1_extract_peer_pk(
        &mut self,
        msg1: &[u8],
    ) -> Result<[u8; KEY_LEN], SyncError> {
        if msg1.len() < MIN_HANDSHAKE_FRAME_BYTES || msg1.len() > MAX_HANDSHAKE_FRAME_BYTES {
            self.state = SyncNoiseState::Failed;
            return Err(SyncError::CryptoFailure);
        }
        let prev = core::mem::replace(&mut self.state, SyncNoiseState::Failed);
        let SyncNoiseState::ResponderReadMsg1(mut hs) = prev else {
            return Err(SyncError::InvalidState);
        };
        let mut payload_buf = [0u8; MAX_HANDSHAKE_FRAME_BYTES];
        let payload_len = hs
            .read_message(msg1, &mut payload_buf)
            .map_err(|_| SyncError::CryptoFailure)?;
        // Enforce zero 0-RTT payload during IK handshake!
        if payload_len != 0 {
            return Err(SyncError::CryptoFailure);
        }
        let rs_slice = hs.get_remote_static().ok_or(SyncError::CryptoFailure)?;
        let rs: [u8; KEY_LEN] = rs_slice.try_into().map_err(|_| SyncError::CryptoFailure)?;
        // Uniform error for all-zero key or reflection attack (rs == local_pk).
        if is_all_zero_32(&rs) || ct_eq_32(&rs, &self.local_pk) {
            return Err(SyncError::CryptoFailure);
        }
        self.remote_pk = Some(rs);
        self.state = SyncNoiseState::ResponderWriteMsg2(hs);
        Ok(rs)
    }

    /// Responder: inject deferred `set_psk(2, peer_psk)` for an authorized peer and write
    /// `IKpsk2` msg 2 (`<- e, ee, se, psk`) with an EMPTY payload.
    ///
    /// Note: The responder still refuses to encrypt any outgoing transport frame until
    /// it successfully decrypts the initiator's first authenticated `MsgType::Hello` frame!
    pub fn responder_accept_with_psk(
        &mut self,
        peer_psk: &Psk32,
        out: &mut [u8],
    ) -> Result<usize, SyncError> {
        let prev = core::mem::replace(&mut self.state, SyncNoiseState::Failed);
        let SyncNoiseState::ResponderWriteMsg2(mut hs) = prev else {
            return Err(SyncError::InvalidState);
        };
        hs.set_psk(IKPSK2_SLOT_USIZE, peer_psk.as_bytes())
            .map_err(|_| SyncError::CryptoFailure)?;
        let n = hs
            .write_message(&[], out)
            .map_err(|_| SyncError::BufferTooSmall)?;
        if !hs.is_handshake_finished() {
            return Err(SyncError::CryptoFailure);
        }
        let hh = hs.get_handshake_hash();
        if hh.len() != KEY_LEN {
            return Err(SyncError::CryptoFailure);
        }
        self.handshake_hash.copy_from_slice(hh);
        let transport = hs
            .into_transport_mode()
            .map_err(|_| SyncError::CryptoFailure)?;
        self.state = SyncNoiseState::Transport(Box::new(transport));
        Ok(n)
    }

    /// Responder: reject an unknown or revoked peer with a uniform `CryptoFailure`.
    pub fn responder_reject_peer(&mut self) -> SyncError {
        self.state = SyncNoiseState::Failed;
        SyncError::CryptoFailure
    }

    /// Initiator: read `IKpsk2` msg 2 (`<- e, ee, se, psk`), enforce empty payload,
    /// and transition into transport mode.
    pub fn initiator_read_msg2(&mut self, msg2: &[u8]) -> Result<(), SyncError> {
        if msg2.len() < MIN_HANDSHAKE_FRAME_BYTES || msg2.len() > MAX_HANDSHAKE_FRAME_BYTES {
            self.state = SyncNoiseState::Failed;
            return Err(SyncError::CryptoFailure);
        }
        let prev = core::mem::replace(&mut self.state, SyncNoiseState::Failed);
        let SyncNoiseState::InitiatorReadMsg2(mut hs) = prev else {
            return Err(SyncError::InvalidState);
        };
        let mut payload_buf = [0u8; MAX_HANDSHAKE_FRAME_BYTES];
        let payload_len = hs
            .read_message(msg2, &mut payload_buf)
            .map_err(|_| SyncError::CryptoFailure)?;
        if payload_len != 0 || !hs.is_handshake_finished() {
            return Err(SyncError::CryptoFailure);
        }
        let hh = hs.get_handshake_hash();
        if hh.len() != KEY_LEN {
            return Err(SyncError::CryptoFailure);
        }
        self.handshake_hash.copy_from_slice(hh);
        let transport = hs
            .into_transport_mode()
            .map_err(|_| SyncError::CryptoFailure)?;
        self.state = SyncNoiseState::Transport(Box::new(transport));
        Ok(())
    }

    /// Return `true` when the session is in transport mode, has completed per-session
    /// `ML-KEM-1024` PQ-PFS rekeying, and (for Responder) has decrypted Initiator's `Hello`.
    pub fn is_authenticated(&self) -> bool {
        matches!(self.state, SyncNoiseState::Transport(_))
            && self.pq_rekeyed
            && self.hello_authenticated
    }

    /// Return `true` once the mandatory per-session `ML-KEM-1024` PQ-PFS rekey has completed.
    pub fn is_pq_rekeyed(&self) -> bool {
        self.pq_rekeyed
    }

    /// Initiator (`seq = 0`): generate ephemeral `ML-KEM-1024` `(dk, ek)` + 32 B CSPRNG
    /// `k_bind_i`, store `(dk, k_bind_i, SHA256(ek))`, and return an encrypted `PQ_KEM_EK`
    /// (`0x18`, 1600 B payload) frame under pre-rekey transport.
    pub fn build_pq_kem_ek_frame(&mut self) -> Result<Vec<u8>, SyncError> {
        if self.role != Role::Initiator
            || self.pq_rekeyed
            || self.pq_dk.is_some()
            || self.send_seq != 0
            || !matches!(self.state, SyncNoiseState::Transport(_))
        {
            return Err(SyncError::InvalidState);
        }
        let (dk, ek) = mlkem1024_generate()?;
        let k_bind_i = generate_random_32()?;
        let ek_sha = sha256(&ek);

        let mut payload = vec![0u8; PQ_KEM_MSG_LEN];
        payload[..MLKEM1024_EK_LEN].copy_from_slice(&ek);
        payload[MLKEM1024_EK_LEN..].copy_from_slice(k_bind_i.as_bytes());

        let mut out = vec![0u8; SYNC_PQ_FRAME_LEN];
        let write_res: Result<usize, SyncError> = (|| {
            let SyncNoiseState::Transport(transport) = &mut self.state else {
                return Err(SyncError::InvalidState);
            };
            encode_ssy1_frame(MsgType::PqKemEk, 0, self.send_seq, &payload, &mut self.scratch.tx)?;
            transport
                .write_message(&self.scratch.tx, &mut out)
                .map_err(|_| SyncError::CryptoFailure)
        })();
        self.scratch.tx.as_mut_slice().zeroize();
        self.scratch.tx.clear();
        payload.zeroize();

        let n = write_res?;
        out.truncate(n);
        self.pq_dk = Some(dk);
        self.pq_secrets.k_bind_i.copy_from_slice(k_bind_i.as_bytes());
        self.pq_secrets.ek_sha = ek_sha;
        self.send_seq = self
            .send_seq
            .checked_add(1)
            .ok_or(SyncError::LimitExceeded)?;
        self.total_session_bytes = self.total_session_bytes.saturating_add(n as u64);
        Ok(out)
    }

    /// Responder (`seq = 0`): decrypt `PQ_KEM_EK` (`0x18`), validate FIPS 203 `ek`,
    /// encapsulate `(ct, pq_ss)`, emit encrypted `PQ_KEM_CT` (`0x19`, `ct || k_bind_r`)
    /// under pre-rekey transport, then immediately rotate BOTH directional Noise cipher
    /// keys via `transport.rekey_manually(Some(&k_i2r), Some(&k_r2i))`.
    pub fn process_pq_kem_ek_and_build_ct_frame(
        &mut self,
        ek_frame: &[u8],
    ) -> Result<Vec<u8>, SyncError> {
        if self.role != Role::Responder
            || self.pq_rekeyed
            || self.recv_seq != 0
            || self.send_seq != 0
            || !matches!(self.state, SyncNoiseState::Transport(_))
        {
            return Err(SyncError::InvalidState);
        }
        if ek_frame.len() < MIN_TRANSPORT_FRAME_BYTES || ek_frame.len() > MAX_TRANSPORT_FRAME_BYTES
        {
            return Err(SyncError::WireFormat);
        }
        if self.scratch.rx.len() < ek_frame.len() {
            self.scratch.rx.resize(ek_frame.len(), 0);
        }
        let cipher_len = ek_frame.len();
        let mut out = vec![0u8; SYNC_PQ_FRAME_LEN];

        let result: Result<usize, SyncError> = (|| {
            let plain_len = {
                let SyncNoiseState::Transport(transport) = &mut self.state else {
                    return Err(SyncError::InvalidState);
                };
                transport
                    .read_message(ek_frame, &mut self.scratch.rx[..cipher_len])
                    .map_err(|_| SyncError::CryptoFailure)?
            };
            let (header, payload) = decode_ssy1_frame(&self.scratch.rx[..plain_len], 0)?;
            self.recv_seq = 1;
            if header.msg_type != MsgType::PqKemEk || payload.len() != PQ_KEM_MSG_LEN {
                return Err(SyncError::WireFormat);
            }
            let ek_slice = &payload[..MLKEM1024_EK_LEN];
            let mut k_bind_i = [0u8; KEY_LEN];
            k_bind_i.copy_from_slice(&payload[MLKEM1024_EK_LEN..]);
            if is_all_zero_32(&k_bind_i) {
                return Err(SyncError::WeakKey);
            }
            let ek_sha = sha256(ek_slice);
            let (ct, mut pq_ss) = mlkem1024_encapsulate(ek_slice)?;
            let ct_sha = sha256(&ct);
            let k_bind_r = generate_random_32()?;

            let (mut k_i2r, mut k_r2i) = match derive_pq_transport_keys(
                &self.handshake_hash,
                &pq_ss,
                &k_bind_i,
                k_bind_r.as_bytes(),
                &ek_sha,
                &ct_sha,
            ) {
                Ok(keys) => keys,
                Err(e) => {
                    pq_ss.zeroize();
                    k_bind_i.zeroize();
                    return Err(e);
                }
            };
            pq_ss.zeroize();
            k_bind_i.zeroize();

            let mut ct_payload = vec![0u8; PQ_KEM_MSG_LEN];
            ct_payload[..MLKEM1024_CT_LEN].copy_from_slice(&ct);
            ct_payload[MLKEM1024_CT_LEN..].copy_from_slice(k_bind_r.as_bytes());

            let write_res: Result<usize, SyncError> = (|| {
                let SyncNoiseState::Transport(transport) = &mut self.state else {
                    return Err(SyncError::InvalidState);
                };
                encode_ssy1_frame(
                    MsgType::PqKemCt,
                    0,
                    self.send_seq,
                    &ct_payload,
                    &mut self.scratch.tx,
                )?;
                let n = transport
                    .write_message(&self.scratch.tx, &mut out)
                    .map_err(|_| SyncError::CryptoFailure)?;
                // Rotate BOTH directional cipher keys immediately after encrypting PQ_KEM_CT!
                transport.rekey_manually(Some(&k_i2r), Some(&k_r2i));
                Ok(n)
            })();
            self.scratch.tx.as_mut_slice().zeroize();
            self.scratch.tx.clear();
            ct_payload.zeroize();
            k_i2r.zeroize();
            k_r2i.zeroize();

            let n = write_res?;
            self.send_seq = 1;
            self.pq_rekeyed = true;
            self.tx_bytes_since_rekey = 0;
            self.tx_frames_since_rekey = 0;
            self.rx_bytes_since_rekey = 0;
            self.rx_frames_since_rekey = 0;
            self.total_session_bytes = self
                .total_session_bytes
                .saturating_add(cipher_len as u64)
                .saturating_add(n as u64);
            Ok(n)
        })();

        self.scratch.rx[..cipher_len].zeroize();
        let n = result?;
        out.truncate(n);
        Ok(out)
    }

    /// Initiator (`seq = 0`): decrypt `PQ_KEM_CT` (`0x19`) under pre-rekey transport,
    /// decapsulate `pq_ss`, rotate BOTH directional Noise cipher keys via
    /// `transport.rekey_manually(Some(&k_i2r), Some(&k_r2i))`, and zeroize all ephemeral secrets.
    pub fn process_pq_kem_ct_frame(&mut self, ct_frame: &[u8]) -> Result<(), SyncError> {
        if self.role != Role::Initiator
            || self.pq_rekeyed
            || self.pq_dk.is_none()
            || self.recv_seq != 0
            || !matches!(self.state, SyncNoiseState::Transport(_))
        {
            return Err(SyncError::InvalidState);
        }
        if ct_frame.len() < MIN_TRANSPORT_FRAME_BYTES || ct_frame.len() > MAX_TRANSPORT_FRAME_BYTES
        {
            return Err(SyncError::WireFormat);
        }
        if self.scratch.rx.len() < ct_frame.len() {
            self.scratch.rx.resize(ct_frame.len(), 0);
        }
        let cipher_len = ct_frame.len();

        let result: Result<(), SyncError> = (|| {
            let plain_len = {
                let SyncNoiseState::Transport(transport) = &mut self.state else {
                    return Err(SyncError::InvalidState);
                };
                transport
                    .read_message(ct_frame, &mut self.scratch.rx[..cipher_len])
                    .map_err(|_| SyncError::CryptoFailure)?
            };
            let (header, payload) = decode_ssy1_frame(&self.scratch.rx[..plain_len], 0)?;
            self.recv_seq = 1;
            if header.msg_type != MsgType::PqKemCt || payload.len() != PQ_KEM_MSG_LEN {
                return Err(SyncError::WireFormat);
            }
            let ct_slice = &payload[..MLKEM1024_CT_LEN];
            let mut k_bind_r = [0u8; KEY_LEN];
            k_bind_r.copy_from_slice(&payload[MLKEM1024_CT_LEN..]);
            if is_all_zero_32(&k_bind_r) {
                return Err(SyncError::WeakKey);
            }

            let dk = self.pq_dk.take().ok_or(SyncError::InvalidState)?;
            let mut pq_ss = mlkem1024_decapsulate(&dk, ct_slice)?;
            drop(dk);
            let ct_sha = sha256(ct_slice);

            let keys_res = derive_pq_transport_keys(
                &self.handshake_hash,
                &pq_ss,
                &self.pq_secrets.k_bind_i,
                &k_bind_r,
                &self.pq_secrets.ek_sha,
                &ct_sha,
            );
            pq_ss.zeroize();
            k_bind_r.zeroize();
            self.pq_secrets.zeroize();

            let (mut k_i2r, mut k_r2i) = keys_res?;
            let SyncNoiseState::Transport(transport) = &mut self.state else {
                k_i2r.zeroize();
                k_r2i.zeroize();
                return Err(SyncError::InvalidState);
            };
            transport.rekey_manually(Some(&k_i2r), Some(&k_r2i));
            k_i2r.zeroize();
            k_r2i.zeroize();

            self.pq_rekeyed = true;
            self.tx_bytes_since_rekey = 0;
            self.tx_frames_since_rekey = 0;
            self.rx_bytes_since_rekey = 0;
            self.rx_frames_since_rekey = 0;
            self.total_session_bytes = self
                .total_session_bytes
                .saturating_add(cipher_len as u64);
            Ok(())
        })();

        self.scratch.rx[..cipher_len].zeroize();
        result
    }

    /// Return `true` when the outgoing transport key has reached the 16 MiB or 4,096-frame
    /// rekey threshold and the caller must emit `MsgType::Rekey` + call `rekey_outgoing()`.
    pub fn needs_rekey(&self) -> bool {
        self.tx_bytes_since_rekey >= REKEY_BYTE_THRESHOLD
            || self.tx_frames_since_rekey >= REKEY_FRAME_THRESHOLD
    }

    /// Total bytes transferred across this Noise session (capped at 64 MiB).
    pub fn total_session_bytes(&self) -> u64 {
        self.total_session_bytes
    }

    /// Encrypt an inner `SSY1` frame into `out` (strictly requires completed PQ-PFS rekey).
    pub fn encrypt_ssy1_frame(
        &mut self,
        msg_type: MsgType,
        flags: u16,
        payload: &[u8],
        out: &mut [u8],
    ) -> Result<usize, SyncError> {
        // Anti-downgrade gate: reject all transport frames prior to ML-KEM-1024 PQ-PFS rekey!
        if !self.pq_rekeyed {
            return Err(SyncError::InvalidState);
        }
        if matches!(
            msg_type,
            MsgType::PairNonce
                | MsgType::PairConfirm
                | MsgType::PairPqEk
                | MsgType::PairPqCt
                | MsgType::PqKemEk
                | MsgType::PqKemCt
        ) {
            return Err(SyncError::WireFormat);
        }
        // Responder must NEVER send state/metadata before authenticating Initiator's Hello!
        if self.role == Role::Responder && !self.hello_authenticated {
            return Err(SyncError::InvalidState);
        }
        // Initiator's first post-PQ transport frame (seq == 1) MUST be Hello.
        if self.role == Role::Initiator && self.send_seq == 1 && msg_type != MsgType::Hello {
            return Err(SyncError::InvalidState);
        }
        if self.needs_rekey() && !matches!(msg_type, MsgType::Rekey | MsgType::Bye) {
            return Err(SyncError::RekeyRequired);
        }
        let projected_cipher_len = payload
            .len()
            .checked_add(SSY1_HEADER_LEN + NOISE_TAG_LEN)
            .ok_or(SyncError::LimitExceeded)?;
        if projected_cipher_len > MAX_TRANSPORT_FRAME_BYTES {
            return Err(SyncError::LimitExceeded);
        }
        let new_total = self
            .total_session_bytes
            .checked_add(projected_cipher_len as u64)
            .ok_or(SyncError::LimitExceeded)?;
        if new_total > MAX_SESSION_BYTES {
            return Err(SyncError::LimitExceeded);
        }
        if out.len() < projected_cipher_len {
            return Err(SyncError::BufferTooSmall);
        }

        let SyncNoiseState::Transport(transport) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        let encode_res = encode_ssy1_frame(msg_type, flags, self.send_seq, payload, &mut self.scratch.tx);
        let write_res = match encode_res {
            Ok(()) => transport
                .write_message(&self.scratch.tx, out)
                .map_err(|_| SyncError::CryptoFailure),
            Err(e) => Err(e),
        };
        self.scratch.tx.as_mut_slice().zeroize();
        self.scratch.tx.clear();
        let n = write_res?;
        self.send_seq = self
            .send_seq
            .checked_add(1)
            .ok_or(SyncError::LimitExceeded)?;
        self.tx_frames_since_rekey = self.tx_frames_since_rekey.saturating_add(1);
        self.tx_bytes_since_rekey = self.tx_bytes_since_rekey.saturating_add(n as u64);
        self.total_session_bytes = self.total_session_bytes.saturating_add(n as u64);
        Ok(n)
    }

    /// Decrypt and strictly validate an incoming `SSY1` transport frame
    /// (strictly requires completed PQ-PFS rekey).
    pub fn decrypt_ssy1_frame(
        &mut self,
        ciphertext: &[u8],
    ) -> Result<(Ssy1Header, Vec<u8>), SyncError> {
        // Anti-downgrade gate: reject all transport frames prior to ML-KEM-1024 PQ-PFS rekey!
        if !self.pq_rekeyed {
            return Err(SyncError::InvalidState);
        }
        if ciphertext.len() < MIN_TRANSPORT_FRAME_BYTES
            || ciphertext.len() > MAX_TRANSPORT_FRAME_BYTES
        {
            return Err(SyncError::WireFormat);
        }
        let new_total = self
            .total_session_bytes
            .checked_add(ciphertext.len() as u64)
            .ok_or(SyncError::LimitExceeded)?;
        if new_total > MAX_SESSION_BYTES {
            return Err(SyncError::LimitExceeded);
        }

        if self.scratch.rx.len() < ciphertext.len() {
            self.scratch.rx.resize(ciphertext.len(), 0);
        }
        let cipher_len = ciphertext.len();
        let result: Result<(Ssy1Header, Vec<u8>), SyncError> = (|| {
            let SyncNoiseState::Transport(transport) = &mut self.state else {
                return Err(SyncError::InvalidState);
            };
            let plain_buf = &mut self.scratch.rx[..cipher_len];
            let plain_len = transport
                .read_message(ciphertext, plain_buf)
                .map_err(|_| SyncError::CryptoFailure)?;
            let (header, payload) = decode_ssy1_frame(&plain_buf[..plain_len], self.recv_seq)?;
            if matches!(
                header.msg_type,
                MsgType::PairNonce
                    | MsgType::PairConfirm
                    | MsgType::PairPqEk
                    | MsgType::PairPqCt
                    | MsgType::PqKemEk
                    | MsgType::PqKemCt
            ) {
                return Err(SyncError::WireFormat);
            }
            if self.role == Role::Responder && !self.hello_authenticated {
                if header.msg_type != MsgType::Hello {
                    return Err(SyncError::InvalidState);
                }
                self.hello_authenticated = true;
            }
            // Keep `recv_seq` synchronized with Noise's already-advanced RX nonce.
            self.recv_seq = self
                .recv_seq
                .checked_add(1)
                .ok_or(SyncError::LimitExceeded)?;
            if (self.rx_bytes_since_rekey > REKEY_BYTE_THRESHOLD + MAX_TRANSPORT_FRAME_BYTES as u64
                || self.rx_frames_since_rekey > REKEY_FRAME_THRESHOLD)
                && header.msg_type != MsgType::Rekey
                && header.msg_type != MsgType::Bye
            {
                return Err(SyncError::RekeyRequired);
            }
            self.rx_frames_since_rekey = self.rx_frames_since_rekey.saturating_add(1);
            self.rx_bytes_since_rekey = self
                .rx_bytes_since_rekey
                .saturating_add(cipher_len as u64);
            self.total_session_bytes = self
                .total_session_bytes
                .saturating_add(cipher_len as u64);
            Ok((header, payload.to_vec()))
        })();
        self.scratch.rx[..cipher_len].zeroize();
        result
    }

    #[cfg(test)]
    pub(crate) fn scratch_capacities_for_test(&self) -> (usize, usize) {
        (self.scratch.tx.capacity(), self.scratch.rx.capacity())
    }

    #[cfg(test)]
    pub(crate) fn set_rx_rekey_counters_for_test(&mut self, bytes: u64, frames: u64) {
        self.rx_bytes_since_rekey = bytes;
        self.rx_frames_since_rekey = frames;
    }

    #[cfg(test)]
    pub(crate) fn encrypt_raw_pre_pq_frame_for_test(
        &mut self,
        msg_type: MsgType,
        payload: &[u8],
    ) -> Result<Vec<u8>, SyncError> {
        let mut ssy1_plain = Vec::with_capacity(SSY1_HEADER_LEN + payload.len());
        encode_ssy1_frame(msg_type, 0, self.send_seq, payload, &mut ssy1_plain)?;
        let mut out = vec![0u8; ssy1_plain.len() + NOISE_TAG_LEN];
        let SyncNoiseState::Transport(transport) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        let n = transport
            .write_message(&ssy1_plain, &mut out)
            .map_err(|_| SyncError::CryptoFailure)?;
        self.send_seq += 1;
        out.truncate(n);
        Ok(out)
    }

    /// Rotate the outgoing Noise symmetric cipher key (Noise Section 4.2) and reset TX rekey counters.
    /// Call immediately after sending `MsgType::Rekey`.
    pub fn rekey_outgoing(&mut self) -> Result<(), SyncError> {
        let SyncNoiseState::Transport(transport) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        transport.rekey_outgoing();
        self.tx_bytes_since_rekey = 0;
        self.tx_frames_since_rekey = 0;
        Ok(())
    }

    /// Rotate the incoming Noise symmetric cipher key (Noise Section 4.2) and reset RX rekey counters.
    /// Call immediately after decrypting `MsgType::Rekey`.
    pub fn rekey_incoming(&mut self) -> Result<(), SyncError> {
        let SyncNoiseState::Transport(transport) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        transport.rekey_incoming();
        self.rx_bytes_since_rekey = 0;
        self.rx_frames_since_rekey = 0;
        Ok(())
    }

    /// Return the authenticated remote peer's static X25519 public key, if known.
    pub fn remote_pk(&self) -> Option<&[u8; KEY_LEN]> {
        self.remote_pk.as_ref()
    }
}

/// Deterministic simultaneous-dial tie-breaker:
/// keep the outbound connection iff `local_peer_id > remote_peer_id`.
pub fn should_keep_outbound(local_peer_id: &str, remote_peer_id: &str) -> bool {
    local_peer_id > remote_peer_id
}
