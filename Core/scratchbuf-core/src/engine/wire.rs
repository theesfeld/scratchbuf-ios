// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

//! Zero-dependency `#[repr(C)]` packed little-endian binary wire codec.
//!
//! Layout:
//! ```text
//! [WireHeader (68B)]
//! [WireGhost   × ghost_count       (24B each)]
//! [WireSpan    × span_count        (20B each)]
//! [WireHeading × heading_count     (56B each)]
//! [WireCheckbox × checkbox_count   (16B each)]
//! [u32         × child_lines_count (4B each)]
//! [u8          × string_pool_len   (UTF-8 bytes)]
//! ```

use super::types::{
    AnalyzeError, AnalyzeResponse, BufferStats, CheckboxSource, CheckboxToken, HeadingKind,
    HighlightSpan, MathGhost, OrgHeading, SpanKind,
};

pub const WIRE_MAGIC: u32 = 0x3157_4253; // "SBW1" in little-endian
pub const WIRE_VERSION: u32 = 1;

pub const HEADER_FLAG_TRUNCATED: u32 = 1 << 0;
pub const HEADER_FLAG_HAS_ERROR: u32 = 1 << 1;

pub const GHOST_FLAG_APPROXIMATE: u32 = 1 << 0;

pub const HEADING_FLAG_IS_MARKDOWN: u32 = 1 << 8;
pub const CHECKBOX_FLAG_CHECKED: u32 = 1 << 8;

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct WireHeader {
    pub magic: u32,
    pub version: u32,
    pub flags: u32,
    pub error_code_off: u32,
    pub error_code_len: u32,
    pub error_msg_off: u32,
    pub error_msg_len: u32,
    pub stats_lines: u32,
    pub stats_words: u32,
    pub stats_chars: u32,
    pub stats_utf16_len: u32,
    pub ghost_count: u32,
    pub span_count: u32,
    pub heading_count: u32,
    pub checkbox_count: u32,
    pub child_lines_count: u32,
    pub string_pool_len: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct WireGhost {
    pub line: u32,
    pub utf16_offset: u32,
    pub utf16_replace_len: u32,
    pub result_off: u32,
    pub result_len: u32,
    pub flags: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct WireSpan {
    pub utf16_start: u32,
    pub utf16_len: u32,
    pub kind: u32,
    pub url_off: u32,
    pub url_len: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct WireHeading {
    pub line: u32,
    pub level_and_flags: u32,
    pub line_utf16_start: u32,
    pub line_utf16_len: u32,
    pub gutter_utf16_len: u32,
    pub title_utf16_start: u32,
    pub subtree_end_line: u32,
    pub subtree_utf16_start: u32,
    pub subtree_utf16_len: u32,
    pub children_off: u32,
    pub children_len: u32,
    pub boxes_packed: u32,
    pub fingerprint_off: u32,
    pub fingerprint_len: u32,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct WireCheckbox {
    pub line: u32,
    pub utf16_start: u32,
    pub utf16_len: u32,
    pub source_and_flags: u32,
}

const HEADER_BYTES: usize = 68;
const GHOST_BYTES: usize = 24;
const SPAN_BYTES: usize = 20;
const HEADING_BYTES: usize = 56;
const CHECKBOX_BYTES: usize = 16;

const _: () = {
    assert!(std::mem::size_of::<WireHeader>() == HEADER_BYTES);
    assert!(std::mem::size_of::<WireGhost>() == GHOST_BYTES);
    assert!(std::mem::size_of::<WireSpan>() == SPAN_BYTES);
    assert!(std::mem::size_of::<WireHeading>() == HEADING_BYTES);
    assert!(std::mem::size_of::<WireCheckbox>() == CHECKBOX_BYTES);
};

#[inline]
fn push_u32(buf: &mut Vec<u8>, v: u32) {
    buf.extend_from_slice(&v.to_le_bytes());
}

#[inline]
fn intern_str(pool: &mut Vec<u8>, s: &str) -> (u32, u32) {
    if s.is_empty() {
        return (0, 0);
    }
    let off = pool.len() as u32;
    pool.extend_from_slice(s.as_bytes());
    (off, s.len() as u32)
}

fn pack_headings(
    headings: &[OrgHeading],
    child_lines: &mut Vec<u32>,
    string_pool: &mut Vec<u8>,
) -> Vec<WireHeading> {
    headings
        .iter()
        .map(|h| {
            let ch_off = child_lines.len() as u32;
            child_lines.extend_from_slice(&h.direct_children_lines);
            let (fo, fl) = intern_str(string_pool, &h.heading_fingerprint);
            let level_and_flags = u32::from(h.level)
                | if h.kind == HeadingKind::Markdown {
                    HEADING_FLAG_IS_MARKDOWN
                } else {
                    0
                };
            let boxes_packed = u32::from(h.done_boxes) | (u32::from(h.total_boxes) << 16);
            WireHeading {
                line: h.line,
                level_and_flags,
                line_utf16_start: h.line_utf16_start,
                line_utf16_len: h.line_utf16_len,
                gutter_utf16_len: h.gutter_utf16_len,
                title_utf16_start: h.title_utf16_start,
                subtree_end_line: h.subtree_end_line,
                subtree_utf16_start: h.subtree_utf16_start,
                subtree_utf16_len: h.subtree_utf16_len,
                children_off: ch_off,
                children_len: h.direct_children_lines.len() as u32,
                boxes_packed,
                fingerprint_off: fo,
                fingerprint_len: fl,
            }
        })
        .collect()
}

/// Encode `AnalyzeResponse` into a flat packed little-endian binary buffer.
pub fn encode(resp: &AnalyzeResponse) -> Vec<u8> {
    let mut string_pool: Vec<u8> = Vec::new();
    let mut child_lines: Vec<u32> = Vec::new();

    let mut header_flags = if resp.truncated { HEADER_FLAG_TRUNCATED } else { 0 };
    let (err_code_off, err_code_len, err_msg_off, err_msg_len) =
        if let Some(ref err) = resp.error {
            header_flags |= HEADER_FLAG_HAS_ERROR;
            let (co, cl) = intern_str(&mut string_pool, &err.code);
            let (mo, ml) = intern_str(&mut string_pool, &err.message);
            (co, cl, mo, ml)
        } else {
            (0, 0, 0, 0)
        };

    let wire_ghosts: Vec<WireGhost> = resp
        .ghosts
        .iter()
        .map(|g| {
            let (ro, rl) = intern_str(&mut string_pool, &g.formatted_result);
            WireGhost {
                line: g.line,
                utf16_offset: g.utf16_offset,
                utf16_replace_len: g.utf16_replace_len,
                result_off: ro,
                result_len: rl,
                flags: u32::from(g.is_approximate) * GHOST_FLAG_APPROXIMATE,
            }
        })
        .collect();

    let wire_spans: Vec<WireSpan> = resp
        .spans
        .iter()
        .map(|s| {
            let (uo, ul) = s
                .target_url
                .as_deref()
                .map_or((0, 0), |u| intern_str(&mut string_pool, u));
            WireSpan {
                utf16_start: s.utf16_start,
                utf16_len: s.utf16_len,
                kind: u32::from(s.kind as u8),
                url_off: uo,
                url_len: ul,
            }
        })
        .collect();

    let wire_headings = pack_headings(&resp.headings, &mut child_lines, &mut string_pool);
    let wire_checkboxes: Vec<WireCheckbox> = resp
        .checkboxes
        .iter()
        .map(|c| WireCheckbox {
            line: c.line,
            utf16_start: c.utf16_start,
            utf16_len: c.utf16_len,
            source_and_flags: u32::from(c.source as u8)
                | if c.checked { CHECKBOX_FLAG_CHECKED } else { 0 },
        })
        .collect();

    let total_bytes = HEADER_BYTES
        + wire_ghosts.len() * GHOST_BYTES
        + wire_spans.len() * SPAN_BYTES
        + wire_headings.len() * HEADING_BYTES
        + wire_checkboxes.len() * CHECKBOX_BYTES
        + child_lines.len() * 4
        + string_pool.len();
    let mut out = Vec::with_capacity(total_bytes);

    let header = WireHeader {
        magic: WIRE_MAGIC,
        version: WIRE_VERSION,
        flags: header_flags,
        error_code_off: err_code_off,
        error_code_len: err_code_len,
        error_msg_off: err_msg_off,
        error_msg_len: err_msg_len,
        stats_lines: resp.stats.lines,
        stats_words: resp.stats.words,
        stats_chars: resp.stats.chars,
        stats_utf16_len: resp.stats.utf16_len,
        ghost_count: wire_ghosts.len() as u32,
        span_count: wire_spans.len() as u32,
        heading_count: wire_headings.len() as u32,
        checkbox_count: wire_checkboxes.len() as u32,
        child_lines_count: child_lines.len() as u32,
        string_pool_len: string_pool.len() as u32,
    };

    write_header(&mut out, &header);
    write_records(
        &mut out,
        &wire_ghosts,
        &wire_spans,
        &wire_headings,
        &wire_checkboxes,
        &child_lines,
        &string_pool,
    );
    out
}

fn write_header(out: &mut Vec<u8>, h: &WireHeader) {
    for v in [
        h.magic,
        h.version,
        h.flags,
        h.error_code_off,
        h.error_code_len,
        h.error_msg_off,
        h.error_msg_len,
        h.stats_lines,
        h.stats_words,
        h.stats_chars,
        h.stats_utf16_len,
        h.ghost_count,
        h.span_count,
        h.heading_count,
        h.checkbox_count,
        h.child_lines_count,
        h.string_pool_len,
    ] {
        push_u32(out, v);
    }
}

fn write_records(
    out: &mut Vec<u8>,
    ghosts: &[WireGhost],
    spans: &[WireSpan],
    headings: &[WireHeading],
    checkboxes: &[WireCheckbox],
    child_lines: &[u32],
    string_pool: &[u8],
) {
    for g in ghosts {
        for v in [
            g.line,
            g.utf16_offset,
            g.utf16_replace_len,
            g.result_off,
            g.result_len,
            g.flags,
        ] {
            push_u32(out, v);
        }
    }
    for s in spans {
        for v in [s.utf16_start, s.utf16_len, s.kind, s.url_off, s.url_len] {
            push_u32(out, v);
        }
    }
    for h in headings {
        for v in [
            h.line,
            h.level_and_flags,
            h.line_utf16_start,
            h.line_utf16_len,
            h.gutter_utf16_len,
            h.title_utf16_start,
            h.subtree_end_line,
            h.subtree_utf16_start,
            h.subtree_utf16_len,
            h.children_off,
            h.children_len,
            h.boxes_packed,
            h.fingerprint_off,
            h.fingerprint_len,
        ] {
            push_u32(out, v);
        }
    }
    for c in checkboxes {
        for v in [c.line, c.utf16_start, c.utf16_len, c.source_and_flags] {
            push_u32(out, v);
        }
    }
    for &line in child_lines {
        push_u32(out, line);
    }
    out.extend_from_slice(string_pool);
}

struct Cursor<'a> {
    buf: &'a [u8],
    pos: usize,
}

impl<'a> Cursor<'a> {
    const fn new(buf: &'a [u8]) -> Self {
        Self { buf, pos: 0 }
    }

    fn read_u32(&mut self) -> Result<u32, &'static str> {
        let end = self.pos.checked_add(4).ok_or("wire_overflow")?;
        let slice = self.buf.get(self.pos..end).ok_or("wire_truncated")?;
        self.pos = end;
        Ok(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
    }
}

fn read_pool_str(pool: &[u8], off: u32, len: u32) -> Result<String, &'static str> {
    if len == 0 {
        return Ok(String::new());
    }
    let start = off as usize;
    let end = start.checked_add(len as usize).ok_or("wire_str_overflow")?;
    let bytes = pool.get(start..end).ok_or("wire_str_oob")?;
    std::str::from_utf8(bytes)
        .map(str::to_string)
        .map_err(|_| "wire_invalid_utf8")
}

/// Decode a flat packed binary buffer back into `AnalyzeResponse`.
pub fn decode(buf: &[u8]) -> Result<AnalyzeResponse, &'static str> {
    if buf.len() < HEADER_BYTES {
        return Err("wire_header_truncated");
    }
    let mut cur = Cursor::new(buf);
    let magic = cur.read_u32()?;
    let version = cur.read_u32()?;
    if magic != WIRE_MAGIC || version != WIRE_VERSION {
        return Err("wire_bad_magic_or_version");
    }
    let flags = cur.read_u32()?;
    let err_code_off = cur.read_u32()?;
    let err_code_len = cur.read_u32()?;
    let err_msg_off = cur.read_u32()?;
    let err_msg_len = cur.read_u32()?;
    let stats = BufferStats {
        lines: cur.read_u32()?,
        words: cur.read_u32()?,
        chars: cur.read_u32()?,
        utf16_len: cur.read_u32()?,
    };
    let ghost_count = cur.read_u32()? as usize;
    let span_count = cur.read_u32()? as usize;
    let heading_count = cur.read_u32()? as usize;
    let checkbox_count = cur.read_u32()? as usize;
    let child_lines_count = cur.read_u32()? as usize;
    let string_pool_len = cur.read_u32()? as usize;

    let expected_len = HEADER_BYTES
        .checked_add(ghost_count.checked_mul(GHOST_BYTES).ok_or("wire_size")?)
        .and_then(|v| v.checked_add(span_count.checked_mul(SPAN_BYTES)?))
        .and_then(|v| v.checked_add(heading_count.checked_mul(HEADING_BYTES)?))
        .and_then(|v| v.checked_add(checkbox_count.checked_mul(CHECKBOX_BYTES)?))
        .and_then(|v| v.checked_add(child_lines_count.checked_mul(4)?))
        .and_then(|v| v.checked_add(string_pool_len))
        .ok_or("wire_size_overflow")?;
    if buf.len() != expected_len {
        return Err("wire_length_mismatch");
    }

    let pool_start = expected_len - string_pool_len;
    let child_start = pool_start - child_lines_count * 4;
    let pool = &buf[pool_start..];
    let mut child_cur = Cursor::new(&buf[child_start..pool_start]);
    let mut all_children = Vec::with_capacity(child_lines_count);
    for _ in 0..child_lines_count {
        all_children.push(child_cur.read_u32()?);
    }

    let ghosts = decode_ghosts(&mut cur, ghost_count, pool)?;
    let spans = decode_spans(&mut cur, span_count, pool)?;
    let headings = decode_headings(&mut cur, heading_count, &all_children, pool)?;
    let checkboxes = decode_checkboxes(&mut cur, checkbox_count)?;

    let error = if (flags & HEADER_FLAG_HAS_ERROR) != 0 {
        Some(AnalyzeError {
            code: read_pool_str(pool, err_code_off, err_code_len)?,
            message: read_pool_str(pool, err_msg_off, err_msg_len)?,
        })
    } else {
        None
    };

    Ok(AnalyzeResponse {
        error,
        truncated: (flags & HEADER_FLAG_TRUNCATED) != 0,
        stats,
        ghosts,
        spans,
        headings,
        checkboxes,
    })
}

fn decode_ghosts(
    cur: &mut Cursor<'_>,
    count: usize,
    pool: &[u8],
) -> Result<Vec<MathGhost>, &'static str> {
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let line = cur.read_u32()?;
        let utf16_offset = cur.read_u32()?;
        let utf16_replace_len = cur.read_u32()?;
        let result_off = cur.read_u32()?;
        let result_len = cur.read_u32()?;
        let flags = cur.read_u32()?;
        out.push(MathGhost {
            line,
            utf16_offset,
            utf16_replace_len,
            formatted_result: read_pool_str(pool, result_off, result_len)?,
            is_approximate: (flags & GHOST_FLAG_APPROXIMATE) != 0,
        });
    }
    Ok(out)
}

fn decode_spans(
    cur: &mut Cursor<'_>,
    count: usize,
    pool: &[u8],
) -> Result<Vec<HighlightSpan>, &'static str> {
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let utf16_start = cur.read_u32()?;
        let utf16_len = cur.read_u32()?;
        let kind_raw = cur.read_u32()?;
        let url_off = cur.read_u32()?;
        let url_len = cur.read_u32()?;
        let kind = u8::try_from(kind_raw)
            .ok()
            .and_then(SpanKind::from_u8)
            .ok_or("wire_bad_span_kind")?;
        let target_url = if url_len > 0 {
            Some(read_pool_str(pool, url_off, url_len)?)
        } else {
            None
        };
        out.push(HighlightSpan {
            utf16_start,
            utf16_len,
            kind,
            target_url,
        });
    }
    Ok(out)
}

fn decode_headings(
    cur: &mut Cursor<'_>,
    count: usize,
    all_children: &[u32],
    pool: &[u8],
) -> Result<Vec<OrgHeading>, &'static str> {
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let line = cur.read_u32()?;
        let level_and_flags = cur.read_u32()?;
        let line_utf16_start = cur.read_u32()?;
        let line_utf16_len = cur.read_u32()?;
        let gutter_utf16_len = cur.read_u32()?;
        let title_utf16_start = cur.read_u32()?;
        let subtree_end_line = cur.read_u32()?;
        let subtree_utf16_start = cur.read_u32()?;
        let subtree_utf16_len = cur.read_u32()?;
        let children_off = cur.read_u32()? as usize;
        let children_len = cur.read_u32()? as usize;
        let boxes_packed = cur.read_u32()?;
        let fp_off = cur.read_u32()?;
        let fp_len = cur.read_u32()?;

        let ch_end = children_off
            .checked_add(children_len)
            .ok_or("wire_children_overflow")?;
        let direct_children_lines = all_children
            .get(children_off..ch_end)
            .ok_or("wire_children_oob")?
            .to_vec();
        let kind = if (level_and_flags & HEADING_FLAG_IS_MARKDOWN) != 0 {
            HeadingKind::Markdown
        } else {
            HeadingKind::Org
        };
        out.push(OrgHeading {
            line,
            level: (level_and_flags & 0xFF) as u8,
            kind,
            line_utf16_start,
            line_utf16_len,
            gutter_utf16_len,
            title_utf16_start,
            subtree_end_line,
            subtree_utf16_start,
            subtree_utf16_len,
            direct_children_lines,
            done_boxes: (boxes_packed & 0xFFFF) as u16,
            total_boxes: ((boxes_packed >> 16) & 0xFFFF) as u16,
            heading_fingerprint: read_pool_str(pool, fp_off, fp_len)?,
        });
    }
    Ok(out)
}

fn decode_checkboxes(
    cur: &mut Cursor<'_>,
    count: usize,
) -> Result<Vec<CheckboxToken>, &'static str> {
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        let line = cur.read_u32()?;
        let utf16_start = cur.read_u32()?;
        let utf16_len = cur.read_u32()?;
        let source_and_flags = cur.read_u32()?;
        let source = CheckboxSource::from_u8((source_and_flags & 0xFF) as u8)
            .ok_or("wire_bad_checkbox_source")?;
        out.push(CheckboxToken {
            line,
            utf16_start,
            utf16_len,
            checked: (source_and_flags & CHECKBOX_FLAG_CHECKED) != 0,
            source,
        });
    }
    Ok(out)
}
