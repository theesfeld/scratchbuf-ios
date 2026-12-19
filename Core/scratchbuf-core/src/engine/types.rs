// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

//! Bounded data types, schema contracts, and UTF-16 offset utilities.

use serde::{Deserialize, Serialize};

pub const SCHEMA_VERSION: u32 = 1;
pub const CORE_VERSION: &str = env!("CARGO_PKG_VERSION");

pub const MAX_BUFFER_BYTES: usize = 1_048_576;
pub const MAX_LINES: usize = 20_000;
pub const MAX_AST_DEPTH: usize = 32;
pub const MAX_GHOSTS: usize = 2_000;
pub const MAX_SPANS: usize = 50_000;
pub const MAX_ORG_HEADINGS: usize = 5_000;
pub const MAX_CHECKBOXES: usize = 5_000;
pub const MAX_VARIABLES: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ThousandsSep {
    #[default]
    None,
    Comma,
    ThinSpace,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AnalyzeOptions {
    #[serde(default = "default_schema_version")]
    pub schema_version: u32,
    #[serde(default = "default_true")]
    pub markdown_enabled: bool,
    #[serde(default)]
    pub org_mode_enabled: bool,
    #[serde(default = "default_true")]
    pub ghost_math_enabled: bool,
    #[serde(default)]
    pub thousands_sep: ThousandsSep,
}

const fn default_schema_version() -> u32 {
    SCHEMA_VERSION
}

const fn default_true() -> bool {
    true
}

impl Default for AnalyzeOptions {
    fn default() -> Self {
        Self {
            schema_version: SCHEMA_VERSION,
            markdown_enabled: true,
            org_mode_enabled: false,
            ghost_math_enabled: true,
            thousands_sep: ThousandsSep::None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AnalyzeError {
    pub code: String,
    pub message: String,
}

impl AnalyzeError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BufferStats {
    pub lines: u32,
    pub words: u32,
    pub chars: u32,
    pub utf16_len: u32,
    pub utf8_bytes: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GhostKind {
    Arithmetic,
    Percent,
    UnitConversion,
    CurrencyConversion,
    Variable,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MathGhost {
    pub line: u32,
    pub utf16_offset: u32,
    pub utf16_replace_len: u32,
    pub expression: String,
    pub formatted_result: String,
    pub numeric_value: f64,
    pub unit: Option<String>,
    pub kind: GhostKind,
    pub is_approximate: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpanKind {
    MdHeading1,
    MdHeading2,
    MdHeading3,
    MdHeading4,
    MdHeading5,
    MdHeading6,
    MdBold,
    MdItalic,
    MdCodeInline,
    MdCodeBlock,
    MdBlockquote,
    MdLink,
    MdSyntaxDim,
    MdCheckboxUnchecked,
    MdCheckboxChecked,
    OrgHeading1,
    OrgHeading2,
    OrgHeading3,
    OrgHeading4,
    OrgHeading5,
    OrgHeading6,
    OrgTodo,
    OrgDone,
    OrgSyntaxDim,
    OrgCheckboxUnchecked,
    OrgCheckboxChecked,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HighlightSpan {
    pub utf16_start: u32,
    pub utf16_len: u32,
    pub kind: SpanKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum OrgTodoState {
    Todo,
    Done,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OrgHeading {
    pub line: u32,
    pub level: u8,
    pub line_utf16_start: u32,
    pub line_utf16_len: u32,
    pub gutter_utf16_start: u32,
    pub gutter_utf16_len: u32,
    pub title_utf16_start: u32,
    pub title_utf16_len: u32,
    pub subtree_end_line: u32,
    pub subtree_utf16_start: u32,
    pub subtree_utf16_len: u32,
    pub direct_children_lines: Vec<u32>,
    pub child_count: u32,
    pub todo_state: Option<OrgTodoState>,
    pub folded_summary: Option<String>,
    pub heading_fingerprint: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CheckboxSource {
    Markdown,
    OrgCheckbox,
    OrgTodo,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CheckboxToken {
    pub line: u32,
    pub utf16_start: u32,
    pub utf16_len: u32,
    pub checked: bool,
    pub source: CheckboxSource,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AnalyzeResponse {
    pub schema_version: u32,
    pub core_version: String,
    pub error: Option<AnalyzeError>,
    pub truncated: bool,
    pub stats: BufferStats,
    pub ghosts: Vec<MathGhost>,
    pub spans: Vec<HighlightSpan>,
    pub org_headings: Vec<OrgHeading>,
    pub checkboxes: Vec<CheckboxToken>,
}

impl AnalyzeResponse {
    pub fn empty(stats: BufferStats) -> Self {
        Self {
            schema_version: SCHEMA_VERSION,
            core_version: CORE_VERSION.to_string(),
            error: None,
            truncated: false,
            stats,
            ghosts: Vec::new(),
            spans: Vec::new(),
            org_headings: Vec::new(),
            checkboxes: Vec::new(),
        }
    }

    pub fn with_error(error: AnalyzeError, stats: BufferStats) -> Self {
        let mut resp = Self::empty(stats);
        resp.error = Some(error);
        resp
    }

    pub fn to_json_string(&self) -> String {
        serde_json::to_string(self).unwrap_or_else(|_| {
            "{\"schema_version\":1,\"core_version\":\"1.0.0\",\"error\":{\"code\":\"serialization_failed\",\"message\":\"JSON serialization failed\"},\"truncated\":false,\"stats\":{\"lines\":0,\"words\":0,\"chars\":0,\"utf16_len\":0,\"utf8_bytes\":0},\"ghosts\":[],\"spans\":[],\"org_headings\":[],\"checkboxes\":[]}".to_string()
        })
    }
}

/// Metadata for a single line sliced verbatim from the original buffer without
/// normalizing `\r\n` vs `\n`, guaranteeing 100% exact UTF-16 code-unit offsets.
#[derive(Debug, Clone, Copy)]
pub struct LineSlice<'a> {
    pub index: u32,
    pub content: &'a str,
    pub utf16_start: u32,
    pub content_utf16_len: u32,
    pub full_utf16_len: u32,
}

/// Count UTF-16 code units in a UTF-8 slice.
#[inline]
pub fn utf16_len(s: &str) -> u32 {
    let mut count: u32 = 0;
    for ch in s.chars() {
        count = count.saturating_add(ch.len_utf16() as u32);
    }
    count
}

/// Convert a UTF-8 byte offset within `s` to a UTF-16 code-unit offset.
#[inline]
pub fn byte_to_utf16(s: &str, byte_idx: usize) -> u32 {
    let clamped = byte_idx.min(s.len());
    if s.is_char_boundary(clamped) {
        utf16_len(&s[..clamped])
    } else {
        let mut idx = clamped;
        while idx > 0 && !s.is_char_boundary(idx) {
            idx -= 1;
        }
        utf16_len(&s[..idx])
    }
}

/// Truncate a string cleanly on a UTF-8 scalar boundary to at most `max_bytes`.
pub fn truncate_utf8(s: &str, max_bytes: usize) -> String {
    if s.len() <= max_bytes {
        return s.to_string();
    }
    let mut end = max_bytes;
    while end > 0 && !s.is_char_boundary(end) {
        end -= 1;
    }
    s[..end].to_string()
}

/// Split `text` into verbatim `LineSlice`s bounded by `MAX_LINES`.
pub fn split_lines_verbatim(text: &str) -> (Vec<LineSlice<'_>>, bool) {
    let mut lines = Vec::new();
    let bytes = text.as_bytes();
    let mut start = 0usize;
    let mut utf16_cursor = 0u32;
    let mut line_idx = 0u32;
    let mut truncated = false;

    if text.is_empty() {
        return (lines, false);
    }

    while start <= bytes.len() {
        if lines.len() >= MAX_LINES {
            truncated = true;
            break;
        }
        let mut pos = start;
        while pos < bytes.len() && bytes[pos] != b'\n' {
            pos += 1;
        }
        let has_lf = pos < bytes.len();
        let content_end = if pos > start && bytes[pos - 1] == b'\r' {
            pos - 1
        } else {
            pos
        };
        let next_start = if has_lf { pos + 1 } else { bytes.len() };
        let content = &text[start..content_end];
        let full = &text[start..next_start];
        let content_u16 = utf16_len(content);
        let full_u16 = utf16_len(full);

        lines.push(LineSlice {
            index: line_idx,
            content,
            utf16_start: utf16_cursor,
            content_utf16_len: content_u16,
            full_utf16_len: full_u16,
        });

        utf16_cursor = utf16_cursor.saturating_add(full_u16);
        line_idx = line_idx.saturating_add(1);

        if !has_lf {
            break;
        }
        start = next_start;
        if start == bytes.len() {
            // Trailing newline creates an empty final line in UITextView
            if lines.len() < MAX_LINES {
                lines.push(LineSlice {
                    index: line_idx,
                    content: "",
                    utf16_start: utf16_cursor,
                    content_utf16_len: 0,
                    full_utf16_len: 0,
                });
            }
            break;
        }
    }

    (lines, truncated)
}

/// Compute deterministic 64-bit FNV-1a fingerprint formatted as 16 lowercase hex chars.
pub fn fingerprint_16hex(level: u8, normalized_title: &str) -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    hash ^= u64::from(level);
    hash = hash.wrapping_mul(0x0100_0000_01b3);
    hash ^= u64::from(b':');
    hash = hash.wrapping_mul(0x0100_0000_01b3);
    for &b in normalized_title.as_bytes() {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{hash:016x}")
}
