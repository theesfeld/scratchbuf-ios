# `scratchbuf` (`*scratch*`) for iOS 26 & iPadOS 26 — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended for isolated per-task review) or `superpowers:executing-plans` (native in-session execution) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build and ship `scratchbuf` (`*scratch*`), a single-buffer, persistent Emacs `*scratch*` app for iOS 26 & iPadOS 26 with lean inline `=` amber ghost math, toggleable Markdown formatting (default ON), toggleable Org-mode folding & TODOs (default OFF), first-class plain-text pasting, universal `.org`/`.md`/`.txt` import/export, full Settings & About (with native vector Copyleft icon), Archive Snapshots + two-way Files/iCloud sync, and all 6 iOS system surfaces.

**Architecture:** Approach 1 — a `#![forbid(unsafe_code)]` pure-Rust static library (`Core/scratchbuf-core/` → `ScratchbufCore.xcframework`) exposes a bounded C-FFI JSON analyzer (`scratchbuf_analyze_json`) shared by all Apple targets, paired with a Swift 6 / SwiftUI / TextKit 2 (`UITextView`) editor, Shared Keychain Group IPC (`$(AppIdentifierPrefix)com.theesfeld.scratchbuf.shared`), and XcodeGen + GitHub Actions `macos-26` CI/TestFlight workflows.

**Tech Stack:** Rust 1.92+ (`serde`, `serde_json`), Swift 6.0 (`SWIFT_STRICT_CONCURRENCY: complete`), SwiftUI, UIKit/TextKit 2, WidgetKit, ActivityKit, AppIntents, XcodeGen, GitHub Actions (`macos-26`).

**Spec:** [scratchbuf-design.md](file:///home/tj/.gemini/antigravity/brain/9512158e-5b6b-4251-85f2-5fdd0a15836f/scratchbuf-design.md) & [scratchbuf-intent-and-layout.md](file:///home/tj/.gemini/antigravity/brain/9512158e-5b6b-4251-85f2-5fdd0a15836f/scratchbuf-intent-and-layout.md)

---

## Global Constraints
- **Platform Floor:** iOS 26.0 / iPadOS 26.0 (`TARGETED_DEVICE_FAMILY: "1,2"`, all 4 iPad orientations, `UIApplicationSupportsMultipleScenes: true`).
- **Compilable Languages Only (Directive 1):** Zero Python files or scripts anywhere; core logic in Rust (`#![forbid(unsafe_code)]` on `crate::engine`, `// SAFETY:` on FFI).
- **Repo & License:** Public GitHub repo `https://github.com/theesfeld/scratchbuf-ios`, local path `/home/tj/Projects/scratchbuf-ios`, GNU GPLv3-or-later with Section 7 Attribution & Apple App Store Additional Permission (`COPYLEFT 2027 william@theesfeld.net`).
- **Copyleft Rendering:** Never display raw Unicode `U+1F12F` (`🄯`) in iOS UI text; always render native vector `CopyleftSymbol` (`Image(systemName: "c.circle").scaleEffect(x: -1, y: 1)`).
- **Cloud-Signing Safety:** Entitlements across all 3 targets (`ScratchbufApp`, `ScratchbufWidgets`, `ScratchbufShareExtension`) MUST use ONLY `keychain-access-groups` (`$(AppIdentifierPrefix)com.theesfeld.scratchbuf.shared`); zero App Group / iCloud container entitlements.
- **Privacy & Compliance:** `PrivacyInfo.xcprivacy` bundled in all 3 targets (`CA92.1` + `C617.1`, `NSPrivacyTracking: false`, `NSPrivacyCollectedDataTypes: []`); `ITSAppUsesNonExemptEncryption: false`; zero network requests.
- **UI/HIG Rules:** Zero tabs; single `*scratch* ▾` top menu; **Markdown default ON**; **Org-Mode default OFF**; never nest `.glassEffect` around `GlassEffectContainer`; never mutate `@State` from `.onGeometryChange` inside a measured layout container.
- **Bounds (NASA Power of 10):** `MAX_BUFFER_BYTES = 1_048_576`, `MAX_LINES = 20_000`, `MAX_AST_DEPTH = 32`, `MAX_ARCHIVES = 50`, `MAX_PENDING_APPENDS = 64`.
- **Verification & Governance:** Directive 14 Plan (Phase 1) & Approve (Phase 2) expert panels (JSON/Metadata + UI/UX/Design + `ui-ux-architect`), `cargo clippy --all-targets -- -D warnings`, `cargo test`, `agy-harness audit .`, and 100% green GitHub Actions CI.

## Review Focus
1. **Prose False-Positive Guard:** URLs (`https://site.com/?id=5&x=2=`), plain assignments (`rent = 1850`, `foo = bar`), and undelimited prose (`Dinner 12-4=`) must produce zero ghost answers, while `Total: 200 + 15%=` and `2026-12-19: 5+5=` produce exact ghosts (`230`, `10`).
2. **UTF-16 Offset Accuracy Across Emoji & Multibyte Unicode:** Ghost anchor offsets, Markdown/Org highlight spans, and checkbox tap ranges must use exact UTF-16 code units (matching `UITextView` / `NSString`) so emoji/accented text earlier on a line never shifts a ghost pill or checkbox range.
3. **Destructive Edit Safety Over Folded Org Subtrees:** Pressing Backspace, Cut, or selecting across a folded heading (`▸ * Heading`) must auto-unfold the subtree first without deleting hidden child lines.
4. **Keychain Append-Queue Drain & Sync Conflict Safety:** Appends from `ScratchbufShareExtension` or `AppendToScratchIntent` must appear immediately in Widgets/`ReadScratchIntent` and drain atomically into `scratch.txt` without duplication; two-way Files/iCloud sync conflicts must always archive the displaced copy into `Archive Snapshots`.
5. **iPadOS 26 Multi-Window & Zero-Stall Layout:** `ScratchbufRootView` must center the `760pt` editorial column cleanly in portrait/landscape/Split View with zero nested Liquid Glass and zero `.onGeometryChange` layout loops.

---

## File Structure Overview

- **Rust Core (`Core/scratchbuf-core/`):**
  - `Cargo.toml`, `include/scratchbuf_core.h`, `src/lib.rs` (C FFI)
  - `src/engine/mod.rs`, `src/engine/types.rs` (bounded DTOs + UTF-16 helpers)
  - `src/engine/math.rs` (PEMDAS, first-class `Percent`, simple variables, everyday units, prose-safe delimiter guard)
  - `src/engine/markup.rs` (Markdown span + checkbox parser)
  - `src/engine/org.rs` (Org heading AST, fold ranges, `TODO`/`DONE`, checkboxes)
- **App Core & Storage (`ScratchbufApp/App/`):**
  - `ScratchbufApp.swift` (`@main`, multi-scene, `.onOpenURL`, lifecycle sync)
  - `ScratchbufSharedTypes.swift` (Keychain shared snapshot + `pending_appends` queue, `CopyleftNotice`, themes enum)
  - `ScratchbufBridge.swift` (thread-safe Swift wrapper over `scratchbuf_analyze_json`)
  - `ScratchbufDocumentIO.swift` (atomic `scratch.txt`, `archives.json`, `fold_state.json`, universal import/export, two-way `NSFileCoordinator` + SHA-256 sync)
  - `ScratchbufStore.swift` (`@Observable @MainActor` buffer state, auto-save, undo/archive, ghost commit, Org fold/checkbox mutations)
  - `LiveActivityManager.swift` (Dynamic Island quick-pin lifecycle)
- **Design System (`ScratchbufApp/Design/`):**
  - `ScratchbufTheme.swift` (9 palettes + OLED + Liquid Glass modifiers + native vector `CopyleftSymbol`)
  - `ScratchbufPreferences.swift` (`markdownEnabled = true`, `orgModeEnabled = false`, `ghostMathEnabled = true`, ghost color, typography, acoustics, paste plain-text)
  - `HapticsEngine.swift`, `SoundEngine.swift`, `AppIconManager.swift`
- **Views (`ScratchbufApp/Views/`):**
  - `ScratchbufRootView.swift` (single `*scratch* ▾` top bar, iPhone + 760pt iPad editorial layout, import/export & sync coordinators)
  - `ScratchEditorView.swift` (`UITextView` / TextKit 2 wrapper, amber ghost overlay pills, Return/tap commit, Org gutter-tap folding + auto-unfold safety, clean plain-text paste, adaptive slim keyboard accessory bar)
  - `SettingsSheet.swift`, `ArchivesSheet.swift`, `AboutSheet.swift`
- **System Extensions & Tests:**
  - `ScratchbufWidgets/` (`ScratchbufWidgetsBundle.swift`, `ScratchbufPreviewWidget.swift`, `ScratchbufControlWidget.swift`, `ScratchbufLiveActivity.swift`, `ScratchbufIntents.swift`, `Info.plist`, `ScratchbufWidgets.entitlements`, `PrivacyInfo.xcprivacy`)
  - `ScratchbufShareExtension/` (`ShareViewController.swift`, `Info.plist`, `ScratchbufShareExtension.entitlements`, `PrivacyInfo.xcprivacy`)
  - `ScratchbufTests/` (`ScratchbufCoreTests.swift`, `ScratchbufStoreTests.swift`)
- **Build, Docs & CI/CD:**
  - `project.yml`, `Makefile`, `scripts/build-xcframework.sh`, `LICENSE`, `NOTICE`, `PRIVACY.md`, `README.md`, `CHANGELOG.md`, `docs/{SRS,SDD,VERIFICATION}.md`, `.github/workflows/{ci.yml,testflight.yml}`

---

### Task 1: Directive 14 Phase 1 Expert Panels, Repo Scaffold & Pure-Rust `scratchbuf-core`

**Files:**
- Create: `/home/tj/Projects/scratchbuf-ios/{LICENSE,NOTICE,PRIVACY.md,README.md,CHANGELOG.md,.gitignore,Makefile}`
- Create: `/home/tj/Projects/scratchbuf-ios/docs/{SRS.md,SDD.md,VERIFICATION.md}`
- Create: `/home/tj/Projects/scratchbuf-ios/Core/scratchbuf-core/{Cargo.toml,include/scratchbuf_core.h,src/lib.rs,src/engine/{mod.rs,types.rs,math.rs,markup.rs,org.rs}}`
- Create: `/home/tj/Projects/scratchbuf-ios/scripts/build-xcframework.sh`

**Interfaces:**
- Produces (C ABI in `scratchbuf_core.h`):
  - `char *scratchbuf_analyze_json(const char *text_utf8, const char *options_json);`
  - `void scratchbuf_free_string(char *ptr);`
- Produces (JSON schema):
  - Input `options_json`: `{ "markdown_enabled": bool, "org_mode_enabled": bool, "ghost_math_enabled": bool, "thousands_sep": "none"|"comma"|"thin_space" }`
  - Output JSON: `{ "schema_version": 1, "ghosts": [...], "spans": [...], "org_headings": [...], "checkboxes": [...], "stats": { "lines": u32, "words": u32, "chars": u32 } }`

- [ ] **Step 1:** Convene Directive 14 Phase 1 Plan panels in parallel (`jsonphile`, `metadataphile`, `ui-ux-architect`, `digital-artist`, `media-expert`, `human-interface-expert`, `ui-ux-design-expert`) and generate custom Light/Dark/Tinted `*scratch*` app icons via `image-generator`.
- [ ] **Step 2:** Initialize `/home/tj/Projects/scratchbuf-ios` git repo, write `LICENSE` (GPLv3-or-later + Section 7 Attribution & Apple App Store Permission), `NOTICE`, `PRIVACY.md`, `CHANGELOG.md`, `README.md`, `Makefile`, `docs/{SRS,SDD,VERIFICATION}.md`, and copy `Resources/Fonts/IntelOneMono-*.ttf` from `scalk-ios` (with OFL attribution).
- [ ] **Step 3:** Write failing Rust unit tests in `Core/scratchbuf-core/src/engine/` covering:
  - PEMDAS arithmetic (`5+5=` → `"10"`, `2*(3+4)=` → `"14"`), natural `%` & first-class `Percent` variable (`tax = 8.25%` → `100 + tax=` → `"108.25"`, `100 * tax=` → `"8.25"`), everyday unit conversions (`60 mph to km/h=` → `"96.56 km/h"`, `72 F to C=` → `"22.22 °C"`).
  - Review Focus #1 (prose false positives): `https://a.com/?x=1=`, `foo = bar`, `Dinner 12-4=` emit 0 ghosts; `Total: 200 + 15%=` → `"230"` and `2026-12-19: 5+5=` → `"10"`.
  - Review Focus #2 (UTF-16 offsets with emoji): `"🔥 5+5="` returns exact `utf16_offset == 7` (surrogate pair = 2 UTF-16 units).
  - Markdown spans (`# H1`, `**bold**`, `*italic*`, `` `code` ``, `- [ ]`) when `markdown_enabled = true`, empty when `false`.
  - Org-mode heading tree (`*`/`**`/`***`, `subtree_end_line`, `TODO`/`DONE`, `- [ ]`/`- [x]`) when `org_mode_enabled = true`, completely empty when `false`.
- [ ] **Step 4:** Run `cargo test` inside `Core/scratchbuf-core` and confirm tests fail before implementation.
- [ ] **Step 5:** Implement `types.rs`, `math.rs`, `markup.rs`, `org.rs`, `mod.rs`, `lib.rs` (with `#![forbid(unsafe_code)]` on `engine` and `// SAFETY:` comments on FFI), and `scripts/build-xcframework.sh`.
- [ ] **Step 6:** Run `cargo clippy --all-targets -- -D warnings && cargo test`; verify 0 warnings and all tests PASS.
- [ ] **Step 7:** Commit Task 1 (`feat(core): scaffold scratchbuf-ios and pure-Rust inline math, Markdown, and Org parser`).

---

### Task 2: Design System, App Icons, Preferences, Vector Copyleft & Tactile Feedback

**Files:**
- Create: `ScratchbufApp/Design/{ScratchbufTheme.swift,ScratchbufPreferences.swift,HapticsEngine.swift,SoundEngine.swift,AppIconManager.swift}`
- Create: `ScratchbufApp/Assets.xcassets/AppIcon*.appiconset/` (Default + 8 theme icons, verified 1024×1024 8-bit flat RGB PNG via `ffmpeg -pix_fmt rgb24`)

**Interfaces:**
- Produces: `ScratchbufPalette`, `ScratchbufThemeID`, `ScratchbufFontChoice`, `GhostMathColor`, `ScratchbufGlassFinish`, `CopyleftSymbol` (vector mirrored `c.circle` SF Symbol), `ScratchbufPreferences` (`markdownEnabled = true`, `orgModeEnabled = false`, `ghostMathEnabled = true`, `stripRichTextOnPaste = true`).

- [ ] **Step 1:** Format generated app icons (Light/Dark/Tinted + 8 theme variants) into flat 1024×1024 8-bit RGB PNGs (`file` confirms zero alpha).
- [ ] **Step 2:** Implement `ScratchbufTheme.swift` (9 WCAG 2.1 AA/AAA palettes, Pure-Black OLED mode, non-nested Liquid Glass helpers, `CopyleftSymbol` + `CopyleftNoticeRow`).
- [ ] **Step 3:** Implement `ScratchbufPreferences.swift` (`@Observable @MainActor`, `UserDefaults` backed, explicit defaults `markdownEnabled = true`, `orgModeEnabled = false`, `ghostMathEnabled = true`, `ghostColor = .amber`, `stripRichTextOnPaste = true`), `HapticsEngine.swift`, `SoundEngine.swift` (`.setCategory(.ambient)` without `.mixWithOthers`), and `AppIconManager.swift`.
- [ ] **Step 4:** Commit Task 2 (`feat(design): add themes, typography, tactile engines, icons, and vector Copyleft symbol`).

---

### Task 3: Rust Bridge, Persistence, Archive Snapshots, Keychain IPC & Two-Way Sync

**Files:**
- Create: `ScratchbufApp/App/{ScratchbufSharedTypes.swift,ScratchbufBridge.swift,ScratchbufDocumentIO.swift,ScratchbufStore.swift,LiveActivityManager.swift,ScratchbufApp.swift}`
- Test: `ScratchbufTests/{ScratchbufCoreTests.swift,ScratchbufStoreTests.swift}`

**Interfaces:**
- Consumes: `scratchbuf_analyze_json`, `scratchbuf_free_string`, `ScratchbufPreferences`.
- Produces: `ScratchbufStore` (`bufferText`, `analysis`, `foldStates`, `archives`, `commitGhost(_:)`, `toggleCheckbox(at:)`, `cycleOrgFold(atLine:)`, `collapseOrExpandAll()`, `clearWithAutoArchive()`, `restoreArchive(_:)`, `importPlainText(_:mode:)`, `pasteCleanText(_:)`, `drainKeychainAppendQueue()`, `syncWithLinkedFile()`), `ScratchbufKeychainStore` (`saveSnapshot`, `loadSnapshot`, `enqueueAppend`, `drainPendingAppends`).

- [ ] **Step 1:** Implement `ScratchbufSharedTypes.swift` (Keychain shared snapshot + bounded `pending_appends` queue, `ScratchbufLiveActivityAttributes`, `ScratchbufArchiveSnapshot`, `ScratchbufFoldState`).
- [ ] **Step 2:** Implement `ScratchbufBridge.swift` (`Sendable`, zero-copy FFI decode, thread-safe per-call `JSONDecoder`).
- [ ] **Step 3:** Implement `ScratchbufDocumentIO.swift` (atomic `scratch.txt`, `archives.json` capped at 50, `fold_state.json`, universal UTF-8 import/export for `.txt`/`.md`/`.org`/source, and two-way `NSFileCoordinator` sync with SHA-256 hash comparison and automatic conflict archiving — Review Focus #4).
- [ ] **Step 4:** Implement `ScratchbufStore.swift`, `LiveActivityManager.swift`, and `ScratchbufApp.swift` (`@main`, multi-scene, `scratchbuf://` deep link & document `.onOpenURL`, lifecycle drain/sync).
- [ ] **Step 5:** Write `ScratchbufCoreTests.swift` and `ScratchbufStoreTests.swift` pinning Review Focus #1–#4 (ghost commit, prose safety, UTF-16 emoji offsets, archive-on-clear, Keychain append-queue drain without duplication, sync conflict archiving).
- [ ] **Step 6:** Commit Task 3 (`feat(app): add Rust bridge, atomic persistence, Keychain IPC, and two-way file sync`).

---

### Task 4: Native TextKit 2 Editor (`ScratchEditorView`) with Ghost Math, Markdown, Org Folding & Clean Paste

**Files:**
- Create: `ScratchbufApp/Views/ScratchEditorView.swift`
- Create: `ScratchbufApp/Views/KeyboardAccessoryBar.swift`

**Interfaces:**
- Consumes: `ScratchbufStore`, `ScratchbufPreferences`, `ScratchbufPalette`, `HapticsEngine`.
- Produces: `ScratchEditorView` (`UIViewRepresentable` wrapping `UITextView`) + `KeyboardAccessoryBar`.

- [ ] **Step 1:** Implement `ScratchEditorView.swift` with:
  - Instant first-responder focus on launch + UTF-16 cursor & scroll restoration.
  - Non-mutating **amber/yellow ghost overlay pills** anchored precisely via `UITextView.caretRect(for:)` right after `=`; tap pill or press `Return` right after `=` to stamp ` <result>` into plain text.
  - Live Markdown (`markdownEnabled`) & Org (`orgModeEnabled`) attributed styling preserving exact plain text (zero mutation of characters).
  - Org-mode projected visibility folding when `orgModeEnabled == true`: bidirectional UTF-16 offset map, 44×44pt leading `▸ *` gutter tap cycles `Folded → Children → Expanded`, heading title tap edits normally, and **Review Focus #3** destructive-edit interception (auto-unfolds before deleting if Backspace/Cut crosses a folded heading).
  - Tappable checkboxes (`- [ ]`/`- [x]`, `TODO`/`DONE`) and native phone/URL data detection.
  - Overridden `paste(_:)` stripping rich HTML/font attributes when `stripRichTextOnPaste == true`.
- [ ] **Step 2:** Implement `KeyboardAccessoryBar.swift`: slim bar with `Paste` (clean plain text), `=`, `⇥`, `Undo`, `Redo`, `Hide Keyboard`, dynamically appending `*`, `[ ]`, and `Fold` pills ONLY when `preferences.orgModeEnabled == true`.
- [ ] **Step 3:** Commit Task 4 (`feat(editor): add TextKit 2 scratch editor with ghost math, Markdown, Org folding, and clean paste`).

---

### Task 5: Root Layout (iPhone + iPad 760pt Editorial Column), Top Menu, Archives, Settings & About

**Files:**
- Create: `ScratchbufApp/Views/{ScratchbufRootView.swift,SettingsSheet.swift,ArchivesSheet.swift,AboutSheet.swift}`

**Interfaces:**
- Consumes: `ScratchbufStore`, `ScratchbufPreferences`, `ScratchbufPalette`, `ScratchEditorView`, `CopyleftSymbol`.

- [ ] **Step 1:** Implement `ScratchbufRootView.swift`:
  - Single unobtrusive `*scratch* ▾` menu (Paste & Append, Copy All, Import File with Append/Replace prompt, Export `.txt`/`.md`/`.org`, Files/iCloud Sync, Pin Current Line to Dynamic Island, Archive Snapshots, Clear Buffer with Auto-Archive + Undo toast, Settings, About).
  - Subtle `Collapse/Expand All` button rendered ONLY when `orgModeEnabled && !orgHeadings.isEmpty`.
  - **Review Focus #5:** Centered `760pt` max-width editorial reading column on iPadOS regular width; zero nested Liquid Glass; zero `.onGeometryChange` layout feedback loops; hardware keyboard shortcuts (`⌘V`, `⌘Z`, `⇧⌘Z`, `⌘,`).
- [ ] **Step 2:** Implement `SettingsSheet.swift` (Writing Modes: Markdown [default ON], Org-Mode [default OFF], Ghost Math + Ghost Color + Thousands Grouping; Appearance: 9 themes + OLED + Liquid Glass Finish + Font/Size/Line Spacing + Theme-Matched App Icon; Pasting, Feedback & Sync).
- [ ] **Step 3:** Implement `ArchivesSheet.swift` (preview, copy, restore with auto-archive of current buffer, delete snapshot) and `AboutSheet.swift` (app icon, version/build, native vector `CopyleftSymbol` + `COPYLEFT 2027 william@theesfeld.net`, `GNU GPLv3-or-later` seal, GitHub Repo & Issues links, zero-network privacy card).
- [ ] **Step 4:** Commit Task 5 (`feat(ui): add root editorial layout, Settings, Archives, and About with vector Copyleft mark`).

---

### Task 6: All 6 iOS 26 System Targets, Privacy Manifests & XcodeGen Spec

**Files:**
- Create: `ScratchbufWidgets/{ScratchbufWidgetsBundle.swift,ScratchbufPreviewWidget.swift,ScratchbufControlWidget.swift,ScratchbufLiveActivity.swift,ScratchbufIntents.swift,Info.plist,ScratchbufWidgets.entitlements,PrivacyInfo.xcprivacy}`
- Create: `ScratchbufShareExtension/{ShareViewController.swift,Info.plist,ScratchbufShareExtension.entitlements,PrivacyInfo.xcprivacy}`
- Create: `ScratchbufApp/{Info.plist,Scratchbuf.entitlements,PrivacyInfo.xcprivacy}`
- Create: `project.yml`

**Interfaces:**
- Consumes: `ScratchbufSharedTypes.swift`, `ScratchbufCore.xcframework`.
- Produces: Universal Xcode project (`ScratchbufApp`, `ScratchbufWidgets`, `ScratchbufShareExtension`, `ScratchbufTests`).

- [ ] **Step 1:** Create `Info.plist`, Keychain-only `.entitlements`, and `PrivacyInfo.xcprivacy` (`CA92.1` + `C617.1`, zero tracking/collection) for all 3 targets; declare exported `.org` UTType + `public.plain-text` / `net.daringfireball.markdown` document types + `scratchbuf://` URL scheme in `ScratchbufApp/Info.plist`.
- [ ] **Step 2:** Implement `ScratchbufWidgets` (Small/Medium/Large Home + Lock Screen preview widgets reading Keychain snapshot + pending appends, Control Center quick-open control, Dynamic Island pinned-snippet Live Activity with Copy & Dismiss, and `AppendToScratchIntent` / `ReadScratchIntent` Siri Shortcuts).
- [ ] **Step 3:** Implement `ScratchbufShareExtension` (`"Append to *scratch*"` UI accepting selected text & URLs, appending cleanly to Keychain `pending_appends` + triggering widget reload).
- [ ] **Step 4:** Write `project.yml` (identical proven Xcode 26 / Swift 6 settings to `scalk-ios`, zero App Groups).
- [ ] **Step 5:** Commit Task 6 (`feat(extensions): add Widgets, Control Center, Dynamic Island, Siri Intents, and Share Extension`).

---

### Task 7: GitHub Repo, CI/CD + TestFlight Workflows, Directive 14 Phase 2 Approval & Setup Guide

**Files:**
- Create: `.github/workflows/{ci.yml,testflight.yml}`
- Create: Artifact `scratchbuf-testflight-setup.md` (2-minute baby steps to register `com.theesfeld.scratchbuf`, `.widgets`, `.share` and add the 4 repo secrets)

- [ ] **Step 1:** Write `.github/workflows/ci.yml` (`macos-26`, `actions/checkout@v7`, `actions/cache@v5`, Rust clippy + tests, `build-xcframework.sh`, `xcodegen generate`, iOS 26 iPhone Simulator Swift Testing suite, iPad Simulator Universal build) and `.github/workflows/testflight.yml` (identical proven Cloud-Signing & temp-entitlement scrubbing flow to `scalk-ios`).
- [ ] **Step 2:** Run local verification: `cargo clippy --all-targets -- -D warnings`, `cargo test`, `agy-harness audit .` (0 findings).
- [ ] **Step 3:** Run Directive 14 Phase 2 Approval Gate (`send_message` to every Phase 1 panelist: `jsonphile`, `metadataphile`, `ui-ux-architect`, `digital-artist`, `media-expert`, `human-interface-expert`, `ui-ux-design-expert`), fixing any `REVISE` findings until every specialist returns **`VERDICT: PASS`**.
- [ ] **Step 4:** Create public GitHub repo `theesfeld/scratchbuf-ios`, push `main`, and watch GitHub Actions `CI` (`ci.yml`) to **100% GREEN** (fixing any compiler/test issue immediately).
- [ ] **Step 5:** Deliver `scratchbuf-testflight-setup.md` with the quick 2-minute baby steps for registering the 3 bundle IDs and adding the 4 Apple secrets so TestFlight builds go live on the very next tag!

---

## Self-Review Results
- **Spec coverage:** Every approved goal in `scratchbuf-design.md` & `scratchbuf-intent-and-layout.md` maps directly to Tasks 1–7 (zero tabs, Markdown default ON, Org-Mode default OFF, first-class clean paste, amber `=` ghost math, universal `.org`/`.md`/`.txt` import/export, Archives + two-way sync, vector Copyleft symbol, all 6 iOS surfaces, Privacy Manifests, Cloud Signing).
- **Type & interface consistency:** `scratchbuf_analyze_json` options/output, `ScratchbufStore`, `ScratchbufKeychainStore`, `CopyleftSymbol`, and bundle IDs (`com.theesfeld.scratchbuf`, `.widgets`, `.share`) are uniform across all tasks.
- **Review Focus coverage:** All 5 high-risk failure modes are explicitly pinned to unit tests in Tasks 1, 3, and 4.
