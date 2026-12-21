// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Prose-safe everyday inline trailing-`=` math evaluator.

use std::collections::HashMap;

use super::types::{
    GhostKind, HighlightSpan, LineSlice, MAX_AST_DEPTH, MAX_GHOSTS, MAX_SPANS, MAX_VARIABLES,
    MathGhost, SpanKind, byte_to_utf16, truncate_utf8,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Currency {
    Usd,
    Eur,
    Gbp,
    Jpy,
}

impl Currency {
    const fn symbol(self) -> char {
        match self {
            Self::Usd => '$',
            Self::Eur => '€',
            Self::Gbp => '£',
            Self::Jpy => '¥',
        }
    }

    const fn from_char(ch: char) -> Option<Self> {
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
enum MathVal {
    Scalar(f64, Option<Currency>),
    Percent(f64),
}

impl MathVal {
    fn as_scalar(self) -> f64 {
        match self {
            Self::Scalar(v, _) => v,
            Self::Percent(p) => p / 100.0,
        }
    }

    const fn currency(self) -> Option<Currency> {
        match self {
            Self::Scalar(_, c) => c,
            Self::Percent(_) => None,
        }
    }

    fn is_finite(self) -> bool {
        match self {
            Self::Scalar(v, _) | Self::Percent(v) => v.is_finite(),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
enum Tok {
    Num(f64, Option<Currency>),
    Ident(String),
    Plus,
    Minus,
    Star,
    Slash,
    Caret,
    Percent,
    LParen,
    RParen,
}

struct EvalOutput {
    val: MathVal,
    used_op: bool,
    used_var: bool,
    used_percent: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Dim {
    Length,
    Speed,
    Mass,
    Temp,
    Volume,
    Area,
    Time,
    Data,
}

struct UnitDef {
    dim: Dim,
    canonical: &'static str,
    to_base: f64,
    offset: f64,
}

fn lookup_unit(raw: &str) -> Option<UnitDef> {
    let norm = raw.trim().to_ascii_lowercase().replace('°', "");
    let def = match norm.as_str() {
        // Length (base: meter)
        "mm" | "millimeter" | "millimeters" => UnitDef { dim: Dim::Length, canonical: "mm", to_base: 0.001, offset: 0.0 },
        "cm" | "centimeter" | "centimeters" => UnitDef { dim: Dim::Length, canonical: "cm", to_base: 0.01, offset: 0.0 },
        "m" | "meter" | "meters" => UnitDef { dim: Dim::Length, canonical: "m", to_base: 1.0, offset: 0.0 },
        "km" | "kilometer" | "kilometers" => UnitDef { dim: Dim::Length, canonical: "km", to_base: 1000.0, offset: 0.0 },
        "in" | "inch" | "inches" | "\"" => UnitDef { dim: Dim::Length, canonical: "in", to_base: 0.0254, offset: 0.0 },
        "ft" | "foot" | "feet" | "'" => UnitDef { dim: Dim::Length, canonical: "ft", to_base: 0.3048, offset: 0.0 },
        "yd" | "yard" | "yards" => UnitDef { dim: Dim::Length, canonical: "yd", to_base: 0.9144, offset: 0.0 },
        "mi" | "mile" | "miles" => UnitDef { dim: Dim::Length, canonical: "mi", to_base: 1609.344, offset: 0.0 },
        // Speed (base: m/s)
        "m/s" | "mps" => UnitDef { dim: Dim::Speed, canonical: "m/s", to_base: 1.0, offset: 0.0 },
        "km/h" | "kph" | "kmh" => UnitDef { dim: Dim::Speed, canonical: "km/h", to_base: 1.0 / 3.6, offset: 0.0 },
        "mph" => UnitDef { dim: Dim::Speed, canonical: "mph", to_base: 0.44704, offset: 0.0 },
        // Mass (base: kg)
        "mg" => UnitDef { dim: Dim::Mass, canonical: "mg", to_base: 1e-6, offset: 0.0 },
        "g" | "gram" | "grams" => UnitDef { dim: Dim::Mass, canonical: "g", to_base: 0.001, offset: 0.0 },
        "kg" | "kilogram" | "kilograms" => UnitDef { dim: Dim::Mass, canonical: "kg", to_base: 1.0, offset: 0.0 },
        "oz" | "ounce" | "ounces" => UnitDef { dim: Dim::Mass, canonical: "oz", to_base: 0.028_349_523_125, offset: 0.0 },
        "lb" | "lbs" | "pound" | "pounds" => UnitDef { dim: Dim::Mass, canonical: "lb", to_base: 0.453_592_37, offset: 0.0 },
        // Temperature (base: Kelvin)
        "c" | "degc" | "celsius" => UnitDef { dim: Dim::Temp, canonical: "°C", to_base: 1.0, offset: 273.15 },
        "f" | "degf" | "fahrenheit" => UnitDef { dim: Dim::Temp, canonical: "°F", to_base: 5.0 / 9.0, offset: 459.67 * 5.0 / 9.0 },
        "k" | "kelvin" => UnitDef { dim: Dim::Temp, canonical: "K", to_base: 1.0, offset: 0.0 },
        // Volume & Cooking (base: liter)
        "ml" | "milliliter" | "milliliters" => UnitDef { dim: Dim::Volume, canonical: "mL", to_base: 0.001, offset: 0.0 },
        "l" | "liter" | "liters" => UnitDef { dim: Dim::Volume, canonical: "L", to_base: 1.0, offset: 0.0 },
        "tsp" | "teaspoon" | "teaspoons" => UnitDef { dim: Dim::Volume, canonical: "tsp", to_base: 0.004_928_921_593_75, offset: 0.0 },
        "tbsp" | "tablespoon" | "tablespoons" => UnitDef { dim: Dim::Volume, canonical: "tbsp", to_base: 0.014_786_764_781_25, offset: 0.0 },
        "fl oz" | "floz" => UnitDef { dim: Dim::Volume, canonical: "fl oz", to_base: 0.029_573_529_562_5, offset: 0.0 },
        "cup" | "cups" => UnitDef { dim: Dim::Volume, canonical: "cup", to_base: 0.236_588_236_5, offset: 0.0 },
        "pt" | "pint" | "pints" => UnitDef { dim: Dim::Volume, canonical: "pt", to_base: 0.473_176_473, offset: 0.0 },
        "qt" | "quart" | "quarts" => UnitDef { dim: Dim::Volume, canonical: "qt", to_base: 0.946_352_946, offset: 0.0 },
        "gal" | "gallon" | "gallons" => UnitDef { dim: Dim::Volume, canonical: "gal", to_base: 3.785_411_784, offset: 0.0 },
        // Area (base: m^2)
        "sq ft" | "sqft" | "ft2" | "ft^2" => UnitDef { dim: Dim::Area, canonical: "sq ft", to_base: 0.092_903_04, offset: 0.0 },
        "sq m" | "sqm" | "m2" | "m^2" => UnitDef { dim: Dim::Area, canonical: "sq m", to_base: 1.0, offset: 0.0 },
        "acre" | "acres" => UnitDef { dim: Dim::Area, canonical: "acre", to_base: 4_046.856_422_4, offset: 0.0 },
        "ha" | "hectare" | "hectares" => UnitDef { dim: Dim::Area, canonical: "ha", to_base: 10_000.0, offset: 0.0 },
        // Time / Duration (base: second)
        "ms" | "millisecond" | "milliseconds" => UnitDef { dim: Dim::Time, canonical: "ms", to_base: 0.001, offset: 0.0 },
        "s" | "sec" | "secs" | "second" | "seconds" => UnitDef { dim: Dim::Time, canonical: "s", to_base: 1.0, offset: 0.0 },
        "min" | "mins" | "minute" | "minutes" => UnitDef { dim: Dim::Time, canonical: "min", to_base: 60.0, offset: 0.0 },
        "hr" | "hrs" | "h" | "hour" | "hours" => UnitDef { dim: Dim::Time, canonical: "hr", to_base: 3600.0, offset: 0.0 },
        "d" | "day" | "days" => UnitDef { dim: Dim::Time, canonical: "day", to_base: 86_400.0, offset: 0.0 },
        "wk" | "wks" | "week" | "weeks" => UnitDef { dim: Dim::Time, canonical: "wk", to_base: 604_800.0, offset: 0.0 },
        // Data sizes (base: byte, binary 1024 steps)
        "b" | "byte" | "bytes" => UnitDef { dim: Dim::Data, canonical: "B", to_base: 1.0, offset: 0.0 },
        "kb" | "kib" | "kilobyte" | "kilobytes" => UnitDef { dim: Dim::Data, canonical: "KB", to_base: 1_024.0, offset: 0.0 },
        "mb" | "mib" | "megabyte" | "megabytes" => UnitDef { dim: Dim::Data, canonical: "MB", to_base: 1_048_576.0, offset: 0.0 },
        "gb" | "gib" | "gigabyte" | "gigabytes" => UnitDef { dim: Dim::Data, canonical: "GB", to_base: 1_073_741_824.0, offset: 0.0 },
        "tb" | "tib" | "terabyte" | "terabytes" => UnitDef { dim: Dim::Data, canonical: "TB", to_base: 1_099_511_627_776.0, offset: 0.0 },
        _ => return None,
    };
    Some(def)
}

fn is_builtin_func(name: &str) -> bool {
    matches!(name, "sqrt" | "round" | "abs")
}

/// Parse a numeric literal starting at `start` in `src`, validating exact 3-digit comma groups
/// and optional `k`/`K`/`M`/`B` suffix when not followed by an identifier character.
fn scan_number(src: &str, start: usize) -> Option<(f64, usize)> {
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
            // Require 1..=3 digits before the first comma, and exact 3 digits after every comma.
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

    let cleaned = src[start..i].replace(',', "");
    let mut num = cleaned.parse::<f64>().ok()?;

    // Optional k/K/M/B suffix when not followed by alphanumeric or '_'
    if i < bytes.len() {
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
    Some((num, i))
}

fn tokenize(src: &str) -> Option<Vec<Tok>> {
    let bytes = src.as_bytes();
    let mut i = 0usize;
    let mut tokens = Vec::new();
    let mut iter_guard = 0usize;

    while i < bytes.len() {
        iter_guard += 1;
        if iter_guard > 2_048 {
            return None;
        }
        let ch = src[i..].chars().next()?;
        if ch.is_whitespace() {
            i += ch.len_utf8();
            continue;
        }
        if let Some(cur) = Currency::from_char(ch) {
            let num_start = i + ch.len_utf8();
            let (num, next_i) = scan_number(src, num_start)?;
            tokens.push(Tok::Num(num, Some(cur)));
            i = next_i;
            continue;
        }
        match ch {
            '+' => {
                tokens.push(Tok::Plus);
                i += 1;
            }
            '-' | '−' => {
                tokens.push(Tok::Minus);
                i += ch.len_utf8();
            }
            '*' | '×' => {
                tokens.push(Tok::Star);
                i += ch.len_utf8();
            }
            '/' | '÷' => {
                tokens.push(Tok::Slash);
                i += ch.len_utf8();
            }
            '^' => {
                tokens.push(Tok::Caret);
                i += 1;
            }
            '%' => {
                tokens.push(Tok::Percent);
                i += 1;
            }
            '(' => {
                tokens.push(Tok::LParen);
                i += 1;
            }
            ')' => {
                tokens.push(Tok::RParen);
                i += 1;
            }
            '0'..='9' | '.' => {
                let (num, next_i) = scan_number(src, i)?;
                tokens.push(Tok::Num(num, None));
                i = next_i;
            }
            'a'..='z' | 'A'..='Z' | '_' => {
                let start = i;
                i += 1;
                while i < bytes.len()
                    && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_')
                {
                    i += 1;
                }
                tokens.push(Tok::Ident(src[start..i].to_ascii_lowercase()));
            }
            _ => return None,
        }
    }

    Some(tokens)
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

struct Parser<'a> {
    tokens: &'a [Tok],
    pos: usize,
    vars: &'a HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    used_op: bool,
    used_var: bool,
    used_percent: bool,
}

impl<'a> Parser<'a> {
    fn new(
        tokens: &'a [Tok],
        vars: &'a HashMap<String, MathVal>,
        last_result: Option<MathVal>,
    ) -> Self {
        Self {
            tokens,
            pos: 0,
            vars,
            last_result,
            used_op: false,
            used_var: false,
            used_percent: false,
        }
    }

    fn peek(&self) -> Option<&Tok> {
        self.tokens.get(self.pos)
    }

    fn bump(&mut self) -> Option<&Tok> {
        let tok = self.tokens.get(self.pos)?;
        self.pos += 1;
        Some(tok)
    }

    fn is_resolvable_ident(&self, name: &str) -> bool {
        name == "pi"
            || is_builtin_func(name)
            || self.vars.contains_key(name)
            || (matches!(name, "ans" | "prev") && self.last_result.is_some())
    }

    fn parse_expr(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        let mut lhs = self.parse_term(depth + 1)?;
        let mut loop_guard = 0usize;
        while let Some(tok) = self.peek() {
            loop_guard += 1;
            if loop_guard > 256 {
                return None;
            }
            match tok {
                Tok::Plus => {
                    self.bump();
                    let rhs = self.parse_term(depth + 1)?;
                    self.used_op = true;
                    lhs = match (lhs, rhs) {
                        (MathVal::Scalar(a, ca), MathVal::Percent(p)) => {
                            self.used_percent = true;
                            MathVal::Scalar(a * (1.0 + p / 100.0), ca)
                        }
                        (MathVal::Percent(p1), MathVal::Percent(p2)) => {
                            self.used_percent = true;
                            MathVal::Percent(p1 + p2)
                        }
                        (a, b) => {
                            let cur = combine_add_currency(a.currency(), b.currency()).ok()?;
                            MathVal::Scalar(a.as_scalar() + b.as_scalar(), cur)
                        }
                    };
                }
                Tok::Minus => {
                    self.bump();
                    let rhs = self.parse_term(depth + 1)?;
                    self.used_op = true;
                    lhs = match (lhs, rhs) {
                        (MathVal::Scalar(a, ca), MathVal::Percent(p)) => {
                            self.used_percent = true;
                            MathVal::Scalar(a * (1.0 - p / 100.0), ca)
                        }
                        (MathVal::Percent(p1), MathVal::Percent(p2)) => {
                            self.used_percent = true;
                            MathVal::Percent(p1 - p2)
                        }
                        (a, b) => {
                            let cur = combine_add_currency(a.currency(), b.currency()).ok()?;
                            MathVal::Scalar(a.as_scalar() - b.as_scalar(), cur)
                        }
                    };
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_term(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        let mut lhs = self.parse_unary(depth + 1)?;
        let mut loop_guard = 0usize;
        while let Some(tok) = self.peek() {
            loop_guard += 1;
            if loop_guard > 256 {
                return None;
            }
            match tok {
                Tok::Star => {
                    self.bump();
                    let rhs = self.parse_unary(depth + 1)?;
                    self.used_op = true;
                    let cur = combine_mul_currency(lhs.currency(), rhs.currency()).ok()?;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar(), cur);
                }
                Tok::Slash => {
                    self.bump();
                    let rhs = self.parse_unary(depth + 1)?;
                    let denom = rhs.as_scalar();
                    if denom == 0.0 {
                        return None;
                    }
                    self.used_op = true;
                    let cur = combine_div_currency(lhs.currency(), rhs.currency()).ok()?;
                    lhs = MathVal::Scalar(lhs.as_scalar() / denom, cur);
                }
                Tok::Ident(word) if word == "of" => {
                    if !matches!(lhs, MathVal::Percent(_)) {
                        break;
                    }
                    self.bump();
                    let rhs = self.parse_unary(depth + 1)?;
                    self.used_op = true;
                    self.used_percent = true;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar(), rhs.currency());
                }
                // Implicit multiplication: `2(3+4)`, `(2+3)(4+5)`, `2 sqrt(9)`, `2pi`, `(2+3)4`
                Tok::LParen => {
                    let rhs = self.parse_power(depth + 1)?;
                    self.used_op = true;
                    let cur = combine_mul_currency(lhs.currency(), rhs.currency()).ok()?;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar(), cur);
                }
                Tok::Ident(word) if self.is_resolvable_ident(word) => {
                    let rhs = self.parse_power(depth + 1)?;
                    self.used_op = true;
                    let cur = combine_mul_currency(lhs.currency(), rhs.currency()).ok()?;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar(), cur);
                }
                Tok::Num(_, _)
                    if self.pos > 0 && matches!(self.tokens.get(self.pos - 1), Some(Tok::RParen)) =>
                {
                    let rhs = self.parse_power(depth + 1)?;
                    self.used_op = true;
                    let cur = combine_mul_currency(lhs.currency(), rhs.currency()).ok()?;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar(), cur);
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
                Some(match inner {
                    MathVal::Scalar(v, cur) => MathVal::Scalar(-v, cur),
                    MathVal::Percent(p) => MathVal::Percent(-p),
                })
            }
            _ => self.parse_power(depth + 1),
        }
    }

    fn parse_power(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        let base = self.parse_postfix(depth + 1)?;
        if matches!(self.peek(), Some(Tok::Caret)) {
            self.bump();
            let exp = self.parse_unary(depth + 1)?;
            self.used_op = true;
            let res = base.as_scalar().powf(exp.as_scalar());
            if !res.is_finite() {
                return None;
            }
            return Some(MathVal::Scalar(res, None));
        }
        Some(base)
    }

    fn parse_postfix(&mut self, depth: usize) -> Option<MathVal> {
        let mut val = self.parse_primary(depth + 1)?;
        if matches!(self.peek(), Some(Tok::Percent)) {
            self.bump();
            self.used_percent = true;
            val = MathVal::Percent(val.as_scalar());
        }
        Some(val)
    }

    fn parse_primary(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        match self.bump()?.clone() {
            Tok::Num(n, cur) => Some(MathVal::Scalar(n, cur)),
            Tok::Ident(name) => {
                if is_builtin_func(&name) && matches!(self.peek(), Some(Tok::LParen)) {
                    self.bump();
                    let arg = self.parse_expr(depth + 1)?;
                    if !matches!(self.bump(), Some(Tok::RParen)) {
                        return None;
                    }
                    self.used_op = true;
                    let v = arg.as_scalar();
                    let cur = arg.currency();
                    return match name.as_str() {
                        "sqrt" => {
                            if v < 0.0 {
                                return None;
                            }
                            Some(MathVal::Scalar(v.sqrt(), None))
                        }
                        "round" => Some(MathVal::Scalar(v.round(), cur)),
                        "abs" => Some(MathVal::Scalar(v.abs(), cur)),
                        _ => None,
                    };
                }
                if name == "pi" {
                    return Some(MathVal::Scalar(std::f64::consts::PI, None));
                }
                if let Some(&bound) = self.vars.get(&name) {
                    self.used_var = true;
                    return Some(bound);
                }
                if matches!(name.as_str(), "ans" | "prev")
                    && let Some(prev) = self.last_result
                {
                    self.used_var = true;
                    return Some(prev);
                }
                None
            }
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
}

fn eval_arithmetic(
    expr: &str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
) -> Option<EvalOutput> {
    let tokens = tokenize(expr)?;
    if tokens.is_empty() {
        return None;
    }
    let mut parser = Parser::new(&tokens, vars, last_result);
    let val = parser.parse_expr(0)?;
    if parser.pos != tokens.len() || !val.is_finite() {
        return None;
    }
    Some(EvalOutput {
        val,
        used_op: parser.used_op,
        used_var: parser.used_var,
        used_percent: parser.used_percent,
    })
}

/// Duration unit multiplier in seconds (includes lowercase `m` as minutes, never uppercase `M` million).
fn duration_unit_seconds(unit: &str) -> Option<(f64, bool)> {
    if unit == "m" {
        return Some((60.0, false));
    }
    if unit == "M" {
        return None;
    }
    match unit.to_ascii_lowercase().as_str() {
        "d" | "day" | "days" => Some((86_400.0, true)),
        "h" | "hr" | "hrs" | "hour" | "hours" => Some((3_600.0, false)),
        "min" | "mins" | "minute" | "minutes" => Some((60.0, false)),
        "s" | "sec" | "secs" | "second" | "seconds" => Some((1.0, false)),
        _ => None,
    }
}

/// Split an attached number+unit token like `60mph`, `72°F`, `1.5h`, `5ft`, `8in`, `10GB`.
fn split_attached_number_unit(token: &str) -> Option<(&str, &str)> {
    let bytes = token.as_bytes();
    let mut split_idx: Option<usize> = None;
    for (idx, &b) in bytes.iter().enumerate() {
        if b.is_ascii_digit() || b == b')' {
            split_idx = Some(idx + 1);
        }
    }
    let split = split_idx?;
    if split == 0 || split >= token.len() {
        return None;
    }
    let num_part = &token[..split];
    let unit_part = &token[split..];
    let first_unit_ch = unit_part.chars().next()?;
    if !(first_unit_ch.is_ascii_alphabetic() || matches!(first_unit_ch, '°' | '\'' | '"')) {
        return None;
    }
    Some((num_part, unit_part))
}

/// Parse a compound duration atom like `1h 30m`, `45m`, `2 hr 15 min`, `1d 4h 30s`.
fn parse_duration_atom(s: &str) -> Option<(f64, bool)> {
    let words: Vec<&str> = s.split_whitespace().collect();
    if words.is_empty() {
        return None;
    }
    let mut i = 0usize;
    let mut total_secs = 0.0f64;
    let mut has_days = false;
    let mut matched_any = false;

    while i < words.len() {
        let w = words[i];
        if let Some((num_s, unit_s)) = split_attached_number_unit(w)
            && let Some((mult, is_day)) = duration_unit_seconds(unit_s)
            && let Ok(val) = num_s.replace(',', "").parse::<f64>()
            && val.is_finite()
        {
            total_secs += val * mult;
            has_days |= is_day;
            matched_any = true;
            i += 1;
            continue;
        }
        if i + 1 < words.len()
            && let Some((mult, is_day)) = duration_unit_seconds(words[i + 1])
            && let Ok(val) = w.replace(',', "").parse::<f64>()
            && val.is_finite()
        {
            total_secs += val * mult;
            has_days |= is_day;
            matched_any = true;
            i += 2;
            continue;
        }
        return None;
    }

    if matched_any && total_secs.is_finite() {
        Some((total_secs, has_days))
    } else {
        None
    }
}

/// Evaluate compound duration arithmetic such as `1h 30m + 45m`, `2h 15m - 45m`, `1h 30m * 2`, `3h / 2`.
fn eval_duration_expr(
    clause: &str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
) -> Option<(String, bool)> {
    // Handle `<duration> * <scalar>` or `<duration> / <scalar>`
    for (op, is_div) in [('*', false), ('×', false), ('/', true), ('÷', true)] {
        if let Some((lhs, rhs)) = clause.rsplit_once(op)
            && let Some((secs, has_days)) = parse_duration_atom(lhs.trim())
            && let Some(eval) = eval_arithmetic(rhs.trim(), vars, last_result)
        {
            let factor = eval.val.as_scalar();
            if is_div && factor == 0.0 {
                return None;
            }
            let out = if is_div { secs / factor } else { secs * factor };
            if out.is_finite() {
                return Some(format_duration(out, has_days));
            }
        }
    }

    // Split on top-level `+` or `-` / `−`
    let mut terms: Vec<(f64, &str)> = Vec::new();
    let mut sign = 1.0f64;
    let mut start = 0usize;
    let mut has_op = false;

    for (idx, ch) in clause.char_indices() {
        if matches!(ch, '+' | '-' | '−') {
            let segment = clause[start..idx].trim();
            if segment.is_empty() && start == 0 {
                if ch != '+' {
                    sign = -1.0;
                }
                start = idx + ch.len_utf8();
                continue;
            }
            if segment.is_empty() {
                return None;
            }
            terms.push((sign, segment));
            has_op = true;
            sign = if ch == '+' { 1.0 } else { -1.0 };
            start = idx + ch.len_utf8();
        }
    }
    let tail = clause[start..].trim();
    if tail.is_empty() || !has_op {
        return None;
    }
    terms.push((sign, tail));

    let mut total_secs = 0.0f64;
    let mut has_days = false;
    for (term_sign, seg) in terms {
        let (secs, is_day) = parse_duration_atom(seg)?;
        total_secs += term_sign * secs;
        has_days |= is_day;
    }
    if !total_secs.is_finite() {
        return None;
    }
    Some(format_duration(total_secs, has_days))
}

fn format_duration(total_secs: f64, include_days: bool) -> (String, bool) {
    if total_secs.abs() < 1e-9 {
        return ("0s".to_string(), false);
    }
    let neg = total_secs < 0.0;
    let abs = total_secs.abs();
    let whole_secs_f = abs.round();
    let is_whole_secs = (abs - whole_secs_f).abs() < 1e-6;

    let mut parts: Vec<String> = Vec::new();
    let mut was_rounded = false;

    if is_whole_secs {
        let mut rem = whole_secs_f as u64;
        if include_days && rem >= 86_400 {
            let d = rem / 86_400;
            rem %= 86_400;
            parts.push(format!("{d}d"));
        }
        if rem >= 3_600 {
            let h = rem / 3_600;
            rem %= 3_600;
            parts.push(format!("{h}h"));
        }
        if rem >= 60 {
            let m = rem / 60;
            rem %= 60;
            parts.push(format!("{m}m"));
        }
        if rem > 0 || parts.is_empty() {
            parts.push(format!("{rem}s"));
        }
    } else {
        let mut rem = abs;
        if include_days && rem >= 86_400.0 {
            let d = (rem / 86_400.0).floor() as u64;
            rem -= (d as f64) * 86_400.0;
            parts.push(format!("{d}d"));
        }
        if rem >= 3_600.0 {
            let h = (rem / 3_600.0).floor() as u64;
            rem -= (h as f64) * 3_600.0;
            parts.push(format!("{h}h"));
        }
        if rem >= 60.0 {
            let m = (rem / 60.0).floor() as u64;
            rem -= (m as f64) * 60.0;
            parts.push(format!("{m}m"));
        }
        let (sec_str, rounded) = format_number(rem, 2);
        was_rounded = rounded;
        if sec_str != "0" || parts.is_empty() {
            parts.push(format!("{sec_str}s"));
        }
    }

    let body = parts.join(" ");
    if neg {
        (format!("-{body}"), was_rounded)
    } else {
        (body, was_rounded)
    }
}

/// Try to parse `<value> <from_unit> (to|in) <to_unit>`, including attached units (`60mph to km/h`),
/// compound feet+inches (`5 ft 8 in to cm` / `5ft 8in to cm`), and compound durations (`1h 30m to min`).
fn eval_conversion(
    clause: &str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
) -> Option<(f64, &'static str)> {
    let lower = clause.to_ascii_lowercase();
    let (lhs_raw, rhs_raw) = if let Some(idx) = lower.rfind(" to ") {
        (&clause[..idx], &clause[idx + 4..])
    } else {
        let idx = lower.rfind(" in ")?;
        (&clause[..idx], &clause[idx + 4..])
    };

    let dst = lookup_unit(rhs_raw.trim())?;
    let lhs = lhs_raw.trim();
    if lhs.is_empty() {
        return None;
    }

    // Compound feet + inches (`5 ft 8 in to cm` or `5ft 8in to cm` or `5' 8" to cm`)
    if dst.dim == Dim::Length {
        let parts: Vec<&str> = lhs.split_whitespace().collect();
        if parts.len() == 4
            && matches!(parts[1].to_ascii_lowercase().as_str(), "ft" | "foot" | "feet" | "'")
            && matches!(parts[3].to_ascii_lowercase().as_str(), "in" | "inch" | "inches" | "\"")
            && let (Ok(ft), Ok(inches)) = (parts[0].parse::<f64>(), parts[2].parse::<f64>())
        {
            let meters = ft * 0.3048 + inches * 0.0254;
            let converted = meters / dst.to_base;
            if converted.is_finite() {
                return Some((converted, dst.canonical));
            }
        }
        if parts.len() == 2
            && let Some((ft_num, ft_unit)) = split_attached_number_unit(parts[0])
            && let Some((in_num, in_unit)) = split_attached_number_unit(parts[1])
            && matches!(ft_unit.to_ascii_lowercase().as_str(), "ft" | "foot" | "feet" | "'")
            && matches!(in_unit.to_ascii_lowercase().as_str(), "in" | "inch" | "inches" | "\"")
            && let (Ok(ft), Ok(inches)) = (ft_num.parse::<f64>(), in_num.parse::<f64>())
        {
            let meters = ft * 0.3048 + inches * 0.0254;
            let converted = meters / dst.to_base;
            if converted.is_finite() {
                return Some((converted, dst.canonical));
            }
        }
    }

    // Compound duration conversion (`1h 30m to min`, `2h 15m to s`)
    if dst.dim == Dim::Time
        && let Some((total_secs, _)) = parse_duration_atom(lhs)
    {
        let converted = total_secs / dst.to_base;
        if converted.is_finite() {
            return Some((converted, dst.canonical));
        }
    }

    let words: Vec<&str> = lhs.split_whitespace().collect();
    if words.is_empty() {
        return None;
    }

    // 1. Try 2-word trailing unit (`fl oz`, `sq ft`, `sq m`)
    // 2. Try 1-word trailing unit (`60 mph`)
    // 3. Try attached unit on final token (`60mph`, `72F`, `72°F`, `1GB`)
    let (value_str, src) = if words.len() >= 3
        && let Some(two_word) = lookup_unit(&format!(
            "{} {}",
            words[words.len() - 2],
            words[words.len() - 1]
        )) {
        (words[..words.len() - 2].join(" "), two_word)
    } else if words.len() >= 2
        && let Some(one_word) = lookup_unit(words[words.len() - 1])
    {
        (words[..words.len() - 1].join(" "), one_word)
    } else if let Some((num_part, unit_part)) = split_attached_number_unit(words[words.len() - 1])
        && let Some(attached) = lookup_unit(unit_part)
    {
        let mut prefix = words[..words.len() - 1].join(" ");
        if !prefix.is_empty() {
            prefix.push(' ');
        }
        prefix.push_str(num_part);
        (prefix, attached)
    } else {
        return None;
    };

    if src.dim != dst.dim {
        return None;
    }

    let evaluated = eval_arithmetic(&value_str, vars, last_result)?;
    let num = evaluated.val.as_scalar();
    let base = num * src.to_base + src.offset;
    let out = (base - dst.offset) / dst.to_base;
    if !out.is_finite() {
        return None;
    }
    Some((out, dst.canonical))
}

/// Format a finite float cleanly with default comma grouping.
/// Exact integers have no decimals; extreme magnitudes use compact scientific notation.
/// Never emits `-0`.
fn format_number(val: f64, max_decimals: usize) -> (String, bool) {
    let cleaned = if val == 0.0 || val.abs() < 1e-300 {
        0.0
    } else {
        val
    };
    if cleaned == 0.0 {
        return ("0".to_string(), false);
    }

    if cleaned.abs() >= 1e15 || cleaned.abs() < 1e-6 {
        let raw_sci = format!("{cleaned:.max_decimals$e}");
        let formatted = if let Some((mantissa, exp)) = raw_sci.split_once('e') {
            let trimmed_m = mantissa.trim_end_matches('0').trim_end_matches('.');
            format!("{trimmed_m}e{exp}")
        } else {
            raw_sci
        };
        let parsed_back = formatted.parse::<f64>().unwrap_or(cleaned);
        let rel_err = (cleaned - parsed_back).abs() / cleaned.abs().max(1e-300);
        return (formatted, rel_err > 1e-9);
    }

    let rounded_int = cleaned.round();
    if (cleaned - rounded_int).abs() < 1e-9 && rounded_int.abs() < 1e15 {
        let safe_int = if rounded_int == 0.0 { 0.0 } else { rounded_int };
        let int_str = format!("{safe_int:.0}");
        return (apply_comma_thousands(&int_str), false);
    }

    let raw = format!("{cleaned:.max_decimals$}");
    let trimmed = raw.trim_end_matches('0').trim_end_matches('.');
    if trimmed.is_empty() || trimmed == "-0" || trimmed == "0" {
        let was_rounded = cleaned.abs() > 1e-9;
        return ("0".to_string(), was_rounded);
    }
    let parsed_back = trimmed.parse::<f64>().unwrap_or(cleaned);
    let was_rounded = (cleaned - parsed_back).abs() > 1e-9 * cleaned.abs().max(1.0);
    (apply_comma_thousands(trimmed), was_rounded)
}

fn format_math_val(val: MathVal) -> (String, bool) {
    match val {
        MathVal::Percent(p) => {
            let num = if p == 0.0 { 0.0 } else { p };
            let (s, was_rounded) = format_number(num, 6);
            (format!("{s}%"), was_rounded)
        }
        MathVal::Scalar(v, currency) => {
            let num = if v == 0.0 { 0.0 } else { v };
            if let Some(cur) = currency {
                let is_neg = num < 0.0;
                let (abs_str, was_rounded) = format_number(num.abs(), 6);
                let out = if is_neg && abs_str != "0" {
                    format!("-{}{}", cur.symbol(), abs_str)
                } else {
                    format!("{}{}", cur.symbol(), abs_str)
                };
                (out, was_rounded)
            } else {
                format_number(num, 6)
            }
        }
    }
}

fn apply_comma_thousands(num_str: &str) -> String {
    let (neg, rest) = match num_str.strip_prefix('-') {
        Some(r) => ("-", r),
        None => ("", num_str),
    };
    let (int_part, frac_part) = match rest.split_once('.') {
        Some((a, b)) => (a, Some(b)),
        None => (rest, None),
    };
    if int_part.len() <= 3 {
        return num_str.to_string();
    }

    let mut grouped = String::with_capacity(num_str.len() + int_part.len() / 3);
    grouped.push_str(neg);
    for (idx, ch) in int_part.chars().enumerate() {
        if idx > 0 && (int_part.len() - idx).is_multiple_of(3) {
            grouped.push(',');
        }
        grouped.push(ch);
    }
    if let Some(frac) = frac_part {
        grouped.push('.');
        grouped.push_str(frac);
    }
    grouped
}

fn is_valid_var_name(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.is_empty() || bytes.len() > 32 {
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
/// Returns `(stripped_slice, byte_offset_from_raw)`.
fn strip_list_prefix(raw: &str, org_mode_enabled: bool) -> (&str, usize) {
    let trimmed = raw.trim_start();
    let indent = raw.len().saturating_sub(trimmed.len());

    // Bullet + checkbox: `- [ ] `, `- [x] `, `- [X] `, `- [-] `, `+ ...`, `* ...`
    let is_bullet = trimmed.starts_with("- ")
        || trimmed.starts_with("+ ")
        || ((!org_mode_enabled || indent > 0) && trimmed.starts_with("* "));
    if is_bullet {
        let after_bullet = &trimmed[2..];
        let mut offset = indent + 2;
        if let Some(box_bytes) = after_bullet.as_bytes().get(0..3)
            && matches!(box_bytes, b"[ ]" | b"[x]" | b"[X]" | b"[-]")
        {
            let rest = &after_bullet[3..];
            offset += 3;
            if let Some(stripped) = rest.strip_prefix(' ') {
                return (stripped.trim_start(), raw.len() - stripped.trim_start().len());
            }
            if rest.is_empty() {
                return ("", raw.len());
            }
        }
        let rest = after_bullet.trim_start();
        return (rest, offset + (after_bullet.len() - rest.len()));
    }

    // Ordered list prefix: `1. `, `2. `, `10. ` (must have space after '.')
    let digits = trimmed.bytes().take_while(u8::is_ascii_digit).count();
    if digits > 0
        && digits <= 4
        && trimmed.as_bytes().get(digits) == Some(&b'.')
        && trimmed.as_bytes().get(digits + 1) == Some(&b' ')
    {
        let after = &trimmed[digits + 2..];
        let rest = after.trim_start();
        return (
            rest,
            indent + digits + 2 + (after.len() - rest.len()),
        );
    }

    (trimmed, indent)
}

/// Extract candidate clauses before trailing `=` respecting list prefixes and prose delimiters.
fn candidate_clauses(lhs: &str, org_mode_enabled: bool) -> Vec<&str> {
    let mut out = Vec::with_capacity(3);
    let (stripped, _) = strip_list_prefix(lhs, org_mode_enabled);
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        return out;
    }
    out.push(trimmed);

    // Strip leading non-ASCII symbol/emoji prefix followed by whitespace (e.g. "🔥 5+5")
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

    // Split on explicit prose delimiters (':', ';', '—', '–', '|') from rightmost delimiter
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

fn contains_url_scheme(s: &str) -> bool {
    let lower = s.to_ascii_lowercase();
    lower.contains("http://")
        || lower.contains("https://")
        || lower.contains("mailto:")
        || lower.contains("file://")
}

/// Detect Markdown code fence opening (` ``` ` or `~~~`, len >= 3).
fn parse_md_fence_open(trimmed: &str) -> Option<(u8, usize)> {
    let first = *trimmed.as_bytes().first()?;
    if first != b'`' && first != b'~' {
        return None;
    }
    let count = trimmed.bytes().take_while(|&b| b == first).count();
    if count < 3 {
        return None;
    }
    // CommonMark: backtick fence info string cannot contain backticks
    if first == b'`' && trimmed[count..].contains('`') {
        return None;
    }
    Some((first, count))
}

fn is_md_fence_close(trimmed: &str, fence_byte: u8, fence_len: usize) -> bool {
    let count = trimmed.bytes().take_while(|&b| b == fence_byte).count();
    count >= fence_len && trimmed[count..].trim_end().is_empty()
}

fn is_heading_or_rule(raw: &str, org_mode_enabled: bool) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return true;
    }
    if org_mode_enabled {
        let stars = raw.bytes().take_while(|&b| b == b'*').count();
        if (1..=12).contains(&stars) && raw.as_bytes().get(stars) == Some(&b' ') {
            return true;
        }
    } else {
        let hashes = raw.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hashes) && raw.as_bytes().get(hashes) == Some(&b' ') {
            return true;
        }
    }
    // Horizontal rule (`---`, `***`, `___`)
    let non_ws: Vec<char> = trimmed.chars().filter(|c| !c.is_whitespace()).collect();
    non_ws.len() >= 3
        && matches!(non_ws[0], '-' | '*' | '_')
        && non_ws.iter().all(|&c| c == non_ws[0])
}

/// Parse a standalone numeric literal with optional leading `-`, optional currency symbol,
/// comma grouping, and optional `k`/`M`/`B` suffix (e.g. `12.50`, `$18`, `-$5.50`, `$1,850`).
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
    let (val, end_idx) = scan_number(num_str, 0)?;
    if end_idx != num_str.len() {
        return None;
    }
    let signed = if neg { -val } else { val };
    Some((signed, cur))
}

/// Extract a summable scalar item from a plain note line such as `12.50`, `$18`, `- coffee $5.50`, `rent: $1,850`.
fn extract_line_item_number(raw: &str, org_mode_enabled: bool) -> Option<(f64, Option<Currency>)> {
    if contains_url_scheme(raw) {
        return None;
    }
    let (stripped, _) = strip_list_prefix(raw, org_mode_enabled);
    let trimmed = stripped.trim();
    if trimmed.is_empty() {
        return None;
    }
    // 1. Whole stripped line is a number/price
    if let Some(item) = parse_standalone_item_number(trimmed) {
        return Some(item);
    }
    // 2. Right of prose delimiter (`rent: $1,850`)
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
    // 3. Last whitespace-separated token (`coffee $5.50`, `groceries 42.50`)
    let last_tok = trimmed.split_whitespace().last()?;
    parse_standalone_item_number(last_tok)
}

#[derive(Debug, Clone, Copy)]
struct LineRecord {
    item: Option<(f64, Option<Currency>)>,
    is_barrier: bool,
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

/// Evaluate all lines top-down for variable assignments, trailing-`=` math ghosts,
/// and `math_assignment` highlight spans.
pub fn evaluate_lines(
    lines: &[LineSlice<'_>],
    org_mode_enabled: bool,
) -> (Vec<MathGhost>, Vec<HighlightSpan>, bool) {
    let mut vars: HashMap<String, MathVal> = HashMap::new();
    let mut ghosts: Vec<MathGhost> = Vec::new();
    let mut spans: Vec<HighlightSpan> = Vec::new();
    let mut records: Vec<LineRecord> = Vec::with_capacity(lines.len());
    let mut last_result: Option<MathVal> = None;
    let mut truncated = false;

    let mut md_fence: Option<(u8, usize)> = None;
    let mut org_block_end: Option<String> = None;

    for line in lines {
        let raw = line.content;
        let trimmed = raw.trim();

        // Track Markdown code fences
        if let Some((f_byte, f_len)) = md_fence {
            if is_md_fence_close(trimmed, f_byte, f_len) {
                md_fence = None;
            }
            records.push(LineRecord {
                item: None,
                is_barrier: true,
            });
            continue;
        }
        if org_block_end.is_none()
            && let Some(fence) = parse_md_fence_open(trimmed)
        {
            md_fence = Some(fence);
            records.push(LineRecord {
                item: None,
                is_barrier: true,
            });
            continue;
        }

        // Track Org #+BEGIN_SRC / #+BEGIN_EXAMPLE ... #+END_* blocks
        let lower_trimmed = trimmed.to_ascii_lowercase();
        if let Some(ref expected_end) = org_block_end {
            if lower_trimmed.starts_with(expected_end.as_str()) {
                org_block_end = None;
            }
            records.push(LineRecord {
                item: None,
                is_barrier: true,
            });
            continue;
        }
        if let Some(rest) = lower_trimmed.strip_prefix("#+begin_") {
            let block_type = rest.split_whitespace().next().unwrap_or("");
            if matches!(block_type, "src" | "example" | "verbatim" | "export") {
                org_block_end = Some(format!("#+end_{block_type}"));
                records.push(LineRecord {
                    item: None,
                    is_barrier: true,
                });
                continue;
            }
        }

        if trimmed.is_empty() || is_heading_or_rule(raw, org_mode_enabled) {
            records.push(LineRecord {
                item: None,
                is_barrier: true,
            });
            continue;
        }

        if contains_url_scheme(raw) {
            records.push(LineRecord {
                item: None,
                is_barrier: false,
            });
            continue;
        }

        // Check for trailing '=' (optionally followed by horizontal spaces/tabs)
        let trimmed_end = raw.trim_end_matches([' ', '\t']);
        if let Some(lhs) = trimmed_end.strip_suffix('=') {
            if lhs.ends_with(['=', '!', '<', '>']) {
                records.push(LineRecord {
                    item: None,
                    is_barrier: false,
                });
                continue;
            }
            if ghosts.len() >= MAX_GHOSTS {
                truncated = true;
                records.push(LineRecord {
                    item: None,
                    is_barrier: false,
                });
                continue;
            }

            let eq_end_byte = trimmed_end.len();
            let utf16_offset = line
                .utf16_start
                .saturating_add(byte_to_utf16(raw, eq_end_byte));
            let trailing_u16 = line
                .content_utf16_len
                .saturating_sub(byte_to_utf16(raw, eq_end_byte));

            // 0. Check single-line assign + evaluate (`total = 45 + 18=`)
            let (stripped_lhs, strip_offset) = strip_list_prefix(lhs, org_mode_enabled);
            if let Some((var_part, rhs_part)) = stripped_lhs.split_once('=')
                && !rhs_part.contains('=')
            {
                let var_trimmed = var_part.trim();
                let rhs_trimmed = rhs_part.trim();
                if is_valid_var_name(var_trimmed)
                    && !rhs_trimmed.is_empty()
                    && let Some(eval) = eval_arithmetic(rhs_trimmed, &vars, last_result)
                {
                    let key = var_trimmed.to_ascii_lowercase();
                    if vars.contains_key(&key) || vars.len() < MAX_VARIABLES {
                        vars.insert(key, eval.val);
                    }
                    let var_lead_ws = var_part.len() - var_part.trim_start().len();
                    truncated |= push_assignment_span(
                        &mut spans,
                        line,
                        strip_offset + var_lead_ws,
                        var_trimmed.len(),
                    );
                    let (formatted, was_rounded) = format_math_val(eval.val);
                    let kind = if matches!(eval.val, MathVal::Percent(_)) || eval.used_percent {
                        GhostKind::Percent
                    } else if eval.used_var && !eval.used_op {
                        GhostKind::Variable
                    } else {
                        GhostKind::Arithmetic
                    };
                    ghosts.push(MathGhost {
                        line: line.index,
                        utf16_offset,
                        utf16_replace_len: trailing_u16,
                        formatted_result: truncate_utf8(&formatted, 128),
                        kind,
                        is_approximate: was_rounded,
                    });
                    last_result = Some(eval.val);
                    let rec_item = match eval.val {
                        MathVal::Scalar(v, c) => Some((v, c)),
                        MathVal::Percent(_) => None,
                    };
                    records.push(LineRecord {
                        item: rec_item,
                        is_barrier: false,
                    });
                    continue;
                }
            }

            let mut line_record = LineRecord {
                item: None,
                is_barrier: false,
            };

            for clause in candidate_clauses(lhs, org_mode_enabled) {
                // 1. Check vertical contiguous-block aggregation (`sum=`, `total=`, `avg=`, `average=`)
                let lower_clause = clause.to_ascii_lowercase();
                if matches!(lower_clause.as_str(), "sum" | "total" | "avg" | "average")
                    && !vars.contains_key(&lower_clause)
                {
                    let mut collected: Vec<(f64, Option<Currency>)> = Vec::new();
                    for prev in records.iter().rev() {
                        if prev.is_barrier {
                            break;
                        }
                        if let Some(item) = prev.item {
                            collected.push(item);
                        }
                    }
                    if !collected.is_empty() {
                        let sum: f64 = collected.iter().map(|(v, _)| *v).sum();
                        let val_num = if matches!(lower_clause.as_str(), "avg" | "average") {
                            sum / (collected.len() as f64)
                        } else {
                            sum
                        };
                        let first_cur = collected[0].1;
                        let shared_cur = if first_cur.is_some()
                            && collected.iter().all(|(_, c)| *c == first_cur)
                        {
                            first_cur
                        } else {
                            None
                        };
                        let agg_val = MathVal::Scalar(val_num, shared_cur);
                        let (formatted, was_rounded) = format_math_val(agg_val);
                        ghosts.push(MathGhost {
                            line: line.index,
                            utf16_offset,
                            utf16_replace_len: trailing_u16,
                            formatted_result: truncate_utf8(&formatted, 128),
                            kind: GhostKind::Arithmetic,
                            is_approximate: was_rounded,
                        });
                        last_result = Some(agg_val);
                        line_record = LineRecord {
                            item: Some((val_num, shared_cur)),
                            is_barrier: true,
                        };
                        break;
                    }
                }

                // 2. Check unit conversion (`60mph to km/h`, `1 mm to m`, `1h 30m to min`)
                if let Some((raw_num, unit_label)) = eval_conversion(clause, &vars, last_result) {
                    let num = if raw_num == 0.0 { 0.0 } else { raw_num };
                    let max_dec = if num != 0.0 && num.abs() < 1.0 { 6 } else { 2 };
                    let (num_str, was_rounded) = format_number(num, max_dec);
                    let formatted = truncate_utf8(&format!("{num_str} {unit_label}"), 128);
                    ghosts.push(MathGhost {
                        line: line.index,
                        utf16_offset,
                        utf16_replace_len: trailing_u16,
                        formatted_result: formatted,
                        kind: GhostKind::UnitConversion,
                        is_approximate: was_rounded,
                    });
                    last_result = Some(MathVal::Scalar(num, None));
                    line_record.item = Some((num, None));
                    break;
                }

                // 3. Check compound duration math (`1h 30m + 45m=`)
                if let Some((formatted, was_rounded)) =
                    eval_duration_expr(clause, &vars, last_result)
                {
                    ghosts.push(MathGhost {
                        line: line.index,
                        utf16_offset,
                        utf16_replace_len: trailing_u16,
                        formatted_result: truncate_utf8(&formatted, 128),
                        kind: GhostKind::UnitConversion,
                        is_approximate: was_rounded,
                    });
                    break;
                }

                // 4. Check arithmetic / percent / variable / currency expression
                if let Some(eval) = eval_arithmetic(clause, &vars, last_result) {
                    if !(eval.used_op || eval.used_var || eval.used_percent) {
                        continue;
                    }
                    let (formatted, was_rounded) = format_math_val(eval.val);
                    let kind = if matches!(eval.val, MathVal::Percent(_)) || eval.used_percent {
                        GhostKind::Percent
                    } else if eval.used_var && !eval.used_op {
                        GhostKind::Variable
                    } else {
                        GhostKind::Arithmetic
                    };
                    ghosts.push(MathGhost {
                        line: line.index,
                        utf16_offset,
                        utf16_replace_len: trailing_u16,
                        formatted_result: truncate_utf8(&formatted, 128),
                        kind,
                        is_approximate: was_rounded,
                    });
                    last_result = Some(eval.val);
                    if let MathVal::Scalar(v, c) = eval.val {
                        line_record.item = Some((v, c));
                    }
                    break;
                }
            }

            records.push(line_record);
            continue;
        }

        // Non-trailing-'=' lines: check variable assignments, committed `expr = val` lines, or bare item numbers
        let (stripped_raw, strip_offset) = strip_list_prefix(raw, org_mode_enabled);
        let mut line_record = LineRecord {
            item: None,
            is_barrier: false,
        };

        if let Some((lhs_var, rhs_expr)) = stripped_raw.split_once('=') {
            if !rhs_expr.contains('=') {
                let name = lhs_var.trim();
                let rhs = rhs_expr.trim();
                if is_valid_var_name(name)
                    && !rhs.is_empty()
                    && let Some(eval) = eval_arithmetic(rhs, &vars, last_result)
                {
                    let key = name.to_ascii_lowercase();
                    if vars.contains_key(&key) || vars.len() < MAX_VARIABLES {
                        vars.insert(key, eval.val);
                    }
                    let var_lead_ws = lhs_var.len() - lhs_var.trim_start().len();
                    truncated |= push_assignment_span(
                        &mut spans,
                        line,
                        strip_offset + var_lead_ws,
                        name.len(),
                    );
                    if let MathVal::Scalar(v, c) = eval.val {
                        line_record.item = Some((v, c));
                    }
                } else if !rhs.is_empty()
                    && let Some((val, cur)) = parse_standalone_item_number(rhs)
                {
                    // Committed calculation line such as `45 + 18 = 63` or `sum = 63`
                    let is_agg_line = matches!(
                        name.to_ascii_lowercase().as_str(),
                        "sum" | "total" | "avg" | "average"
                    );
                    let lhs_valid_math = candidate_clauses(lhs_var, org_mode_enabled).into_iter().any(|c| {
                        eval_arithmetic(c, &vars, last_result).is_some()
                            || eval_conversion(c, &vars, last_result).is_some()
                    });
                    if is_agg_line || lhs_valid_math {
                        let committed = MathVal::Scalar(val, cur);
                        last_result = Some(committed);
                        line_record = LineRecord {
                            item: Some((val, cur)),
                            is_barrier: is_agg_line,
                        };
                    }
                }
            } else if let Some((before_last, committed_rhs)) = stripped_raw.rsplit_once('=')
                && let Some((val, cur)) = parse_standalone_item_number(committed_rhs)
            {
                // Committed single-line assign+eval such as `total = 45 + 18 = 63`
                let committed = MathVal::Scalar(val, cur);
                if let Some((var_part, _)) = before_last.split_once('=') {
                    let name = var_part.trim();
                    if is_valid_var_name(name) {
                        let key = name.to_ascii_lowercase();
                        if vars.contains_key(&key) || vars.len() < MAX_VARIABLES {
                            vars.insert(key, committed);
                        }
                        let var_lead_ws = var_part.len() - var_part.trim_start().len();
                        truncated |= push_assignment_span(
                            &mut spans,
                            line,
                            strip_offset + var_lead_ws,
                            name.len(),
                        );
                    }
                }
                last_result = Some(committed);
                line_record.item = Some((val, cur));
            }
        } else {
            line_record.item = extract_line_item_number(raw, org_mode_enabled);
        }

        records.push(line_record);
    }

    (ghosts, spans, truncated)
}
