// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Prose-safe everyday inline trailing-`=` math evaluator with vertical aggregations,
//! unit/base conversions (F7.1), civil date math, and duration `ans` chaining (F7.2).

mod format;
mod parser;
mod units;

use std::collections::HashMap;

use super::common::{
    contains_url_scheme, is_horizontal_rule, is_md_fence_close, is_org_block_end,
    parse_md_fence_open, parse_org_block_open,
};
use super::types::{
    HighlightSpan, LineSlice, MAX_GHOSTS, MAX_SPANS, MAX_VARIABLES, MathGhost, SpanKind,
    byte_to_utf16, truncate_utf8,
};
use format::{format_duration, format_math_val, format_number};
use parser::{eval_arithmetic, scan_number};
use units::{
    Dim, eval_base_conversion, eval_conversion, eval_date_expr, eval_duration_expr, lookup_unit,
    parse_duration_atom, parse_iso_date, split_attached_number_unit,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MarkupMode {
    Plain,
    Markdown,
    Org,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Currency {
    Usd,
    Eur,
    Gbp,
    Jpy,
}

impl Currency {
    pub const fn symbol(self) -> char {
        match self {
            Self::Usd => '$',
            Self::Eur => '€',
            Self::Gbp => '£',
            Self::Jpy => '¥',
        }
    }

    pub const fn from_char(ch: char) -> Option<Self> {
        match ch {
            '$' => Some(Self::Usd),
            '€' => Some(Self::Eur),
            '£' => Some(Self::Gbp),
            '¥' => Some(Self::Jpy),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub enum MathVal {
    Scalar(f64, Option<Currency>),
    Percent(f64),
    Duration(f64, bool),
    Date(i64),
}

impl MathVal {
    pub fn as_scalar(self) -> Option<f64> {
        match self {
            Self::Scalar(v, _) => Some(v),
            Self::Percent(p) => Some(p / 100.0),
            Self::Duration(_, _) | Self::Date(_) => None,
        }
    }

    pub const fn currency(self) -> Option<Currency> {
        match self {
            Self::Scalar(_, c) => c,
            Self::Percent(_) | Self::Duration(_, _) | Self::Date(_) => None,
        }
    }

    pub fn is_finite(self) -> bool {
        match self {
            Self::Scalar(v, _) | Self::Percent(v) | Self::Duration(v, _) => v.is_finite(),
            Self::Date(_) => true,
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct LineRecord {
    item: Option<(f64, Option<Currency>)>,
    is_barrier: bool,
}

fn is_agg_keyword(s: &str) -> bool {
    s.eq_ignore_ascii_case("sum")
        || s.eq_ignore_ascii_case("total")
        || s.eq_ignore_ascii_case("avg")
        || s.eq_ignore_ascii_case("average")
}

fn is_reserved_var(s: &str) -> bool {
    s.eq_ignore_ascii_case("sum")
        || s.eq_ignore_ascii_case("avg")
        || s.eq_ignore_ascii_case("average")
        || s.eq_ignore_ascii_case("ans")
        || s.eq_ignore_ascii_case("prev")
        || s.eq_ignore_ascii_case("pi")
        || s.eq_ignore_ascii_case("sqrt")
        || s.eq_ignore_ascii_case("round")
        || s.eq_ignore_ascii_case("abs")
}

fn is_valid_var_name(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.is_empty() || bytes.len() > 32 || is_reserved_var(s) {
        return false;
    }
    if !(bytes[0].is_ascii_alphabetic() || bytes[0] == b'_') {
        return false;
    }
    bytes[1..]
        .iter()
        .all(|b| b.is_ascii_alphanumeric() || *b == b'_')
}

/// Strip leading Markdown/Org list/checkbox prefix (`- `, `+ `, `* `, `- [ ] `, `- [x] `, `1. `).
/// Returns `(stripped_slice, exact_byte_offset_from_raw)`.
fn strip_list_prefix(raw: &str, mode: MarkupMode) -> (&str, usize) {
    let trimmed = raw.trim_start();
    let indent = raw.len().saturating_sub(trimmed.len());

    let is_bullet = trimmed.starts_with("- ")
        || trimmed.starts_with("+ ")
        || ((mode != MarkupMode::Org || indent > 0) && trimmed.starts_with("* "));
    if is_bullet {
        let after_bullet = &trimmed[2..];
        if let Some(box_bytes) = after_bullet.as_bytes().get(0..3)
            && matches!(box_bytes, b"[ ]" | b"[x]" | b"[X]" | b"[-]")
        {
            let rest = &after_bullet[3..];
            if let Some(stripped) = rest.strip_prefix(' ') {
                let s = stripped.trim_start();
                return (s, raw.len() - s.len());
            }
            if rest.is_empty() {
                return ("", raw.len());
            }
        }
        let rest = after_bullet.trim_start();
        return (rest, raw.len() - rest.len());
    }

    let digits = trimmed.bytes().take_while(u8::is_ascii_digit).count();
    if digits > 0
        && digits <= 4
        && trimmed.as_bytes().get(digits) == Some(&b'.')
        && trimmed.as_bytes().get(digits + 1) == Some(&b' ')
    {
        let rest = trimmed[digits + 2..].trim_start();
        return (rest, raw.len() - rest.len());
    }

    (trimmed, indent)
}

fn candidate_clauses(lhs: &str, mode: MarkupMode) -> Vec<&str> {
    let mut out = Vec::with_capacity(3);
    let (stripped, _) = strip_list_prefix(lhs, mode);
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        return out;
    }
    out.push(trimmed);

    if let Some(first_ch) = trimmed.chars().next()
        && !first_ch.is_ascii()
        && Currency::from_char(first_ch).is_none()
        && let Some(ws_idx) = trimmed.find(char::is_whitespace)
    {
        let after = trimmed[ws_idx..].trim_start();
        if !after.is_empty() && !out.contains(&after) {
            out.push(after);
        }
    }

    let mut split_byte: Option<usize> = None;
    for (idx, ch) in trimmed.char_indices() {
        if matches!(ch, ':' | ';' | '—' | '–' | '|') {
            split_byte = Some(idx + ch.len_utf8());
        }
    }
    if let Some(byte_pos) = split_byte {
        let after = trimmed[byte_pos..].trim();
        if !after.is_empty() && !out.contains(&after) {
            out.push(after);
        }
    }

    out
}

fn is_heading_or_rule(raw: &str, mode: MarkupMode) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return true;
    }
    match mode {
        MarkupMode::Org => {
            let stars = raw.bytes().take_while(|&b| b == b'*').count();
            if (1..=12).contains(&stars) && raw.as_bytes().get(stars) == Some(&b' ') {
                return true;
            }
        }
        MarkupMode::Markdown => {
            let hashes = raw.bytes().take_while(|&b| b == b'#').count();
            if (1..=6).contains(&hashes) && raw.as_bytes().get(hashes) == Some(&b' ') {
                return true;
            }
        }
        MarkupMode::Plain => {}
    }
    is_horizontal_rule(trimmed)
}

fn parse_standalone_item_number(raw_tok: &str) -> Option<(f64, Option<Currency>)> {
    let trimmed = raw_tok.trim().trim_end_matches([',', ';']);
    if trimmed.is_empty() {
        return None;
    }
    let (neg, rest) = if let Some(r) = trimmed.strip_prefix('-') {
        (true, r)
    } else if let Some(r) = trimmed.strip_prefix('−') {
        (true, r)
    } else {
        (false, trimmed)
    };
    let (cur, num_str) = if let Some(ch) = rest.chars().next()
        && let Some(c) = Currency::from_char(ch)
    {
        (Some(c), &rest[ch.len_utf8()..])
    } else {
        (None, rest)
    };
    let (val, end_idx, _) = scan_number(num_str, 0, cur.is_none())?;
    if end_idx != num_str.len() {
        return None;
    }
    Some((if neg { -val } else { val }, cur))
}

/// Parse a committed ghost RHS (`30%`, `2h 15m`, `96.56 km/h`, `0xff`, `2027-01-04`, `$1,870`)
/// preserving `%`, `Duration`, `Date`, `Currency`, and unit-bearing results for `vars`/`ans`.
fn parse_committed_value(rhs_raw: &str) -> Option<MathVal> {
    let trimmed = rhs_raw
        .trim()
        .strip_prefix('≈')
        .unwrap_or(rhs_raw)
        .trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(pct_num) = trimmed.strip_suffix('%')
        && let Some((v, None)) = parse_standalone_item_number(pct_num)
    {
        return Some(MathVal::Percent(v));
    }
    if let Some(days) = parse_iso_date(trimmed) {
        return Some(MathVal::Date(days));
    }
    if let Some((secs, has_days)) = parse_duration_atom(trimmed) {
        return Some(MathVal::Duration(secs, has_days));
    }
    if let Some((v, cur)) = parse_standalone_item_number(trimmed) {
        return Some(MathVal::Scalar(v, cur));
    }
    // Number + unit result (e.g. `96.56 km/h`, `22.22 °C`, `8 fl oz`, `1,076.39 sq ft`)
    let words: Vec<&str> = trimmed.split_whitespace().collect();
    if words.len() >= 2 {
        let (num_str, unit_str) = if words.len() == 3 {
            (words[0], format!("{} {}", words[1], words[2]))
        } else if words.len() == 2 {
            (words[0], words[1].to_string())
        } else {
            return None;
        };
        if let Some((v, None)) = parse_standalone_item_number(num_str)
            && let Some(unit) = lookup_unit(&unit_str)
        {
            if unit.dim == Dim::Time {
                return Some(MathVal::Duration(v * unit.to_base, unit.to_base >= 86_400.0));
            }
            return Some(MathVal::Scalar(v, None));
        }
    } else if words.len() == 1
        && let Some((num_part, unit_part)) = split_attached_number_unit(words[0])
        && let Some((v, None)) = parse_standalone_item_number(num_part)
        && lookup_unit(unit_part).is_some()
    {
        return Some(MathVal::Scalar(v, None));
    }
    None
}

fn extract_line_item_number(raw: &str, mode: MarkupMode) -> Option<(f64, Option<Currency>)> {
    if contains_url_scheme(raw) {
        return None;
    }
    let (stripped, _) = strip_list_prefix(raw, mode);
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(item) = parse_standalone_item_number(trimmed) {
        return Some(item);
    }
    let mut split_byte: Option<usize> = None;
    for (idx, ch) in trimmed.char_indices() {
        if matches!(ch, ':' | ';' | '—' | '–' | '|') {
            split_byte = Some(idx + ch.len_utf8());
        }
    }
    if let Some(byte_pos) = split_byte
        && let Some(item) = parse_standalone_item_number(trimmed[byte_pos..].trim())
    {
        return Some(item);
    }
    let last_tok = trimmed.split_whitespace().last()?;
    parse_standalone_item_number(last_tok)
}

fn push_assignment_span(
    spans: &mut Vec<HighlightSpan>,
    line: &LineSlice<'_>,
    var_byte_start: usize,
    var_byte_len: usize,
) -> bool {
    if var_byte_len == 0 {
        return false;
    }
    if spans.len() >= MAX_SPANS {
        return true;
    }
    let start_u16 = line
        .utf16_start
        .saturating_add(byte_to_utf16(line.content, var_byte_start));
    let end_u16 = line
        .utf16_start
        .saturating_add(byte_to_utf16(line.content, var_byte_start + var_byte_len));
    let len_u16 = end_u16.saturating_sub(start_u16);
    if len_u16 == 0 {
        return false;
    }
    spans.push(HighlightSpan {
        utf16_start: start_u16,
        utf16_len: len_u16,
        kind: SpanKind::MathAssignment,
        target_url: None,
    });
    false
}

struct EvalState<'a> {
    mode: MarkupMode,
    vars: HashMap<String, MathVal>,
    ghosts: Vec<MathGhost>,
    spans: Vec<HighlightSpan>,
    records: Vec<LineRecord>,
    last_result: Option<MathVal>,
    truncated: bool,
    md_fence: Option<(u8, usize)>,
    org_block_type: Option<&'a str>,
}

impl<'a> EvalState<'a> {
    fn new(mode: MarkupMode, line_count: usize) -> Self {
        Self {
            mode,
            vars: HashMap::new(),
            ghosts: Vec::new(),
            spans: Vec::new(),
            records: Vec::with_capacity(line_count),
            last_result: None,
            truncated: false,
            md_fence: None,
            org_block_type: None,
        }
    }

    fn bind_var(&mut self, name: &str, val: MathVal) {
        let key = name.to_ascii_lowercase();
        if self.vars.contains_key(&key) || self.vars.len() < MAX_VARIABLES {
            self.vars.insert(key, val);
        }
    }

    fn push_ghost(
        &mut self,
        line: u32,
        utf16_offset: u32,
        utf16_replace_len: u32,
        formatted: &str,
        is_approximate: bool,
    ) {
        self.ghosts.push(MathGhost {
            line,
            utf16_offset,
            utf16_replace_len,
            formatted_result: truncate_utf8(formatted, 128),
            is_approximate,
        });
    }

    fn try_track_code_block(&mut self, trimmed: &'a str) -> bool {
        match self.mode {
            MarkupMode::Markdown => {
                if let Some((f_byte, f_len)) = self.md_fence {
                    if is_md_fence_close(trimmed, f_byte, f_len) {
                        self.md_fence = None;
                    }
                    self.records.push(LineRecord { item: None, is_barrier: true });
                    return true;
                }
                if let Some(fence) = parse_md_fence_open(trimmed) {
                    self.md_fence = Some(fence);
                    self.records.push(LineRecord { item: None, is_barrier: true });
                    return true;
                }
            }
            MarkupMode::Org => {
                if let Some(block_type) = self.org_block_type {
                    if is_org_block_end(trimmed, block_type) {
                        self.org_block_type = None;
                    }
                    self.records.push(LineRecord { item: None, is_barrier: true });
                    return true;
                }
                if let Some(block_type) = parse_org_block_open(trimmed)
                    && (block_type.eq_ignore_ascii_case("src")
                        || block_type.eq_ignore_ascii_case("example")
                        || block_type.eq_ignore_ascii_case("verbatim")
                        || block_type.eq_ignore_ascii_case("export"))
                {
                    self.org_block_type = Some(block_type);
                    self.records.push(LineRecord { item: None, is_barrier: true });
                    return true;
                }
            }
            MarkupMode::Plain => {}
        }
        false
    }

    fn eval_assign_rhs(&self, rhs: &str) -> Option<MathVal> {
        if let Some(eval) = eval_arithmetic(rhs, &self.vars, self.last_result) {
            return Some(eval.val);
        }
        if let Some((secs, has_days)) = eval_duration_expr(rhs, &self.vars, self.last_result)
            .or_else(|| parse_duration_atom(rhs))
        {
            return Some(MathVal::Duration(secs, has_days));
        }
        if let Some((_, val)) = eval_date_expr(rhs, &self.vars, self.last_result) {
            return Some(val);
        }
        if let Some(days) = parse_iso_date(rhs) {
            return Some(MathVal::Date(days));
        }
        None
    }

    fn try_vertical_agg(
        &mut self,
        clause: &str,
        line_index: u32,
        utf16_offset: u32,
        trailing_u16: u32,
    ) -> Option<LineRecord> {
        if !is_agg_keyword(clause) {
            return None;
        }
        let lower = clause.to_ascii_lowercase();
        if self.vars.contains_key(&lower) {
            return None;
        }
        let mut collected: Vec<(f64, Option<Currency>)> = Vec::new();
        for prev in self.records.iter().rev() {
            if prev.is_barrier {
                break;
            }
            if let Some(item) = prev.item {
                collected.push(item);
            }
        }
        if collected.is_empty() {
            return None;
        }
        let sum: f64 = collected.iter().map(|(v, _)| *v).sum();
        let val_num = if matches!(lower.as_str(), "avg" | "average") {
            sum / (collected.len() as f64)
        } else {
            sum
        };
        let first_cur = collected[0].1;
        let shared_cur = if first_cur.is_some() && collected.iter().all(|(_, c)| *c == first_cur) {
            first_cur
        } else {
            None
        };
        let agg_val = MathVal::Scalar(val_num, shared_cur);
        let (formatted, was_rounded) = format_math_val(agg_val)?;
        self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
        self.last_result = Some(agg_val);
        Some(LineRecord {
            item: Some((val_num, shared_cur)),
            is_barrier: true,
        })
    }

    fn eval_trailing_eq_line(&mut self, line: &LineSlice<'_>, trimmed_end: &str, lhs: &str) {
        if lhs.ends_with(['=', '!', '<', '>']) {
            self.records.push(LineRecord { item: None, is_barrier: false });
            return;
        }
        if self.ghosts.len() >= MAX_GHOSTS {
            self.truncated = true;
            self.records.push(LineRecord { item: None, is_barrier: false });
            return;
        }

        let eq_end_byte = trimmed_end.len();
        let eq_u16 = byte_to_utf16(line.content, eq_end_byte);
        let utf16_offset = line.utf16_start.saturating_add(eq_u16);
        let trailing_u16 = line.content_utf16_len.saturating_sub(eq_u16);

        // 0. Single-line assign + evaluate (`total = 45 + 18=`, `d = 1h 30m + 45m=`)
        let (stripped_lhs, strip_offset) = strip_list_prefix(lhs, self.mode);
        if let Some((var_part, rhs_part)) = stripped_lhs.split_once('=')
            && !rhs_part.contains('=')
        {
            let var_trimmed = var_part.trim();
            let rhs_trimmed = rhs_part.trim();
            if is_valid_var_name(var_trimmed)
                && !rhs_trimmed.is_empty()
                && let Some(val) = self.eval_assign_rhs(rhs_trimmed)
                && let Some((formatted, was_rounded)) = format_math_val(val)
            {
                self.bind_var(var_trimmed, val);
                let var_lead_ws = var_part.len() - var_part.trim_start().len();
                self.truncated |= push_assignment_span(
                    &mut self.spans,
                    line,
                    strip_offset + var_lead_ws,
                    var_trimmed.len(),
                );
                self.push_ghost(line.index, utf16_offset, trailing_u16, &formatted, was_rounded);
                self.last_result = Some(val);
                let item = match val {
                    MathVal::Scalar(v, c) => Some((v, c)),
                    _ => None,
                };
                self.records.push(LineRecord { item, is_barrier: false });
                return;
            }
        }

        let mut line_record = LineRecord { item: None, is_barrier: false };
        for clause in candidate_clauses(lhs, self.mode) {
            if let Some(rec) = self.eval_single_clause(clause, line.index, utf16_offset, trailing_u16)
            {
                line_record = rec;
                break;
            }
        }
        self.records.push(line_record);
    }

    fn eval_single_clause(
        &mut self,
        clause: &str,
        line_index: u32,
        utf16_offset: u32,
        trailing_u16: u32,
    ) -> Option<LineRecord> {
        if let Some(rec) = self.try_vertical_agg(clause, line_index, utf16_offset, trailing_u16) {
            return Some(rec);
        }
        if let Some((formatted, num)) = eval_base_conversion(clause, &self.vars, self.last_result) {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, false);
            self.last_result = Some(MathVal::Scalar(num, None));
            return Some(LineRecord { item: Some((num, None)), is_barrier: false });
        }
        if let Some((raw_num, unit_label, dim)) =
            eval_conversion(clause, &self.vars, self.last_result)
        {
            let num = if raw_num == 0.0 { 0.0 } else { raw_num };
            let max_dec = if num != 0.0 && num.abs() < 1.0 { 6 } else { 2 };
            let (num_str, was_rounded) = format_number(num, max_dec);
            let formatted = format!("{num_str} {unit_label}");
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
            self.last_result = Some(if dim == Dim::Time {
                let secs = lookup_unit(unit_label).map_or(num, |u| num * u.to_base);
                MathVal::Duration(secs, unit_label == "day" || unit_label == "wk")
            } else {
                MathVal::Scalar(num, None)
            });
            return Some(LineRecord { item: Some((num, None)), is_barrier: false });
        }
        if let Some((formatted, val)) = eval_date_expr(clause, &self.vars, self.last_result) {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, false);
            self.last_result = Some(val);
            return Some(LineRecord { item: None, is_barrier: false });
        }
        if let Some((secs, has_days)) = eval_duration_expr(clause, &self.vars, self.last_result)
            && let Some((formatted, was_rounded)) = format_duration(secs, has_days)
        {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
            self.last_result = Some(MathVal::Duration(secs, has_days));
            return Some(LineRecord { item: None, is_barrier: false });
        }
        if let Some(eval) = eval_arithmetic(clause, &self.vars, self.last_result)
            && eval.is_triggerable()
            && let Some((formatted, was_rounded)) = format_math_val(eval.val)
        {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
            self.last_result = Some(eval.val);
            let item = match eval.val {
                MathVal::Scalar(v, c) => Some((v, c)),
                _ => None,
            };
            return Some(LineRecord { item, is_barrier: false });
        }
        None
    }

    fn eval_non_trailing_eq_line(&mut self, line: &LineSlice<'_>) {
        let raw = line.content;
        let (stripped_raw, strip_offset) = strip_list_prefix(raw, self.mode);
        let mut line_record = LineRecord { item: None, is_barrier: false };

        if let Some((lhs_var, rhs_expr)) = stripped_raw.split_once('=') {
            if !rhs_expr.contains('=') {
                self.handle_single_eq_line(line, lhs_var, rhs_expr, strip_offset, &mut line_record);
            } else if let Some((before_last, committed_rhs)) = stripped_raw.rsplit_once('=')
                && let Some(committed) = parse_committed_value(committed_rhs)
            {
                // Committed assign+eval (`var = expr = result`): preserve %, Duration, Currency, Date.
                let mut bound_val = committed;
                if let Some((var_part, mid_expr)) = before_last.split_once('=') {
                    let name = var_part.trim();
                    let mid = mid_expr.trim();
                    if is_valid_var_name(name) {
                        if let Some(re_eval) = self.eval_assign_rhs(mid) {
                            bound_val = re_eval;
                        }
                        self.bind_var(name, bound_val);
                        let var_lead_ws = var_part.len() - var_part.trim_start().len();
                        self.truncated |= push_assignment_span(
                            &mut self.spans,
                            line,
                            strip_offset + var_lead_ws,
                            name.len(),
                        );
                    }
                }
                self.last_result = Some(bound_val);
                if let MathVal::Scalar(v, c) = bound_val {
                    line_record.item = Some((v, c));
                }
            }
        } else {
            line_record.item = extract_line_item_number(raw, self.mode);
        }

        self.records.push(line_record);
    }

    fn handle_single_eq_line(
        &mut self,
        line: &LineSlice<'_>,
        lhs_var: &str,
        rhs_expr: &str,
        strip_offset: usize,
        line_record: &mut LineRecord,
    ) {
        let name = lhs_var.trim();
        let rhs = rhs_expr.trim();
        if rhs.is_empty() {
            return;
        }

        // Check committed aggregation (`sum = 30`, `total = $1,870`, `avg = 31`) BEFORE var binding!
        if is_agg_keyword(name)
            && let Some(committed) = parse_committed_value(rhs)
        {
            self.last_result = Some(committed);
            let item = match committed {
                MathVal::Scalar(v, c) => Some((v, c)),
                _ => None,
            };
            *line_record = LineRecord { item, is_barrier: true };
            return;
        }

        // Variable assignment (`rent = 1850`, `tax = 8.25%`, `d = 1h 30m`)
        if is_valid_var_name(name)
            && let Some(val) = self.eval_assign_rhs(rhs)
        {
            self.bind_var(name, val);
            let var_lead_ws = lhs_var.len() - lhs_var.trim_start().len();
            self.truncated |= push_assignment_span(
                &mut self.spans,
                line,
                strip_offset + var_lead_ws,
                name.len(),
            );
            if let MathVal::Scalar(v, c) = val {
                line_record.item = Some((v, c));
            }
            return;
        }

        // Committed calculation (`45 + 18 = 63`, `10% + 20% = 30%`, `1h 30m + 45m = 2h 15m`, `60mph to km/h = 96.56 km/h`)
        if let Some(committed) = parse_committed_value(rhs) {
            let lhs_valid_math = candidate_clauses(lhs_var, self.mode).into_iter().any(|c| {
                eval_arithmetic(c, &self.vars, self.last_result).is_some()
                    || eval_conversion(c, &self.vars, self.last_result).is_some()
                    || eval_base_conversion(c, &self.vars, self.last_result).is_some()
                    || eval_duration_expr(c, &self.vars, self.last_result).is_some()
                    || eval_date_expr(c, &self.vars, self.last_result).is_some()
            });
            if lhs_valid_math {
                self.last_result = Some(committed);
                if let MathVal::Scalar(v, c) = committed {
                    line_record.item = Some((v, c));
                }
            }
        }
    }
}

/// Evaluate all lines top-down for variable assignments, trailing-`=` math ghosts,
/// and `math_assignment` highlight spans.
pub fn evaluate_lines(
    lines: &[LineSlice<'_>],
    mode: MarkupMode,
) -> (Vec<MathGhost>, Vec<HighlightSpan>, bool) {
    let mut state = EvalState::new(mode, lines.len());

    for line in lines {
        let raw = line.content;
        let trimmed = raw.trim();

        if state.try_track_code_block(trimmed) {
            continue;
        }
        if trimmed.is_empty() || is_heading_or_rule(raw, mode) {
            state.records.push(LineRecord { item: None, is_barrier: true });
            continue;
        }
        if contains_url_scheme(raw) {
            state.records.push(LineRecord { item: None, is_barrier: false });
            continue;
        }

        let trimmed_end = raw.trim_end_matches([' ', '\t']);
        if let Some(lhs) = trimmed_end.strip_suffix('=') {
            state.eval_trailing_eq_line(line, trimmed_end, lhs);
        } else {
            state.eval_non_trailing_eq_line(line);
        }
    }

    (state.ghosts, state.spans, state.truncated)
}
