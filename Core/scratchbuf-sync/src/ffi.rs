// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! C ABI bindings for `scratchbuf-sync` shared by C17 (`scratchbuf-linux`) and
//! Swift 6 (`scratchbuf-ios`).
//!
//! All cryptographic logic, Noise handshakes, URI/QR handling, and deterministic
//! `diff3` merging reside in `crate::protocol` under `#![forbid(unsafe_code)]`.

use std::ffi::{CStr, c_char};
use std::ptr;
use std::slice;

use crate::protocol::crypto::{
    KEY_LEN, Psk32, SecretKey32, compute_identity_safety_words, compute_peer_id,
    generate_identity_keypair, generate_random_32, sha256,
};
use crate::protocol::error::SyncError;
use crate::protocol::merge::{
    HLC_LEN, SHA256_HEX_LEN, VersionVector, encode_merge_outcome, hlc_tick, merge_buffers,
    merge_buffers_v2, push_json_string, select_symmetric_lca_json,
};
use crate::protocol::noise::{
    PAIR_PQ_FRAME_LEN, PairingSession, SYNC_PQ_FRAME_LEN, SyncSession, should_keep_outbound,
};
use crate::protocol::pairing::{
    MAX_PAIRING_URI_BYTES, PairingPayload, build_pairing_uri, parse_pairing_uri, qr_module_matrix,
    render_qr_ascii, render_qr_svg, render_qr_utf8,
};
use crate::protocol::spake2::{
    PAKE_MSG_LEN, PAKE_PIN_LEN, PAKE_PROLOGUE_LEN, PakeState, generate_pairing_pin,
};
use crate::protocol::wire::{
    MAX_ATTACHMENT_BYTES, MAX_BUFFER_BYTES, MAX_TRANSPORT_FRAME_BYTES, MsgType, is_allowed_mdns_ip,
    validate_attachment_filename,
};

/// Opaque C handle wrapping a `PakeState` (RFC 9382 SPAKE2 over `edwards25519`).
pub struct ScratchPakeHandle {
    inner: PakeState,
}

/// Opaque C handle wrapping a `PairingSession` (`Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`).
pub struct ScratchPairHandle {
    inner: PairingSession,
}

/// Opaque C handle wrapping a `SyncSession` (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`).
pub struct ScratchSyncHandle {
    inner: SyncSession,
}

/// Convert an owned byte vector into a raw heap pointer + length for `scratchsync_free_bytes`.
///
/// # Safety
/// - `out_len` must be non-null and writable.
// SAFETY: Private FFI helper; callers verify `out_len` is non-null before calling.
unsafe fn into_raw_bytes(bytes: Vec<u8>, out_len: *mut usize) -> *mut u8 {
    let boxed: Box<[u8]> = bytes.into_boxed_slice();
    let len = boxed.len();
    // SAFETY: Caller verified `out_len` is non-null and writable.
    unsafe {
        *out_len = len;
    }
    if len == 0 {
        return ptr::null_mut();
    }
    Box::into_raw(boxed).cast::<u8>()
}

/// Read an exact 32-byte array from a C pointer.
///
/// # Safety
/// - `ptr` must be valid for reads of 32 bytes when non-null.
// SAFETY: Validates non-null before constructing a 32-byte slice.
unsafe fn read_key_32(ptr: *const u8) -> Result<[u8; KEY_LEN], SyncError> {
    if ptr.is_null() {
        return Err(SyncError::InvalidArgument);
    }
    // SAFETY: Caller guarantees `ptr` points to at least 32 readable bytes.
    let s = unsafe { slice::from_raw_parts(ptr, KEY_LEN) };
    let mut arr = [0u8; KEY_LEN];
    arr.copy_from_slice(s);
    Ok(arr)
}

/// Read a bounded byte slice from a C pointer + length, accepting `(NULL, 0)` as empty.
///
/// # Safety
/// - When `len > 0`, `ptr` must be valid for reads of `len` bytes.
// SAFETY: Enforces `len <= max_len` (<= `isize::MAX`) before `slice::from_raw_parts`.
unsafe fn read_bounded_bytes<'a>(
    ptr: *const u8,
    len: usize,
    max_len: usize,
) -> Result<&'a [u8], SyncError> {
    if len > max_len {
        return Err(SyncError::LimitExceeded);
    }
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() {
        return Err(SyncError::InvalidArgument);
    }
    // SAFETY: Non-null and `len <= max_len` verified above.
    Ok(unsafe { slice::from_raw_parts(ptr, len) })
}

/// Read a NUL-terminated UTF-8 C string.
///
/// # Safety
/// - When non-null, `ptr` must point to a valid NUL-terminated C string.
// SAFETY: Validates non-null before calling `CStr::from_ptr`.
unsafe fn read_c_str<'a>(ptr: *const c_char) -> Result<&'a str, SyncError> {
    if ptr.is_null() {
        return Err(SyncError::InvalidArgument);
    }
    // SAFETY: Caller guarantees `ptr` is a valid NUL-terminated C string.
    let cstr = unsafe { CStr::from_ptr(ptr) };
    cstr.to_str().map_err(|_| SyncError::InvalidUtf8)
}

/// Free a heap-allocated byte buffer returned by any `scratchsync_*` or `scratchpair_*` function.
///
/// # Safety
/// - `ptr` must be `NULL` or a pointer returned by this library paired with its exact `len`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Reconstructs only the exact `Box<[u8]>` returned by `into_raw_bytes`.
pub unsafe extern "C" fn scratchsync_free_bytes(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    // SAFETY: `ptr` and `len` originated from `Box::<[u8]>::into_raw` in `into_raw_bytes`.
    let _ = unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(ptr, len)) };
}

/// Generate a fresh X25519 static identity keypair into `out_priv_32` and `out_pub_32`.
///
/// # Safety
/// - Both output pointers must be non-null and writable for 32 bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates both output pointers before writing 32 bytes to each.
pub unsafe extern "C" fn scratchsync_generate_keypair(
    out_priv_32: *mut u8,
    out_pub_32: *mut u8,
) -> i32 {
    if out_priv_32.is_null() || out_pub_32.is_null() {
        return SyncError::InvalidArgument.code();
    }
    match generate_identity_keypair() {
        Ok((sk, pk)) => {
            // SAFETY: Both output buffers are non-null and caller-provided for 32 bytes.
            unsafe {
                ptr::copy_nonoverlapping(sk.as_bytes().as_ptr(), out_priv_32, KEY_LEN);
                ptr::copy_nonoverlapping(pk.as_ptr(), out_pub_32, KEY_LEN);
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Fill `out_32` with 32 non-zero cryptographically secure random bytes.
///
/// # Safety
/// - `out_32` must be non-null and writable for 32 bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates `out_32` non-null before copying 32 bytes.
pub unsafe extern "C" fn scratchsync_random_bytes_32(out_32: *mut u8) -> i32 {
    if out_32.is_null() {
        return SyncError::InvalidArgument.code();
    }
    match generate_random_32() {
        Ok(key) => {
            // SAFETY: `out_32` is non-null and valid for 32 bytes.
            unsafe {
                ptr::copy_nonoverlapping(key.as_bytes().as_ptr(), out_32, KEY_LEN);
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Compute the 32-char lowercase hex peer ID + NUL terminator into `out_hex_33`.
///
/// # Safety
/// - `pub_32` must be readable for 32 bytes; `out_hex_33` must be writable for 33 bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointers before reading 32 bytes and writing 33 bytes.
pub unsafe extern "C" fn scratchsync_peer_id(
    pub_32: *const u8,
    out_hex_33: *mut c_char,
) -> i32 {
    if out_hex_33.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `pub_32` validated inside `read_key_32`.
    let Ok(pk) = (unsafe { read_key_32(pub_32) }) else {
        return SyncError::InvalidArgument.code();
    };
    let peer_id = compute_peer_id(&pk);
    let bytes = peer_id.as_bytes();
    debug_assert_eq!(bytes.len(), 32);
    // SAFETY: `out_hex_33` is non-null and caller-provided for 33 bytes (32 hex + NUL).
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr(), out_hex_33.cast::<u8>(), 32);
        *out_hex_33.add(32) = 0;
    }
    0
}

/// Compute SHA-256 over `data[0..len]` and write 32 bytes into `out_32`.
///
/// # Safety
/// - `out_32` must be non-null and writable for 32 bytes.
/// - When `len > 0`, `data` must be readable for `len` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointers and bounds before reading/writing.
pub unsafe extern "C" fn scratchsync_sha256(
    data: *const u8,
    len: usize,
    out_32: *mut u8,
) -> i32 {
    if out_32.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded length check precedes `slice::from_raw_parts`.
    let input = match unsafe { read_bounded_bytes(data, len, MAX_ATTACHMENT_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    let digest = sha256(input);
    // SAFETY: `out_32` is non-null and writable for 32 bytes.
    unsafe {
        ptr::copy_nonoverlapping(digest.as_ptr(), out_32, KEY_LEN);
    }
    0
}

/// Validate an mDNS peer IP string (`1` = allowed LAN/ULA/Link-Local/CGNAT, `0` = rejected, `< 0` = error).
///
/// # Safety
/// - `ip_cstr` must be a valid NUL-terminated C string when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Delegates to `read_c_str` after null check.
pub unsafe extern "C" fn scratchsync_is_allowed_mdns_ip(ip_cstr: *const c_char) -> i32 {
    // SAFETY: `read_c_str` checks for NULL and validates UTF-8.
    let Ok(ip_text) = (unsafe { read_c_str(ip_cstr) }) else {
        return SyncError::InvalidArgument.code();
    };
    i32::from(is_allowed_mdns_ip(ip_text))
}

/// Validate a content-addressed attachment filename (`1` = valid, `0` = invalid, `< 0` = error).
///
/// # Safety
/// - `name_cstr` must be a valid NUL-terminated C string when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Delegates to `read_c_str` after null check.
pub unsafe extern "C" fn scratchsync_validate_attachment_name(name_cstr: *const c_char) -> i32 {
    // SAFETY: `read_c_str` checks for NULL and validates UTF-8.
    let Ok(name) = (unsafe { read_c_str(name_cstr) }) else {
        return SyncError::InvalidArgument.code();
    };
    i32::from(validate_attachment_filename(name))
}

/// Deterministic simultaneous-dial tie-breaker (`1` = keep outbound, `0` = drop outbound, `< 0` = error).
///
/// # Safety
/// - `local_id` and `remote_id` must be valid NUL-terminated C strings when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates both C strings before comparison.
pub unsafe extern "C" fn scratchsync_should_keep_outbound(
    local_id: *const c_char,
    remote_id: *const c_char,
) -> i32 {
    // SAFETY: `read_c_str` validates non-null and UTF-8 for both pointers.
    let (local_res, remote_res) = unsafe { (read_c_str(local_id), read_c_str(remote_id)) };
    let (Ok(local), Ok(remote)) = (local_res, remote_res) else {
        return SyncError::InvalidArgument.code();
    };
    i32::from(should_keep_outbound(local, remote))
}

/// Build a canonical `scratchsync://pair/v1?...` UTF-8 URI buffer.
/// Free the returned pointer with `scratchsync_free_bytes(ptr, *out_len)`.
///
/// # Safety
/// - `pk_32` and `psk_32` must point to 32 readable bytes.
/// - `device_name` must be a valid NUL-terminated UTF-8 string.
/// - `endpoints_csv` and `ble_hint_or_null` may be NULL or valid NUL-terminated UTF-8 strings.
/// - `out_len` must be non-null and writable.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates every input pointer before dereferencing.
pub unsafe extern "C" fn scratchsync_build_pairing_uri(
    pub_key_32: *const u8,
    preshared_key_32: *const u8,
    device_name: *const c_char,
    endpoints_csv: *const c_char,
    ble_hint_or_null: *const c_char,
    expires_unix: u64,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return ptr::null_mut();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    // SAFETY: `read_key_32` and `read_c_str` validate non-null pointers.
    let parsed_inputs = unsafe {
        (
            read_key_32(pub_key_32),
            read_key_32(preshared_key_32),
            read_c_str(device_name),
        )
    };
    let (Ok(pk), Ok(psk_raw), Ok(name)) = parsed_inputs else {
        return ptr::null_mut();
    };
    let Ok(psk) = Psk32::from_bytes(psk_raw) else {
        return ptr::null_mut();
    };
    let endpoints: Vec<String> = if endpoints_csv.is_null() {
        Vec::new()
    } else {
        // SAFETY: Non-null `endpoints_csv` checked above.
        let Ok(csv) = (unsafe { read_c_str(endpoints_csv) }) else {
            return ptr::null_mut();
        };
        if csv.is_empty() {
            Vec::new()
        } else {
            csv.split(',').map(str::to_owned).collect()
        }
    };
    let ble_hint: Option<String> = if ble_hint_or_null.is_null() {
        None
    } else {
        // SAFETY: Non-null `ble_hint_or_null` checked above.
        let Ok(s) = (unsafe { read_c_str(ble_hint_or_null) }) else {
            return ptr::null_mut();
        };
        if s.is_empty() {
            None
        } else {
            Some(s.to_owned())
        }
    };
    let payload = PairingPayload {
        pk,
        psk,
        device_name: name.to_owned(),
        endpoints,
        ble_hint,
        expires_unix,
    };
    let Ok(uri) = build_pairing_uri(&payload) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_len` verified non-null above.
    unsafe { into_raw_bytes(uri.into_bytes(), out_len) }
}

/// Encode parsed pairing metadata (`name`, `endpoints`, `ble_hint`) into compact JSON.
fn encode_pairing_meta_json(payload: &PairingPayload) -> String {
    let mut out = String::from("{\"name\":");
    push_json_string(&mut out, &payload.device_name);
    out.push_str(",\"endpoints\":[");
    for (idx, ep) in payload.endpoints.iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        push_json_string(&mut out, ep);
    }
    out.push_str("],\"ble_hint\":");
    match &payload.ble_hint {
        Some(hint) => push_json_string(&mut out, hint),
        None => out.push_str("null"),
    }
    out.push('}');
    out
}

/// Parse a `scratchsync://pair/v1?...` URI into `out_pk_32`, `out_psk_32`, `out_expires_unix`,
/// and a heap-allocated metadata JSON string (`out_meta_json`, freed with `scratchsync_free_bytes`).
///
/// # Safety
/// - `uri_ptr` must be readable for `uri_len` bytes when `uri_len > 0`.
/// - All output pointers must be non-null and writable for their respective sizes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers and URI length before dereferencing.
pub unsafe extern "C" fn scratchsync_parse_pairing_uri(
    uri_ptr: *const u8,
    uri_len: usize,
    out_pub_key_32: *mut u8,
    out_preshared_key_32: *mut u8,
    out_expires_unix: *mut u64,
    out_meta_json: *mut *mut u8,
    out_meta_json_len: *mut usize,
) -> i32 {
    if out_pub_key_32.is_null()
        || out_preshared_key_32.is_null()
        || out_expires_unix.is_null()
        || out_meta_json.is_null()
        || out_meta_json_len.is_null()
    {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Output pointers verified non-null above.
    unsafe {
        *out_meta_json = ptr::null_mut();
        *out_meta_json_len = 0;
    }
    // SAFETY: Bounded read validates pointer and max URI size.
    let bytes = match unsafe { read_bounded_bytes(uri_ptr, uri_len, MAX_PAIRING_URI_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    let Ok(uri_text) = std::str::from_utf8(bytes) else {
        return SyncError::InvalidUtf8.code();
    };
    let parsed = match parse_pairing_uri(uri_text) {
        Ok(p) => p,
        Err(e) => return e.code(),
    };
    let meta_json = encode_pairing_meta_json(&parsed);
    // SAFETY: All output pointers were verified non-null above.
    unsafe {
        ptr::copy_nonoverlapping(parsed.pk.as_ptr(), out_pub_key_32, KEY_LEN);
        ptr::copy_nonoverlapping(parsed.psk.as_bytes().as_ptr(), out_preshared_key_32, KEY_LEN);
        *out_expires_unix = parsed.expires_unix;
        *out_meta_json = into_raw_bytes(meta_json.into_bytes(), out_meta_json_len);
    }
    0
}

/// Render a pairing URI as a crisp `#FFFFFF` SVG QR code with a 4-module quiet zone.
/// Free with `scratchsync_free_bytes(ptr, *out_len)`.
///
/// # Safety
/// - `uri_ptr` must be readable for `uri_len` bytes; `out_len` must be non-null and writable.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointer bounds and `out_len`.
pub unsafe extern "C" fn scratchsync_render_qr_svg(
    uri_ptr: *const u8,
    uri_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return ptr::null_mut();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    // SAFETY: Bounded read validates pointer and max URI size.
    let Ok(bytes) = (unsafe { read_bounded_bytes(uri_ptr, uri_len, MAX_PAIRING_URI_BYTES) }) else {
        return ptr::null_mut();
    };
    let Ok(uri) = std::str::from_utf8(bytes) else {
        return ptr::null_mut();
    };
    let Ok(svg) = render_qr_svg(uri) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_len` verified non-null above.
    unsafe { into_raw_bytes(svg.into_bytes(), out_len) }
}

/// Render a pairing URI as a compact UTF-8 half-block QR code (`ansi_bool != 0` enables `\x1b[30;107m`).
/// Free with `scratchsync_free_bytes(ptr, *out_len)`.
///
/// # Safety
/// - `uri_ptr` must be readable for `uri_len` bytes; `out_len` must be non-null and writable.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointer bounds and `out_len`.
pub unsafe extern "C" fn scratchsync_render_qr_utf8(
    uri_ptr: *const u8,
    uri_len: usize,
    ansi_bool: u8,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return ptr::null_mut();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    // SAFETY: Bounded read validates pointer and max URI size.
    let Ok(bytes) = (unsafe { read_bounded_bytes(uri_ptr, uri_len, MAX_PAIRING_URI_BYTES) }) else {
        return ptr::null_mut();
    };
    let Ok(uri) = std::str::from_utf8(bytes) else {
        return ptr::null_mut();
    };
    let Ok(rendered) = render_qr_utf8(uri, ansi_bool != 0) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_len` verified non-null above.
    unsafe { into_raw_bytes(rendered.into_bytes(), out_len) }
}

/// Render a pairing URI as a plain ASCII (`##`/`  `) QR code with a 2-module quiet zone.
/// Free with `scratchsync_free_bytes(ptr, *out_len)`.
///
/// # Safety
/// - `uri_ptr` must be readable for `uri_len` bytes; `out_len` must be non-null and writable.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointer bounds and `out_len`.
pub unsafe extern "C" fn scratchsync_render_qr_ascii(
    uri_ptr: *const u8,
    uri_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return ptr::null_mut();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    // SAFETY: Bounded read validates pointer and max URI size.
    let Ok(bytes) = (unsafe { read_bounded_bytes(uri_ptr, uri_len, MAX_PAIRING_URI_BYTES) }) else {
        return ptr::null_mut();
    };
    let Ok(uri) = std::str::from_utf8(bytes) else {
        return ptr::null_mut();
    };
    let Ok(rendered) = render_qr_ascii(uri) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_len` verified non-null above.
    unsafe { into_raw_bytes(rendered.into_bytes(), out_len) }
}

/// Export a raw row-major QR module matrix (`0`/`1` bytes) for native canvas rendering.
/// Free with `scratchsync_free_bytes(ptr, *out_len)`.
///
/// # Safety
/// - `uri_ptr` must be readable for `uri_len` bytes; `out_size` and `out_len` must be non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointer bounds and output pointers.
pub unsafe extern "C" fn scratchsync_qr_matrix(
    uri_ptr: *const u8,
    uri_len: usize,
    out_size: *mut u32,
    out_len: *mut usize,
) -> *mut u8 {
    if out_size.is_null() || out_len.is_null() {
        return ptr::null_mut();
    }
    // SAFETY: Output pointers verified non-null above.
    unsafe {
        *out_size = 0;
        *out_len = 0;
    }
    // SAFETY: Bounded read validates pointer and max URI size.
    let Ok(bytes) = (unsafe { read_bounded_bytes(uri_ptr, uri_len, MAX_PAIRING_URI_BYTES) }) else {
        return ptr::null_mut();
    };
    let Ok(uri) = std::str::from_utf8(bytes) else {
        return ptr::null_mut();
    };
    let Ok((size, matrix)) = qr_module_matrix(uri) else {
        return ptr::null_mut();
    };
    let Ok(size_u32) = u32::try_from(size) else {
        return ptr::null_mut();
    };
    // SAFETY: Output pointers verified non-null above.
    unsafe {
        *out_size = size_u32;
        into_raw_bytes(matrix, out_len)
    }
}

/* =========================== ScratchPairHandle =========================== */

/// Create a `PairingSession` Initiator (QR scanner) handle. Returns `NULL` on invalid keys.
///
/// # Safety
/// - All four key pointers must be readable for 32 bytes when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all four key buffers before constructing `PairingSession`.
pub unsafe extern "C" fn scratchpair_new_initiator(
    local_priv_32: *const u8,
    local_pub_32: *const u8,
    expected_remote_pub_32: *const u8,
    qr_psk_32: *const u8,
) -> *mut ScratchPairHandle {
    // SAFETY: `read_key_32` validates non-null before reading 32 bytes for each pointer.
    let keys = unsafe {
        (
            read_key_32(local_priv_32),
            read_key_32(local_pub_32),
            read_key_32(expected_remote_pub_32),
            read_key_32(qr_psk_32),
        )
    };
    let (Ok(priv_b), Ok(pub_b), Ok(exp_b), Ok(psk_b)) = keys else {
        return ptr::null_mut();
    };
    let (Ok(sk), Ok(psk)) = (SecretKey32::from_bytes(priv_b), Psk32::from_bytes(psk_b)) else {
        return ptr::null_mut();
    };
    let Ok(inner) = PairingSession::new_initiator(&sk, &pub_b, &exp_b, &psk) else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(ScratchPairHandle { inner }))
}

/// Create a `PairingSession` Responder (QR displayer) handle. Returns `NULL` on invalid keys.
///
/// # Safety
/// - All three key pointers must be readable for 32 bytes when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all three key buffers before constructing `PairingSession`.
pub unsafe extern "C" fn scratchpair_new_responder(
    local_priv_32: *const u8,
    local_pub_32: *const u8,
    qr_psk_32: *const u8,
) -> *mut ScratchPairHandle {
    // SAFETY: `read_key_32` validates non-null before reading 32 bytes for each pointer.
    let keys = unsafe {
        (
            read_key_32(local_priv_32),
            read_key_32(local_pub_32),
            read_key_32(qr_psk_32),
        )
    };
    let (Ok(priv_b), Ok(pub_b), Ok(psk_b)) = keys else {
        return ptr::null_mut();
    };
    let (Ok(sk), Ok(psk)) = (SecretKey32::from_bytes(priv_b), Psk32::from_bytes(psk_b)) else {
        return ptr::null_mut();
    };
    let Ok(inner) = PairingSession::new_responder(&sk, &pub_b, &psk) else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(ScratchPairHandle { inner }))
}

/// Write the next `XXpsk3` handshake message into `out_buf[0..out_cap]`.
///
/// # Safety
/// - `handle` must be a live pointer from `scratchpair_new_*`.
/// - `out_buf` must be writable for `out_cap` bytes; `out_len` must be non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and output slice pointers before writing.
pub unsafe extern "C" fn scratchpair_write_handshake(
    handle: *mut ScratchPairHandle,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() || out_buf.is_null() || out_len.is_null() || out_cap == 0 {
        return SyncError::InvalidArgument.code();
    }
    let cap = out_cap.min(MAX_TRANSPORT_FRAME_BYTES);
    // SAFETY: Verified non-null handle and writable `out_buf`/`out_len`.
    let session = unsafe { &mut (*handle).inner };
    // SAFETY: `out_buf` is valid for `cap` writable bytes.
    let out_slice = unsafe { slice::from_raw_parts_mut(out_buf, cap) };
    match session.write_handshake(out_slice) {
        Ok(n) => {
            // SAFETY: `out_len` verified non-null above.
            unsafe {
                *out_len = n;
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Read an incoming `XXpsk3` handshake message.
///
/// # Safety
/// - `handle` must be a live pointer from `scratchpair_new_*`.
/// - `msg_ptr` must be readable for `msg_len` bytes when `msg_len > 0`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and bounded input slice.
pub unsafe extern "C" fn scratchpair_read_handshake(
    handle: *mut ScratchPairHandle,
    msg_ptr: *const u8,
    msg_len: usize,
) -> i32 {
    if handle.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and length.
    let msg = match unsafe { read_bounded_bytes(msg_ptr, msg_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `handle` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    match session.read_handshake(msg) {
        Ok(()) => 0,
        Err(e) => e.code(),
    }
}

/// Return `1` if the pairing handshake is complete, `0` if still in progress, `< 0` on NULL handle.
///
/// # Safety
/// - `handle` must be NULL or a live pointer from `scratchpair_new_*`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Checks non-null before shared borrow.
pub unsafe extern "C" fn scratchpair_is_handshake_done(handle: *const ScratchPairHandle) -> i32 {
    if handle.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `handle` verified non-null above.
    i32::from(unsafe { (*handle).inner.is_handshake_done() })
}

/// Retrieve the space-separated 6-word SAS UTF-8 string once handshake is complete.
/// Free `*out_utf8` with `scratchsync_free_bytes(*out_utf8, *out_len)`.
///
/// # Safety
/// - `handle`, `out_utf8`, and `out_len` must be non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and output pointers.
pub unsafe extern "C" fn scratchpair_sas_words(
    handle: *const ScratchPairHandle,
    out_utf8: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() || out_utf8.is_null() || out_len.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Output pointers verified non-null above.
    unsafe {
        *out_utf8 = ptr::null_mut();
        *out_len = 0;
    }
    // SAFETY: `handle` verified non-null above.
    let words = match unsafe { (*handle).inner.sas_words() } {
        Ok(w) => w,
        Err(e) => return e.code(),
    };
    let joined = words.join(" ");
    // SAFETY: `out_utf8` and `out_len` verified non-null above.
    unsafe {
        *out_utf8 = into_raw_bytes(joined.into_bytes(), out_len);
    }
    0
}

/// Encrypt a post-handshake pairing `SSY1` frame (`PairNonce = 0x01` or `PairConfirm = 0x02`).
///
/// # Safety
/// - `handle`, `out_buf`, and `out_len` must be non-null; `payload_ptr` readable for `payload_len`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers and bounds.
pub unsafe extern "C" fn scratchpair_encrypt_frame(
    handle: *mut ScratchPairHandle,
    msg_type: u8,
    flags: u16,
    payload_ptr: *const u8,
    payload_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() || out_buf.is_null() || out_len.is_null() || out_cap == 0 {
        return SyncError::InvalidArgument.code();
    }
    let Ok(mtype) = MsgType::try_from_u8(msg_type) else {
        return SyncError::WireFormat.code();
    };
    // SAFETY: Bounded read validates pointer and length.
    let payload = match unsafe { read_bounded_bytes(payload_ptr, payload_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    let cap = out_cap.min(MAX_TRANSPORT_FRAME_BYTES);
    // SAFETY: `handle` and `out_buf` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    // SAFETY: `out_buf` is valid for `cap` writable bytes.
    let out_slice = unsafe { slice::from_raw_parts_mut(out_buf, cap) };
    match session.encrypt_frame(mtype, flags, payload, out_slice) {
        Ok(n) => {
            // SAFETY: `out_len` verified non-null above.
            unsafe {
                *out_len = n;
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Decrypt an incoming post-handshake pairing `SSY1` frame (`PairNonce` or `PairConfirm`).
///
/// # Safety
/// - `handle`, `out_msg_type`, `out_flags`, `out_payload_len` must be non-null.
/// - `cipher_ptr` readable for `cipher_len`; `out_payload` writable for `out_cap` when `out_cap > 0`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers and bounds.
pub unsafe extern "C" fn scratchpair_decrypt_frame(
    handle: *mut ScratchPairHandle,
    cipher_ptr: *const u8,
    cipher_len: usize,
    out_msg_type: *mut u8,
    out_flags: *mut u16,
    out_payload: *mut u8,
    out_cap: usize,
    out_payload_len: *mut usize,
) -> i32 {
    if handle.is_null()
        || out_msg_type.is_null()
        || out_flags.is_null()
        || out_payload_len.is_null()
    {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and length.
    let cipher = match unsafe { read_bounded_bytes(cipher_ptr, cipher_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `handle` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    let (hdr, payload) = match session.decrypt_frame(cipher) {
        Ok(res) => res,
        Err(e) => return e.code(),
    };
    if payload.len() > out_cap || (!payload.is_empty() && out_payload.is_null()) {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: All output pointers and capacity verified above.
    unsafe {
        *out_msg_type = hdr.msg_type.as_u8();
        *out_flags = hdr.flags;
        *out_payload_len = payload.len();
        if !payload.is_empty() {
            ptr::copy_nonoverlapping(payload.as_ptr(), out_payload, payload.len());
        }
    }
    0
}

/// Finalize mutually confirmed pairing, writing `out_peer_id_33` (32 hex + NUL),
/// `out_remote_pk_32`, `out_session_psk_32`, and space-separated SAS words into `*out_sas_utf8`.
/// Free `*out_sas_utf8` with `scratchsync_free_bytes(*out_sas_utf8, *out_sas_len)`.
///
/// # Safety
/// - All pointers must be non-null and writable for their documented sizes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates every pointer before writing credentials.
pub unsafe extern "C" fn scratchpair_finalize_credentials(
    handle: *mut ScratchPairHandle,
    out_peer_id_33: *mut c_char,
    out_remote_pk_32: *mut u8,
    out_session_psk_32: *mut u8,
    out_sas_utf8: *mut *mut u8,
    out_sas_len: *mut usize,
) -> i32 {
    if handle.is_null()
        || out_peer_id_33.is_null()
        || out_remote_pk_32.is_null()
        || out_session_psk_32.is_null()
        || out_sas_utf8.is_null()
        || out_sas_len.is_null()
    {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Output pointers verified non-null above.
    unsafe {
        *out_sas_utf8 = ptr::null_mut();
        *out_sas_len = 0;
    }
    // SAFETY: `handle` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    let creds = match session.finalize_credentials() {
        Ok(c) => c,
        Err(e) => return e.code(),
    };
    let sas_joined = creds.sas_words.join(" ");
    // SAFETY: All output buffers verified non-null and sized per C ABI contract.
    unsafe {
        ptr::copy_nonoverlapping(creds.peer_id.as_bytes().as_ptr(), out_peer_id_33.cast::<u8>(), 32);
        *out_peer_id_33.add(32) = 0;
        ptr::copy_nonoverlapping(creds.remote_pk.as_ptr(), out_remote_pk_32, KEY_LEN);
        ptr::copy_nonoverlapping(creds.session_psk.as_bytes().as_ptr(), out_session_psk_32, KEY_LEN);
        *out_sas_utf8 = into_raw_bytes(sas_joined.into_bytes(), out_sas_len);
    }
    0
}

/// Destroy a `ScratchPairHandle`, zeroizing all internal ephemeral pairing secrets.
/// Safe to call with `NULL`.
///
/// # Safety
/// - `handle` must be `NULL` or a live pointer from `scratchpair_new_*` not yet freed.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Drops `Box<ScratchPairHandle>` only when non-null.
pub unsafe extern "C" fn scratchpair_free(handle: *mut ScratchPairHandle) {
    if handle.is_null() {
        return;
    }
    // SAFETY: `handle` originated from `Box::into_raw` in `scratchpair_new_*`.
    let _ = unsafe { Box::from_raw(handle) };
}

/* =========================== ScratchSyncHandle =========================== */

/// Create a `SyncSession` Initiator (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`) handle.
///
/// # Safety
/// - All four key pointers must be readable for 32 bytes when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all four key buffers before constructing `SyncSession`.
pub unsafe extern "C" fn scratchsync_new_initiator(
    local_priv_32: *const u8,
    local_pub_32: *const u8,
    remote_pub_32: *const u8,
    session_psk_32: *const u8,
) -> *mut ScratchSyncHandle {
    // SAFETY: `read_key_32` validates non-null before reading 32 bytes for each pointer.
    let keys = unsafe {
        (
            read_key_32(local_priv_32),
            read_key_32(local_pub_32),
            read_key_32(remote_pub_32),
            read_key_32(session_psk_32),
        )
    };
    let (Ok(priv_b), Ok(pub_b), Ok(rem_b), Ok(psk_b)) = keys else {
        return ptr::null_mut();
    };
    let (Ok(sk), Ok(psk)) = (SecretKey32::from_bytes(priv_b), Psk32::from_bytes(psk_b)) else {
        return ptr::null_mut();
    };
    let Ok(inner) = SyncSession::new_initiator(&sk, &pub_b, &rem_b, &psk) else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(ScratchSyncHandle { inner }))
}

/// Create a `SyncSession` Responder (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`) handle.
///
/// # Safety
/// - Both key pointers must be readable for 32 bytes when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates both key buffers before constructing `SyncSession`.
pub unsafe extern "C" fn scratchsync_new_responder(
    local_priv_32: *const u8,
    local_pub_32: *const u8,
) -> *mut ScratchSyncHandle {
    // SAFETY: `read_key_32` validates non-null before reading 32 bytes for each pointer.
    let keys = unsafe { (read_key_32(local_priv_32), read_key_32(local_pub_32)) };
    let (Ok(priv_b), Ok(pub_b)) = keys else {
        return ptr::null_mut();
    };
    let Ok(sk) = SecretKey32::from_bytes(priv_b) else {
        return ptr::null_mut();
    };
    let Ok(inner) = SyncSession::new_responder(&sk, &pub_b) else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(ScratchSyncHandle { inner }))
}

/// Initiator: write `IKpsk2` msg 1 (`-> e, es, s, ss`, empty payload) into `out_buf`.
///
/// # Safety
/// - `handle`, `out_buf`, `out_len` must be non-null; `out_buf` writable for `out_cap` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and output buffer before writing.
pub unsafe extern "C" fn scratchsync_initiator_write_msg1(
    handle: *mut ScratchSyncHandle,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() || out_buf.is_null() || out_len.is_null() || out_cap == 0 {
        return SyncError::InvalidArgument.code();
    }
    let cap = out_cap.min(MAX_TRANSPORT_FRAME_BYTES);
    // SAFETY: Verified non-null handle and writable `out_buf`.
    let session = unsafe { &mut (*handle).inner };
    // SAFETY: `out_buf` valid for `cap` writable bytes.
    let out_slice = unsafe { slice::from_raw_parts_mut(out_buf, cap) };
    match session.initiator_write_msg1(out_slice) {
        Ok(n) => {
            // SAFETY: `out_len` verified non-null above.
            unsafe {
                *out_len = n;
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Responder: read `IKpsk2` msg 1, reject reflection/0-RTT payloads, and write peer's static PK to `out_peer_pk_32`.
///
/// # Safety
/// - `handle` and `out_peer_pk_32` must be non-null; `msg1_ptr` readable for `msg1_len`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, input bounds, and output pointer.
pub unsafe extern "C" fn scratchsync_read_msg1_extract_peer_pk(
    handle: *mut ScratchSyncHandle,
    msg1_ptr: *const u8,
    msg1_len: usize,
    out_peer_pk_32: *mut u8,
) -> i32 {
    if handle.is_null() || out_peer_pk_32.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and length.
    let msg1 = match unsafe { read_bounded_bytes(msg1_ptr, msg1_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `handle` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    match session.responder_read_msg1_extract_peer_pk(msg1) {
        Ok(pk) => {
            // SAFETY: `out_peer_pk_32` verified non-null and writable for 32 bytes.
            unsafe {
                ptr::copy_nonoverlapping(pk.as_ptr(), out_peer_pk_32, KEY_LEN);
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Responder: inject deferred `peer_psk_32` (slot 2) and write `IKpsk2` msg 2 into `out_msg2_buf`.
///
/// # Safety
/// - `handle`, `peer_psk_32`, `out_msg2_buf`, and `out_len` must be non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, PSK, and output buffer before writing.
pub unsafe extern "C" fn scratchsync_responder_accept_with_psk(
    handle: *mut ScratchSyncHandle,
    peer_psk_32: *const u8,
    out_msg2_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() || out_msg2_buf.is_null() || out_len.is_null() || out_cap == 0 {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `read_key_32` validates non-null pointer.
    let Ok(psk_raw) = (unsafe { read_key_32(peer_psk_32) }) else {
        return SyncError::CryptoFailure.code();
    };
    let Ok(psk) = Psk32::from_bytes(psk_raw) else {
        return SyncError::CryptoFailure.code();
    };
    let cap = out_cap.min(MAX_TRANSPORT_FRAME_BYTES);
    // SAFETY: `handle` and `out_msg2_buf` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    // SAFETY: `out_msg2_buf` valid for `cap` writable bytes.
    let out_slice = unsafe { slice::from_raw_parts_mut(out_msg2_buf, cap) };
    match session.responder_accept_with_psk(&psk, out_slice) {
        Ok(n) => {
            // SAFETY: `out_len` verified non-null above.
            unsafe {
                *out_len = n;
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Initiator: read `IKpsk2` msg 2 and enter transport mode.
///
/// # Safety
/// - `handle` must be non-null; `msg2_ptr` readable for `msg2_len` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and bounded message slice.
pub unsafe extern "C" fn scratchsync_initiator_read_msg2(
    handle: *mut ScratchSyncHandle,
    msg2_ptr: *const u8,
    msg2_len: usize,
) -> i32 {
    if handle.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and length.
    let msg2 = match unsafe { read_bounded_bytes(msg2_ptr, msg2_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `handle` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    match session.initiator_read_msg2(msg2) {
        Ok(()) => 0,
        Err(e) => e.code(),
    }
}

/// Encrypt an inner `SSY1` transport frame into `out_buf`.
///
/// # Safety
/// - `handle`, `out_buf`, and `out_len` must be non-null; `payload_ptr` readable for `payload_len`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers and bounds.
pub unsafe extern "C" fn scratchsync_encrypt_ssy1_frame(
    handle: *mut ScratchSyncHandle,
    msg_type: u8,
    flags: u16,
    payload_ptr: *const u8,
    payload_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if handle.is_null() || out_buf.is_null() || out_len.is_null() || out_cap == 0 {
        return SyncError::InvalidArgument.code();
    }
    let Ok(mtype) = MsgType::try_from_u8(msg_type) else {
        return SyncError::WireFormat.code();
    };
    // SAFETY: Bounded read validates pointer and length.
    let payload = match unsafe { read_bounded_bytes(payload_ptr, payload_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    let cap = out_cap.min(MAX_TRANSPORT_FRAME_BYTES);
    // SAFETY: `handle` and `out_buf` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    // SAFETY: `out_buf` valid for `cap` writable bytes.
    let out_slice = unsafe { slice::from_raw_parts_mut(out_buf, cap) };
    match session.encrypt_ssy1_frame(mtype, flags, payload, out_slice) {
        Ok(n) => {
            // SAFETY: `out_len` verified non-null above.
            unsafe {
                *out_len = n;
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Decrypt an incoming `SSY1` transport frame into caller-provided output pointers.
///
/// # Safety
/// - `handle`, `out_msg_type`, `out_flags`, `out_seq`, and `out_payload_len` must be non-null.
/// - `cipher_ptr` readable for `cipher_len`; `out_payload` writable for `out_cap` when `out_cap > 0`.
#[allow(clippy::too_many_arguments)]
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers and bounds before dereferencing.
pub unsafe extern "C" fn scratchsync_decrypt_ssy1_frame(
    handle: *mut ScratchSyncHandle,
    cipher_ptr: *const u8,
    cipher_len: usize,
    out_msg_type: *mut u8,
    out_flags: *mut u16,
    out_seq: *mut u64,
    out_payload: *mut u8,
    out_cap: usize,
    out_payload_len: *mut usize,
) -> i32 {
    if handle.is_null()
        || out_msg_type.is_null()
        || out_flags.is_null()
        || out_seq.is_null()
        || out_payload_len.is_null()
    {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and length.
    let cipher = match unsafe { read_bounded_bytes(cipher_ptr, cipher_len, MAX_TRANSPORT_FRAME_BYTES) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `handle` verified non-null above.
    let session = unsafe { &mut (*handle).inner };
    let (hdr, payload) = match session.decrypt_ssy1_frame(cipher) {
        Ok(res) => res,
        Err(e) => return e.code(),
    };
    if payload.len() > out_cap || (!payload.is_empty() && out_payload.is_null()) {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: All output pointers and capacity verified above.
    unsafe {
        *out_msg_type = hdr.msg_type.as_u8();
        *out_flags = hdr.flags;
        *out_seq = hdr.seq;
        *out_payload_len = payload.len();
        if !payload.is_empty() {
            ptr::copy_nonoverlapping(payload.as_ptr(), out_payload, payload.len());
        }
    }
    0
}

/// Return `1` when the sync session reached the 16 MiB or 4,096-frame rekey threshold, `0` otherwise, `< 0` on NULL.
///
/// # Safety
/// - `handle` must be NULL or a live pointer from `scratchsync_new_*`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Checks non-null before shared borrow.
pub unsafe extern "C" fn scratchsync_needs_rekey(handle: *const ScratchSyncHandle) -> i32 {
    if handle.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `handle` verified non-null above.
    i32::from(unsafe { (*handle).inner.needs_rekey() })
}

/// Rotate the outgoing Noise symmetric cipher key after emitting `MsgType::Rekey`.
///
/// # Safety
/// - `handle` must be a live pointer from `scratchsync_new_*`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Checks non-null before mutable borrow.
pub unsafe extern "C" fn scratchsync_rekey_outgoing(handle: *mut ScratchSyncHandle) -> i32 {
    if handle.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `handle` verified non-null above.
    match unsafe { (*handle).inner.rekey_outgoing() } {
        Ok(()) => 0,
        Err(e) => e.code(),
    }
}

/// Rotate the incoming Noise symmetric cipher key after decrypting `MsgType::Rekey`.
///
/// # Safety
/// - `handle` must be a live pointer from `scratchsync_new_*`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Checks non-null before mutable borrow.
pub unsafe extern "C" fn scratchsync_rekey_incoming(handle: *mut ScratchSyncHandle) -> i32 {
    if handle.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `handle` verified non-null above.
    match unsafe { (*handle).inner.rekey_incoming() } {
        Ok(()) => 0,
        Err(e) => e.code(),
    }
}

/// Destroy a `ScratchSyncHandle`. Safe to call with `NULL`.
///
/// # Safety
/// - `handle` must be `NULL` or a live pointer from `scratchsync_new_*` not yet freed.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Drops `Box<ScratchSyncHandle>` only when non-null.
pub unsafe extern "C" fn scratchsync_free(handle: *mut ScratchSyncHandle) {
    if handle.is_null() {
        return;
    }
    // SAFETY: `handle` originated from `Box::into_raw` in `scratchsync_new_*`.
    let _ = unsafe { Box::from_raw(handle) };
}

/* =========================== Deterministic Merge =========================== */

/// Deterministically merge local and remote UTF-8 scratch buffers using Version Vectors
/// and optional LCA base text. Returns a heap-allocated packed big-endian `SMR1` buffer
/// (freed with `scratchsync_free_bytes(ptr, *out_result_len)`), or `NULL` on invalid input.
///
/// # Safety
/// - `local_peer_id` and `remote_peer_id` must be valid NUL-terminated UTF-8 C strings.
/// - Text and VV JSON pointers must be readable for their respective byte lengths.
/// - `base_text_ptr_or_null` may be `NULL` (meaning no LCA base available).
/// - `out_result_len` must be non-null and writable.
#[allow(clippy::too_many_arguments)]
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates every pointer, length bound, and UTF-8 slice before merging.
pub unsafe extern "C" fn scratchsync_merge_text(
    local_peer_id: *const c_char,
    local_text_ptr: *const u8,
    local_text_len: usize,
    local_vv_json_ptr: *const u8,
    local_vv_json_len: usize,
    remote_peer_id: *const c_char,
    remote_text_ptr: *const u8,
    remote_text_len: usize,
    remote_vv_json_ptr: *const u8,
    remote_vv_json_len: usize,
    base_text_ptr_or_null: *const u8,
    base_text_len: usize,
    out_result_len: *mut usize,
) -> *mut u8 {
    if out_result_len.is_null() {
        return ptr::null_mut();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_result_len = 0;
    }
    // SAFETY: All pointer reads enforce non-null and upper size bounds.
    let ids_and_slices = unsafe {
        (
            read_c_str(local_peer_id),
            read_c_str(remote_peer_id),
            read_bounded_bytes(local_text_ptr, local_text_len, MAX_BUFFER_BYTES),
            read_bounded_bytes(remote_text_ptr, remote_text_len, MAX_BUFFER_BYTES),
            read_bounded_bytes(local_vv_json_ptr, local_vv_json_len, 16_384),
            read_bounded_bytes(remote_vv_json_ptr, remote_vv_json_len, 16_384),
        )
    };
    let (
        Ok(local_id),
        Ok(remote_id),
        Ok(local_text_bytes),
        Ok(remote_text_bytes),
        Ok(local_vv_bytes),
        Ok(remote_vv_bytes),
    ) = ids_and_slices
    else {
        return ptr::null_mut();
    };
    let (Ok(local_text), Ok(remote_text), Ok(local_vv_json), Ok(remote_vv_json)) = (
        std::str::from_utf8(local_text_bytes),
        std::str::from_utf8(remote_text_bytes),
        std::str::from_utf8(local_vv_bytes),
        std::str::from_utf8(remote_vv_bytes),
    ) else {
        return ptr::null_mut();
    };
    let (Ok(local_vv), Ok(remote_vv)) = (
        VersionVector::from_json(local_vv_json),
        VersionVector::from_json(remote_vv_json),
    ) else {
        return ptr::null_mut();
    };
    let base_text: Option<&str> = if base_text_ptr_or_null.is_null() {
        None
    } else {
        // SAFETY: Non-null base pointer validated with `MAX_BUFFER_BYTES` bound.
        let Ok(b_bytes) = (unsafe {
            read_bounded_bytes(base_text_ptr_or_null, base_text_len, MAX_BUFFER_BYTES)
        }) else {
            return ptr::null_mut();
        };
        let Ok(b_str) = std::str::from_utf8(b_bytes) else {
            return ptr::null_mut();
        };
        Some(b_str)
    };
    let Ok(outcome) = merge_buffers(
        local_id,
        local_text,
        &local_vv,
        remote_id,
        remote_text,
        &remote_vv,
        base_text,
    ) else {
        return ptr::null_mut();
    };
    let Ok(encoded) = encode_merge_outcome(&outcome) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_result_len` verified non-null above.
    unsafe { into_raw_bytes(encoded, out_result_len) }
}

/* =========================== RFC 9382 SPAKE2 & PAKE Pairing =========================== */

/// Generate a uniform CSPRNG 6-digit ASCII pairing PIN + NUL terminator into `out_pin_buf`.
///
/// # Safety
/// - `out_pin_buf` must be non-null and writable for at least `out_pin_cap` (`>= 7`) bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointer and capacity before writing 7 bytes (6 ASCII digits + NUL).
pub unsafe extern "C" fn scratchsync_generate_pin(
    out_pin_buf: *mut c_char,
    out_pin_cap: usize,
) -> i32 {
    if out_pin_buf.is_null() {
        return SyncError::InvalidArgument.code();
    }
    if out_pin_cap < PAKE_PIN_LEN + 1 {
        return SyncError::BufferTooSmall.code();
    }
    match generate_pairing_pin() {
        Ok(pin) => {
            // SAFETY: `out_pin_buf` verified non-null and `out_pin_cap >= 7`.
            unsafe {
                ptr::copy_nonoverlapping(pin.as_ptr(), out_pin_buf.cast::<u8>(), PAKE_PIN_LEN);
                *out_pin_buf.add(PAKE_PIN_LEN) = 0;
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Create an RFC 9382 SPAKE2 Initiator handle from a 6-digit PIN and write the 33-byte
/// wire message (`0x03 || pA`) into `out_msg33`. Returns `NULL` on invalid PIN or capacity.
///
/// # Safety
/// - `pin` must be a valid NUL-terminated UTF-8 C string when non-null.
/// - `out_msg33` must be non-null and writable for at least `out_msg_cap` (`>= 33`) bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointers and capacity before reading PIN and writing 33-byte share.
pub unsafe extern "C" fn scratchpake_new_initiator(
    pin: *const c_char,
    out_msg33: *mut u8,
    out_msg_cap: usize,
) -> *mut ScratchPakeHandle {
    if out_msg33.is_null() || out_msg_cap < PAKE_MSG_LEN {
        return ptr::null_mut();
    }
    // SAFETY: `read_c_str` validates non-null and UTF-8.
    let Ok(pin_str) = (unsafe { read_c_str(pin) }) else {
        return ptr::null_mut();
    };
    let Ok((inner, msg)) = PakeState::new_initiator(pin_str.as_bytes()) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_msg33` verified non-null and `out_msg_cap >= PAKE_MSG_LEN`.
    unsafe {
        ptr::copy_nonoverlapping(msg.as_ptr(), out_msg33, PAKE_MSG_LEN);
    }
    Box::into_raw(Box::new(ScratchPakeHandle { inner }))
}

/// Create an RFC 9382 SPAKE2 Responder handle from a 6-digit PIN and the Initiator's
/// 33-byte message (`0x03 || pA`), writing the Responder's 33-byte message (`0x03 || pB`)
/// into `out_msg33`. Returns `NULL` on invalid PIN, bad share, or insufficient capacity.
///
/// # Safety
/// - `pin` must be a valid NUL-terminated UTF-8 C string when non-null.
/// - `peer_msg33` must be readable for `peer_msg_len` bytes when non-null.
/// - `out_msg33` must be non-null and writable for at least `out_msg_cap` (`>= 33`) bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers, lengths, and output capacity before dereferencing.
pub unsafe extern "C" fn scratchpake_new_responder(
    pin: *const c_char,
    peer_msg33: *const u8,
    peer_msg_len: usize,
    out_msg33: *mut u8,
    out_msg_cap: usize,
) -> *mut ScratchPakeHandle {
    if out_msg33.is_null() || out_msg_cap < PAKE_MSG_LEN {
        return ptr::null_mut();
    }
    // SAFETY: `read_c_str` and `read_bounded_bytes` validate non-null and bounds.
    let parsed = unsafe {
        (
            read_c_str(pin),
            read_bounded_bytes(peer_msg33, peer_msg_len, PAKE_MSG_LEN),
        )
    };
    let (Ok(pin_str), Ok(peer_msg)) = parsed else {
        return ptr::null_mut();
    };
    let Ok((inner, msg)) = PakeState::new_responder(pin_str.as_bytes(), peer_msg) else {
        return ptr::null_mut();
    };
    // SAFETY: `out_msg33` verified non-null and `out_msg_cap >= PAKE_MSG_LEN`.
    unsafe {
        ptr::copy_nonoverlapping(msg.as_ptr(), out_msg33, PAKE_MSG_LEN);
    }
    Box::into_raw(Box::new(ScratchPakeHandle { inner }))
}

/// Complete an Initiator SPAKE2 exchange with the Responder's 33-byte share `peer_msg33`,
/// writing the derived 32-byte `pake_psk` into `out_psk32` and the 83-byte Noise prologue
/// into `out_prologue83`.
///
/// # Safety
/// - `handle`, `out_psk32`, and `out_prologue83` must be non-null.
/// - `peer_msg33` must be readable for `peer_msg_len` bytes when non-null.
/// - `out_psk32` must be writable for 32 bytes; `out_prologue83` writable for `>= 83` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, pointers, lengths, and output capacities.
pub unsafe extern "C" fn scratchpake_finish_initiator(
    handle: *mut ScratchPakeHandle,
    peer_msg33: *const u8,
    peer_msg_len: usize,
    out_psk32: *mut u8,
    out_prologue83: *mut u8,
    out_prologue_cap: usize,
) -> i32 {
    if handle.is_null() || out_psk32.is_null() || out_prologue83.is_null() {
        return SyncError::InvalidArgument.code();
    }
    if out_prologue_cap < PAKE_PROLOGUE_LEN {
        return SyncError::BufferTooSmall.code();
    }
    if peer_msg_len != PAKE_MSG_LEN {
        return SyncError::WireFormat.code();
    }
    // SAFETY: Bounded read validates pointer and exact 33-byte length.
    let peer_msg = match unsafe { read_bounded_bytes(peer_msg33, peer_msg_len, PAKE_MSG_LEN) } {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `handle` verified non-null above.
    let state = unsafe { &mut (*handle).inner };
    match state.finish_initiator(peer_msg) {
        Ok((psk, prologue)) => {
            // SAFETY: Output pointers verified non-null and sized above.
            unsafe {
                ptr::copy_nonoverlapping(psk.as_bytes().as_ptr(), out_psk32, KEY_LEN);
                ptr::copy_nonoverlapping(prologue.as_ptr(), out_prologue83, PAKE_PROLOGUE_LEN);
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Complete a Responder SPAKE2 exchange, writing the derived 32-byte `pake_psk` into
/// `out_psk32` and the 83-byte Noise prologue into `out_prologue83`.
///
/// # Safety
/// - `handle`, `out_psk32`, and `out_prologue83` must be non-null.
/// - `out_psk32` must be writable for 32 bytes; `out_prologue83` writable for `>= 83` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, pointers, and output capacities.
pub unsafe extern "C" fn scratchpake_finish_responder(
    handle: *mut ScratchPakeHandle,
    out_psk32: *mut u8,
    out_prologue83: *mut u8,
    out_prologue_cap: usize,
) -> i32 {
    if handle.is_null() || out_psk32.is_null() || out_prologue83.is_null() {
        return SyncError::InvalidArgument.code();
    }
    if out_prologue_cap < PAKE_PROLOGUE_LEN {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `handle` verified non-null above.
    let state = unsafe { &mut (*handle).inner };
    match state.finish_responder() {
        Ok((psk, prologue)) => {
            // SAFETY: Output pointers verified non-null and sized above.
            unsafe {
                ptr::copy_nonoverlapping(psk.as_bytes().as_ptr(), out_psk32, KEY_LEN);
                ptr::copy_nonoverlapping(prologue.as_ptr(), out_prologue83, PAKE_PROLOGUE_LEN);
            }
            0
        }
        Err(e) => e.code(),
    }
}

/// Destroy a `ScratchPakeHandle`, zeroizing all internal scalars and key material.
/// Safe to call with `NULL`.
///
/// # Safety
/// - `handle` must be `NULL` or a live pointer from `scratchpake_new_*` not yet freed.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Drops `Box<ScratchPakeHandle>` only when non-null.
pub unsafe extern "C" fn scratchpake_free(handle: *mut ScratchPakeHandle) {
    if handle.is_null() {
        return;
    }
    // SAFETY: `handle` originated from `Box::into_raw` in `scratchpake_new_*`.
    let _ = unsafe { Box::from_raw(handle) };
}

/// Create a PAKE-bound `PairingSession` Initiator (`Noise_XXpsk3`) handle.
/// Returns `NULL` on invalid keys or prologue.
///
/// # Safety
/// - `local_sk32` and `pake_psk32` must be readable for 32 bytes when non-null.
/// - `prologue` must be readable for `prologue_len` bytes when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates key buffers and bounded prologue slice before constructing session.
pub unsafe extern "C" fn scratchpair_new_pake_initiator(
    local_sk32: *const u8,
    pake_psk32: *const u8,
    prologue: *const u8,
    prologue_len: usize,
) -> *mut ScratchPairHandle {
    // SAFETY: `read_key_32` and `read_bounded_bytes` check null and bounds.
    let inputs = unsafe {
        (
            read_key_32(local_sk32),
            read_key_32(pake_psk32),
            read_bounded_bytes(prologue, prologue_len, PAKE_PROLOGUE_LEN),
        )
    };
    let (Ok(sk), Ok(psk), Ok(prol)) = inputs else {
        return ptr::null_mut();
    };
    let Ok(inner) = PairingSession::new_pake_initiator(&sk, &psk, prol) else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(ScratchPairHandle { inner }))
}

/// Create a PAKE-bound `PairingSession` Responder (`Noise_XXpsk3`) handle.
/// Returns `NULL` on invalid keys or prologue.
///
/// # Safety
/// - `local_sk32` and `pake_psk32` must be readable for 32 bytes when non-null.
/// - `prologue` must be readable for `prologue_len` bytes when non-null.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates key buffers and bounded prologue slice before constructing session.
pub unsafe extern "C" fn scratchpair_new_pake_responder(
    local_sk32: *const u8,
    pake_psk32: *const u8,
    prologue: *const u8,
    prologue_len: usize,
) -> *mut ScratchPairHandle {
    // SAFETY: `read_key_32` and `read_bounded_bytes` check null and bounds.
    let inputs = unsafe {
        (
            read_key_32(local_sk32),
            read_key_32(pake_psk32),
            read_bounded_bytes(prologue, prologue_len, PAKE_PROLOGUE_LEN),
        )
    };
    let (Ok(sk), Ok(psk), Ok(prol)) = inputs else {
        return ptr::null_mut();
    };
    let Ok(inner) = PairingSession::new_pake_responder(&sk, &psk, prol) else {
        return ptr::null_mut();
    };
    Box::into_raw(Box::new(ScratchPairHandle { inner }))
}

/// Compute symmetric 6-word identity safety words over `(pk_a32, pk_b32)` and write a
/// NUL-terminated UTF-8 string into `out_buf[0..out_cap]`.
///
/// # Safety
/// - `pk_a32` and `pk_b32` must be readable for 32 bytes when non-null.
/// - `out_buf` must be non-null and writable for `out_cap` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointers and output capacity before copying NUL-terminated string.
pub unsafe extern "C" fn scratchsync_identity_safety_words(
    first_pk32: *const u8,
    second_pk32: *const u8,
    out_buf: *mut c_char,
    out_cap: usize,
) -> i32 {
    if out_buf.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `read_key_32` validates non-null pointers.
    let keys = unsafe { (read_key_32(first_pk32), read_key_32(second_pk32)) };
    let (Ok(first_pk), Ok(second_pk)) = keys else {
        return SyncError::InvalidArgument.code();
    };
    let words = match compute_identity_safety_words(&first_pk, &second_pk) {
        Ok(w) => w,
        Err(e) => return e.code(),
    };
    let bytes = words.as_bytes();
    if out_cap < bytes.len() + 1 {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `out_buf` verified non-null and `out_cap >= bytes.len() + 1`.
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr(), out_buf.cast::<u8>(), bytes.len());
        *out_buf.add(bytes.len()) = 0;
    }
    0
}

/* =========================== SMR-2 HLC, LCA & Merge v2 =========================== */

/// Advance a Hybrid Logical Clock monotonically and write the 54-char canonical ASCII
/// string + NUL terminator into `out_hlc_buf[0..out_hlc_cap]`.
///
/// # Safety
/// - `prev_hlc` may be `NULL` (treated as `""`) or a valid NUL-terminated UTF-8 C string.
/// - `peer_id` must be a valid NUL-terminated UTF-8 C string (32 lowercase hex chars).
/// - `out_hlc_buf` must be non-null and writable for at least `out_hlc_cap` (`>= 55`) bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates pointers and output capacity before copying 55 bytes.
pub unsafe extern "C" fn scratchsync_hlc_tick(
    prev_hlc: *const c_char,
    now_unix_ms: u64,
    peer_id: *const c_char,
    out_hlc_buf: *mut c_char,
    out_hlc_cap: usize,
) -> i32 {
    if out_hlc_buf.is_null() {
        return SyncError::InvalidArgument.code();
    }
    if out_hlc_cap < HLC_LEN + 1 {
        return SyncError::BufferTooSmall.code();
    }
    let prev = if prev_hlc.is_null() {
        ""
    } else {
        // SAFETY: Non-null `prev_hlc` validated by `read_c_str`.
        match unsafe { read_c_str(prev_hlc) } {
            Ok(s) => s,
            Err(e) => return e.code(),
        }
    };
    // SAFETY: `read_c_str` validates non-null and UTF-8.
    let pid = match unsafe { read_c_str(peer_id) } {
        Ok(s) => s,
        Err(e) => return e.code(),
    };
    let next = match hlc_tick(prev, now_unix_ms, pid) {
        Ok(s) => s,
        Err(e) => return e.code(),
    };
    let bytes = next.as_bytes();
    debug_assert_eq!(bytes.len(), HLC_LEN);
    // SAFETY: `out_hlc_buf` verified non-null and `out_hlc_cap >= 55`.
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr(), out_hlc_buf.cast::<u8>(), HLC_LEN);
        *out_hlc_buf.add(HLC_LEN) = 0;
    }
    0
}

/// Strictly symmetric LCA selection over two JSON arrays of `<= 16` 64-hex SHA-256 hashes.
/// Writes the 64-hex common ancestor hash + NUL (or empty `""` if none) into `out_sha_buf`
/// and returns `SCRATCHSYNC_OK` (`0`).
///
/// # Safety
/// - `local_ancestors_json` and `remote_ancestors_json` must be valid NUL-terminated UTF-8 C strings.
/// - `out_sha_buf` must be non-null and writable for `out_sha_cap` (`>= 65`) bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates all pointers and output capacity before writing hash or empty string.
pub unsafe extern "C" fn scratchsync_select_lca_json(
    local_ancestors_json: *const c_char,
    remote_ancestors_json: *const c_char,
    out_sha_buf: *mut c_char,
    out_sha_cap: usize,
) -> i32 {
    if out_sha_buf.is_null() {
        return SyncError::InvalidArgument.code();
    }
    if out_sha_cap == 0 {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `read_c_str` validates non-null and UTF-8 for both JSON strings.
    let parsed = unsafe { (read_c_str(local_ancestors_json), read_c_str(remote_ancestors_json)) };
    let (Ok(local_json), Ok(remote_json)) = parsed else {
        return SyncError::InvalidArgument.code();
    };
    let lca = match select_symmetric_lca_json(local_json, remote_json) {
        Ok(v) => v,
        Err(e) => return e.code(),
    };
    if let Some(sha) = lca {
        let bytes = sha.as_bytes();
        debug_assert_eq!(bytes.len(), SHA256_HEX_LEN);
        if out_sha_cap < SHA256_HEX_LEN + 1 {
            return SyncError::BufferTooSmall.code();
        }
        // SAFETY: `out_sha_buf` verified non-null and `out_sha_cap >= 65`.
        unsafe {
            ptr::copy_nonoverlapping(bytes.as_ptr(), out_sha_buf.cast::<u8>(), SHA256_HEX_LEN);
            *out_sha_buf.add(SHA256_HEX_LEN) = 0;
        }
    } else {
        // SAFETY: `out_sha_buf` verified non-null and `out_sha_cap >= 1`.
        unsafe {
            *out_sha_buf = 0;
        }
    }
    0
}

/// SMR-2 deterministic merge into a caller-supplied `SMR1` binary output buffer.
///
/// Writes the packed `SMR1` byte length into `*out_len`. If `out_cap` is smaller than
/// the encoded result, `*out_len` is still set to the required length and
/// `SCRATCHSYNC_ERR_BUFFER_TOO_SMALL` (`-16`) is returned.
///
/// # Safety
/// - `local_peer_id`, `local_text`, `local_vv_json`, `remote_peer_id`, `remote_text`, and
///   `remote_vv_json` must be valid NUL-terminated UTF-8 C strings.
/// - `local_hlc`, `remote_hlc`, and `base_text_nullable` may be `NULL` or valid NUL-terminated UTF-8 C strings.
/// - `out_buf` must be non-null and writable for `out_cap` bytes; `out_len` must be non-null.
#[allow(clippy::too_many_arguments)]
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates every pointer, UTF-8 string, and output capacity before copying.
pub unsafe extern "C" fn scratchsync_merge_text_v2(
    local_peer_id: *const c_char,
    local_text: *const c_char,
    local_vv_json: *const c_char,
    local_hlc: *const c_char,
    remote_peer_id: *const c_char,
    remote_text: *const c_char,
    remote_vv_json: *const c_char,
    remote_hlc: *const c_char,
    base_text_nullable: *const c_char,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if out_buf.is_null() || out_len.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    // SAFETY: `read_c_str` validates non-null and UTF-8 for each required argument.
    let req = unsafe {
        (
            read_c_str(local_peer_id),
            read_c_str(local_text),
            read_c_str(local_vv_json),
            read_c_str(remote_peer_id),
            read_c_str(remote_text),
            read_c_str(remote_vv_json),
        )
    };
    let (local_id, loc_txt, loc_vv_str, remote_id, rem_txt, rem_vv_str) = match req {
        (Ok(lid), Ok(ltxt), Ok(lvv), Ok(rid), Ok(rtxt), Ok(rvv)) => (lid, ltxt, lvv, rid, rtxt, rvv),
        (Err(e), _, _, _, _, _)
        | (_, Err(e), _, _, _, _)
        | (_, _, Err(e), _, _, _)
        | (_, _, _, Err(e), _, _)
        | (_, _, _, _, Err(e), _)
        | (_, _, _, _, _, Err(e)) => return e.code(),
    };
    let loc_hlc = if local_hlc.is_null() {
        ""
    } else {
        // SAFETY: Non-null `local_hlc` validated by `read_c_str`.
        match unsafe { read_c_str(local_hlc) } {
            Ok(s) => s,
            Err(e) => return e.code(),
        }
    };
    let rem_hlc = if remote_hlc.is_null() {
        ""
    } else {
        // SAFETY: Non-null `remote_hlc` validated by `read_c_str`.
        match unsafe { read_c_str(remote_hlc) } {
            Ok(s) => s,
            Err(e) => return e.code(),
        }
    };
    let base_text = if base_text_nullable.is_null() {
        None
    } else {
        // SAFETY: Non-null `base_text_nullable` validated by `read_c_str`.
        match unsafe { read_c_str(base_text_nullable) } {
            Ok(s) => Some(s),
            Err(e) => return e.code(),
        }
    };
    let local_vv = match VersionVector::from_json(loc_vv_str) {
        Ok(vv) => vv,
        Err(e) => return e.code(),
    };
    let remote_vv = match VersionVector::from_json(rem_vv_str) {
        Ok(vv) => vv,
        Err(e) => return e.code(),
    };
    let outcome = match merge_buffers_v2(
        local_id,
        loc_txt,
        &local_vv,
        loc_hlc,
        remote_id,
        rem_txt,
        &remote_vv,
        rem_hlc,
        base_text,
    ) {
        Ok(o) => o,
        Err(e) => return e.code(),
    };
    let encoded = match encode_merge_outcome(&outcome) {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = encoded.len();
    }
    if encoded.len() > out_cap {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `out_buf` verified non-null and `out_cap >= encoded.len()`.
    unsafe {
        ptr::copy_nonoverlapping(encoded.as_ptr(), out_buf, encoded.len());
    }
    0
}

/* =========================== Hybrid PQ ML-KEM-1024 FFI =========================== */

/// Initiator: build encrypted `PAIR_PQ_EK` (`0x05`, 1568 B `ek`) frame into `out_buf`.
///
/// # Safety
/// - `h`, `out_buf`, and `out_len` must be non-null; `out_buf` writable for `out_cap` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, output pointer, and required 1604-byte capacity before mutating state.
pub unsafe extern "C" fn scratchpair_build_pq_ek(
    h: *mut ScratchPairHandle,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if h.is_null() || out_buf.is_null() || out_len.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    if out_cap < PAIR_PQ_FRAME_LEN {
        // SAFETY: `out_len` verified non-null above.
        unsafe {
            *out_len = PAIR_PQ_FRAME_LEN;
        }
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `h` verified non-null above.
    let session = unsafe { &mut (*h).inner };
    let frame = match session.build_pq_ek_frame() {
        Ok(f) => f,
        Err(e) => return e.code(),
    };
    if frame.len() > out_cap {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `out_buf` and `out_len` verified non-null and sized above.
    unsafe {
        ptr::copy_nonoverlapping(frame.as_ptr(), out_buf, frame.len());
        *out_len = frame.len();
    }
    0
}

/// Responder: decrypt `PAIR_PQ_EK`, encapsulate `ML-KEM-1024`, and write encrypted `PAIR_PQ_CT`
/// (`0x06`, 1568 B `ct`) into `out_buf`.
///
/// # Safety
/// - `h`, `out_buf`, and `out_len` must be non-null; `in_frame` readable for `in_len` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, input bounds, and required 1604-byte capacity before mutating state.
pub unsafe extern "C" fn scratchpair_process_pq_ek_build_ct(
    h: *mut ScratchPairHandle,
    in_frame: *const u8,
    in_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if h.is_null() || out_buf.is_null() || out_len.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    if out_cap < PAIR_PQ_FRAME_LEN {
        // SAFETY: `out_len` verified non-null above.
        unsafe {
            *out_len = PAIR_PQ_FRAME_LEN;
        }
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: Bounded read validates pointer and max transport frame length.
    let frame_in = match unsafe { read_bounded_bytes(in_frame, in_len, MAX_TRANSPORT_FRAME_BYTES) }
    {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `h` verified non-null above.
    let session = unsafe { &mut (*h).inner };
    let frame_out = match session.process_pq_ek_and_build_ct_frame(frame_in) {
        Ok(f) => f,
        Err(e) => return e.code(),
    };
    if frame_out.len() > out_cap {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `out_buf` and `out_len` verified non-null and sized above.
    unsafe {
        ptr::copy_nonoverlapping(frame_out.as_ptr(), out_buf, frame_out.len());
        *out_len = frame_out.len();
    }
    0
}

/// Initiator: decrypt `PAIR_PQ_CT` (`0x06`) and decapsulate `ML-KEM-1024` shared secret.
///
/// # Safety
/// - `h` must be non-null; `in_frame` readable for `in_len` bytes when `in_len > 0`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and bounded input slice.
pub unsafe extern "C" fn scratchpair_process_pq_ct(
    h: *mut ScratchPairHandle,
    in_frame: *const u8,
    in_len: usize,
) -> i32 {
    if h.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and max transport frame length.
    let frame_in = match unsafe { read_bounded_bytes(in_frame, in_len, MAX_TRANSPORT_FRAME_BYTES) }
    {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `h` verified non-null above.
    let session = unsafe { &mut (*h).inner };
    match session.process_pq_ct_frame(frame_in) {
        Ok(()) => 0,
        Err(e) => e.code(),
    }
}

/// Sync Initiator (`seq = 0`): build encrypted `PQ_KEM_EK` (`0x18`, `ek || k_bind_i`) frame.
///
/// # Safety
/// - `h`, `out_buf`, and `out_len` must be non-null; `out_buf` writable for `out_cap` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, output pointer, and required 1636-byte capacity before mutating state.
pub unsafe extern "C" fn scratchsync_build_pq_kem_ek(
    h: *mut ScratchSyncHandle,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if h.is_null() || out_buf.is_null() || out_len.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    if out_cap < SYNC_PQ_FRAME_LEN {
        // SAFETY: `out_len` verified non-null above.
        unsafe {
            *out_len = SYNC_PQ_FRAME_LEN;
        }
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `h` verified non-null above.
    let session = unsafe { &mut (*h).inner };
    let frame = match session.build_pq_kem_ek_frame() {
        Ok(f) => f,
        Err(e) => return e.code(),
    };
    if frame.len() > out_cap {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `out_buf` and `out_len` verified non-null and sized above.
    unsafe {
        ptr::copy_nonoverlapping(frame.as_ptr(), out_buf, frame.len());
        *out_len = frame.len();
    }
    0
}

/// Sync Responder (`seq = 0`): decrypt `PQ_KEM_EK`, encapsulate `ML-KEM-1024`, write
/// pre-rekey `PQ_KEM_CT` (`0x19`, `ct || k_bind_r`), and immediately rekey both Noise
/// directional ciphers with `BLAKE2b-512` PQ-PFS keys.
///
/// # Safety
/// - `h`, `out_buf`, and `out_len` must be non-null; `in_frame` readable for `in_len` bytes.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle, input bounds, and required 1636-byte capacity before mutating state.
pub unsafe extern "C" fn scratchsync_process_pq_kem_ek_build_ct(
    h: *mut ScratchSyncHandle,
    in_frame: *const u8,
    in_len: usize,
    out_buf: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> i32 {
    if h.is_null() || out_buf.is_null() || out_len.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: `out_len` verified non-null above.
    unsafe {
        *out_len = 0;
    }
    if out_cap < SYNC_PQ_FRAME_LEN {
        // SAFETY: `out_len` verified non-null above.
        unsafe {
            *out_len = SYNC_PQ_FRAME_LEN;
        }
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: Bounded read validates pointer and max transport frame length.
    let frame_in = match unsafe { read_bounded_bytes(in_frame, in_len, MAX_TRANSPORT_FRAME_BYTES) }
    {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `h` verified non-null above.
    let session = unsafe { &mut (*h).inner };
    let frame_out = match session.process_pq_kem_ek_and_build_ct_frame(frame_in) {
        Ok(f) => f,
        Err(e) => return e.code(),
    };
    if frame_out.len() > out_cap {
        return SyncError::BufferTooSmall.code();
    }
    // SAFETY: `out_buf` and `out_len` verified non-null and sized above.
    unsafe {
        ptr::copy_nonoverlapping(frame_out.as_ptr(), out_buf, frame_out.len());
        *out_len = frame_out.len();
    }
    0
}

/// Sync Initiator (`seq = 0`): decrypt `PQ_KEM_CT` (`0x19`), decapsulate `ML-KEM-1024`,
/// and immediately rekey both Noise directional ciphers with `BLAKE2b-512` PQ-PFS keys.
///
/// # Safety
/// - `h` must be non-null; `in_frame` readable for `in_len` bytes when `in_len > 0`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-sync`.
#[unsafe(no_mangle)]
// SAFETY: Validates handle and bounded input slice.
pub unsafe extern "C" fn scratchsync_process_pq_kem_ct(
    h: *mut ScratchSyncHandle,
    in_frame: *const u8,
    in_len: usize,
) -> i32 {
    if h.is_null() {
        return SyncError::InvalidArgument.code();
    }
    // SAFETY: Bounded read validates pointer and max transport frame length.
    let frame_in = match unsafe { read_bounded_bytes(in_frame, in_len, MAX_TRANSPORT_FRAME_BYTES) }
    {
        Ok(b) => b,
        Err(e) => return e.code(),
    };
    // SAFETY: `h` verified non-null above.
    let session = unsafe { &mut (*h).inner };
    match session.process_pq_kem_ct_frame(frame_in) {
        Ok(()) => 0,
        Err(e) => e.code(),
    }
}
