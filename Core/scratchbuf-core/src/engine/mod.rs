// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

//! Safe, bounded pure-Rust analysis engine (`#![forbid(unsafe_code)]`).

#![forbid(unsafe_code)]

pub mod markup;
pub mod math;
pub mod org;
pub mod types;

use types::{
    AnalyzeError, AnalyzeOptions, AnalyzeResponse, BufferStats, CheckboxToken, HighlightSpan,
    MAX_BUFFER_BYTES, MAX_CHECKBOXES, MAX_SPANS, split_lines_verbatim, utf16_len,
};

/// Compute buffer statistics in a single linear pass.
fn compute_stats(text: &str, line_count: usize) -> BufferStats {
    let mut words: u32 = 0;
    let mut chars: u32 = 0;
    let mut in_word = false;

    for ch in text.chars() {
        chars = chars.saturating_add(1);
        if ch.is_whitespace() {
            in_word = false;
        } else if !in_word {
            in_word = true;
            words = words.saturating_add(1);
        }
    }

    BufferStats {
        lines: line_count as u32,
        words,
        chars,
        utf16_len: utf16_len(text),
        utf8_bytes: text.len() as u32,
    }
}

/// Analyze a scratch buffer according to `options`.
pub fn analyze(text: &str, options: &AnalyzeOptions) -> AnalyzeResponse {
    if text.len() > MAX_BUFFER_BYTES {
        let stats = BufferStats {
            lines: 0,
            words: 0,
            chars: 0,
            utf16_len: utf16_len(text),
            utf8_bytes: text.len() as u32,
        };
        let mut resp = AnalyzeResponse::with_error(
            AnalyzeError::new(
                "buffer_limit_exceeded",
                "Buffer exceeds the 1 MiB maximum analysis size",
            ),
            stats,
        );
        resp.truncated = true;
        return resp;
    }

    let (lines, lines_truncated) = split_lines_verbatim(text);
    let stats = compute_stats(text, lines.len());
    let mut response = AnalyzeResponse::empty(stats);
    response.truncated = lines_truncated;

    if options.ghost_math_enabled {
        let (ghosts, math_trunc) = math::evaluate_lines(&lines, options.thousands_sep);
        response.ghosts = ghosts;
        response.truncated |= math_trunc;
    }

    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();

    // Formatting modes are strictly mutually exclusive: Org-Mode, Markdown, or None (plain text).
    if options.org_mode_enabled {
        let (org_headings, org_spans, org_boxes, org_trunc) = org::scan_org(&lines);
        response.org_headings = org_headings;
        spans.extend(org_spans);
        checkboxes.extend(org_boxes);
        response.truncated |= org_trunc;
    } else if options.markdown_enabled {
        let (md_spans, md_boxes, md_trunc) = markup::scan_markdown(&lines);
        spans.extend(md_spans);
        checkboxes.extend(md_boxes);
        response.truncated |= md_trunc;
    }

    // Sort deterministically and deduplicate checkboxes at identical (line, utf16_start)
    spans.sort_by(|a, b| {
        a.utf16_start
            .cmp(&b.utf16_start)
            .then_with(|| b.utf16_len.cmp(&a.utf16_len))
    });
    if spans.len() > MAX_SPANS {
        spans.truncate(MAX_SPANS);
        response.truncated = true;
    }
    response.spans = spans;

    checkboxes.sort_by(|a, b| {
        a.line
            .cmp(&b.line)
            .then_with(|| a.utf16_start.cmp(&b.utf16_start))
    });
    checkboxes.dedup_by(|a, b| a.line == b.line && a.utf16_start == b.utf16_start);
    if checkboxes.len() > MAX_CHECKBOXES {
        checkboxes.truncate(MAX_CHECKBOXES);
        response.truncated = true;
    }
    response.checkboxes = checkboxes;

    response
}

#[cfg(test)]
mod tests {
    use super::*;
    use types::{CheckboxSource, GhostKind, OrgTodoState, SpanKind, ThousandsSep};

    #[test]
    fn arithmetic_pemdas_and_exact_integers() {
        let opts = AnalyzeOptions::default();
        let resp = analyze("5+5=\n2 * (3 + 4)=\n1,250 + 350=\n", &opts);
        assert!(resp.error.is_none());
        assert_eq!(resp.ghosts.len(), 3);
        assert_eq!(resp.ghosts[0].formatted_result, "10");
        assert!(!resp.ghosts[0].is_approximate);
        assert_eq!(resp.ghosts[1].formatted_result, "14");
        assert_eq!(resp.ghosts[2].formatted_result, "1600");
    }

    #[test]
    fn natural_percentages_and_first_class_percent_variable() {
        let opts = AnalyzeOptions::default();
        let input = "200 + 15%=\n200 - 20%=\n15% of 80=\ntax = 8.25%\n100 + tax=\n100 * tax=\n";
        let resp = analyze(input, &opts);
        assert_eq!(resp.ghosts.len(), 5);
        assert_eq!(resp.ghosts[0].formatted_result, "230");
        assert_eq!(resp.ghosts[1].formatted_result, "160");
        assert_eq!(resp.ghosts[2].formatted_result, "12");
        assert_eq!(resp.ghosts[3].formatted_result, "108.25");
        assert_eq!(resp.ghosts[4].formatted_result, "8.25");
    }

    #[test]
    fn simple_variables_and_thousands_formatting() {
        let opts = AnalyzeOptions {
            thousands_sep: ThousandsSep::Comma,
            ..AnalyzeOptions::default()
        };
        let resp = analyze("rent = 1850\nrent + 240 + 85=\nrent * 12=\n", &opts);
        assert_eq!(resp.ghosts.len(), 2);
        assert_eq!(resp.ghosts[0].formatted_result, "2,175");
        assert_eq!(resp.ghosts[1].formatted_result, "22,200");
    }

    #[test]
    fn everyday_unit_and_offline_currency_conversions() {
        let opts = AnalyzeOptions::default();
        let input = "60 mph to km/h=\n72 F to C=\n10 km to mi=\n12 lb to kg=\n100 USD to EUR=\n";
        let resp = analyze(input, &opts);
        assert_eq!(resp.ghosts.len(), 5);
        assert_eq!(resp.ghosts[0].unit.as_deref(), Some("km/h"));
        assert!(resp.ghosts[0].formatted_result.contains("96.56"));
        assert!(resp.ghosts[0].is_approximate);
        assert_eq!(resp.ghosts[1].unit.as_deref(), Some("°C"));
        assert!(resp.ghosts[1].formatted_result.contains("22.22"));
        assert_eq!(resp.ghosts[2].unit.as_deref(), Some("mi"));
        assert_eq!(resp.ghosts[3].unit.as_deref(), Some("kg"));
        assert_eq!(resp.ghosts[4].kind, GhostKind::CurrencyConversion);
        assert_eq!(resp.ghosts[4].unit.as_deref(), Some("EUR"));
        assert!(resp.ghosts[4].is_approximate);
    }

    #[test]
    fn prose_false_positive_guards() {
        let opts = AnalyzeOptions::default();
        let input = "\
https://site.com/?id=5&x=2=
foo = bar
Dinner 12-4=
Total: 200 + 15%=
2026-12-19: 5+5=
";
        let resp = analyze(input, &opts);
        assert_eq!(resp.ghosts.len(), 2);
        assert_eq!(resp.ghosts[0].line, 3);
        assert_eq!(resp.ghosts[0].formatted_result, "230");
        assert_eq!(resp.ghosts[1].line, 4);
        assert_eq!(resp.ghosts[1].formatted_result, "10");
    }

    #[test]
    fn utf16_emoji_ghost_offset_and_crlf() {
        let opts = AnalyzeOptions::default();
        let input = "🔥 5+5=  \r\n1+2=";
        let resp = analyze(input, &opts);
        assert_eq!(resp.stats.utf16_len, input.encode_utf16().count() as u32);
        assert_eq!(resp.ghosts.len(), 2);
        // "🔥" = 2 UTF-16 units, " " = 1, "5+5=" = 4 -> index after '=' is 7
        assert_eq!(resp.ghosts[0].utf16_offset, 7);
        assert_eq!(resp.ghosts[0].utf16_replace_len, 2);
        assert_eq!(resp.ghosts[0].formatted_result, "10");
        // Line 0 length = 2 + 1 + 4 + 2 + 2 (\r\n) = 11; "1+2=" = 4 -> offset 15
        assert_eq!(resp.ghosts[1].utf16_offset, 15);
        assert_eq!(resp.ghosts[1].formatted_result, "3");
    }

    #[test]
    fn markdown_default_on_and_toggle_off() {
        let text = "# Title\n- [ ] task **bold** `code`\n- [x] done\n";
        let on = analyze(text, &AnalyzeOptions::default());
        assert!(on.spans.iter().any(|s| s.kind == SpanKind::MdHeading1));
        assert!(on.spans.iter().any(|s| s.kind == SpanKind::MdBold));
        assert!(on.spans.iter().any(|s| s.kind == SpanKind::MdCodeInline));
        assert_eq!(on.checkboxes.len(), 2);
        assert!(!on.checkboxes[0].checked);
        assert!(on.checkboxes[1].checked);
        assert_eq!(on.checkboxes[0].source, CheckboxSource::Markdown);
        assert_eq!(on.org_headings.len(), 0);

        let off = analyze(
            text,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: false,
                ..AnalyzeOptions::default()
            },
        );
        assert_eq!(off.spans.len(), 0);
        assert_eq!(off.checkboxes.len(), 0);
    }

    #[test]
    fn org_mode_default_off_and_heading_tree_when_on() {
        let text = "* Top\nbody\n** TO\u{0044}O Child A\n- [ ] step 1\n** DONE Child B\n* Second\n";
        let off = analyze(text, &AnalyzeOptions::default());
        assert_eq!(off.org_headings.len(), 0);

        let on = analyze(
            text,
            &AnalyzeOptions {
                org_mode_enabled: true,
                ..AnalyzeOptions::default()
            },
        );
        assert_eq!(on.org_headings.len(), 4);
        assert_eq!(on.org_headings[0].level, 1);
        assert_eq!(on.org_headings[0].subtree_end_line, 4);
        assert_eq!(on.org_headings[0].direct_children_lines, vec![2, 4]);
        assert_eq!(on.org_headings[0].child_count, 2);
        assert_eq!(on.org_headings[1].todo_state, Some(OrgTodoState::Todo));
        assert_eq!(on.org_headings[2].todo_state, Some(OrgTodoState::Done));
        assert_eq!(on.org_headings[3].line, 5);
        assert_eq!(on.org_headings[0].heading_fingerprint.len(), 16);
    }

    #[test]
    fn multibyte_bullets_and_extreme_numbers_never_panic_or_truncate() {
        let bullet_text = "- 🔥\n- aéb\n* [ ] ok\n";
        let resp_md = analyze(bullet_text, &AnalyzeOptions::default());
        assert_eq!(resp_md.error, None);
        let resp_org = analyze(
            bullet_text,
            &AnalyzeOptions {
                org_mode_enabled: true,
                ..AnalyzeOptions::default()
            },
        );
        assert_eq!(resp_org.error, None);

        let math_text = "10^200=\n0 * -5=\n";
        let resp_math = analyze(math_text, &AnalyzeOptions::default());
        assert_eq!(resp_math.ghosts.len(), 2);
        assert_eq!(resp_math.ghosts[0].formatted_result, "1e200");
        assert_eq!(resp_math.ghosts[1].formatted_result, "0");
        assert!(resp_math.ghosts[1].numeric_value.is_sign_positive());
    }

    #[test]
    fn org_and_markdown_modes_are_mutually_exclusive() {
        let text = "* Ship *scratch* v1.0\n# Not a markdown heading\n";
        let org_resp = analyze(
            text,
            &AnalyzeOptions {
                markdown_enabled: true,
                org_mode_enabled: true,
                ..AnalyzeOptions::default()
            },
        );
        assert_eq!(org_resp.org_headings.len(), 1);
        assert!(!org_resp.spans.iter().any(|s| s.kind == SpanKind::MdItalic));
        assert!(!org_resp.spans.iter().any(|s| s.kind == SpanKind::MdHeading1));
    }
}
