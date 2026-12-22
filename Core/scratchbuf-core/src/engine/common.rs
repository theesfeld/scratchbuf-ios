// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Shared zero-allocation scanning utilities, block/fence matchers, URL scanning,
//! and the unified `O(H)` heading fold-tree + checkbox rollup builder.

use super::types::{
    CheckboxSource, CheckboxToken, HighlightSpan, LineSlice, MAX_SPANS, OrgHeading, SpanKind,
};

/// Append a highlight span respecting `MAX_SPANS`. Returns `true` when truncated.
#[inline]
pub fn push_span(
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

/// Zero-allocation ASCII case-insensitive prefix test.
#[inline]
pub fn starts_with_ignore_ascii_case(s: &str, prefix: &str) -> bool {
    s.len() >= prefix.len()
        && s.as_bytes()[..prefix.len()].eq_ignore_ascii_case(prefix.as_bytes())
}

/// Zero-allocation check for common URL schemes anywhere in `s`.
pub fn contains_url_scheme(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.len() < 7 {
        return false;
    }
    let mut pos = 0usize;
    while let Some(rel) = bytes[pos..].iter().position(|&b| b == b':') {
        let colon = pos + rel;
        if bytes.get(colon + 1..colon + 3) == Some(b"//")
            && ((colon >= 4
                && (bytes[colon - 4..colon].eq_ignore_ascii_case(b"http")
                    || bytes[colon - 4..colon].eq_ignore_ascii_case(b"file")))
                || (colon >= 5 && bytes[colon - 5..colon].eq_ignore_ascii_case(b"https")))
        {
            return true;
        }
        if colon >= 6 && bytes[colon - 6..colon].eq_ignore_ascii_case(b"mailto") {
            return true;
        }
        pos = colon + 1;
    }
    false
}

/// Bare URLs cannot start mid-word (e.g. `foohttps://bar.com`).
#[inline]
pub fn is_url_pre_boundary(s: &str, byte_idx: usize) -> bool {
    if byte_idx == 0 {
        return true;
    }
    if let Some(&prev_b) = s.as_bytes().get(byte_idx - 1)
        && prev_b < 0x80
    {
        return !prev_b.is_ascii_alphanumeric();
    }
    s[..byte_idx]
        .chars()
        .next_back()
        .is_none_or(|c| !c.is_alphanumeric())
}

/// Scan a bare `http://` or `https://` URL starting at `start`.
/// Stops at ANY Unicode whitespace (including NBSP `\u{00A0}`), balances parens,
/// trims trailing sentence punctuation, and rejects empty hosts (`https://`).
pub fn scan_bare_url_end(s: &str, start: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    let tail = bytes.get(start..)?;
    let scheme_len = if tail.starts_with(b"https://") {
        8usize
    } else if tail.starts_with(b"http://") {
        7usize
    } else {
        return None;
    };
    if !is_url_pre_boundary(s, start) {
        return None;
    }

    let host_start = start + scheme_len;
    let mut end = host_start;
    let mut paren_depth: usize = 0;

    // Allow RFC 3986 bracketed IPv6 host `[...]` right at `host_start` (e.g. `http://[::1]:8080/api`).
    if bytes.get(host_start) == Some(&b'[') {
        end = host_start + 1;
        let mut has_colon = false;
        while end < bytes.len() {
            let b = bytes[end];
            if b == b']' {
                break;
            }
            if b == b':' {
                has_colon = true;
                end += 1;
            } else if b.is_ascii_alphanumeric() || matches!(b, b'.' | b'%' | b'-' | b'_' | b'~') {
                end += 1;
            } else {
                return None;
            }
        }
        if !has_colon || end <= host_start + 1 || bytes.get(end) != Some(&b']') {
            return None;
        }
        end += 1;
    }

    while end < bytes.len() {
        let b = bytes[end];
        if b < 0x80 {
            if b.is_ascii_whitespace()
                || b == 0x0B
                || matches!(b, b'<' | b'>' | b'"' | b'\'' | b'[' | b']')
            {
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
        } else {
            let ch = s[end..].chars().next()?;
            if ch.is_whitespace() {
                break;
            }
            end += ch.len_utf8();
        }
    }

    while end > host_start
        && matches!(
            bytes[end - 1],
            b'.' | b',' | b';' | b':' | b'!' | b'?'
        )
    {
        end -= 1;
    }

    if end <= host_start {
        return None;
    }
    // Require a valid first host character (ASCII alnum or `[` for IPv6)
    let first_host = bytes[host_start];
    if !(first_host.is_ascii_alphanumeric() || first_host == b'[') {
        return None;
    }
    Some(end)
}

/// Detect Markdown code fence opening (` ``` ` or `~~~`, len >= 3).
pub fn parse_md_fence_open(trimmed: &str) -> Option<(u8, usize)> {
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

/// Detect matching Markdown code fence closing line.
pub fn is_md_fence_close(trimmed: &str, fence_byte: u8, fence_len: usize) -> bool {
    let count = trimmed.bytes().take_while(|&b| b == fence_byte).count();
    count >= fence_len && trimmed[count..].trim_end().is_empty()
}

/// Zero-allocation Org `#+BEGIN_<type>` detector; returns borrowed block type slice.
pub fn parse_org_block_open(trimmed: &str) -> Option<&str> {
    if !starts_with_ignore_ascii_case(trimmed, "#+begin_") {
        return None;
    }
    let rest = &trimmed[8..];
    let block_type = rest.split_whitespace().next()?;
    if block_type.is_empty() {
        None
    } else {
        Some(block_type)
    }
}

/// Zero-allocation exact Org `#+END_<type>` matcher (rejects `#+END_SRC_FOO`).
pub fn is_org_block_end(trimmed: &str, block_type: &str) -> bool {
    if !starts_with_ignore_ascii_case(trimmed, "#+end_") {
        return false;
    }
    let rest = &trimmed[6..];
    if !starts_with_ignore_ascii_case(rest, block_type) {
        return false;
    }
    match rest.as_bytes().get(block_type.len()) {
        None => true,
        Some(b) => b.is_ascii_whitespace(),
    }
}

/// Zero-allocation horizontal rule test (`---`, `***`, `___`, optionally spaced).
pub fn is_horizontal_rule(trimmed: &str) -> bool {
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

/// Match an Org/Markdown progress cookie `[1/3]`, `[50%]`, `[/]`, or `[%]` at `start`.
/// Strictly bounded to `<= 14` bytes for guaranteed `O(1)` worst-case cost.
pub fn match_progress_cookie(s: &str, start: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    if bytes.get(start) != Some(&b'[') {
        return None;
    }
    let search_start = start + 1;
    let search_end = bytes.len().min(start + 14);
    let close_rel = bytes[search_start..search_end]
        .iter()
        .position(|&b| b == b']')?;
    if close_rel == 0 || close_rel > 12 {
        return None;
    }
    let inner = &s[search_start..search_start + close_rel];
    let valid = if let Some(num) = inner.strip_suffix('%') {
        num.is_empty() || num.bytes().all(|b| b.is_ascii_digit())
    } else if let Some((a, b)) = inner.split_once('/') {
        (a.is_empty() || a.bytes().all(|c| c.is_ascii_digit()))
            && (b.is_empty() || b.bytes().all(|c| c.is_ascii_digit()))
    } else {
        false
    };
    if valid {
        Some(search_start + close_rel + 1)
    } else {
        None
    }
}

/// Strip progress cookies (`[1/3]`, `[50%]`, `[/]`, `[%]`) from a heading title
/// and collapse surrounding ASCII whitespace for stable heading fingerprints.
pub fn strip_progress_cookies(title: &str) -> String {
    let bytes = title.as_bytes();
    let mut out = String::with_capacity(title.len());
    let mut i = 0usize;
    let mut last_was_space = true;

    while i < bytes.len() {
        if bytes[i] == b'['
            && let Some(end) = match_progress_cookie(title, i)
        {
            i = end;
            continue;
        }
        let ch = title[i..].chars().next().unwrap_or(' ');
        if ch.is_whitespace() {
            if !last_was_space {
                out.push(' ');
                last_was_space = true;
            }
        } else {
            out.push(ch);
            last_was_space = false;
        }
        i += ch.len_utf8();
    }

    if out.ends_with(' ') {
        out.pop();
    }
    out
}

/// Compute `subtree_end_line`, `subtree_utf16_len`, `direct_children_lines`, and
/// F7.3 checkbox rollup counts (`done_boxes`, `total_boxes`) for all headings in `O(H + C)`.
pub fn build_heading_tree(
    headings: &mut [OrgHeading],
    lines: &[LineSlice<'_>],
    checkboxes: &[CheckboxToken],
    truncated_boundary: Option<(u32, u8)>,
) {
    if headings.is_empty() {
        return;
    }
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

    if let Some((trunc_line, trunc_level)) = truncated_boundary {
        while let Some(&top_idx) = stack.last() {
            if headings[top_idx].level >= trunc_level {
                stack.pop();
                headings[top_idx].subtree_end_line = trunc_line.saturating_sub(1);
            } else {
                break;
            }
        }
    }
    while let Some(top_idx) = stack.pop() {
        headings[top_idx].subtree_end_line = last_line_index;
    }

    for heading in headings.iter_mut() {
        let start_line = heading.line;
        let mut end_line = heading.subtree_end_line;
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
            lines.get(end_line as usize).map_or(0, |end_slice| {
                end_slice
                    .utf16_start
                    .saturating_add(end_slice.full_utf16_len)
                    .saturating_sub(subtree_start)
            })
        } else {
            0
        };
        heading.subtree_end_line = end_line;
        heading.subtree_utf16_len = subtree_len;
    }

    populate_checkbox_rollups(headings, lines.len(), checkboxes);
}

/// Populate `done_boxes` / `total_boxes` for each heading in `O(H + L + C)` via prefix sums.
fn populate_checkbox_rollups(
    headings: &mut [OrgHeading],
    num_lines: usize,
    checkboxes: &[CheckboxToken],
) {
    if checkboxes.is_empty() || num_lines == 0 {
        return;
    }

    // Per-line counts: list checkboxes (`Markdown` | `OrgCheckbox`) and `OrgTodo` markers.
    let mut list_total = vec![0u32; num_lines + 1];
    let mut list_done = vec![0u32; num_lines + 1];
    let mut todo_total = vec![0u32; num_lines + 1];
    let mut todo_done = vec![0u32; num_lines + 1];
    // Per-line OrgTodo status (0 = none, 1 = open, 2 = done) for direct-child lookup.
    let mut line_todo_state = vec![0u8; num_lines];

    for box_tok in checkboxes {
        let idx = box_tok.line as usize;
        if idx >= num_lines {
            continue;
        }
        match box_tok.source {
            CheckboxSource::Markdown | CheckboxSource::OrgCheckbox => {
                list_total[idx + 1] = list_total[idx + 1].saturating_add(1);
                if box_tok.checked {
                    list_done[idx + 1] = list_done[idx + 1].saturating_add(1);
                }
            }
            CheckboxSource::OrgTodo => {
                todo_total[idx + 1] = todo_total[idx + 1].saturating_add(1);
                if box_tok.checked {
                    todo_done[idx + 1] = todo_done[idx + 1].saturating_add(1);
                    line_todo_state[idx] = 2;
                } else {
                    line_todo_state[idx] = 1;
                }
            }
        }
    }

    for i in 1..=num_lines {
        list_total[i] = list_total[i].saturating_add(list_total[i - 1]);
        list_done[i] = list_done[i].saturating_add(list_done[i - 1]);
        todo_total[i] = todo_total[i].saturating_add(todo_total[i - 1]);
        todo_done[i] = todo_done[i].saturating_add(todo_done[i - 1]);
    }

    for heading in headings.iter_mut() {
        let start = (heading.line as usize) + 1;
        let end = ((heading.subtree_end_line as usize) + 1).min(num_lines);
        if start >= end {
            continue;
        }

        // Check if this heading has direct child Org task-state (open/done) headings.
        let mut direct_todo_total: u32 = 0;
        let mut direct_todo_done: u32 = 0;
        for &child_line in &heading.direct_children_lines {
            match line_todo_state.get(child_line as usize).copied().unwrap_or(0) {
                1 => direct_todo_total = direct_todo_total.saturating_add(1),
                2 => {
                    direct_todo_total = direct_todo_total.saturating_add(1);
                    direct_todo_done = direct_todo_done.saturating_add(1);
                }
                _ => {}
            }
        }

        let (done, total) = if direct_todo_total > 0 {
            (direct_todo_done, direct_todo_total)
        } else {
            let lt = list_total[end].saturating_sub(list_total[start]);
            if lt > 0 {
                (list_done[end].saturating_sub(list_done[start]), lt)
            } else {
                let tt = todo_total[end].saturating_sub(todo_total[start]);
                (todo_done[end].saturating_sub(todo_done[start]), tt)
            }
        };

        heading.done_boxes = done.min(u32::from(u16::MAX)) as u16;
        heading.total_boxes = total.min(u32::from(u16::MAX)) as u16;
    }
}
