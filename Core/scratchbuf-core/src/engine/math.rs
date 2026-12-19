// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

//! Prose-safe everyday inline trailing-`=` math evaluator.

use std::collections::HashMap;

use super::types::{
    GhostKind, LineSlice, MAX_AST_DEPTH, MAX_GHOSTS, MAX_VARIABLES, MathGhost, ThousandsSep,
    byte_to_utf16, truncate_utf8,
};

#[derive(Debug, Clone, Copy)]
enum MathVal {
    Scalar(f64),
    Percent(f64),
}

impl MathVal {
    fn as_scalar(self) -> f64 {
        match self {
            Self::Scalar(v) => v,
            Self::Percent(p) => p / 100.0,
        }
    }

    fn is_finite(self) -> bool {
        match self {
            Self::Scalar(v) | Self::Percent(v) => v.is_finite(),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
enum Tok {
    Num(f64),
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
    Currency,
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
        "fpm" | "ft/min" => UnitDef { dim: Dim::Speed, canonical: "fpm", to_base: 0.3048 / 60.0, offset: 0.0 },
        "kt" | "kts" | "knot" | "knots" => UnitDef { dim: Dim::Speed, canonical: "kt", to_base: 1852.0 / 3600.0, offset: 0.0 },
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
        // Volume (base: liter)
        "ml" => UnitDef { dim: Dim::Volume, canonical: "mL", to_base: 0.001, offset: 0.0 },
        "l" | "liter" | "liters" => UnitDef { dim: Dim::Volume, canonical: "L", to_base: 1.0, offset: 0.0 },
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
        // Bundled offline reference currencies (base: USD, ECB reference snapshot)
        "usd" | "$" => UnitDef { dim: Dim::Currency, canonical: "USD", to_base: 1.0, offset: 0.0 },
        "eur" | "€" => UnitDef { dim: Dim::Currency, canonical: "EUR", to_base: 1.0 / 0.92, offset: 0.0 },
        "gbp" | "£" => UnitDef { dim: Dim::Currency, canonical: "GBP", to_base: 1.0 / 0.79, offset: 0.0 },
        "cad" => UnitDef { dim: Dim::Currency, canonical: "CAD", to_base: 1.0 / 1.38, offset: 0.0 },
        "jpy" | "¥" => UnitDef { dim: Dim::Currency, canonical: "JPY", to_base: 1.0 / 154.0, offset: 0.0 },
        "mxn" => UnitDef { dim: Dim::Currency, canonical: "MXN", to_base: 1.0 / 20.1, offset: 0.0 },
        "aud" => UnitDef { dim: Dim::Currency, canonical: "AUD", to_base: 1.0 / 1.54, offset: 0.0 },
        "chf" => UnitDef { dim: Dim::Currency, canonical: "CHF", to_base: 1.0 / 0.88, offset: 0.0 },
        _ => return None,
    };
    Some(def)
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
        let b = bytes[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        match b {
            b'+' => { tokens.push(Tok::Plus); i += 1; }
            b'-' => { tokens.push(Tok::Minus); i += 1; }
            b'*' => { tokens.push(Tok::Star); i += 1; }
            b'/' => { tokens.push(Tok::Slash); i += 1; }
            b'^' => { tokens.push(Tok::Caret); i += 1; }
            b'%' => { tokens.push(Tok::Percent); i += 1; }
            b'(' => { tokens.push(Tok::LParen); i += 1; }
            b')' => { tokens.push(Tok::RParen); i += 1; }
            b'0'..=b'9' | b'.' => {
                let start = i;
                let mut seen_dot = b == b'.';
                i += 1;
                while i < bytes.len() {
                    let c = bytes[i];
                    if c.is_ascii_digit()
                        || (c == b','
                            && !seen_dot
                            && i + 3 < bytes.len()
                            && bytes[i + 1].is_ascii_digit())
                    {
                        i += 1;
                    } else if c == b'.' && !seen_dot {
                        seen_dot = true;
                        i += 1;
                    } else {
                        break;
                    }
                }
                let cleaned = src[start..i].replace(',', "");
                let num = cleaned.parse::<f64>().ok()?;
                if !num.is_finite() {
                    return None;
                }
                tokens.push(Tok::Num(num));
            }
            b'a'..=b'z' | b'A'..=b'Z' | b'_' => {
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

struct Parser<'a> {
    tokens: &'a [Tok],
    pos: usize,
    vars: &'a HashMap<String, MathVal>,
    used_op: bool,
    used_var: bool,
    used_percent: bool,
}

impl<'a> Parser<'a> {
    fn new(tokens: &'a [Tok], vars: &'a HashMap<String, MathVal>) -> Self {
        Self {
            tokens,
            pos: 0,
            vars,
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
                        (MathVal::Scalar(a), MathVal::Percent(p)) => {
                            self.used_percent = true;
                            MathVal::Scalar(a * (1.0 + p / 100.0))
                        }
                        (MathVal::Percent(p1), MathVal::Percent(p2)) => {
                            self.used_percent = true;
                            MathVal::Percent(p1 + p2)
                        }
                        (a, b) => MathVal::Scalar(a.as_scalar() + b.as_scalar()),
                    };
                }
                Tok::Minus => {
                    self.bump();
                    let rhs = self.parse_term(depth + 1)?;
                    self.used_op = true;
                    lhs = match (lhs, rhs) {
                        (MathVal::Scalar(a), MathVal::Percent(p)) => {
                            self.used_percent = true;
                            MathVal::Scalar(a * (1.0 - p / 100.0))
                        }
                        (MathVal::Percent(p1), MathVal::Percent(p2)) => {
                            self.used_percent = true;
                            MathVal::Percent(p1 - p2)
                        }
                        (a, b) => MathVal::Scalar(a.as_scalar() - b.as_scalar()),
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
        let mut lhs = self.parse_power(depth + 1)?;
        let mut loop_guard = 0usize;
        while let Some(tok) = self.peek() {
            loop_guard += 1;
            if loop_guard > 256 {
                return None;
            }
            match tok {
                Tok::Star => {
                    self.bump();
                    let rhs = self.parse_power(depth + 1)?;
                    self.used_op = true;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar());
                }
                Tok::Slash => {
                    self.bump();
                    let rhs = self.parse_power(depth + 1)?;
                    let denom = rhs.as_scalar();
                    if denom == 0.0 {
                        return None;
                    }
                    self.used_op = true;
                    lhs = MathVal::Scalar(lhs.as_scalar() / denom);
                }
                Tok::Ident(word) if word == "of" => {
                    self.bump();
                    let rhs = self.parse_power(depth + 1)?;
                    self.used_op = true;
                    self.used_percent = true;
                    lhs = MathVal::Scalar(lhs.as_scalar() * rhs.as_scalar());
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_power(&mut self, depth: usize) -> Option<MathVal> {
        if depth > MAX_AST_DEPTH {
            return None;
        }
        let base = self.parse_unary(depth + 1)?;
        if matches!(self.peek(), Some(Tok::Caret)) {
            self.bump();
            let exp = self.parse_power(depth + 1)?;
            self.used_op = true;
            let res = base.as_scalar().powf(exp.as_scalar());
            if !res.is_finite() {
                return None;
            }
            return Some(MathVal::Scalar(res));
        }
        Some(base)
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
                    MathVal::Scalar(v) => MathVal::Scalar(-v),
                    MathVal::Percent(p) => MathVal::Percent(-p),
                })
            }
            _ => self.parse_postfix(depth + 1),
        }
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
            Tok::Num(n) => Some(MathVal::Scalar(n)),
            Tok::Ident(name) => {
                if name == "pi" {
                    return Some(MathVal::Scalar(std::f64::consts::PI));
                }
                let &bound = self.vars.get(&name)?;
                self.used_var = true;
                Some(bound)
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

fn eval_arithmetic(expr: &str, vars: &HashMap<String, MathVal>) -> Option<EvalOutput> {
    let tokens = tokenize(expr)?;
    if tokens.is_empty() {
        return None;
    }
    let mut parser = Parser::new(&tokens, vars);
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

/// Try to parse `<value> <from_unit> (to|in) <to_unit>` (including compound `5 ft 8 in to cm`).
fn eval_conversion(
    clause: &str,
    vars: &HashMap<String, MathVal>,
) -> Option<(f64, &'static str, GhostKind)> {
    // Split on case-insensitive " to " or " in "
    let lower = clause.to_ascii_lowercase();
    let (lhs_raw, rhs_raw) = if let Some(idx) = lower.rfind(" to ") {
        (&clause[..idx], &clause[idx + 4..])
    } else {
        let idx = lower.rfind(" in ")?;
        (&clause[..idx], &clause[idx + 4..])
    };

    let dst = lookup_unit(rhs_raw.trim())?;
    let lhs = lhs_raw.trim();

    // Support compound feet + inches (`5 ft 8 in to cm`)
    if dst.dim == Dim::Length {
        let parts: Vec<&str> = lhs.split_whitespace().collect();
        if parts.len() == 4
            && matches!(parts[1].to_ascii_lowercase().as_str(), "ft" | "foot" | "feet")
            && matches!(parts[3].to_ascii_lowercase().as_str(), "in" | "inch" | "inches")
            && let (Ok(ft), Ok(inches)) = (parts[0].parse::<f64>(), parts[2].parse::<f64>())
        {
            let meters = ft * 0.3048 + inches * 0.0254;
            let converted = meters / dst.to_base;
            if converted.is_finite() {
                return Some((converted, dst.canonical, GhostKind::UnitConversion));
            }
        }
    }

    // Try 2-word source unit (e.g., "fl oz", "sq ft", "sq m") then 1-word source unit
    let words: Vec<&str> = lhs.split_whitespace().collect();
    if words.len() < 2 {
        return None;
    }

    let (value_str, src) = if words.len() >= 3
        && let Some(two_word) = lookup_unit(&format!("{} {}", words[words.len() - 2], words[words.len() - 1]))
    {
        (words[..words.len() - 2].join(" "), two_word)
    } else {
        let one_word = lookup_unit(words[words.len() - 1])?;
        (words[..words.len() - 1].join(" "), one_word)
    };

    if src.dim != dst.dim {
        return None;
    }

    let evaluated = eval_arithmetic(&value_str, vars)?;
    let num = evaluated.val.as_scalar();
    let base = num * src.to_base + src.offset;
    let out = (base - dst.offset) / dst.to_base;
    if !out.is_finite() {
        return None;
    }
    let kind = if dst.dim == Dim::Currency {
        GhostKind::CurrencyConversion
    } else {
        GhostKind::UnitConversion
    };
    Some((out, dst.canonical, kind))
}

/// Format a finite float cleanly (exact integers have no decimals; extreme magnitudes use compact scientific notation).
fn format_number(val: f64, max_decimals: usize, sep: ThousandsSep) -> (String, bool) {
    let cleaned = if val == 0.0 || val.abs() < 1e-300 { 0.0 } else { val };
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
        let int_str = format!("{rounded_int:.0}");
        return (apply_thousands(&int_str, sep), false);
    }

    let raw = format!("{cleaned:.max_decimals$}");
    let trimmed = raw.trim_end_matches('0').trim_end_matches('.');
    let parsed_back = trimmed.parse::<f64>().unwrap_or(cleaned);
    let was_rounded = (cleaned - parsed_back).abs() > 1e-9;
    (apply_thousands(trimmed, sep), was_rounded)
}

fn apply_thousands(num_str: &str, sep: ThousandsSep) -> String {
    let sep_str = match sep {
        ThousandsSep::None => return num_str.to_string(),
        ThousandsSep::Comma => ",",
        ThousandsSep::ThinSpace => "\u{2009}",
    };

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
            grouped.push_str(sep_str);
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

/// Extract the candidate clause before trailing `=` respecting prose-safe delimiters.
fn candidate_clauses(lhs: &str) -> Vec<&str> {
    let mut out = Vec::with_capacity(3);
    let trimmed = lhs.trim();
    if trimmed.is_empty() {
        return out;
    }
    out.push(trimmed);

    // Strip leading non-ASCII symbol/emoji prefix followed by whitespace (e.g. "🔥 5+5")
    if let Some(first_ch) = trimmed.chars().next()
        && !first_ch.is_ascii()
        && let Some(ws_idx) = trimmed.find(char::is_whitespace)
    {
        let after = trimmed[ws_idx..].trim_start();
        if !after.is_empty() {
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

/// Evaluate all lines top-down for variable assignments and trailing-`=` math ghosts.
pub fn evaluate_lines(lines: &[LineSlice<'_>], sep: ThousandsSep) -> (Vec<MathGhost>, bool) {
    let mut vars: HashMap<String, MathVal> = HashMap::new();
    let mut ghosts: Vec<MathGhost> = Vec::new();
    let mut truncated = false;

    for line in lines {
        let raw = line.content;
        if raw.trim().is_empty() || contains_url_scheme(raw) {
            continue;
        }

        // Check for trailing '=' (optionally followed by horizontal spaces/tabs)
        let trimmed_end = raw.trim_end_matches([' ', '\t']);
        if let Some(lhs) = trimmed_end.strip_suffix('=') {
            // Avoid matching "==" or ">=" or "<=" or "!="
            if lhs.ends_with(['=', '!', '<', '>']) {
                continue;
            }
            if ghosts.len() >= MAX_GHOSTS {
                truncated = true;
                continue;
            }

            let eq_end_byte = trimmed_end.len();
            let utf16_offset = line
                .utf16_start
                .saturating_add(byte_to_utf16(raw, eq_end_byte));
            let trailing_u16 = line
                .content_utf16_len
                .saturating_sub(byte_to_utf16(raw, eq_end_byte));

            for clause in candidate_clauses(lhs) {
                // 1. Check unit / currency conversion first
                if let Some((raw_num, unit_label, kind)) = eval_conversion(clause, &vars) {
                    let num = if raw_num == 0.0 { 0.0 } else { raw_num };
                    let (num_str, _) = format_number(num, 2, sep);
                    let formatted = truncate_utf8(&format!("{num_str} {unit_label}"), 128);
                    ghosts.push(MathGhost {
                        line: line.index,
                        utf16_offset,
                        utf16_replace_len: trailing_u16,
                        expression: truncate_utf8(clause, 512),
                        formatted_result: formatted,
                        numeric_value: num,
                        unit: Some(unit_label.to_string()),
                        kind,
                        is_approximate: true,
                    });
                    break;
                }

                // 2. Check arithmetic / percent / variable expression
                if let Some(eval) = eval_arithmetic(clause, &vars) {
                    // Require an operator, percentage, or variable reference (never fire on bare "42=")
                    if !(eval.used_op || eval.used_var || eval.used_percent) {
                        continue;
                    }
                    let raw_num = eval.val.as_scalar();
                    let num = if raw_num == 0.0 { 0.0 } else { raw_num };
                    let (formatted, was_rounded) = format_number(num, 6, sep);
                    let kind = if eval.used_percent {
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
                        expression: truncate_utf8(clause, 512),
                        formatted_result: truncate_utf8(&formatted, 128),
                        numeric_value: num,
                        unit: None,
                        kind,
                        is_approximate: was_rounded,
                    });
                    break;
                }
            }
            continue;
        }

        // Otherwise check simple top-down variable assignment (`rent = 1850` or `tax = 8.25%`)
        if vars.len() < MAX_VARIABLES
            && let Some((lhs_var, rhs_expr)) = raw.split_once('=')
            && !rhs_expr.contains('=')
        {
            let name = lhs_var.trim();
            let rhs = rhs_expr.trim();
            if is_valid_var_name(name)
                && !rhs.is_empty()
                && let Some(eval) = eval_arithmetic(rhs, &vars)
            {
                vars.insert(name.to_ascii_lowercase(), eval.val);
            }
        }
    }

    (ghosts, truncated)
}
