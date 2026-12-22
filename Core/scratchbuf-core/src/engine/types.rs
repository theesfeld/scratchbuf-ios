// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Bounded data types, schema contracts, and UTF-16 offset utilities.

pub const MAX_BUFFER_BYTES: usize = 1_048_576;
pub const MAX_LINES: usize = 20_000;
pub const MAX_AST_DEPTH: usize = 32;
pub const MAX_GHOSTS: usize = 2_000;
pub const MAX_SPANS: usize = 50_000;
pub const MAX_ORG_HEADINGS: usize = 5_000;
pub const MAX_CHECKBOXES: usize = 5_000;
pub const MAX_VARIABLES: usize = 256;
pub const MAX_ATTACHMENT_FILENAME_BYTES: usize = 128;

pub const OPT_MARKDOWN: u32 = 1 << 0;
pub const OPT_ORG: u32 = 1 << 1;
pub const OPT_MATH: u32 = 1 << 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AnalyzeOptions {
    pub markdown_enabled: bool,
    pub org_mode_enabled: bool,
    pub ghost_math_enabled: bool,
}

impl Default for AnalyzeOptions {
    fn default() -> Self {
        Self {
            markdown_enabled: true,
            org_mode_enabled: false,
            ghost_math_enabled: true,
        }
    }
}

impl AnalyzeOptions {
    pub const fn from_flags(flags: u32) -> Self {
        Self {
            markdown_enabled: (flags & OPT_MARKDOWN) != 0,
            org_mode_enabled: (flags & OPT_ORG) != 0,
            ghost_math_enabled: (flags & OPT_MATH) != 0,
        }
    }

    pub const fn to_flags(self) -> u32 {
        let mut flags = 0u32;
        if self.markdown_enabled {
            flags |= OPT_MARKDOWN;
        }
        if self.org_mode_enabled {
            flags |= OPT_ORG;
        }
        if self.ghost_math_enabled {
            flags |= OPT_MATH;
        }
        flags
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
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

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct BufferStats {
    pub lines: u32,
    pub words: u32,
    pub chars: u32,
    pub utf16_len: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MathGhost {
    pub line: u32,
    pub utf16_offset: u32,
    pub utf16_replace_len: u32,
    pub formatted_result: String,
    pub is_approximate: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum SpanKind {
    // Markdown (0..=14)
    MdHeading1 = 0,
    MdHeading2 = 1,
    MdHeading3 = 2,
    MdBold = 3,
    MdItalic = 4,
    MdStrike = 5,
    MdCodeInline = 6,
    MdCodeBlock = 7,
    MdQuote = 8,
    MdLink = 9,
    MdRule = 10,
    MdBullet = 11,
    MdCheckboxOpen = 12,
    MdCheckboxDone = 13,
    MdDimSyntax = 14,
    // Org (15..=30)
    OrgHeading1 = 15,
    OrgHeading2 = 16,
    OrgHeading3 = 17,
    OrgTodo = 18,
    OrgDone = 19,
    OrgDimSyntax = 20,
    OrgBold = 21,
    OrgItalic = 22,
    OrgCode = 23,
    OrgStrike = 24,
    OrgLink = 25,
    OrgPriority = 26,
    OrgTag = 27,
    OrgTimestamp = 28,
    OrgProgress = 29,
    OrgBlock = 30,
    // Math (31)
    MathAssignment = 31,
}

impl SpanKind {
    pub const fn from_u8(raw: u8) -> Option<Self> {
        match raw {
            0 => Some(Self::MdHeading1),
            1 => Some(Self::MdHeading2),
            2 => Some(Self::MdHeading3),
            3 => Some(Self::MdBold),
            4 => Some(Self::MdItalic),
            5 => Some(Self::MdStrike),
            6 => Some(Self::MdCodeInline),
            7 => Some(Self::MdCodeBlock),
            8 => Some(Self::MdQuote),
            9 => Some(Self::MdLink),
            10 => Some(Self::MdRule),
            11 => Some(Self::MdBullet),
            12 => Some(Self::MdCheckboxOpen),
            13 => Some(Self::MdCheckboxDone),
            14 => Some(Self::MdDimSyntax),
            15 => Some(Self::OrgHeading1),
            16 => Some(Self::OrgHeading2),
            17 => Some(Self::OrgHeading3),
            18 => Some(Self::OrgTodo),
            19 => Some(Self::OrgDone),
            20 => Some(Self::OrgDimSyntax),
            21 => Some(Self::OrgBold),
            22 => Some(Self::OrgItalic),
            23 => Some(Self::OrgCode),
            24 => Some(Self::OrgStrike),
            25 => Some(Self::OrgLink),
            26 => Some(Self::OrgPriority),
            27 => Some(Self::OrgTag),
            28 => Some(Self::OrgTimestamp),
            29 => Some(Self::OrgProgress),
            30 => Some(Self::OrgBlock),
            31 => Some(Self::MathAssignment),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HighlightSpan {
    pub utf16_start: u32,
    pub utf16_len: u32,
    pub kind: SpanKind,
    pub target_url: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum HeadingKind {
    Org = 0,
    Markdown = 1,
}

impl HeadingKind {
    pub const fn from_u8(raw: u8) -> Option<Self> {
        match raw {
            0 => Some(Self::Org),
            1 => Some(Self::Markdown),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrgHeading {
    pub line: u32,
    pub level: u8,
    pub kind: HeadingKind,
    pub line_utf16_start: u32,
    pub line_utf16_len: u32,
    pub gutter_utf16_len: u32,
    pub title_utf16_start: u32,
    pub subtree_end_line: u32,
    pub subtree_utf16_start: u32,
    pub subtree_utf16_len: u32,
    pub direct_children_lines: Vec<u32>,
    pub done_boxes: u16,
    pub total_boxes: u16,
    pub heading_fingerprint: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum CheckboxSource {
    Markdown = 0,
    OrgCheckbox = 1,
    OrgTodo = 2,
}

impl CheckboxSource {
    pub const fn from_u8(raw: u8) -> Option<Self> {
        match raw {
            0 => Some(Self::Markdown),
            1 => Some(Self::OrgCheckbox),
            2 => Some(Self::OrgTodo),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CheckboxToken {
    pub line: u32,
    pub utf16_start: u32,
    pub utf16_len: u32,
    pub checked: bool,
    pub source: CheckboxSource,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AnalyzeResponse {
    pub error: Option<AnalyzeError>,
    pub truncated: bool,
    pub stats: BufferStats,
    pub ghosts: Vec<MathGhost>,
    pub spans: Vec<HighlightSpan>,
    pub headings: Vec<OrgHeading>,
    pub checkboxes: Vec<CheckboxToken>,
}

impl AnalyzeResponse {
    pub const fn empty(stats: BufferStats) -> Self {
        Self {
            error: None,
            truncated: false,
            stats,
            ghosts: Vec::new(),
            spans: Vec::new(),
            headings: Vec::new(),
            checkboxes: Vec::new(),
        }
    }

    pub fn with_error(error: AnalyzeError, stats: BufferStats) -> Self {
        let mut resp = Self::empty(stats);
        resp.error = Some(error);
        resp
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

/// Count UTF-16 code units in a UTF-8 slice (O(1) fast path for ASCII, branchless for UTF-8).
#[inline]
pub fn utf16_len(s: &str) -> u32 {
    if s.is_ascii() {
        return s.len() as u32;
    }
    let mut count: usize = 0;
    for &b in s.as_bytes() {
        count += usize::from((b & 0xC0) != 0x80) + usize::from(b >= 0xF0);
    }
    count.min(u32::MAX as usize) as u32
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

/// Count `(words, chars, utf16_len)` for a single slice using a fast per-slice ASCII path.
#[inline]
fn count_slice_stats(s: &str) -> (u32, u32, u32) {
    if s.is_ascii() {
        let mut words: u32 = 0;
        let mut in_word = false;
        for &b in s.as_bytes() {
            if b.is_ascii_whitespace() {
                in_word = false;
            } else if !in_word {
                in_word = true;
                words = words.saturating_add(1);
            }
        }
        let len = s.len() as u32;
        return (words, len, len);
    }

    let mut words: u32 = 0;
    let mut chars: u32 = 0;
    let mut utf16_total: u32 = 0;
    let mut in_word = false;
    for ch in s.chars() {
        chars = chars.saturating_add(1);
        utf16_total = utf16_total.saturating_add(ch.len_utf16() as u32);
        if ch.is_whitespace() {
            in_word = false;
        } else if !in_word {
            in_word = true;
            words = words.saturating_add(1);
        }
    }
    (words, chars, utf16_total)
}

/// Split `text` into verbatim `LineSlice`s bounded by `MAX_LINES` while computing
/// `BufferStats` (`lines`, `words`, `chars`, `utf16_len`) in a single linear pass.
pub fn split_lines_and_stats(text: &str) -> (Vec<LineSlice<'_>>, BufferStats, bool) {
    if text.is_empty() {
        return (Vec::new(), BufferStats::default(), false);
    }

    let bytes = text.as_bytes();
    let mut lines = Vec::with_capacity((bytes.len() / 48 + 1).min(MAX_LINES));
    let mut start = 0usize;
    let mut utf16_cursor = 0u32;
    let mut line_idx = 0u32;
    let mut truncated = false;
    let mut total_words = 0u32;
    let mut total_chars = 0u32;

    while start <= bytes.len() {
        if lines.len() >= MAX_LINES {
            truncated = true;
            break;
        }
        let (pos, has_lf) = match bytes[start..].iter().position(|&b| b == b'\n') {
            Some(rel) => (start + rel, true),
            None => (bytes.len(), false),
        };
        let content_end = if pos > start && bytes[pos - 1] == b'\r' {
            pos - 1
        } else {
            pos
        };
        let next_start = if has_lf { pos + 1 } else { bytes.len() };
        let content = &text[start..content_end];

        let (line_words, line_chars, content_u16) = count_slice_stats(content);
        // `\r` and `\n` are ASCII (1 char, 1 UTF-16 code unit, whitespace).
        let eol_u16 = (next_start - content_end) as u32;
        let full_u16 = content_u16.saturating_add(eol_u16);

        total_words = total_words.saturating_add(line_words);
        total_chars = total_chars
            .saturating_add(line_chars)
            .saturating_add(eol_u16);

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
            } else {
                truncated = true;
            }
            break;
        }
    }

    let mut total_utf16 = utf16_cursor;
    if truncated && start < bytes.len() {
        let (rem_words, rem_chars, rem_u16) = count_slice_stats(&text[start..]);
        total_words = total_words.saturating_add(rem_words);
        total_chars = total_chars.saturating_add(rem_chars);
        total_utf16 = total_utf16.saturating_add(rem_u16);
    }

    let stats = BufferStats {
        lines: lines.len() as u32,
        words: total_words,
        chars: total_chars,
        utf16_len: total_utf16,
    };
    (lines, stats, truncated)
}

/// Split `text` into verbatim `LineSlice`s bounded by `MAX_LINES`.
pub fn split_lines_verbatim(text: &str) -> (Vec<LineSlice<'_>>, bool) {
    let (lines, _, truncated) = split_lines_and_stats(text);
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

#[inline]
const fn is_safe_attachment_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-')
}

/// Scan a bare `attachments/<filename>` (or `file:attachments/<filename>`) reference
/// starting at UTF-8 byte index `start`.
///
/// `<filename>` must be a non-empty, safe single-segment ASCII token matching
/// `[A-Za-z0-9._-]`, bounded to `<= 128` bytes, not starting with `.`, containing no
/// `..`, `/`, or `\`. Trailing prose punctuation (`.`, `,`, `;`, `:`, `)`, `]`) is
/// trimmed so text like `see attachments/photo.heic.` parses cleanly.
pub fn scan_bare_attachment_end(s: &str, start: usize) -> Option<usize> {
    let bytes = s.as_bytes();
    let tail = bytes.get(start..)?;
    let prefix_len = match *tail.first()? {
        b'a' if tail.starts_with(b"attachments/") => "attachments/".len(),
        b'f' if tail.starts_with(b"file:attachments/") => "file:attachments/".len(),
        _ => return None,
    };
    if start > 0 {
        let prev_b = bytes[start - 1];
        if prev_b < 0x80 {
            if prev_b.is_ascii_alphanumeric()
                || matches!(prev_b, b'/' | b'\\' | b'_' | b'-' | b'.' | b':')
            {
                return None;
            }
        } else if s[..start].chars().next_back()?.is_alphanumeric() {
            return None;
        }
    }

    let name_start = start + prefix_len;
    let scan_limit = bytes
        .len()
        .min(name_start.saturating_add(MAX_ATTACHMENT_FILENAME_BYTES + 16));
    let mut end = name_start;
    while end < scan_limit && is_safe_attachment_byte(bytes[end]) {
        end += 1;
    }

    if end < bytes.len() {
        let next = bytes[end];
        if is_safe_attachment_byte(next) || matches!(next, b'/' | b'\\' | b'\0') {
            return None;
        }
        if s[end..].chars().next().is_some_and(char::is_alphanumeric) {
            return None;
        }
    }

    while end > name_start
        && matches!(bytes[end - 1], b'.' | b',' | b';' | b':' | b')' | b']')
    {
        end -= 1;
    }

    let filename = &s[name_start..end];
    if filename.is_empty()
        || filename.len() > MAX_ATTACHMENT_FILENAME_BYTES
        || filename.starts_with('.')
        || filename.contains("..")
    {
        return None;
    }

    Some(end)
}
