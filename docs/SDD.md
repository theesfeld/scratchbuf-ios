# Software Design Description (SDD) — `scratchbuf` (`*scratch*`)

**Standard:** NASA NPR 7150.2 & NASA/JPL Power of 10  
**Governing Standards:** ISO/IEC/Rust Edition 2024, Swift 6.0 Strict Concurrency, RFC 8259 (JSON), RFC 3339 (UTC Timestamps), WCAG 2.1 AA/AAA, Apple iOS 26 / iPadOS 26 HIG.

## 1. Architecture Overview

`scratchbuf` v1.1.0 separates deterministic pure-Rust parsing/evaluation from native Apple UI:

1. **`Core/scratchbuf-core` (Rust 1.92+, `#![forbid(unsafe_code)]` on `crate::engine`):**
   - `engine/types.rs` — Bounded DTOs (`32` pinned `snake_case` `SpanKind` values, optional `target_url` on link spans, exact UTF-16 code-unit offsets, strict finite-float guards).
   - `engine/math.rs` — Depth-bounded (`MAX_AST_DEPTH = 32`) recursive-descent evaluator supporting PEMDAS, unary exponent precedence (`-2^2 = -4`), first-class `Percent(f64)`, `$`/`€`/`£`/`¥` currency arithmetic, `k`/`M`/`B` suffixes, Unicode operators (`×`, `÷`, `−`), implicit multiplication, `sqrt`/`round`/`abs`, single-line assign+eval (`math_assignment` span), `ans`/`prev` chaining, vertical contiguous-block `sum=`/`total=`/`avg=`, compound durations (`1h 30m + 45m`), 1024-based data sizes, cooking & everyday units (adaptive precision up to 6 decimals), bullet-prefix stripping, strict 3-digit comma validation, code-block skipping, and prose-safe delimiter guards.
   - `engine/markup.rs` — `O(N)` running-UTF-16 Markdown scanner with non-alnum emphasis boundaries, nested emphasis, `[label](url)` and balanced bare URLs with `target_url`, `~~strike~~`, `---` rules, dimmed bullets, top-level `* [ ]` checkboxes, multi-backtick code, and fence-length matching.
   - `engine/org.rs` — `O(H)` monotonic-stack Org-mode heading tree (up to 12 stars), `subtree_end_line` / `direct_children_lines` fold computation, `TODO`/`DONE` & `[-]`/`[1/3]`/`[50%]` detection, inline Org markup, `[[url][desc]]` links, priorities, tags, timestamps, `#+BEGIN_*` blocks, `:PROPERTIES:` drawers, and deterministic 16-hex `heading_fingerprint`.
   - `src/lib.rs` — Thin `extern "C"` FFI (`scratchbuf_analyze_utf8` length-delimited with embedded `\0` safety, `scratchbuf_analyze_json` compatibility wrapper, and `scratchbuf_free_string`) with explicit `// SAFETY:` comments, `NULL`/UTF-8 validation, and `panic = "abort"` release profile.

2. **`ScratchbufApp` (Swift 6 / SwiftUI / UIKit TextKit 2):**
   - `ScratchbufBridge` — `Sendable` wrapper calling `scratchbuf_analyze_utf8` via `withUTF8` and decoding JSON via zero-copy `Data(bytesNoCopy:deallocator: .none)` with UTF-16 length parity verification.
   - `ScratchbufDocumentIO` — Atomic write-and-rename persistence for `scratch.txt`, `archives.json`, `fold_state.json`, `sync_state.json`; universal UTF-8 import & mode-aware default export (`.md`/`.org`/`.txt`); off-MainActor `async` `NSFileCoordinator` helpers (`Task.detached(priority: .utility)`) and atomic `pushIfRemoteUnchanged` SHA-256 conflict detection with automatic archiving.
   - `ScratchbufKeychainStore` & `ScratchbufWidgetPalette` (`ScratchbufSharedTypes.swift`) — Single-source-of-truth 5-theme palette shared across App and Widgets; Cloud-Signing-safe Shared Keychain Group (`$(AppIdentifierPrefix)com.theesfeld.scratchbuf.shared`) with `SecItemUpdate`-first atomic upserts, `NSLock` IPC synchronization, `"shared_snapshot"` (tail 24 lines, <= 32 KiB), and `"pending_appends"` (<= 64 KiB, <= 64 FIFO items).
   - `ScratchbufStore` — `@Observable @MainActor` store with `@ObservationIgnored` live scroll/cursor tracking, revision-gated fold reconciliation, throttled WidgetKit timeline reloads (never on 250ms typing debounce), `requestFind()`, `requestJumpToBottom()`, and `#if DEBUG`-gated `scratchbuf://load` with auto-archiving.
   - `ScratchEditorView` & `KeyboardAccessoryBar` — `UITextView` (TextKit 2) with `\n`-strict `VisibleProjection` and `O(log L)` binary search, pooled viewport-culled overlay buttons (`GhostPillButton` with Commit/Copy/Dismiss context menu & 44×44pt `ExpandedHitButton`), live `.link` attributes for Markdown/Org URLs & visible-range phone numbers, list/checkbox auto-continuation, whole-line indent/outdent, native Undo preservation, iPad file drag-and-drop, `.iconOnly` `UIPasteControl`, and Org quick `TODO` cycling.
   - `ScratchbufRootView`, `SettingsSheet`, `ArchivesSheet` — Single floating `.regular` Liquid Glass `*scratch* ▾` menu with native `PasteButton`, single-tap `Share…`, mode-aware `Export File…`, 6-control single-screen Settings with inline About & `MITNC-1.0` License view, and automatic-only Archives safety net.

3. **Extensions (`ScratchbufWidgets`, `ScratchbufShareExtension`):**
   - Share `ScratchbufSharedTypes.swift` and Keychain-only entitlements; use system monospaced fonts (no duplicated font bundles in extension targets).
   - Home/Lock Screen Widgets and `ReadScratchIntent` compose `shared_snapshot` tail lines + undrained `pending_appends` live so Share/Siri appends appear immediately at the bottom.
   - Share Extension extracts plain text, URLs, Safari web pages (`propertyList`), RTF, HTML, and UTF-8 data without double-appending.

## 2. Verified Bounds & Limits
- `MAX_BUFFER_BYTES = 1_048_576` (1 MiB, rejected before UTF-16 scan)
- `MAX_LINES = 20_000`
- `MAX_AST_DEPTH = 32`
- `MAX_GHOSTS = 2_000`
- `MAX_SPANS = 50_000`
- `MAX_ORG_HEADINGS = 5_000` (levels `1...12`)
- `MAX_CHECKBOXES = 5_000`
- `MAX_ARCHIVES = 50`
- `MAX_PENDING_APPENDS = 64`
- Keychain snapshot cap `<= 32 KiB` (latest 24 tail lines); pending appends cap `<= 64 KiB`.
