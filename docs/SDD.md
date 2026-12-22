# Software Design Description (SDD) — `scratchbuf` (`*scratch*`)

**Standard:** NASA NPR 7150.2 & NASA/JPL Power of 10  
**Governing Standards:** ISO/IEC/Rust Edition 2024, Swift 6.0 Strict Concurrency, Packed Binary Wire (`SBW1`), RFC 8259 (JSON for local metadata), RFC 3339 (UTC Timestamps), WCAG 2.1 AA/AAA, Apple iOS 26 / iPadOS 26 HIG.

## 1. Architecture Overview

`scratchbuf` v1.3.0 separates deterministic zero-dependency pure-Rust parsing/evaluation from a modular Swift 6 / TextKit 2 Apple UI:

1. **`Core/scratchbuf-core` (Rust 1.92+, zero external crates, `#![forbid(unsafe_code)]` on `crate::engine`):**
   - `engine/types.rs` & `engine/common.rs` — Bounded DTOs (`32` pinned `SpanKind` discriminants, `HeadingKind` Org/Markdown, `CheckboxSource`, `done_boxes`/`total_boxes` subtree rollups, exact UTF-16 code-unit offsets, shared ASCII/UTF-16/attachment helpers).
   - `engine/wire.rs` — Zero-dependency little-endian packed binary encoder/decoder (`SBW1`, magic `0x31574253`, version `1`, fixed 68-byte header + typed record tables + child-lines array + UTF-8 string pool). Eliminates `serde`/`serde_json` and JSON escaping overhead across the FFI boundary.
   - `engine/math/{mod.rs, parser.rs, units.rs, format.rs}` — Depth-bounded (`MAX_AST_DEPTH = 32`) recursive-descent evaluator supporting PEMDAS, unary exponent precedence (`-2^2 = -4`), first-class `Percent`, currency arithmetic, `k`/`M`/`B` suffixes, Unicode operators, implicit multiplication, `sqrt`/`round`/`abs`, single-line assign+eval, `ans`/`prev` chaining across `%`/units/`Duration`/dates, vertical `sum=`/`total=`/`avg=` with post-stamp barriers, carry-safe compound durations, binary data sizes, area/cooking/everyday units, `0xff`/`0b`/`0o` literals & base conversions, Howard Hinnant civil date math, mode-scoped code-block skipping, and prose-safe delimiter guards.
   - `engine/markup.rs` — `O(L)` linear Markdown scanner (guaranteed fast on 40 KB+ adversarial unclosed delimiters) emitting inline/block spans, `target_url` links, checkboxes, and unified `#` headings with subtree checkbox rollups.
   - `engine/org.rs` — `O(H)` monotonic-stack Org-mode heading tree (up to 12 stars) with `subtree_end_line`, `direct_children_lines`, `done_boxes`/`total_boxes`, multi-byte-safe `:tags:`, inline Org markup, `[[url][desc]]` links, priorities, timestamps, progress cookies, `#+BEGIN_*` blocks, `:PROPERTIES:` drawers, and deterministic 16-hex `heading_fingerprint`.
   - `src/lib.rs` & `include/scratchbuf_core.h` — Thin `extern "C"` FFI (`scratchbuf_analyze_bin`, `scratchbuf_free_buffer`, bitflag `#define`s) with explicit `// SAFETY:` comments, `NULL`/UTF-8 validation, and `panic = "abort"` release profile.

2. **`ScratchbufApp` (Swift 6 / SwiftUI / UIKit TextKit 2):**
   - `App/ScratchbufBridge.swift` — `Sendable` packed-binary (`SBW1`) decoder verifying magic, version, bounds, and UTF-16 length parity (`bridge_null_response` / `bridge_decode_failed` / `utf16_parity_mismatch`), plus `evaluateSingleLineMath(_:)`.
   - `App/ScratchbufModels.swift` — Slimmed Codable persistence DTOs (`ScratchbufArchiveSnapshot` metadata without inline body, `ScratchbufArchiveStoreDocument`, `ScratchbufFoldStateDocument`, `ScratchbufSyncStateDocument`, `ScratchbufQuarantinedFileWarning`, `ScratchbufIOError`).
   - `App/ScratchbufDocumentIO.swift` — Off-MainActor `ScratchbufFileActor` local persistence with `.completeFileProtectionUntilFirstUserAuthentication`, split archive storage (`archives_index.json` + lazy `archives/<id>.txt`, one-time migration from `archives.json`), corrupt-file quarantine (`*.corrupt-<timestamp>`), symlink-rejecting `isContained`, Gregorian calendar attachment naming, off-MainActor `NSFileCoordinator` sync/attachment transfers, and `ScratchbufLinkedFilePresenter` (`NSFilePresenter`).
   - `App/ScratchbufTextUtilities.swift` — Zero-dependency `Sendable` text and buffer utilities: `ScratchbufSelectionTransform` (13 transforms + `isValidJSON`), `ScratchbufURLCleaner` (tracking-parameter stripper), `OccurFilterChip`/`OccurLineMatch`, `ScratchbufBufferTools` (`blockRange`, `sectionRange`, `occurMatches`, `countCompletedTasks`, `sweepCompletedTasks`, `dailyDateHeading`, `bufferContainsDailyDivider`, `insertCapturedText`), and `ScratchbufRichTextBuilder` (RTF + HTML + plain text export).
   - `App/ScratchbufSharedTypes.swift` — Single-source-of-truth 5-theme widget palette, lock-cached `ISO8601DateFormatter`s, unified `ScratchbufCodec.checkboxLineHash(for:)` (CRLF-stripped + 256-byte capped FNV-1a), backward-compatible `isPrivacyLocked` widget redaction flag, and `ScratchbufIPCStore` (App Group `group.com.theesfeld.scratchbuf` per-UUID coordinated files + Darwin notifications + Keychain fallback + `testOverrideContainerURL` test hook).
   - `App/ScratchbufSpotlightIndex.swift` — Depth-1 coalescing latest-value actor with 3s debounce, chunk fingerprinting, recency-first bottom-up `buildChunks(from:maxChunks:)`, and automatic pause/clear when Biometric Lock is enabled.
   - `App/ScratchbufStore.swift` — `@Observable @MainActor` store exposing cheap edge properties (`hasBufferText`, `hasFoldableHeadings`, `isAnyHeadingExpanded`, `bufferStatsSummary`, `headingsForJump`, `completedTaskCount`) to eliminate per-keystroke SwiftUI root invalidation, serialized coalescing sync loop (recoverable `.error`, concurrent local-typing conflict protection), live Darwin/file-presenter listeners, Org progress cookie sync, daily divider / prepend capture / tracking-link cleaning, rich-text copy, section archive, task sweep, line reorder, biometric lock orchestration, and split archive/attachment management.
   - `App/ScratchbufApp.swift` — Scene lifecycle (`Keep Screen Awake` idle-timer sync, `LocalAuthentication` biometric lock + `.ultraThinMaterial` App Switcher blur overlay) and iPadOS menu bar commands (including `Filter Lines…` `⌘⇧F`).
   - `Views/ScratchEditorView.swift` + `Views/Editor/{VisibleProjection, EditorTextTransforms, EditorPasteAndDropHandler, EditorOverlayManager, EditorStyler}.swift` — Modular TextKit 2 shell + 5 focused subsystems: `\n`-strict `O(log L)` unified Org+Markdown projection with `touchedFoldedHeadings`/`enclosingFoldedHeadings`; overflow-safe list/blockquote/smart-pair/smart-backspace/Tab-math/`⌥↑`/`⌥↓` line-move transforms and `CompactUndoDeltaBox`; unified paste/drop staging with optional tracking-link stripping, Live Text camera scan (`captureTextFromCamera`), daily divider on first edit, and dynamic Emacs-style `;;` empty-buffer placeholder; viewport-culled pooled overlays with wrapped-line collision guards; incremental dirty-range/viewport styling with strict URL scheme allowlist, toggleable 300ms debounced off-main-thread `NSDataDetector`, and unified `editMenu` (`Transform ▸`, `Copy Block`/`Copy & Clear Block`, `Copy as Rich Text`, `Add to Calendar…`).
   - `Views/{ScratchbufRootView, KeyboardAccessoryBar, SettingsSheet, OccurFilterSheet, ArrangeLinesSheet, CalendarHandoffSheet, ArchivesSheet, DocumentScannerView}.swift` & `Design/{ScratchbufTheme, ScratchbufPreferences, HapticsEngine}.swift` — 5-section `*scratch* ▾` menu, 6-section `Settings` with 4-subsection `Editor & Tools` drill-down (`Standard` / `Custom` / `Raw Text` preset) and inline biometric verification, `OccurFilterSheet` (`Filter Lines`), `ArrangeLinesSheet` drag reorder, `HeadingJumperSheet` swipe-to-archive, write-only `CalendarEventEditSheet`, searchable Archives, and async downscaled PDF scanning.

3. **Extensions (`ScratchbufWidgets`, `ScratchbufShareExtension`) & App Intents:**
   - Share `ScratchbufSharedTypes.swift` and App Group (`group.com.theesfeld.scratchbuf`) + Keychain fallback entitlements.
   - Extension-safe `ScratchbufIntents.swift` (`AppendToScratchIntent`, `ReadScratchIntent`, `ToggleScratchCheckboxIntent`) and App-only `ScratchbufAppIntents.swift` (`SearchScratchIntent`, `EvaluateMathIntent`, `OpenScratchIntent`, `ArchiveAndClearScratchIntent`).
   - Share Extension extracts text, URLs, Safari `propertyList`, RTF, HTML, images, PDFs, and generic files into `ipc/staged_attachments/` with bounded streaming I/O and zero double-appends.

## 2. Verified Bounds & Limits
- `MAX_BUFFER_BYTES = 1_048_576` (1 MiB, enforced at all Swift entry points and before Rust UTF-16 scan)
- `MAX_LINES = 20_000`
- `MAX_AST_DEPTH = 32`
- `MAX_GHOSTS = 2_000`
- `MAX_SPANS = 50_000`
- `MAX_ORG_HEADINGS = 5_000` (levels `1...12`)
- `MAX_CHECKBOXES = 5_000`
- `MAX_ARCHIVES = 50` (split `archives_index.json` + `archives/<id>.txt`)
- `MAX_ATTACHMENT_BYTES = 52_428_800` (50 MiB), `MAX_ATTACHMENT_FILENAME_BYTES = 128`
- `MAX_PENDING_APPENDS = 64`, `MAX_PENDING_ATTACHMENTS = 32`
- Snapshot tail cap `<= 24` lines (`<= 32 KiB`); `checkboxLineHash` truncated to `256` UTF-8 bytes after `\r` stripping.
