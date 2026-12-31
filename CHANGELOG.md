# Changelog

All notable changes to `scratchbuf-ios` are documented here.  
Format: [Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/) · [SemVer 2.0.0](https://semver.org/).

## [2.2.0] - 2026-12-31

### Added
- **Hybrid Post-Quantum Encryption (`X25519 + FIPS 203 ML-KEM-1024`, CNSA 2.0 / NIST Category 5):**
  - Integrated pure-Rust `#![forbid(unsafe_code)]` RustCrypto `ml-kem 0.3.8` (`ML-KEM-1024`) with `BLAKE2b-512` hybrid combiners across BOTH pairing (`PAIR_PQ_EK` / `PAIR_PQ_CT` bound into `session_psk` and constant-time `PAIR_CONFIRM`) and every `IKpsk2` sync session (`PQ_KEM_EK` / `PQ_KEM_CT` at `seq = 0` ratcheting Noise transport keys via `TransportState::rekey_manually` with strict anti-downgrade gates).
- **Zero-QR Seamless Nearby Pairing (RFC 9382 `SPAKE2` 6-Digit PIN + Bonjour Auto-Discovery):**
  - Added pure-Rust `#![forbid(unsafe_code)]` RFC 9382 `edwards25519` SPAKE2 with bias-free CSPRNG 6-digit PINs, strict 3-strike lockout, and single-use consumption strictly after `XXpsk3` msg 3.
  - Redesigned `PeerSyncView` around live Bonjour **`Nearby`** discovery (`bliss · Ready to pair [Pair]`), auto-submitting 6-digit PIN sheet, in-place progress transitions (`Connecting → Securing (ML-KEM-1024) → Syncing → ✓ Paired & synced`), One-Scan zero-tap Camera QR fallback (tucked under **Remote or Manual Pairing…**), deterministic 6-word **Safety Words** in Peer Details, and collapsed **Advanced** settings.
- **SMR-2 Multi-Device Deterministic Merge Engine (`Core/scratchbuf-sync`):**
  - Added canonical Hybrid Logical Clock (`HLC`) recency priority, strictly symmetric LCA selection, EOF missing-newline normalization, fence-aware paragraph clump-record merging (lossless concurrent EOF/BOF appends and clean first-pair dual-content union with zero scary conflicts), blank-vs-nonblank fast-forward protection, hunk-partial same-line conflict resolution preserving all disjoint edits, and 2-step mid-sync CAS reconciliation.

### Fixed
- **Sync & Wire Interop:** Fixed iOS responder mutating buffer/VV before sending `SYNC_BUFFER`, Bonjour `extractHostString` `%en0`/`%awdl0` rejection (`inet_ntop` from `addr.rawValue`), silent overwrite on first sync when `localVV == {}`, `SYNC_BUFFER` 2 MiB JSON cap parity with Linux, `sendAttachments` stream desync, CoW-safe secret zeroization, `TCPFramedChannel` timeouts/cancellation/tracking, `L2CAPStreamFramedChannel` `StreamDelegate` pump rescheduling, BLE multi-peer & reconnect leaks, post-`HELLO` `activeSyncSessions` anti-replay preemption, and mDNS `name=` control-character sanitization.
- **Lifecycle, Camera & Editor:** Stopped transient `.inactive` permission alerts from killing active pairing when Biometric Lock is off; fixed `LocalPairingQRSheet` 120s expiry spinner; added `AVCaptureDevice.RotationCoordinator` and invalid-QR throttling to `QRScannerSheet`; split `pushLinkedFile` vs `notifyPeerSync` so iCloud pulls, widget toggles, and Peer Sync stay bidirectionally consistent without echo loops; fixed IME/dictation commit clobbering external sync updates; eliminated per-keystroke `@MainActor` disk writes and `base_store` thrashing.

## [2.1.0] - 2026-12-30

### Added
- **Zero-Server End-to-End Encrypted Peer Sync (`Core/scratchbuf-sync` + `ScratchbufSync.xcframework`):**
  - **Shared Pure-Rust Protocol Engine (`#![forbid(unsafe_code)]`):** Compiles `ScratchbufSync.xcframework` alongside `ScratchbufCore.xcframework` providing `Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s` QR pairing with 6-word Short Authentication String (SAS) confirmation, `Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s` sync sessions with synchronized 16 MiB / 4,096-frame `REKEY`, content-addressed attachment validation, private-IP mDNS allowlisting, and deterministic symmetric 3-way `diff3` buffer merging with zero-loss conflict archiving.
  - **3 Zero-Server Transports (All Opt-In, Master Toggle Default OFF):**
    - **LAN Auto-Discovery (mDNS / Bonjour):** `Network.framework` `NWListener` + `NWBrowser` advertising `_scratchbuf._tcp.` with minimal TXT records (`v=1`, `id=<peer_id>` — zero buffer previews), strict private-IP filtering, and simultaneous-dial tie-breaking.
    - **Direct Remote Endpoints:** Manual per-peer `host:port` endpoints (Tailscale `100.x.y.z:port`, WireGuard, IPv6 `[...]:port`) dialed over TCP on `Sync Now`, foreground activation, and debounced edits.
    - **Opt-In Bluetooth LE L2CAP CoC Proximity Sync (Default OFF):** Lazy `CoreBluetooth` initialization (never prompts for Bluetooth permission while off) publishing and connecting L2CAP Credit-Based Channels over service `73637261-7463-6862-7566-73796e630001` / PSM characteristic `73637261-7463-6862-7566-73796e630002` carrying identical Noise-encrypted `SSY1` framing.
  - **Biometric Lock & Keychain Hardening:** Stores device static private keys and per-peer `session_psk` strictly in device-local Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never backed up to iCloud Keychain, ephemeral `qr_psk` never persisted) and tears down all listeners, connections, BLE radios, and in-memory keys immediately on Biometric Lock or background entry.
  - **Peer Sync Settings & QR Pairing UI (`PeerSyncView`, `QRScannerSheet`):** Accessible from Settings → *iCloud / Files Sync & Storage* → **Peer Sync (LAN / P2P)** with both QR scanner (initiator, with manual pairing URI paste fallback) and crisp black-on-white `Canvas` QR display (responder), mandatory 6-word SAS confirmation UI, remote endpoint management, and unpair revocation.
  - **Swift Testing Suite (`ScratchbufPeerSyncTests`):** Exercises the compiled `ScratchbufSync.xcframework` end-to-end across keygen, URI/QR round-trips, `XXpsk3` pairing + SAS + `session_psk` derivation, `IKpsk2` transport + `REKEY`, deterministic 3-way clean/conflict merges, security filters, and Biometric Lock teardown.

## [2.0.0] - 2026-12-21

### Added
- **10 Settings-Toggled Daily-Driver & Privacy Features (`Editor & Tools`, `Privacy & Device`, `System Integrations`):**
  - **Selection Text Transforms (`Transform ▸`):** 13 deterministic selection transforms (`Sort A → Z`, `Sort Z → A`, `Deduplicate Lines`, `Unwrap / Join Lines`, `Remove Blank Lines`, `UPPERCASE`, `lowercase`, `Title Case`, toggle `- ` bullet / `- [ ] ` checkbox / `> ` quote prefixes, and conditional `Pretty-Print JSON` / `Minify JSON`) with single-step Undo.
  - **Block & Section Actions:** Cursor-scoped `Copy Block` and `Copy & Clear Block` in the collapsed-cursor edit menu, plus trailing `Archive` swipe action on `HeadingJumperSheet` sections with Undo.
  - **Filter Lines (`Occur`, `⌘⇧F`):** Optional `OccurFilterSheet` with live substring search, `Open [ ]` / `URLs` / `Math` chips, one-tap `Copy Matches`, and unfold-aware jump-to-line.
  - **Arrange Lines & Sweep Tasks:** Optional `ArrangeLinesSheet` drag-to-reorder modal with stale-revision & CRLF protection and interactive-dismiss guard, hardware keyboard `⌥↑`/`⌥↓` line moves, and `Clear Completed Tasks` with auto-archive and Undo.
  - **Copy as Rich Text:** Optional `Copy as Rich Text` in `*scratch* ▾` and the text-selection menu exporting formatted Markdown/Org as RTF, HTML, and plain text for Mail or Slack.
  - **Clean Tracking Links on Paste:** Optional URL cleaner stripping `utm_*`, `fbclid`, `gclid`, `si`, `igsh`, and related tracking query parameters (including labeled Org `[[url][label]]` links and IPv6 hosts) while preserving functional params, fragments, and trailing punctuation.
  - **Daily Date Divider:** Optional automatic Gregorian ISO dated heading (`## YYYY-MM-DD`, `* YYYY-MM-DD`, or `--- YYYY-MM-DD ---`) inserted on the first edit or capture of a new day with caret-safe Undo.
  - **Prepend Captures to Top:** Optional top-of-buffer placement for Share Sheet, Siri, attachment drains, and `Paste & Prepend` captures (inserting cleanly below today's daily date divider when both are enabled).
  - **Camera Text Scan (`Live Text`):** Out-of-process Apple Live Text capture (`Attach → Scan Text…`) toggled in `System Integrations` with reactive windowed capability monitoring.
  - **Biometric / Passcode Lock & Keep Screen Awake:** Opt-in Face ID / Touch ID / Passcode lock (`LocalAuthentication` verification on enable) with window-level App Switcher blur over presented sheets/QuickLook, Home/Lock Screen widget redaction (`isPrivacyLocked`), `full_buffer.txt` mirror redaction + AppIntent privacy gating, and CoreSpotlight pause, paired with an active-unlocked `Keep Screen Awake` toggle.
- **Comprehensive Unit Tests:** Expanded Rust suite to 44 tests (`make sanitize` & `cargo clippy --all-targets -- -D warnings` clean) and added `ScratchbufTextUtilitiesTests.swift` + Privacy Lock / IPC / attachment regression tests in `ScratchbufStoreTests.swift`.

### Changed
- **Reorganized `*scratch* ▾` Menu & `Settings`:** Streamlined `*scratch* ▾` into 5 clearly delineated action sections and consolidated `Settings` into 6 mutually exclusive sections (`Writing & Formatting`, `Appearance`, `iCloud / Files Sync & Storage`, `Privacy & Device`, `System Integrations`, `About`) with `Editor & Tools` organized into 4 subsections.
- **iOS 27 / SDK 27 HIG & Accessibility Polish (Phase 1):** Upgraded `KeyboardAccessoryBar` to native `UIGlassEffect(style: .regular)` with matte-mode pill strokes and 44pt+ `UIPasteControl`, modernized `ArchiveDetailView` `.bottomBar` to `ToolbarSpacer` + `.buttonStyle(.glassProminent)`, enforced WCAG 2.2 AA contrast across dark-mode prominent buttons, `AccentColor.colorset` Light/Dark/HC variants, Daylight rules, and `PrivacyWindowShield`, added AX1–AX5 Dynamic Type layouts across all sheets/widgets/overlays, enforced 24pt+ interactive widget checkbox targets, and closed all VoiceOver label gaps.
- **100% SDK 27 & App Store Connect Compliance (Phase 2):** Updated `NSCameraUsageDescription` for both Scan Document & Scan Text, added `CFBundleTypeRole` & iOS 26 `UTImportedTypeDeclarations` for `net.daringfireball.markdown`, declared extension `PrivacyInfo.xcprivacy` `FileTimestamp` (`C617.1`), updated `PRIVACY.md`, stamped `IPHONEOS_DEPLOYMENT_TARGET=26.0` in `build-xcframework.sh`, hardened CI simulator pre-boot/timeouts and TestFlight fail-fast extension checks.

### Performance & Fixed
- **Quantifiable Rust Core Optimizations (Phase 3):** Direct-to-buffer `SBW1` wire encoding (-30% encode time, -20% to -31% heap allocation churn), reused `ParenIndex` across Markdown lines, fused single-pass `split_lines_and_stats` with per-line ASCII fast path (-7% to -16% end-to-end runtime), and deferred URL scheme checks in math evaluation (-49% on 1 MB prose).
- **Zero-Defect Convergence Fixes:** Zero-allocation UTF-8 `countCompletedTasks` gated on toggle, `O(L + S)` Occur link scan, VoiceOver 9s error toast duration inside `ScratchbufStore.showToast`, cancellation-safe `externalActor`-serialized QuickLook `ql-preview/` cache cleanup, ISO date subtraction in variable assignments (`diff = 2026-12-31 - 2026-12-21=`), non-finite `sum=`/`avg=` guards, committed scientific-notation round-trips, labeled vertical agg resets, fold-aware `Copy Block`, stale `detectorCache` & `ArrangeLinesSheet` guards, and 21 Track A deep-audit fixes.

## [1.2.2] - 2026-12-21

### Changed
- **Zero-Asterisk Emacs `;;` App Icons & System Symbols:** Replaced asterisk-styled app icons with crisp Emacs `;;` Light, Dark, and Tinted icons and updated Control Center, Lock Screen widget, and App Shortcuts symbols to `"doc.plaintext"`.
- **Skip Redundant 1 MB `scratch.txt` Rewrites & Duplicate Post-IPC Saves:** Tracked `lastSavedBufferRevision` on `IPCPublishState` (initialized to `1` when `loadBuffer()` reads an existing non-quarantined file, `0` otherwise) so idle or already-flushed background persists skip rewriting `scratch.txt`, and canceled pending debounced `saveTask` timers inside `enqueueBackgroundLocalPersist` so `applyDrainedAppends` never triggers a duplicate flush 250ms later.
- **Off-`@MainActor` Share Extension Staging:** Routed `UTType.fileURL` items past step 4 (`UTType.url`) into background `stageFileProvider` (step 8) and dispatched `stageFileFromDisk` / `stageRawData` via `Task.detached(priority: .userInitiated)` so staging up to 50 MB files never blocks the Share Sheet main thread.

### Fixed
- **16 KB–32 KB Incremental-Styling Dead Zone & Boundary Chunk Coverage (`EditorStyler`):** Lowered `ensureStyledForViewport` threshold to `totalLen > fullPassThreshold` (`16 KB`), invalidated `styledChunks` from `dirtyLines.location / chunkUTF16Size` onward on incremental edits, and restricted `markChunksStyled(for:totalLen:)` to chunks completely covered by the styled range so scrolling always styles every revealed boundary chunk.
- **Ghost Pill Long-Press Stale Revision (`EditorOverlayManager`):** Captured `[weak self, weak pill]` in `makeGhostContextMenu` and forwarded live `pill.ghostRevision` instead of a stale by-value revision so long-press `Commit Result` succeeds even after edits elsewhere in the buffer.
- **Home/Lock Screen Widget Reloads After Debounced Edits & Theme Changes (`ScratchbufStore`):** Added `widgetReloadPending` to `IPCPublishState` (set on every `saveSnapshot` write and consumed on `reloadWidgets: true`) so `.never`-policy widgets always refresh on backgrounding after edits or theme/OLED changes while preserving zero reloads on idle open→background.

## [1.2.1] - 2026-12-21

### Changed
- **Rust Core Performance (`opt-level = 3`, `O(1)` Math Accumulator & ASCII Fast-Path):** Switched release optimization from `"z"` to `3` (~2.2× faster analysis, ~6.3× faster `SBW1` wire encode), replaced `EvalState.records` with an `O(1)` running vertical accumulator for `sum=`/`total=`/`avg=`, added ASCII fast-paths and prefix-before-boundary checks in inline scanners, and eliminated transient heap churn in prose and unit conversion paths.
- **120Hz Editor & Off-`@MainActor` Store/IPC Overhaul:** Eliminated pre-debounce full-buffer scans in `NSDataDetector`, gated VoiceOver line-index lookups, enabled incremental dirty-range styling for folded headings, removed redundant full-buffer `tv.text` copies and `applyAll` rebuilds, cached resolved editor/overlay fonts, upgraded fold reconciliation/lookups to `O(H+F)` with `@ObservationIgnored` `foldState` + structural `foldRevision`, and moved `SHA-256`, IPC mirror/snapshot publishing, and `NSFileCoordinator` IPC queue reads/deletes off `@MainActor`.
- **Xcode 27 / iOS 27 SDK Compliance (`IPHONEOS_DEPLOYMENT_TARGET = 26.0`):** Updated `project.yml` to `xcodeVersion: "27.0"` and `screenshots.yml` to prefer `iOS-27` simulators while preserving full iOS 26.0 / iPadOS 26.0 backward compatibility.

### Fixed
- **iPadOS 27 Trailing Sheet Placement:** Passed parent `@Environment(\.horizontalSizeClass)` into `ScratchbufTrailingSheetModifier` so side-docked trailing sheets reliably activate on iPadOS 27 despite inner `.sheet` `.compact` overrides.
- **iOS 27 Deprecated API Migrations:** Migrated `UITextViewDelegate` hooks to iOS 26.0+ multi-range `shouldChangeTextInRanges` / `editMenuForTextInRanges` and replaced deprecated `FileDocument` + singular `.fileExporter` with `Transferable` `ScratchbufExportDocument` and plural `contentTypes:`.
- **Pathological Org `=` Scan & Launch/Autosave Churn:** Fixed the `O(L^2)` Org `=` verbatim/math collision scan, eliminated spurious 250ms autosave SwiftUI invalidations, deduplicated launch `resolveBookmarkAsync` calls, Quick Capture checks, and stale temp-file sweeps, and fast-pathed `syncedOrgProgressCookiesText` with a static regex.

## [1.2.0] - 2026-12-21

### Added
- **Zero-Dependency Packed Binary Rust FFI (`SBW1`):** Replaced JSON serialization across the Rust/Swift boundary with a versioned binary wire format (`scratchbuf_analyze_bin` / `scratchbuf_free_buffer`) and removed `serde`/`serde_json` completely from `Core/scratchbuf-core`.
- **App Group + Darwin Notification IPC & Share Extension Attachments:** Upgraded cross-process IPC to App Group (`group.com.theesfeld.scratchbuf`) per-UUID coordinated files with Darwin notifications and Keychain fallback; Share Sheet now stages photos, PDFs, and files for immediate drain into `attachments/` with mode-aware plain-text links.
- **Unified Markdown & Org-Mode Heading Folding + Jumper:** Added `#` Markdown heading folding alongside `*` Org-Mode headings with lazy `foldedSummary` badges, unified `Collapse All` / `Expand All`, and a quick heading jumper.
- **Daily-Driver Editor Comforts:** Non-intrusive checkbox taps (no caret jump or keyboard popup) with automatic Org `[done/total]` / `[pct%]` progress cookie syncing, selection-wrap smart pairs (`*`, `_`, `` ` ``, `~`, `[`, `(`, `"`), smart backspace for list/quote/indent prefixes, Markdown `> ` blockquote auto-continue/exit, `Tab` after `=` in-place math stamping, and bottom overscroll padding.
- **Granular `Editor Behavior` Toggles, Raw Plain Text Preset & Dynamic Emacs `;;` Placeholder:** Added Settings `Editor Behavior` drill-down (`Smart Typing`, `Detect Links, Phones & Addresses`, `Heading Folding`, `Autocorrect`, `Keyboard Toolbar`) with one-tap `Switch to Raw Plain Text` / `Restore Writing Defaults` presets (`Standard` / `Custom` / `Raw Text` summary) and a live 2-line Emacs-style `;;` empty-buffer placeholder reflecting active capabilities.
- **Opt-In One-Way Calendar Handoff (`EKEventEditViewController`):** Added a default-OFF `Calendar Handoff` toggle in Settings (`System & Privacy`) that appends `Add to Calendar…` to the text-selection edit menu with lazy on-tap natural date & Org `<YYYY-MM-DD>` parsing and Apple's out-of-process Calendar sheet (write-only; never reads calendars).
- **Live Sync, Archives & Quick Capture Polish:** Live `NSFilePresenter` auto-pull for linked Files/iCloud Drive sync targets, last-synced relative timestamp in Settings, manual `+` archive snapshots, `.searchable` and `Append to *scratch*` in Archives, `Insert Timestamp` (`⌘⇧D`), `Copy All`, `Paste & Append` Home Screen Quick Action, and a CoreSpotlight indexing opt-out toggle.
- **Power App Intents & Shortcuts:** Split app-only and extension-safe intents adding `SearchScratchIntent`, `EvaluateMathIntent`, `OpenScratchIntent`, and `ArchiveAndClearScratchIntent` alongside `AppendToScratchIntent` and `ReadScratchIntent`.
- **Hex/Bin/Oct, Civil Date Math & Checkbox Rollups:** Added `0xff`/`0b`/`0o` literals and `to hex`/`bin`/`oct` conversions, Howard Hinnant civil date arithmetic (`2026-12-31 - 2026-12-21=`, `2026-12-21 + 14d=`), `Duration` `ans` chaining, and subtree checkbox rollup counts (`doneBoxes`/`totalBoxes`).

### Changed
- **Modular TextKit 2 Editor & Performance Overhaul:** Split `ScratchEditorView.swift` into a `<600 LOC` shell plus 5 focused `Editor/` modules (`VisibleProjection`, `EditorTextTransforms`, `EditorPasteAndDropHandler`, `EditorOverlayManager`, `EditorStyler`) with incremental dirty-range/viewport styling, compact range-delta undo (`CompactUndoDeltaBox`), and 300ms debounced off-main-thread `NSDataDetector`.
- **Split Lazy Archives & Off-MainActor Persistence:** Replaced monolithic `archives.json` with lightweight `archives_index.json` + lazy `archives/<id>.txt` body files (auto-migrated once), moved local writes onto `ScratchbufFileActor` with `.completeFileProtectionUntilFirstUserAuthentication`, quarantined corrupt `scratch.txt`/`archives_index.json` files safely, and switched CoreSpotlight to recency-first bottom-up chunking with depth-1 coalescing.
- **Streamlined Chrome & Visual Polish:** Eliminated per-keystroke SwiftUI root invalidation via cheap edge properties, trimmed `*scratch* ▾` menu clutter, added a diagonal light/dark split swatch for the `Auto` theme, and compressed multi-page VisionKit PDF scans asynchronously without freezing the camera.

### Fixed
- **P0 Crashes, Security & Data-Integrity Regressions:** Multi-byte whitespace (`NBSP`/`U+3000`) before Org `:tags:`, `Int.max` ordered-list Return crash, `O(L)` linear unclosed-delimiter parsing, consistent 1 MiB cap rejection across all entry points, `>256B` & CRLF widget checkbox double-toggle parity, symlink rejection in `isContained`, `removingAttachmentLinks` external URL preservation without dangling `file:` prefixes, and cold-launch bootstrap/Quick Action deduplication.
- **P1 Correctness, Security & Accessibility:** Strict URL scheme allowlist (`http`, `https`, `mailto`, `tel`, `scratchbuf-attachment` — rejecting `javascript:`, `data:`, `shortcuts://`, `scratchbuf://`, `file://`), stamped `sum = 63` aggregation barrier, `100m^2`/`100ft2` area conversions, `119.999s` duration carry (never `"1m 60s"`), `Support = 555-123-4567` phone-match guard, heading bold/italic/code font-trait merging, `.sfMono` `codeUIFont`, `fontSize` in-memory clamping (`12–28 pt`), sync `.error` retry recovery & concurrent local edit conflict protection, WCAG AA dark-mode `Restore` button contrast, and VoiceOver/Dynamic Type improvements.

## [1.1.1] - 2026-12-21

### Added
- **iPadOS Menu Bar Commands (`.commands`):** Added native SwiftUI menu bar commands (`Settings…` `⌘,`, `Archive Snapshots…` `⌘⇧A`, `Export File…` `⌘⇧E`, `Find in Buffer…` `⌘F`, `Jump to Bottom` `⌘↓`, conditional Org-Mode `Collapse All` / `Expand All`, and destructive `Clear Buffer` `⌘⇧⌫`) tailored for iPadOS 27's permanent menu bar while working cleanly on iPadOS 26 with zero duplicate keyboard shortcut conflicts.
- **Side-Docked iPad Sheets (`presentationPlacement(.trailing)`):** Docked `SettingsSheet` and `ArchivesSheet` to the trailing edge on iPadOS 27+ with interactive background access (`presentationBackgroundInteraction(.enabled)`), guarded with `#available(iOS 27, *)` so iOS 26 keeps its standard modal sheet presentation.
- **Tall 4×6 Portrait Widget (`WidgetFamily.systemExtraLargePortrait`):** Added iOS 27 `systemExtraLargePortrait` support to `ScratchbufPreviewWidget` displaying up to 18 lines with comfortable vertical spacing and live interactive Markdown/Org checkboxes (guarded with `#available(iOS 27, *)` for full iOS 26 backward compatibility).

### Changed
- **Xcode 27 / iOS 27 SDK Compliance (`ITMS-90725`):** Built with Xcode 27 and the iOS 27 SDK while preserving `IPHONEOS_DEPLOYMENT_TARGET = 26.0` for full iOS 26 / iPadOS 26 backward compatibility.

### Fixed
- **App Store Connect Document Declaration (`ITMS-90737`):** Set `LSSupportsOpeningDocumentsInPlace = false` in `ScratchbufApp/Info.plist` to match `*scratch*`'s copy-on-import buffer architecture.

## [1.1.0] - 2026-12-21

### Added
- **Expanded Pure-Rust Inline `=` Math Engine:**
  - Currency arithmetic and variable bindings (`$`, `€`, `£`, `¥`), magnitude suffixes (`k`, `M`, `B`), Unicode operators (`×`, `÷`, `−`), implicit multiplication (`2(3+4)=`), and functions (`sqrt`, `round`, `abs`).
  - Single-line assign-and-evaluate (`total = 45 + 18=`) with `math_assignment` spans, `ans`/`prev` result chaining (across both live and committed results), and vertical contiguous-block `sum=` / `total=` / `avg=` with shared currency preservation.
  - Compound duration arithmetic (`1h 30m + 45m=` → `2h 15m`), 1024-based data units (`B`–`TB`), cooking units (`tsp`, `tbsp`, `cup`, `fl oz`, `mL`, `L`), and attached units (`60mph to km/h=`, `72F to C=`).
- **Rich Markdown & Org-Mode Spans (`32` Pinned `SpanKind` Cases):**
  - Markdown `[label](url)` and balanced bare URLs with `target_url`, `~~strike~~`, `---` horizontal rules, list bullet dimming, nested `*a **b** c*`, top-level `* [ ]` checkboxes, multi-backtick inline code, and fence-length matching.
  - Org-Mode inline `*bold*`, `/italic/`, `~code~`, `=verbatim=`, `+strike+`, `[[url][desc]]` links with `target_url`, `[#A]`–`[#C]` priorities, `:tags:`, `<YYYY-MM-DD>` / `SCHEDULED:` / `DEADLINE:` timestamps, `[-]` partial checkboxes, `[1/3]` / `[50%]` progress cookies, `#+BEGIN_*`..`#+END_*` blocks, `:PROPERTIES:` drawers, and 12-star heading depth.
- **Length-Delimited FFI (`scratchbuf_analyze_utf8`):** Zero-copy Swift decoding and embedded `\0` safety while retaining `scratchbuf_analyze_json` for compatibility.
- **Plain-Text Photo, PDF & File Attachments + Optional Folder Sync:**
  - Attach photos, videos, PDFs, or any file via paste, drag-and-drop, or zero-permission `Attach Photo…` / `Attach File…` in `*scratch* ▾` — inserts clean mode-aware plain-text links (`[label](attachments/<file>)`, `[[file:attachments/<file>][label]]`, or `attachments/<file>`).
  - Tap any attachment link for native QuickLook modal preview (staged read-only in cache and cleaned on dismiss); long-press for `Preview`, `Share / Save…` (`UIActivityViewController`), `Copy Link`, or `Delete File…` with confirmation, plus VoiceOver custom actions.
  - Optional iCloud Drive / Files **Folder Sync** in Settings (syncing both `*scratch*` and `attachments/` with automatic attachment migration, while keeping single-file sync and local-only defaults 100% preserved) and archive-safe `Clean Unused Attachments` cleanup when unreferenced files exist.
- **Daily-Driver Editor UX & Navigation:**
  - Live clickable URLs and phone numbers while editing (`NSAttributedString.Key.link`), list & checkbox auto-continuation on Return, whole-line indent/outdent (`Tab`, `Shift+Tab`, `Cmd+]`, `Cmd+[`), 3-state Org `TODO → DONE → none` cycling, 3-state global Org visibility cycle, ghost pill long-press menu (`Commit Result`, `Copy Result`, `Dismiss`), native Undo preservation, and iPad Split View file drag-and-drop.
  - `Find in Buffer…`, `Jump to Bottom`, single-tap `Share…`, native `PasteButton` in the `*scratch* ▾` menu, and mode-aware default export (`.md`, `.org`, `.txt`).
  - Tail-preview Home/Lock Screen widgets showing latest lines and Share Extension extraction for Safari web pages (`propertyList`), RTF, HTML, and UTF-8 data.
- **Native iOS System Integrations:**
  - **CoreSpotlight Search Indexing:** Indexes logical Markdown/Org headings and paragraphs with exact UTF-16 jump offsets (auto-unfolding matching Org subtrees on tap) and clears the Spotlight domain immediately on `Clear Buffer` so cleared text never lingers in Search.
  - **Interactive Home Screen Widget Checkboxes:** Toggle Markdown and Org checkboxes directly from `systemMedium` and `systemLarge` Home Screen widgets via background `ToggleScratchCheckboxIntent`, with optimistic widget updates and FNV-1a hash-verified FIFO reconciliation on app activation.
  - **VisionKit Document Scanning:** `Scan Document…` in `*scratch* ▾` captures multi-page scans as staged PDFs and inserts mode-aware plain-text attachment links.
  - **Home Screen Quick Actions:** Long-press the app icon for `Jump to Bottom` or `Find in *scratch*` with cold- and warm-launch routing.

### Changed
- **License Migration (`MITNC-1.0`):** Relicensed `scratchbuf-ios` to the MIT + NO CLAUDE License (`MITNC-1.0`, `SPDX-License-Identifier: LicenseRef-MITNC-1.0`, `Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>`) across `LICENSE`, `NOTICE`, `Core/scratchbuf-core/Cargo.toml`, source SPDX headers, in-app Settings/About/Offline License views, and repository documentation.
- **Streamlined Settings & Menu:** Reduced Settings from 15 controls to 6 core controls on one screen (Writing, 5 curated WCAG 2.1 AA/AAA themes with automatic legacy theme/font migration, Pure Black OLED, 3 fonts, `12–28 pt` font size stepper, Haptics, and iCloud/Files Sync), folded About & `MITNC-1.0` License into Settings, and unified Liquid Glass on a single `.regular` surface.
- **Off-MainActor Coordinated Sync & Performance:** Moved all `NSFileCoordinator` reads/writes/bookmarks off `@MainActor`, added atomic `pushIfRemoteUnchanged` conflict archiving, throttled WidgetKit reloads out of the 250ms typing debounce, and upgraded `VisibleProjection` to `\n`-strict splitting with `O(log L)` binary search plus viewport-culled pooled TextKit 2 overlays.

### Fixed
- Bullet-prefixed math (`- 45 + 18=` → `63`), unary exponent precedence (`-2^2=` → `-4`), strict 3-digit comma validation (`1,5 + 2,500=` rejected), adaptive small-unit precision (`1 mm to m=` → `0.001 m`), skipping math inside fenced/Org code blocks, `2*3 + 4*5=` italic false positives, typing at the end of folded Org documents, launch scroll restoration, Share Extension URL double-append, and `#if DEBUG` gating + auto-archiving on `scratchbuf://load`.
- **StandBy Widget Legibility:** Falls back to `.primary`/`.secondary` foreground styles and a clear container background when `showsWidgetContainerBackground` is `false`, keeping light themes like `Daylight Paper` legible in StandBy mode.
- **Org-Mode Writing Tools Fold Shield:** Auto-expands folded Org subtrees in `textViewWritingToolsWillBegin(_:)` before Apple Intelligence Writing Tools rewrites text so hidden subtree lines are never lost.

### Removed
- Dynamic Island Live Activities / `Pin Current Line`, alternate app icons (`AppIconManager`), procedural key acoustics (`SoundEngine`), offline FX currency table and `fpm`/`kt` units, standalone `AboutSheet.swift`, manual `+` snapshot button in `ArchivesSheet` (Archives is strictly an automatic safety net), and redundant preferences (`Ghost Answer Color`, `Thousands Grouping`, `Liquid Glass Finish`, `Line Spacing`, `New York` font, and 4 redundant color themes).

## [1.0.1] - 2026-12-19

### Changed
- **Mutually Exclusive Formatting Modes (`None` / `Markdown` / `Org-Mode`):** Replaced separate Markdown and Org-Mode switches with a single 3-way **Formatting** picker (`None` | `Markdown` [default] | `Org-Mode`) enforced in both Swift preferences and the pure-Rust analysis engine so `*` Org headings never collide with Markdown italics.
- **Literal `*scratch*` Menu Label:** Fixed `"About *scratch*"` in the top `*scratch* ▾` menu to render literal asterisks (`Text(verbatim:)`).

## [1.0.0] - 2026-12-19

### Added
- **Pure-Rust Core (`scratchbuf-core`, `#![forbid(unsafe_code)]` on `engine`):**
  - Prose-safe inline `=` math evaluator (PEMDAS arithmetic, first-class `Percent` type, simple variables, everyday unit conversions) with exact UTF-16 anchor offsets.
  - Deterministic Markdown highlighter & checkbox parser (enabled by default) and Org-mode heading/folding/TODO parser (disabled by default).
- **Native iOS 26 / iPadOS 26 TextKit 2 Editor:**
  - Single immortal, zero-tab `*scratch*` buffer opening straight to your saved cursor & scroll position.
  - Live amber/yellow ghost answers after `=` with tap or `Return` commit.
  - Toggleable Markdown formatting (default ON) and Org-mode folding with 44×44pt gutter cycling and auto-unfold destructive-edit safety (default OFF).
  - First-class plain-text pasting, slim adaptive keyboard accessory bar, and 760pt centered iPadOS editorial layout.
- **Appearance, Persistence & System Surfaces:**
  - 9 WCAG 2.1 AA/AAA color themes, Pure-Black OLED mode, Liquid Glass finishes, selectable fonts (`Intel One Mono`, `SF Mono`, `SF Pro`, `New York`), theme-matched alternate app icons, haptics & procedural key acoustics, and native vector Copyleft mark (`CopyleftSymbol`).
  - Atomic auto-save, Archive Snapshots (up to 50), universal `.org`/`.md`/`.txt` import/export, and optional two-way Files / iCloud Drive plain-text sync with automatic conflict archiving.
  - Home/Lock Screen Widgets, Control Center quick-open, Dynamic Island quick-pin, Share Sheet `"Append to *scratch*"`, and Siri App Shortcuts.
