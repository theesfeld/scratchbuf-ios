// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Noise Protocol Framework state machines for `ScratchSync` v1:
//! - `PairingSession`: `Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s` (QR pairing + SAS + PSK derivation)
//! - `SyncSession`: `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s` (zero 0-RTT, deferred PSK, rekeying)

use std::time::{Duration, Instant};

use snow::{HandshakeState, TransportState};
use zeroize::{Zeroize, ZeroizeOnDrop};

use super::crypto::{
    KEY_LEN, Nonce32, Psk32, SAS_WORD_COUNT, SecretKey32, compute_peer_id, ct_eq_32,
    derive_pair_confirm_tag, derive_sas_words, derive_session_psk, generate_random_32,
    is_all_zero_32,
};
use super::error::SyncError;
use super::wire::{
    MAX_HANDSHAKE_FRAME_BYTES, MAX_SESSION_BYTES, MAX_TRANSPORT_FRAME_BYTES,
    MIN_HANDSHAKE_FRAME_BYTES, MIN_TRANSPORT_FRAME_BYTES, MsgType, NOISE_TAG_LEN,
    REKEY_BYTE_THRESHOLD, REKEY_FRAME_THRESHOLD, SSY1_HEADER_LEN, Ssy1Header, decode_ssy1_frame,
    encode_ssy1_frame,
};

/// Noise pattern for initial QR pairing.
pub const NOISE_PAIR_PATTERN: &str = "Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s";

/// Noise prologue binding the pairing handshake to `ScratchSync` v1.
pub const NOISE_PAIR_PROLOGUE: &[u8] = b"ScratchSync-v1-pair";

/// Noise pattern for recurring paired-peer sync sessions.
pub const NOISE_SYNC_PATTERN: &str = "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s";

/// Noise prologue binding sync sessions to `ScratchSync` v1.
pub const NOISE_SYNC_PROLOGUE: &[u8] = b"ScratchSync-v1-sync";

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
}

/// QR Pairing session using `Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`.
pub struct PairingSession {
    role: Role,
    created_at: Instant,
    failed_attempts: u8,
    local_pk: [u8; KEY_LEN],
    expected_remote_pk: Option<[u8; KEY_LEN]>,
    remote_pk: Option<[u8; KEY_LEN]>,
    secrets: PairSecrets,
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
            },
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
            },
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
        // Initiator MUST have verified remote static PK against QR PK before sending msg 3.
        if self.role == Role::Initiator
            && let Some(rs) = hs.get_remote_static()
        {
            let expected = self.expected_remote_pk.ok_or(SyncError::InvalidState)?;
            let rs_arr: [u8; KEY_LEN] = rs.try_into().map_err(|_| SyncError::CryptoFailure)?;
            if !ct_eq_32(&rs_arr, &expected) {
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

    /// Encrypt a post-handshake pairing `SSY1` frame (`PairNonce` or `PairConfirm`).
    ///
    /// - For `PairNonce`: pass an empty payload to transmit the internally generated
    ///   CSPRNG nonce, or a 32-byte non-zero nonce to override it.
    /// - For `PairConfirm`: requires `remote_nonce` to have been received, records local
    ///   confirmation, and transmits the 32-byte domain-separated confirmation tag.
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
                let (r_i, r_r) = self.ordered_nonces()?;
                let tag = derive_pair_confirm_tag(&self.secrets.handshake_hash, r_i, r_r)?;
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

    /// Decrypt and validate an incoming post-handshake pairing `SSY1` frame.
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
                    let (r_i, r_r) = self.ordered_nonces()?;
                    let expected = derive_pair_confirm_tag(&self.secrets.handshake_hash, r_i, r_r)?;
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

    /// Finalize pairing once both sides have exchanged nonces and mutually confirmed the SAS.
    /// Zeroizes internal ephemeral pairing secrets and transitions to `Completed`.
    pub fn finalize_credentials(&mut self) -> Result<PairedPeerCredentials, SyncError> {
        self.check_active()?;
        if !self.is_handshake_done() || !self.local_confirmed || !self.remote_confirmed {
            return Err(SyncError::InvalidState);
        }
        let remote_pk = self.remote_pk.ok_or(SyncError::InvalidState)?;
        let (r_i, r_r) = self.ordered_nonces()?;
        let session_psk = derive_session_psk(
            &self.secrets.handshake_hash,
            self.secrets.qr_psk.as_bytes(),
            r_i,
            r_r,
        )?;
        let sas_words = self.sas_words()?;
        let peer_id = compute_peer_id(&remote_pk);

        // Scrub ephemeral secrets and consume transport state.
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
}

enum SyncNoiseState {
    InitiatorWriteMsg1(Box<HandshakeState>),
    InitiatorReadMsg2(Box<HandshakeState>),
    ResponderReadMsg1(Box<HandshakeState>),
    ResponderWriteMsg2(Box<HandshakeState>),
    Transport(Box<TransportState>),
    Failed,
}

/// Recurring paired-peer sync session using `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`.
pub struct SyncSession {
    role: Role,
    local_pk: [u8; KEY_LEN],
    remote_pk: Option<[u8; KEY_LEN]>,
    handshake_hash: [u8; KEY_LEN],
    hello_authenticated: bool,
    send_seq: u64,
    recv_seq: u64,
    tx_bytes_since_rekey: u64,
    tx_frames_since_rekey: u64,
    rx_bytes_since_rekey: u64,
    rx_frames_since_rekey: u64,
    total_session_bytes: u64,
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
            hello_authenticated: true,
            send_seq: 0,
            recv_seq: 0,
            tx_bytes_since_rekey: 0,
            tx_frames_since_rekey: 0,
            rx_bytes_since_rekey: 0,
            rx_frames_since_rekey: 0,
            total_session_bytes: 0,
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
            hello_authenticated: false,
            send_seq: 0,
            recv_seq: 0,
            tx_bytes_since_rekey: 0,
            tx_frames_since_rekey: 0,
            rx_bytes_since_rekey: 0,
            rx_frames_since_rekey: 0,
            total_session_bytes: 0,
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

    /// Return `true` when the session is in transport mode and (for Responder)
    /// has decrypted the initiator's authenticated `Hello` frame.
    pub fn is_authenticated(&self) -> bool {
        matches!(self.state, SyncNoiseState::Transport(_)) && self.hello_authenticated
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

    /// Encrypt an inner `SSY1` frame into `out`.
    pub fn encrypt_ssy1_frame(
        &mut self,
        msg_type: MsgType,
        flags: u16,
        payload: &[u8],
        out: &mut [u8],
    ) -> Result<usize, SyncError> {
        if matches!(msg_type, MsgType::PairNonce | MsgType::PairConfirm) {
            return Err(SyncError::WireFormat);
        }
        // Responder must NEVER send state/metadata before authenticating Initiator's Hello!
        if self.role == Role::Responder && !self.hello_authenticated {
            return Err(SyncError::InvalidState);
        }
        // Initiator's first transport frame MUST be Hello.
        if self.role == Role::Initiator && self.send_seq == 0 && msg_type != MsgType::Hello {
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
        let mut ssy1_plain = Vec::with_capacity(SSY1_HEADER_LEN + payload.len());
        encode_ssy1_frame(msg_type, flags, self.send_seq, payload, &mut ssy1_plain)?;
        let n = transport
            .write_message(&ssy1_plain, out)
            .map_err(|_| SyncError::CryptoFailure)?;
        self.send_seq = self
            .send_seq
            .checked_add(1)
            .ok_or(SyncError::LimitExceeded)?;
        self.tx_frames_since_rekey = self.tx_frames_since_rekey.saturating_add(1);
        self.tx_bytes_since_rekey = self.tx_bytes_since_rekey.saturating_add(n as u64);
        self.total_session_bytes = self.total_session_bytes.saturating_add(n as u64);
        Ok(n)
    }

    /// Decrypt and strictly validate an incoming `SSY1` transport frame.
    pub fn decrypt_ssy1_frame(
        &mut self,
        ciphertext: &[u8],
    ) -> Result<(Ssy1Header, Vec<u8>), SyncError> {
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

        let SyncNoiseState::Transport(transport) = &mut self.state else {
            return Err(SyncError::InvalidState);
        };
        let mut plain_buf = vec![0u8; ciphertext.len()];
        let result: Result<(Ssy1Header, Vec<u8>), SyncError> = (|| {
            let plain_len = transport
                .read_message(ciphertext, &mut plain_buf)
                .map_err(|_| SyncError::CryptoFailure)?;
            let (header, payload) = decode_ssy1_frame(&plain_buf[..plain_len], self.recv_seq)?;
            if matches!(header.msg_type, MsgType::PairNonce | MsgType::PairConfirm) {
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
                .saturating_add(ciphertext.len() as u64);
            self.total_session_bytes = self
                .total_session_bytes
                .saturating_add(ciphertext.len() as u64);
            Ok((header, payload.to_vec()))
        })();
        plain_buf.zeroize();
        result
    }

    #[cfg(test)]
    pub(crate) fn set_rx_rekey_counters_for_test(&mut self, bytes: u64, frames: u64) {
        self.rx_bytes_since_rekey = bytes;
        self.rx_frames_since_rekey = frames;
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
