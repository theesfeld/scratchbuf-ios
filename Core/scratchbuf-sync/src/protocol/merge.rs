// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf-sync

//! Deterministic Version Vector + content-addressed LCA `BaseStore` + symmetric
//! line-level `diff3` merge engine for `ScratchSync` v1.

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

/// Maximum DP table cells allowed for bounded line-level LCS (`<= 4M` cells).
const MAX_LCS_CELLS: usize = 4_000_000;

/// Packed binary magic for C FFI merge results (`"SMR1"`).
pub const MERGE_RESULT_MAGIC: [u8; 4] = *b"SMR1";

/// Fixed header length of `SMR1` binary merge result.
pub const MERGE_RESULT_HEADER_LEN: usize = 24;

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

/// Deterministically merge local and remote scratch buffers using Version Vectors,
/// canonical `(peer_id, state_id)` ordering, optional LCA `diff3`, and zero-loss
/// conflict archival keyed by `(vv.sum(), state_id)`.
pub fn merge_buffers(
    local_peer_id: &str,
    local_text: &str,
    local_vv: &VersionVector,
    remote_peer_id: &str,
    remote_text: &str,
    remote_vv: &VersionVector,
    base_text: Option<&str>,
) -> Result<MergeOutcome, SyncError> {
    if local_text.len() > MAX_BUFFER_BYTES || remote_text.len() > MAX_BUFFER_BYTES {
        return Err(SyncError::LimitExceeded);
    }
    if let Some(base) = base_text
        && base.len() > MAX_BUFFER_BYTES
    {
        return Err(SyncError::LimitExceeded);
    }

    let local_norm = normalize_line_endings(local_text);
    let remote_norm = normalize_line_endings(remote_text);
    let merged_vv = local_vv.merge_max(remote_vv)?;

    if local_norm == remote_norm {
        return Ok(MergeOutcome::Clean {
            merged_text: local_norm,
            merged_vv,
            changed: false,
        });
    }

    let local_dom = local_vv.dominates(remote_vv);
    let remote_dom = remote_vv.dominates(local_vv);
    if local_dom && !remote_dom {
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

    // Concurrent (or equal-VV divergent) states: sort inputs strictly by (peer_id, state_id)
    // so diff3 is 100% symmetric regardless of which node initiated the sync.
    let local_state_id = compute_state_id(&local_norm);
    let remote_state_id = compute_state_id(&remote_norm);

    let (side_a, side_b) = if (local_peer_id, local_state_id.as_str())
        <= (remote_peer_id, remote_state_id.as_str())
    {
        (local_norm.as_str(), remote_norm.as_str())
    } else {
        (remote_norm.as_str(), local_norm.as_str())
    };

    if let Some(base_raw) = base_text {
        let base_norm = normalize_line_endings(base_raw);
        if let Some(merged_text) = diff3_lines(&base_norm, side_a, side_b)
            && merged_text.len() <= MAX_BUFFER_BYTES
        {
            let changed = merged_text != local_norm;
            return Ok(MergeOutcome::Clean {
                merged_text,
                merged_vv,
                changed,
            });
        }
    }

    // True collision or missing LCA: deterministic winner by (vv.sum(), state_id), zero wall-clock!
    let local_rank = (local_vv.sum(), local_state_id.as_str());
    let remote_rank = (remote_vv.sum(), remote_state_id.as_str());
    let (winner_text, archived_loser_text, loser_id) = if local_rank >= remote_rank {
        (local_norm, remote_norm, remote_state_id)
    } else {
        (remote_norm, local_norm, local_state_id)
    };
    let loser_hash16 = loser_id[..16].to_owned();

    Ok(MergeOutcome::Conflict {
        winner_text,
        archived_loser_text,
        loser_hash16,
        merged_vv,
    })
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
