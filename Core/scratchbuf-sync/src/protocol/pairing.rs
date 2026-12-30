// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Pairing URI codec (`scratchsync://pair/v1?...`) and QR code renderers
//! (UTF-8 half-block ANSI/plain, ASCII, SVG, and raw module matrix).

use core::fmt::Write as _;
use qrcodegen::{QrCode, QrCodeEcc};

use super::crypto::{KEY_LEN, Psk32, is_all_zero_32};
use super::error::SyncError;

/// URI scheme and path prefix for `ScratchSync` v1 QR pairing.
pub const PAIRING_URI_PREFIX: &str = "scratchsync://pair/v1?";

/// Maximum accepted pairing URI length in bytes.
pub const MAX_PAIRING_URI_BYTES: usize = 1_024;

/// Maximum UTF-8 byte length of a pairing device display name.
pub const MAX_DEVICE_NAME_BYTES: usize = 64;

/// Maximum number of endpoint hints encoded in a pairing URI.
pub const MAX_ENDPOINTS: usize = 16;

/// Maximum byte length of a single endpoint entry (`host:port` / `[ipv6]:port`).
pub const MAX_ENDPOINT_BYTES: usize = 128;

/// Maximum byte length of an optional BLE hint string.
pub const MAX_BLE_HINT_BYTES: usize = 64;

/// Quiet zone width (in QR modules) for UTF-8 and ASCII terminal renderers.
const TERM_QUIET_MODULES: i32 = 2;

/// Quiet zone width (in QR modules) for vector SVG rendering (ISO/IEC 18004 standard).
const SVG_QUIET_MODULES: i32 = 4;

/// RFC 4648 Section 5 URL-safe Base64 alphabet (no padding).
const B64URL_ALPHA: &[u8; 64] =
    b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

/// Structured QR pairing payload.
#[derive(Debug, Clone)]
pub struct PairingPayload {
    /// Responder's static X25519 public key.
    pub pk: [u8; KEY_LEN],
    /// Ephemeral 32-byte QR Pre-Shared Key (zeroized on drop).
    pub psk: Psk32,
    /// Human-readable device name (`1..=64` bytes, no ASCII control characters).
    pub device_name: String,
    /// Candidate LAN endpoints (`ip:port` or `[ipv6]:port`, up to 16).
    pub endpoints: Vec<String>,
    /// Optional BLE advertisement / L2CAP PSM hint.
    pub ble_hint: Option<String>,
    /// Expiration Unix timestamp (seconds since epoch).
    pub expires_unix: u64,
}

/// Encode bytes as unpadded Base64url (RFC 4648 Section 5).
pub fn base64url_encode(input: &[u8]) -> String {
    let mut out = String::with_capacity((input.len() * 4).div_ceil(3));
    let mut i = 0;
    while i + 3 <= input.len() {
        let n = (u32::from(input[i]) << 16)
            | (u32::from(input[i + 1]) << 8)
            | u32::from(input[i + 2]);
        out.push(B64URL_ALPHA[((n >> 18) & 0x3f) as usize] as char);
        out.push(B64URL_ALPHA[((n >> 12) & 0x3f) as usize] as char);
        out.push(B64URL_ALPHA[((n >> 6) & 0x3f) as usize] as char);
        out.push(B64URL_ALPHA[(n & 0x3f) as usize] as char);
        i += 3;
    }
    let rem = input.len() - i;
    if rem == 1 {
        let n = u32::from(input[i]) << 16;
        out.push(B64URL_ALPHA[((n >> 18) & 0x3f) as usize] as char);
        out.push(B64URL_ALPHA[((n >> 12) & 0x3f) as usize] as char);
    } else if rem == 2 {
        let n = (u32::from(input[i]) << 16) | (u32::from(input[i + 1]) << 8);
        out.push(B64URL_ALPHA[((n >> 18) & 0x3f) as usize] as char);
        out.push(B64URL_ALPHA[((n >> 12) & 0x3f) as usize] as char);
        out.push(B64URL_ALPHA[((n >> 6) & 0x3f) as usize] as char);
    }
    out
}

/// Decode an unpadded Base64url string into exactly 32 bytes.
pub fn base64url_decode_32(input: &str) -> Result<[u8; KEY_LEN], SyncError> {
    let bytes = input.as_bytes();
    // 32 bytes encode to exactly 43 unpadded Base64url characters (32 * 8 = 256 bits, 43 * 6 = 258 bits).
    if bytes.len() != 43 {
        return Err(SyncError::InvalidUri);
    }
    let mut vals = [0u8; 43];
    for (idx, &b) in bytes.iter().enumerate() {
        vals[idx] = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'-' => 62,
            b'_' => 63,
            _ => return Err(SyncError::InvalidUri),
        };
    }
    // Enforce canonical zero trailing bits in the final 6-bit symbol.
    if (vals[42] & 0x03) != 0 {
        return Err(SyncError::InvalidUri);
    }
    let mut out = [0u8; KEY_LEN];
    let mut out_idx = 0;
    let mut in_idx = 0;
    while in_idx + 4 <= 40 {
        let n = (u32::from(vals[in_idx]) << 18)
            | (u32::from(vals[in_idx + 1]) << 12)
            | (u32::from(vals[in_idx + 2]) << 6)
            | u32::from(vals[in_idx + 3]);
        out[out_idx] = ((n >> 16) & 0xff) as u8;
        out[out_idx + 1] = ((n >> 8) & 0xff) as u8;
        out[out_idx + 2] = (n & 0xff) as u8;
        in_idx += 4;
        out_idx += 3;
    }
    let tail = (u32::from(vals[40]) << 18)
        | (u32::from(vals[41]) << 12)
        | (u32::from(vals[42]) << 6);
    out[30] = ((tail >> 16) & 0xff) as u8;
    out[31] = ((tail >> 8) & 0xff) as u8;
    Ok(out)
}

/// Percent-encode per RFC 3986 unreserved characters (`A-Za-z0-9-._~`).
fn percent_encode(input: &str) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(input.len());
    for &b in input.as_bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push('%');
            out.push(HEX[usize::from(b >> 4)] as char);
            out.push(HEX[usize::from(b & 0x0f)] as char);
        }
    }
    out
}

/// Strict RFC 3986 percent-decoder rejecting malformed escapes and ASCII control chars.
fn percent_decode(input: &str) -> Result<String, SyncError> {
    let bytes = input.as_bytes();
    let mut raw = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return Err(SyncError::InvalidUri);
            }
            let hi = decode_hex_nibble(bytes[i + 1])?;
            let lo = decode_hex_nibble(bytes[i + 2])?;
            raw.push((hi << 4) | lo);
            i += 3;
        } else {
            raw.push(bytes[i]);
            i += 1;
        }
    }
    let decoded = String::from_utf8(raw).map_err(|_| SyncError::InvalidUtf8)?;
    if decoded.bytes().any(|b| b < 0x20 || b == 0x7f) {
        return Err(SyncError::InvalidUri);
    }
    Ok(decoded)
}

const fn decode_hex_nibble(b: u8) -> Result<u8, SyncError> {
    match b {
        b'0'..=b'9' => Ok(b - b'0'),
        b'a'..=b'f' => Ok(b - b'a' + 10),
        b'A'..=b'F' => Ok(b - b'A' + 10),
        _ => Err(SyncError::InvalidUri),
    }
}

fn validate_device_name(name: &str) -> Result<(), SyncError> {
    if name.is_empty()
        || name.len() > MAX_DEVICE_NAME_BYTES
        || name.bytes().any(|b| b < 0x20 || b == 0x7f)
    {
        return Err(SyncError::InvalidUri);
    }
    Ok(())
}

fn validate_endpoint(ep: &str) -> Result<(), SyncError> {
    if ep.is_empty()
        || ep.len() > MAX_ENDPOINT_BYTES
        || ep.bytes().any(|b| b <= 0x20 || b >= 0x7f || b == b',')
    {
        return Err(SyncError::InvalidUri);
    }
    Ok(())
}

fn validate_ble_hint(hint: &str) -> Result<(), SyncError> {
    if hint.is_empty()
        || hint.len() > MAX_BLE_HINT_BYTES
        || hint.bytes().any(|b| b < 0x20 || b == 0x7f)
    {
        return Err(SyncError::InvalidUri);
    }
    Ok(())
}

/// Build a canonical `scratchsync://pair/v1?...` URI from a `PairingPayload`.
pub fn build_pairing_uri(payload: &PairingPayload) -> Result<String, SyncError> {
    if is_all_zero_32(&payload.pk) || payload.expires_unix == 0 {
        return Err(SyncError::InvalidUri);
    }
    validate_device_name(&payload.device_name)?;
    if payload.endpoints.len() > MAX_ENDPOINTS {
        return Err(SyncError::LimitExceeded);
    }
    for ep in &payload.endpoints {
        validate_endpoint(ep)?;
    }
    if let Some(ble) = &payload.ble_hint {
        validate_ble_hint(ble)?;
    }

    let mut uri = String::with_capacity(256);
    uri.push_str(PAIRING_URI_PREFIX);
    let _ = write!(
        uri,
        "pk={}&psk={}&name={}",
        base64url_encode(&payload.pk),
        base64url_encode(payload.psk.as_bytes()),
        percent_encode(&payload.device_name),
    );
    if !payload.endpoints.is_empty() {
        uri.push_str("&ep=");
        for (idx, ep) in payload.endpoints.iter().enumerate() {
            if idx > 0 {
                uri.push(',');
            }
            uri.push_str(&percent_encode(ep));
        }
    }
    if let Some(ble) = &payload.ble_hint {
        let _ = write!(uri, "&ble={}", percent_encode(ble));
    }
    let _ = write!(uri, "&exp={}", payload.expires_unix);
    if uri.len() > MAX_PAIRING_URI_BYTES {
        return Err(SyncError::LimitExceeded);
    }
    Ok(uri)
}

/// Parse and strictly validate a `scratchsync://pair/v1?...` pairing URI.
pub fn parse_pairing_uri(uri: &str) -> Result<PairingPayload, SyncError> {
    if uri.len() > MAX_PAIRING_URI_BYTES {
        return Err(SyncError::InvalidUri);
    }
    let query = uri
        .strip_prefix(PAIRING_URI_PREFIX)
        .ok_or(SyncError::InvalidUri)?;

    let mut pk: Option<[u8; KEY_LEN]> = None;
    let mut psk: Option<Psk32> = None;
    let mut device_name: Option<String> = None;
    let mut endpoints: Vec<String> = Vec::new();
    let mut seen_ep = false;
    let mut ble_hint: Option<String> = None;
    let mut expires_unix: Option<u64> = None;

    for pair in query.split('&') {
        let (k, v) = pair.split_once('=').ok_or(SyncError::InvalidUri)?;
        match k {
            "pk" => {
                if pk.is_some() {
                    return Err(SyncError::InvalidUri);
                }
                let decoded = base64url_decode_32(v)?;
                if is_all_zero_32(&decoded) {
                    return Err(SyncError::WeakKey);
                }
                pk = Some(decoded);
            }
            "psk" => {
                if psk.is_some() {
                    return Err(SyncError::InvalidUri);
                }
                let decoded = base64url_decode_32(v)?;
                psk = Some(Psk32::from_bytes(decoded)?);
            }
            "name" => {
                if device_name.is_some() {
                    return Err(SyncError::InvalidUri);
                }
                let decoded = percent_decode(v)?;
                validate_device_name(&decoded)?;
                device_name = Some(decoded);
            }
            "ep" => {
                if seen_ep {
                    return Err(SyncError::InvalidUri);
                }
                seen_ep = true;
                if !v.is_empty() {
                    for raw_ep in v.split(',') {
                        if endpoints.len() >= MAX_ENDPOINTS {
                            return Err(SyncError::LimitExceeded);
                        }
                        let ep = percent_decode(raw_ep)?;
                        validate_endpoint(&ep)?;
                        endpoints.push(ep);
                    }
                }
            }
            "ble" => {
                if ble_hint.is_some() {
                    return Err(SyncError::InvalidUri);
                }
                let decoded = percent_decode(v)?;
                validate_ble_hint(&decoded)?;
                ble_hint = Some(decoded);
            }
            "exp" => {
                if expires_unix.is_some() {
                    return Err(SyncError::InvalidUri);
                }
                let parsed: u64 = v.parse().map_err(|_| SyncError::InvalidUri)?;
                if parsed == 0 {
                    return Err(SyncError::InvalidUri);
                }
                expires_unix = Some(parsed);
            }
            _ => return Err(SyncError::InvalidUri),
        }
    }

    Ok(PairingPayload {
        pk: pk.ok_or(SyncError::InvalidUri)?,
        psk: psk.ok_or(SyncError::InvalidUri)?,
        device_name: device_name.ok_or(SyncError::InvalidUri)?,
        endpoints,
        ble_hint,
        expires_unix: expires_unix.ok_or(SyncError::InvalidUri)?,
    })
}

/// Encode `uri` into a `QrCode` at Medium error correction.
fn encode_qr(uri: &str) -> Result<QrCode, SyncError> {
    if uri.is_empty() || uri.len() > MAX_PAIRING_URI_BYTES {
        return Err(SyncError::QrError);
    }
    QrCode::encode_text(uri, QrCodeEcc::Medium).map_err(|_| SyncError::QrError)
}

/// Return `(size, row_major_modules)` where each byte is `0` (light) or `1` (dark).
pub fn qr_module_matrix(uri: &str) -> Result<(usize, Vec<u8>), SyncError> {
    let qr = encode_qr(uri)?;
    let size = usize::try_from(qr.size()).map_err(|_| SyncError::QrError)?;
    let mut modules = Vec::with_capacity(size * size);
    for y in 0..qr.size() {
        for x in 0..qr.size() {
            modules.push(u8::from(qr.get_module(x, y)));
        }
    }
    Ok((size, modules))
}

/// Render `uri` as a compact UTF-8 half-block (`▀`, `▄`, `█`, ` `) QR code with a
/// 2-module quiet zone. When `ansi` is `true`, wraps each row in black-on-bright-white
/// `\x1b[30;107m...\x1b[0m` so dark-theme terminals scan reliably.
pub fn render_qr_utf8(uri: &str, ansi: bool) -> Result<String, SyncError> {
    let qr = encode_qr(uri)?;
    let size = qr.size();
    let total = size + TERM_QUIET_MODULES * 2;
    let mut out = String::with_capacity(((total as usize) + 16) * ((total as usize).div_ceil(2)));
    let mut y = -TERM_QUIET_MODULES;
    let end = size + TERM_QUIET_MODULES;
    while y < end {
        if ansi {
            out.push_str("\x1b[30;107m");
        }
        for x in -TERM_QUIET_MODULES..end {
            let top = qr.get_module(x, y);
            let bottom = if y + 1 < end {
                qr.get_module(x, y + 1)
            } else {
                false
            };
            let ch = match (top, bottom) {
                (true, true) => '█',
                (true, false) => '▀',
                (false, true) => '▄',
                (false, false) => ' ',
            };
            out.push(ch);
        }
        if ansi {
            out.push_str("\x1b[0m");
        }
        out.push('\n');
        y += 2;
    }
    Ok(out)
}

/// Render `uri` as a plain ASCII QR code (`##` dark / `  ` light) with a 2-module quiet zone.
pub fn render_qr_ascii(uri: &str) -> Result<String, SyncError> {
    let qr = encode_qr(uri)?;
    let size = qr.size();
    let end = size + TERM_QUIET_MODULES;
    let grid_dim = (size + TERM_QUIET_MODULES * 2) as usize;
    let mut out = String::with_capacity((grid_dim * 2 + 1) * grid_dim);
    for y in -TERM_QUIET_MODULES..end {
        for x in -TERM_QUIET_MODULES..end {
            if qr.get_module(x, y) {
                out.push_str("##");
            } else {
                out.push_str("  ");
            }
        }
        out.push('\n');
    }
    Ok(out)
}

/// Render `uri` as a crisp vector SVG on `#FFFFFF` with a 4-module quiet zone (for GTK4 & iOS).
pub fn render_qr_svg(uri: &str) -> Result<String, SyncError> {
    let qr = encode_qr(uri)?;
    let size = qr.size();
    let dim = size + SVG_QUIET_MODULES * 2;
    let mut out = String::with_capacity(4096);
    let _ = write!(
        out,
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 {dim} {dim}\" shape-rendering=\"crispEdges\">\
         <rect width=\"100%\" height=\"100%\" fill=\"#FFFFFF\"/>\
         <path d=\""
    );
    for y in 0..size {
        for x in 0..size {
            if qr.get_module(x, y) {
                let px = x + SVG_QUIET_MODULES;
                let py = y + SVG_QUIET_MODULES;
                let _ = write!(out, "M{px},{py}h1v1h-1z");
            }
        }
    }
    out.push_str("\" fill=\"#000000\"/></svg>");
    Ok(out)
}
