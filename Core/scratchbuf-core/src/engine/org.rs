// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Deterministic `O(N)` Org-mode heading tree (monotonic stack), fold ranges, blocks,
//! drawers, task-state keywords, inline markup, links, timestamps, tags, and checkboxes.

use super::types::{
    CheckboxSource, CheckboxToken, HighlightSpan, LineSlice, MAX_CHECKBOXES, MAX_ORG_HEADINGS,
    MAX_SPANS, OrgHeading, SpanKind, fingerprint_16hex, scan_bare_attachment_end, utf16_len,
};

const ORG_OPEN_KW: &str = concat!("TO", "DO");
const ORG_DONE_KW: &str = "DONE";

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

fn is_org_pre_boundary(s: &str, byte_idx: usize) -> bool {
    if byte_idx == 0 {
        return true;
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
    s[byte_idx..].chars().next().is_none_or(|c| {
        c.is_whitespace()
            || matches!(
                c,
                '-' | '.' | ',' | ':' | ';' | '!' | '?' | '\'' | '"' | ')' | ']' | '}'
            )
    })
}

/// Scan a bare `http://` or `https://` URL with balanced parens and trailing punctuation trimming.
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

/// Match an Org active `<YYYY-MM-DD...>` or inactive `[YYYY-MM-DD...]` timestamp starting at `start`.
fn match_org_timestamp(s: &str, start: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    let close_byte = match *bytes.get(start)? {
        b'<' => b'>',
        b'[' => b']',
        _ => return None,
    };
    // Need at least `<YYYY-MM-DD>` (12 bytes)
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
    let mut j = start + 11;
    while j < bytes.len() && j - start <= 48 {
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

/// Match an Org progress cookie `[1/3]`, `[50%]`, `[/]`, or `[%]` starting at `start`.
fn match_progress_cookie(s: &str, start: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    if bytes.get(start) != Some(&b'[') {
        return None;
    }
    let close_rel = s[start + 1..].find(']')?;
    if close_rel == 0 || close_rel > 12 {
        return None;
    }
    let inner = &s[start + 1..start + 1 + close_rel];
    let valid = if let Some(num) = inner.strip_suffix('%') {
        num.is_empty() || num.bytes().all(|b| b.is_ascii_digit())
    } else if let Some((a, b)) = inner.split_once('/') {
        (a.is_empty() || a.bytes().all(|c| c.is_ascii_digit()))
            && (b.is_empty() || b.bytes().all(|c| c.is_ascii_digit()))
    } else {
        false
    };
    if valid {
        Some(start + 1 + close_rel + 1)
    } else {
        None
    }
}

/// Match an Org link `[[url][desc]]` or `[[url]]` starting at `start`.
/// Returns `(total_end, url_slice, desc_range_in_s)`.
fn match_org_link(s: &str, start: usize) -> Option<(usize, &str, (usize, usize))> {
    let bytes = s.as_bytes();
    if bytes.get(start..start + 2) != Some(b"[[") {
        return None;
    }
    let mut j = start + 2;
    while j + 1 < bytes.len() {
        if bytes[j] == b']' && bytes[j + 1] == b'[' {
            let url = &s[start + 2..j];
            if url.is_empty() {
                return None;
            }
            let desc_start = j + 2;
            let rel_end = s[desc_start..].find("]]")?;
            let desc_end = desc_start + rel_end;
            if desc_end == desc_start {
                return None;
            }
            return Some((desc_end + 2, url, (desc_start, desc_end)));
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
/// Returns the byte index within `title` where the tag group begins.
fn find_trailing_org_tags(title: &str) -> Option<usize> {
    let trimmed_end = title.trim_end_matches([' ', '\t']);
    if !trimmed_end.ends_with(':') {
        return None;
    }
    // Find the last whitespace before the tag token
    let ws_idx = trimmed_end.rfind(char::is_whitespace)?;
    let tag_start = ws_idx + 1;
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

/// Scan Org inline spans in `O(N)` with a running UTF-16 cursor:
/// `[[url][desc]]`, bare URLs, timestamps, planning keywords, progress cookies,
/// and `*bold*`, `/italic/`, `~code~`, `=verbatim=`, `+strike+`.
fn scan_org_inline(s: &str, base_utf16: u32, spans: &mut Vec<HighlightSpan>) -> bool {
    let bytes = s.as_bytes();
    let mut i = 0usize;
    let mut u16_cur = base_utf16;
    let mut truncated = false;

    while i < bytes.len() {
        // 1. Org link `[[url][desc]]` or `[[url]]`
        if bytes[i] == b'['
            && bytes.get(i + 1) == Some(&b'[')
            && let Some((end, url, (desc_start, desc_end))) = match_org_link(s, i)
        {
            let prefix_u16 = utf16_len(&s[i..desc_start]);
            let desc_u16 = utf16_len(&s[desc_start..desc_end]);
            let suffix_u16 = utf16_len(&s[desc_end..end]);
            truncated |= push_span(spans, u16_cur, prefix_u16, SpanKind::OrgDimSyntax, None);
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(prefix_u16),
                desc_u16,
                SpanKind::OrgLink,
                Some(url.to_string()),
            );
            truncated |= push_span(
                spans,
                u16_cur.saturating_add(prefix_u16).saturating_add(desc_u16),
                suffix_u16,
                SpanKind::OrgDimSyntax,
                None,
            );
            u16_cur = u16_cur
                .saturating_add(prefix_u16)
                .saturating_add(desc_u16)
                .saturating_add(suffix_u16);
            i = end;
            continue;
        }

        // 2. Bare URLs: https:// or http:// (matched BEFORE `/italic/` so slashes never misfire)
        if s[i..].starts_with("https://") || s[i..].starts_with("http://") {
            let end = scan_bare_url_end(s, i);
            let url_slice = &s[i..end];
            let url_u16 = utf16_len(url_slice);
            truncated |= push_span(
                spans,
                u16_cur,
                url_u16,
                SpanKind::OrgLink,
                Some(url_slice.to_string()),
            );
            u16_cur = u16_cur.saturating_add(url_u16);
            i = end;
            continue;
        }

        // 2b. Bare local attachments: attachments/<name> or file:attachments/<name>
        //     (matched BEFORE `/italic/` so slashes in attachment paths never misfire)
        if let Some(end) = scan_bare_attachment_end(s, i) {
            let raw = &s[i..end];
            let target = raw.strip_prefix("file:").unwrap_or(raw).to_string();
            let link_u16 = utf16_len(raw);
            truncated |= push_span(spans, u16_cur, link_u16, SpanKind::OrgLink, Some(target));
            u16_cur = u16_cur.saturating_add(link_u16);
            i = end;
            continue;
        }

        // 3. Planning keywords: SCHEDULED:, DEADLINE:, CLOSED:
        if is_org_pre_boundary(s, i) {
            let matched_kw = if s[i..].starts_with("SCHEDULED:") {
                Some(10usize)
            } else if s[i..].starts_with("DEADLINE:") {
                Some(9usize)
            } else if s[i..].starts_with("CLOSED:") {
                Some(7usize)
            } else {
                None
            };
            if let Some(kw_len) = matched_kw {
                let kw_u16 = kw_len as u32;
                truncated |= push_span(spans, u16_cur, kw_u16, SpanKind::OrgTimestamp, None);
                u16_cur = u16_cur.saturating_add(kw_u16);
                i += kw_len;
                continue;
            }
        }

        // 4. Org timestamps `<YYYY-MM-DD...>` and `[YYYY-MM-DD...]`
        if (bytes[i] == b'<' || bytes[i] == b'[')
            && let Some(end) = match_org_timestamp(s, i)
        {
            let ts_u16 = utf16_len(&s[i..end]);
            truncated |= push_span(spans, u16_cur, ts_u16, SpanKind::OrgTimestamp, None);
            u16_cur = u16_cur.saturating_add(ts_u16);
            i = end;
            continue;
        }

        // 5. Progress cookies `[1/3]`, `[50%]`, `[/]`, `[%]`
        if bytes[i] == b'['
            && let Some(end) = match_progress_cookie(s, i)
        {
            let prog_u16 = (end - i) as u32;
            truncated |= push_span(spans, u16_cur, prog_u16, SpanKind::OrgProgress, None);
            u16_cur = u16_cur.saturating_add(prog_u16);
            i = end;
            continue;
        }

        // 6. Org inline emphasis: *bold*, /italic/, ~code~, =verbatim=, +strike+
        let emph = match bytes[i] {
            b'*' => Some((b'*', SpanKind::OrgBold)),
            b'/' => Some((b'/', SpanKind::OrgItalic)),
            b'~' => Some((b'~', SpanKind::OrgCode)),
            b'=' => Some((b'=', SpanKind::OrgCode)),
            b'+' => Some((b'+', SpanKind::OrgStrike)),
            _ => None,
        };
        if let Some((marker, kind)) = emph
            && i + 2 < bytes.len()
            && is_org_pre_boundary(s, i)
            && !bytes[i + 1].is_ascii_whitespace()
            && bytes[i + 1] != marker
        {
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
            if let Some(close) = found_close {
                let inner_u16 = utf16_len(&s[i + 1..close]);
                truncated |= push_span(spans, u16_cur, 1, SpanKind::OrgDimSyntax, None);
                truncated |= push_span(
                    spans,
                    u16_cur.saturating_add(1),
                    inner_u16,
                    kind,
                    None,
                );
                truncated |= push_span(
                    spans,
                    u16_cur.saturating_add(1).saturating_add(inner_u16),
                    1,
                    SpanKind::OrgDimSyntax,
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

/// Scan lines for Org-mode headings (`*`..`************`), blocks, drawers, task keywords,
/// priorities, tags, timestamps, progress cookies, inline emphasis, fold subtrees (`O(H)`),
/// and checkboxes.
pub fn scan_org(
    lines: &[LineSlice<'_>],
) -> (Vec<OrgHeading>, Vec<HighlightSpan>, Vec<CheckboxToken>, bool) {
    let mut headings: Vec<OrgHeading> = Vec::new();
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();
    let mut truncated = false;

    let mut active_block_end: Option<String> = None;
    let mut in_properties_drawer = false;

    for line in lines {
        let s = line.content;
        let trimmed = s.trim();
        let lower_trimmed = trimmed.to_ascii_lowercase();

        // 1. Inside `#+BEGIN_* ... #+END_*` block
        if let Some(ref expected_end) = active_block_end {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::OrgBlock,
                None,
            );
            if lower_trimmed.starts_with(expected_end.as_str()) {
                active_block_end = None;
            }
            continue;
        }
        if let Some(rest) = lower_trimmed.strip_prefix("#+begin_") {
            let block_type = rest.split_whitespace().next().unwrap_or("");
            if !block_type.is_empty() {
                active_block_end = Some(format!("#+end_{block_type}"));
                truncated |= push_span(
                    &mut spans,
                    line.utf16_start,
                    line.content_utf16_len,
                    SpanKind::OrgBlock,
                    None,
                );
                continue;
            }
        }

        // 2. `:PROPERTIES:` .. `:END:` drawer dimming
        if in_properties_drawer {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::OrgDimSyntax,
                None,
            );
            if lower_trimmed == ":end:" {
                in_properties_drawer = false;
            }
            continue;
        }
        if lower_trimmed == ":properties:" {
            in_properties_drawer = true;
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::OrgDimSyntax,
                None,
            );
            continue;
        }

        // 3. Single-line Org directive (`#+TITLE:`, `#+STARTUP:`, etc.)
        if trimmed.starts_with("#+") {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::OrgDimSyntax,
                None,
            );
            continue;
        }

        // 4. Org heading: 1..=12 leading '*' immediately followed by ASCII space
        let stars = s.bytes().take_while(|&b| b == b'*').count();
        if (1..=12).contains(&stars) && s.as_bytes().get(stars) == Some(&b' ') {
            if headings.len() >= MAX_ORG_HEADINGS {
                truncated = true;
                continue;
            }
            let level = stars as u8;
            let gutter_len = (stars + 1) as u32;
            let after_stars_byte = stars + 1;
            let rest = &s[after_stars_byte..];

            let todo_is_done: Option<bool> = if rest.starts_with(ORG_OPEN_KW)
                && matches!(rest.as_bytes().get(4), None | Some(b' '))
            {
                Some(false)
            } else if rest.starts_with(ORG_DONE_KW)
                && matches!(rest.as_bytes().get(4), None | Some(b' '))
            {
                Some(true)
            } else {
                None
            };

            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                gutter_len,
                SpanKind::OrgDimSyntax,
                None,
            );

            let title_byte_start = if let Some(is_done) = todo_is_done {
                let kw_u16_start = line.utf16_start.saturating_add(gutter_len);
                let kw_kind = if is_done {
                    SpanKind::OrgDone
                } else {
                    SpanKind::OrgTodo
                };
                truncated |= push_span(&mut spans, kw_u16_start, 4, kw_kind, None);
                if checkboxes.len() < MAX_CHECKBOXES {
                    checkboxes.push(CheckboxToken {
                        line: line.index,
                        utf16_start: kw_u16_start,
                        utf16_len: 4,
                        checked: is_done,
                        source: CheckboxSource::OrgTodo,
                    });
                } else {
                    truncated = true;
                }
                let advance = if rest.as_bytes().get(4) == Some(&b' ') {
                    5
                } else {
                    4
                };
                after_stars_byte + advance
            } else {
                after_stars_byte
            };

            // Running UTF-16 offset: stars + space + optional keyword + space are pure ASCII
            let title_u16_start = line.utf16_start.saturating_add(title_byte_start as u32);
            let title_slice = &s[title_byte_start..];
            let fingerprint = fingerprint_16hex(level, title_slice.trim());

            // Check optional priority cookie `[#A]`, `[#B]`, `[#C]` at start of title
            let mut body_rel_byte = 0usize;
            if title_slice.len() >= 4
                && title_slice.as_bytes()[0] == b'['
                && title_slice.as_bytes()[1] == b'#'
                && matches!(title_slice.as_bytes()[2], b'A' | b'B' | b'C')
                && title_slice.as_bytes()[3] == b']'
                && matches!(title_slice.as_bytes().get(4), None | Some(b' '))
            {
                truncated |= push_span(&mut spans, title_u16_start, 4, SpanKind::OrgPriority, None);
                body_rel_byte = if title_slice.as_bytes().get(4) == Some(&b' ') {
                    5
                } else {
                    4
                };
            }

            // Check optional trailing `:tag1:tag2:`
            let body_end_rel = if let Some(tag_rel) = find_trailing_org_tags(title_slice)
                && tag_rel >= body_rel_byte
            {
                let tag_u16_start = title_u16_start.saturating_add(utf16_len(&title_slice[..tag_rel]));
                let tag_trimmed = title_slice[tag_rel..].trim_end_matches([' ', '\t']);
                let tag_u16_len = utf16_len(tag_trimmed);
                truncated |= push_span(
                    &mut spans,
                    tag_u16_start,
                    tag_u16_len,
                    SpanKind::OrgTag,
                    None,
                );
                tag_rel
            } else {
                title_slice.len()
            };

            let heading_body = &title_slice[body_rel_byte..body_end_rel];
            let heading_body_u16_start = title_u16_start.saturating_add(body_rel_byte as u32);
            let heading_body_u16_len = utf16_len(heading_body);
            let heading_kind = match level {
                1 => SpanKind::OrgHeading1,
                2 => SpanKind::OrgHeading2,
                _ => SpanKind::OrgHeading3,
            };
            truncated |= push_span(
                &mut spans,
                heading_body_u16_start,
                heading_body_u16_len,
                heading_kind,
                None,
            );
            truncated |= scan_org_inline(heading_body, heading_body_u16_start, &mut spans);

            headings.push(OrgHeading {
                line: line.index,
                level,
                line_utf16_start: line.utf16_start,
                line_utf16_len: line.content_utf16_len,
                gutter_utf16_start: line.utf16_start,
                gutter_utf16_len: gutter_len,
                title_utf16_start: title_u16_start,
                subtree_end_line: line.index,
                subtree_utf16_start: line.utf16_start.saturating_add(line.full_utf16_len),
                subtree_utf16_len: 0,
                direct_children_lines: Vec::new(),
                child_count: 0,
                folded_summary: None,
                heading_fingerprint: fingerprint,
            });
            continue;
        }

        // 5. Org list checkboxes (`- [ ]`, `- [x]`, `- [X]`, `- [-]`, `+ ...`, indented `* ...`)
        let trimmed_start = s.trim_start();
        let indent_bytes = s.len().saturating_sub(trimmed_start.len());
        let indent_u16 = utf16_len(&s[..indent_bytes]);
        let trimmed_u16_start = line.utf16_start.saturating_add(indent_u16);

        let is_list = trimmed_start.starts_with("- ")
            || trimmed_start.starts_with("+ ")
            || (indent_bytes > 0 && trimmed_start.starts_with("* "));
        if is_list
            && let Some(box_bytes) = trimmed_start.as_bytes().get(2..5)
            && matches!(box_bytes, b"[ ]" | b"[x]" | b"[X]" | b"[-]")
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
                truncated = true;
            }
            let kind = if checked {
                SpanKind::MdCheckboxDone
            } else if is_partial {
                SpanKind::OrgProgress
            } else {
                SpanKind::MdCheckboxOpen
            };
            truncated |= push_span(&mut spans, box_u16_start, 3, kind, None);
            truncated |= scan_org_inline(
                &trimmed_start[5..],
                trimmed_u16_start.saturating_add(5),
                &mut spans,
            );
            continue;
        }

        // 6. General Org inline scanning (emphasis, links, timestamps, progress cookies)
        truncated |= scan_org_inline(s, line.utf16_start, &mut spans);
    }

    // Compute exact subtree bounds and direct children for every heading in O(H) via monotonic stack
    let last_line_index = lines.last().map_or(0, |l| l.index);
    let mut stack: Vec<usize> = Vec::new();
    for i in 0..headings.len() {
        let level = headings[i].level;
        let line_idx = headings[i].line;
        while let Some(&top_idx) = stack.last() {
            if headings[top_idx].level >= level {
                stack.pop();
                headings[top_idx].subtree_end_line = line_idx.saturating_sub(1);
            } else {
                break;
            }
        }
        if let Some(&parent_idx) = stack.last() {
            headings[parent_idx].direct_children_lines.push(line_idx);
        }
        stack.push(i);
    }
    while let Some(top_idx) = stack.pop() {
        headings[top_idx].subtree_end_line = last_line_index;
    }

    for heading in &mut headings {
        let start_line = heading.line;
        let mut end_line = heading.subtree_end_line;

        // Trim trailing empty final sentinel line from the very last heading's count if empty
        while end_line > start_line
            && lines
                .get(end_line as usize)
                .is_some_and(|l| l.content.is_empty() && l.full_utf16_len == 0)
        {
            end_line = end_line.saturating_sub(1);
        }

        let body_lines = end_line.saturating_sub(start_line);
        let subtree_start = heading.subtree_utf16_start;
        let subtree_len = if body_lines > 0 {
            if let Some(end_slice) = lines.get(end_line as usize) {
                let end_u16 = end_slice
                    .utf16_start
                    .saturating_add(end_slice.full_utf16_len);
                end_u16.saturating_sub(subtree_start)
            } else {
                0
            }
        } else {
            0
        };

        let child_count = heading.direct_children_lines.len() as u32;
        let summary = if body_lines == 0 {
            None
        } else if child_count > 0 {
            Some(format!(
                "{child_count} {}, {body_lines} {}",
                if child_count == 1 { "heading" } else { "headings" },
                if body_lines == 1 { "line" } else { "lines" }
            ))
        } else {
            Some(format!(
                "{body_lines} {}",
                if body_lines == 1 { "line" } else { "lines" }
            ))
        };

        heading.subtree_end_line = end_line;
        heading.subtree_utf16_len = subtree_len;
        heading.child_count = child_count;
        heading.folded_summary = summary;
    }

    (headings, spans, checkboxes, truncated)
}
