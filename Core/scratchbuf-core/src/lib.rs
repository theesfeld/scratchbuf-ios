// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Pure-Rust C-FFI entry points for `scratchbuf-core`.
//!
//! All domain parsing, math evaluation, Markdown styling, Org-mode folding,
//! and binary wire encoding live inside `crate::engine` under `#![forbid(unsafe_code)]`.

pub mod engine;

use std::ptr;
use std::slice;

use engine::types::{
    AnalyzeError, AnalyzeOptions, AnalyzeResponse, BufferStats, MAX_BUFFER_BYTES,
};
use engine::wire;

/// Encode `response` into the flat `#[repr(C)]` packed binary format and return
/// a heap-allocated byte pointer while storing its exact byte length in `out_len`.
///
/// # Safety
/// - `out_len` must be a valid, non-null, writable pointer to `usize`.
// SAFETY: Private FFI helper; callers verify `out_len` is non-null and writable before calling.
unsafe fn into_raw_wire_buffer(response: &AnalyzeResponse, out_len: *mut usize) -> *mut u8 {
    let encoded: Box<[u8]> = wire::encode(response).into_boxed_slice();
    let len = encoded.len();
    // SAFETY: Caller verified `out_len` is non-null and writable.
    unsafe {
        *out_len = len;
    }
    Box::into_raw(encoded).cast::<u8>()
}

/// Analyze a length-delimited UTF-8 scratch buffer and return a heap-allocated
/// packed binary wire buffer (`SBW1`) describing inline math ghosts, Markdown/Org
/// spans, unified heading fold trees, checkboxes, and buffer statistics.
///
/// Embedded NUL bytes within `text_ptr[0..text_len]` are handled safely.
/// Option bitflags: `OPT_MARKDOWN = 1`, `OPT_ORG = 2`, `OPT_MATH = 4`.
///
/// # Safety
/// - `out_len` must be non-null and valid for writes of `usize`.
/// - When `text_len > 0`, `text_ptr` must be valid for reads of `text_len` bytes.
/// - The returned pointer must be freed exactly once with
///   `scratchbuf_free_buffer(ptr, *out_len)`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-core`.
#[unsafe(no_mangle)]
// SAFETY: C ABI entry validates pointer nullability and UTF-8 before calling safe Rust.
pub unsafe extern "C" fn scratchbuf_analyze_bin(
    text_ptr: *const u8,
    text_len: usize,
    options_flags: u32,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return ptr::null_mut();
    }

    let text_bytes: &[u8] = if text_ptr.is_null() {
        if text_len == 0 {
            &[]
        } else {
            let resp = AnalyzeResponse::with_error(
                AnalyzeError::new("null_input", "Input text pointer was NULL"),
                BufferStats::default(),
            );
            // SAFETY: `out_len` was checked non-null above.
            return unsafe { into_raw_wire_buffer(&resp, out_len) };
        }
    } else if text_len > MAX_BUFFER_BYTES {
        let mut resp = AnalyzeResponse::with_error(
            AnalyzeError::new(
                "buffer_limit_exceeded",
                "Buffer exceeds the 1 MiB maximum analysis size",
            ),
            BufferStats::default(),
        );
        resp.truncated = true;
        // SAFETY: `out_len` was checked non-null above.
        return unsafe { into_raw_wire_buffer(&resp, out_len) };
    } else {
        // SAFETY: Caller guarantees `text_ptr` is readable for `text_len` bytes, and `text_len <= MAX_BUFFER_BYTES` (<= `isize::MAX`).
        unsafe { slice::from_raw_parts(text_ptr, text_len) }
    };

    let Ok(text) = std::str::from_utf8(text_bytes) else {
        let resp = AnalyzeResponse::with_error(
            AnalyzeError::new("invalid_utf8", "Input text was not valid UTF-8"),
            BufferStats::default(),
        );
        // SAFETY: `out_len` was checked non-null above.
        return unsafe { into_raw_wire_buffer(&resp, out_len) };
    };

    let options = AnalyzeOptions::from_flags(options_flags);
    let response = engine::analyze(text, &options);
    // SAFETY: `out_len` was checked non-null above.
    unsafe { into_raw_wire_buffer(&response, out_len) }
}

/// Free a packed binary wire buffer returned by `scratchbuf_analyze_bin`.
///
/// # Safety
/// - `ptr` must be `NULL` or a pointer returned by `scratchbuf_analyze_bin` that
///   has not yet been freed, paired with its exact `*out_len`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-core`.
#[unsafe(no_mangle)]
// SAFETY: Reconstructs and drops only the exact `Box<[u8]>` returned by `into_raw_wire_buffer`.
pub unsafe extern "C" fn scratchbuf_free_buffer(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    // SAFETY: `ptr` and `len` originated from `Box::<[u8]>::into_raw` in `into_raw_wire_buffer`.
    let _ = unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(ptr, len)) };
}

#[cfg(test)]
mod ffi_tests {
    use super::*;
    use engine::types::{OPT_MARKDOWN, OPT_MATH, OPT_ORG};

    #[test]
    fn packed_binary_ffi_handles_embedded_nul_empty_null_and_errors() {
        let input = "5+5=\0\n2+3=";
        let mut out_len: usize = 0;
        let flags = OPT_MARKDOWN | OPT_MATH;
        // SAFETY: Valid slice and writable `out_len`; buffer freed once below.
        let raw = unsafe { scratchbuf_analyze_bin(input.as_ptr(), input.len(), flags, &raw mut out_len) };
        assert!(!raw.is_null());
        assert!(out_len >= 68);
        // SAFETY: `raw` is valid for `out_len` bytes until `scratchbuf_free_buffer`.
        let wire_bytes = unsafe { slice::from_raw_parts(raw, out_len) }.to_vec();
        // SAFETY: Freed exactly once with exact length.
        unsafe { scratchbuf_free_buffer(raw, out_len) };

        let parsed = wire::decode(&wire_bytes).expect("valid wire buffer");
        assert!(parsed.error.is_none());
        assert_eq!(parsed.stats.utf16_len, input.encode_utf16().count() as u32);
        assert_eq!(parsed.ghosts.len(), 1);
        assert_eq!(parsed.ghosts[0].formatted_result, "5");

        // Empty buffer with NULL pointer and len 0 succeeds cleanly.
        let mut empty_len: usize = 0;
        // SAFETY: `text_len == 0` with NULL ptr is valid.
        let empty_raw = unsafe { scratchbuf_analyze_bin(ptr::null(), 0, flags, &raw mut empty_len) };
        assert!(!empty_raw.is_null());
        // SAFETY: Valid slice for `empty_len`.
        let empty_bytes = unsafe { slice::from_raw_parts(empty_raw, empty_len) }.to_vec();
        // SAFETY: Freed once.
        unsafe { scratchbuf_free_buffer(empty_raw, empty_len) };
        let empty_parsed = wire::decode(&empty_bytes).expect("valid empty wire");
        assert!(empty_parsed.error.is_none());
        assert_eq!(empty_parsed.stats.utf16_len, 0);

        // Non-zero length with NULL pointer returns structured `null_input` error.
        let mut err_len: usize = 0;
        // SAFETY: Null text pointer with non-zero length is safely rejected without dereferencing.
        let err_raw = unsafe { scratchbuf_analyze_bin(ptr::null(), 5, OPT_ORG, &raw mut err_len) };
        assert!(!err_raw.is_null());
        // SAFETY: Valid slice for `err_len`.
        let err_bytes = unsafe { slice::from_raw_parts(err_raw, err_len) }.to_vec();
        // SAFETY: Freed once.
        unsafe { scratchbuf_free_buffer(err_raw, err_len) };
        let err_parsed = wire::decode(&err_bytes).expect("valid error wire");
        assert_eq!(
            err_parsed.error.as_ref().map(|e| e.code.as_str()),
            Some("null_input")
        );

        // NULL out_len returns NULL safely.
        // SAFETY: Null `out_len` is checked before writing.
        assert!(unsafe { scratchbuf_analyze_bin(ptr::null(), 0, 0, ptr::null_mut()) }.is_null());
    }

    #[test]
    fn ffi_rejects_oversized_buffer_before_dereference_or_utf8_scan() {
        // 1. Invalid UTF-8 bytes with length > MAX_BUFFER_BYTES must return
        //    `buffer_limit_exceeded` (NOT `invalid_utf8`) with `truncated = true`,
        //    proving the size check runs before `slice::from_raw_parts` / `from_utf8`.
        let invalid_byte: [u8; 1] = [0xFF];
        let mut over_len: usize = 0;
        // SAFETY: `text_len > MAX_BUFFER_BYTES` short-circuits before dereferencing `text_ptr`.
        let over_raw = unsafe {
            scratchbuf_analyze_bin(
                invalid_byte.as_ptr(),
                MAX_BUFFER_BYTES + 1,
                OPT_MARKDOWN | OPT_MATH,
                &raw mut over_len,
            )
        };
        assert!(!over_raw.is_null());
        // SAFETY: Valid slice for `over_len`.
        let over_bytes = unsafe { slice::from_raw_parts(over_raw, over_len) }.to_vec();
        // SAFETY: Freed once.
        unsafe { scratchbuf_free_buffer(over_raw, over_len) };
        let over_parsed = wire::decode(&over_bytes).expect("valid oversized error wire");
        assert_eq!(
            over_parsed.error.as_ref().map(|e| e.code.as_str()),
            Some("buffer_limit_exceeded")
        );
        assert!(over_parsed.truncated);

        // 2. Extreme corrupted `text_len` (`usize::MAX` > `isize::MAX`) with non-null ptr
        //    must also safely return `buffer_limit_exceeded` without constructing a slice.
        let mut max_len: usize = 0;
        // SAFETY: `text_len > MAX_BUFFER_BYTES` short-circuits before `slice::from_raw_parts`.
        let max_raw = unsafe {
            scratchbuf_analyze_bin(
                invalid_byte.as_ptr(),
                usize::MAX,
                OPT_ORG,
                &raw mut max_len,
            )
        };
        assert!(!max_raw.is_null());
        // SAFETY: Valid slice for `max_len`.
        let max_bytes = unsafe { slice::from_raw_parts(max_raw, max_len) }.to_vec();
        // SAFETY: Freed once.
        unsafe { scratchbuf_free_buffer(max_raw, max_len) };
        let max_parsed = wire::decode(&max_bytes).expect("valid usize::MAX error wire");
        assert_eq!(
            max_parsed.error.as_ref().map(|e| e.code.as_str()),
            Some("buffer_limit_exceeded")
        );
        assert!(max_parsed.truncated);
    }
}
