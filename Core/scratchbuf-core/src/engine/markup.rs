// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

//! Deterministic, bounded Markdown inline/block highlighter & checkbox scanner.

use super::types::{
    CheckboxSource, CheckboxToken, HighlightSpan, LineSlice, MAX_CHECKBOXES, MAX_SPANS, SpanKind,
    byte_to_utf16,
};

fn push_span(spans: &mut Vec<HighlightSpan>, start: u32, len: u32, kind: SpanKind) -> bool {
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
    });
    false
}

fn scan_inline_spans(line: &LineSlice<'_>, spans: &mut Vec<HighlightSpan>) -> bool {
    let s = line.content;
    let bytes = s.as_bytes();
    let mut i = 0usize;
    let mut truncated = false;

    while i < bytes.len() {
        // Inline code: `...`
        if bytes[i] == b'`'
            && let Some(rel_end) = s[i + 1..].find('`')
            && rel_end > 0
        {
            let close = i + 1 + rel_end;
            let open_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, i));
            let inner_start = line.utf16_start.saturating_add(byte_to_utf16(s, i + 1));
            let close_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, close));
            truncated |= push_span(spans, open_u16, 1, SpanKind::MdSyntaxDim);
            truncated |= push_span(
                spans,
                inner_start,
                close_u16.saturating_sub(inner_start),
                SpanKind::MdCodeInline,
            );
            truncated |= push_span(spans, close_u16, 1, SpanKind::MdSyntaxDim);
            i = close + 1;
            continue;
        }

        // Bold: **...**
        if i + 1 < bytes.len()
            && bytes[i] == b'*'
            && bytes[i + 1] == b'*'
            && let Some(rel_end) = s[i + 2..].find("**")
            && rel_end > 0
        {
            let close = i + 2 + rel_end;
            let open_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, i));
            let inner_start = line.utf16_start.saturating_add(byte_to_utf16(s, i + 2));
            let close_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, close));
            truncated |= push_span(spans, open_u16, 2, SpanKind::MdSyntaxDim);
            truncated |= push_span(
                spans,
                inner_start,
                close_u16.saturating_sub(inner_start),
                SpanKind::MdBold,
            );
            truncated |= push_span(spans, close_u16, 2, SpanKind::MdSyntaxDim);
            i = close + 2;
            continue;
        }

        // Italic: *...* (not at line-start followed by space, which may be Org/bullet)
        if bytes[i] == b'*'
            && i + 1 < bytes.len()
            && bytes[i + 1] != b' '
            && bytes[i + 1] != b'*'
            && let Some(rel_end) = s[i + 1..].find('*')
            && rel_end > 0
        {
            let close = i + 1 + rel_end;
            let open_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, i));
            let inner_start = line.utf16_start.saturating_add(byte_to_utf16(s, i + 1));
            let close_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, close));
            truncated |= push_span(spans, open_u16, 1, SpanKind::MdSyntaxDim);
            truncated |= push_span(
                spans,
                inner_start,
                close_u16.saturating_sub(inner_start),
                SpanKind::MdItalic,
            );
            truncated |= push_span(spans, close_u16, 1, SpanKind::MdSyntaxDim);
            i = close + 1;
            continue;
        }

        // Bare URLs: http:// or https://
        if (s[i..].starts_with("https://") || s[i..].starts_with("http://")) && i < bytes.len() {
            let mut end = i;
            while end < bytes.len() && !bytes[end].is_ascii_whitespace() && bytes[end] != b')' {
                end += 1;
            }
            let start_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, i));
            let end_u16 = line.utf16_start.saturating_add(byte_to_utf16(s, end));
            truncated |= push_span(
                spans,
                start_u16,
                end_u16.saturating_sub(start_u16),
                SpanKind::MdLink,
            );
            i = end;
            continue;
        }

        i += s[i..].chars().next().map_or(1, char::len_utf8);
    }

    truncated
}

/// Scan lines for Markdown headings, blockquotes, fenced code, inline markup, and checkboxes.
pub fn scan_markdown(lines: &[LineSlice<'_>]) -> (Vec<HighlightSpan>, Vec<CheckboxToken>, bool) {
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();
    let mut truncated = false;
    let mut in_code_fence = false;

    for line in lines {
        let s = line.content;
        let trimmed = s.trim_start();

        if trimmed.starts_with("```") {
            in_code_fence = !in_code_fence;
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::MdSyntaxDim,
            );
            continue;
        }

        if in_code_fence {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::MdCodeBlock,
            );
            continue;
        }

        // Headings: # .. ###### followed by space
        let hashes = s.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hashes) && s.as_bytes().get(hashes) == Some(&b' ') {
            let kind = match hashes {
                1 => SpanKind::MdHeading1,
                2 => SpanKind::MdHeading2,
                3 => SpanKind::MdHeading3,
                4 => SpanKind::MdHeading4,
                5 => SpanKind::MdHeading5,
                _ => SpanKind::MdHeading6,
            };
            let prefix_u16 = (hashes + 1) as u32;
            truncated |= push_span(&mut spans, line.utf16_start, prefix_u16, SpanKind::MdSyntaxDim);
            truncated |= push_span(
                &mut spans,
                line.utf16_start.saturating_add(prefix_u16),
                line.content_utf16_len.saturating_sub(prefix_u16),
                kind,
            );
            continue;
        }

        // Blockquote: > ...
        if trimmed.starts_with("> ") || trimmed == ">" {
            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                line.content_utf16_len,
                SpanKind::MdBlockquote,
            );
        }

        // Checkbox: - [ ] / - [x] / - [X] / * [ ] / + [ ]
        let indent_bytes = s.len().saturating_sub(trimmed.len());
        let is_bullet = trimmed.starts_with("- ")
            || trimmed.starts_with("+ ")
            || (indent_bytes > 0 && trimmed.starts_with("* "));
        if is_bullet && trimmed.len() >= 5 {
            let box_slice = &trimmed[2..5];
            if matches!(box_slice, "[ ]" | "[x]" | "[X]") {
                let checked = box_slice != "[ ]";
                let box_u16_start = line
                    .utf16_start
                    .saturating_add(byte_to_utf16(s, indent_bytes + 2));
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
                    SpanKind::MdCheckboxChecked
                } else {
                    SpanKind::MdCheckboxUnchecked
                };
                truncated |= push_span(&mut spans, box_u16_start, 3, span_kind);
            }
        }

        truncated |= scan_inline_spans(line, &mut spans);
    }

    (spans, checkboxes, truncated)
}
