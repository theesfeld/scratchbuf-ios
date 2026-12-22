// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Safe, bounded pure-Rust analysis engine (`#![forbid(unsafe_code)]`).

#![forbid(unsafe_code)]

pub mod common;
pub mod markup;
pub mod math;
pub mod org;
pub mod types;
pub mod wire;

use math::MarkupMode;
use types::{
    AnalyzeError, AnalyzeOptions, AnalyzeResponse, BufferStats, CheckboxToken, HighlightSpan,
    LineSlice, MAX_BUFFER_BYTES, MAX_CHECKBOXES, MAX_SPANS, SpanKind, scan_bare_attachment_end,
    split_lines_and_stats, utf16_len,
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
            let b = bytes[i];
            if matches!(b, b'a' | b'f')
                && let Some(end) = scan_bare_attachment_end(s, i)
            {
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

    (spans, truncated)
}

/// Analyze a scratch buffer according to `options`.
pub fn analyze(text: &str, options: &AnalyzeOptions) -> AnalyzeResponse {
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

    let (lines, stats, lines_truncated) = split_lines_and_stats(text);
    let mut response = AnalyzeResponse::empty(stats);
    response.truncated = lines_truncated;

    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut checkboxes: Vec<CheckboxToken> = Vec::new();

    let mode = if options.org_mode_enabled {
        MarkupMode::Org
    } else if options.markdown_enabled {
        MarkupMode::Markdown
    } else {
        MarkupMode::Plain
    };

    let mut math_ghost_lines: Vec<u32> = Vec::new();
    if options.ghost_math_enabled {
        let (ghosts, math_spans, math_trunc) = math::evaluate_lines(&lines, mode);
        if mode == MarkupMode::Org {
            math_ghost_lines = ghosts.iter().map(|g| g.line).collect();
        }
        response.ghosts = ghosts;
        spans = math_spans;
        response.truncated |= math_trunc;
    }

    // Formatting modes are strictly mutually exclusive: Org-Mode, Markdown, or Plain text.
    match mode {
        MarkupMode::Org => {
            let (org_headings, org_spans, org_boxes, org_trunc) =
                org::scan_org(&lines, &math_ghost_lines);
            response.headings = org_headings;
            if spans.is_empty() {
                spans = org_spans;
            } else {
                spans.extend(org_spans);
            }
            checkboxes = org_boxes;
            response.truncated |= org_trunc;
        }
        MarkupMode::Markdown => {
            let (md_headings, md_spans, md_boxes, md_trunc) = markup::scan_markdown(&lines);
            response.headings = md_headings;
            if spans.is_empty() {
                spans = md_spans;
            } else {
                spans.extend(md_spans);
            }
            checkboxes = md_boxes;
            response.truncated |= md_trunc;
        }
        MarkupMode::Plain => {
            let (plain_spans, plain_trunc) = scan_plain_text_attachments(&lines);
            if spans.is_empty() {
                spans = plain_spans;
            } else {
                spans.extend(plain_spans);
            }
            response.truncated |= plain_trunc;
        }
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
    use std::fmt::Write as _;
    use std::time::Instant;

    use super::*;
    use types::{
        HeadingKind, MAX_ATTACHMENT_FILENAME_BYTES, MAX_LINES, MAX_ORG_HEADINGS, OPT_MARKDOWN,
        OPT_MATH, OPT_ORG, SpanKind, split_lines_verbatim,
    };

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
    fn list_prefix_stripping_comma_validation_and_unary_power() {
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
            ]
        );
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
$10/3=
$5/2=
$1/1000=
";
        let resp = analyze(input, &opts);
        let results: Vec<(&str, bool)> = resp
            .ghosts
            .iter()
            .map(|g| (g.formatted_result.as_str(), g.is_approximate))
            .collect();
        assert_eq!(
            results,
            vec![
                ("$63", false),
                ("$850", false),
                ("€25", false),
                ("£30", false),
                ("¥1,000", false),
                ("12,500", false),
                ("500,000", false),
                ("42", false),
                ("21", false),
                ("7", false),
                ("14", false),
                ("12", false),
                ("4", false),
                ("42", false),
                ("$3.33", true),
                ("$2.50", false),
                ("$0.001", false),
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
    fn p1_sum_total_avg_post_stamp_never_hijacks_and_sets_barrier() {
        let opts = AnalyzeOptions::default();
        let input = "\
10
20
sum= 30
5
5
sum=
100
200
total= 300
4
6
avg=
ans = 99
pi = 3
sqrt = 5
";
        let resp = analyze(input, &opts);
        let results: Vec<(u32, &str)> = resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(results, vec![(5, "10"), (11, "5")]);
        // Reserved names (`ans`, `pi`, `sqrt`) must never emit assignment spans.
        assert!(!resp.spans.iter().any(|s| s.kind == SpanKind::MathAssignment));
    }

    #[test]
    fn p1_committed_ghosts_preserve_percent_units_and_duration_for_vars_and_ans() {
        let opts = AnalyzeOptions::default();
        let input = "\
10% + 20% = 30%
100 + ans=
tax = 10% + 5% = 15%
200 + tax=
60mph to km/h = 96.56 km/h
ans + 3.44=
1h 30m + 45m = 2h 15m
ans - 15m=
";
        let resp = analyze(input, &opts);
        let results: Vec<&str> = resp
            .ghosts
            .iter()
            .map(|g| g.formatted_result.as_str())
            .collect();
        assert_eq!(results, vec!["130", "230", "100", "2h"]);
    }

    #[test]
    fn p1_attached_area_units_and_format_duration_carry_and_overflow() {
        let opts = AnalyzeOptions::default();
        let input = "\
100m^2 to sq ft=
100ft2 to sq m=
119.999s + 0s=
59.999s + 0s=
1e16s + 1s=
1,5h + 30m=
1,000s + 20s=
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
                (0, "1,076.39 sq ft", true),
                (1, "9.29 sq m", true),
                (2, "2m", true),
                (3, "1m", true),
                // line 4: > 1e15 rejected cleanly
                // line 5: invalid comma `1,5h` rejected cleanly
                (6, "17m", false),
            ]
        );
    }

    #[test]
    fn f7_1_hex_bin_oct_literals_and_conversions_prose_safe() {
        let opts = AnalyzeOptions::default();
        let input = "\
0xff=
0b1010=
0o755=
0xff + 1=
255 to hex=
255 to bin=
255 to oct=
0xff to bin=
0xZZ=
0b12=
0o89=
go to hex=
3.5 to hex=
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
                (0, "255"),
                (1, "10"),
                (2, "493"),
                (3, "256"),
                (4, "0xff"),
                (5, "0b11111111"),
                (6, "0o377"),
                (7, "0b11111111"),
            ]
        );
    }

    #[test]
    fn f7_2_civil_date_math_and_duration_ans_chaining() {
        let opts = AnalyzeOptions::default();
        let input = "\
2026-12-31 - 2026-12-21=
2026-12-21 + 14d=
ans + 1w=
2026-12-21 - 2w=
2024-02-28 + 1d=
2026-02-28 + 1d=
2026-02-29 + 1d=
2026-12-21=
1h 30m + 45m=
ans - 15m=
ans to min=
2 * 1h 30m=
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
                (0, "10 days"),
                (1, "2027-01-04"),
                (2, "2027-01-11"),
                (3, "2026-12-07"),
                (4, "2024-02-29"),
                (5, "2026-03-01"),
                // line 6 invalid leap day, line 7 bare date -> neither fires
                (8, "2h 15m"),
                (9, "2h"),
                (10, "120 min"),
                (11, "3h"),
            ]
        );
    }

    #[test]
    fn p1_mode_bleed_and_exact_org_block_end_and_unclosed_drawer() {
        // Markdown mode MUST skip ``` fences, MUST NOT skip #+BEGIN_SRC
        let md_input = "\
```rust
1 + 1=
```
#+BEGIN_SRC python
2 + 2=
#+END_SRC
";
        let md_resp = analyze(
            md_input,
            &AnalyzeOptions {
                markdown_enabled: true,
                org_mode_enabled: false,
                ghost_math_enabled: true,
            },
        );
        assert_eq!(md_resp.ghosts.len(), 1);
        assert_eq!(md_resp.ghosts[0].formatted_result, "4");

        // Org mode MUST skip #+BEGIN_SRC, MUST NOT skip ``` fences, MUST reject #+END_SRC_FOO,
        // and MUST auto-close unclosed :PROPERTIES: drawer on next heading `* `.
        let org_input = "\
```
1 + 1=
```
#+BEGIN_SRC rust
2 + 2=
#+END_SRC_FOO
3 + 3=
#+END_SRC
4 + 4=
* First
:PROPERTIES:
:ID: abc
* Second after unclosed drawer
";
        let org_resp = analyze(
            org_input,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: true,
            },
        );
        let results: Vec<&str> = org_resp
            .ghosts
            .iter()
            .map(|g| g.formatted_result.as_str())
            .collect();
        assert_eq!(results, vec!["2", "8"]);
        assert_eq!(org_resp.headings.len(), 2);
        assert_eq!(org_resp.headings[1].line, 12);
    }

    #[test]
    fn p0_org_tags_multibyte_whitespace_never_panics() {
        let input = "* Heading\u{00A0}:work:urgent:\n** タイトル\u{3000}:jp:\n";
        let resp = analyze(
            input,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        assert!(resp.error.is_none());
        assert_eq!(resp.headings.len(), 2);
        let tag_count = resp.spans.iter().filter(|s| s.kind == SpanKind::OrgTag).count();
        assert_eq!(tag_count, 2);
    }

    #[test]
    fn p0_strict_linear_unclosed_delimiters_20kb_fast() {
        let md_adversarial = format!(
            "{}\n{}\n{}\n{}\n{}\n",
            "*a ".repeat(4_000),
            "_b ".repeat(4_000),
            "`c ".repeat(4_000),
            "[a]((".repeat(3_000),
            "**d ~~e __f ".repeat(1_500),
        );
        let t0 = Instant::now();
        let md_resp = analyze(&md_adversarial, &AnalyzeOptions::default());
        let md_elapsed = t0.elapsed();
        assert!(md_resp.error.is_none());
        assert!(
            md_elapsed.as_millis() < 250,
            "Markdown 20KB+ unclosed delimiters took {md_elapsed:?} (expected O(L))"
        );

        let org_adversarial = format!(
            "{}\n{}\n{}\n",
            "*a /b +c ~d =e ".repeat(1_500),
            "[".repeat(10_000),
            "[[a][b ".repeat(3_000),
        );
        let t1 = Instant::now();
        let org_resp = analyze(
            &org_adversarial,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        let org_elapsed = t1.elapsed();
        assert!(org_resp.error.is_none());
        assert!(
            org_elapsed.as_millis() < 250,
            "Org 20KB+ unclosed delimiters took {org_elapsed:?} (expected O(L))"
        );
    }

    #[test]
    fn p1_markdown_bold_italic_and_backtick_skipping() {
        let input = "***bold italic*** and **bold `**` still bold** and ~~s `~~` e~~ and __u `__` v__\n";
        let resp = analyze(input, &AnalyzeOptions::default());
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdBold && s.utf16_start == 3 && s.utf16_len == 11));
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdItalic && s.utf16_start == 3 && s.utf16_len == 11));
        // `**bold `**` still bold**` produces 1 MdBold spanning the full inner text including backticks
        let bolds: Vec<(u32, u32)> = resp
            .spans
            .iter()
            .filter(|s| s.kind == SpanKind::MdBold)
            .map(|s| (s.utf16_start, s.utf16_len))
            .collect();
        assert_eq!(bolds.len(), 3); // ***bold italic***, **bold `**` still bold**, __u `__` v__
        assert!(resp.spans.iter().any(|s| s.kind == SpanKind::MdStrike && s.utf16_len == 8));
    }

    #[test]
    fn p2_ast_depth_bare_urls_org_verbatim_nested_links_and_fingerprints() {
        // 1. Nested parens `(((((1+1)))))` works; 35 deep still bounded-rejected
        let nested = format!("(((((1+1)))))=\n{}(1+1){}=", "(".repeat(34), ")".repeat(34));
        let r = analyze(&nested, &AnalyzeOptions::default());
        assert_eq!(r.ghosts.len(), 1);
        assert_eq!(r.ghosts[0].formatted_result, "2");

        // 2. Bare URLs: stop at NBSP, reject empty `https://`, reject mid-word `foohttps://bar.com`
        let url_text = "https://example.com\u{00A0}tail https:// foohttps://bar.com (https://ok.dev)\n";
        let ur = analyze(url_text, &AnalyzeOptions::default());
        let urls: Vec<&str> = ur
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(urls, vec!["https://example.com", "https://ok.dev"]);

        // 3. Org `x =5 + y=` must NOT become OrgCode, `Use =grep=` MUST stay OrgCode,
        //    and broken `[[a][b [[https://ok.dev][OK]]` must match inner link cleanly.
        let org_text = "x =5 + y=\nUse =grep=\n[[a][b [[https://ok.dev][OK]]\n";
        let or = analyze(
            org_text,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: true,
            },
        );
        let code_spans: Vec<_> = or.spans.iter().filter(|s| s.kind == SpanKind::OrgCode).collect();
        assert_eq!(code_spans.len(), 1);
        assert_eq!(code_spans[0].utf16_start, "x =5 + y=\nUse =".len() as u32);
        let org_urls: Vec<&str> = or
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(org_urls, vec!["https://ok.dev"]);

        // 4. Fingerprints ignore trailing tags & progress cookies
        let h1 = analyze(
            "* Ship v1.2 [0/2] :work:\n",
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        let h2 = analyze(
            "* Ship v1.2 [2/2] :done:home:\n",
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        assert_eq!(
            h1.headings[0].heading_fingerprint,
            h2.headings[0].heading_fingerprint
        );

        // 5. strip_list_prefix offset for `- [x]foo = 5` (no space after `[x]`) never panics or misaligns
        let odd_list = "- [x]foo = 10\n";
        let ol = analyze(odd_list, &AnalyzeOptions::default());
        assert!(ol.error.is_none());

        // 6. Attachment filename limit aligned to 128 bytes
        assert_eq!(MAX_ATTACHMENT_FILENAME_BYTES, 128);
        let too_long = format!("attachments/{}.png", "a".repeat(126)); // 130 bytes > 128
        let ok_len = format!("attachments/{}.png", "a".repeat(124)); // 128 bytes == 128
        assert_eq!(analyze(&too_long, &AnalyzeOptions::default()).spans.len(), 0);
        assert_eq!(
            analyze(&ok_len, &AnalyzeOptions::default())
                .spans
                .iter()
                .filter(|s| s.kind == SpanKind::MdLink)
                .count(),
            1
        );
    }

    #[test]
    fn p2_max_lines_trailing_newline_and_max_headings_boundary() {
        let max_lines_with_lf = "\n".repeat(MAX_LINES);
        let resp = analyze(&max_lines_with_lf, &AnalyzeOptions::default());
        assert!(resp.truncated);
        assert_eq!(resp.stats.lines, MAX_LINES as u32);

        let mut many_headings = String::new();
        for i in 0..=(MAX_ORG_HEADINGS + 2) {
            let _ = writeln!(many_headings, "* Heading {i}");
        }
        let h_resp = analyze(
            &many_headings,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        assert!(h_resp.truncated);
        assert_eq!(h_resp.headings.len(), MAX_ORG_HEADINGS);
        // Last recorded heading MUST close before the first truncated sibling heading!
        assert_eq!(
            h_resp.headings[MAX_ORG_HEADINGS - 1].subtree_end_line,
            (MAX_ORG_HEADINGS - 1) as u32
        );
    }

    #[test]
    fn f4_unified_markdown_headings_and_f7_3_checkbox_rollups() {
        let md = "\
# Project [1/3]
- [x] Setup
## Backend [1/2]
- [x] Core
- [ ] Tests
# Appendix
Body
";
        let resp = analyze(md, &AnalyzeOptions::default());
        assert_eq!(resp.headings.len(), 3);
        assert_eq!(resp.headings[0].kind, HeadingKind::Markdown);
        assert_eq!(resp.headings[0].level, 1);
        assert_eq!(resp.headings[0].direct_children_lines, vec![2]);
        assert_eq!(resp.headings[0].subtree_end_line, 4);
        assert_eq!(resp.headings[0].done_boxes, 2);
        assert_eq!(resp.headings[0].total_boxes, 3);
        assert_eq!(resp.headings[1].level, 2);
        assert_eq!(resp.headings[1].done_boxes, 1);
        assert_eq!(resp.headings[1].total_boxes, 2);
        assert_eq!(resp.headings[2].line, 5);
        assert_eq!(resp.headings[2].done_boxes, 0);
        assert_eq!(resp.headings[2].total_boxes, 0);

        // Org checkbox rollup + task-state children rollup
        let org = "\
* Top [1/2]
** TO\u{0044}O Child A [1/3]
- [ ] step 1
- [-] partial
- [x] step 2
** DONE Child B
* Groceries [1/2]
- [x] Milk
- [ ] Eggs
";
        let o_resp = analyze(
            org,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        assert_eq!(o_resp.headings.len(), 4);
        assert_eq!(o_resp.headings[0].kind, HeadingKind::Org);
        assert_eq!((o_resp.headings[0].done_boxes, o_resp.headings[0].total_boxes), (1, 2));
        assert_eq!((o_resp.headings[1].done_boxes, o_resp.headings[1].total_boxes), (1, 3));
        assert_eq!((o_resp.headings[3].done_boxes, o_resp.headings[3].total_boxes), (1, 2));
    }

    #[test]
    fn wire_codec_exact_roundtrip_and_options_bitflags() {
        let opts = AnalyzeOptions::from_flags(OPT_ORG | OPT_MATH);
        assert!(!opts.markdown_enabled);
        assert!(opts.org_mode_enabled);
        assert!(opts.ghost_math_enabled);
        assert_eq!(opts.to_flags(), OPT_ORG | OPT_MATH);
        assert_eq!(AnalyzeOptions::default().to_flags(), OPT_MARKDOWN | OPT_MATH);

        let text = "\
* TO\u{0044}O Ship :v12:
- [x] Packed wire [[https://example.com][docs]]
$10/3=
";
        let resp = analyze(text, &opts);
        let encoded = wire::encode(&resp);
        let decoded = wire::decode(&encoded).expect("roundtrip decode");
        assert_eq!(decoded, resp);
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
    fn utf16_emoji_ghost_offset_crlf_and_attachments() {
        let input = "🔥 5+5=  \r\n1+2=\nSee attachments/2026-12-21-photo.heic.\n";
        let resp = analyze(input, &AnalyzeOptions::default());
        assert_eq!(resp.stats.utf16_len, input.encode_utf16().count() as u32);
        assert_eq!(resp.ghosts.len(), 2);
        assert_eq!(resp.ghosts[0].utf16_offset, 7);
        assert_eq!(resp.ghosts[0].utf16_replace_len, 2);
        assert_eq!(resp.ghosts[0].formatted_result, "10");
        assert_eq!(resp.ghosts[1].utf16_offset, 15);
        assert_eq!(resp.ghosts[1].formatted_result, "3");
        assert!(resp.spans.iter().any(|s| {
            s.kind == SpanKind::MdLink
                && s.target_url.as_deref() == Some("attachments/2026-12-21-photo.heic")
        }));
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
            for case in invalid_cases {
                let resp = analyze(case, &mode);
                assert!(
                    !resp.spans.iter().any(|s| {
                        matches!(s.kind, SpanKind::MdLink | SpanKind::OrgLink)
                            && s.target_url.as_deref().is_some_and(|u| {
                                u.starts_with("attachments/") || u.starts_with("file:attachments/")
                            })
                    }),
                    "case `{case}` must not match as attachment link"
                );
            }
        }
    }

    #[test]
    fn perf_org_eq_math_collision_strict_linear() {
        let pathological = format!("{} : 1+1=\n", " =a".repeat(4_000));
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: true,
            ghost_math_enabled: true,
        };
        let t0 = Instant::now();
        let resp = analyze(&pathological, &opts);
        let elapsed = t0.elapsed();
        assert!(resp.error.is_none());
        assert_eq!(resp.ghosts.len(), 1);
        assert_eq!(resp.ghosts[0].formatted_result, "2");
        assert!(
            !resp.spans.iter().any(|s| s.kind == SpanKind::OrgCode),
            "trailing-`=` math collision must not emit OrgCode spans"
        );
        assert!(
            elapsed.as_millis() < 100,
            "Org `=` math collision took {elapsed:?} (expected strict O(L))"
        );
    }

    #[test]
    fn running_o1_vertical_agg_blocks_currencies_and_empty_sum() {
        let input = "\
Rent:$1,200
Food: $300
Utilities $150
sum=
sum=

$10
€20
sum=

$50
25
avg=

Coffee: 4
Tea: 6
avg=
100
200
total=
";
        let resp = analyze(input, &AnalyzeOptions::default());
        assert!(resp.error.is_none());
        let results: Vec<(u32, &str)> = resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(
            results,
            vec![
                (3, "$1,650"),
                // line 4 (`sum=` right after barrier) is empty -> no ghost
                (8, "30"),    // mixed currencies ($ + €) drop currency symbol
                (12, "37.5"), // currency + unitless drops currency symbol
                (16, "5"),    // avg resets block barrier
                (19, "300"),  // next block starts clean after avg= barrier
            ]
        );

        // Repeated empty `sum=` lines after long prose must remain strict O(1) per line
        let mut many_empty = String::new();
        for _ in 0..4_000 {
            many_empty.push_str("just plain prose with no trailing number here\n");
        }
        for _ in 0..500 {
            many_empty.push_str("sum=\n");
        }
        let t0 = Instant::now();
        let empty_resp = analyze(&many_empty, &AnalyzeOptions::default());
        let elapsed = t0.elapsed();
        assert!(empty_resp.error.is_none());
        assert_eq!(empty_resp.ghosts.len(), 0);
        assert!(
            elapsed.as_millis() < 250,
            "Empty `sum=` after 4k prose lines took {elapsed:?} (expected O(1) accumulator)"
        );
    }

    #[test]
    fn round1_opt_in_order_spans_ci_tok_and_max_spans_early_exit() {
        // 1. In-order span emission: Org headings with inline markup + tags and nested MD emphasis
        let org_src = "* Title *bold* and [[https://ok.dev][link]] :work:urgent:\n** Sub /ital/ :dev:\n";
        let (org_lines, _) = split_lines_verbatim(org_src);
        let (_, org_spans, _, _) = org::scan_org(&org_lines, &[]);
        for w in org_spans.windows(2) {
            let ord = w[0]
                .utf16_start
                .cmp(&w[1].utf16_start)
                .then_with(|| w[1].utf16_len.cmp(&w[0].utf16_len));
            assert!(ord.is_le(), "org spans out of order: {:?} before {:?}", w[0], w[1]);
        }
        assert_eq!(org_spans.iter().filter(|s| s.kind == SpanKind::OrgTag).count(), 2);

        let md_src = "**bold *nested `code` italic* tail** and ***both***\n";
        let (md_lines, _) = split_lines_verbatim(md_src);
        let (_, md_spans, _, _) = markup::scan_markdown(&md_lines);
        for w in md_spans.windows(2) {
            let ord = w[0]
                .utf16_start
                .cmp(&w[1].utf16_start)
                .then_with(|| w[1].utf16_len.cmp(&w[0].utf16_len));
            assert!(ord.is_le(), "md spans out of order: {:?} before {:?}", w[0], w[1]);
        }

        // 2. Case-insensitive zero-alloc Tok<'a>, date-var screening, split_to_or_in precedence,
        //    and extract_line_item_number tail-byte guard (including CJK/trailing WS/suffixes/hex).
        let math_src = "\
TAX = 10%
200 + Tax=
SQRT(144)=
15% OF 80=
ABS(-5) + ROUND(3.6)=
PI * 2=
ANS + 1=
d = 2026-12-21
D + 14d=
d2 = D
d2 + 1w=
10 in to cm=
non_math_key = some_value

Rent: 1k;
Bonus: 0xff,
Carry: 42.\u{3000}
日本語の文章です。
sum=
";
        let m_resp = analyze(math_src, &AnalyzeOptions::default());
        let m_results: Vec<(u32, &str)> = m_resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(
            m_results,
            vec![
                (1, "220"),
                (2, "12"),
                (3, "12"),
                (4, "9"),
                (5, "6.283185"),
                (6, "7.283185"),
                (8, "2027-01-04"),
                (10, "2026-12-28"),
                (11, "25.4 cm"),
                (18, "1,297"),
            ]
        );
        // `non_math_key = some_value` must NOT bind a variable or emit a MathAssignment span
        let assign_count = m_resp
            .spans
            .iter()
            .filter(|s| s.kind == SpanKind::MathAssignment)
            .count();
        assert_eq!(assign_count, 3); // TAX, d, d2

        // 3. MAX_SPANS early exit still collects trailing headings & checkboxes
        let mut md_sat = String::with_capacity(200_000);
        for _ in 0..17_000 {
            md_sat.push_str("*a* ");
        }
        md_sat.push_str("\n# After Cap\n- [x] Done after cap\n");
        let md_sat_resp = analyze(&md_sat, &AnalyzeOptions::default());
        assert!(md_sat_resp.truncated);
        assert_eq!(md_sat_resp.spans.len(), MAX_SPANS);
        assert_eq!(md_sat_resp.headings.len(), 1);
        assert_eq!(md_sat_resp.checkboxes.len(), 1);
        assert!(md_sat_resp.checkboxes[0].checked);

        let mut org_sat = String::with_capacity(200_000);
        for _ in 0..17_000 {
            org_sat.push_str("*a* ");
        }
        org_sat.push_str("\n* TO\u{0044}O After Cap\n- [x] Org box after cap\n");
        let org_sat_resp = analyze(
            &org_sat,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        assert!(org_sat_resp.truncated);
        assert_eq!(org_sat_resp.spans.len(), MAX_SPANS);
        assert_eq!(org_sat_resp.headings.len(), 1);
        assert_eq!(org_sat_resp.checkboxes.len(), 2); // OrgTodo + OrgCheckbox
    }

    #[test]
    fn regression_audit_348_eq_hijacking_and_non_math_chains() {
        let opts = AnalyzeOptions::default();

        // 1a. `==` and `===` in prose must NEVER bind variables, highlight assignments, or set ans
        for op in ["==", "==="] {
            let input = format!("status {op} 200\nstatus + 1=\nans + 1=\n");
            let resp = analyze(&input, &opts);
            assert!(resp.ghosts.is_empty(), "{op} must not emit ghosts: {:?}", resp.ghosts);
            assert!(
                !resp.spans.iter().any(|s| s.kind == SpanKind::MathAssignment),
                "{op} must not emit MathAssignment"
            );
        }

        // 1b. `if status == 200` must not pollute vertical `sum=` accumulator
        let agg_resp = analyze("10\n20\nif status == 200\nsum=\n", &opts);
        assert_eq!(agg_resp.ghosts.len(), 1);
        assert_eq!(agg_resp.ghosts[0].formatted_result, "30");

        // 1c. Non-math `env = prod = 1` must NOT bind `env` or pollute `ans`/`sum=`
        let chain_resp = analyze("10\nenv = prod = 1\nenv + 1=\nsum=\n", &opts);
        assert_eq!(chain_resp.ghosts.len(), 1);
        assert_eq!(chain_resp.ghosts[0].line, 3);
        assert_eq!(chain_resp.ghosts[0].formatted_result, "10");
        assert!(!chain_resp.spans.iter().any(|s| s.kind == SpanKind::MathAssignment));

        // 1d. Valid committed assign+eval (`total = 10 + 5 = 15`) MUST still bind, highlight, and feed ans/sum
        let valid_resp = analyze("total = 10 + 5 = 15\ntotal * 2=\n", &opts);
        assert_eq!(valid_resp.ghosts.len(), 1);
        assert_eq!(valid_resp.ghosts[0].formatted_result, "30");
        assert_eq!(
            valid_resp
                .spans
                .iter()
                .filter(|s| s.kind == SpanKind::MathAssignment)
                .count(),
            1
        );
    }

    #[test]
    fn regression_audit_348_duration_pemdas_and_mixed_dimensions() {
        let opts = AnalyzeOptions::default();
        let input = "\
1h / 2 * 3=
d = 1h
d / 2 * 3=
1h + 1h=
ans / 4 * 2=
1h / (2 * 3)=
(3 + 2) * 1h=
1h / 2 + 30m=
1h / 2 + 1=
3 + 2 * 1h=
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
                (0, "1h 30m"),
                (2, "1h 30m"),
                (3, "2h"),
                (4, "1h"),
                (5, "10m"),
                (6, "5h"),
                (7, "1h"),
                // lines 8 & 9: mixed Duration + Scalar rejected cleanly
            ]
        );
    }

    #[test]
    fn regression_audit_348_committed_meter_conversions_not_minutes() {
        let opts = AnalyzeOptions::default();

        // 3a. `10 ft to m = ≈ 3.05 m` keeps `ans` as scalar 3.05, NOT Duration(183s)
        let r1 = analyze("10 ft to m = ≈ 3.05 m\nans * 2=\nans + 5=\n", &opts);
        let g1: Vec<(u32, &str)> = r1
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(g1, vec![(1, "6.1"), (2, "11.1")]);

        let r1b = analyze("10 ft to m = ≈ 3.05 m\nans + 5=\n", &opts);
        assert_eq!(r1b.ghosts.len(), 1);
        assert_eq!(r1b.ghosts[0].formatted_result, "8.05");

        // 3b. `100 cm to m = 1 m` must NOT become Duration(60s) on `ans to s=`
        let r2 = analyze("100 cm to m = 1 m\nans to s=\n", &opts);
        assert!(r2.ghosts.is_empty(), "meter conversion must not convert as minutes: {:?}", r2.ghosts);

        // 3c. `100 cm to m = 1 m` MUST push scalar `1` into `sum=`
        let r3 = analyze("100 cm to m = 1 m\n2\nsum=\n", &opts);
        assert_eq!(r3.ghosts.len(), 1);
        assert_eq!(r3.ghosts[0].formatted_result, "3");

        // 3d. Committed real durations (`1h + 30m = 1h 30m`, `60 s to min = 1 min`) still chain as Duration
        let r4 = analyze("60 s to min = 1 min\nans to s=\n", &opts);
        assert_eq!(r4.ghosts.len(), 1);
        assert_eq!(r4.ghosts[0].formatted_result, "60 s");
    }

    #[test]
    fn regression_audit_348_unit_magnitude_suffix_collision() {
        let opts = AnalyzeOptions::default();
        let input = "\
500B + 500B to KB=
1024B + 1024B to KB=
10M + 5M to km=
100K + 100K to C=
(500+500)B to KB=
(500 + 500)B to KB=
1024B to KB=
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
                // lines 0..=3 rejected instead of misinterpreting B/M/K as 10^9/10^6/10^3
                (4, "0.976562 KB"),
                (5, "0.976562 KB"),
                (6, "1 KB"),
            ]
        );
    }

    #[test]
    fn regression_audit_348_org_directives_and_properties_drawers_skipped() {
        let org_opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: true,
            ghost_math_enabled: true,
        };

        // 5a. `#+TITLE: Budget 2026` must NOT poison `sum=` or drop `$`
        let r1 = analyze("#+TITLE: Budget 2026\n$100\n$200\nsum=\n", &org_opts);
        assert_eq!(r1.ghosts.len(), 1);
        assert_eq!(r1.ghosts[0].formatted_result, "$300");

        // 5b. `:PROPERTIES: ... :END:` numbers must NOT poison `sum=`
        let r2 = analyze(
            "* Budget\n:PROPERTIES:\n:ID: 42\n:END:\n$100\n$200\nsum=\n",
            &org_opts,
        );
        assert_eq!(r2.ghosts.len(), 1);
        assert_eq!(r2.ghosts[0].formatted_result, "$300");

        // 5c. Trailing-`=` inside `:PROPERTIES:` must NOT fire a ghost
        let r3 = analyze("* Task\n:PROPERTIES:\n:CALC: 2+2=\n:END:\n", &org_opts);
        assert!(r3.ghosts.is_empty(), "math inside :PROPERTIES: must not fire: {:?}", r3.ghosts);

        // 5d. Unclosed `:PROPERTIES:` auto-closes on next `* ` heading so math after heading works
        let r4 = analyze("* Task\n:PROPERTIES:\n:CALC: 2+2=\n* Next\n3+3=\n", &org_opts);
        assert_eq!(r4.ghosts.len(), 1);
        assert_eq!(r4.ghosts[0].line, 4);
        assert_eq!(r4.ghosts[0].formatted_result, "6");
    }

    #[test]
    fn regression_audit_348_bare_ipv6_urls_linkify() {
        let input = "Check http://[::1]:8080/api and https://[2001:db8::1]/test. Invalid: http://[] http://[not-v6] http://[::1\n";

        let md_resp = analyze(input, &AnalyzeOptions::default());
        let md_urls: Vec<&str> = md_resp
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(
            md_urls,
            vec!["http://[::1]:8080/api", "https://[2001:db8::1]/test"]
        );

        let org_resp = analyze(
            input,
            &AnalyzeOptions {
                markdown_enabled: false,
                org_mode_enabled: true,
                ghost_math_enabled: false,
            },
        );
        let org_urls: Vec<&str> = org_resp
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(
            org_urls,
            vec!["http://[::1]:8080/api", "https://[2001:db8::1]/test"]
        );
    }

    #[test]
    fn regression_audit_348_markdown_nested_bold_italic_triple_close() {
        let opts = AnalyzeOptions {
            markdown_enabled: true,
            org_mode_enabled: false,
            ghost_math_enabled: false,
        };

        // 7a. `**bold *italic***`: outer MdBold on `bold *italic*` (2..15), inner MdItalic on `italic` (8..14), closing `**` dimmed at 15..17
        let r1 = analyze("**bold *italic***\n", &opts);
        assert!(r1.spans.iter().any(|s| s.kind == SpanKind::MdBold && s.utf16_start == 2 && s.utf16_len == 13));
        assert!(r1.spans.iter().any(|s| s.kind == SpanKind::MdItalic && s.utf16_start == 8 && s.utf16_len == 6));
        assert!(r1.spans.iter().any(|s| s.kind == SpanKind::MdDimSyntax && s.utf16_start == 14 && s.utf16_len == 1));
        assert!(r1.spans.iter().any(|s| s.kind == SpanKind::MdDimSyntax && s.utf16_start == 15 && s.utf16_len == 2));

        // 7b. `*italic **bold***`: outer MdItalic on `italic **bold**` (1..16), inner MdBold on `bold` (10..14), closing `*` dimmed at 16..17
        let r2 = analyze("*italic **bold***\n", &opts);
        assert!(r2.spans.iter().any(|s| s.kind == SpanKind::MdItalic && s.utf16_start == 1 && s.utf16_len == 15));
        assert!(r2.spans.iter().any(|s| s.kind == SpanKind::MdBold && s.utf16_start == 10 && s.utf16_len == 4));
        assert!(r2.spans.iter().any(|s| s.kind == SpanKind::MdDimSyntax && s.utf16_start == 14 && s.utf16_len == 2));
        assert!(r2.spans.iter().any(|s| s.kind == SpanKind::MdDimSyntax && s.utf16_start == 16 && s.utf16_len == 1));

        // Verify spans stay strictly sorted and SBW1 wire roundtrip stays 100% lossless
        for resp in [&r1, &r2] {
            for w in resp.spans.windows(2) {
                let ord = w[0]
                    .utf16_start
                    .cmp(&w[1].utf16_start)
                    .then_with(|| w[1].utf16_len.cmp(&w[0].utf16_len));
                assert!(ord.is_le(), "spans out of order: {:?} before {:?}", w[0], w[1]);
            }
            let encoded = wire::encode(resp);
            let decoded = wire::decode(&encoded).expect("SBW1 wire roundtrip");
            assert_eq!(&decoded, resp);
        }
    }

    #[test]
    fn regression_audit_378_committed_scientific_notation_roundtrips() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        // 1a. Committed `1e-7` preserves `ans`
        let r1 = analyze("1 / 10000000 = 1e-7\nans * 10000000=\n", &opts);
        assert_eq!(r1.ghosts.len(), 1);
        assert_eq!(r1.ghosts[0].line, 1);
        assert_eq!(r1.ghosts[0].formatted_result, "1");

        // 1b. Committed `1e15` preserves `ans`
        let r2 = analyze("10^15 = 1e15\nans / 1000=\n", &opts);
        assert_eq!(r2.ghosts.len(), 1);
        assert_eq!(r2.ghosts[0].line, 1);
        assert_eq!(r2.ghosts[0].formatted_result, "1,000,000,000,000");

        // 1c. Committed variable assignment `eps = ... = 1e-7` preserves binding + MathAssignment span
        let r3 = analyze("eps = 1 / 10000000 = 1e-7\neps * 10000000=\n", &opts);
        assert_eq!(r3.ghosts.len(), 1);
        assert_eq!(r3.ghosts[0].line, 1);
        assert_eq!(r3.ghosts[0].formatted_result, "1");
        assert!(
            r3.spans
                .iter()
                .any(|s| s.kind == SpanKind::MathAssignment && s.utf16_start == 0 && s.utf16_len == 3),
            "expected MathAssignment span on `eps`: {:?}",
            r3.spans
        );

        // 1d. Committed currency `$1e-7` preserves currency + value
        let r4 = analyze("$1 / 10000000 = $1e-7\nans * 10000000=\n", &opts);
        assert_eq!(r4.ghosts.len(), 1);
        assert_eq!(r4.ghosts[0].formatted_result, "$1");

        // 1e. Committed percent `1e-7%` preserves percent semantics
        let r5 = analyze("p = 1e-7%\np of 1000000000=\n", &opts);
        assert_eq!(r5.ghosts.len(), 1);
        assert_eq!(r5.ghosts[0].formatted_result, "1");
        assert!(
            r5.spans
                .iter()
                .any(|s| s.kind == SpanKind::MathAssignment && s.utf16_start == 0 && s.utf16_len == 1)
        );

        // 1f. Hex `0x1e` stays hex (30); invalid sci/suffix combos stay cleanly rejected
        let r6 = analyze(
            "0x1e=\n1e=\n1e+=\n1e500=\n1e16s + 1s=\n1e2k=\n1e2.5=\n",
            &opts,
        );
        let ghosts: Vec<(u32, &str)> = r6
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(ghosts, vec![(0, "30")]);
    }

    #[test]
    fn regression_audit_378_uncommitted_time_conversion_excluded_from_agg() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        // Uncommitted time conversion must NOT push into `sum=`/`avg=` or corrupt `$`
        let uncommitted = analyze("$100\n60 s to min=\nsum=\n", &opts);
        let u_ghosts: Vec<(u32, &str)> = uncommitted
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(u_ghosts, vec![(1, "1 min"), (2, "$100")]);

        // Committed time conversion produces identical `sum=`
        let committed = analyze("$100\n60 s to min = 1 min\nsum=\n", &opts);
        let c_ghosts: Vec<(u32, &str)> = committed
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(c_ghosts, vec![(2, "$100")]);
    }

    #[test]
    fn regression_audit_378_checkboxes_require_whitespace_or_eol_after_bracket() {
        // Markdown: `- [x](https://x.com)` is a link, `- [x]foo` is plain text; `- [x] done` & `- [ ]` are checkboxes
        let md_opts = AnalyzeOptions {
            markdown_enabled: true,
            org_mode_enabled: false,
            ghost_math_enabled: false,
        };
        let md = analyze(
            "# Tasks\n- [x](https://x.com)\n- [X](https://example.com)\n- [x]foo\n- [x] real done\n- [ ]\n",
            &md_opts,
        );
        assert_eq!(md.checkboxes.len(), 2, "only real checkboxes emitted: {:?}", md.checkboxes);
        assert_eq!(md.checkboxes[0].line, 4);
        assert!(md.checkboxes[0].checked);
        assert_eq!(md.checkboxes[1].line, 5);
        assert!(!md.checkboxes[1].checked);
        assert_eq!(md.headings.len(), 1);
        assert_eq!(md.headings[0].done_boxes, 1);
        assert_eq!(md.headings[0].total_boxes, 2);
        let md_urls: Vec<&str> = md
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(md_urls, vec!["https://x.com", "https://example.com"]);

        // Org: `- [x]foo` and `- [-]bar` are NOT checkboxes; `- [x] done` and `- [-]\tpart` ARE
        let org_opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: true,
            ghost_math_enabled: false,
        };
        let org = analyze(
            "* Tasks\n- [x]foo\n- [-]bar\n- [x] done\n- [-]\tpartial\n- [ ]\n",
            &org_opts,
        );
        assert_eq!(org.checkboxes.len(), 3, "only real org checkboxes emitted: {:?}", org.checkboxes);
        assert_eq!(org.checkboxes[0].line, 3);
        assert_eq!(org.checkboxes[1].line, 4);
        assert_eq!(org.checkboxes[2].line, 5);
    }

    #[test]
    fn regression_audit_378_clock_times_and_ratios_do_not_poison_agg() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        // Clock times `10:30`, `14:30:05`, and ratio `16:9` must not push into `sum=`
        let r1 = analyze(
            "$100\n$200\nMeeting at 10:30\nLog 14:30:05\nRatio 16:9\nsum=\n",
            &opts,
        );
        assert_eq!(r1.ghosts.len(), 1);
        assert_eq!(r1.ghosts[0].formatted_result, "$300");

        // Glued label delimiters `Rent:$1,200` and `Item—45` still work
        let r2 = analyze("Rent:$1,200\nUtilities:$300\nsum=\n", &opts);
        assert_eq!(r2.ghosts.len(), 1);
        assert_eq!(r2.ghosts[0].formatted_result, "$1,500");

        let r3 = analyze("Item—45\nOther—55\nsum=\n", &opts);
        assert_eq!(r3.ghosts.len(), 1);
        assert_eq!(r3.ghosts[0].formatted_result, "100");
    }

    #[test]
    fn regression_audit_378_unit_conversion_rejects_currency_and_percent_lhs() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        let r = analyze("$100 km to mi=\n100% km to mi=\n100 km to mi=\n", &opts);
        let ghosts: Vec<(u32, &str)> = r
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(ghosts, vec![(2, "62.14 mi")]);
    }

    #[test]
    fn regression_audit_378_wire_decode_rejects_span_kind_high_bits() {
        let resp = analyze("# Heading\n", &AnalyzeOptions::default());
        assert_ne!(resp.spans.len(), 0);
        assert_eq!(resp.ghosts.len(), 0);

        let mut encoded = wire::encode(&resp);
        // Header is 68 bytes; with 0 ghosts, first WireSpan starts at byte 68,
        // and its `kind: u32` field sits at bytes 76..80.
        let orig_kind = u32::from_le_bytes(encoded[76..80].try_into().expect("4 bytes"));
        assert_eq!(orig_kind, resp.spans[0].kind as u32);

        // Corrupt high bits (would truncate to a valid SpanKind under `kind_raw as u8`).
        let corrupted = orig_kind | 0x0001_0000;
        encoded[76..80].copy_from_slice(&corrupted.to_le_bytes());

        assert_eq!(wire::decode(&encoded), Err("wire_bad_span_kind"));
    }

    #[test]
    fn regression_audit_390_non_finite_agg_overflow_and_duration_guard() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        // 1a. `sum=`/`avg=` overflow resets accumulator and emits no `"inf"`/`"$inf"` ghost
        let r_sum = analyze("1e308\n1e308\nsum=\n10\n20\nsum=\n", &opts);
        let sum_ghosts: Vec<(u32, &str)> = r_sum
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(sum_ghosts, vec![(5, "30")]);

        let currency_resp = analyze("$1e308\n$1e308\nsum=\n", &opts);
        assert!(
            currency_resp.ghosts.is_empty(),
            "currency overflow emitted ghost: {:?}",
            currency_resp.ghosts
        );

        let r_avg = analyze("5 + 5=\n1e308\n1e308\navg=\nans + 1=\n", &opts);
        let avg_ghosts: Vec<(u32, &str)> = r_avg
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(avg_ghosts, vec![(0, "10"), (4, "11")]);

        // 1b. `parse_committed_value` rejects non-finite Duration (`1e305 wk` overflows f64 seconds)
        let duration_resp = analyze("5 + 5 = 10\n1 s to wk = 1e305 wk\nans + 1=\n", &opts);
        let dur_ghosts: Vec<(u32, &str)> = duration_resp
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(dur_ghosts, vec![(2, "11")]);
    }

    #[test]
    fn regression_audit_390_committed_labeled_vertical_agg_resets_and_sets_ans() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        // Colon-labeled committed aggregation resets RunningAgg (no double-counting)
        let r_colon = analyze("10\n20\nSubtotal: sum= 30\n5\n5\nsum=\n", &opts);
        let colon_ghosts: Vec<(u32, &str)> = r_colon
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(colon_ghosts, vec![(5, "10")]);

        // Emoji-labeled committed aggregation resets RunningAgg
        let r_emoji = analyze("10\n20\n🔥 sum= 30\n5\n5\nsum=\n", &opts);
        let emoji_ghosts: Vec<(u32, &str)> = r_emoji
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(emoji_ghosts, vec![(5, "10")]);

        // Committed labeled aggregations update `ans`
        let r_ans_colon = analyze("10\n20\nSubtotal: sum= 30\nans * 2=\n", &opts);
        assert_eq!(r_ans_colon.ghosts.len(), 1);
        assert_eq!(r_ans_colon.ghosts[0].formatted_result, "60");

        let r_ans_emoji = analyze("10\n20\n🔥 avg= 15\nans + 5=\n", &opts);
        assert_eq!(r_ans_emoji.ghosts.len(), 1);
        assert_eq!(r_ans_emoji.ghosts[0].formatted_result, "20");

        // Bound `total` variable stays a variable rather than being shadowed as a committed agg
        let r_var = analyze("total = 10 + 5 = 15\ntotal = 20\ntotal * 2=\n", &opts);
        assert_eq!(r_var.ghosts.len(), 1);
        assert_eq!(r_var.ghosts[0].formatted_result, "40");
    }

    #[test]
    fn regression_audit_390_tab_after_checkbox_evaluates_math_and_vars() {
        let md_opts = AnalyzeOptions {
            markdown_enabled: true,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };
        let md = analyze("- [x]\t10 + 5=\n- [ ]\ttax = 8.25%\n- [X]\t100 + tax=\n", &md_opts);
        let md_ghosts: Vec<(u32, &str)> = md
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(md_ghosts, vec![(0, "15"), (2, "108.25")]);
        assert!(
            md.spans
                .iter()
                .any(|s| s.kind == SpanKind::MathAssignment),
            "expected MathAssignment span for `- [ ]\\ttax = 8.25%`: {:?}",
            md.spans
        );

        let org_opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: true,
            ghost_math_enabled: true,
        };
        let org = analyze("- [-]\t20 * 3=\n", &org_opts);
        assert_eq!(org.ghosts.len(), 1);
        assert_eq!(org.ghosts[0].formatted_result, "60");
    }

    #[test]
    fn regression_audit_422_iso_date_subtraction_in_assignment_and_invalid_bare_date() {
        let opts = AnalyzeOptions {
            markdown_enabled: false,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        };

        // 1. Single-line assign+eval ISO date subtraction emits `10d` (never arithmetic `-76`)
        let r1 = analyze("diff = 2026-12-31 - 2026-12-21=\n", &opts);
        assert_eq!(r1.ghosts.len(), 1);
        assert_eq!(r1.ghosts[0].formatted_result, "10d");
        assert!(
            r1.spans
                .iter()
                .any(|s| s.kind == SpanKind::MathAssignment && s.utf16_start == 0 && s.utf16_len == 4),
            "expected MathAssignment span on `diff`: {:?}",
            r1.spans
        );

        // 2. Multi-line assignment then recall emits `10d` and works with duration arithmetic
        let r2 = analyze("diff = 2026-12-31 - 2026-12-21\ndiff=\ndiff + 2d=\n", &opts);
        let r2_ghosts: Vec<(u32, &str)> = r2
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(r2_ghosts, vec![(1, "10d"), (2, "12d")]);

        // 3. Committed `diff = 2026-12-31 - 2026-12-21 = 10 days` binds Duration, never poisons `sum=` with `-76`
        let r3 = analyze("100\ndiff = 2026-12-31 - 2026-12-21 = 10 days\nsum=\n", &opts);
        let r3_ghosts: Vec<(u32, &str)> = r3
            .ghosts
            .iter()
            .map(|g| (g.line, g.formatted_result.as_str()))
            .collect();
        assert_eq!(r3_ghosts, vec![(2, "100")]);

        // 4. Invalid bare ISO calendar date (`2026-02-29=`) never falls through to arithmetic (`1,995`)
        let r4 = analyze("2026-02-29=\n2026-13-01=\nx = 2026-02-29\nx=\n", &opts);
        assert!(
            r4.ghosts.is_empty(),
            "invalid ISO date should not emit arithmetic ghost: {:?}",
            r4.ghosts
        );
        assert!(
            !r4.spans.iter().any(|s| s.kind == SpanKind::MathAssignment),
            "invalid ISO date assignment should not bind variable: {:?}",
            r4.spans
        );
    }

    #[test]
    fn regression_audit_422_fused_stats_unicode_crlf_truncation_and_wire_roundtrip() {
        // Mixed ASCII + Unicode + surrogate pairs (emoji) + CRLF + URL + nested/reused links + checkboxes
        let sample = "# Heading — 🚀\r\n- [x] [pre](https://pre.dev/(0)) **bold [mid](https://mid.dev/(1))** [post](https://post.dev/(2))\r\n- [ ] [next](https://next.dev/(3))\r\n100\r\nhttps://example.com/item 42\r\nsum=\r\nPlain ASCII line.\r\n";
        let resp = analyze(sample, &AnalyzeOptions::default());
        assert!(resp.error.is_none());
        assert!(!resp.truncated);

        // Verify stats & branchless utf16_len match reference char/word/utf16 counts exactly
        let ref_chars = sample.chars().count() as u32;
        let ref_utf16: u32 = sample.chars().map(|c| c.len_utf16() as u32).sum();
        let ref_words = sample.split_whitespace().count() as u32;
        assert_eq!(resp.stats.chars, ref_chars);
        assert_eq!(resp.stats.utf16_len, ref_utf16);
        assert_eq!(utf16_len(sample), ref_utf16);
        assert_eq!(resp.stats.words, ref_words);
        assert_eq!(resp.stats.lines, 8);

        // Verify ParenIndex reuse across lines & nested emphasis extracts all 4 links accurately
        let urls: Vec<&str> = resp
            .spans
            .iter()
            .filter_map(|s| s.target_url.as_deref())
            .collect();
        assert_eq!(
            urls,
            vec![
                "https://pre.dev/(0)",
                "https://mid.dev/(1)",
                "https://post.dev/(2)",
                "https://next.dev/(3)",
                "https://example.com/item",
            ]
        );

        // Verify URL line did not poison `sum=`
        let ghosts: Vec<&str> = resp
            .ghosts
            .iter()
            .map(|g| g.formatted_result.as_str())
            .collect();
        assert_eq!(ghosts, vec!["100"]);

        // Verify direct-encoded SBW1 wire roundtrip is lossless
        let encoded = wire::encode(&resp);
        let decoded = wire::decode(&encoded).expect("wire decode");
        assert_eq!(decoded, resp);

        // Verify truncated >MAX_LINES still reports exact total words/chars/utf16_len
        let over_lines = "a\n".repeat(MAX_LINES + 5);
        let trunc_resp = analyze(&over_lines, &AnalyzeOptions::default());
        assert!(trunc_resp.truncated);
        assert_eq!(trunc_resp.stats.lines, MAX_LINES as u32);
        assert_eq!(trunc_resp.stats.words, (MAX_LINES + 5) as u32);
        assert_eq!(trunc_resp.stats.chars, ((MAX_LINES + 5) * 2) as u32);
        assert_eq!(trunc_resp.stats.utf16_len, ((MAX_LINES + 5) * 2) as u32);
    }
}
