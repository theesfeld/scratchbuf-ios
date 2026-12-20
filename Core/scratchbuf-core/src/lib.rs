// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Pure-Rust C-FFI entry points for `scratchbuf-core`.
//!
//! All domain parsing, math evaluation, Markdown styling, and Org-mode folding
//! live inside `crate::engine` under `#![forbid(unsafe_code)]`.

pub mod engine;

use std::ffi::{CStr, CString, c_char};
use std::ptr;

use engine::types::{AnalyzeError, AnalyzeOptions, AnalyzeResponse, BufferStats};

/// Convert an arbitrary Rust string into a NUL-safe heap-allocated C string.
fn into_raw_c_string(mut payload: String) -> *mut c_char {
    if payload.as_bytes().contains(&0) {
        payload = payload.replace('\0', "");
    }
    match CString::new(payload) {
        Ok(cs) => cs.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Analyze a UTF-8 scratch buffer and return JSON describing inline math ghosts,
/// Markdown/Org spans, Org heading fold ranges, checkboxes, and buffer stats.
///
/// # Safety
/// - `text_utf8` must be either `NULL` or a valid NUL-terminated UTF-8 C string.
/// - `options_json` must be either `NULL` or a valid NUL-terminated UTF-8 C string.
/// - The returned pointer must be freed exactly once with `scratchbuf_free_string`.
// SAFETY: Exported C ABI symbol name is unique to `scratchbuf-core`.
#[unsafe(no_mangle)]
// SAFETY: C ABI entry validates pointer nullability and UTF-8 before calling safe Rust.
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
    let Ok(text) = std::str::from_utf8(text_bytes) else {
        let resp = AnalyzeResponse::with_error(
            AnalyzeError::new("invalid_utf8", "Input text was not valid UTF-8"),
            BufferStats::default(),
        );
        return into_raw_c_string(resp.to_json_string());
    };

    let options = if options_json.is_null() {
        AnalyzeOptions::default()
    } else {
        // SAFETY: Caller guarantees `options_json` is a valid NUL-terminated C string.
        let opt_bytes = unsafe { CStr::from_ptr(options_json) }.to_bytes();
        if opt_bytes.is_empty() {
            AnalyzeOptions::default()
        } else if let Some(parsed) = std::str::from_utf8(opt_bytes)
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

/// Free a C string previously returned by `scratchbuf_analyze_json`.
///
/// # Safety
/// - `ptr` must be `NULL` or a pointer returned by `scratchbuf_analyze_json` that
///   has not yet been freed.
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
