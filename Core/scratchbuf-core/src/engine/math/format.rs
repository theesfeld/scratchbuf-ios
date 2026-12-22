// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Numeric, currency, duration, and ISO date formatters.

use super::{Currency, MathVal};

/// Format a finite float cleanly with default comma grouping.
/// Exact integers have no decimals; extreme magnitudes use compact scientific notation.
/// Never emits `-0`.
pub fn format_number(val: f64, max_decimals: usize) -> (String, bool) {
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

/// Format currency values: exact integers omit decimals (`$63`, `$1,870`),
/// non-integer values >= 1 cent use 2 decimal places (`$3.33`, `$2.50`),
/// and sub-cent values (`0 < abs < 0.01`) retain up to 6 decimals (`$0.001`).
pub fn format_currency(val: f64, cur: Currency) -> (String, bool) {
    let cleaned = if val == 0.0 || val.abs() < 1e-300 {
        0.0
    } else {
        val
    };
    if cleaned == 0.0 {
        return (format!("{}0", cur.symbol()), false);
    }

    let is_neg = cleaned < 0.0;
    let abs = cleaned.abs();
    let (abs_str, was_rounded) = if abs >= 1e15 {
        format_number(abs, 2)
    } else if (abs - abs.round()).abs() < 1e-9 {
        let int_str = format!("{:.0}", abs.round());
        (apply_comma_thousands(&int_str), false)
    } else if abs < 0.01 {
        format_number(abs, 6)
    } else {
        let rounded_cents = (abs * 100.0).round() / 100.0;
        let was_rounded = (abs - rounded_cents).abs() > 1e-9 * abs.max(1.0);
        let raw = format!("{rounded_cents:.2}");
        (apply_comma_thousands(&raw), was_rounded)
    };

    let out = if is_neg && abs_str != "0" {
        format!("-{}{}", cur.symbol(), abs_str)
    } else {
        format!("{}{}", cur.symbol(), abs_str)
    };
    (out, was_rounded)
}

/// Format a duration in seconds by rounding to centiseconds FIRST and carrying
/// cleanly into minutes/hours/days (never emits `"1m 60s"`). Rejects `abs > 1e15`.
pub fn format_duration(total_secs: f64, include_days: bool) -> Option<(String, bool)> {
    if !total_secs.is_finite() || total_secs.abs() > 1e15 {
        return None;
    }
    if total_secs.abs() < 1e-9 {
        return Some(("0s".to_string(), false));
    }

    let neg = total_secs < 0.0;
    let abs = total_secs.abs();
    let exact_cs = abs * 100.0;
    let total_cs_f = exact_cs.round();
    if !total_cs_f.is_finite() || total_cs_f > 1.8e19 {
        return None;
    }
    let total_cs = total_cs_f as u64;
    let was_rounded = (exact_cs - total_cs_f).abs() > 1e-4;

    if total_cs == 0 {
        return Some(("0s".to_string(), was_rounded));
    }

    let mut rem_secs = total_cs / 100;
    let rem_cs = total_cs % 100;
    let mut parts: Vec<String> = Vec::with_capacity(4);

    if include_days && rem_secs >= 86_400 {
        let d = rem_secs / 86_400;
        rem_secs %= 86_400;
        parts.push(format!("{d}d"));
    }
    if rem_secs >= 3_600 {
        let h = rem_secs / 3_600;
        rem_secs %= 3_600;
        parts.push(format!("{h}h"));
    }
    if rem_secs >= 60 {
        let m = rem_secs / 60;
        rem_secs %= 60;
        parts.push(format!("{m}m"));
    }
    if rem_secs > 0 || rem_cs > 0 || parts.is_empty() {
        if rem_cs == 0 {
            parts.push(format!("{rem_secs}s"));
        } else if rem_cs.is_multiple_of(10) {
            parts.push(format!("{rem_secs}.{}s", rem_cs / 10));
        } else {
            parts.push(format!("{rem_secs}.{rem_cs:02}s"));
        }
    }

    let body = parts.join(" ");
    if neg {
        Some((format!("-{body}"), was_rounded))
    } else {
        Some((body, was_rounded))
    }
}

/// Format an ISO 8601 civil date (`YYYY-MM-DD`) from days since 1970-01-01.
pub fn format_iso_date(days: i64) -> Option<String> {
    let (y, m, d) = super::units::civil_from_days(days);
    if !(1..=9999).contains(&y) {
        return None;
    }
    Some(format!("{y:04}-{m:02}-{d:02}"))
}

/// Format a day difference (`10 days`, `1 day`, `-1 day`, `1,000 days`).
pub fn format_days_diff(diff: i64) -> String {
    let num_str = apply_comma_thousands(&diff.to_string());
    let unit = if diff.abs() == 1 { "day" } else { "days" };
    format!("{num_str} {unit}")
}

/// Format any `MathVal` into display text and an `is_approximate` flag.
pub fn format_math_val(val: MathVal) -> Option<(String, bool)> {
    if !val.is_finite() {
        return None;
    }
    match val {
        MathVal::Percent(p) => {
            let num = if p == 0.0 { 0.0 } else { p };
            let (s, was_rounded) = format_number(num, 6);
            Some((format!("{s}%"), was_rounded))
        }
        MathVal::Scalar(v, Some(cur)) => Some(format_currency(v, cur)),
        MathVal::Scalar(v, None) => {
            let num = if v == 0.0 { 0.0 } else { v };
            Some(format_number(num, 6))
        }
        MathVal::Duration(secs, include_days) => format_duration(secs, include_days),
        MathVal::Date(days) => format_iso_date(days).map(|s| (s, false)),
    }
}

pub fn apply_comma_thousands(num_str: &str) -> String {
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
