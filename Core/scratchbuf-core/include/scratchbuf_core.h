/* SPDX-License-Identifier: LicenseRef-MITNC-1.0 */
/* Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS */

#ifndef SCRATCHBUF_CORE_H
#define SCRATCHBUF_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Analyze a length-delimited UTF-8 scratch buffer and return a heap-allocated
 * JSON string describing inline '=' math ghosts, Markdown/Org styling spans,
 * Org heading fold trees, interactive checkboxes, and buffer statistics.
 *
 * Embedded NUL bytes in `text_ptr[0..text_len]` are handled safely.
 * Passing NULL or 0 for `options_ptr`/`options_len` uses canonical defaults
 * (Markdown ON, Org-Mode OFF, Ghost Math ON).
 *
 * Caller MUST free the returned pointer with `scratchbuf_free_string`.
 */
char *scratchbuf_analyze_utf8(
    const uint8_t *text_ptr,
    size_t text_len,
    const uint8_t *options_ptr,
    size_t options_len
);

/**
 * Backwards-compatible NUL-terminated C-string wrapper around
 * `scratchbuf_analyze_utf8`.
 *
 * Caller MUST free the returned pointer with `scratchbuf_free_string`.
 */
char *scratchbuf_analyze_json(const char *text_utf8, const char *options_json);

/**
 * Free a string returned by `scratchbuf_analyze_utf8` or
 * `scratchbuf_analyze_json`. Safe to call with NULL.
 */
void scratchbuf_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* SCRATCHBUF_CORE_H */
