// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Safe, bounded pure-Rust analysis engine (`#![forbid(unsafe_code)]`).

#![forbid(unsafe_code)]

pub mod markup;
pub mod math;
pub mod org;
pub mod types;

use types::{
    AnalyzeError, AnalyzeOptions, AnalyzeResponse, BufferStats, CheckboxToken, HighlightSpan,
    LineSlice, MAX_BUFFER_BYTES, MAX_CHECKBOXES, MAX_SPANS, SpanKind, scan_bare_attachment_end,
    split_lines_verbatim, utf16_len,
};

/// Lightweight plain-text scan for bare `attachments/<name>` (and `file:attachments/<name>`)
/// links when both Org-Mode and Markdown formatting are disabled.
fn scan_plain_text_attachments(lines: &[LineSlice<'_>]) -> (Vec<HighlightSpan>, bool) {
    let mut spans = Vec::new();
    let mut truncated = false;

    for line in lines {
        let s = line.content;
        let bytes = s.as_bytes();
        let mut i = 0usize;
        let mut u16_cur = line.utf16_start;

        while i < bytes.len() {
            if let Some(end) = scan_bare_attachment_end(s, i) {
                let raw = &s[i..end];
                let target = raw.strip_prefix("file:").unwrap_or(raw).to_string();
                let link_u16 = utf16_len(raw);
                if spans.len() >= MAX_SPANS {
                    truncated = true;
                    return (spans, truncated);
                }
                spans.push(HighlightSpan {
                    utf16_start: u16_cur,
                    utf16_len: link_u16,
                    kind: SpanKind::MdLink,
                    target_url: Some(target),
                });
                u16_cur = u16_cur.saturating_add(link_u16);
                i = end;
                continue;
            }
            let ch = s[i..].chars().next().unwrap_or(' ');
            u16_cur = u16_cur.saturating_add(ch.len_utf16() as u32);
            i += ch.len_utf8();
        }
    }

    (spans, truncated)
}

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
    }
}

/// Analyze a scratch buffer according to `options`.
pub fn analyze(text: &str, options: &AnalyzeOptions) -> AnalyzeResponse {
    // Reject oversized buffers immediately BEFORE scanning UTF-16 length.
    if text.len() > MAX_BUFFER_BYTES {
        let mut resp = AnalyzeResponse::with_error(
            AnalyzeError::new(
                "buffer_limit_exceeded",
                "Buffer exceeds the 1 MiB maximum analysis size",
            ),
            BufferStats::default(),
        );
        resp.truncated = true;
        return resp;
    }

    let (lines, lines_truncated) = split_lines_verbatim(text);
    let stats = compute_stats(text, lines.len());
    let mut response = AnalyzeResponse::empty(stats);
    response.truncated = lines_truncated;

    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();

    if options.ghost_math_enabled {
        let (ghosts, math_spans, math_trunc) =
            math::evaluate_lines(&lines, options.org_mode_enabled);
        response.ghosts = ghosts;
        spans.extend(math_spans);
        response.truncated |= math_trunc;
    }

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
    } else {
        let (plain_spans, plain_trunc) = scan_plain_text_attachments(&lines);
        spans.extend(plain_spans);
        response.truncated |= plain_trunc;
    }

    // Sort deterministically (outer spans before inner spans at identical start)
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
    use types::{CheckboxSource, GhostKind, SpanKind};

    #[test]
    fn arithmetic_pemdas_and_default_comma_grouping() {
        let opts = AnalyzeOptions::default();
        let resp = analyze("5+5=\n2 * (3 + 4)=\n1,250 + 350=\n", &opts);
        assert!(resp.error.is_none());
        assert_eq!(resp.ghosts.len(), 3);
        assert_eq!(resp.ghosts[0].formatted_result, "10");
        assert!(!resp.ghosts[0].is_approximate);
        assert_eq!(resp.ghosts[1].formatted_result, "14");
        assert_eq!(resp.ghosts[2].formatted_result, "1,600");
    }

    #[test]
    fn list_prefix_stripping_and_comma_validation_and_unary_power() {
        let opts = AnalyzeOptions::default();
        let input = "\
- 45 + 18=
+ 10 + 5=
* 8 * 7=
- [ ] 12 + 8=
- [x] 100 - 25=
1. 30 + 12=
-5 + 10=
1,5 + 2,500=
-2^2=
(-2)^2=
";
        let resp = analyze(input, &opts);
        let results: Vec<(u32, &str)> = resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(
            results,
            vec![
                (0, "63"),
                (1, "15"),
                (2, "56"),
                (3, "20"),
                (4, "75"),
                (5, "42"),
                (6, "5"),
                // line 7 (`1,5 + 2,500=`) MUST NOT fire
                (8, "-4"),
                (9, "4"),
            ]
        );
    }

    #[test]
    fn natural_percentages_and_of_guard() {
        let opts = AnalyzeOptions::default();
        let input = "\
200 + 15%=
200 - 20%=
15% of 80=
10% + 20%=
tax = 8.25%
tax=
100 + tax=
100 * tax=
2 of 3=
";
        let resp = analyze(input, &opts);
        let results: Vec<(u32, &str)> = resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(
            results,
            vec![
                (0, "230"),
                (1, "160"),
                (2, "12"),
                (3, "30%"),
                (5, "8.25%"),
                (6, "108.25"),
                (7, "8.25"),
                // line 8 (`2 of 3=`) MUST NOT misfire
            ]
        );
        // `tax = 8.25%` emits a math_assignment span
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MathAssignment));
    }

    #[test]
    fn currency_suffixes_unicode_ops_implicit_mul_and_functions() {
        let opts = AnalyzeOptions::default();
        let input = "\
$45 + $18=
budget = $1,200
budget - $350=
€20 + €5=
£10 * 3=
¥500 * 2=
150k / 12=
2.5M / 5=
6 × 7=
84 ÷ 4=
10 − 3=
2(3+4)=
sqrt(144)=
round(3.7)=
abs(-42)=
";
        let resp = analyze(input, &opts);
        let results: Vec<&str> = resp
            .ghosts
            .iter()
            .map(|g| g.formatted_result.as_str())
            .collect();
        assert_eq!(
            results,
            vec![
                "$63",
                "$850",
                "€25",
                "£30",
                "¥1,000",
                "12,500",
                "500,000",
                "42",
                "21",
                "7",
                "14",
                "12",
                "4",
                "42",
            ]
        );
    }

    #[test]
    fn assign_and_eval_and_ans_prev_chaining() {
        let opts = AnalyzeOptions::default();
        let input = "\
total = 45 + 18=
total * 2=
ans + 10=
prev / 2=
10 + 5 = 15
ans * 3=
";
        let resp = analyze(input, &opts);
        let results: Vec<&str> = resp
            .ghosts
            .iter()
            .map(|g| g.formatted_result.as_str())
            .collect();
        assert_eq!(results, vec!["63", "126", "136", "68", "45"]);
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MathAssignment));
    }

    #[test]
    fn vertical_sum_total_avg_with_shared_currency_and_barriers() {
        let opts = AnalyzeOptions::default();
        let input = "\
# Groceries
- coffee $5.50
- lunch $14.50
rent: $1,850
sum=

10
20
45 + 18 = 63
avg=
";
        let resp = analyze(input, &opts);
        assert_eq!(resp.ghosts.len(), 2);
        assert_eq!(resp.ghosts[0].line, 4);
        assert_eq!(resp.ghosts[0].formatted_result, "$1,870");
        assert_eq!(resp.ghosts[1].line, 9);
        assert_eq!(resp.ghosts[1].formatted_result, "31");
    }

    #[test]
    fn everyday_units_attached_duration_data_cooking_and_precision() {
        let opts = AnalyzeOptions::default();
        let input = "\
60mph to km/h=
72F to C=
1 km to m=
1 mm to m=
-1 g to kg=
1 GB to MB=
1 tbsp to tsp=
1 cup to fl oz=
90 min to hr=
1h 30m + 45m=
2h 15m - 45m=
1h 30m to min=
100 USD to EUR=
60 fpm to mph=
10 kt to mph=
";
        let resp = analyze(input, &opts);
        let results: Vec<(u32, &str, bool)> = resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str(), g.is_approximate))
            .collect();
        assert_eq!(
            results,
            vec![
                (0, "96.56 km/h", true),
                (1, "22.22 °C", true),
                (2, "1,000 m", false),
                (3, "0.001 m", false),
                (4, "-0.001 kg", false),
                (5, "1,024 MB", false),
                (6, "3 tsp", false),
                (7, "8 fl oz", false),
                (8, "1.5 hr", false),
                (9, "2h 15m", false),
                (10, "1h 30m", false),
                (11, "90 min", false),
                // lines 12..14: USD/EUR, fpm, kt are cut and must NOT produce ghosts
            ]
        );
        assert_eq!(resp.ghosts[0].kind, GhostKind::UnitConversion);
    }

    #[test]
    fn code_blocks_are_skipped_by_math_evaluator() {
        let opts = AnalyzeOptions::default();
        let input = "\
```rust
secret = 999
1 + 1=
```
~~~
2 + 2=
~~~
#+BEGIN_SRC python
x = 42
3 + 3=
#+END_SRC
secret=
4 + 4=
";
        let resp = analyze(input, &opts);
        assert_eq!(resp.ghosts.len(), 1);
        assert_eq!(resp.ghosts[0].formatted_result, "8");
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
        assert_eq!(resp.ghosts[0].utf16_offset, 7);
        assert_eq!(resp.ghosts[0].utf16_replace_len, 2);
        assert_eq!(resp.ghosts[0].formatted_result, "10");
        assert_eq!(resp.ghosts[1].utf16_offset, 15);
        assert_eq!(resp.ghosts[1].formatted_result, "3");
    }

    #[test]
    fn markdown_fixes_and_rich_spans() {
        let text = "\
# **Bold** https://example.com
2*3 + 4*5=
*a **b** c*
* [ ] top level task
- [x] done _italic_ __bold__ ~~strike~~ ``a ` b``
[Rust](https://rust-lang.org) and (https://en.wikipedia.org/wiki/Rust_(programming_language).)
---
~~~~
```
still inside tilde fence
~~~~
";
        let resp = analyze(text, &AnalyzeOptions::default());
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdHeading1));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdRule));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdStrike));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdBullet));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdCodeInline));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdCodeBlock));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdCheckboxOpen));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdCheckboxDone));

        // Top-level `* [ ]` produces a checkbox
        assert_eq!(resp.checkboxes.len(), 2);
        assert!(!resp.checkboxes[0].checked);
        assert!(resp.checkboxes[1].checked);
        assert_eq!(resp.checkboxes[0].source, CheckboxSource::Markdown);

        // `2*3 + 4*5=` MUST NOT produce MdItalic on line 1
        let line1_start = " # **Bold** https://example.com".len() as u32;
        let line1_end = line1_start + "2*3 + 4*5=".len() as u32;
        assert!(!resp.spans.iter().any(|s| {
            s.kind == SpanKind::MdItalic
                && s.utf16_start >= line1_start
                && s.utf16_start < line1_end
        }));

        // `*a **b** c*` emits both outer MdItalic and nested MdBold
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdItalic));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdBold));

        // Links carry exact target_url
        let urls: Vec<&str> = resp
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert!(urls.contains(&"https://example.com"));
        assert!(urls.contains(&"https://rust-lang.org"));
        assert!(urls.contains(&"https://en.wikipedia.org/wiki/Rust_(programming_language)"));
    }

    #[test]
    fn span_kind_serde_names_match_pinned_contract() {
        let cases = [
            (SpanKind::MdHeading1, "\"md_heading1\""),
            (SpanKind::MdHeading2, "\"md_heading2\""),
            (SpanKind::MdHeading3, "\"md_heading3\""),
            (SpanKind::MdBold, "\"md_bold\""),
            (SpanKind::MdItalic, "\"md_italic\""),
            (SpanKind::MdStrike, "\"md_strike\""),
            (SpanKind::MdCodeInline, "\"md_code_inline\""),
            (SpanKind::MdCodeBlock, "\"md_code_block\""),
            (SpanKind::MdQuote, "\"md_quote\""),
            (SpanKind::MdLink, "\"md_link\""),
            (SpanKind::MdRule, "\"md_rule\""),
            (SpanKind::MdBullet, "\"md_bullet\""),
            (SpanKind::MdCheckboxOpen, "\"md_checkbox_open\""),
            (SpanKind::MdCheckboxDone, "\"md_checkbox_done\""),
            (SpanKind::MdDimSyntax, "\"md_dim_syntax\""),
            (SpanKind::OrgHeading1, "\"org_heading1\""),
            (SpanKind::OrgHeading2, "\"org_heading2\""),
            (SpanKind::OrgHeading3, "\"org_heading3\""),
            (SpanKind::OrgTodo, "\"org_todo\""),
            (SpanKind::OrgDone, "\"org_done\""),
            (SpanKind::OrgDimSyntax, "\"org_dim_syntax\""),
            (SpanKind::OrgBold, "\"org_bold\""),
            (SpanKind::OrgItalic, "\"org_italic\""),
            (SpanKind::OrgCode, "\"org_code\""),
            (SpanKind::OrgStrike, "\"org_strike\""),
            (SpanKind::OrgLink, "\"org_link\""),
            (SpanKind::OrgPriority, "\"org_priority\""),
            (SpanKind::OrgTag, "\"org_tag\""),
            (SpanKind::OrgTimestamp, "\"org_timestamp\""),
            (SpanKind::OrgProgress, "\"org_progress\""),
            (SpanKind::OrgBlock, "\"org_block\""),
            (SpanKind::MathAssignment, "\"math_assignment\""),
        ];
        for (kind, expected) in cases {
            assert_eq!(serde_json::to_string(&kind).expect("serialize"), expected);
        }
    }

    #[test]
    fn org_mode_deep_headings_monotonic_stack_blocks_and_inline() {
        let text = "\
* Top [1/2] :work:urgent:
:PROPERTIES:
:ID: 1234
:END:
SCHEDULED: <2026-12-21 Mon>
** TO\u{0044}O [#A] Child A *bold* /italic/ ~code~ =verb= +strike+
- [ ] step 1
- [-] partial step
- [x] step 2 [[https://orgmode.org][Org Mode]]
#+BEGIN_SRC rust
* Not a heading inside src
#+END_SRC
******** Level 8 deep heading
** DONE Child B [50%]
* Second
";
        let resp = analyze(
            text,
            &AnalyzeOptions {
                org_mode_enabled: true,
                ..AnalyzeOptions::default()
            },
        );
        // 5 headings: Top (1), Child A (2), Level 8 (8), Child B (2), Second (1)
        // `* Not a heading inside src` MUST be skipped!
        assert_eq!(resp.org_headings.len(), 5);
        assert_eq!(resp.org_headings[0].level, 1);
        assert_eq!(resp.org_headings[0].direct_children_lines, vec![5, 13]);
        assert_eq!(resp.org_headings[0].child_count, 2);
        assert_eq!(resp.org_headings[0].subtree_end_line, 13);
        assert_eq!(resp.org_headings[1].direct_children_lines, vec![12]);
        assert_eq!(resp.org_headings[2].level, 8);
        assert_eq!(resp.org_headings[4].line, 14);

        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgTag));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgPriority));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgTimestamp));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgProgress));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgBold));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgItalic));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgCode));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgStrike));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::OrgBlock));
        assert!(
            resp.spans
                .iter()
                .any(|s| s.kind == SpanKind::OrgLink
                    && s.target_url.as_deref() == Some("https://orgmode.org"))
        );
    }

    #[test]
    fn oversized_buffer_returns_error_without_scanning_utf16() {
        let huge = "a".repeat(MAX_BUFFER_BYTES + 16);
        let resp = analyze(&huge, &AnalyzeOptions::default());
        assert!(resp.truncated);
        assert_eq!(
            resp.error.as_ref().map(|e| e.code.as_str()),
            Some("buffer_limit_exceeded")
        );
        assert_eq!(resp.stats.utf16_len, 0);
    }

    #[test]
    fn old_options_json_with_thousands_sep_still_parses() {
        let old_json = r#"{"schema_version":1,"markdown_enabled":true,"org_mode_enabled":false,"ghost_math_enabled":true,"thousands_sep":"comma"}"#;
        let parsed: AnalyzeOptions = serde_json::from_str(old_json).expect("legacy options json");
        assert!(parsed.markdown_enabled);
        assert!(!parsed.org_mode_enabled);
        assert!(parsed.ghost_math_enabled);
    }

    #[test]
    fn multibyte_bullets_and_extreme_numbers_never_panic() {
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

    #[test]
    fn markdown_attachment_links_images_and_bare_paths() {
        let text = "\
[photo 14:30](attachments/2026-12-21-1430-photo.heic)
![diagram](attachments/2026-12-21-diagram.png)
See attachments/2026-12-21-photo.heic.
Also (file:attachments/2026-12-21-receipt.pdf), and `attachments/in-code.png`.
";
        let resp = analyze(text, &AnalyzeOptions::default());
        assert!(resp.error.is_none());

        let md_links: Vec<&str> = resp
            .spans
            .iter()
            .filter(|s| s.kind == SpanKind::MdLink)
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(
            md_links,
            vec![
                "attachments/2026-12-21-1430-photo.heic",
                "attachments/2026-12-21-diagram.png",
                "attachments/2026-12-21-photo.heic",
                "attachments/2026-12-21-receipt.pdf",
            ]
        );
        // `![` prefix on Markdown image syntax is dimmed with length 2
        let img_line_start = "[photo 14:30](attachments/2026-12-21-1430-photo.heic)\n".len() as u32;
        assert!(resp.spans.iter().any(|s| {
            s.kind == SpanKind::MdDimSyntax && s.utf16_start == img_line_start && s.utf16_len == 2
        }));
    }

    #[test]
    fn org_attachment_links_and_bare_paths_never_trigger_italic() {
        let text = "\
[[file:attachments/2026-12-21-invoice.pdf][invoice.pdf]]
[[file:attachments/2026-12-21-notes.pdf]]
Compare attachments/2026-12-21-photo.heic. and file:attachments/2026-12-21-second.png;
";
        let resp = analyze(
            text,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: true,
            },
        );
        assert!(resp.error.is_none());
        assert!(
            !resp.spans.iter().any(|s| s.kind == SpanKind::OrgItalic),
            "bare attachment slashes must never trigger Org /italic/"
        );

        let org_links: Vec<&str> = resp
            .spans
            .iter()
            .filter(|s| s.kind == SpanKind::OrgLink)
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(
            org_links,
            vec![
                "file:attachments/2026-12-21-invoice.pdf",
                "file:attachments/2026-12-21-notes.pdf",
                "attachments/2026-12-21-photo.heic",
                "attachments/2026-12-21-second.png",
            ]
        );
    }

    #[test]
    fn plain_text_mode_detects_bare_attachments_and_trims_punctuation() {
        let text = "\
📷 See attachments/2026-12-21-photo.heic.
Check (attachments/2026-12-21-doc.pdf), [file:attachments/2026-12-21-scan.jpg]: done!
Not a match: https://example.com/attachments/remote.png or myattachments/foo.png
";
        let resp = analyze(
            text,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: false,
                ghost_math_enabled: false,
            },
        );
        assert!(resp.error.is_none());

        let links: Vec<(u32, u32, &str)> = resp
            .spans
            .iter()
            .filter(|s| s.kind == SpanKind::MdLink)
            .filter_map(|s| Some((s.utf16_start, s.utf16_len, s.target_url.as_deref()?)))
            .collect();
        assert_eq!(
            links,
            vec![
                // `📷 ` is 3 UTF-16 code units + `See ` (4) = 7
                (7, 33, "attachments/2026-12-21-photo.heic"),
                (
                    "📷 See attachments/2026-12-21-photo.heic.\nCheck (".encode_utf16().count()
                        as u32,
                    30,
                    "attachments/2026-12-21-doc.pdf",
                ),
                (
                    "📷 See attachments/2026-12-21-photo.heic.\nCheck (attachments/2026-12-21-doc.pdf), ["
                        .encode_utf16()
                        .count() as u32,
                    36,
                    "attachments/2026-12-21-scan.jpg",
                ),
            ]
        );
    }

    #[test]
    fn bare_attachment_scanner_rejects_traversal_and_unsafe_paths() {
        let invalid_cases = [
            "attachments/../secret",
            "attachments/a/b.png",
            "attachments/a\\b.png",
            "attachments/.hidden",
            "attachments/..foo.png",
            "attachments/foo..bar.png",
            "attachments/..",
            "attachments/",
            "file:attachments/../secret",
            "file:attachments/a/b.png",
            "foo/attachments/ok.png",
            "https://example.com/attachments/ok.png",
        ];

        for mode in [
            AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: false,
                ghost_math_enabled: false,
            },
            AnalyzeOptions {
                markdown_enabled: true,
                org_mode_enabled: false,
                ghost_math_enabled: false,
            },
            AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        ] {
            for sample in invalid_cases {
                let resp = analyze(sample, &mode);
                let has_attachment_link = resp.spans.iter().any(|s| {
                    s.target_url
                        .as_deref()
                        .is_some_and(|u| u.starts_with("attachments/") || u.starts_with("file:attachments/"))
                });
                assert!(
                    !has_attachment_link,
                    "unsafe path `{sample}` must be rejected (mode md={} org={})",
                    mode.markdown_enabled, mode.org_mode_enabled
                );
            }
        }

        // Bounded length check: 256 bytes allowed, 257 bytes rejected
        let max_valid = format!("attachments/{}", "a".repeat(256));
        assert_eq!(scan_bare_attachment_end(&max_valid, 0), Some(max_valid.len()));
        let too_long = format!("attachments/{}", "a".repeat(257));
        assert_eq!(scan_bare_attachment_end(&too_long, 0), None);
    }
}
