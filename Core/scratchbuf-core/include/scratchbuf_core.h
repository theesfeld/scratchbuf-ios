/* SPDX-License-Identifier: LicenseRef-MITNC-1.0 */
/* Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS */

#ifndef SCRATCHBUF_CORE_H
#define SCRATCHBUF_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/** Option bitflags for `scratchbuf_analyze_bin`. */
#define SCRATCHBUF_OPT_MARKDOWN 1u
#define SCRATCHBUF_OPT_ORG      2u
#define SCRATCHBUF_OPT_MATH     4u

/** Packed binary wire header magic ("SBW1" LE) and format version. */
#define SCRATCHBUF_WIRE_MAGIC   0x31574253u
#define SCRATCHBUF_WIRE_VERSION 1u

/**
 * Analyze a length-delimited UTF-8 scratch buffer and return a heap-allocated
 * flat packed little-endian binary wire buffer (`SBW1`) describing inline '='
 * math ghosts, Markdown/Org styling spans, unified heading fold trees,
 * interactive checkboxes (with subtree rollup counts), and buffer statistics.
 *
 * Embedded NUL bytes in `text_ptr[0..text_len]` are handled safely.
 * Pass `options_flags` as a bitwise OR of `SCRATCHBUF_OPT_*` flags.
 * `*out_len` receives the exact byte length of the returned buffer.
 *
 * Caller MUST free the returned pointer with `scratchbuf_free_buffer(ptr, *out_len)`.
 */
uint8_t *scratchbuf_analyze_bin(
    const uint8_t *text_ptr,
    size_t text_len,
    uint32_t options_flags,
    size_t *out_len
);

/**
 * Free a binary buffer returned by `scratchbuf_analyze_bin`.
 * Safe to call with NULL or `len == 0`.
 */
void scratchbuf_free_buffer(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* SCRATCHBUF_CORE_H */
