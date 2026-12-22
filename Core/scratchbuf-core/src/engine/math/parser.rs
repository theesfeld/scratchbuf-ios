// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Arithmetic tokenizer and recursive-descent parser supporting PEMDAS, currency,
//! natural percentages, hex/bin/oct literals (F7.1), and first-class durations (F7.2).

use std::collections::HashMap;

use super::{Currency, MathVal};
use crate::engine::types::MAX_AST_DEPTH;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Tok<'a> {
    Num(f64, Option<Currency>, bool),
    Ident(&'a str),
    Plus,
    Minus,
    Star,
    Slash,
    Caret,
    Percent,
    LParen,
    RParen,
}

pub const EVAL_USED_OP: u8 = 1 << 0;
pub const EVAL_USED_VAR: u8 = 1 << 1;
pub const EVAL_USED_PERCENT: u8 = 1 << 2;
pub const EVAL_USED_RADIX: u8 = 1 << 3;

pub struct EvalOutput {
    pub val: MathVal,
    pub flags: u8,
}

impl EvalOutput {
    pub const fn is_triggerable(&self) -> bool {
        (self.flags & (EVAL_USED_OP | EVAL_USED_VAR | EVAL_USED_PERCENT | EVAL_USED_RADIX)) != 0
    }
}

pub fn is_builtin_func(name: &str) -> bool {
    name.eq_ignore_ascii_case("sqrt")
        || name.eq_ignore_ascii_case("round")
        || name.eq_ignore_ascii_case("abs")
}

/// Zero-allocation case-insensitive lookup into `vars` using a stack `[u8; 32]` buffer.
pub fn lookup_var_ci(vars: &HashMap<String, MathVal>, raw_name: &str) -> Option<MathVal> {
    if vars.is_empty() || raw_name.is_empty() || raw_name.len() > 32 || !raw_name.is_ascii() {
        return None;
    }
    let mut buf = [0u8; 32];
    for (dst, &b) in buf.iter_mut().zip(raw_name.as_bytes()) {
        *dst = b.to_ascii_lowercase();
    }
    let key = std::str::from_utf8(&buf[..raw_name.len()]).ok()?;
    vars.get(key).copied()
}

/// Parse a `0x`/`0b`/`0o` integer literal starting at `start`.
/// Rejects trailing non-radix alphanumeric characters (e.g. `0xZZ`, `0b12`, `0o89`).
fn scan_radix_number(src: &str, start: usize) -> Option<(f64, usize)> {
    let bytes = src.as_bytes();
    if bytes.get(start) != Some(&b'0') || start + 2 >= bytes.len() {
        return None;
    }
    let (radix, valid_digit): (u32, fn(u8) -> bool) = match bytes[start + 1] {
        b'x' | b'X' => (16, |b| b.is_ascii_hexdigit()),
        b'b' | b'B' => {
            // Only treat as binary if followed by '0' or '1' (never steal `0B` billion suffix).
            if !matches!(bytes[start + 2], b'0' | b'1') {
                return None;
            }
            (2, |b| matches!(b, b'0' | b'1'))
        }
        b'o' | b'O' => (8, |b| matches!(b, b'0'..=b'7')),
        _ => return None,
    };

    let digit_start = start + 2;
    let mut i = digit_start;
    while i < bytes.len() && valid_digit(bytes[i]) {
        i += 1;
    }
    if i == digit_start {
        return None;
    }
    // Reject trailing alphanumeric, '_', or '.' so `0x1g`, `0b12`, `0o8` fail cleanly.
    if bytes
        .get(i)
        .is_some_and(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.'))
    {
        return None;
    }
    let parsed = u64::from_str_radix(&src[digit_start..i], radix).ok()?;
    Some((parsed as f64, i))
}

/// Scan a decimal number with strict 3-digit comma validation (no `k`/`M`/`B` suffix).
/// Supports optional scientific notation (`1e-7`, `1e15`, `2.5E+3`) when no commas were seen.
/// Returns `(value, next_byte_index, has_exponent)`.
pub fn scan_decimal_core(src: &str, start: usize) -> Option<(f64, usize, bool)> {
    let bytes = src.as_bytes();
    let mut i = start;
    if i >= bytes.len() || !(bytes[i].is_ascii_digit() || bytes[i] == b'.') {
        return None;
    }

    let mut seen_dot = false;
    let mut seen_comma = false;
    let mut int_digits = 0usize;

    if bytes[i] == b'.' {
        seen_dot = true;
        i += 1;
        if i >= bytes.len() || !bytes[i].is_ascii_digit() {
            return None;
        }
    }

    while i < bytes.len() {
        let c = bytes[i];
        if c.is_ascii_digit() {
            if !seen_dot && !seen_comma {
                int_digits += 1;
            }
            i += 1;
        } else if c == b',' && !seen_dot {
            if (!seen_comma && (int_digits == 0 || int_digits > 3))
                || i + 3 >= bytes.len()
                || !bytes[i + 1].is_ascii_digit()
                || !bytes[i + 2].is_ascii_digit()
                || !bytes[i + 3].is_ascii_digit()
                || bytes.get(i + 4).is_some_and(u8::is_ascii_digit)
            {
                break;
            }
            seen_comma = true;
            i += 4;
        } else if c == b'.' && !seen_dot {
            seen_dot = true;
            i += 1;
        } else {
            break;
        }
    }

    let mut seen_exp = false;
    if !seen_comma && i < bytes.len() && matches!(bytes[i], b'e' | b'E') {
        let mut exp_i = i + 1;
        if exp_i < bytes.len() && matches!(bytes[exp_i], b'+' | b'-') {
            exp_i += 1;
        }
        let exp_digits_start = exp_i;
        while exp_i < bytes.len() && bytes[exp_i].is_ascii_digit() {
            exp_i += 1;
        }
        if exp_i > exp_digits_start && bytes.get(exp_i) != Some(&b'.') {
            i = exp_i;
            seen_exp = true;
        }
    }

    let raw = &src[start..i];
    let num = if seen_comma {
        raw.replace(',', "").parse::<f64>().ok()?
    } else {
        raw.parse::<f64>().ok()?
    };
    if !num.is_finite() {
        return None;
    }
    Some((num, i, seen_exp))
}

/// Parse an entire string as a strict decimal number (with optional leading `-`/`+` and valid 3-digit commas).
pub fn parse_strict_decimal(s: &str) -> Option<f64> {
    let trimmed = s.trim();
    if trimmed.is_empty() {
        return None;
    }
    let (neg, rest) = if let Some(r) = trimmed.strip_prefix('-') {
        (true, r)
    } else if let Some(r) = trimmed.strip_prefix('−') {
        (true, r)
    } else if let Some(r) = trimmed.strip_prefix('+') {
        (false, r)
    } else {
        (false, trimmed)
    };
    let (val, end, _) = scan_decimal_core(rest, 0)?;
    if end != rest.len() {
        return None;
    }
    Some(if neg { -val } else { val })
}

/// Parse a numeric literal starting at `start`, supporting `0x`/`0b`/`0o` radix literals,
/// strict 3-digit comma groups, and optional `k`/`K`/`M`/`B` suffixes.
/// Returns `(value, next_byte_index, is_radix_literal)`.
pub fn scan_number(src: &str, start: usize, allow_radix: bool) -> Option<(f64, usize, bool)> {
    if allow_radix && let Some((num, end)) = scan_radix_number(src, start) {
        return Some((num, end, true));
    }
    let (mut num, mut i, seen_exp) = scan_decimal_core(src, start)?;
    let bytes = src.as_bytes();
    if !seen_exp && i < bytes.len() {
        let next_is_ident = bytes
            .get(i + 1)
            .is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_');
        if !next_is_ident {
            match bytes[i] {
                b'k' | b'K' => {
                    num *= 1_000.0;
                    i += 1;
                }
                b'M' => {
                    num *= 1_000_000.0;
                    i += 1;
                }
                b'B' => {
                    num *= 1_000_000_000.0;
                    i += 1;
                }
                _ => {}
            }
        }
    }
    if !num.is_finite() {
        return None;
    }
    Some((num, i, false))
}

fn tokenize_non_ascii(src: &str, i: usize, tokens: &mut Vec<Tok<'_>>) -> Option<usize> {
    let ch = src[i..].chars().next()?;
    let next = i + ch.len_utf8();
    if ch.is_whitespace() {
        return Some(next);
    }
    if let Some(cur) = Currency::from_char(ch) {
        let (num, next_i, _) = scan_number(src, next, false)?;
        tokens.push(Tok::Num(num, Some(cur), false));
        return Some(next_i);
    }
    match ch {
        '−' => tokens.push(Tok::Minus),
        '×' => tokens.push(Tok::Star),
        '÷' => tokens.push(Tok::Slash),
        _ => return None,
    }
    Some(next)
}

fn tokenize_into<'a>(src: &'a str, tokens: &mut Vec<Tok<'a>>) -> bool {
    tokens.clear();
    let bytes = src.as_bytes();
    let mut i = 0usize;
    let mut iter_guard = 0usize;

    while i < bytes.len() {
        iter_guard += 1;
        if iter_guard > 2_048 {
            return false;
        }
        let b = bytes[i];
        if b >= 0x80 {
            let Some(next_i) = tokenize_non_ascii(src, i, tokens) else {
                return false;
            };
            i = next_i;
            continue;
        }
        if b.is_ascii_whitespace() || b == 0x0B {
            i += 1;
            continue;
        }
        match b {
            b'$' => {
                let Some((num, next_i, _)) = scan_number(src, i + 1, false) else {
                    return false;
                };
                tokens.push(Tok::Num(num, Some(Currency::Usd), false));
                i = next_i;
            }
            b'+' => {
                tokens.push(Tok::Plus);
                i += 1;
            }
            b'-' => {
                tokens.push(Tok::Minus);
                i += 1;
            }
            b'*' => {
                tokens.push(Tok::Star);
                i += 1;
            }
            b'/' => {
                tokens.push(Tok::Slash);
                i += 1;
            }
            b'^' => {
                tokens.push(Tok::Caret);
                i += 1;
            }
            b'%' => {
                tokens.push(Tok::Percent);
                i += 1;
            }
            b'(' => {
                tokens.push(Tok::LParen);
                i += 1;
            }
            b')' => {
                tokens.push(Tok::RParen);
                i += 1;
            }
            b'0'..=b'9' | b'.' => {
                let Some((num, next_i, is_radix)) = scan_number(src, i, true) else {
                    return false;
                };
                tokens.push(Tok::Num(num, None, is_radix));
                i = next_i;
            }
            b'a'..=b'z' | b'A'..=b'Z' | b'_' => {
                let start = i;
                i += 1;
                while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
                    i += 1;
                }
                tokens.push(Tok::Ident(&src[start..i]));
            }
            _ => return false,
        }
    }

    true
}

fn combine_add_currency(a: Option<Currency>, b: Option<Currency>) -> Result<Option<Currency>, ()> {
    match (a, b) {
        (Some(c1), Some(c2)) if c1 == c2 => Ok(Some(c1)),
        (Some(_), Some(_)) => Err(()),
        (Some(c), None) | (None, Some(c)) => Ok(Some(c)),
        (None, None) => Ok(None),
    }
}

fn combine_mul_currency(a: Option<Currency>, b: Option<Currency>) -> Result<Option<Currency>, ()> {
    match (a, b) {
        (Some(_), Some(_)) => Err(()),
        (Some(c), None) | (None, Some(c)) => Ok(Some(c)),
        (None, None) => Ok(None),
    }
}

fn combine_div_currency(a: Option<Currency>, b: Option<Currency>) -> Result<Option<Currency>, ()> {
    match (a, b) {
        (Some(c1), Some(c2)) if c1 == c2 => Ok(None),
        (_, Some(_)) => Err(()),
        (Some(c), None) => Ok(Some(c)),
        (None, None) => Ok(None),
    }
}

fn apply_add_sub(lhs: MathVal, rhs: MathVal, is_add: bool, flags: &mut u8) -> Option<MathVal> {
    let sign = if is_add { 1.0 } else { -1.0 };
    match (lhs, rhs) {
        (MathVal::Scalar(a, ca), MathVal::Percent(p)) => {
            *flags |= EVAL_USED_PERCENT;
            Some(MathVal::Scalar(a * (1.0 + sign * p / 100.0), ca))
        }
        (MathVal::Percent(p1), MathVal::Percent(p2)) => {
            *flags |= EVAL_USED_PERCENT;
            Some(MathVal::Percent(p1 + sign * p2))
        }
        (MathVal::Duration(s1, d1), MathVal::Duration(s2, d2)) => {
            Some(MathVal::Duration(s1 + sign * s2, d1 || d2))
        }
        (MathVal::Duration(_, _) | MathVal::Date(_), _)
        | (_, MathVal::Duration(_, _) | MathVal::Date(_)) => None,
        (a, b) => {
            let cur = combine_add_currency(a.currency(), b.currency()).ok()?;
            Some(MathVal::Scalar(a.as_scalar()? + sign * b.as_scalar()?, cur))
        }
    }
}

fn apply_mul(lhs: MathVal, rhs: MathVal) -> Option<MathVal> {
    match (lhs, rhs) {
        (MathVal::Duration(secs, d), MathVal::Scalar(f, None))
        | (MathVal::Scalar(f, None), MathVal::Duration(secs, d)) => {
            Some(MathVal::Duration(secs * f, d))
        }
        (MathVal::Duration(_, _) | MathVal::Date(_), _)
        | (_, MathVal::Duration(_, _) | MathVal::Date(_)) => None,
        (a, b) => {
            let cur = combine_mul_currency(a.currency(), b.currency()).ok()?;
            Some(MathVal::Scalar(a.as_scalar()? * b.as_scalar()?, cur))
        }
    }
}

fn apply_div(lhs: MathVal, rhs: MathVal) -> Option<MathVal> {
    match (lhs, rhs) {
        (MathVal::Duration(secs, d), MathVal::Scalar(denom, None)) => {
            if denom == 0.0 {
                None
            } else {
                Some(MathVal::Duration(secs / denom, d))
            }
        }
        (MathVal::Duration(s1, _), MathVal::Duration(s2, _)) => {
            if s2 == 0.0 {
                None
            } else {
                Some(MathVal::Scalar(s1 / s2, None))
            }
        }
        (MathVal::Duration(_, _) | MathVal::Date(_), _)
        | (_, MathVal::Duration(_, _) | MathVal::Date(_)) => None,
        (a, b) => {
            let denom = b.as_scalar()?;
            if denom == 0.0 {
                return None;
            }
            let cur = combine_div_currency(a.currency(), b.currency()).ok()?;
            Some(MathVal::Scalar(a.as_scalar()? / denom, cur))
        }
    }
}

struct Parser<'a, 'b> {
    tokens: &'b [Tok<'a>],
    pos: usize,
    vars: &'b HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    flags: u8,
}

impl<'a, 'b> Parser<'a, 'b> {
    fn new(
        tokens: &'b [Tok<'a>],
        vars: &'b HashMap<String, MathVal>,
        last_result: Option<MathVal>,
    ) -> Self {
        Self {
            tokens,
            pos: 0,
            vars,
            last_result,
            flags: 0,
        }
    }

    fn peek(&self) -> Option<Tok<'a>> {
        self.tokens.get(self.pos).copied()
    }

    fn bump(&mut self) -> Option<Tok<'a>> {
        let tok = self.tokens.get(self.pos).copied()?;
        self.pos += 1;
        Some(tok)
    }

    fn is_resolvable_ident(&self, name: &str) -> bool {
        name.eq_ignore_ascii_case("pi")
            || is_builtin_func(name)
            || lookup_var_ci(self.vars, name).is_some()
            || ((name.eq_ignore_ascii_case("ans") || name.eq_ignore_ascii_case("prev"))
                && self.last_result.is_some())
    }

    fn parse_expr(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        let mut lhs = self.parse_term(depth)?;
        let mut loop_guard = 0usize;
        while let Some(tok) = self.peek() {
            loop_guard += 1;
            if loop_guard > 256 {
                return None;
            }
            match tok {
                Tok::Plus => {
                    self.bump();
                    let rhs = self.parse_term(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_add_sub(lhs, rhs, true, &mut self.flags)?;
                }
                Tok::Minus => {
                    self.bump();
                    let rhs = self.parse_term(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_add_sub(lhs, rhs, false, &mut self.flags)?;
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_term(&mut self, depth: usize) -> Option<MathVal> {
        let mut lhs = self.parse_unary(depth)?;
        let mut loop_guard = 0usize;
        while let Some(tok) = self.peek() {
            loop_guard += 1;
            if loop_guard > 256 {
                return None;
            }
            match tok {
                Tok::Star => {
                    self.bump();
                    let rhs = self.parse_unary(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_mul(lhs, rhs)?;
                }
                Tok::Slash => {
                    self.bump();
                    let rhs = self.parse_unary(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_div(lhs, rhs)?;
                }
                Tok::Ident(word) if word.eq_ignore_ascii_case("of") => {
                    if !matches!(lhs, MathVal::Percent(_)) {
                        break;
                    }
                    self.bump();
                    let rhs = self.parse_unary(depth)?;
                    self.flags |= EVAL_USED_OP | EVAL_USED_PERCENT;
                    lhs = MathVal::Scalar(lhs.as_scalar()? * rhs.as_scalar()?, rhs.currency());
                }
                Tok::LParen => {
                    let rhs = self.parse_power(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_mul(lhs, rhs)?;
                }
                Tok::Ident(word) if self.is_resolvable_ident(word) => {
                    let rhs = self.parse_power(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_mul(lhs, rhs)?;
                }
                Tok::Num(_, _, _)
                    if self.pos > 0 && matches!(self.tokens.get(self.pos - 1), Some(Tok::RParen)) =>
                {
                    let rhs = self.parse_power(depth)?;
                    self.flags |= EVAL_USED_OP;
                    lhs = apply_mul(lhs, rhs)?;
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_unary(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        match self.peek() {
            Some(Tok::Plus) => {
                self.bump();
                self.parse_unary(depth + 1)
            }
            Some(Tok::Minus) => {
                self.bump();
                let inner = self.parse_unary(depth + 1)?;
                match inner {
                    MathVal::Scalar(v, cur) => Some(MathVal::Scalar(-v, cur)),
                    MathVal::Percent(p) => Some(MathVal::Percent(-p)),
                    MathVal::Duration(secs, d) => Some(MathVal::Duration(-secs, d)),
                    MathVal::Date(_) => None,
                }
            }
            _ => self.parse_power(depth),
        }
    }

    fn parse_power(&mut self, depth: usize) -> Option<MathVal> {
        let base = self.parse_postfix(depth)?;
        if matches!(self.peek(), Some(Tok::Caret)) {
            self.bump();
            let exp = self.parse_unary(depth + 1)?;
            self.flags |= EVAL_USED_OP;
            let res = base.as_scalar()?.powf(exp.as_scalar()?);
            if !res.is_finite() {
                return None;
            }
            return Some(MathVal::Scalar(res, None));
        }
        Some(base)
    }

    fn parse_postfix(&mut self, depth: usize) -> Option<MathVal> {
        let mut val = self.parse_primary(depth)?;
        if matches!(self.peek(), Some(Tok::Percent)) {
            self.bump();
            self.flags |= EVAL_USED_PERCENT;
            val = MathVal::Percent(val.as_scalar()?);
        }
        Some(val)
    }

    fn parse_primary(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        match self.bump()? {
            Tok::Num(n, cur, is_radix) => {
                if is_radix {
                    self.flags |= EVAL_USED_RADIX;
                }
                Some(MathVal::Scalar(n, cur))
            }
            Tok::Ident(name) => self.parse_ident(name, depth),
            Tok::LParen => {
                let inner = self.parse_expr(depth + 1)?;
                if !matches!(self.bump(), Some(Tok::RParen)) {
                    return None;
                }
                Some(inner)
            }
            _ => None,
        }
    }

    fn parse_ident(&mut self, name: &str, depth: usize) -> Option<MathVal> {
        if is_builtin_func(name) && matches!(self.peek(), Some(Tok::LParen)) {
            self.bump();
            let arg = self.parse_expr(depth + 1)?;
            if !matches!(self.bump(), Some(Tok::RParen)) {
                return None;
            }
            self.flags |= EVAL_USED_OP;
            let v = arg.as_scalar()?;
            let cur = arg.currency();
            return if name.eq_ignore_ascii_case("sqrt") {
                (v >= 0.0).then(|| MathVal::Scalar(v.sqrt(), None))
            } else if name.eq_ignore_ascii_case("round") {
                Some(MathVal::Scalar(v.round(), cur))
            } else if name.eq_ignore_ascii_case("abs") {
                Some(MathVal::Scalar(v.abs(), cur))
            } else {
                None
            };
        }
        if name.eq_ignore_ascii_case("pi") {
            return Some(MathVal::Scalar(std::f64::consts::PI, None));
        }
        if let Some(bound) = lookup_var_ci(self.vars, name) {
            self.flags |= EVAL_USED_VAR;
            return Some(bound);
        }
        if (name.eq_ignore_ascii_case("ans") || name.eq_ignore_ascii_case("prev"))
            && let Some(prev) = self.last_result
        {
            self.flags |= EVAL_USED_VAR;
            return Some(prev);
        }
        None
    }
}

/// Evaluate an arithmetic / percentage / variable / duration / radix expression.
pub fn eval_arithmetic<'a>(
    expr: &'a str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    tok_buf: &mut Vec<Tok<'a>>,
) -> Option<EvalOutput> {
    // Do not misinterpret a bare ISO civil date (`2026-12-21` or invalid `2026-02-29`) as subtraction.
    if super::units::is_syntactic_iso_date(expr.trim()) {
        return None;
    }
    if !tokenize_into(expr, tok_buf) || tok_buf.is_empty() {
        return None;
    }
    let mut parser = Parser::new(tok_buf, vars, last_result);
    let val = parser.parse_expr(0)?;
    if parser.pos != tok_buf.len() || !val.is_finite() {
        return None;
    }
    Some(EvalOutput {
        val,
        flags: parser.flags,
    })
}
