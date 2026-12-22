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
use parser::{Tok, eval_arithmetic, lookup_var_ci, scan_number};
use units::{
    Dim, eval_base_conversion, eval_conversion, eval_date_expr, eval_duration_expr, lookup_unit,
    lookup_unit_two_words, parse_duration_atom, parse_iso_date, split_attached_number_unit,
    split_to_or_in,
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum AggCurrency {
    Unset,
    Same(Currency),
    Mixed,
}

/// Strict `O(1)` time & `O(1)` memory running accumulator for vertical `sum=`/`avg=` blocks.
#[derive(Debug, Clone, Copy)]
struct RunningAgg {
    sum: f64,
    count: u32,
    currency: AggCurrency,
}

impl RunningAgg {
    const fn new() -> Self {
        Self {
            sum: 0.0,
            count: 0,
            currency: AggCurrency::Unset,
        }
    }

    const fn reset(&mut self) {
        self.sum = 0.0;
        self.count = 0;
        self.currency = AggCurrency::Unset;
    }

    fn push(&mut self, value: f64, cur: Option<Currency>) {
        self.sum += value;
        self.count = self.count.saturating_add(1);
        self.currency = match (self.currency, cur) {
            (AggCurrency::Unset, Some(c)) => AggCurrency::Same(c),
            (AggCurrency::Same(existing), Some(c)) if existing == c => AggCurrency::Same(existing),
            _ => AggCurrency::Mixed,
        };
    }

    const fn shared_currency(&self) -> Option<Currency> {
        match self.currency {
            AggCurrency::Same(c) => Some(c),
            AggCurrency::Unset | AggCurrency::Mixed => None,
        }
    }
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
            if let Some(stripped) = rest.strip_prefix([' ', '\t']) {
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

fn candidate_clauses_from_stripped(stripped: &str) -> ([&str; 3], usize) {
    let mut out = [""; 3];
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        return (out, 0);
    }
    out[0] = trimmed;
    let mut len = 1usize;

    if let Some(first_ch) = trimmed.chars().next()
        && !first_ch.is_ascii()
        && Currency::from_char(first_ch).is_none()
        && let Some(ws_idx) = trimmed.find(char::is_whitespace)
    {
        let after = trimmed[ws_idx..].trim_start();
        if !after.is_empty() && !out[..len].contains(&after) {
            out[len] = after;
            len += 1;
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
        if !after.is_empty() && !out[..len].contains(&after) {
            out[len] = after;
            len += 1;
        }
    }

    (out, len)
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
/// Never misparses space-separated `"<n> m"` (meters) as minutes; respects `expected_dim` when known.
fn parse_committed_value(rhs_raw: &str, expected_dim: Option<Dim>) -> Option<MathVal> {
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
    let allow_duration = expected_dim.is_none_or(|d| d == Dim::Time);
    if allow_duration
        && !trimmed.split_whitespace().any(|w| w == "m")
        && let Some((secs, has_days)) = parse_duration_atom(trimmed)
    {
        return Some(MathVal::Duration(secs, has_days));
    }
    if let Some((v, cur)) = parse_standalone_item_number(trimmed) {
        return Some(MathVal::Scalar(v, cur));
    }
    // Number + unit result (e.g. `96.56 km/h`, `22.22 °C`, `8 fl oz`, `1,076.39 sq ft`, `3.05 m`)
    let mut words = [""; 3];
    let mut word_count = 0usize;
    for w in trimmed.split_whitespace() {
        if word_count >= 3 {
            return None;
        }
        words[word_count] = w;
        word_count += 1;
    }
    if word_count >= 2 {
        let unit_opt = if word_count == 3 {
            lookup_unit_two_words(words[1], words[2])
        } else {
            lookup_unit(words[1])
        };
        if let Some((v, None)) = parse_standalone_item_number(words[0])
            && let Some(unit) = unit_opt
        {
            if unit.dim == Dim::Time && allow_duration {
                let secs = v * unit.to_base;
                return secs
                    .is_finite()
                    .then_some(MathVal::Duration(secs, unit.to_base >= 86_400.0));
            }
            return Some(MathVal::Scalar(v, None));
        }
    } else if word_count == 1
        && let Some((num_part, unit_part)) = split_attached_number_unit(words[0])
        && let Some((v, None)) = parse_standalone_item_number(num_part)
        && lookup_unit(unit_part).is_some()
    {
        return Some(MathVal::Scalar(v, None));
    }
    None
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CommittedLhs {
    Invalid,
    Math,
    Unit(Dim),
}

fn resolve_committed_with_dim(rhs: &str, mut committed: MathVal, lhs: CommittedLhs) -> MathVal {
    if let CommittedLhs::Unit(dim) = lhs
        && dim != Dim::Time
        && matches!(committed, MathVal::Duration(_, _))
        && let Some(scalar) = parse_committed_value(rhs, Some(dim))
    {
        committed = scalar;
    }
    committed
}

#[inline]
const fn is_line_item_tail_byte(b: u8) -> bool {
    matches!(
        b,
        b'0'..=b'9' | b'a'..=b'f' | b'A'..=b'F' | b'k' | b'K' | b'M' | b'.' | b',' | b';'
    )
}

/// Extract a standalone trailing line-item number from a list-prefix-stripped non-URL line.
fn extract_line_item_number(stripped: &str) -> Option<(f64, Option<Currency>)> {
    let trimmed_end = stripped.trim_end();
    let last_b = *trimmed_end.as_bytes().last()?;
    if !is_line_item_tail_byte(last_b) {
        return None;
    }
    let last_tok = trimmed_end.split_whitespace().next_back()?;
    if let Some(item) = parse_standalone_item_number(last_tok) {
        return Some(item);
    }
    // Handle delimiters glued directly before the number (e.g. `Rent:$1,200`, `Item—45`).
    let (idx, ch) = last_tok
        .char_indices()
        .rev()
        .find(|&(_, ch)| matches!(ch, ':' | ';' | '—' | '–' | '|'))?;
    if ch == ':' && idx > 0 && last_tok.as_bytes()[idx - 1].is_ascii_digit() {
        return None;
    }
    let split_byte = idx + ch.len_utf8();
    parse_standalone_item_number(&last_tok[split_byte..])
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
    agg: RunningAgg,
    last_result: Option<MathVal>,
    truncated: bool,
    has_date_var: bool,
    md_fence: Option<(u8, usize)>,
    org_block_type: Option<&'a str>,
    in_org_properties: bool,
    tok_buf: Vec<Tok<'a>>,
}

impl<'a> EvalState<'a> {
    fn new(mode: MarkupMode) -> Self {
        Self {
            mode,
            vars: HashMap::new(),
            ghosts: Vec::new(),
            spans: Vec::new(),
            agg: RunningAgg::new(),
            last_result: None,
            truncated: false,
            has_date_var: false,
            md_fence: None,
            org_block_type: None,
            in_org_properties: false,
            tok_buf: Vec::new(),
        }
    }

    fn bind_var(&mut self, name: &str, val: MathVal) {
        let key = name.to_ascii_lowercase();
        if self.vars.contains_key(&key) || self.vars.len() < MAX_VARIABLES {
            if matches!(val, MathVal::Date(_)) {
                self.has_date_var = true;
            }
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

    fn try_track_code_block(&mut self, raw: &'a str, trimmed: &'a str) -> bool {
        match self.mode {
            MarkupMode::Markdown => {
                if let Some((f_byte, f_len)) = self.md_fence {
                    if is_md_fence_close(trimmed, f_byte, f_len) {
                        self.md_fence = None;
                    }
                    self.agg.reset();
                    return true;
                }
                if let Some(fence) = parse_md_fence_open(trimmed) {
                    self.md_fence = Some(fence);
                    self.agg.reset();
                    return true;
                }
            }
            MarkupMode::Org => {
                if let Some(block_type) = self.org_block_type {
                    if is_org_block_end(trimmed, block_type) {
                        self.org_block_type = None;
                    }
                    self.agg.reset();
                    return true;
                }
                if let Some(block_type) = parse_org_block_open(trimmed)
                    && (block_type.eq_ignore_ascii_case("src")
                        || block_type.eq_ignore_ascii_case("example")
                        || block_type.eq_ignore_ascii_case("verbatim")
                        || block_type.eq_ignore_ascii_case("export"))
                {
                    self.org_block_type = Some(block_type);
                    self.agg.reset();
                    return true;
                }
                if self.in_org_properties {
                    let stars = raw.bytes().take_while(|&b| b == b'*').count();
                    if (1..=12).contains(&stars) && raw.as_bytes().get(stars) == Some(&b' ') {
                        self.in_org_properties = false;
                    } else {
                        if trimmed.eq_ignore_ascii_case(":end:") {
                            self.in_org_properties = false;
                        }
                        self.agg.reset();
                        return true;
                    }
                }
                if trimmed.eq_ignore_ascii_case(":properties:") {
                    self.in_org_properties = true;
                    self.agg.reset();
                    return true;
                }
                if trimmed.starts_with("#+") {
                    self.agg.reset();
                    return true;
                }
            }
            MarkupMode::Plain => {}
        }
        false
    }

    fn eval_assign_rhs(&mut self, rhs: &'a str) -> Option<MathVal> {
        let bytes = rhs.as_bytes();
        let first = *bytes.first()?;
        if first < 0x80
            && !matches!(
                first,
                b'0'..=b'9'
                    | b'.'
                    | b'+'
                    | b'-'
                    | b'('
                    | b'$'
                    | b'a'..=b'z'
                    | b'A'..=b'Z'
                    | b'_'
            )
        {
            return None;
        }
        // Fast path for bare single-word identifier RHS (`key = val`, `x = prev`, `a = pi`).
        if (first.is_ascii_alphabetic() || first == b'_')
            && bytes[1..]
                .iter()
                .all(|b| b.is_ascii_alphanumeric() || *b == b'_')
        {
            if rhs.eq_ignore_ascii_case("pi") {
                return Some(MathVal::Scalar(std::f64::consts::PI, None));
            }
            if let Some(bound) = lookup_var_ci(&self.vars, rhs) {
                return Some(bound);
            }
            if rhs.eq_ignore_ascii_case("ans") || rhs.eq_ignore_ascii_case("prev") {
                return self.last_result;
            }
            return None;
        }

        if let Some((_, val)) =
            eval_date_expr(rhs, &self.vars, self.last_result, self.has_date_var)
        {
            return Some(val);
        }
        if let Some(eval) = eval_arithmetic(rhs, &self.vars, self.last_result, &mut self.tok_buf) {
            return Some(eval.val);
        }
        if let Some((secs, has_days)) =
            eval_duration_expr(rhs, &self.vars, self.last_result, &mut self.tok_buf).or_else(|| {
                if first.is_ascii_alphabetic() || matches!(first, b'_' | b'$') {
                    None
                } else {
                    parse_duration_atom(rhs)
                }
            })
        {
            return Some(MathVal::Duration(secs, has_days));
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
    ) -> bool {
        let (key, is_avg) = if clause.eq_ignore_ascii_case("sum") {
            ("sum", false)
        } else if clause.eq_ignore_ascii_case("total") {
            ("total", false)
        } else if clause.eq_ignore_ascii_case("avg") {
            ("avg", true)
        } else if clause.eq_ignore_ascii_case("average") {
            ("average", true)
        } else {
            return false;
        };
        if self.vars.contains_key(key) {
            return false;
        }
        if self.agg.count == 0 {
            self.agg.reset();
            return false;
        }
        let val_num = if is_avg {
            self.agg.sum / f64::from(self.agg.count)
        } else {
            self.agg.sum
        };
        if !val_num.is_finite() {
            self.agg.reset();
            return false;
        }
        let shared_cur = self.agg.shared_currency();
        let agg_val = MathVal::Scalar(val_num, shared_cur);
        let Some((formatted, was_rounded)) = format_math_val(agg_val) else {
            return false;
        };
        self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
        self.last_result = Some(agg_val);
        self.agg.reset();
        true
    }

    fn eval_trailing_eq_line(&mut self, line: &LineSlice<'a>, trimmed_end: &'a str, lhs: &'a str) {
        if lhs.ends_with(['=', '!', '<', '>']) {
            return;
        }
        if self.ghosts.len() >= MAX_GHOSTS {
            self.truncated = true;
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
                if let MathVal::Scalar(v, c) = val {
                    self.agg.push(v, c);
                }
                return;
            }
        }

        let (clauses, clause_len) = candidate_clauses_from_stripped(stripped_lhs);
        for &clause in &clauses[..clause_len] {
            if self.eval_single_clause(clause, line.index, utf16_offset, trailing_u16) {
                break;
            }
        }
    }

    fn eval_single_clause(
        &mut self,
        clause: &'a str,
        line_index: u32,
        utf16_offset: u32,
        trailing_u16: u32,
    ) -> bool {
        if self.try_vertical_agg(clause, line_index, utf16_offset, trailing_u16) {
            return true;
        }
        if let Some((lhs_raw, rhs_raw)) = split_to_or_in(clause) {
            if let Some((formatted, num)) = eval_base_conversion(
                lhs_raw,
                rhs_raw,
                &self.vars,
                self.last_result,
                &mut self.tok_buf,
            ) {
                self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, false);
                self.last_result = Some(MathVal::Scalar(num, None));
                self.agg.push(num, None);
                return true;
            }
            if let Some((raw_num, unit_label, dim)) = eval_conversion(
                lhs_raw,
                rhs_raw,
                &self.vars,
                self.last_result,
                &mut self.tok_buf,
            ) {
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
                if dim != Dim::Time {
                    self.agg.push(num, None);
                }
                return true;
            }
        }
        if let Some((formatted, val)) =
            eval_date_expr(clause, &self.vars, self.last_result, self.has_date_var)
        {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, false);
            self.last_result = Some(val);
            return true;
        }
        if let Some(eval) = eval_arithmetic(clause, &self.vars, self.last_result, &mut self.tok_buf)
            && eval.is_triggerable()
            && let Some((formatted, was_rounded)) = format_math_val(eval.val)
        {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
            self.last_result = Some(eval.val);
            if let MathVal::Scalar(v, c) = eval.val {
                self.agg.push(v, c);
            }
            return true;
        }
        if let Some((secs, has_days)) =
            eval_duration_expr(clause, &self.vars, self.last_result, &mut self.tok_buf)
            && let Some((formatted, was_rounded)) = format_duration(secs, has_days)
        {
            self.push_ghost(line_index, utf16_offset, trailing_u16, &formatted, was_rounded);
            self.last_result = Some(MathVal::Duration(secs, has_days));
            return true;
        }
        false
    }

    fn classify_committed_lhs(&mut self, lhs: &'a str) -> CommittedLhs {
        let (clauses, clause_len) = candidate_clauses_from_stripped(lhs);
        for &c in &clauses[..clause_len] {
            if let Some((l, r)) = split_to_or_in(c) {
                if let Some((_, _, dim)) =
                    eval_conversion(l, r, &self.vars, self.last_result, &mut self.tok_buf)
                {
                    return CommittedLhs::Unit(dim);
                }
                if eval_base_conversion(l, r, &self.vars, self.last_result, &mut self.tok_buf)
                    .is_some()
                {
                    return CommittedLhs::Math;
                }
            }
            if eval_arithmetic(c, &self.vars, self.last_result, &mut self.tok_buf).is_some()
                || eval_date_expr(c, &self.vars, self.last_result, self.has_date_var).is_some()
            {
                return CommittedLhs::Math;
            }
            if eval_duration_expr(c, &self.vars, self.last_result, &mut self.tok_buf).is_some() {
                return CommittedLhs::Unit(Dim::Time);
            }
        }
        CommittedLhs::Invalid
    }

    fn eval_non_trailing_eq_line(&mut self, line: &LineSlice<'a>) {
        let raw = line.content;
        let (stripped_raw, strip_offset) = strip_list_prefix(raw, self.mode);

        if let Some((lhs_var, rhs_expr)) = stripped_raw.split_once('=') {
            if !rhs_expr.contains('=') {
                self.handle_single_eq_line(line, lhs_var, rhs_expr, strip_offset);
            } else if let Some((before_last, committed_rhs)) = stripped_raw.rsplit_once('=')
                && !before_last.trim_end().ends_with(['=', '!', '<', '>'])
                && let Some(committed) = parse_committed_value(committed_rhs, None)
            {
                // Committed assign+eval (`var = expr = result`): preserve %, Duration, Currency, Date.
                if let Some((var_part, mid_expr)) = before_last.split_once('=')
                    && !mid_expr.contains('=')
                    && is_valid_var_name(var_part.trim())
                    && let Some(re_eval) = self.eval_assign_rhs(mid_expr.trim())
                {
                    let name = var_part.trim();
                    self.bind_var(name, re_eval);
                    let var_lead_ws = var_part.len() - var_part.trim_start().len();
                    self.truncated |= push_assignment_span(
                        &mut self.spans,
                        line,
                        strip_offset + var_lead_ws,
                        name.len(),
                    );
                    self.last_result = Some(re_eval);
                    if let MathVal::Scalar(v, c) = re_eval {
                        self.agg.push(v, c);
                    }
                } else {
                    let lhs_kind = self.classify_committed_lhs(before_last);
                    if lhs_kind != CommittedLhs::Invalid {
                        let final_val =
                            resolve_committed_with_dim(committed_rhs, committed, lhs_kind);
                        self.last_result = Some(final_val);
                        if let MathVal::Scalar(v, c) = final_val {
                            self.agg.push(v, c);
                        }
                    }
                }
            }
        } else if let Some((v, c)) = extract_line_item_number(stripped_raw) {
            self.agg.push(v, c);
        }
    }

    fn handle_single_eq_line(
        &mut self,
        line: &LineSlice<'a>,
        lhs_var: &'a str,
        rhs_expr: &'a str,
        strip_offset: usize,
    ) {
        let name = lhs_var.trim();
        let rhs = rhs_expr.trim();
        if rhs.is_empty() || name.ends_with(['=', '!', '<', '>']) {
            return;
        }

        // Check committed aggregation (`sum = 30`, `Subtotal: sum= 30`, `🔥 sum= 30`, `total = $1,870`, `avg = 31`) BEFORE var binding!
        let (clauses, len) = candidate_clauses_from_stripped(name);
        if clauses[..len]
            .iter()
            .any(|&c| is_agg_keyword(c) && lookup_var_ci(&self.vars, c).is_none())
            && let Some(committed) = parse_committed_value(rhs, None)
        {
            self.last_result = Some(committed);
            self.agg.reset();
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
                self.agg.push(v, c);
            }
            return;
        }

        // Committed calculation (`45 + 18 = 63`, `10% + 20% = 30%`, `1h 30m + 45m = 2h 15m`, `60mph to km/h = 96.56 km/h`)
        if let Some(committed) = parse_committed_value(rhs, None) {
            let lhs_kind = self.classify_committed_lhs(lhs_var);
            if lhs_kind != CommittedLhs::Invalid {
                let final_val = resolve_committed_with_dim(rhs, committed, lhs_kind);
                self.last_result = Some(final_val);
                if let MathVal::Scalar(v, c) = final_val {
                    self.agg.push(v, c);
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
    let mut state = EvalState::new(mode);

    for line in lines {
        let raw = line.content;
        let trimmed = raw.trim();

        if state.try_track_code_block(raw, trimmed) {
            continue;
        }
        if trimmed.is_empty() || is_heading_or_rule(raw, mode) {
            state.agg.reset();
            continue;
        }

        if trimmed.as_bytes().contains(&b'=') {
            if contains_url_scheme(raw) {
                continue;
            }
            let trimmed_end = raw.trim_end_matches([' ', '\t']);
            if let Some(lhs) = trimmed_end.strip_suffix('=') {
                state.eval_trailing_eq_line(line, trimmed_end, lhs);
            } else {
                state.eval_non_trailing_eq_line(line);
            }
        } else if let Some(&last_b) = trimmed.as_bytes().last()
            && is_line_item_tail_byte(last_b)
        {
            let (stripped_raw, _) = strip_list_prefix(raw, mode);
            if let Some((v, c)) = extract_line_item_number(stripped_raw)
                && !contains_url_scheme(raw)
            {
                state.agg.push(v, c);
            }
        }
    }

    (state.ghosts, state.spans, state.truncated)
}
