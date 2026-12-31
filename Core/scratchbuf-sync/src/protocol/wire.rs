// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Wire framing (`[u16_be len][noise]`), inner `SSY1` 20-byte headers,
//! protocol limits, attachment filename validation, and mDNS IP filtering.

use std::net::IpAddr;

use super::error::SyncError;

/// Inner `SSY1` frame magic bytes.
pub const SSY1_MAGIC: [u8; 4] = *b"SSY1";

/// Inner `SSY1` protocol version.
pub const SSY1_VERSION: u8 = 1;

/// Exact byte length of the inner `SSY1` header.
pub const SSY1_HEADER_LEN: usize = 20;

/// Exact byte length of the outer TCP/L2CAP length prefix (`u16_be`).
pub const OUTER_LEN_PREFIX: usize = 2;

/// Minimum allowed outer handshake Noise frame length.
pub const MIN_HANDSHAKE_FRAME_BYTES: usize = 1;

/// Maximum allowed outer handshake Noise frame length.
pub const MAX_HANDSHAKE_FRAME_BYTES: usize = 2_048;

/// Minimum allowed outer transport Noise frame length (16-byte AEAD tag + >=1B).
pub const MIN_TRANSPORT_FRAME_BYTES: usize = 17;

/// Maximum allowed outer transport Noise frame length (`u16::MAX`).
pub const MAX_TRANSPORT_FRAME_BYTES: usize = 65_535;

/// Poly1305 AEAD tag length in Noise transport messages.
pub const NOISE_TAG_LEN: usize = 16;

/// Maximum inner `SSY1` payload bytes fitting inside a single Noise transport frame.
pub const MAX_SSY1_PAYLOAD_BYTES: usize =
    MAX_TRANSPORT_FRAME_BYTES - NOISE_TAG_LEN - SSY1_HEADER_LEN;

/// Size of the reusable 64 KiB frame buffer.
pub const REUSABLE_FRAME_BUF_BYTES: usize = 65_536;

/// Maximum scratch buffer text size (1 MiB).
pub const MAX_BUFFER_BYTES: usize = 1_048_576;

/// Maximum single attachment size (25 MiB).
pub const MAX_ATTACHMENT_BYTES: usize = 26_214_400;

/// Maximum attachments transferred in a single sync session.
pub const MAX_ATTACHMENTS_PER_SESSION: usize = 64;

/// Maximum cumulative attachment storage quota across all buffers (256 MiB).
pub const MAX_TOTAL_ATTACHMENT_QUOTA: usize = 268_435_456;

/// Maximum paired peers per device.
pub const MAX_PEERS: usize = 16;

/// Maximum bytes encrypted under a single Noise transport key before mandatory `REKEY` (16 MiB).
pub const REKEY_BYTE_THRESHOLD: u64 = 16 * 1024 * 1024;

/// Maximum frames encrypted under a single Noise transport key before mandatory `REKEY`.
pub const REKEY_FRAME_THRESHOLD: u64 = 4_096;

/// Hard maximum total bytes transferred in one Noise session before mandatory reconnect (64 MiB).
pub const MAX_SESSION_BYTES: u64 = 64 * 1024 * 1024;

/// Exact FIPS 203 ML-KEM-1024 encapsulation key byte length.
pub const MLKEM1024_EK_LEN: usize = 1_568;

/// Exact FIPS 203 ML-KEM-1024 ciphertext byte length.
pub const MLKEM1024_CT_LEN: usize = 1_568;

/// Exact byte length of `PQ_KEM_EK` / `PQ_KEM_CT` payloads (`1568B + 32B k_bind`).
pub const PQ_KEM_MSG_LEN: usize = 1_600;

/// Maximum length of an IPv6 scope zone identifier (`%en0`, `%wlan0`).
const MAX_IPV6_ZONE_LEN: usize = 32;

/// Inner `SSY1` message type discriminator.
#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MsgType {
    /// Post-handshake 32-byte pairing nonce (`R_i` / `R_r`).
    PairNonce = 0x01,
    /// Post-SAS mutual pairing confirmation tag.
    PairConfirm = 0x02,
    /// Pairing ephemeral ML-KEM-1024 encapsulation key (`1568` bytes).
    PairPqEk = 0x05,
    /// Pairing ephemeral ML-KEM-1024 ciphertext (`1568` bytes).
    PairPqCt = 0x06,
    /// Mandatory first post-PQ transport message on a sync session (authenticates initiator).
    Hello = 0x10,
    /// Sync state offer carrying version vector and recent ancestor hashes.
    SyncOffer = 0x11,
    /// Request for remote buffer payload and/or missing attachments.
    SyncRequest = 0x12,
    /// Full UTF-8 buffer transfer chunk or frame.
    SyncBuffer = 0x13,
    /// Request specific attachment by validated content-addressed filename.
    WantAttach = 0x14,
    /// Attachment payload chunk.
    AttachChunk = 0x15,
    /// Attachment completion marker with SHA-256 verification digest.
    AttachDone = 0x16,
    /// Acknowledgement of applied sync state.
    SyncAck = 0x17,
    /// Per-session PQ-PFS ML-KEM-1024 encapsulation key + initiator binding nonce (`1600` bytes).
    PqKemEk = 0x18,
    /// Per-session PQ-PFS ML-KEM-1024 ciphertext + responder binding nonce (`1600` bytes).
    PqKemCt = 0x19,
    /// Synchronized Noise cipher rekey boundary marker.
    Rekey = 0x20,
    /// Clean session teardown.
    Bye = 0x21,
}

impl MsgType {
    /// Parse a wire byte into a valid `MsgType`.
    pub const fn try_from_u8(raw: u8) -> Result<Self, SyncError> {
        match raw {
            0x01 => Ok(Self::PairNonce),
            0x02 => Ok(Self::PairConfirm),
            0x05 => Ok(Self::PairPqEk),
            0x06 => Ok(Self::PairPqCt),
            0x10 => Ok(Self::Hello),
            0x11 => Ok(Self::SyncOffer),
            0x12 => Ok(Self::SyncRequest),
            0x13 => Ok(Self::SyncBuffer),
            0x14 => Ok(Self::WantAttach),
            0x15 => Ok(Self::AttachChunk),
            0x16 => Ok(Self::AttachDone),
            0x17 => Ok(Self::SyncAck),
            0x18 => Ok(Self::PqKemEk),
            0x19 => Ok(Self::PqKemCt),
            0x20 => Ok(Self::Rekey),
            0x21 => Ok(Self::Bye),
            _ => Err(SyncError::WireFormat),
        }
    }

    /// Return the wire byte value.
    pub const fn as_u8(self) -> u8 {
        self as u8
    }
}

/// Decoded inner `SSY1` 20-byte frame header.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ssy1Header {
    /// Message type discriminator.
    pub msg_type: MsgType,
    /// Reserved / message-specific flags (big-endian on wire).
    pub flags: u16,
    /// Strictly monotonic per-direction sequence number starting at `0`.
    pub seq: u64,
    /// Exact byte length of the following payload slice.
    pub payload_len: u32,
}

/// Single reusable 64 KiB scratch buffer for Noise outer framing.
#[derive(Debug)]
pub struct FrameBuffer {
    buf: Vec<u8>,
}

impl FrameBuffer {
    /// Pre-allocate a single reusable 64 KiB frame buffer.
    pub fn new() -> Self {
        Self {
            buf: vec![0u8; REUSABLE_FRAME_BUF_BYTES],
        }
    }

    /// Borrow the full reusable buffer mutably.
    pub fn as_mut_slice(&mut self) -> &mut [u8] {
        &mut self.buf
    }
}

impl Default for FrameBuffer {
    fn default() -> Self {
        Self::new()
    }
}

/// Validate an outer handshake frame length (`1..=2048`).
pub const fn validate_outer_handshake_len(len: usize) -> Result<u16, SyncError> {
    if len < MIN_HANDSHAKE_FRAME_BYTES || len > MAX_HANDSHAKE_FRAME_BYTES {
        return Err(SyncError::WireFormat);
    }
    Ok(len as u16)
}

/// Validate an outer transport frame length (`17..=65535`).
pub const fn validate_outer_transport_len(len: usize) -> Result<u16, SyncError> {
    if len < MIN_TRANSPORT_FRAME_BYTES || len > MAX_TRANSPORT_FRAME_BYTES {
        return Err(SyncError::WireFormat);
    }
    Ok(len as u16)
}

/// Encode `[u16_be len][noise_bytes]` into `out`, enforcing handshake or transport bounds.
pub fn encode_outer_frame(
    noise_bytes: &[u8],
    is_handshake: bool,
    out: &mut Vec<u8>,
) -> Result<(), SyncError> {
    let len_u16 = if is_handshake {
        validate_outer_handshake_len(noise_bytes.len())?
    } else {
        validate_outer_transport_len(noise_bytes.len())?
    };
    out.clear();
    out.reserve(OUTER_LEN_PREFIX + noise_bytes.len());
    out.extend_from_slice(&len_u16.to_be_bytes());
    out.extend_from_slice(noise_bytes);
    Ok(())
}

/// Decode and validate the `[u16_be len]` prefix of an outer TCP/L2CAP frame.
pub const fn decode_outer_frame_len(
    prefix: &[u8; OUTER_LEN_PREFIX],
    is_handshake: bool,
) -> Result<usize, SyncError> {
    let len = u16::from_be_bytes(*prefix) as usize;
    if is_handshake {
        if let Err(e) = validate_outer_handshake_len(len) {
            return Err(e);
        }
    } else if let Err(e) = validate_outer_transport_len(len) {
        return Err(e);
    }
    Ok(len)
}

/// Encode an inner `SSY1` 20-byte header + payload into `out`.
pub fn encode_ssy1_frame(
    msg_type: MsgType,
    flags: u16,
    seq: u64,
    payload: &[u8],
    out: &mut Vec<u8>,
) -> Result<(), SyncError> {
    if payload.len() > MAX_SSY1_PAYLOAD_BYTES {
        return Err(SyncError::LimitExceeded);
    }
    let payload_len = u32::try_from(payload.len()).map_err(|_| SyncError::LimitExceeded)?;
    out.clear();
    out.reserve(SSY1_HEADER_LEN + payload.len());
    out.extend_from_slice(&SSY1_MAGIC);
    out.push(SSY1_VERSION);
    out.push(msg_type.as_u8());
    out.extend_from_slice(&flags.to_be_bytes());
    out.extend_from_slice(&seq.to_be_bytes());
    out.extend_from_slice(&payload_len.to_be_bytes());
    out.extend_from_slice(payload);
    debug_assert_eq!(out.len(), SSY1_HEADER_LEN + payload.len());
    Ok(())
}

/// Decode and strictly validate an inner `SSY1` plaintext frame.
/// Enforces `magic == b"SSY1"`, `ver == 1`, `len + 20 == plaintext.len()`, and `seq == expected_seq`.
pub fn decode_ssy1_frame(
    plaintext: &[u8],
    expected_seq: u64,
) -> Result<(Ssy1Header, &[u8]), SyncError> {
    if plaintext.len() < SSY1_HEADER_LEN {
        return Err(SyncError::WireFormat);
    }
    if plaintext[0..4] != SSY1_MAGIC || plaintext[4] != SSY1_VERSION {
        return Err(SyncError::WireFormat);
    }
    let msg_type = MsgType::try_from_u8(plaintext[5])?;
    let flags = u16::from_be_bytes([plaintext[6], plaintext[7]]);
    let seq = u64::from_be_bytes([
        plaintext[8],
        plaintext[9],
        plaintext[10],
        plaintext[11],
        plaintext[12],
        plaintext[13],
        plaintext[14],
        plaintext[15],
    ]);
    let payload_len = u32::from_be_bytes([
        plaintext[16],
        plaintext[17],
        plaintext[18],
        plaintext[19],
    ]);
    let expected_total = (payload_len as usize)
        .checked_add(SSY1_HEADER_LEN)
        .ok_or(SyncError::WireFormat)?;
    if expected_total != plaintext.len() {
        return Err(SyncError::WireFormat);
    }
    if seq != expected_seq {
        return Err(SyncError::SequenceViolation);
    }
    let header = Ssy1Header {
        msg_type,
        flags,
        seq,
        payload_len,
    };
    Ok((header, &plaintext[SSY1_HEADER_LEN..]))
}

/// Validate a content-addressed attachment filename against `^[a-f0-9]{64}(\.[a-z0-9]{1,8})?$`.
pub fn validate_attachment_filename(name: &str) -> bool {
    let bytes = name.as_bytes();
    if bytes.len() < 64 || bytes.len() > 73 {
        return false;
    }
    for &b in &bytes[..64] {
        if !matches!(b, b'0'..=b'9' | b'a'..=b'f') {
            return false;
        }
    }
    if bytes.len() == 64 {
        return true;
    }
    if bytes[64] != b'.' {
        return false;
    }
    let ext = &bytes[65..];
    if ext.is_empty() || ext.len() > 8 {
        return false;
    }
    ext.iter()
        .all(|&b| matches!(b, b'0'..=b'9' | b'a'..=b'z'))
}

/// Validate an optional IPv6 scope zone identifier (`en0`, `wlan0`, `eth0.10`).
fn is_valid_ipv6_zone(zone: &str) -> bool {
    if zone.is_empty() || zone.len() > MAX_IPV6_ZONE_LEN {
        return false;
    }
    zone.bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
}

/// Return `true` ONLY for LAN-routable / private peer IP addresses discovered via mDNS:
/// - IPv4 RFC 1918 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`)
/// - IPv4 Link-Local (`169.254.0.0/16`)
/// - IPv4 CGNAT / Tailscale (`100.64.0.0/10`)
/// - IPv6 ULA (`fc00::/7`)
/// - IPv6 Link-Local (`fe80::/10`, with optional `%zone`)
///
/// Strictly rejects loopback (`127.0.0.0/8`, `::1`), multicast, unspecified, broadcast,
/// IPv4-mapped IPv6 (`::ffff:...`), and all public/global addresses.
pub fn is_allowed_mdns_ip(ip_str: &str) -> bool {
    if ip_str.is_empty() || ip_str.len() > 96 {
        return false;
    }
    let (addr_part, has_zone) = match ip_str.split_once('%') {
        Some((addr, zone)) => {
            if !is_valid_ipv6_zone(zone) || zone.contains('%') {
                return false;
            }
            (addr, true)
        }
        None => (ip_str, false),
    };
    let Ok(ip) = addr_part.parse::<IpAddr>() else {
        return false;
    };
    match ip {
        IpAddr::V4(v4) => {
            if has_zone {
                return false;
            }
            let o = v4.octets();
            let is_rfc1918 = o[0] == 10
                || (o[0] == 172 && (16..=31).contains(&o[1]))
                || (o[0] == 192 && o[1] == 168);
            let is_link_local = o[0] == 169 && o[1] == 254;
            let is_cgnat = o[0] == 100 && (o[1] & 0xC0) == 64;
            is_rfc1918 || is_link_local || is_cgnat
        }
        IpAddr::V6(v6) => {
            let seg0 = v6.segments()[0];
            let is_ula = (seg0 & 0xfe00) == 0xfc00;
            let is_link_local = (seg0 & 0xffc0) == 0xfe80;
            if has_zone && !is_link_local {
                return false;
            }
            is_ula || is_link_local
        }
    }
}
