/* SPDX-License-Identifier: LicenseRef-MITNC-1.0 */
/* (c) Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS */

#ifndef SCRATCHBUF_CORE_H
#define SCRATCHBUF_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Analyze a UTF-8 scratch buffer and return a heap-allocated JSON string
 * describing inline '=' math ghosts, Markdown/Org styling spans, Org heading
 * fold trees, interactive checkboxes, and buffer statistics.
 *
 * Caller MUST free the returned pointer with `scratchbuf_free_string`.
 * Passing NULL for `options_json` uses canonical defaults (Markdown ON,
 * Org-Mode OFF, Ghost Math ON, no thousands separator).
 */
char *scratchbuf_analyze_json(const char *text_utf8, const char *options_json);

/**
 * Free a string returned by `scratchbuf_analyze_json`. Safe to call with NULL.
 */
void scratchbuf_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* SCRATCHBUF_CORE_H */
