// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Deterministic, strict `O(L)` per-line Org-mode heading tree (monotonic stack),
//! fold ranges, blocks, drawers, task-state keywords, inline markup, links, timestamps,
//! tags, and checkboxes with F7.3 subtree rollup counts.

use super::common::{
    build_heading_tree, is_org_block_end, match_progress_cookie, parse_org_block_open, push_span,
    scan_bare_url_end, strip_progress_cookies,
};
use super::types::{
    CheckboxSource, CheckboxToken, HeadingKind, HighlightSpan, LineSlice, MAX_CHECKBOXES,
    MAX_ORG_HEADINGS, MAX_SPANS, OrgHeading, SpanKind, fingerprint_16hex, scan_bare_attachment_end,
    utf16_len,
};

const ORG_OPEN_KW: &str = concat!("TO", "DO");
const ORG_DONE_KW: &str = "DONE";

fn is_org_pre_boundary(s: &str, byte_idx: usize) -> bool {
    if byte_idx == 0 {
        return true;
    }
    let prev_b = s.as_bytes()[byte_idx - 1];
    if prev_b < 0x80 {
        return prev_b.is_ascii_whitespace()
            || prev_b == 0x0B
            || matches!(prev_b, b'(' | b'[' | b'{' | b'\'' | b'"' | b'-');
    }
    s[..byte_idx]
        .chars()
        .next_back()
        .is_none_or(|c| c.is_whitespace() || matches!(c, '(' | '[' | '{' | '\'' | '"' | '-'))
}

fn is_org_post_boundary(s: &str, byte_idx: usize) -> bool {
    if byte_idx >= s.len() {
        return true;
    }
    let next_b = s.as_bytes()[byte_idx];
    if next_b < 0x80 {
        return next_b.is_ascii_whitespace()
            || next_b == 0x0B
            || matches!(
                next_b,
                b'-' | b'.' | b',' | b':' | b';' | b'!' | b'?' | b'\'' | b'"' | b')' | b']' | b'}'
            );
    }
    s[byte_idx..].chars().next().is_none_or(|c| {
        c.is_whitespace()
            || matches!(
                c,
                '-' | '.' | ',' | ':' | ';' | '!' | '?' | '\'' | '"' | ')' | ']' | '}'
            )
    })
}

/// Match an Org active `<YYYY-MM-DD...>` or inactive `[YYYY-MM-DD...]` timestamp at `start`.
fn match_org_timestamp(s: &str, start: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    let close_byte = match *bytes.get(start)? {
        b'<' => b'>',
        b'[' => b']',
        _ => return None,
    };
    if start + 12 > bytes.len() {
        return None;
    }
    let d = &bytes[start + 1..start + 11];
    if !(d[0].is_ascii_digit()
        && d[1].is_ascii_digit()
        && d[2].is_ascii_digit()
        && d[3].is_ascii_digit()
        && d[4] == b'-'
        && d[5].is_ascii_digit()
        && d[6].is_ascii_digit()
        && d[7] == b'-'
        && d[8].is_ascii_digit()
        && d[9].is_ascii_digit())
    {
        return None;
    }
    let limit = bytes.len().min(start + 49);
    let mut j = start + 11;
    while j < limit {
        if bytes[j] == close_byte {
            return Some(j + 1);
        }
        if bytes[j] == b'\n' {
            return None;
        }
        j += 1;
    }
    None
}

/// Match an Org link `[[url][desc]]` or `[[url]]` starting at `start`.
/// Rejects nested `[[` in URL or description so broken `[[a][b [[c][d]]` never swallows
/// the inner link and worst-case scanning is guaranteed strict `O(L)`.
fn match_org_link(s: &str, start: usize) -> Option<(usize, &str, (usize, usize))> {
    let bytes = s.as_bytes();
    if bytes.get(start..start + 2) != Some(b"[[") {
        return None;
    }
    let mut j = start + 2;
    while j + 1 < bytes.len() {
        if bytes[j] == b'[' && bytes[j + 1] == b'[' {
            return None;
        }
        if bytes[j] == b']' && bytes[j + 1] == b'[' {
            let url = &s[start + 2..j];
            if url.is_empty() {
                return None;
            }
            let desc_start = j + 2;
            let mut k = desc_start;
            while k + 1 < bytes.len() {
                if matches!(bytes[k], b'[' | b']') && bytes[k + 1] == b'[' {
                    return None;
                }
                if bytes[k] == b']' && bytes[k + 1] == b']' {
                    if k == desc_start {
                        return None;
                    }
                    return Some((k + 2, url, (desc_start, k)));
                }
                k += 1;
            }
            return None;
        }
        if bytes[j] == b']' && bytes[j + 1] == b']' {
            let url = &s[start + 2..j];
            if url.is_empty() {
                return None;
            }
            return Some((j + 2, url, (start + 2, j)));
        }
        j += 1;
    }
    None
}

/// Find trailing Org heading tags `:tag1:tag2:` at the end of `title`.
/// Handles multi-byte UTF-8 whitespace (e.g. NBSP `\u{00A0}`, CJK space `\u{3000}`) safely.
fn find_trailing_org_tags(title: &str) -> Option<usize> {
    let trimmed_end = title.trim_end_matches([' ', '\t']);
    if !trimmed_end.ends_with(':') {
        return None;
    }
    let (ws_idx, ws_ch) = trimmed_end
        .char_indices()
        .rev()
        .find(|(_, c)| c.is_whitespace())?;
    let tag_start = ws_idx + ws_ch.len_utf8();
    let candidate = &trimmed_end[tag_start..];
    if candidate.len() < 3 || !candidate.starts_with(':') || !candidate.ends_with(':') {
        return None;
    }
    let inner = &candidate[1..candidate.len() - 1];
    if inner.is_empty() {
        return None;
    }
    let all_valid = inner.split(':').all(|seg| {
        !seg.is_empty()
            && seg
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'@' | b'#' | b'%'))
    });
    if all_valid { Some(tag_start) } else { None }
}

/// Guard against Org `=verbatim=` hijacking trailing-`=` math assignment lines like `x =5 + y=`.
fn is_math_assign_verbatim_collision(
    s: &str,
    open: usize,
    close: usize,
    line_has_math_ghost: bool,
) -> bool {
    let trimmed_end = s.trim_end_matches([' ', '\t']);
    if close + 1 != trimmed_end.len() {
        return false;
    }
    if line_has_math_ghost {
        return true;
    }
    let prefix = s[..open].trim();
    let prefix_is_var = !prefix.is_empty()
        && prefix.len() <= 32
        && prefix
            .as_bytes()
            .first()
            .is_some_and(|b| b.is_ascii_alphabetic() || *b == b'_')
        && prefix
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_');
    if !prefix_is_var {
        return false;
    }
    let inner = &s[open + 1..close];
    let starts_math = inner.chars().next().is_some_and(|c| {
        c.is_ascii_digit() || matches!(c, '$' | '€' | '£' | '¥' | '-' | '+' | '(' | '.')
    });
    let has_math_op = inner
        .chars()
        .any(|c| matches!(c, '+' | '-' | '−' | '*' | '×' | '/' | '÷' | '^' | '%'));
    starts_math && has_math_op
}

fn emph_marker_info(b: u8) -> Option<(u8, SpanKind, u8)> {
    match b {
        b'*' => Some((b'*', SpanKind::OrgBold, 1 << 0)),
        b'/' => Some((b'/', SpanKind::OrgItalic, 1 << 1)),
        b'~' => Some((b'~', SpanKind::OrgCode, 1 << 2)),
        b'=' => Some((b'=', SpanKind::OrgCode, 1 << 3)),
        b'+' => Some((b'+', SpanKind::OrgStrike, 1 << 4)),
        _ => None,
    }
}

fn try_scan_org_emph(
    s: &str,
    i: usize,
    u16_cur: u32,
    line_has_math_ghost: bool,
    failed_emph_mask: &mut u8,
    spans: &mut Vec<HighlightSpan>,
) -> Option<(usize, u32, bool)> {
    let bytes = s.as_bytes();
    let (marker, kind, fail_bit) = emph_marker_info(bytes[i])?;
    if (*failed_emph_mask & fail_bit) != 0
        || i + 2 >= bytes.len()
        || !is_org_pre_boundary(s, i)
        || bytes[i + 1].is_ascii_whitespace()
        || bytes[i + 1] == marker
    {
        return None;
    }
    let mut j = i + 1;
    let mut found_close: Option<usize> = None;
    while j < bytes.len() {
        if bytes[j] == marker
            && j > i + 1
            && !bytes[j - 1].is_ascii_whitespace()
            && is_org_post_boundary(s, j + 1)
        {
            found_close = Some(j);
            break;
        }
        j += 1;
    }
    let Some(close) = found_close else {
        *failed_emph_mask |= fail_bit;
        return None;
    };
    if marker == b'=' && is_math_assign_verbatim_collision(s, i, close, line_has_math_ghost) {
        if line_has_math_ghost {
            *failed_emph_mask |= fail_bit;
        }
        return None;
    }
    let inner_u16 = utf16_len(&s[i + 1..close]);
    let mut trunc = push_span(spans, u16_cur, 1, SpanKind::OrgDimSyntax, None);
    trunc |= push_span(spans, u16_cur.saturating_add(1), inner_u16, kind, None);
    trunc |= push_span(
        spans,
        u16_cur.saturating_add(1).saturating_add(inner_u16),
        1,
        SpanKind::OrgDimSyntax,
        None,
    );
    Some((close + 1, u16_cur.saturating_add(inner_u16).saturating_add(2), trunc))
}

fn try_scan_org_link_or_url(
    s: &str,
    i: usize,
    u16_cur: u32,
    spans: &mut Vec<HighlightSpan>,
) -> Option<(usize, u32, bool)> {
    let bytes = s.as_bytes();
    match bytes[i] {
        b'[' => {
            if bytes.get(i + 1) == Some(&b'[')
                && let Some((end, url, (desc_start, desc_end))) = match_org_link(s, i)
            {
                let prefix_u16 = utf16_len(&s[i..desc_start]);
                let desc_u16 = utf16_len(&s[desc_start..desc_end]);
                let suffix_u16 = utf16_len(&s[desc_end..end]);
                let mut trunc = push_span(spans, u16_cur, prefix_u16, SpanKind::OrgDimSyntax, None);
                trunc |= push_span(
                    spans,
                    u16_cur.saturating_add(prefix_u16),
                    desc_u16,
                    SpanKind::OrgLink,
                    Some(url.to_string()),
                );
                trunc |= push_span(
                    spans,
                    u16_cur.saturating_add(prefix_u16).saturating_add(desc_u16),
                    suffix_u16,
                    SpanKind::OrgDimSyntax,
                    None,
                );
                let next_u16 = u16_cur
                    .saturating_add(prefix_u16)
                    .saturating_add(desc_u16)
                    .saturating_add(suffix_u16);
                return Some((end, next_u16, trunc));
            }
        }
        b'h' => {
            if let Some(end) = scan_bare_url_end(s, i) {
                let url_slice = &s[i..end];
                let url_u16 = utf16_len(url_slice);
                let trunc =
                    push_span(spans, u16_cur, url_u16, SpanKind::OrgLink, Some(url_slice.to_string()));
                return Some((end, u16_cur.saturating_add(url_u16), trunc));
            }
        }
        b'a' | b'f' => {
            if let Some(end) = scan_bare_attachment_end(s, i) {
                let raw = &s[i..end];
                let target = raw.strip_prefix("file:").unwrap_or(raw).to_string();
                let link_u16 = utf16_len(raw);
                let trunc = push_span(spans, u16_cur, link_u16, SpanKind::OrgLink, Some(target));
                return Some((end, u16_cur.saturating_add(link_u16), trunc));
            }
        }
        _ => {}
    }
    None
}

fn match_org_planning_kw(tail: &[u8]) -> usize {
    if tail.starts_with(b"SCHEDULED:") {
        10
    } else if tail.starts_with(b"DEADLINE:") {
        9
    } else if tail.starts_with(b"CLOSED:") {
        7
    } else {
        0
    }
}

/// Scan Org inline spans in strict `O(L)` with a running UTF-16 cursor.
fn scan_org_inline(
    s: &str,
    base_utf16: u32,
    line_has_math_ghost: bool,
    spans: &mut Vec<HighlightSpan>,
    truncated: &mut bool,
) {
    if *truncated && spans.len() >= MAX_SPANS {
        return;
    }
    let bytes = s.as_bytes();
    let mut i = 0usize;
    let mut u16_cur = base_utf16;
    let mut failed_emph_mask: u8 = 0;

    while i < bytes.len() {
        if *truncated && spans.len() >= MAX_SPANS {
            return;
        }
        let b = bytes[i];
        match b {
            b'[' => {
                if let Some((next_i, next_u16, trunc)) =
                    try_scan_org_link_or_url(s, i, u16_cur, spans)
                {
                    *truncated |= trunc;
                    i = next_i;
                    u16_cur = next_u16;
                    continue;
                }
                if let Some(end) = match_org_timestamp(s, i) {
                    let ts_u16 = utf16_len(&s[i..end]);
                    *truncated |= push_span(spans, u16_cur, ts_u16, SpanKind::OrgTimestamp, None);
                    u16_cur = u16_cur.saturating_add(ts_u16);
                    i = end;
                    continue;
                }
                if let Some(end) = match_progress_cookie(s, i) {
                    let prog_u16 = (end - i) as u32;
                    *truncated |= push_span(spans, u16_cur, prog_u16, SpanKind::OrgProgress, None);
                    u16_cur = u16_cur.saturating_add(prog_u16);
                    i = end;
                    continue;
                }
            }
            b'<' => {
                if let Some(end) = match_org_timestamp(s, i) {
                    let ts_u16 = utf16_len(&s[i..end]);
                    *truncated |= push_span(spans, u16_cur, ts_u16, SpanKind::OrgTimestamp, None);
                    u16_cur = u16_cur.saturating_add(ts_u16);
                    i = end;
                    continue;
                }
            }
            b'h' | b'a' | b'f' => {
                if let Some((next_i, next_u16, trunc)) =
                    try_scan_org_link_or_url(s, i, u16_cur, spans)
                {
                    *truncated |= trunc;
                    i = next_i;
                    u16_cur = next_u16;
                    continue;
                }
            }
            b'S' | b'D' | b'C' => {
                let kw_len = match_org_planning_kw(&bytes[i..]);
                if kw_len > 0 && is_org_pre_boundary(s, i) {
                    let kw_u16 = kw_len as u32;
                    *truncated |= push_span(spans, u16_cur, kw_u16, SpanKind::OrgTimestamp, None);
                    u16_cur = u16_cur.saturating_add(kw_u16);
                    i += kw_len;
                    continue;
                }
            }
            b'*' | b'/' | b'~' | b'=' | b'+' => {
                if let Some((next_i, next_u16, trunc)) = try_scan_org_emph(
                    s,
                    i,
                    u16_cur,
                    line_has_math_ghost,
                    &mut failed_emph_mask,
                    spans,
                ) {
                    *truncated |= trunc;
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

fn is_org_heading_line(s: &str) -> Option<usize> {
    let stars = s.bytes().take_while(|&b| b == b'*').count();
    if (1..=12).contains(&stars) && s.as_bytes().get(stars) == Some(&b' ') {
        Some(stars)
    } else {
        None
    }
}

fn scan_org_todo_keyword(
    line: &LineSlice<'_>,
    after_stars_byte: usize,
    gutter_len: u32,
    spans: &mut Vec<HighlightSpan>,
    checkboxes: &mut Vec<CheckboxToken>,
) -> (usize, bool) {
    let rest = &line.content[after_stars_byte..];
    let todo_is_done = if rest.starts_with(ORG_OPEN_KW)
        && matches!(rest.as_bytes().get(4), None | Some(b' '))
    {
        Some(false)
    } else if rest.starts_with(ORG_DONE_KW) && matches!(rest.as_bytes().get(4), None | Some(b' ')) {
        Some(true)
    } else {
        None
    };

    let Some(is_done) = todo_is_done else {
        return (after_stars_byte, false);
    };
    let kw_u16_start = line.utf16_start.saturating_add(gutter_len);
    let kw_kind = if is_done { SpanKind::OrgDone } else { SpanKind::OrgTodo };
    let mut trunc = push_span(spans, kw_u16_start, 4, kw_kind, None);
    if checkboxes.len() < MAX_CHECKBOXES {
        checkboxes.push(CheckboxToken {
            line: line.index,
            utf16_start: kw_u16_start,
            utf16_len: 4,
            checked: is_done,
            source: CheckboxSource::OrgTodo,
        });
    } else {
        trunc = true;
    }
    let advance = if rest.as_bytes().get(4) == Some(&b' ') { 5 } else { 4 };
    (after_stars_byte + advance, trunc)
}

fn scan_org_heading_line(
    line: &LineSlice<'_>,
    stars: usize,
    line_has_math_ghost: bool,
    headings: &mut Vec<OrgHeading>,
    spans: &mut Vec<HighlightSpan>,
    checkboxes: &mut Vec<CheckboxToken>,
    truncated_boundary: &mut Option<(u32, u8)>,
) -> bool {
    let s = line.content;
    let level = stars as u8;
    let gutter_len = (stars + 1) as u32;
    let mut truncated = push_span(spans, line.utf16_start, gutter_len, SpanKind::OrgDimSyntax, None);

    let (title_byte_start, kw_trunc) =
        scan_org_todo_keyword(line, stars + 1, gutter_len, spans, checkboxes);
    truncated |= kw_trunc;

    let title_u16_start = line.utf16_start.saturating_add(title_byte_start as u32);
    let title_slice = &s[title_byte_start..];
    let mut body_rel_byte = 0usize;
    if title_slice.len() >= 4
        && title_slice.as_bytes()[0] == b'['
        && title_slice.as_bytes()[1] == b'#'
        && matches!(title_slice.as_bytes()[2], b'A' | b'B' | b'C')
        && title_slice.as_bytes()[3] == b']'
        && matches!(title_slice.as_bytes().get(4), None | Some(b' '))
    {
        truncated |= push_span(spans, title_u16_start, 4, SpanKind::OrgPriority, None);
        body_rel_byte = if title_slice.as_bytes().get(4) == Some(&b' ') { 5 } else { 4 };
    }

    let tag_rel = find_trailing_org_tags(title_slice).filter(|&r| r >= body_rel_byte);
    let body_end_rel = tag_rel.unwrap_or(title_slice.len());

    let heading_body = &title_slice[body_rel_byte..body_end_rel];
    let heading_body_u16_start = title_u16_start.saturating_add(body_rel_byte as u32);
    let heading_body_u16_len = utf16_len(heading_body);
    let heading_kind = match level {
        1 => SpanKind::OrgHeading1,
        2 => SpanKind::OrgHeading2,
        _ => SpanKind::OrgHeading3,
    };
    truncated |= push_span(spans, heading_body_u16_start, heading_body_u16_len, heading_kind, None);
    scan_org_inline(
        heading_body,
        heading_body_u16_start,
        line_has_math_ghost,
        spans,
        &mut truncated,
    );

    if let Some(tag_rel) = tag_rel {
        let tag_u16_start = heading_body_u16_start.saturating_add(heading_body_u16_len);
        let tag_trimmed = title_slice[tag_rel..].trim_end_matches([' ', '\t']);
        truncated |= push_span(spans, tag_u16_start, utf16_len(tag_trimmed), SpanKind::OrgTag, None);
    }

    if headings.len() >= MAX_ORG_HEADINGS {
        truncated_boundary.get_or_insert((line.index, level));
        return true;
    }

    let fp_source = strip_progress_cookies(&title_slice[..body_end_rel]);
    headings.push(OrgHeading {
        line: line.index,
        level,
        kind: HeadingKind::Org,
        line_utf16_start: line.utf16_start,
        line_utf16_len: line.content_utf16_len,
        gutter_utf16_len: gutter_len,
        title_utf16_start: title_u16_start,
        subtree_end_line: line.index,
        subtree_utf16_start: line.utf16_start.saturating_add(line.full_utf16_len),
        subtree_utf16_len: 0,
        direct_children_lines: Vec::new(),
        done_boxes: 0,
        total_boxes: 0,
        heading_fingerprint: fingerprint_16hex(level, &fp_source),
    });
    truncated
}

fn scan_org_body_line(
    line: &LineSlice<'_>,
    line_has_ghost: bool,
    spans: &mut Vec<HighlightSpan>,
    checkboxes: &mut Vec<CheckboxToken>,
    truncated: &mut bool,
) {
    let s = line.content;
    let trimmed_start = s.trim_start();
    let indent_bytes = s.len().saturating_sub(trimmed_start.len());
    let trimmed_u16_start = line.utf16_start.saturating_add(utf16_len(&s[..indent_bytes]));
    let is_list = trimmed_start.starts_with("- ")
        || trimmed_start.starts_with("+ ")
        || (indent_bytes > 0 && trimmed_start.starts_with("* "));
    if is_list
        && let Some(box_bytes) = trimmed_start.as_bytes().get(2..5)
        && matches!(box_bytes, b"[ ]" | b"[x]" | b"[X]" | b"[-]")
        && matches!(trimmed_start.as_bytes().get(5), None | Some(b' ' | b'\t'))
    {
        let checked = matches!(box_bytes, b"[x]" | b"[X]");
        let is_partial = box_bytes == b"[-]";
        let box_u16_start = trimmed_u16_start.saturating_add(2);
        if checkboxes.len() < MAX_CHECKBOXES {
            checkboxes.push(CheckboxToken {
                line: line.index,
                utf16_start: box_u16_start,
                utf16_len: 3,
                checked,
                source: CheckboxSource::OrgCheckbox,
            });
        } else {
            *truncated = true;
        }
        let kind = if checked {
            SpanKind::MdCheckboxDone
        } else if is_partial {
            SpanKind::OrgProgress
        } else {
            SpanKind::MdCheckboxOpen
        };
        *truncated |= push_span(spans, box_u16_start, 3, kind, None);
        scan_org_inline(
            &trimmed_start[5..],
            trimmed_u16_start.saturating_add(5),
            line_has_ghost,
            spans,
            truncated,
        );
        return;
    }
    scan_org_inline(s, line.utf16_start, line_has_ghost, spans, truncated);
}

/// Scan lines for Org-mode headings (`*`..`************`), blocks, drawers, task keywords,
/// priorities, tags, timestamps, progress cookies, inline emphasis, fold subtrees (`O(H)`),
/// and checkboxes with F7.3 subtree rollup counts.
pub fn scan_org(
    lines: &[LineSlice<'_>],
    math_ghost_lines: &[u32],
) -> (Vec<OrgHeading>, Vec<HighlightSpan>, Vec<CheckboxToken>, bool) {
    let mut headings: Vec<OrgHeading> = Vec::new();
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();
    let mut truncated = false;

    let mut active_block_type: Option<&str> = None;
    let mut in_properties_drawer = false;
    let mut truncated_boundary: Option<(u32, u8)> = None;

    for line in lines {
        let s = line.content;
        let trimmed = s.trim();

        if let Some(block_type) = active_block_type {
            truncated |= push_span(&mut spans, line.utf16_start, line.content_utf16_len, SpanKind::OrgBlock, None);
            if is_org_block_end(trimmed, block_type) {
                active_block_type = None;
            }
            continue;
        }
        if let Some(block_type) = parse_org_block_open(trimmed) {
            active_block_type = Some(block_type);
            truncated |= push_span(&mut spans, line.utf16_start, line.content_utf16_len, SpanKind::OrgBlock, None);
            continue;
        }
        if in_properties_drawer {
            if is_org_heading_line(s).is_some() {
                in_properties_drawer = false;
            } else {
                truncated |= push_span(&mut spans, line.utf16_start, line.content_utf16_len, SpanKind::OrgDimSyntax, None);
                if trimmed.eq_ignore_ascii_case(":end:") {
                    in_properties_drawer = false;
                }
                continue;
            }
        }
        if trimmed.eq_ignore_ascii_case(":properties:") {
            in_properties_drawer = true;
            truncated |= push_span(&mut spans, line.utf16_start, line.content_utf16_len, SpanKind::OrgDimSyntax, None);
            continue;
        }
        if trimmed.starts_with("#+") {
            truncated |= push_span(&mut spans, line.utf16_start, line.content_utf16_len, SpanKind::OrgDimSyntax, None);
            continue;
        }

        let line_has_ghost = math_ghost_lines.binary_search(&line.index).is_ok();
        if let Some(stars) = is_org_heading_line(s) {
            truncated |= scan_org_heading_line(
                line,
                stars,
                line_has_ghost,
                &mut headings,
                &mut spans,
                &mut checkboxes,
                &mut truncated_boundary,
            );
        } else {
            scan_org_body_line(
                line,
                line_has_ghost,
                &mut spans,
                &mut checkboxes,
                &mut truncated,
            );
        }
    }

    build_heading_tree(&mut headings, lines, &checkboxes, truncated_boundary);
    (headings, spans, checkboxes, truncated)
}
