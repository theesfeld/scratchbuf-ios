// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Uniform error taxonomy and deterministic C ABI status codes for `ScratchSync` v1.

use core::fmt;

/// Protocol and FFI error type for `scratchbuf-sync`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SyncError {
    /// Invalid or null caller argument.
    InvalidArgument,
    /// Input or output buffer length is invalid.
    InvalidLength,
    /// Input bytes were not valid UTF-8.
    InvalidUtf8,
    /// Cryptographic key or nonce failed non-zero / strength validation.
    WeakKey,
    /// Operating system CSPRNG failed.
    RngFailure,
    /// Uniform authentication, handshake, or AEAD failure (no oracle leakage).
    CryptoFailure,
    /// Pairing handshake exceeded the 120-second monotonic TTL.
    HandshakeExpired,
    /// Pairing session exceeded the maximum 3 failed attempts.
    TooManyAttempts,
    /// Operation is invalid in the current protocol state.
    InvalidState,
    /// Wire framing or `SSY1` header validation failed.
    WireFormat,
    /// Transport sequence number was non-monotonic or unexpected.
    SequenceViolation,
    /// Protocol memory, payload, quota, or session byte limit exceeded.
    LimitExceeded,
    /// Transport session reached rekey threshold (16 MiB or 4,096 frames).
    RekeyRequired,
    /// Pairing URI syntax or field validation failed.
    InvalidUri,
    /// QR code encoding failed.
    QrError,
    /// Caller-supplied output buffer is too small.
    BufferTooSmall,
}

impl SyncError {
    /// Map this error to a stable negative C ABI status code.
    pub const fn code(self) -> i32 {
        match self {
            Self::InvalidArgument => -1,
            Self::InvalidLength => -2,
            Self::InvalidUtf8 => -3,
            Self::WeakKey => -4,
            Self::RngFailure => -5,
            Self::CryptoFailure => -6,
            Self::HandshakeExpired => -7,
            Self::TooManyAttempts => -8,
            Self::InvalidState => -9,
            Self::WireFormat => -10,
            Self::SequenceViolation => -11,
            Self::LimitExceeded => -12,
            Self::RekeyRequired => -13,
            Self::InvalidUri => -14,
            Self::QrError => -15,
            Self::BufferTooSmall => -16,
        }
    }
}

impl fmt::Display for SyncError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let msg = match self {
            Self::InvalidArgument => "invalid argument",
            Self::InvalidLength => "invalid length",
            Self::InvalidUtf8 => "invalid UTF-8",
            Self::WeakKey => "weak or all-zero cryptographic key",
            Self::RngFailure => "OS CSPRNG failure",
            Self::CryptoFailure => "cryptographic authentication failure",
            Self::HandshakeExpired => "pairing handshake TTL expired",
            Self::TooManyAttempts => "maximum pairing attempts exceeded",
            Self::InvalidState => "invalid protocol state",
            Self::WireFormat => "invalid wire frame format",
            Self::SequenceViolation => "monotonic sequence number violation",
            Self::LimitExceeded => "protocol size or quota limit exceeded",
            Self::RekeyRequired => "transport session rekey required",
            Self::InvalidUri => "invalid pairing URI",
            Self::QrError => "QR code encoding failed",
            Self::BufferTooSmall => "output buffer too small",
        };
        f.write_str(msg)
    }
}

impl std::error::Error for SyncError {}
