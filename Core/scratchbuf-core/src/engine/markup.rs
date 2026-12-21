// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Deterministic, bounded `O(N)` Markdown inline/block highlighter & checkbox scanner.

use super::types::{
    CheckboxSource, CheckboxToken, HighlightSpan, LineSlice, MAX_CHECKBOXES, MAX_SPANS, SpanKind,
    scan_bare_attachment_end, utf16_len,
};

fn push_span(
    spans: &mut Vec<HighlightSpan>,
    start: u32,
    len: u32,
    kind: SpanKind,
    target_url: Option<String>,
) -> bool {
    if len == 0 {
        return false;
    }
    if spans.len() >= MAX_SPANS {
        return true;
    }
    spans.push(HighlightSpan {
        utf16_start: start,
        utf16_len: len,
        kind,
        target_url,
    });
    false
}

fn is_non_alnum_before(s: &str, byte_idx: usize) -> bool {
    if byte_idx == 0 {
        return true;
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
    s[byte_idx..]
        .chars()
        .next()
        .is_none_or(|c| !c.is_alphanumeric())
}

/// Scan a bare `http://` or `https://` URL starting at `start`, supporting balanced
/// parentheses (e.g. Wikipedia links) and trimming trailing sentence punctuation.
fn scan_bare_url_end(s: &str, start: usize) -> usize {
    let bytes = s.as_bytes();
    let mut end = start;
    let mut paren_depth: usize = 0;

    while end < bytes.len() {
        let b = bytes[end];
        if b.is_ascii_whitespace() || matches!(b, b'<' | b'>' | b'"' | b'\'' | b'[' | b']') {
            break;
        }
        if b == b'(' {
            paren_depth += 1;
        } else if b == b')' {
            if paren_depth == 0 {
                break;
            }
            paren_depth -= 1;
        }
        end += 1;
    }

    // Trim trailing sentence punctuation (`.`, `,`, `;`, `:`, `!`, `?`)
    while end > start + 8
        && matches!(
            bytes[end - 1],
            b'.' | b',' | b';' | b':' | b'!' | b'?'
        )
    {
        end -= 1;
    }

    end
}

/// Parse a Markdown link `[label](url)` starting at `start` (`bytes[start] == b'['`).
/// Returns `(close_bracket, url_start, url_end, close_paren)`.
fn parse_md_link(s: &str, start: usize) -> Option<(usize, usize, usize, usize)> {
    let bytes = s.as_bytes();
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

    let url_start = close_br + 2;
    let mut k = url_start;
    let mut paren_depth = 0usize;
    let mut close_par: Option<usize> = None;
    while k < bytes.len() {
        let b = bytes[k];
        if b.is_ascii_whitespace() {
            return None;
        }
        if b == b'(' {
            paren_depth += 1;
        } else if b == b')' {
            if paren_depth == 0 {
                close_par = Some(k);
                break;
            }
            paren_depth -= 1;
        }
        k += 1;
    }
    let close_par = close_par?;
    if close_par == url_start {
        return None;
    }
    Some((close_br, url_start, close_par, close_par))
}

/// Find the matching closing single `*` for italic starting after `open_pos`,
/// skipping over `**` bold delimiters and inline backtick code so `*a **b** c*` works.
fn find_italic_star_close(s: &str, open_pos: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    let mut j = open_pos + 1;
    while j < bytes.len() {
        if bytes[j] == b'`' {
            let ticks = s[j..].bytes().take_while(|&b| b == b'`').count();
            let mut k = j + ticks;
            let mut closed_code = false;
            while k < bytes.len() {
                if bytes[k] == b'`' {
                    let run = s[k..].bytes().take_while(|&b| b == b'`').count();
                    if run == ticks {
                        j = k + run;
                        closed_code = true;
                        break;
                    }
                    k += run;
                    continue;
                }
                k += 1;
            }
            if closed_code {
                continue;
            }
            j += ticks;
            continue;
        }
        if bytes[j] == b'*' {
            let run = s[j..].bytes().take_while(|&b| b == b'*').count();
            if run >= 2 {
                j += run;
                continue;
            }
            if j > open_pos + 1
                && !bytes[j - 1].is_ascii_whitespace()
                && is_non_alnum_after(s, j + 1)
            {
                return Some(j);
            }
        }
        j += 1;
    }
    None
}

fn scan_inline_range(
    s: &str,
    base_utf16: u32,
    spans: &mut Vec<HighlightSpan>,
    depth: usize,
) -> bool {
    let bytes = s.as_bytes();
    let mut i = 0usize;
    let mut u16_cur = base_utf16;
    let mut truncated = false;

    while i < bytes.len() {
        // 1. Inline code (single or multi-backtick): `...` or ``...``
        if bytes[i] == b'`' {
            let ticks = s[i..].bytes().take_while(|&b| b == b'`').count();
            let mut search = i + ticks;
            let mut found_close: Option<usize> = None;
            while search < bytes.len() {
                if bytes[search] == b'`' {
                    let run = s[search..].bytes().take_while(|&b| b == b'`').count();
                    if run == ticks {
                        found_close = Some(search);
                        break;
                    }
                    search += run;
                    continue;
                }
                search += 1;
            }
            if let Some(close) = found_close
                && close > i + ticks
            {
                let ticks_u16 = ticks as u32;
                let inner_u16 = utf16_len(&s[i + ticks..close]);
                truncated |= push_span(spans, u16_cur, ticks_u16, SpanKind::MdDimSyntax, None);
                truncated |= push_span(
                    spans,
                    u16_cur.saturating_add(ticks_u16),
                    inner_u16,
                    SpanKind::MdCodeInline,
                    None,
                );
                truncated |= push_span(
                    spans,
                    u16_cur.saturating_add(ticks_u16).saturating_add(inner_u16),
                    ticks_u16,
                    SpanKind::MdDimSyntax,
                    None,
                );
                u16_cur = u16_cur
                    .saturating_add(ticks_u16)
                    .saturating_add(inner_u16)
                    .saturating_add(ticks_u16);
                i = close + ticks;
                continue;
            }
            u16_cur = u16_cur.saturating_add(ticks as u32);
            i += ticks;
            continue;
        }

        // 2. Markdown link or image: [label](url) or ![alt](url)
        let (md_link_prefix_len, md_link_bracket_idx) =
            if bytes[i] == b'!' && bytes.get(i + 1) == Some(&b'[') {
                (2usize, i + 1)
            } else if bytes[i] == b'[' {
                (1usize, i)
            } else {
                (0usize, i)
            };
        if md_link_prefix_len > 0
            && let Some((close_br, url_start, url_end, close_par)) =
                parse_md_link(s, md_link_bracket_idx)
        {
            let prefix_u16 = md_link_prefix_len as u32;
            let label_u16 = utf16_len(&s[md_link_bracket_idx + 1..close_br]);
            let tail_u16 = utf16_len(&s[close_br..=close_par]);
            let target = s[url_start..url_end].to_string();

            truncated |= push_span(spans, u16_cur, prefix_u16, SpanKind::MdDimSyntax, None);
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(prefix_u16),
                label_u16,
                SpanKind::MdLink,
                Some(target),
            );
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(prefix_u16).saturating_add(label_u16),
                tail_u16,
                SpanKind::MdDimSyntax,
                None,
            );
            u16_cur = u16_cur
                .saturating_add(prefix_u16)
                .saturating_add(label_u16)
                .saturating_add(tail_u16);
            i = close_par + 1;
            continue;
        }

        // 3. Bare URLs: http:// or https://
        if (s[i..].starts_with("https://") || s[i..].starts_with("http://")) && i < bytes.len() {
            let end = scan_bare_url_end(s, i);
            let url_slice = &s[i..end];
            let url_u16 = utf16_len(url_slice);
            truncated |= push_span(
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

        // 3b. Bare local attachments: attachments/<name> or file:attachments/<name>
        if let Some(end) = scan_bare_attachment_end(s, i) {
            let raw = &s[i..end];
            let target = raw.strip_prefix("file:").unwrap_or(raw).to_string();
            let link_u16 = utf16_len(raw);
            truncated |= push_span(spans, u16_cur, link_u16, SpanKind::MdLink, Some(target));
            u16_cur = u16_cur.saturating_add(link_u16);
            i = end;
            continue;
        }

        // 4. Strikethrough: ~~...~~
        if i + 2 < bytes.len()
            && bytes[i] == b'~'
            && bytes[i + 1] == b'~'
            && !bytes[i + 2].is_ascii_whitespace()
            && bytes[i + 2] != b'~'
            && let Some(rel_end) = s[i + 2..].find("~~")
            && rel_end > 0
            && !bytes[i + 2 + rel_end - 1].is_ascii_whitespace()
        {
            let close = i + 2 + rel_end;
            let inner_u16 = utf16_len(&s[i + 2..close]);
            truncated |= push_span(spans, u16_cur, 2, SpanKind::MdDimSyntax, None);
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(2),
                inner_u16,
                SpanKind::MdStrike,
                None,
            );
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(2).saturating_add(inner_u16),
                2,
                SpanKind::MdDimSyntax,
                None,
            );
            u16_cur = u16_cur.saturating_add(inner_u16).saturating_add(4);
            i = close + 2;
            continue;
        }

        // 5. Bold: **...**
        if i + 2 < bytes.len()
            && bytes[i] == b'*'
            && bytes[i + 1] == b'*'
            && !bytes[i + 2].is_ascii_whitespace()
            && bytes[i + 2] != b'*'
            && let Some(rel_end) = s[i + 2..].find("**")
            && rel_end > 0
            && !bytes[i + 2 + rel_end - 1].is_ascii_whitespace()
        {
            let close = i + 2 + rel_end;
            let inner = &s[i + 2..close];
            let inner_u16 = utf16_len(inner);
            let inner_start_u16 = u16_cur.saturating_add(2);
            truncated |= push_span(spans, u16_cur, 2, SpanKind::MdDimSyntax, None);
            truncated |= push_span(spans, inner_start_u16, inner_u16, SpanKind::MdBold, None);
            truncated |= push_span(
                spans,
                inner_start_u16.saturating_add(inner_u16),
                2,
                SpanKind::MdDimSyntax,
                None,
            );
            if depth < 3 {
                truncated |= scan_inline_range(inner, inner_start_u16, spans, depth + 1);
            }
            u16_cur = inner_start_u16.saturating_add(inner_u16).saturating_add(2);
            i = close + 2;
            continue;
        }

        // 6. Bold: __...__ (require non-alphanumeric outer boundaries)
        if i + 2 < bytes.len()
            && bytes[i] == b'_'
            && bytes[i + 1] == b'_'
            && is_non_alnum_before(s, i)
            && !bytes[i + 2].is_ascii_whitespace()
            && bytes[i + 2] != b'_'
            && let Some(rel_end) = s[i + 2..].find("__")
            && rel_end > 0
            && !bytes[i + 2 + rel_end - 1].is_ascii_whitespace()
            && is_non_alnum_after(s, i + 4 + rel_end)
        {
            let close = i + 2 + rel_end;
            let inner_u16 = utf16_len(&s[i + 2..close]);
            truncated |= push_span(spans, u16_cur, 2, SpanKind::MdDimSyntax, None);
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(2),
                inner_u16,
                SpanKind::MdBold,
                None,
            );
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(2).saturating_add(inner_u16),
                2,
                SpanKind::MdDimSyntax,
                None,
            );
            u16_cur = u16_cur.saturating_add(inner_u16).saturating_add(4);
            i = close + 2;
            continue;
        }

        // 7. Italic: *...* (requires non-alphanumeric boundary so `2*3 + 4*5=` never misfires,
        //    and skips `**` so `*a **b** c*` emits both italic and nested bold).
        if bytes[i] == b'*'
            && i + 1 < bytes.len()
            && !bytes[i + 1].is_ascii_whitespace()
            && bytes[i + 1] != b'*'
            && is_non_alnum_before(s, i)
            && let Some(close) = find_italic_star_close(s, i)
        {
            let inner = &s[i + 1..close];
            let inner_u16 = utf16_len(inner);
            let inner_start_u16 = u16_cur.saturating_add(1);
            truncated |= push_span(spans, u16_cur, 1, SpanKind::MdDimSyntax, None);
            truncated |= push_span(spans, inner_start_u16, inner_u16, SpanKind::MdItalic, None);
            truncated |= push_span(
                spans,
                inner_start_u16.saturating_add(inner_u16),
                1,
                SpanKind::MdDimSyntax,
                None,
            );
            if depth < 3 {
                truncated |= scan_inline_range(inner, inner_start_u16, spans, depth + 1);
            }
            u16_cur = inner_start_u16.saturating_add(inner_u16).saturating_add(1);
            i = close + 1;
            continue;
        }

        // 8. Italic: _..._ (requires non-alphanumeric boundaries so `snake_case_name` never misfires)
        if bytes[i] == b'_'
            && i + 1 < bytes.len()
            && !bytes[i + 1].is_ascii_whitespace()
            && bytes[i + 1] != b'_'
            && is_non_alnum_before(s, i)
        {
            let mut j = i + 1;
            let mut found_close: Option<usize> = None;
            while j < bytes.len() {
                if bytes[j] == b'_' {
                    let run = s[j..].bytes().take_while(|&b| b == b'_').count();
                    if run >= 2 {
                        j += run;
                        continue;
                    }
                    if j > i + 1
                        && !bytes[j - 1].is_ascii_whitespace()
                        && is_non_alnum_after(s, j + 1)
                    {
                        found_close = Some(j);
                        break;
                    }
                }
                j += 1;
            }
            if let Some(close) = found_close {
                let inner_u16 = utf16_len(&s[i + 1..close]);
                truncated |= push_span(spans, u16_cur, 1, SpanKind::MdDimSyntax, None);
                truncated |= push_span(
                    spans,
                    u16_cur.saturating_add(1),
                    inner_u16,
                    SpanKind::MdItalic,
                    None,
                );
                truncated |= push_span(
                    spans,
                    u16_cur.saturating_add(1).saturating_add(inner_u16),
                    1,
                    SpanKind::MdDimSyntax,
                    None,
                );
                u16_cur = u16_cur.saturating_add(inner_u16).saturating_add(2);
                i = close + 1;
                continue;
            }
        }

        let ch = s[i..].chars().next().unwrap_or(' ');
        u16_cur = u16_cur.saturating_add(ch.len_utf16() as u32);
        i += ch.len_utf8();
    }

    truncated
}

fn parse_fence_open(trimmed: &str) -> Option<(u8, usize)> {
    let first = *trimmed.as_bytes().first()?;
    if first != b'`' && first != b'~' {
        return None;
    }
    let count = trimmed.bytes().take_while(|&b| b == first).count();
    if count < 3 {
        return None;
    }
    if first == b'`' && trimmed[count..].contains('`') {
        return None;
    }
    Some((first, count))
}

fn is_fence_close(trimmed: &str, fence_byte: u8, fence_len: usize) -> bool {
    let count = trimmed.bytes().take_while(|&b| b == fence_byte).count();
    count >= fence_len && trimmed[count..].trim_end().is_empty()
}

fn is_horizontal_rule(trimmed: &str) -> bool {
    let mut marker: Option<u8> = None;
    let mut count = 0usize;
    for b in trimmed.bytes() {
        if b == b' ' || b == b'\t' {
            continue;
        }
        if !matches!(b, b'-' | b'*' | b'_') {
            return false;
        }
        match marker {
            None => {
                marker = Some(b);
                count = 1;
            }
            Some(m) if m == b => count += 1,
            Some(_) => return false,
        }
    }
    count >= 3
}

/// Scan lines for Markdown headings, rules, blockquotes, fenced code, list bullets,
/// inline markup, links, and checkboxes.
pub fn scan_markdown(lines: &[LineSlice<'_>]) -> (Vec<HighlightSpan>, Vec<CheckboxToken>, bool) {
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();
    let mut truncated = false;
    let mut active_fence: Option<(u8, usize)> = None;

    for line in lines {
        let s = line.content;
        let trimmed = s.trim_start();

        // Fenced code blocks (``` or ~~~ with CommonMark fence-length matching)
        if let Some((f_byte, f_len)) = active_fence {
            if is_fence_close(trimmed, f_byte, f_len) {
                active_fence = None;
                truncated |= push_span(
                    &mut spans,
                    line.utf16_start,
                    line.content_utf16_len,
                    SpanKind::MdDimSyntax,
                    None,
                );
            } else {
                truncated |= push_span(
                    &mut spans,
                    line.utf16_start,
                    line.content_utf16_len,
                    SpanKind::MdCodeBlock,
                    None,
                );
            }
            continue;
        }
        if let Some(fence) = parse_fence_open(trimmed) {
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

        // Horizontal rule: ---, ***, ___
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

        // Headings: # .. ###### followed by space (also scan inline spans inside heading!)
        let hashes = s.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hashes) && s.as_bytes().get(hashes) == Some(&b' ') {
            let kind = match hashes {
                1 => SpanKind::MdHeading1,
                2 => SpanKind::MdHeading2,
                _ => SpanKind::MdHeading3,
            };
            let prefix_u16 = (hashes + 1) as u32;
            let body_start_u16 = line.utf16_start.saturating_add(prefix_u16);
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                prefix_u16,
                SpanKind::MdDimSyntax,
                None,
            );
            truncated |= push_span(
                &mut spans,
                body_start_u16,
                line.content_utf16_len.saturating_sub(prefix_u16),
                kind,
                None,
            );
            truncated |= scan_inline_range(&s[hashes + 1..], body_start_u16, &mut spans, 0);
            continue;
        }

        let indent_bytes = s.len().saturating_sub(trimmed.len());
        let indent_u16 = utf16_len(&s[..indent_bytes]);
        let trimmed_u16_start = line.utf16_start.saturating_add(indent_u16);

        // Blockquote: > ...
        if trimmed.starts_with("> ") || trimmed == ">" {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::MdQuote,
                None,
            );
            truncated |= push_span(&mut spans, trimmed_u16_start, 1, SpanKind::MdDimSyntax, None);
            if trimmed.len() > 2 {
                truncated |= scan_inline_range(
                    &trimmed[2..],
                    trimmed_u16_start.saturating_add(2),
                    &mut spans,
                    0,
                );
            }
            continue;
        }

        // List bullets (- , + , *  at any indentation including top-level) & checkboxes
        if trimmed.starts_with("- ") || trimmed.starts_with("+ ") || trimmed.starts_with("* ") {
            truncated |= push_span(&mut spans, trimmed_u16_start, 1, SpanKind::MdBullet, None);

            let mut inline_byte_offset = 2usize;
            if let Some(box_bytes) = trimmed.as_bytes().get(2..5)
                && matches!(box_bytes, b"[ ]" | b"[x]" | b"[X]")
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
                truncated |= push_span(&mut spans, box_u16_start, 3, span_kind, None);
                inline_byte_offset = 5;
            }

            let inline_start_u16 = trimmed_u16_start.saturating_add(inline_byte_offset as u32);
            truncated |= scan_inline_range(
                &trimmed[inline_byte_offset..],
                inline_start_u16,
                &mut spans,
                0,
            );
            continue;
        }

        // Ordered list bullet (`1. `, `2. `, ...)
        let digits = trimmed.bytes().take_while(u8::is_ascii_digit).count();
        if digits > 0
            && digits <= 4
            && trimmed.as_bytes().get(digits) == Some(&b'.')
            && trimmed.as_bytes().get(digits + 1) == Some(&b' ')
        {
            let marker_len = (digits + 1) as u32;
            truncated |= push_span(
                &mut spans,
                trimmed_u16_start,
                marker_len,
                SpanKind::MdBullet,
                None,
            );
            let inline_byte_offset = digits + 2;
            let inline_start_u16 = trimmed_u16_start.saturating_add(inline_byte_offset as u32);
            truncated |= scan_inline_range(
                &trimmed[inline_byte_offset..],
                inline_start_u16,
                &mut spans,
                0,
            );
            continue;
        }

        truncated |= scan_inline_range(s, line.utf16_start, &mut spans, 0);
    }

    (spans, checkboxes, truncated)
}
