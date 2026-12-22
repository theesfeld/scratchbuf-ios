// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Everyday unit conversions, compound durations (F7.2), hex/bin/oct conversions (F7.1),
//! and Howard Hinnant pure-math civil date arithmetic (F7.2).

use std::collections::HashMap;

use super::MathVal;
use super::format::{format_days_diff, format_iso_date};
use super::parser::{Tok, eval_arithmetic, lookup_var_ci, parse_strict_decimal};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dim {
    Length,
    Speed,
    Mass,
    Temp,
    Volume,
    Area,
    Time,
    Data,
}

pub struct UnitDef {
    pub dim: Dim,
    pub canonical: &'static str,
    pub to_base: f64,
    pub offset: f64,
}

pub fn lookup_unit(raw: &str) -> Option<UnitDef> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let mut buf = [0u8; 24];
    let mut len = 0usize;
    if trimmed.is_ascii() {
        if trimmed.len() > buf.len() {
            return None;
        }
        for &b in trimmed.as_bytes() {
            buf[len] = b.to_ascii_lowercase();
            len += 1;
        }
    } else {
        for ch in trimmed.chars() {
            if ch == '°' {
                continue;
            }
            if !ch.is_ascii() || len >= buf.len() {
                return None;
            }
            buf[len] = (ch as u8).to_ascii_lowercase();
            len += 1;
        }
    }
    let norm = std::str::from_utf8(&buf[..len]).ok()?;
    let def = match norm {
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
        "w" | "wk" | "wks" | "week" | "weeks" => UnitDef { dim: Dim::Time, canonical: "wk", to_base: 604_800.0, offset: 0.0 },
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

/// Zero-allocation lookup for supported two-word units (`fl oz`, `sq ft`, `sq m`).
pub fn lookup_unit_two_words(w1: &str, w2: &str) -> Option<UnitDef> {
    if w1.eq_ignore_ascii_case("fl") && w2.eq_ignore_ascii_case("oz") {
        lookup_unit("fl oz")
    } else if w1.eq_ignore_ascii_case("sq") && w2.eq_ignore_ascii_case("ft") {
        lookup_unit("sq ft")
    } else if w1.eq_ignore_ascii_case("sq") && w2.eq_ignore_ascii_case("m") {
        lookup_unit("sq m")
    } else {
        None
    }
}

/// Duration unit multiplier in seconds (lowercase `m` = minutes, uppercase `M` rejected).
pub fn duration_unit_seconds(unit: &str) -> Option<(f64, bool)> {
    if unit == "m" {
        return Some((60.0, false));
    }
    if unit == "M" || unit.is_empty() || unit.len() > 7 || !unit.is_ascii() {
        return None;
    }
    let mut buf = [0u8; 8];
    for (dst, &b) in buf.iter_mut().zip(unit.as_bytes()) {
        *dst = b.to_ascii_lowercase();
    }
    match &buf[..unit.len()] {
        b"w" | b"wk" | b"wks" | b"week" | b"weeks" => Some((604_800.0, true)),
        b"d" | b"day" | b"days" => Some((86_400.0, true)),
        b"h" | b"hr" | b"hrs" | b"hour" | b"hours" => Some((3_600.0, false)),
        b"min" | b"mins" | b"minute" | b"minutes" => Some((60.0, false)),
        b"s" | b"sec" | b"secs" | b"second" | b"seconds" => Some((1.0, false)),
        _ => None,
    }
}

/// Split an attached number+unit token by scanning the LEADING numeric prefix so
/// area units containing digits (`100m^2`, `100ft2`) split cleanly into `("100", "m^2")`.
pub fn split_attached_number_unit(token: &str) -> Option<(&str, &str)> {
    let bytes = token.as_bytes();
    if bytes.is_empty() {
        return None;
    }

    let split = if bytes[0] == b'(' {
        let mut depth = 0usize;
        let mut close_idx: Option<usize> = None;
        for (idx, &b) in bytes.iter().enumerate() {
            if b == b'(' {
                depth += 1;
            } else if b == b')' {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    close_idx = Some(idx + 1);
                    break;
                }
            }
        }
        close_idx?
    } else {
        let mut idx = 0usize;
        if matches!(bytes[idx], b'-' | b'+') {
            idx += 1;
        }
        let mut has_digit = false;
        while idx < bytes.len() {
            let b = bytes[idx];
            if b.is_ascii_digit() {
                has_digit = true;
                idx += 1;
            } else if matches!(b, b',' | b'.') {
                idx += 1;
            } else {
                break;
            }
        }
        if !has_digit {
            return None;
        }
        idx
    };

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

/// Parse a compound duration atom like `1h 30m`, `-45m`, `2 hr 15 min`, `1d 4h 30s`
/// with strict 3-digit comma validation.
pub fn parse_duration_atom(s: &str) -> Option<(f64, bool)> {
    let trimmed = s.trim();
    if trimmed.is_empty() {
        return None;
    }
    let (neg, body) = if let Some(rest) = trimmed.strip_prefix('-') {
        (true, rest.trim_start())
    } else if let Some(rest) = trimmed.strip_prefix('−') {
        (true, rest.trim_start())
    } else {
        (false, trimmed)
    };
    let mut iter = body.split_whitespace();
    let mut total_secs = 0.0f64;
    let mut has_days = false;
    let mut matched_any = false;

    while let Some(w) = iter.next() {
        if let Some((num_s, unit_s)) = split_attached_number_unit(w)
            && let Some((mult, is_day)) = duration_unit_seconds(unit_s)
            && let Some(val) = parse_strict_decimal(num_s)
        {
            total_secs += val * mult;
            has_days |= is_day;
            matched_any = true;
            continue;
        }
        if let Some(unit_w) = iter.next()
            && let Some((mult, is_day)) = duration_unit_seconds(unit_w)
            && let Some(val) = parse_strict_decimal(w)
        {
            total_secs += val * mult;
            has_days |= is_day;
            matched_any = true;
            continue;
        }
        return None;
    }

    if matched_any && total_secs.is_finite() {
        Some((if neg { -total_secs } else { total_secs }, has_days))
    } else {
        None
    }
}

fn resolve_duration_operand(
    seg: &str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
) -> Option<(f64, bool)> {
    if let Some(atom) = parse_duration_atom(seg) {
        return Some(atom);
    }
    let trimmed = seg.trim();
    if (trimmed.eq_ignore_ascii_case("ans") || trimmed.eq_ignore_ascii_case("prev"))
        && let Some(MathVal::Duration(secs, has_days)) = last_result
    {
        return Some((secs, has_days));
    }
    if let Some(MathVal::Duration(secs, has_days)) = lookup_var_ci(vars, trimmed) {
        return Some((secs, has_days));
    }
    None
}

/// Fast byte-level screen for duration expressions: returns `(has_mul_div, has_add_sub)`
/// only when `clause` contains at least one ASCII letter/`_` and at least one operator.
fn screen_duration_clause(clause: &str) -> Option<(bool, bool)> {
    let mut has_ident = false;
    let mut has_mul_div = false;
    let mut has_add_sub = false;
    for &b in clause.as_bytes() {
        if b.is_ascii_alphabetic() || b == b'_' {
            has_ident = true;
        } else if matches!(b, b'*' | b'/') {
            has_mul_div = true;
        } else if matches!(b, b'+' | b'-') {
            has_add_sub = true;
        } else if b >= 0x80 {
            has_mul_div = true;
            has_add_sub = true;
        }
    }
    if has_ident && (has_mul_div || has_add_sub) {
        Some((has_mul_div, has_add_sub))
    } else {
        None
    }
}

#[derive(Debug, Clone, Copy)]
enum DurTermVal {
    Dur(f64, bool),
    Scalar(f64),
}

fn resolve_duration_factor<'a>(
    seg: &'a str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    tok_buf: &mut Vec<Tok<'a>>,
) -> Option<DurTermVal> {
    if let Some((secs, has_days)) = resolve_duration_operand(seg, vars, last_result) {
        return Some(DurTermVal::Dur(secs, has_days));
    }
    let eval = eval_arithmetic(seg, vars, last_result, tok_buf)?;
    if eval.val.currency().is_some() {
        return None;
    }
    eval.val.as_scalar().map(DurTermVal::Scalar)
}

fn combine_duration_factor(acc: DurTermVal, rhs: DurTermVal, is_div: bool) -> Option<DurTermVal> {
    let out = match (acc, is_div, rhs) {
        (DurTermVal::Dur(s, d), false, DurTermVal::Scalar(k))
        | (DurTermVal::Scalar(k), false, DurTermVal::Dur(s, d)) => DurTermVal::Dur(s * k, d),
        (DurTermVal::Scalar(a), false, DurTermVal::Scalar(b)) => DurTermVal::Scalar(a * b),
        (DurTermVal::Dur(s, d), true, DurTermVal::Scalar(k)) if k != 0.0 => {
            DurTermVal::Dur(s / k, d)
        }
        (DurTermVal::Scalar(a), true, DurTermVal::Scalar(b)) if b != 0.0 => {
            DurTermVal::Scalar(a / b)
        }
        _ => return None,
    };
    match out {
        DurTermVal::Dur(v, _) | DurTermVal::Scalar(v) if v.is_finite() => Some(out),
        _ => None,
    }
}

/// Evaluate a single duration multiplicative term left-to-right respecting parentheses.
/// Returns `(seconds, has_days, used_mul_or_div)`.
fn eval_duration_term<'a>(
    term: &'a str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    tok_buf: &mut Vec<Tok<'a>>,
) -> Option<(f64, bool, bool)> {
    let mut paren_depth = 0usize;
    let mut start = 0usize;
    let mut acc: Option<DurTermVal> = None;
    let mut pending_div = false;
    let mut used_mul_div = false;

    for (idx, ch) in term.char_indices() {
        match ch {
            '(' => paren_depth += 1,
            ')' => paren_depth = paren_depth.checked_sub(1)?,
            '*' | '×' | '/' | '÷' if paren_depth == 0 => {
                let seg = term[start..idx].trim();
                if seg.is_empty() {
                    return None;
                }
                let val = resolve_duration_factor(seg, vars, last_result, tok_buf)?;
                acc = Some(match acc {
                    None => val,
                    Some(prev) => combine_duration_factor(prev, val, pending_div)?,
                });
                pending_div = matches!(ch, '/' | '÷');
                used_mul_div = true;
                start = idx + ch.len_utf8();
            }
            _ => {}
        }
    }
    if paren_depth != 0 {
        return None;
    }
    let tail = term[start..].trim();
    if tail.is_empty() {
        return None;
    }
    let val = resolve_duration_factor(tail, vars, last_result, tok_buf)?;
    let final_val = match acc {
        None => val,
        Some(prev) => combine_duration_factor(prev, val, pending_div)?,
    };
    match final_val {
        DurTermVal::Dur(secs, has_days) if secs.is_finite() => {
            Some((secs, has_days, used_mul_div))
        }
        _ => None,
    }
}

/// Evaluate compound duration math with full PEMDAS precedence:
/// `1h 30m + 45m`, `ans - 15m`, `2 * 1h 30m`, `1h / 2 * 3`, `1h / (2 * 3)`, `3h / 2`.
pub fn eval_duration_expr<'a>(
    clause: &'a str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    tok_buf: &mut Vec<Tok<'a>>,
) -> Option<(f64, bool)> {
    let _ = screen_duration_clause(clause)?;

    let mut total_secs = 0.0f64;
    let mut has_days = false;
    let mut sign = 1.0f64;
    let mut start = 0usize;
    let mut paren_depth = 0usize;
    let mut prev_non_ws: Option<char> = None;
    let mut has_add_op = false;
    let mut has_mul_op = false;

    for (idx, ch) in clause.char_indices() {
        if ch == '(' {
            paren_depth += 1;
        } else if ch == ')' {
            paren_depth = paren_depth.checked_sub(1)?;
        } else if paren_depth == 0 && matches!(ch, '+' | '-' | '−') {
            if prev_non_ws.is_none() {
                if ch != '+' {
                    sign = -1.0;
                }
                start = idx + ch.len_utf8();
                prev_non_ws = Some(ch);
                continue;
            }
            if matches!(prev_non_ws, Some('*' | '×' | '/' | '÷')) {
                prev_non_ws = Some(ch);
                continue;
            }
            let segment = clause[start..idx].trim();
            if segment.is_empty() {
                return None;
            }
            let (secs, is_day, used_mul) = eval_duration_term(segment, vars, last_result, tok_buf)?;
            total_secs += sign * secs;
            has_days |= is_day;
            has_add_op = true;
            has_mul_op |= used_mul;
            sign = if ch == '+' { 1.0 } else { -1.0 };
            start = idx + ch.len_utf8();
        }
        if !ch.is_whitespace() {
            prev_non_ws = Some(ch);
        }
    }
    if paren_depth != 0 {
        return None;
    }
    let tail = clause[start..].trim();
    if tail.is_empty() {
        return None;
    }
    let (secs, is_day, used_mul) = eval_duration_term(tail, vars, last_result, tok_buf)?;
    has_mul_op |= used_mul;
    if !has_add_op && !has_mul_op {
        return None;
    }
    total_secs += sign * secs;
    has_days |= is_day;
    total_secs.is_finite().then_some((total_secs, has_days))
}

/// Split `<lhs> (to|in) <rhs>` in a single reverse pass, giving `" to "` priority over `" in "`.
pub fn split_to_or_in(clause: &str) -> Option<(&str, &str)> {
    let bytes = clause.as_bytes();
    if bytes.len() < 6 {
        return None;
    }
    let mut last_in: Option<usize> = None;
    let mut i = bytes.len() - 5;
    loop {
        if bytes[i] == b' ' && bytes[i + 3] == b' ' {
            let b1 = bytes[i + 1];
            let b2 = bytes[i + 2];
            if b1.eq_ignore_ascii_case(&b't') && b2.eq_ignore_ascii_case(&b'o') {
                return Some((&clause[..i], &clause[i + 4..]));
            }
            if last_in.is_none()
                && b1.eq_ignore_ascii_case(&b'i')
                && b2.eq_ignore_ascii_case(&b'n')
            {
                last_in = Some(i);
            }
        }
        if i <= 1 {
            break;
        }
        i -= 1;
    }
    let idx = last_in?;
    Some((&clause[..idx], &clause[idx + 4..]))
}

/// Evaluate `<expr> (to|in) (hex|bin|oct)` (F7.1) from pre-split `(lhs_raw, rhs_raw)`.
pub fn eval_base_conversion<'a>(
    lhs_raw: &'a str,
    rhs_raw: &'a str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    tok_buf: &mut Vec<Tok<'a>>,
) -> Option<(String, f64)> {
    let target = rhs_raw.trim();
    let radix = if target.eq_ignore_ascii_case("hex") || target.eq_ignore_ascii_case("hexadecimal") {
        16u32
    } else if target.eq_ignore_ascii_case("bin") || target.eq_ignore_ascii_case("binary") {
        2u32
    } else if target.eq_ignore_ascii_case("oct") || target.eq_ignore_ascii_case("octal") {
        8u32
    } else {
        return None;
    };

    let eval = eval_arithmetic(lhs_raw.trim(), vars, last_result, tok_buf)?;
    let MathVal::Scalar(v, None) = eval.val else {
        return None;
    };
    if !v.is_finite() || v.abs() > 9_007_199_254_740_991.0 || (v - v.round()).abs() > 1e-9 {
        return None;
    }
    let int_val = v.round() as i64;
    let mag = int_val.unsigned_abs();
    let body = match radix {
        16 => format!("0x{mag:x}"),
        2 => format!("0b{mag:b}"),
        8 => format!("0o{mag:o}"),
        _ => return None,
    };
    let formatted = if int_val < 0 { format!("-{body}") } else { body };
    Some((formatted, int_val as f64))
}

fn is_feet_unit(u: &str) -> bool {
    u.eq_ignore_ascii_case("ft")
        || u.eq_ignore_ascii_case("foot")
        || u.eq_ignore_ascii_case("feet")
        || u == "'"
}

fn is_inch_unit(u: &str) -> bool {
    u.eq_ignore_ascii_case("in")
        || u.eq_ignore_ascii_case("inch")
        || u.eq_ignore_ascii_case("inches")
        || u == "\""
}

fn try_feet_inches_conversion(lhs: &str, dst: &UnitDef) -> Option<(f64, &'static str)> {
    let mut parts = [""; 4];
    let mut count = 0usize;
    for w in lhs.split_whitespace() {
        if count >= 4 {
            return None;
        }
        parts[count] = w;
        count += 1;
    }
    let (ft, inches) = if count == 4 && is_feet_unit(parts[1]) && is_inch_unit(parts[3]) {
        (parse_strict_decimal(parts[0])?, parse_strict_decimal(parts[2])?)
    } else if count == 2
        && let Some((ft_num, ft_unit)) = split_attached_number_unit(parts[0])
        && let Some((in_num, in_unit)) = split_attached_number_unit(parts[1])
        && is_feet_unit(ft_unit)
        && is_inch_unit(in_unit)
    {
        (parse_strict_decimal(ft_num)?, parse_strict_decimal(in_num)?)
    } else {
        return None;
    };
    let meters = ft * 0.3048 + inches * 0.0254;
    let converted = meters / dst.to_base;
    converted.is_finite().then_some((converted, dst.canonical))
}

fn split_last_word(s: &str) -> Option<(&str, &str)> {
    let trimmed = s.trim_end();
    if trimmed.is_empty() {
        return None;
    }
    match trimmed
        .char_indices()
        .rev()
        .find(|&(_, c)| c.is_whitespace())
    {
        Some((idx, ch)) => Some((trimmed[..idx].trim_end(), &trimmed[idx + ch.len_utf8()..])),
        None => Some(("", trimmed)),
    }
}

/// Evaluate `<value> <from_unit> (to|in) <to_unit>`, including attached area units (`100m^2 to sq ft`),
/// feet+inches, compound durations (`1h 30m to min`), and duration `ans` chaining (`ans to min`).
pub fn eval_conversion<'a>(
    lhs_raw: &'a str,
    rhs_raw: &'a str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    tok_buf: &mut Vec<Tok<'a>>,
) -> Option<(f64, &'static str, Dim)> {
    let dst = lookup_unit(rhs_raw.trim())?;
    let lhs = lhs_raw.trim();
    if lhs.is_empty() {
        return None;
    }

    if dst.dim == Dim::Length
        && let Some((val, label)) = try_feet_inches_conversion(lhs, &dst)
    {
        return Some((val, label, dst.dim));
    }

    if dst.dim == Dim::Time
        && let Some((total_secs, _)) = resolve_duration_operand(lhs, vars, last_result)
    {
        let converted = total_secs / dst.to_base;
        if converted.is_finite() {
            return Some((converted, dst.canonical, dst.dim));
        }
    }

    let (before_last, last_word) = split_last_word(lhs)?;

    let (value_str, src) = if !before_last.is_empty()
        && let Some((before_two, prev_word)) = split_last_word(before_last)
        && !before_two.is_empty()
        && let Some(two_word) = lookup_unit_two_words(prev_word, last_word)
    {
        (before_two, two_word)
    } else if !before_last.is_empty()
        && let Some(one_word) = lookup_unit(last_word)
    {
        (before_last, one_word)
    } else if before_last.is_empty()
        && let Some((num_part, unit_part)) = split_attached_number_unit(last_word)
        && let Some(attached) = lookup_unit(unit_part)
    {
        (num_part, attached)
    } else if lhs.starts_with('(')
        && let Some((num_part, unit_part)) = split_attached_number_unit(lhs)
        && let Some(attached) = lookup_unit(unit_part)
    {
        (num_part, attached)
    } else {
        return None;
    };

    if src.dim != dst.dim {
        return None;
    }

    let evaluated = eval_arithmetic(value_str, vars, last_result, tok_buf)?;
    let MathVal::Scalar(num, None) = evaluated.val else {
        return None;
    };
    let base = num * src.to_base + src.offset;
    let out = (base - dst.offset) / dst.to_base;
    out.is_finite().then_some((out, dst.canonical, dst.dim))
}

// MARK: - F7.2 Civil Date Math (Howard Hinnant's pure-math algorithms, zero deps)

const fn is_leap_year(y: i32) -> bool {
    (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)
}

const fn days_in_month(y: i32, m: u32) -> u32 {
    match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(y) {
                29
            } else {
                28
            }
        }
        _ => 0,
    }
}

/// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
pub fn days_from_civil(y: i32, m: u32, d: u32) -> i64 {
    let y = i64::from(y) - i64::from(m <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let m = u64::from(m);
    let d = u64::from(d);
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + (doe as i64) - 719_468
}

/// Howard Hinnant's days-to-civil algorithm (inverse of `days_from_civil`).
pub fn civil_from_days(z: i64) -> (i32, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = y + i64::from(m <= 2);
    (y as i32, m as u32, d as u32)
}

/// Return `true` when `input` matches the syntactic `DDDD-DD-DD` shape of an ISO 8601 date,
/// regardless of whether the calendar date is valid (e.g. `2026-02-29`).
pub fn is_syntactic_iso_date(input: &str) -> bool {
    let bytes = input.as_bytes();
    bytes.len() == 10
        && bytes[4] == b'-'
        && bytes[7] == b'-'
        && bytes[0..4].iter().all(u8::is_ascii_digit)
        && bytes[5..7].iter().all(u8::is_ascii_digit)
        && bytes[8..10].iter().all(u8::is_ascii_digit)
}

/// Strictly parse an ISO 8601 civil date `YYYY-MM-DD`.
pub fn parse_iso_date(input: &str) -> Option<i64> {
    if !is_syntactic_iso_date(input) {
        return None;
    }
    let year: i32 = input[0..4].parse().ok()?;
    let month: u32 = input[5..7].parse().ok()?;
    let day: u32 = input[8..10].parse().ok()?;
    if !(1..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || day == 0
        || day > days_in_month(year, month)
    {
        return None;
    }
    Some(days_from_civil(year, month, day))
}

fn parse_date_offset_days(s: &str) -> Option<i64> {
    let mut iter = s.split_whitespace();
    let mut total_days: i64 = 0;
    let mut matched_any = false;

    while let Some(w) = iter.next() {
        let (num_s, unit_s) = if let Some((n, u)) = split_attached_number_unit(w) {
            (n, u)
        } else {
            let u = iter.next()?;
            (w, u)
        };
        let mult: i64 = if unit_s.eq_ignore_ascii_case("d")
            || unit_s.eq_ignore_ascii_case("day")
            || unit_s.eq_ignore_ascii_case("days")
        {
            1
        } else if unit_s.eq_ignore_ascii_case("w")
            || unit_s.eq_ignore_ascii_case("wk")
            || unit_s.eq_ignore_ascii_case("wks")
            || unit_s.eq_ignore_ascii_case("week")
            || unit_s.eq_ignore_ascii_case("weeks")
        {
            7
        } else {
            return None;
        };
        let val = parse_strict_decimal(num_s)?;
        if (val - val.round()).abs() > 1e-9 || val.abs() > 1_000_000.0 {
            return None;
        }
        total_days = total_days.checked_add((val.round() as i64).checked_mul(mult)?)?;
        matched_any = true;
    }

    matched_any.then_some(total_days)
}

fn resolve_date_operand(
    s: &str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
) -> Option<i64> {
    if let Some(days) = parse_iso_date(s) {
        return Some(days);
    }
    if (s.eq_ignore_ascii_case("ans") || s.eq_ignore_ascii_case("prev"))
        && let Some(MathVal::Date(days)) = last_result
    {
        return Some(days);
    }
    if let Some(MathVal::Date(days)) = lookup_var_ci(vars, s) {
        return Some(days);
    }
    None
}

/// Evaluate civil date arithmetic: `2026-12-31 - 2026-12-21`, `2026-12-21 + 14d`, `2026-12-21 - 2w`.
pub fn eval_date_expr(
    clause: &str,
    vars: &HashMap<String, MathVal>,
    last_result: Option<MathVal>,
    has_date_var: bool,
) -> Option<(String, MathVal)> {
    let trimmed = clause.trim();
    let bytes = trimmed.as_bytes();
    let first = *bytes.first()?;
    let search_from = if first.is_ascii_digit() {
        if bytes.len() < 12 || bytes[4] != b'-' || bytes[7] != b'-' {
            return None;
        }
        if !trimmed.is_char_boundary(10) || parse_iso_date(&trimmed[..10]).is_none() {
            return None;
        }
        10usize
    } else if first.is_ascii_alphabetic() || first == b'_' {
        if !has_date_var && !matches!(last_result, Some(MathVal::Date(_))) {
            return None;
        }
        0usize
    } else {
        return None;
    };

    let (op_pos, op_ch) = trimmed[search_from..]
        .char_indices()
        .find(|(_, ch)| matches!(ch, '+' | '-' | '−'))
        .map(|(rel, ch)| (search_from + rel, ch))?;

    let lhs_str = trimmed[..op_pos].trim();
    let rhs_str = trimmed[op_pos + op_ch.len_utf8()..].trim();
    if lhs_str.is_empty() || rhs_str.is_empty() {
        return None;
    }

    let lhs_days = resolve_date_operand(lhs_str, vars, last_result)?;
    let is_sub = op_ch != '+';

    if is_sub && let Some(rhs_days) = resolve_date_operand(rhs_str, vars, last_result) {
        let diff = lhs_days.checked_sub(rhs_days)?;
        return Some((
            format_days_diff(diff),
            MathVal::Duration((diff as f64) * 86_400.0, true),
        ));
    }

    let offset_days = parse_date_offset_days(rhs_str)?;
    let new_days = if is_sub {
        lhs_days.checked_sub(offset_days)?
    } else {
        lhs_days.checked_add(offset_days)?
    };
    let formatted = format_iso_date(new_days)?;
    Some((formatted, MathVal::Date(new_days)))
}
