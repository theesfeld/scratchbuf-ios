# Software Design Description (SDD) — `scratchbuf` (`*scratch*`)

**Standard:** NASA NPR 7150.2 & NASA/JPL Power of 10  
**Governing Standards:** ISO/IEC/Rust Edition 2024, Swift 6.0 Strict Concurrency, RFC 8259 (JSON), RFC 3339 (UTC Timestamps), WCAG 2.1 AA/AAA, Apple iOS 26 / iPadOS 26 HIG.

## 1. Architecture Overview

`scratchbuf` separates deterministic parsing/evaluation from native Apple UI:
1. **`Core/scratchbuf-core` (Rust 1.92+, `#![forbid(unsafe_code)]` on `crate::engine`):**
   - `engine/types.rs` — Bounded DTOs (`schema_version = 1`), UTF-16 code-unit offset utilities, and strict finite-float serialization guards.
   - `engine/math.rs` — Iterative/depth-bounded (`MAX_AST_DEPTH = 32`) recursive-descent expression parser with first-class `Percent(f64)` values, top-down variable bindings, everyday unit conversions, offline currency reference rates, prose-safe delimiter guards, and exact vs. approximate (`is_approximate`) tracking.
   - `engine/markup.rs` — Bounded line-by-line Markdown inline/block span & checkbox scanner.
   - `engine/org.rs` — Bounded Org-mode heading level tree, `subtree_end_line` / `direct_children_lines` fold computation, `TODO`/`DONE` & checkbox detection, and deterministic 16-hex `heading_fingerprint`.
   - `src/lib.rs` — Thin `extern "C"` FFI (`scratchbuf_analyze_json`, `scratchbuf_free_string`) with explicit `// SAFETY:` comments, `NULL`/UTF-8 validation, and `panic = "abort"` release profile.
2. **`ScratchbufApp` (Swift 6 / SwiftUI / UIKit TextKit 2):**
   - `ScratchbufBridge` — `Sendable` wrapper calling `scratchbuf_analyze_json` with per-call `JSONDecoder` (zero shared mutable state) and verifying `stats.utf16_len == (text as NSString).length`.
   - `ScratchbufDocumentIO` — Atomic write-and-rename persistence for `scratch.txt`, `archives.json`, `fold_state.json`, `sync_state.json`; universal UTF-8 import/export; two-way `NSFileCoordinator` + SHA-256 3-way sync with automatic conflict archiving.
   - `ScratchbufKeychainStore` (`ScratchbufSharedTypes.swift`) — Cloud-Signing-safe Shared Keychain Group (`$(AppIdentifierPrefix)com.theesfeld.scratchbuf.shared`) with separate `"shared_snapshot"` (<= 32 KiB) and `"pending_appends"` (<= 64 KiB, <= 64 FIFO items with UUIDv4 idempotency) accounts.
   - `ScratchEditorView` — `UITextView` (TextKit 2) with non-mutating amber ghost overlay pills (`caretRect(for:)` + right-edge overflow clamping), Markdown/Org attributed highlighting (skipping active IME `markedTextRange`), Org projected-visibility folding with bidirectional UTF-16 mapping, 44×44pt leading fold gutter hit-testing, auto-unfold destructive-edit guard, clean plain-text `paste(_:)`, and slim adaptive `KeyboardAccessoryBar`.
3. **Extensions (`ScratchbufWidgets`, `ScratchbufShareExtension`):**
   - Share `ScratchbufSharedTypes.swift`, `Intel One Mono` fonts, and Keychain-only entitlements.
   - Widgets & `ReadScratchIntent` compose `shared_snapshot` + `pending_appends` live so Share/Siri appends appear immediately even before the main app foregrounds.

## 2. Verified Bounds & Limits
- `MAX_BUFFER_BYTES = 1_048_576` (1 MiB)
- `MAX_LINES = 20_000`
- `MAX_AST_DEPTH = 32`
- `MAX_GHOSTS = 2_000`
- `MAX_SPANS = 50_000`
- `MAX_ORG_HEADINGS = 5_000`
- `MAX_CHECKBOXES = 5_000`
- `MAX_ARCHIVES = 50`
- `MAX_PENDING_APPENDS = 64`
- Keychain snapshot cap `<= 32 KiB`; pending appends cap `<= 64 KiB`.
