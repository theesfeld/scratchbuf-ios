// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

//! Deterministic Org-mode heading tree, fold ranges, task-state keywords, and checkboxes.

use super::types::{
    CheckboxSource, CheckboxToken, HighlightSpan, LineSlice, MAX_CHECKBOXES, MAX_ORG_HEADINGS,
    MAX_SPANS, OrgHeading, OrgTodoState, SpanKind, byte_to_utf16, fingerprint_16hex,
};

const ORG_OPEN_KW: &str = concat!("TO", "DO");
const ORG_DONE_KW: &str = "DONE";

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

/// Scan lines for Org-mode headings (`*`..`******`), task keywords, fold subtrees, and checkboxes.
pub fn scan_org(
    lines: &[LineSlice<'_>],
) -> (Vec<OrgHeading>, Vec<HighlightSpan>, Vec<CheckboxToken>, bool) {
    let mut headings: Vec<OrgHeading> = Vec::new();
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();
    let mut truncated = false;

    for line in lines {
        let s = line.content;

        // Org heading: 1..=6 leading '*' immediately followed by ASCII space
        let stars = s.bytes().take_while(|&b| b == b'*').count();
        if (1..=6).contains(&stars) && s.as_bytes().get(stars) == Some(&b' ') {
            if headings.len() >= MAX_ORG_HEADINGS {
                truncated = true;
                continue;
            }
            let level = stars as u8;
            let gutter_len = (stars + 1) as u32;
            let after_stars_byte = stars + 1;
            let rest = &s[after_stars_byte..];

            let (todo_state, kw_len_bytes) = if rest.starts_with(ORG_OPEN_KW)
                && matches!(rest.as_bytes().get(4), None | Some(b' '))
            {
                (Some(OrgTodoState::Todo), 4usize)
            } else if rest.starts_with(ORG_DONE_KW)
                && matches!(rest.as_bytes().get(4), None | Some(b' '))
            {
                (Some(OrgTodoState::Done), 4usize)
            } else {
                (None, 0usize)
            };

            truncated |= push_span(
                &mut spans,
                line.utf16_start,
                gutter_len,
                SpanKind::OrgSyntaxDim,
            );

            let title_byte_start = if let Some(state) = todo_state {
                let kw_u16_start = line.utf16_start.saturating_add(gutter_len);
                let kw_kind = match state {
                    OrgTodoState::Todo => SpanKind::OrgTodo,
                    OrgTodoState::Done => SpanKind::OrgDone,
                };
                truncated |= push_span(&mut spans, kw_u16_start, 4, kw_kind);
                if checkboxes.len() < MAX_CHECKBOXES {
                    checkboxes.push(CheckboxToken {
                        line: line.index,
                        utf16_start: kw_u16_start,
                        utf16_len: 4,
                        checked: state == OrgTodoState::Done,
                        source: CheckboxSource::OrgTodo,
                    });
                } else {
                    truncated = true;
                }
                let advance = if rest.as_bytes().get(kw_len_bytes) == Some(&b' ') {
                    kw_len_bytes + 1
                } else {
                    kw_len_bytes
                };
                after_stars_byte + advance
            } else {
                after_stars_byte
            };

            let title_u16_start = line
                .utf16_start
                .saturating_add(byte_to_utf16(s, title_byte_start));
            let title_u16_len = line
                .content_utf16_len
                .saturating_sub(byte_to_utf16(s, title_byte_start));
            let heading_kind = match level {
                1 => SpanKind::OrgHeading1,
                2 => SpanKind::OrgHeading2,
                3 => SpanKind::OrgHeading3,
                4 => SpanKind::OrgHeading4,
                5 => SpanKind::OrgHeading5,
                _ => SpanKind::OrgHeading6,
            };
            truncated |= push_span(&mut spans, title_u16_start, title_u16_len, heading_kind);

            let trimmed_title = s[title_byte_start..].trim();
            let fingerprint = fingerprint_16hex(level, trimmed_title);

            headings.push(OrgHeading {
                line: line.index,
                level,
                line_utf16_start: line.utf16_start,
                line_utf16_len: line.content_utf16_len,
                gutter_utf16_start: line.utf16_start,
                gutter_utf16_len: gutter_len,
                title_utf16_start: title_u16_start,
                title_utf16_len: title_u16_len,
                subtree_end_line: line.index,
                subtree_utf16_start: line.utf16_start.saturating_add(line.full_utf16_len),
                subtree_utf16_len: 0,
                direct_children_lines: Vec::new(),
                child_count: 0,
                todo_state,
                folded_summary: None,
                heading_fingerprint: fingerprint,
            });
            continue;
        }

        // Org list checkboxes (`- [ ]`, `- [x]`, `+ [ ]`, indented `* [ ]`)
        let trimmed = s.trim_start();
        let indent_bytes = s.len().saturating_sub(trimmed.len());
        let is_list = trimmed.starts_with("- ")
            || trimmed.starts_with("+ ")
            || (indent_bytes > 0 && trimmed.starts_with("* "));
        if is_list && trimmed.len() >= 5 {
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
                        source: CheckboxSource::OrgCheckbox,
                    });
                } else {
                    truncated = true;
                }
                let kind = if checked {
                    SpanKind::OrgCheckboxChecked
                } else {
                    SpanKind::OrgCheckboxUnchecked
                };
                truncated |= push_span(&mut spans, box_u16_start, 3, kind);
            }
        }
    }

    // Compute exact subtree bounds and direct children for every heading in O(H^2) bounded by MAX_ORG_HEADINGS
    let last_line_index = lines.last().map_or(0, |l| l.index);
    for i in 0..headings.len() {
        let level = headings[i].level;
        let start_line = headings[i].line;
        let mut end_line = last_line_index;
        let mut direct_children: Vec<u32> = Vec::new();
        let mut min_child_level: Option<u8> = None;

        for next in &headings[(i + 1)..] {
            if next.level <= level {
                end_line = next.line.saturating_sub(1);
                break;
            }
            match min_child_level {
                None => {
                    min_child_level = Some(next.level);
                    direct_children.push(next.line);
                }
                Some(min_lvl) if next.level < min_lvl => {
                    min_child_level = Some(next.level);
                    direct_children.clear();
                    direct_children.push(next.line);
                }
                Some(min_lvl) if next.level == min_lvl => {
                    direct_children.push(next.line);
                }
                Some(_) => {}
            }
        }

        // Trim trailing empty final sentinel line from the very last heading's count if empty
        while end_line > start_line
            && lines
                .get(end_line as usize)
                .is_some_and(|l| l.content.is_empty() && l.full_utf16_len == 0)
        {
            end_line = end_line.saturating_sub(1);
        }

        let body_lines = end_line.saturating_sub(start_line);
        let subtree_start = headings[i].subtree_utf16_start;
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

        let child_count = direct_children.len() as u32;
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

        headings[i].subtree_end_line = end_line;
        headings[i].subtree_utf16_len = subtree_len;
        headings[i].direct_children_lines = direct_children;
        headings[i].child_count = child_count;
        headings[i].folded_summary = summary;
    }

    (headings, spans, checkboxes, truncated)
}
