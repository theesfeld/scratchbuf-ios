// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Deterministic SMR-2 multi-device merge engine for `ScratchSync` v1:
//! - Canonical 54-char Hybrid Logical Clock (`HLC`)
//! - Strictly symmetric LCA selection over ancestor hash histories
//! - Version Vector + content-addressed LCA `BaseStore`
//! - EOF missing-newline normalization & fence-aware paragraph clump-record merge
//! - Partial hunk-preserving `diff3_enhanced` + zero-loss conflict archival

use core::cmp::Ordering;
use std::collections::BTreeMap;

use super::crypto::{hex_encode, sha256};
use super::error::SyncError;
use super::wire::MAX_BUFFER_BYTES;

/// Maximum peer entries tracked in a `VersionVector`.
pub const MAX_VV_ENTRIES: usize = 64;

/// Maximum byte length of a peer ID key inside a `VersionVector`.
pub const MAX_VV_KEY_BYTES: usize = 64;

/// Maximum content-addressed base snapshots retained in `BaseStore`.
pub const MAX_BASE_STORE_ENTRIES: usize = 32;

/// Exact byte length of a canonical Hybrid Logical Clock string (`{ms:016x}-{cnt:04x}-{peer_id}`).
pub const HLC_LEN: usize = 54;

/// Exact hex length of a canonical peer ID embedded in an HLC string.
pub const HLC_PEER_ID_LEN: usize = 32;

/// Maximum ancestor SHA-256 hashes accepted in a JSON ancestor array for LCA selection.
pub const MAX_ANCESTOR_HASHES: usize = 16;

/// Exact lowercase hex length of a SHA-256 state hash.
pub const SHA256_HEX_LEN: usize = 64;

/// Maximum DP table cells allowed for bounded line/block LCS (`<= 4M` cells).
const MAX_LCS_CELLS: usize = 4_000_000;

/// Packed binary magic for C FFI merge results (`"SMR1"`).
pub const MERGE_RESULT_MAGIC: [u8; 4] = *b"SMR1";

/// Fixed header length of `SMR1` binary merge result.
pub const MERGE_RESULT_HEADER_LEN: usize = 24;

/// Return `true` iff every byte is lowercase ASCII hexadecimal (`0-9`, `a-f`).
fn is_lower_hex(bytes: &[u8]) -> bool {
    bytes
        .iter()
        .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Validate an HLC string: accepts empty `""` (legacy v1 peers) or the canonical
/// 54-char ASCII format `"{ms:016x}-{cnt:04x}-{peer_id}"` (32 lowercase hex peer ID).
pub fn hlc_is_valid(hlc: &str) -> bool {
    if hlc.is_empty() {
        return true;
    }
    let bytes = hlc.as_bytes();
    if bytes.len() != HLC_LEN {
        return false;
    }
    bytes[16] == b'-'
        && bytes[21] == b'-'
        && is_lower_hex(&bytes[0..16])
        && is_lower_hex(&bytes[17..21])
        && is_lower_hex(&bytes[22..54])
}

/// Parse `(ms, cnt)` from a canonical 54-char HLC string, or `None` if empty/invalid.
fn parse_hlc_ms_cnt(hlc: &str) -> Option<(u64, u16)> {
    if hlc.len() != HLC_LEN || !hlc_is_valid(hlc) {
        return None;
    }
    let ms = u64::from_str_radix(&hlc[0..16], 16).ok()?;
    let cnt = u16::from_str_radix(&hlc[17..21], 16).ok()?;
    Some((ms, cnt))
}

/// Advance a Hybrid Logical Clock monotonically for a local edit event.
///
/// Parses `(prev_ms, prev_cnt)` from `prev_hlc` when valid (defaulting to `(0, 0)`),
/// picks `(now_unix_ms, 0)` if `now_unix_ms > prev_ms` or `(prev_ms, prev_cnt.saturating_add(1))`
/// otherwise, and formats canonical 54-char ASCII `"{ms:016x}-{cnt:04x}-{peer_id}"`.
pub fn hlc_tick(prev_hlc: &str, now_unix_ms: u64, peer_id: &str) -> Result<String, SyncError> {
    if peer_id.len() != HLC_PEER_ID_LEN || !is_lower_hex(peer_id.as_bytes()) {
        return Err(SyncError::InvalidArgument);
    }
    let (prev_ms, prev_cnt) = parse_hlc_ms_cnt(prev_hlc).unwrap_or((0, 0));
    let (next_ms, next_cnt) = if now_unix_ms > prev_ms {
        (now_unix_ms, 0u16)
    } else {
        (prev_ms, prev_cnt.saturating_add(1))
    };
    Ok(format!("{next_ms:016x}-{next_cnt:04x}-{peer_id}"))
}

/// Associative, commutative, idempotent HLC join (`a.max(b)`).
pub fn hlc_merge<'a>(a: &'a str, b: &'a str) -> &'a str {
    a.max(b)
}

/// Strictly symmetric LCA selection over two ordered ancestor hash lists:
/// returns `argmin_{h in local_ancestors ∩ remote_ancestors} (idx_local + idx_remote, h)`.
pub fn select_symmetric_lca(
    local_ancestors: &[String],
    remote_ancestors: &[String],
) -> Option<String> {
    let local_bound = local_ancestors.len().min(MAX_VV_ENTRIES);
    let remote_bound = remote_ancestors.len().min(MAX_VV_ENTRIES);
    let mut best: Option<(usize, &str)> = None;

    for (idx_l, h_l) in local_ancestors[..local_bound].iter().enumerate() {
        for (idx_r, h_r) in remote_ancestors[..remote_bound].iter().enumerate() {
            if h_l == h_r {
                let candidate = (idx_l + idx_r, h_l.as_str());
                let is_better = match best {
                    None => true,
                    Some(cur) => candidate < cur,
                };
                if is_better {
                    best = Some(candidate);
                }
            }
        }
    }
    best.map(|(_, h)| h.to_owned())
}

/// Parse a strict JSON array of `<= 16` canonical 64-char lowercase hex SHA-256 hashes.
fn parse_ancestor_hash_json(input: &str) -> Result<Vec<String>, SyncError> {
    let bytes = input.as_bytes();
    if bytes.len() > 4096 {
        return Err(SyncError::LimitExceeded);
    }
    let mut pos = 0usize;
    let skip_ws = |p: &mut usize| {
        while *p < bytes.len() && matches!(bytes[*p], b' ' | b'\t' | b'\r' | b'\n') {
            *p += 1;
        }
    };
    skip_ws(&mut pos);
    if bytes.get(pos) != Some(&b'[') {
        return Err(SyncError::InvalidArgument);
    }
    pos += 1;
    skip_ws(&mut pos);
    let mut out = Vec::new();
    if bytes.get(pos) == Some(&b']') {
        pos += 1;
        skip_ws(&mut pos);
        if pos != bytes.len() {
            return Err(SyncError::InvalidArgument);
        }
        return Ok(out);
    }
    for _ in 0..=MAX_ANCESTOR_HASHES {
        skip_ws(&mut pos);
        if bytes.get(pos) != Some(&b'"') {
            return Err(SyncError::InvalidArgument);
        }
        pos += 1;
        let start = pos;
        while pos < bytes.len() && bytes[pos] != b'"' {
            if bytes[pos] == b'\\' || bytes[pos] < 0x20 {
                return Err(SyncError::InvalidArgument);
            }
            pos += 1;
            if pos - start > SHA256_HEX_LEN {
                return Err(SyncError::InvalidArgument);
            }
        }
        if bytes.get(pos) != Some(&b'"') {
            return Err(SyncError::InvalidArgument);
        }
        let hash_bytes = &bytes[start..pos];
        if hash_bytes.len() != SHA256_HEX_LEN || !is_lower_hex(hash_bytes) {
            return Err(SyncError::InvalidArgument);
        }
        let hash_str = std::str::from_utf8(hash_bytes).map_err(|_| SyncError::InvalidUtf8)?;
        if out.len() >= MAX_ANCESTOR_HASHES {
            return Err(SyncError::LimitExceeded);
        }
        out.push(hash_str.to_owned());
        pos += 1;
        skip_ws(&mut pos);
        match bytes.get(pos) {
            Some(&b',') => pos += 1,
            Some(&b']') => {
                pos += 1;
                skip_ws(&mut pos);
                if pos != bytes.len() {
                    return Err(SyncError::InvalidArgument);
                }
                return Ok(out);
            }
            _ => return Err(SyncError::InvalidArgument),
        }
    }
    Err(SyncError::LimitExceeded)
}

/// Strictly symmetric LCA selection from JSON arrays of `<= 16` 64-hex SHA-256 hashes.
pub fn select_symmetric_lca_json(
    local_json: &str,
    remote_json: &str,
) -> Result<Option<String>, SyncError> {
    let local_anc = parse_ancestor_hash_json(local_json)?;
    let remote_anc = parse_ancestor_hash_json(remote_json)?;
    Ok(select_symmetric_lca(&local_anc, &remote_anc))
}

/// Normalize `\r\n` and bare `\r` line endings into canonical LF (`\n`).
pub fn normalize_line_endings(input: &str) -> String {
    if !input.as_bytes().contains(&b'\r') {
        return input.to_owned();
    }
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\r' {
            out.push('\n');
            if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                i += 2;
            } else {
                i += 1;
            }
        } else {
            // Safe UTF-8 chunk scan up to next '\r'.
            let start = i;
            while i < bytes.len() && bytes[i] != b'\r' {
                i += 1;
            }
            out.push_str(&input[start..i]);
        }
    }
    out
}

/// Compute canonical 64-char lowercase hex `state_id = sha256(normalized_text)`.
pub fn compute_state_id(normalized_text: &str) -> String {
    hex_encode(&sha256(normalized_text.as_bytes()))
}

/// Causal Version Vector mapping `peer_id -> monotonic edit counter`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct VersionVector {
    entries: BTreeMap<String, u64>,
}

impl VersionVector {
    /// Create an empty version vector.
    pub fn new() -> Self {
        Self {
            entries: BTreeMap::new(),
        }
    }

    /// Return the counter for `peer_id` (`0` if absent).
    pub fn get(&self, peer_id: &str) -> u64 {
        self.entries.get(peer_id).copied().unwrap_or(0)
    }

    /// Set the counter for `peer_id`, enforcing entry count and key length bounds.
    pub fn set(&mut self, peer_id: &str, value: u64) -> Result<(), SyncError> {
        if peer_id.is_empty()
            || peer_id.len() > MAX_VV_KEY_BYTES
            || peer_id.bytes().any(|b| b < 0x20 || b == 0x7f)
        {
            return Err(SyncError::InvalidArgument);
        }
        if !self.entries.contains_key(peer_id) && self.entries.len() >= MAX_VV_ENTRIES {
            return Err(SyncError::LimitExceeded);
        }
        if value == 0 {
            self.entries.remove(peer_id);
        } else {
            self.entries.insert(peer_id.to_owned(), value);
        }
        Ok(())
    }

    /// Increment the counter for `peer_id` by 1 (saturating at `u64::MAX`).
    pub fn increment(&mut self, peer_id: &str) -> Result<u64, SyncError> {
        let next = self.get(peer_id).saturating_add(1);
        self.set(peer_id, next)?;
        Ok(next)
    }

    /// Return `true` iff `self` causally dominates (is >= on all entries) `other`.
    pub fn dominates(&self, other: &Self) -> bool {
        other.entries.iter().all(|(k, &v)| self.get(k) >= v)
    }

    /// Return `true` iff neither vector dominates the other.
    pub fn is_concurrent(&self, other: &Self) -> bool {
        !self.dominates(other) && !other.dominates(self)
    }

    /// Return the elementwise maximum join of `self` and `other`.
    pub fn merge_max(&self, other: &Self) -> Result<Self, SyncError> {
        let mut merged = self.clone();
        for (k, &v) in &other.entries {
            let cur = merged.get(k);
            if v > cur {
                merged.set(k, v)?;
            }
        }
        Ok(merged)
    }

    /// Return the saturating sum of all counters in this vector.
    pub fn sum(&self) -> u64 {
        self.entries
            .values()
            .fold(0u64, |acc, &v| acc.saturating_add(v))
    }

    /// Serialize deterministically to compact JSON (`{"peer_a":2,"peer_b":1}`).
    pub fn to_json(&self) -> String {
        let mut out = String::from("{");
        for (idx, (k, v)) in self.entries.iter().enumerate() {
            if idx > 0 {
                out.push(',');
            }
            push_json_string(&mut out, k);
            out.push(':');
            out.push_str(&v.to_string());
        }
        out.push('}');
        out
    }

    /// Parse strictly from a flat JSON object mapping `string -> u64`.
    pub fn from_json(input: &str) -> Result<Self, SyncError> {
        let mut parser = JsonVvParser::new(input);
        parser.parse()
    }
}

/// Escape a string as a JSON string literal (RFC 8259).
pub(crate) fn push_json_string(out: &mut String, s: &str) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                let code = c as u32;
                let hex = format!("\\u{code:04x}");
                out.push_str(&hex);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

struct JsonVvParser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> JsonVvParser<'a> {
    fn new(input: &'a str) -> Self {
        Self {
            bytes: input.as_bytes(),
            pos: 0,
        }
    }

    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len()
            && matches!(self.bytes[self.pos], b' ' | b'\t' | b'\r' | b'\n')
        {
            self.pos += 1;
        }
    }

    fn parse(&mut self) -> Result<VersionVector, SyncError> {
        if self.bytes.len() > 16_384 {
            return Err(SyncError::LimitExceeded);
        }
        self.skip_ws();
        if self.peek() != Some(b'{') {
            return Err(SyncError::InvalidArgument);
        }
        self.pos += 1;
        self.skip_ws();
        let mut vv = VersionVector::new();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            self.skip_ws();
            if self.pos != self.bytes.len() {
                return Err(SyncError::InvalidArgument);
            }
            return Ok(vv);
        }
        for _ in 0..=MAX_VV_ENTRIES {
            self.skip_ws();
            let key = self.parse_string()?;
            if vv.entries.contains_key(&key) {
                return Err(SyncError::InvalidArgument);
            }
            self.skip_ws();
            if self.peek() != Some(b':') {
                return Err(SyncError::InvalidArgument);
            }
            self.pos += 1;
            self.skip_ws();
            let val = self.parse_u64()?;
            vv.set(&key, val)?;
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    self.skip_ws();
                    if self.pos != self.bytes.len() {
                        return Err(SyncError::InvalidArgument);
                    }
                    return Ok(vv);
                }
                _ => return Err(SyncError::InvalidArgument),
            }
        }
        Err(SyncError::LimitExceeded)
    }

    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn parse_string(&mut self) -> Result<String, SyncError> {
        if self.peek() != Some(b'"') {
            return Err(SyncError::InvalidArgument);
        }
        self.pos += 1;
        let mut raw = Vec::new();
        while self.pos < self.bytes.len() {
            let b = self.bytes[self.pos];
            self.pos += 1;
            if b == b'"' {
                let s = String::from_utf8(raw).map_err(|_| SyncError::InvalidUtf8)?;
                return Ok(s);
            }
            if b == b'\\' {
                if self.pos >= self.bytes.len() {
                    return Err(SyncError::InvalidArgument);
                }
                let esc = self.bytes[self.pos];
                self.pos += 1;
                match esc {
                    b'"' => raw.push(b'"'),
                    b'\\' => raw.push(b'\\'),
                    b'/' => raw.push(b'/'),
                    _ => return Err(SyncError::InvalidArgument),
                }
            } else if b < 0x20 {
                return Err(SyncError::InvalidArgument);
            } else {
                raw.push(b);
            }
            if raw.len() > MAX_VV_KEY_BYTES {
                return Err(SyncError::LimitExceeded);
            }
        }
        Err(SyncError::InvalidArgument)
    }

    fn parse_u64(&mut self) -> Result<u64, SyncError> {
        let start = self.pos;
        while self.pos < self.bytes.len() && self.bytes[self.pos].is_ascii_digit() {
            self.pos += 1;
        }
        if self.pos == start {
            return Err(SyncError::InvalidArgument);
        }
        let slice = std::str::from_utf8(&self.bytes[start..self.pos])
            .map_err(|_| SyncError::InvalidArgument)?;
        if slice.len() > 1 && slice.starts_with('0') {
            return Err(SyncError::InvalidArgument);
        }
        slice.parse::<u64>().map_err(|_| SyncError::InvalidArgument)
    }
}

/// Bounded (`<= 32`) content-addressed LCA base snapshot store, pinning each peer's
/// `last_synced_sha256` against LRU eviction.
#[derive(Debug, Default, Clone)]
pub struct BaseStore {
    blobs: BTreeMap<String, String>,
    order: Vec<String>,
    pinned_peer_hashes: BTreeMap<String, String>,
}

impl BaseStore {
    /// Construct an empty `BaseStore`.
    pub fn new() -> Self {
        Self::default()
    }

    /// Normalize, hash, and store `text`, returning its 64-char SHA-256 `state_id`.
    pub fn insert(&mut self, text: &str) -> Result<String, SyncError> {
        if text.len() > MAX_BUFFER_BYTES {
            return Err(SyncError::LimitExceeded);
        }
        let norm = normalize_line_endings(text);
        let hash = compute_state_id(&norm);
        if self.blobs.contains_key(&hash) {
            self.order.retain(|h| h != &hash);
            self.order.push(hash.clone());
            return Ok(hash);
        }
        self.blobs.insert(hash.clone(), norm);
        self.order.push(hash.clone());
        self.evict_if_needed();
        Ok(hash)
    }

    /// Pin `peer_id`'s `last_synced_sha256` so active sync bases are preserved during eviction.
    pub fn pin_peer_base(&mut self, peer_id: &str, sha256_hex: &str) {
        self.pinned_peer_hashes
            .insert(peer_id.to_owned(), sha256_hex.to_owned());
    }

    /// Look up a stored base snapshot by its 64-char SHA-256 hex digest.
    pub fn get(&self, sha256_hex: &str) -> Option<&str> {
        self.blobs.get(sha256_hex).map(String::as_str)
    }

    /// Return the number of stored snapshots (`<= 32`).
    pub fn len(&self) -> usize {
        self.blobs.len()
    }

    /// Return `true` when no snapshots are stored.
    pub fn is_empty(&self) -> bool {
        self.blobs.is_empty()
    }

    /// Find the most recent common ancestor present in `BaseStore` from `recent_ancestors`.
    pub fn find_lca<'a>(&'a self, recent_ancestors: &[String]) -> Option<(&'a str, &'a str)> {
        for hash in recent_ancestors {
            if let Some((stored_key, text)) = self.blobs.get_key_value(hash) {
                return Some((stored_key.as_str(), text.as_str()));
            }
        }
        None
    }

    fn is_pinned(&self, hash: &str) -> bool {
        self.pinned_peer_hashes.values().any(|p| p == hash)
    }

    fn evict_if_needed(&mut self) {
        let mut steps = 0usize;
        while self.blobs.len() > MAX_BASE_STORE_ENTRIES && steps <= MAX_BASE_STORE_ENTRIES * 2 {
            steps += 1;
            let evict_idx = self
                .order
                .iter()
                .position(|h| !self.is_pinned(h))
                .unwrap_or(0);
            if evict_idx < self.order.len() {
                let removed = self.order.remove(evict_idx);
                self.blobs.remove(&removed);
            } else {
                break;
            }
        }
    }
}

/// Outcome of deterministic 3-way buffer reconciliation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MergeOutcome {
    /// Buffers converged cleanly via fast-forward or disjoint line-level `diff3`.
    Clean {
        /// Converged normalized UTF-8 text.
        merged_text: String,
        /// Elementwise-max merged version vector.
        merged_vv: VersionVector,
        /// Whether the local buffer content changed.
        changed: bool,
    },
    /// Same-line collision or missing LCA resolved deterministically by `(vv.sum(), state_id)`.
    Conflict {
        /// Deterministic winning text (identical on all peers).
        winner_text: String,
        /// Complete losing text archived so zero bytes are ever lost.
        archived_loser_text: String,
        /// First 16 hex chars of the archived loser's SHA-256 `state_id`.
        loser_hash16: String,
        /// Elementwise-max merged version vector.
        merged_vv: VersionVector,
    },
}

/// Single edit hunk relative to `base`: replaces `base[b_start..b_end]` with `replacement`.
#[derive(Debug, Clone, PartialEq, Eq)]
struct LineHunk<'a> {
    b_start: usize,
    b_end: usize,
    replacement: Vec<&'a str>,
}

/// Split normalized LF text into lossless lines preserving trailing `\n`.
fn split_lines_lossless(text: &str) -> Vec<&str> {
    if text.is_empty() {
        return Vec::new();
    }
    text.split_inclusive('\n').collect()
}

/// Compute edit hunks transforming `base` lines into `target` lines via trimmed bounded LCS.
/// Returns `None` if the untrimmed middle exceeds `MAX_LCS_CELLS`.
fn diff_hunks<'a>(base: &[&'a str], target: &[&'a str]) -> Option<Vec<LineHunk<'a>>> {
    let mut prefix = 0usize;
    let max_prefix = base.len().min(target.len());
    while prefix < max_prefix && base[prefix] == target[prefix] {
        prefix += 1;
    }
    let mut suffix = 0usize;
    let rem_b = base.len() - prefix;
    let rem_t = target.len() - prefix;
    let max_suffix = rem_b.min(rem_t);
    while suffix < max_suffix
        && base[base.len() - 1 - suffix] == target[target.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let b_mid = &base[prefix..(base.len() - suffix)];
    let t_mid = &target[prefix..(target.len() - suffix)];
    if b_mid.is_empty() && t_mid.is_empty() {
        return Some(Vec::new());
    }
    if b_mid.is_empty() || t_mid.is_empty() {
        return Some(vec![LineHunk {
            b_start: prefix,
            b_end: base.len() - suffix,
            replacement: t_mid.to_vec(),
        }]);
    }

    let m = b_mid.len();
    let n = t_mid.len();
    if m.checked_mul(n)? > MAX_LCS_CELLS {
        return None;
    }

    // Bottom-up LCS table over (m + 1) x (n + 1).
    let cols = n + 1;
    let mut dp = vec![0u32; (m + 1) * cols];
    for i in (0..m).rev() {
        for j in (0..n).rev() {
            let val = if b_mid[i] == t_mid[j] {
                dp[(i + 1) * cols + (j + 1)] + 1
            } else {
                dp[(i + 1) * cols + j].max(dp[i * cols + (j + 1)])
            };
            dp[i * cols + j] = val;
        }
    }

    // Reconstruct matching anchor pairs (i, j) greedily (deterministic tie-break: advance i first).
    let mut anchors: Vec<(usize, usize)> = Vec::new();
    let mut i = 0usize;
    let mut j = 0usize;
    while i < m && j < n {
        if b_mid[i] == t_mid[j] {
            anchors.push((i, j));
            i += 1;
            j += 1;
        } else if dp[(i + 1) * cols + j] >= dp[i * cols + (j + 1)] {
            i += 1;
        } else {
            j += 1;
        }
    }
    anchors.push((m, n));

    let mut hunks = Vec::new();
    let mut bi = 0usize;
    let mut ti = 0usize;
    for (ai, aj) in anchors {
        if bi < ai || ti < aj {
            hunks.push(LineHunk {
                b_start: prefix + bi,
                b_end: prefix + ai,
                replacement: t_mid[ti..aj].to_vec(),
            });
        }
        bi = ai + 1;
        ti = aj + 1;
    }
    Some(hunks)
}

/// Return `true` when two base-relative hunks overlap or insert at the exact same gap.
const fn hunks_overlap(a: &LineHunk<'_>, b: &LineHunk<'_>) -> bool {
    if a.b_start == a.b_end && b.b_start == b.b_end {
        return a.b_start == b.b_start;
    }
    if a.b_start == a.b_end {
        return a.b_start > b.b_start && a.b_start < b.b_end;
    }
    if b.b_start == b.b_end {
        return b.b_start > a.b_start && b.b_start < a.b_end;
    }
    a.b_start < b.b_end && b.b_start < a.b_end
}

/// Return `true` when hunk `h` overlaps an existing non-empty colliding base span `[c_start, c_end)`.
const fn hunk_overlaps_span(h: &LineHunk<'_>, c_start: usize, c_end: usize) -> bool {
    if h.b_start == h.b_end {
        return h.b_start > c_start && h.b_start < c_end;
    }
    h.b_start < c_end && c_start < h.b_end
}

/// Active code/quote fence tracked while splitting paragraph blocks.
#[derive(Debug, Clone, PartialEq, Eq)]
enum FenceState {
    Markdown { ch: u8, len: usize },
    Org(String),
}

/// Detect whether `line` opens a Markdown (`` ``` `` / `~~~`) or Org (`#+begin_*`) fence.
fn detect_fence_open(line: &str) -> Option<FenceState> {
    let trimmed = line.trim();
    let bytes = trimmed.as_bytes();
    if bytes.len() >= 3 && (bytes[0] == b'`' || bytes[0] == b'~') {
        let ch = bytes[0];
        let run_len = bytes.iter().take_while(|&&b| b == ch).count();
        if run_len >= 3 {
            // Per CommonMark, backtick fence info strings cannot contain backticks.
            if ch == b'`' && bytes[run_len..].contains(&b'`') {
                return None;
            }
            return Some(FenceState::Markdown { ch, len: run_len });
        }
    }
    if bytes.len() > 8 && trimmed.is_char_boundary(8) && trimmed[..8].eq_ignore_ascii_case("#+begin_")
    {
        let rest = &trimmed[8..];
        let kind: String = rest
            .chars()
            .take_while(|c| !c.is_ascii_whitespace())
            .map(|c| c.to_ascii_lowercase())
            .collect();
        if !kind.is_empty() {
            return Some(FenceState::Org(kind));
        }
    }
    None
}

/// Detect whether `line` closes the currently active `fence`.
fn is_fence_close(line: &str, fence: &FenceState) -> bool {
    let trimmed = line.trim();
    match fence {
        FenceState::Markdown { ch, len } => {
            let bytes = trimmed.as_bytes();
            bytes.len() >= *len && bytes.iter().all(|&b| b == *ch)
        }
        FenceState::Org(expected_kind) => {
            if trimmed.len() < 6 || !trimmed.is_char_boundary(6) {
                return false;
            }
            if !trimmed[..6].eq_ignore_ascii_case("#+end_") {
                return false;
            }
            let rest = &trimmed[6..];
            let kind_end = rest.find(char::is_whitespace).unwrap_or(rest.len());
            rest[..kind_end].eq_ignore_ascii_case(expected_kind)
                && rest[kind_end..].trim().is_empty()
        }
    }
}

/// Split normalized LF text into atomic paragraph blocks separated by blank lines,
/// preserving blank lines inside Markdown (`` ``` `` / `~~~`) and Org (`#+begin_`/`#+end_`)
/// fences. Each returned block is normalized to end with `\n`.
fn split_fence_aware_blocks(text: &str) -> (bool, Vec<String>, bool) {
    let lines = split_lines_lossless(text);
    if lines.is_empty() {
        return (false, Vec::new(), false);
    }

    let leading_blank = lines[0].trim().is_empty();

    let mut blocks: Vec<String> = Vec::new();
    let mut current = String::new();
    let mut fence: Option<FenceState> = None;

    for &line in &lines {
        if let Some(ref active) = fence {
            current.push_str(line);
            if is_fence_close(line, active) {
                fence = None;
            }
        } else if line.trim().is_empty() {
            if !current.is_empty() {
                if !current.ends_with('\n') {
                    current.push('\n');
                }
                blocks.push(core::mem::take(&mut current));
            }
        } else {
            current.push_str(line);
            fence = detect_fence_open(line);
        }
    }

    let trailing_blank =
        fence.is_none() && lines.len() > 1 && lines[lines.len() - 1].trim().is_empty();

    if !current.is_empty() {
        if !current.ends_with('\n') {
            current.push('\n');
        }
        blocks.push(current);
    }

    (leading_blank, blocks, trailing_blank)
}

/// Compute bounded LCS anchor indices `(i, j)` between two block slices.
/// Falls back to no anchors when `s1.len() * s2.len() > MAX_LCS_CELLS`.
fn lcs_block_anchors(s1: &[String], s2: &[String]) -> Vec<(usize, usize)> {
    let m = s1.len();
    let n = s2.len();
    if m == 0 || n == 0 {
        return Vec::new();
    }
    let Some(cells) = m.checked_mul(n) else {
        return Vec::new();
    };
    if cells > MAX_LCS_CELLS {
        return Vec::new();
    }

    let cols = n + 1;
    let mut dp = vec![0u32; (m + 1) * cols];
    for i in (0..m).rev() {
        for j in (0..n).rev() {
            let val = if s1[i] == s2[j] {
                dp[(i + 1) * cols + (j + 1)] + 1
            } else {
                dp[(i + 1) * cols + j].max(dp[i * cols + (j + 1)])
            };
            dp[i * cols + j] = val;
        }
    }

    let mut anchors = Vec::new();
    let mut i = 0usize;
    let mut j = 0usize;
    let max_steps = m + n + 1;
    for _ in 0..max_steps {
        if i >= m || j >= n {
            break;
        }
        if s1[i] == s2[j] {
            anchors.push((i, j));
            i += 1;
            j += 1;
        } else if dp[(i + 1) * cols + j] >= dp[i * cols + (j + 1)] {
            i += 1;
        } else {
            j += 1;
        }
    }
    anchors
}

/// Merge two disjoint block slices using deterministic Clump-Record Head-Compare
/// keyed by `K(block) = (sha256(block), block)`.
fn merge_clump_slices<'a>(x: &'a [String], y: &'a [String], out: &mut Vec<&'a str>) {
    let keys_x: Vec<([u8; 32], &str)> = x
        .iter()
        .map(|b| (sha256(b.as_bytes()), b.as_str()))
        .collect();
    let keys_y: Vec<([u8; 32], &str)> = y
        .iter()
        .map(|b| (sha256(b.as_bytes()), b.as_str()))
        .collect();

    let mut ix = 0usize;
    let mut iy = 0usize;
    let max_steps = x.len() + y.len();
    for _ in 0..max_steps {
        match (keys_x.get(ix), keys_y.get(iy)) {
            (Some(kx), Some(ky)) => match kx.cmp(ky) {
                Ordering::Equal => {
                    out.push(kx.1);
                    ix += 1;
                    iy += 1;
                }
                Ordering::Less => {
                    out.push(kx.1);
                    ix += 1;
                }
                Ordering::Greater => {
                    out.push(ky.1);
                    iy += 1;
                }
            },
            (Some(kx), None) => {
                out.push(kx.1);
                ix += 1;
            }
            (None, Some(ky)) => {
                out.push(ky.1);
                iy += 1;
            }
            (None, None) => break,
        }
    }
}

/// Commutative, associative, fence-aware paragraph clump-record merge for
/// same-gap insertions or missing-LCA dual-content buffers.
///
/// Shared blocks (e.g. across diamond topologies `S_AC ⊕ S_BC`) are anchored via
/// bounded LCS so they appear exactly once; disjoint blocks between anchors are
/// interleaved by `K(block) = (sha256(block), block)` and joined with a single
/// blank line so downstream peers parse identical block boundaries.
pub fn merge_same_gap_blocks(a: &str, b: &str) -> String {
    let (lead_a, blocks_a, trail_a) = split_fence_aware_blocks(a);
    let (lead_b, blocks_b, trail_b) = split_fence_aware_blocks(b);
    let leading_blank = lead_a || lead_b;
    let trailing_blank = trail_a || trail_b;

    if blocks_a.is_empty() && blocks_b.is_empty() {
        return if leading_blank || trailing_blank {
            "\n".to_owned()
        } else {
            String::new()
        };
    }

    // Canonicalize input order before LCS so anchor tie-breaks are strictly symmetric.
    let (s1, s2) = if blocks_a <= blocks_b {
        (&blocks_a, &blocks_b)
    } else {
        (&blocks_b, &blocks_a)
    };

    let anchors = lcs_block_anchors(s1, s2);
    let mut merged: Vec<&str> = Vec::with_capacity(s1.len() + s2.len());
    let mut prev_i = 0usize;
    let mut prev_j = 0usize;

    for (ai, aj) in anchors {
        merge_clump_slices(&s1[prev_i..ai], &s2[prev_j..aj], &mut merged);
        merged.push(s1[ai].as_str());
        prev_i = ai + 1;
        prev_j = aj + 1;
    }
    merge_clump_slices(&s1[prev_i..], &s2[prev_j..], &mut merged);

    let mut out = String::with_capacity(a.len() + b.len() + 2);
    if leading_blank {
        out.push('\n');
    }
    for (idx, blk) in merged.iter().enumerate() {
        if idx > 0 {
            out.push('\n');
        }
        out.push_str(blk);
    }
    if trailing_blank {
        out.push('\n');
    }
    out
}

/// Compute base-relative diff hunks with EOF missing-newline normalization:
/// when `base` is non-empty without a trailing `\n` and `side` starts with `base`
/// followed by `\n`, match `base`'s last line unchanged and emit a pure insertion
/// hunk at `b_start = b_end = base_lines.len()`.
fn diff_hunks_normalized<'a>(
    base: &str,
    base_lines: &[&'a str],
    side: &'a str,
) -> Option<Vec<LineHunk<'a>>> {
    if !base.is_empty()
        && !base.ends_with('\n')
        && side.starts_with(base)
        && side.as_bytes().get(base.len()) == Some(&b'\n')
    {
        let rest = &side[base.len()..];
        return Some(vec![LineHunk {
            b_start: base_lines.len(),
            b_end: base_lines.len(),
            replacement: split_lines_lossless(rest),
        }]);
    }
    let side_lines = split_lines_lossless(side);
    diff_hunks(base_lines, &side_lines)
}

/// Emit `base_lines[b_pos..hunk.b_start]` followed by `hunk.replacement`, returning `hunk.b_end`.
fn emit_single_hunk(base_lines: &[&str], b_pos: usize, hunk: &LineHunk<'_>, out: &mut String) -> usize {
    for line in &base_lines[b_pos..hunk.b_start] {
        out.push_str(line);
    }
    for line in &hunk.replacement {
        out.push_str(line);
    }
    hunk.b_end
}

/// Expand an overlapping collision cluster starting at `(iw, il)`, emit `win_side`'s
/// hunks across `[c_start..c_end)`, and return `(new_b_pos, win_end, lose_end)`.
fn emit_collision_cluster(
    base_lines: &[&str],
    b_pos: usize,
    hunks_win: &[LineHunk<'_>],
    hunks_lose: &[LineHunk<'_>],
    iw: usize,
    il: usize,
    out: &mut String,
) -> (usize, usize, usize) {
    let mut win_end = iw + 1;
    let mut lose_end = il + 1;
    let mut c_start = hunks_win[iw].b_start.min(hunks_lose[il].b_start);
    let mut c_end = hunks_win[iw].b_end.max(hunks_lose[il].b_end);
    let cluster_limit = (hunks_win.len() - iw) + (hunks_lose.len() - il);

    for _ in 0..cluster_limit {
        let mut expanded = false;
        while let Some(next_w) = hunks_win.get(win_end) {
            if hunk_overlaps_span(next_w, c_start, c_end) {
                c_start = c_start.min(next_w.b_start);
                c_end = c_end.max(next_w.b_end);
                win_end += 1;
                expanded = true;
            } else {
                break;
            }
        }
        while let Some(next_l) = hunks_lose.get(lose_end) {
            if hunk_overlaps_span(next_l, c_start, c_end) {
                c_start = c_start.min(next_l.b_start);
                c_end = c_end.max(next_l.b_end);
                lose_end += 1;
                expanded = true;
            } else {
                break;
            }
        }
        if !expanded {
            break;
        }
    }

    for line in &base_lines[b_pos..c_start] {
        out.push_str(line);
    }
    let mut pos = c_start;
    for w_hunk in &hunks_win[iw..win_end] {
        pos = emit_single_hunk(base_lines, pos, w_hunk, out);
    }
    for line in &base_lines[pos..c_end] {
        out.push_str(line);
    }
    (c_end, win_end, lose_end)
}

/// Enhanced SMR-2 `diff3(base, win_side, lose_side)` returning `(merged_text, had_collision)`.
///
/// - Disjoint hunks from both sides are applied cleanly.
/// - Identical overlapping hunks are applied once cleanly.
/// - Same-gap pure insertions are merged cleanly via [`merge_same_gap_blocks`].
/// - True overlapping edit collisions take `win_side`'s hunks across the colliding
///   cluster and set `had_collision = true` while preserving all other disjoint hunks.
pub fn diff3_enhanced(base: &str, win_side: &str, lose_side: &str) -> Option<(String, bool)> {
    let base_lines = split_lines_lossless(base);
    let hunks_win = diff_hunks_normalized(base, &base_lines, win_side)?;
    let hunks_lose = diff_hunks_normalized(base, &base_lines, lose_side)?;

    let mut out = String::with_capacity(win_side.len().max(lose_side.len()));
    let mut b_pos = 0usize;
    let mut iw = 0usize;
    let mut il = 0usize;
    let mut had_collision = false;

    let max_steps = hunks_win.len() + hunks_lose.len() + 1;
    for _ in 0..max_steps {
        match (hunks_win.get(iw), hunks_lose.get(il)) {
            (None, None) => break,
            (Some(hw), None) => {
                b_pos = emit_single_hunk(&base_lines, b_pos, hw, &mut out);
                iw += 1;
            }
            (None, Some(hl)) => {
                b_pos = emit_single_hunk(&base_lines, b_pos, hl, &mut out);
                il += 1;
            }
            (Some(hw), Some(hl)) => {
                if !hunks_overlap(hw, hl) {
                    if (hw.b_start, hw.b_end) <= (hl.b_start, hl.b_end) {
                        b_pos = emit_single_hunk(&base_lines, b_pos, hw, &mut out);
                        iw += 1;
                    } else {
                        b_pos = emit_single_hunk(&base_lines, b_pos, hl, &mut out);
                        il += 1;
                    }
                } else if hw.b_start == hl.b_start
                    && hw.b_end == hl.b_end
                    && hw.replacement == hl.replacement
                {
                    b_pos = emit_single_hunk(&base_lines, b_pos, hw, &mut out);
                    iw += 1;
                    il += 1;
                } else if hw.b_start == hw.b_end
                    && hl.b_start == hl.b_end
                    && hw.b_start == hl.b_start
                {
                    for line in &base_lines[b_pos..hw.b_start] {
                        out.push_str(line);
                    }
                    let text_w: String = hw.replacement.iter().copied().collect();
                    let text_l: String = hl.replacement.iter().copied().collect();
                    out.push_str(&merge_same_gap_blocks(&text_w, &text_l));
                    b_pos = hw.b_end;
                    iw += 1;
                    il += 1;
                } else {
                    had_collision = true;
                    let (next_b, next_w, next_l) = emit_collision_cluster(
                        &base_lines,
                        b_pos,
                        &hunks_win,
                        &hunks_lose,
                        iw,
                        il,
                        &mut out,
                    );
                    b_pos = next_b;
                    iw = next_w;
                    il = next_l;
                }
            }
        }
    }

    for line in &base_lines[b_pos..] {
        out.push_str(line);
    }
    Some((out, had_collision))
}

/// Symmetric deterministic line-level `diff3(base, side_a, side_b)`.
/// Returns `Some(merged)` on clean disjoint (or identical) edits, or `None` on collision.
pub fn diff3_lines(base: &str, side_a: &str, side_b: &str) -> Option<String> {
    let base_lines = split_lines_lossless(base);
    let a_lines = split_lines_lossless(side_a);
    let b_lines = split_lines_lossless(side_b);

    let hunks_a = diff_hunks(&base_lines, &a_lines)?;
    let hunks_b = diff_hunks(&base_lines, &b_lines)?;

    let mut out = String::with_capacity(side_a.len().max(side_b.len()));
    let mut b_pos = 0usize;
    let mut ia = 0usize;
    let mut ib = 0usize;

    let max_steps = hunks_a.len() + hunks_b.len() + 1;
    for _ in 0..max_steps {
        match (hunks_a.get(ia), hunks_b.get(ib)) {
            (None, None) => break,
            (Some(ha), None) => {
                for line in &base_lines[b_pos..ha.b_start] {
                    out.push_str(line);
                }
                for line in &ha.replacement {
                    out.push_str(line);
                }
                b_pos = ha.b_end;
                ia += 1;
            }
            (None, Some(hb)) => {
                for line in &base_lines[b_pos..hb.b_start] {
                    out.push_str(line);
                }
                for line in &hb.replacement {
                    out.push_str(line);
                }
                b_pos = hb.b_end;
                ib += 1;
            }
            (Some(ha), Some(hb)) => {
                if hunks_overlap(ha, hb) {
                    if ha.b_start == hb.b_start
                        && ha.b_end == hb.b_end
                        && ha.replacement == hb.replacement
                    {
                        for line in &base_lines[b_pos..ha.b_start] {
                            out.push_str(line);
                        }
                        for line in &ha.replacement {
                            out.push_str(line);
                        }
                        b_pos = ha.b_end;
                        ia += 1;
                        ib += 1;
                    } else {
                        return None;
                    }
                } else if (ha.b_start, ha.b_end) <= (hb.b_start, hb.b_end) {
                    for line in &base_lines[b_pos..ha.b_start] {
                        out.push_str(line);
                    }
                    for line in &ha.replacement {
                        out.push_str(line);
                    }
                    b_pos = ha.b_end;
                    ia += 1;
                } else {
                    for line in &base_lines[b_pos..hb.b_start] {
                        out.push_str(line);
                    }
                    for line in &hb.replacement {
                        out.push_str(line);
                    }
                    b_pos = hb.b_end;
                    ib += 1;
                }
            }
        }
    }

    for line in &base_lines[b_pos..] {
        out.push_str(line);
    }
    Some(out)
}

/// Handle concurrent missing-LCA merges (SMR-2 Cases 4a & 4b):
/// blank fast-forward or fence-aware dual-content clump-record union.
fn merge_without_base(
    local_norm: String,
    remote_norm: String,
    local_state_id: &str,
    remote_state_id: &str,
    local_wins: bool,
    merged_vv: VersionVector,
) -> MergeOutcome {
    let local_blank = local_norm.trim().is_empty();
    let remote_blank = remote_norm.trim().is_empty();
    if local_blank && !remote_blank {
        return MergeOutcome::Clean {
            merged_text: remote_norm,
            merged_vv,
            changed: true,
        };
    }
    if remote_blank && !local_blank {
        return MergeOutcome::Clean {
            merged_text: local_norm,
            merged_vv,
            changed: false,
        };
    }
    if local_blank && remote_blank {
        let winner = if local_norm <= remote_norm {
            local_norm.clone()
        } else {
            remote_norm.clone()
        };
        let changed = winner != local_norm;
        return MergeOutcome::Clean {
            merged_text: winner,
            merged_vv,
            changed,
        };
    }

    let merged_text = merge_same_gap_blocks(&local_norm, &remote_norm);
    if merged_text.len() <= MAX_BUFFER_BYTES {
        let changed = merged_text != local_norm;
        return MergeOutcome::Clean {
            merged_text,
            merged_vv,
            changed,
        };
    }
    let (winner_text, archived_loser_text, loser_id) = if local_wins {
        (local_norm, remote_norm, remote_state_id)
    } else {
        (remote_norm, local_norm, local_state_id)
    };
    MergeOutcome::Conflict {
        winner_text,
        archived_loser_text,
        loser_hash16: loser_id[..16].to_owned(),
        merged_vv,
    }
}

/// Build a deterministic `MergeOutcome::Conflict` archiving the full loser text.
fn build_conflict(
    winner_text: String,
    archived_loser_text: String,
    loser_state_id: &str,
    merged_vv: VersionVector,
) -> MergeOutcome {
    MergeOutcome::Conflict {
        winner_text,
        archived_loser_text,
        loser_hash16: loser_state_id[..16].to_owned(),
        merged_vv,
    }
}

/// SMR-2 deterministic multi-device merge using Version Vectors, canonical HLCs,
/// EOF missing-newline normalization, fence-aware paragraph clump-record merge,
/// partial hunk-preserving `diff3_enhanced`, and zero-loss conflict archival.
#[allow(clippy::too_many_arguments)]
pub fn merge_buffers_v2(
    _local_peer_id: &str,
    local_text: &str,
    local_vv: &VersionVector,
    local_hlc: &str,
    _remote_peer_id: &str,
    remote_text: &str,
    remote_vv: &VersionVector,
    remote_hlc: &str,
    base_text: Option<&str>,
) -> Result<MergeOutcome, SyncError> {
    if local_text.len() > MAX_BUFFER_BYTES
        || remote_text.len() > MAX_BUFFER_BYTES
        || base_text.is_some_and(|b| b.len() > MAX_BUFFER_BYTES)
    {
        return Err(SyncError::LimitExceeded);
    }
    if !hlc_is_valid(local_hlc) || !hlc_is_valid(remote_hlc) {
        return Err(SyncError::InvalidArgument);
    }

    let local_norm = normalize_line_endings(local_text);
    let remote_norm = normalize_line_endings(remote_text);
    let merged_vv = local_vv.merge_max(remote_vv)?;

    let local_dom = local_vv.dominates(remote_vv);
    let remote_dom = remote_vv.dominates(local_vv);
    if local_norm == remote_norm || (local_dom && !remote_dom) {
        return Ok(MergeOutcome::Clean {
            merged_text: local_norm,
            merged_vv,
            changed: false,
        });
    }
    if remote_dom && !local_dom {
        return Ok(MergeOutcome::Clean {
            merged_text: remote_norm,
            merged_vv,
            changed: true,
        });
    }

    let local_state_id = compute_state_id(&local_norm);
    let remote_state_id = compute_state_id(&remote_norm);

    // Equal-VV divergent safety net: strict total order `(hlc, state_id)` prevents sync loops.
    if local_dom && remote_dom {
        let local_wins =
            (local_hlc, local_state_id.as_str()) >= (remote_hlc, remote_state_id.as_str());
        return Ok(if local_wins {
            build_conflict(local_norm, remote_norm, &remote_state_id, merged_vv)
        } else {
            build_conflict(remote_norm, local_norm, &local_state_id, merged_vv)
        });
    }

    let use_legacy_vv = local_hlc.is_empty() && remote_hlc.is_empty();
    let local_rank = (
        local_hlc,
        if use_legacy_vv { local_vv.sum() } else { 0 },
        local_state_id.as_str(),
    );
    let remote_rank = (
        remote_hlc,
        if use_legacy_vv { remote_vv.sum() } else { 0 },
        remote_state_id.as_str(),
    );
    let local_wins = local_rank >= remote_rank;

    let Some(base_raw) = base_text else {
        return Ok(merge_without_base(
            local_norm,
            remote_norm,
            &local_state_id,
            &remote_state_id,
            local_wins,
            merged_vv,
        ));
    };

    let base_norm = normalize_line_endings(base_raw);
    let (win_text, lose_text, loser_id) = if local_wins {
        (&local_norm, &remote_norm, &remote_state_id)
    } else {
        (&remote_norm, &local_norm, &local_state_id)
    };

    if let Some((merged_text, had_collision)) = diff3_enhanced(&base_norm, win_text, lose_text)
        && merged_text.len() <= MAX_BUFFER_BYTES
    {
        if !had_collision {
            let changed = merged_text != local_norm;
            return Ok(MergeOutcome::Clean {
                merged_text,
                merged_vv,
                changed,
            });
        }
        return Ok(build_conflict(merged_text, lose_text.clone(), loser_id, merged_vv));
    }

    Ok(build_conflict(win_text.clone(), lose_text.clone(), loser_id, merged_vv))
}

/// Deterministically merge local and remote scratch buffers (SMR-1 compatible wrapper
/// delegating to [`merge_buffers_v2`] with empty legacy HLCs).
pub fn merge_buffers(
    local_peer_id: &str,
    local_text: &str,
    local_vv: &VersionVector,
    remote_peer_id: &str,
    remote_text: &str,
    remote_vv: &VersionVector,
    base_text: Option<&str>,
) -> Result<MergeOutcome, SyncError> {
    merge_buffers_v2(
        local_peer_id,
        local_text,
        local_vv,
        "",
        remote_peer_id,
        remote_text,
        remote_vv,
        "",
        base_text,
    )
}

/// Encode `MergeOutcome` into the compact big-endian binary `SMR1` format for C17 & Swift 6 FFI.
pub fn encode_merge_outcome(outcome: &MergeOutcome) -> Result<Vec<u8>, SyncError> {
    let (kind_byte, changed_byte, winner, vv_json, loser, hash16) = match outcome {
        MergeOutcome::Clean {
            merged_text,
            merged_vv,
            changed,
        } => (
            0u8,
            u8::from(*changed),
            merged_text.as_bytes(),
            merged_vv.to_json(),
            &[][..],
            &[][..],
        ),
        MergeOutcome::Conflict {
            winner_text,
            archived_loser_text,
            loser_hash16,
            merged_vv,
        } => (
            1u8,
            1u8,
            winner_text.as_bytes(),
            merged_vv.to_json(),
            archived_loser_text.as_bytes(),
            loser_hash16.as_bytes(),
        ),
    };
    let vv_bytes = vv_json.as_bytes();
    let w_len = u32::try_from(winner.len()).map_err(|_| SyncError::LimitExceeded)?;
    let v_len = u32::try_from(vv_bytes.len()).map_err(|_| SyncError::LimitExceeded)?;
    let l_len = u32::try_from(loser.len()).map_err(|_| SyncError::LimitExceeded)?;
    let h_len = u32::try_from(hash16.len()).map_err(|_| SyncError::LimitExceeded)?;

    let total = MERGE_RESULT_HEADER_LEN + winner.len() + vv_bytes.len() + loser.len() + hash16.len();
    let mut out = Vec::with_capacity(total);
    out.extend_from_slice(&MERGE_RESULT_MAGIC);
    out.push(kind_byte);
    out.push(changed_byte);
    out.extend_from_slice(&0u16.to_be_bytes());
    out.extend_from_slice(&w_len.to_be_bytes());
    out.extend_from_slice(&v_len.to_be_bytes());
    out.extend_from_slice(&l_len.to_be_bytes());
    out.extend_from_slice(&h_len.to_be_bytes());
    out.extend_from_slice(winner);
    out.extend_from_slice(vv_bytes);
    out.extend_from_slice(loser);
    out.extend_from_slice(hash16);
    Ok(out)
}

/// Decode a compact `SMR1` binary buffer back into a `MergeOutcome`.
pub fn decode_merge_outcome(bytes: &[u8]) -> Result<MergeOutcome, SyncError> {
    if bytes.len() < MERGE_RESULT_HEADER_LEN || bytes[0..4] != MERGE_RESULT_MAGIC {
        return Err(SyncError::WireFormat);
    }
    let kind = bytes[4];
    let changed = bytes[5] != 0;
    let w_len = u32::from_be_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]) as usize;
    let v_len = u32::from_be_bytes([bytes[12], bytes[13], bytes[14], bytes[15]]) as usize;
    let l_len = u32::from_be_bytes([bytes[16], bytes[17], bytes[18], bytes[19]]) as usize;
    let h_len = u32::from_be_bytes([bytes[20], bytes[21], bytes[22], bytes[23]]) as usize;

    let expected_len = MERGE_RESULT_HEADER_LEN
        .checked_add(w_len)
        .and_then(|x| x.checked_add(v_len))
        .and_then(|x| x.checked_add(l_len))
        .and_then(|x| x.checked_add(h_len))
        .ok_or(SyncError::WireFormat)?;
    if bytes.len() != expected_len {
        return Err(SyncError::WireFormat);
    }

    let mut off = MERGE_RESULT_HEADER_LEN;
    let winner = std::str::from_utf8(&bytes[off..off + w_len])
        .map_err(|_| SyncError::InvalidUtf8)?
        .to_owned();
    off += w_len;
    let vv_str = std::str::from_utf8(&bytes[off..off + v_len])
        .map_err(|_| SyncError::InvalidUtf8)?;
    let merged_vv = VersionVector::from_json(vv_str)?;
    off += v_len;
    let loser = std::str::from_utf8(&bytes[off..off + l_len])
        .map_err(|_| SyncError::InvalidUtf8)?
        .to_owned();
    off += l_len;
    let hash16 = std::str::from_utf8(&bytes[off..off + h_len])
        .map_err(|_| SyncError::InvalidUtf8)?
        .to_owned();

    match kind {
        0 => Ok(MergeOutcome::Clean {
            merged_text: winner,
            merged_vv,
            changed,
        }),
        1 => Ok(MergeOutcome::Conflict {
            winner_text: winner,
            archived_loser_text: loser,
            loser_hash16: hash16,
            merged_vv,
        }),
        _ => Err(SyncError::WireFormat),
    }
}
