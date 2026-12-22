// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Deterministic, strict `O(L)` per-line Markdown inline/block highlighter,
//! unified `#` heading fold-tree builder (F4), and checkbox scanner (F7.3).

use std::collections::HashMap;

use super::common::{
    build_heading_tree, is_horizontal_rule, is_md_fence_close, parse_md_fence_open, push_span,
    scan_bare_url_end, strip_progress_cookies,
};
use super::types::{
    CheckboxSource, CheckboxToken, HeadingKind, HighlightSpan, LineSlice, MAX_CHECKBOXES,
    MAX_ORG_HEADINGS, MAX_SPANS, OrgHeading, SpanKind, fingerprint_16hex, scan_bare_attachment_end,
    utf16_len,
};

fn is_non_alnum_before(s: &str, byte_idx: usize) -> bool {
    if byte_idx == 0 {
        return true;
    }
    let prev_b = s.as_bytes()[byte_idx - 1];
    if prev_b < 0x80 {
        return !prev_b.is_ascii_alphanumeric();
    }
    s[..byte_idx]
        .chars()
        .next_back()
        .is_none_or(|c| !c.is_alphanumeric())
}

fn is_non_alnum_after(s: &str, byte_idx: usize) -> bool {
    if byte_idx >= s.len() {
        return true;
    }
    let next_b = s.as_bytes()[byte_idx];
    if next_b < 0x80 {
        return !next_b.is_ascii_alphanumeric();
    }
    s[byte_idx..]
        .chars()
        .next()
        .is_none_or(|c| !c.is_alphanumeric())
}

/// Lazily-built `O(L)` index of the last byte position for each backtick run length.
/// Guarantees every failed backtick lookup rejects in `O(1)` and every matched lookup
/// advances the scanner past its closer, giving strict `O(L)` total work per slice.
struct BacktickIndex {
    built: bool,
    small: [Option<usize>; 17],
    large: HashMap<usize, usize>,
}

impl BacktickIndex {
    fn new() -> Self {
        Self {
            built: false,
            small: [None; 17],
            large: HashMap::new(),
        }
    }

    fn ensure_built(&mut self, bytes: &[u8]) {
        if self.built {
            return;
        }
        self.built = true;
        let mut i = 0usize;
        while i < bytes.len() {
            if bytes[i] == b'`' {
                let start = i;
                while i < bytes.len() && bytes[i] == b'`' {
                    i += 1;
                }
                let run = i - start;
                if run < self.small.len() {
                    self.small[run] = Some(start);
                } else {
                    self.large.insert(run, start);
                }
            } else {
                i += 1;
            }
        }
    }

    fn last_pos(&mut self, bytes: &[u8], ticks: usize) -> Option<usize> {
        self.ensure_built(bytes);
        if ticks < self.small.len() {
            self.small[ticks]
        } else {
            self.large.get(&ticks).copied()
        }
    }

    fn find_close(&mut self, bytes: &[u8], open_pos: usize, ticks: usize) -> Option<usize> {
        let last = self.last_pos(bytes, ticks)?;
        if open_pos >= last {
            return None;
        }
        let mut search = open_pos + ticks;
        while search < bytes.len() {
            if bytes[search] == b'`' {
                let run_start = search;
                while search < bytes.len() && bytes[search] == b'`' {
                    search += 1;
                }
                if search - run_start == ticks {
                    return Some(run_start);
                }
            } else {
                search += 1;
            }
        }
        None
    }
}

/// Lazily-built `O(L)` balanced-parenthesis map for Markdown link URLs (breaking at whitespace).
struct ParenIndex {
    built: bool,
    matching_rparen: Vec<u32>,
    stack: Vec<usize>,
}

impl ParenIndex {
    const fn new() -> Self {
        Self {
            built: false,
            matching_rparen: Vec::new(),
            stack: Vec::new(),
        }
    }

    fn reset(&mut self) {
        self.built = false;
    }

    fn match_for(&mut self, bytes: &[u8], open_paren: usize) -> Option<usize> {
        if !self.built {
            self.built = true;
            self.matching_rparen.clear();
            self.matching_rparen.resize(bytes.len(), u32::MAX);
            self.stack.clear();
            for (idx, &b) in bytes.iter().enumerate() {
                if b.is_ascii_whitespace() {
                    self.stack.clear();
                } else if b == b'(' {
                    self.stack.push(idx);
                } else if b == b')'
                    && let Some(open) = self.stack.pop()
                {
                    self.matching_rparen[open] = idx as u32;
                }
            }
        }
        let matched = *self.matching_rparen.get(open_paren)?;
        if matched == u32::MAX {
            None
        } else {
            Some(matched as usize)
        }
    }
}

const FAIL_TRIPLE_STAR: u8 = 1 << 0;
const FAIL_DOUBLE_STAR: u8 = 1 << 1;
const FAIL_DOUBLE_TILDE: u8 = 1 << 2;
const FAIL_DOUBLE_UNDER: u8 = 1 << 3;
const FAIL_SINGLE_STAR: u8 = 1 << 4;
const FAIL_SINGLE_UNDER: u8 = 1 << 5;

struct InlineState<'p> {
    backticks: BacktickIndex,
    parens: &'p mut ParenIndex,
    failed_mask: u8,
}

impl<'p> InlineState<'p> {
    fn new(parens: &'p mut ParenIndex) -> Self {
        parens.reset();
        Self {
            backticks: BacktickIndex::new(),
            parens,
            failed_mask: 0,
        }
    }
}

/// Parse a Markdown link `[label](url)` starting at `start` (`bytes[start] == b'['`).
/// Strictly `O(gap_to_next_bracket)` amortized `O(1)` via `ParenIndex`.
fn parse_md_link(
    bytes: &[u8],
    start: usize,
    parens: &mut ParenIndex,
) -> Option<(usize, usize, usize, usize)> {
    if bytes.get(start) != Some(&b'[') {
        return None;
    }
    let mut j = start + 1;
    let mut close_br: Option<usize> = None;
    while j < bytes.len() {
        if bytes[j] == b'[' {
            return None;
        }
        if bytes[j] == b']' {
            close_br = Some(j);
            break;
        }
        j += 1;
    }
    let close_br = close_br?;
    if close_br == start + 1 || bytes.get(close_br + 1) != Some(&b'(') {
        return None;
    }
    let open_par = close_br + 1;
    let url_start = open_par + 1;
    let close_par = parens.match_for(bytes, open_par)?;
    if close_par <= url_start {
        return None;
    }
    Some((close_br, url_start, close_par, close_par))
}

/// Scan forward for closing emphasis delimiter (`***`, `**`, `~~`, `__`, `*`, `_`),
/// skipping matched inline backtick code spans.
fn find_delim_close(
    s: &str,
    open_pos: usize,
    marker: u8,
    delim_len: usize,
    require_non_alnum_after: bool,
    backticks: &mut BacktickIndex,
) -> Option<usize> {
    let bytes = s.as_bytes();
    let content_start = open_pos + delim_len;
    let mut j = content_start;

    while j + delim_len <= bytes.len() {
        if bytes[j] == b'`' {
            let mut run_end = j;
            while run_end < bytes.len() && bytes[run_end] == b'`' {
                run_end += 1;
            }
            let ticks = run_end - j;
            if let Some(close) = backticks.find_close(bytes, j, ticks) {
                j = close + ticks;
            } else {
                j = run_end;
            }
            continue;
        }
        if bytes[j] == marker {
            let mut run_end = j;
            while run_end < bytes.len() && bytes[run_end] == marker {
                run_end += 1;
            }
            let run = run_end - j;
            if delim_len == 1 && (run == 2 || (run >= 3 && marker != b'*')) {
                j = run_end;
                continue;
            }
            if run >= delim_len && j > content_start && !bytes[j - 1].is_ascii_whitespace() {
                let close_pos = run_end - delim_len;
                if !require_non_alnum_after || is_non_alnum_after(s, run_end) {
                    return Some(close_pos);
                }
            }
            j = run_end;
            continue;
        }
        j += 1;
    }
    None
}

fn try_scan_backticks(
    s: &str,
    i: usize,
    u16_cur: u32,
    state: &mut InlineState<'_>,
    spans: &mut Vec<HighlightSpan>,
) -> (usize, u32, bool) {
    let bytes = s.as_bytes();
    let mut run_end = i;
    while run_end < bytes.len() && bytes[run_end] == b'`' {
        run_end += 1;
    }
    let ticks = run_end - i;
    if let Some(close) = state.backticks.find_close(bytes, i, ticks)
        && close > run_end
    {
        let ticks_u16 = ticks as u32;
        let inner_u16 = utf16_len(&s[run_end..close]);
        let mut trunc = push_span(spans, u16_cur, ticks_u16, SpanKind::MdDimSyntax, None);
        trunc |= push_span(
            spans,
            u16_cur.saturating_add(ticks_u16),
            inner_u16,
            SpanKind::MdCodeInline,
            None,
        );
        trunc |= push_span(
            spans,
            u16_cur.saturating_add(ticks_u16).saturating_add(inner_u16),
            ticks_u16,
            SpanKind::MdDimSyntax,
            None,
        );
        let next_u16 = u16_cur
            .saturating_add(ticks_u16)
            .saturating_add(inner_u16)
            .saturating_add(ticks_u16);
        return (close + ticks, next_u16, trunc);
    }
    (run_end, u16_cur.saturating_add(ticks as u32), false)
}

#[allow(clippy::too_many_arguments)]
fn emit_delimited_span(
    s: &str,
    open: usize,
    close: usize,
    u16_cur: u32,
    spec: &EmphSpec,
    depth: usize,
    spans: &mut Vec<HighlightSpan>,
    truncated: &mut bool,
) -> (usize, u32) {
    let delim_len = spec.len;
    let inner = &s[open + delim_len..close];
    let inner_u16 = utf16_len(inner);
    let d_u16 = delim_len as u32;
    let inner_start = u16_cur.saturating_add(d_u16);
    *truncated |= push_span(spans, u16_cur, d_u16, SpanKind::MdDimSyntax, None);
    for &kind in spec.kinds {
        *truncated |= push_span(spans, inner_start, inner_u16, kind, None);
    }
    if spec.recurse && depth < 3 {
        let mut inner_parens = ParenIndex::new();
        scan_inline_range(
            inner,
            inner_start,
            spans,
            depth + 1,
            truncated,
            &mut inner_parens,
        );
    }
    *truncated |= push_span(
        spans,
        inner_start.saturating_add(inner_u16),
        d_u16,
        SpanKind::MdDimSyntax,
        None,
    );
    let next_u16 = inner_start.saturating_add(inner_u16).saturating_add(d_u16);
    (close + delim_len, next_u16)
}

struct EmphSpec {
    marker: u8,
    len: usize,
    fail_bit: u8,
    require_outer_non_alnum: bool,
    recurse: bool,
    kinds: &'static [SpanKind],
}

const EMPH_SPECS: &[EmphSpec] = &[
    EmphSpec {
        marker: b'*',
        len: 3,
        fail_bit: FAIL_TRIPLE_STAR,
        require_outer_non_alnum: false,
        recurse: true,
        kinds: &[SpanKind::MdBold, SpanKind::MdItalic],
    },
    EmphSpec {
        marker: b'~',
        len: 2,
        fail_bit: FAIL_DOUBLE_TILDE,
        require_outer_non_alnum: false,
        recurse: false,
        kinds: &[SpanKind::MdStrike],
    },
    EmphSpec {
        marker: b'*',
        len: 2,
        fail_bit: FAIL_DOUBLE_STAR,
        require_outer_non_alnum: false,
        recurse: true,
        kinds: &[SpanKind::MdBold],
    },
    EmphSpec {
        marker: b'_',
        len: 2,
        fail_bit: FAIL_DOUBLE_UNDER,
        require_outer_non_alnum: true,
        recurse: false,
        kinds: &[SpanKind::MdBold],
    },
    EmphSpec {
        marker: b'*',
        len: 1,
        fail_bit: FAIL_SINGLE_STAR,
        require_outer_non_alnum: true,
        recurse: true,
        kinds: &[SpanKind::MdItalic],
    },
    EmphSpec {
        marker: b'_',
        len: 1,
        fail_bit: FAIL_SINGLE_UNDER,
        require_outer_non_alnum: true,
        recurse: false,
        kinds: &[SpanKind::MdItalic],
    },
];

fn try_scan_emphasis(
    s: &str,
    i: usize,
    u16_cur: u32,
    depth: usize,
    state: &mut InlineState<'_>,
    spans: &mut Vec<HighlightSpan>,
    truncated: &mut bool,
) -> Option<(usize, u32)> {
    let bytes = s.as_bytes();
    let ch_byte = bytes[i];

    for spec in EMPH_SPECS {
        if spec.marker != ch_byte || (state.failed_mask & spec.fail_bit) != 0 {
            continue;
        }
        let content_idx = i + spec.len;
        if content_idx >= bytes.len()
            || !bytes[i..content_idx].iter().all(|&b| b == spec.marker)
            || bytes[content_idx].is_ascii_whitespace()
            || bytes[content_idx] == spec.marker
            || (spec.require_outer_non_alnum && !is_non_alnum_before(s, i))
        {
            continue;
        }
        if let Some(close) = find_delim_close(
            s,
            i,
            spec.marker,
            spec.len,
            spec.require_outer_non_alnum,
            &mut state.backticks,
        ) {
            return Some(emit_delimited_span(
                s, i, close, u16_cur, spec, depth, spans, truncated,
            ));
        }
        state.failed_mask |= spec.fail_bit;
    }

    None
}

fn try_scan_md_link(
    s: &str,
    i: usize,
    u16_cur: u32,
    parens: &mut ParenIndex,
    spans: &mut Vec<HighlightSpan>,
) -> Option<(usize, u32, bool)> {
    let bytes = s.as_bytes();
    let (prefix_len, bracket_idx) = if bytes[i] == b'!' && bytes.get(i + 1) == Some(&b'[') {
        (2usize, i + 1)
    } else if bytes[i] == b'[' {
        (1usize, i)
    } else {
        return None;
    };
    let (close_br, url_start, url_end, close_par) = parse_md_link(bytes, bracket_idx, parens)?;
    let prefix_u16 = prefix_len as u32;
    let label_u16 = utf16_len(&s[bracket_idx + 1..close_br]);
    let tail_u16 = utf16_len(&s[close_br..=close_par]);
    let target = s[url_start..url_end].to_string();

    let mut trunc = push_span(spans, u16_cur, prefix_u16, SpanKind::MdDimSyntax, None);
    trunc |= push_span(
        spans,
        u16_cur.saturating_add(prefix_u16),
        label_u16,
        SpanKind::MdLink,
        Some(target),
    );
    trunc |= push_span(
        spans,
        u16_cur.saturating_add(prefix_u16).saturating_add(label_u16),
        tail_u16,
        SpanKind::MdDimSyntax,
        None,
    );
    let next_u16 = u16_cur
        .saturating_add(prefix_u16)
        .saturating_add(label_u16)
        .saturating_add(tail_u16);
    Some((close_par + 1, next_u16, trunc))
}

fn scan_inline_range(
    s: &str,
    base_utf16: u32,
    spans: &mut Vec<HighlightSpan>,
    depth: usize,
    truncated: &mut bool,
    parens: &mut ParenIndex,
) {
    if *truncated && spans.len() >= MAX_SPANS {
        return;
    }
    let bytes = s.as_bytes();
    let mut state = InlineState::new(parens);
    let mut i = 0usize;
    let mut u16_cur = base_utf16;

    while i < bytes.len() {
        if *truncated && spans.len() >= MAX_SPANS {
            return;
        }
        let b = bytes[i];
        match b {
            // 1. Inline code (`...` or ``...``)
            b'`' => {
                let (next_i, next_u16, trunc) =
                    try_scan_backticks(s, i, u16_cur, &mut state, spans);
                *truncated |= trunc;
                i = next_i;
                u16_cur = next_u16;
                continue;
            }
            // 2. Markdown link or image: [label](url) or ![alt](url)
            b'!' | b'[' => {
                if let Some((next_i, next_u16, trunc)) =
                    try_scan_md_link(s, i, u16_cur, state.parens, spans)
                {
                    *truncated |= trunc;
                    i = next_i;
                    u16_cur = next_u16;
                    continue;
                }
            }
            // 3. Bare URLs: http:// or https://
            b'h' => {
                if let Some(end) = scan_bare_url_end(s, i) {
                    let url_slice = &s[i..end];
                    let url_u16 = utf16_len(url_slice);
                    *truncated |= push_span(
                        spans,
                        u16_cur,
                        url_u16,
                        SpanKind::MdLink,
                        Some(url_slice.to_string()),
                    );
                    u16_cur = u16_cur.saturating_add(url_u16);
                    i = end;
                    continue;
                }
            }
            // 3b. Bare local attachments: attachments/<name> or file:attachments/<name>
            b'a' | b'f' => {
                if let Some(end) = scan_bare_attachment_end(s, i) {
                    let raw = &s[i..end];
                    let target = raw.strip_prefix("file:").unwrap_or(raw).to_string();
                    let link_u16 = utf16_len(raw);
                    *truncated |= push_span(spans, u16_cur, link_u16, SpanKind::MdLink, Some(target));
                    u16_cur = u16_cur.saturating_add(link_u16);
                    i = end;
                    continue;
                }
            }
            // 4-8. Emphasis: ***, ~~, **, __, *, _
            b'*' | b'~' | b'_' => {
                if let Some((next_i, next_u16)) =
                    try_scan_emphasis(s, i, u16_cur, depth, &mut state, spans, truncated)
                {
                    i = next_i;
                    u16_cur = next_u16;
                    continue;
                }
            }
            _ => {}
        }

        if b < 0x80 {
            u16_cur = u16_cur.saturating_add(1);
            i += 1;
        } else {
            let ch = s[i..].chars().next().unwrap_or(' ');
            u16_cur = u16_cur.saturating_add(ch.len_utf16() as u32);
            i += ch.len_utf8();
        }
    }
}

fn scan_markdown_heading_line(
    line: &LineSlice<'_>,
    hashes: usize,
    headings: &mut Vec<OrgHeading>,
    spans: &mut Vec<HighlightSpan>,
    truncated_boundary: &mut Option<(u32, u8)>,
    parens: &mut ParenIndex,
) -> bool {
    let s = line.content;
    let level = hashes as u8;
    let kind = match hashes {
        1 => SpanKind::MdHeading1,
        2 => SpanKind::MdHeading2,
        _ => SpanKind::MdHeading3,
    };
    let prefix_u16 = (hashes + 1) as u32;
    let body_start_u16 = line.utf16_start.saturating_add(prefix_u16);
    let body = &s[hashes + 1..];

    let mut truncated = push_span(
        spans,
        line.utf16_start,
        prefix_u16,
        SpanKind::MdDimSyntax,
        None,
    );
    truncated |= push_span(
        spans,
        body_start_u16,
        line.content_utf16_len.saturating_sub(prefix_u16),
        kind,
        None,
    );
    scan_inline_range(body, body_start_u16, spans, 0, &mut truncated, parens);

    if headings.len() >= MAX_ORG_HEADINGS {
        truncated_boundary.get_or_insert((line.index, level));
        return true;
    }

    let normalized_title = strip_progress_cookies(body);
    headings.push(OrgHeading {
        line: line.index,
        level,
        kind: HeadingKind::Markdown,
        line_utf16_start: line.utf16_start,
        line_utf16_len: line.content_utf16_len,
        gutter_utf16_len: prefix_u16,
        title_utf16_start: body_start_u16,
        subtree_end_line: line.index,
        subtree_utf16_start: line.utf16_start.saturating_add(line.full_utf16_len),
        subtree_utf16_len: 0,
        direct_children_lines: Vec::new(),
        done_boxes: 0,
        total_boxes: 0,
        heading_fingerprint: fingerprint_16hex(level, &normalized_title),
    });

    truncated
}

fn scan_markdown_list_line(
    line: &LineSlice<'_>,
    trimmed: &str,
    trimmed_u16_start: u32,
    spans: &mut Vec<HighlightSpan>,
    checkboxes: &mut Vec<CheckboxToken>,
    parens: &mut ParenIndex,
) -> bool {
    let mut truncated = push_span(spans, trimmed_u16_start, 1, SpanKind::MdBullet, None);

    let mut inline_byte_offset = 2usize;
    if let Some(box_bytes) = trimmed.as_bytes().get(2..5)
        && matches!(box_bytes, b"[ ]" | b"[x]" | b"[X]")
        && matches!(trimmed.as_bytes().get(5), None | Some(b' ' | b'\t'))
    {
        let checked = box_bytes != b"[ ]";
        let box_u16_start = trimmed_u16_start.saturating_add(2);
        if checkboxes.len() < MAX_CHECKBOXES {
            checkboxes.push(CheckboxToken {
                line: line.index,
                utf16_start: box_u16_start,
                utf16_len: 3,
                checked,
                source: CheckboxSource::Markdown,
            });
        } else {
            truncated = true;
        }
        let span_kind = if checked {
            SpanKind::MdCheckboxDone
        } else {
            SpanKind::MdCheckboxOpen
        };
        truncated |= push_span(spans, box_u16_start, 3, span_kind, None);
        inline_byte_offset = 5;
    }

    let inline_start_u16 = trimmed_u16_start.saturating_add(inline_byte_offset as u32);
    scan_inline_range(
        &trimmed[inline_byte_offset..],
        inline_start_u16,
        spans,
        0,
        &mut truncated,
        parens,
    );
    truncated
}

fn scan_markdown_block_line(
    line: &LineSlice<'_>,
    trimmed: &str,
    spans: &mut Vec<HighlightSpan>,
    checkboxes: &mut Vec<CheckboxToken>,
    truncated: &mut bool,
    parens: &mut ParenIndex,
) {
    let s = line.content;
    let indent_bytes = s.len().saturating_sub(trimmed.len());
    let trimmed_u16_start = line.utf16_start.saturating_add(utf16_len(&s[..indent_bytes]));

    if trimmed.starts_with("> ") || trimmed == ">" {
        *truncated |= push_span(spans, line.utf16_start, line.content_utf16_len, SpanKind::MdQuote, None);
        *truncated |= push_span(spans, trimmed_u16_start, 1, SpanKind::MdDimSyntax, None);
        if trimmed.len() > 2 {
            scan_inline_range(
                &trimmed[2..],
                trimmed_u16_start.saturating_add(2),
                spans,
                0,
                truncated,
                parens,
            );
        }
        return;
    }

    if trimmed.starts_with("- ") || trimmed.starts_with("+ ") || trimmed.starts_with("* ") {
        *truncated |= scan_markdown_list_line(
            line,
            trimmed,
            trimmed_u16_start,
            spans,
            checkboxes,
            parens,
        );
        return;
    }

    let digits = trimmed.bytes().take_while(u8::is_ascii_digit).count();
    if digits > 0
        && digits <= 4
        && trimmed.as_bytes().get(digits) == Some(&b'.')
        && trimmed.as_bytes().get(digits + 1) == Some(&b' ')
    {
        let marker_len = (digits + 1) as u32;
        *truncated |= push_span(spans, trimmed_u16_start, marker_len, SpanKind::MdBullet, None);
        let offset = digits + 2;
        scan_inline_range(
            &trimmed[offset..],
            trimmed_u16_start.saturating_add(offset as u32),
            spans,
            0,
            truncated,
            parens,
        );
        return;
    }

    scan_inline_range(s, line.utf16_start, spans, 0, truncated, parens);
}

/// Scan lines for Markdown headings (F4 fold tree), rules, blockquotes, fenced code,
/// list bullets, inline markup, links, and checkboxes (with F7.3 subtree rollups).
pub fn scan_markdown(
    lines: &[LineSlice<'_>],
) -> (Vec<OrgHeading>, Vec<HighlightSpan>, Vec<CheckboxToken>, bool) {
    let mut headings: Vec<OrgHeading> = Vec::new();
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();
    let mut truncated = false;
    let mut active_fence: Option<(u8, usize)> = None;
    let mut truncated_boundary: Option<(u32, u8)> = None;
    let mut parens = ParenIndex::new();

    for line in lines {
        let s = line.content;
        let trimmed = s.trim_start();

        if let Some((f_byte, f_len)) = active_fence {
            let kind = if is_md_fence_close(trimmed, f_byte, f_len) {
                active_fence = None;
                SpanKind::MdDimSyntax
            } else {
                SpanKind::MdCodeBlock
            };
            truncated |= push_span(&mut spans, line.utf16_start, line.content_utf16_len, kind, None);
            continue;
        }
        if let Some(fence) = parse_md_fence_open(trimmed) {
            active_fence = Some(fence);
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::MdDimSyntax,
                None,
            );
            continue;
        }
        if is_horizontal_rule(trimmed) {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::MdRule,
                None,
            );
            continue;
        }
        let hashes = s.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hashes) && s.as_bytes().get(hashes) == Some(&b' ') {
            truncated |= scan_markdown_heading_line(
                line,
                hashes,
                &mut headings,
                &mut spans,
                &mut truncated_boundary,
                &mut parens,
            );
            continue;
        }

        scan_markdown_block_line(
            line,
            trimmed,
            &mut spans,
            &mut checkboxes,
            &mut truncated,
            &mut parens,
        );
    }

    build_heading_tree(&mut headings, lines, &checkboxes, truncated_boundary);
    (headings, spans, checkboxes, truncated)
}
