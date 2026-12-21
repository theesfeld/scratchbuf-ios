// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Pure-Rust C-FFI entry points for `scratchbuf-core`.
//!
//! All domain parsing, math evaluation, Markdown styling, and Org-mode folding
//! live inside `crate::engine` under `#![forbid(unsafe_code)]`.

pub mod engine;

use std::ffi::{CStr, CString, c_char};
use std::ptr;
use std::slice;

use engine::types::{AnalyzeError, AnalyzeOptions, AnalyzeResponse, BufferStats};

/// Convert a serialized JSON string into a heap-allocated C string.
/// `serde_json` always escapes `\0` as `\u0000`, so no linear pre-scan is needed.
fn into_raw_c_string(payload: String) -> *mut c_char {
    CString::new(payload).map_or(ptr::null_mut(), CString::into_raw)
}

/// Analyze a length-delimited UTF-8 scratch buffer and return JSON describing
/// inline math ghosts, Markdown/Org spans, Org heading fold ranges, checkboxes,
/// and buffer stats.
///
/// Embedded NUL bytes within `text_ptr[0..text_len]` are handled safely.
///
/// # Safety
/// - When `text_len > 0`, `text_ptr` must be valid for reads of `text_len` bytes.
/// - When `options_len > 0`, `options_ptr` must be valid for reads of `options_len` bytes.
/// - The returned pointer must be freed exactly once with `scratchbuf_free_string`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-core`.
#[unsafe(no_mangle)]
// SAFETY: C ABI entry validates pointer nullability and UTF-8 before calling safe Rust.
pub unsafe extern "C" fn scratchbuf_analyze_utf8(
    text_ptr: *const u8,
    text_len: usize,
    options_ptr: *const u8,
    options_len: usize,
) -> *mut c_char {
    let text_bytes: &[u8] = if text_ptr.is_null() {
        if text_len == 0 {
            &[]
        } else {
            let resp = AnalyzeResponse::with_error(
                AnalyzeError::new("null_input", "Input text pointer was NULL"),
                BufferStats::default(),
            );
            return into_raw_c_string(resp.to_json_string());
        }
    } else {
        // SAFETY: Caller guarantees `text_ptr` is readable for `text_len` bytes.
        unsafe { slice::from_raw_parts(text_ptr, text_len) }
    };

    let Ok(text) = std::str::from_utf8(text_bytes) else {
        let resp = AnalyzeResponse::with_error(
            AnalyzeError::new("invalid_utf8", "Input text was not valid UTF-8"),
            BufferStats::default(),
        );
        return into_raw_c_string(resp.to_json_string());
    };

    let options = if options_ptr.is_null() || options_len == 0 {
        AnalyzeOptions::default()
    } else {
        // SAFETY: Caller guarantees `options_ptr` is readable for `options_len` bytes.
        let opt_bytes = unsafe { slice::from_raw_parts(options_ptr, options_len) };
        if let Some(parsed) = std::str::from_utf8(opt_bytes)
            .ok()
            .and_then(|s| serde_json::from_str::<AnalyzeOptions>(s).ok())
        {
            parsed
        } else {
            let resp = AnalyzeResponse::with_error(
                AnalyzeError::new("invalid_options", "Malformed options JSON"),
                BufferStats::default(),
            );
            return into_raw_c_string(resp.to_json_string());
        }
    };

    let response = engine::analyze(text, &options);
    into_raw_c_string(response.to_json_string())
}

/// Backwards-compatible NUL-terminated C-string wrapper around `scratchbuf_analyze_utf8`.
///
/// # Safety
/// - `text_utf8` must be either `NULL` or a valid NUL-terminated UTF-8 C string.
/// - `options_json` must be either `NULL` or a valid NUL-terminated UTF-8 C string.
/// - The returned pointer must be freed exactly once with `scratchbuf_free_string`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-core`.
#[unsafe(no_mangle)]
// SAFETY: C ABI entry validates pointer nullability before delegating to `scratchbuf_analyze_utf8`.
pub unsafe extern "C" fn scratchbuf_analyze_json(
    text_utf8: *const c_char,
    options_json: *const c_char,
) -> *mut c_char {
    if text_utf8.is_null() {
        let resp = AnalyzeResponse::with_error(
            AnalyzeError::new("null_input", "Input text pointer was NULL"),
            BufferStats::default(),
        );
        return into_raw_c_string(resp.to_json_string());
    }

    // SAFETY: Caller guarantees `text_utf8` is a valid NUL-terminated C string.
    let text_bytes = unsafe { CStr::from_ptr(text_utf8) }.to_bytes();

    let (opt_ptr, opt_len) = if options_json.is_null() {
        (ptr::null(), 0)
    } else {
        // SAFETY: Caller guarantees `options_json` is a valid NUL-terminated C string.
        let opt_bytes = unsafe { CStr::from_ptr(options_json) }.to_bytes();
        (opt_bytes.as_ptr(), opt_bytes.len())
    };

    // SAFETY: Both slices are valid for their exact lengths for the duration of this call.
    unsafe { scratchbuf_analyze_utf8(text_bytes.as_ptr(), text_bytes.len(), opt_ptr, opt_len) }
}

/// Free a C string previously returned by `scratchbuf_analyze_utf8` or `scratchbuf_analyze_json`.
///
/// # Safety
/// - `ptr` must be `NULL` or a pointer returned by `scratchbuf_analyze_utf8` /
///   `scratchbuf_analyze_json` that has not yet been freed.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-core`.
#[unsafe(no_mangle)]
// SAFETY: Deallocates only pointers originally returned by `CString::into_raw`.
pub unsafe extern "C" fn scratchbuf_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    // SAFETY: `ptr` originated from `CString::into_raw()` in `into_raw_c_string`.
    let _ = unsafe { CString::from_raw(ptr) };
}

#[cfg(test)]
mod ffi_tests {
    use super::*;

    #[test]
    fn length_delimited_ffi_handles_embedded_nul_and_empty_null_ptr() {
        let input = "5+5=\0\n2+3=";
        let opts = b"{}";
        // SAFETY: Valid slices passed with exact lengths; pointer freed once below.
        let raw = unsafe {
            scratchbuf_analyze_utf8(input.as_ptr(), input.len(), opts.as_ptr(), opts.len())
        };
        assert!(!raw.is_null());
        // SAFETY: `raw` is a valid NUL-terminated JSON C string returned by `scratchbuf_analyze_utf8`.
        let json_str = unsafe { CStr::from_ptr(raw) }
            .to_str()
            .expect("valid utf8 json")
            .to_string();
        // SAFETY: Freed exactly once.
        unsafe { scratchbuf_free_string(raw) };

        let parsed: AnalyzeResponse = serde_json::from_str(&json_str).expect("valid response json");
        assert!(parsed.error.is_none());
        assert_eq!(parsed.stats.utf16_len, input.encode_utf16().count() as u32);
        assert_eq!(parsed.ghosts.len(), 1);
        assert_eq!(parsed.ghosts[0].formatted_result, "5");

        // Empty buffer with NULL pointer and length 0 succeeds cleanly (Swift empty Data/String)
        // SAFETY: `text_len == 0` and `options_len == 0` are valid empty inputs.
        let empty_raw = unsafe { scratchbuf_analyze_utf8(ptr::null(), 0, ptr::null(), 0) };
        assert!(!empty_raw.is_null());
        // SAFETY: Valid C string returned by `scratchbuf_analyze_utf8`.
        let empty_json = unsafe { CStr::from_ptr(empty_raw) }
            .to_str()
            .expect("valid utf8 json")
            .to_string();
        // SAFETY: Freed exactly once.
        unsafe { scratchbuf_free_string(empty_raw) };
        let empty_parsed: AnalyzeResponse =
            serde_json::from_str(&empty_json).expect("valid empty response");
        assert!(empty_parsed.error.is_none());
        assert_eq!(empty_parsed.stats.utf16_len, 0);
    }

    #[test]
    fn legacy_c_string_wrapper_delegates_cleanly() {
        let text = CString::new("60mph to km/h=").expect("cstring");
        // SAFETY: Valid NUL-terminated C string; NULL options uses defaults.
        let raw = unsafe { scratchbuf_analyze_json(text.as_ptr(), ptr::null()) };
        assert!(!raw.is_null());
        // SAFETY: Valid C string returned by `scratchbuf_analyze_json`.
        let json_str = unsafe { CStr::from_ptr(raw) }
            .to_str()
            .expect("valid utf8 json")
            .to_string();
        // SAFETY: Freed exactly once.
        unsafe { scratchbuf_free_string(raw) };

        let parsed: AnalyzeResponse = serde_json::from_str(&json_str).expect("valid json");
        assert!(parsed.error.is_none());
        assert_eq!(parsed.ghosts.len(), 1);
        assert_eq!(parsed.ghosts[0].formatted_result, "96.56 km/h");
    }
}
