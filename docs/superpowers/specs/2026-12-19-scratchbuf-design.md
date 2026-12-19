# `scratchbuf` (`*scratch*`) for iOS 26 & iPadOS 26 — Design Document

**Status:** Pending Approval  
**Repository:** `https://github.com/theesfeld/scratchbuf-ios` (Public, GNU GPLv3-or-later)  
**Bundle Identifier:** `com.theesfeld.scratchbuf` (App), `.widgets`, `.share`  
**Notice:** (ɔ) COPYLEFT 2027 `william@theesfeld.net` *(with GPLv3 Section 7 Apple App Store Additional Permission; rendered in-app via native vector `CopyleftSymbol` — horizontally mirrored SF Symbol `c.circle` — so it never renders as a missing-glyph tofu box `□`)*

---

## 1. Intent & The Why

Most mobile notes apps force ceremony before you can type a single thought: pick a folder, tap "New Note", invent a title, manage a pile of half-empty untitled notes. Meanwhile, power users who love Emacs's `*scratch*` buffer value the exact opposite: **one immortal, zero-friction, always-ready plain-text canvas** that opens straight to your cursor for dumping quick notes, pasting links/snippets, doing quick inline arithmetic (`5+5=`), and optionally folding longer notes with Org-mode headings.

`scratchbuf` brings that exact Emacs `*scratch*` experience natively to iOS 26 and iPadOS 26 — keeping the interface dead-simple and uncluttered while delivering flagship polish, themes, fonts, Org-mode folding (toggled in Settings, **default OFF**), and deep Apple system integration.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **One Immortal, Zero-Tab `*scratch*` Buffer:** Opens instantly into editing at your exact last cursor/scroll position. **Zero tabs**, zero folders, zero titles, zero "New Note" prompts. Auto-saves atomically on every keystroke.
- **First-Class Pasting:** Dedicated 1-tap **Paste** button on the slim keyboard accessory bar that automatically pastes clean plain text (stripping messy HTML/font styling from web pages while preserving clean text, links, and line breaks), plus 1-tap Copy All / Append Clipboard from the `*scratch* ▾` menu.
- **Effortless Inline Ghost Math (`5+5=`):** Typing a simple math expression ending in `=` displays a subtle **ghosted amber/yellow answer** inline right after `=` (e.g., `5+5= 10`). Tap the ghost or press `Return` to stamp the answer permanently into your plain text; keep editing the expression and the ghost updates live.
- **Lean Everyday Math Scope:** Arithmetic (`+`, `-`, `*`, `/`, `^`, parentheses, PEMDAS), percentages (`200 + 15%=`, `15% of 80=`), simple named variables (`rent = 1850`, `rent + 200=`), and everyday unit conversions (`60 mph to km/h=`, `72 F to C=`, `5 ft 8 in to cm=`, `12 lb to kg=`, `100 USD to EUR=` offline).
- **Markdown Formatting Toggle (Default ON):** Toggleable in Settings (**default ON**). Applies clean, lightweight plain-text styling inside the live editor — `#` / `##` / `###` headings, `**bold**`, `*italic*`, `` `code` ``, `> blockquotes`, links, dimmed syntax markers, and tappable `- [ ]` / `- [x]` checkboxes — while keeping the buffer 100% real plain text (never a clunky WYSIWYG rich-text blob). Turning it OFF switches to pure unstyled plain text.
- **Org-Mode Master Toggle (Default OFF):** Toggleable as a whole in Settings (**default OFF**). When OFF, zero Org UI, zero Org keyboard pills, zero Org folding. When ON, unlocks `*` / `**` / `***` heading visibility cycling (tap leading `▸ *` gutter to cycle Folded → Children → Expanded), Collapse/Expand All (`Shift-TAB`), interactive `TODO` / `DONE` & `- [ ]` / `- [x]` checkboxes, Org keyboard pills, and Org syntax highlighting (coexisting cleanly with Markdown `#` headings when both are ON).
- **Universal Text Import & Export:** Import and export `.txt`, `.md` / `.markdown`, `.org`, `.log`, `.csv`, `.json`, `.toml`, `.yaml`, and any UTF-8 plain-text/source file (`public.plain-text`, `public.text`, `net.daringfireball.markdown`, `public.source-code`, plus exported `.org` UTType). Importing offers *"Replace (auto-archives current)"* or *"Append to Bottom"* so nothing is ever lost.
- **Full Settings & About Screen:** 9 curated color themes (Auto/System, Tokyo Night, Daylight, Catppuccin, Gruvbox, Nord, Dracula, Solarized Dark/Light) + Pure-Black OLED mode, Liquid Glass Finish (`Clear`/`Frosted`/`Matte`), selectable typography (`Intel One Mono`, `SF Mono`, `SF Pro`, `New York`) + font size + line spacing, customizable ghost-math accent color (amber/yellow default), **Markdown Formatting** toggle (default ON), **Org-Mode** master toggle (default OFF), Archive Snapshots browser, Export/Import, and a full About screen (native vector Copyleft icon, GNU GPLv3-or-later, GitHub repo & Issues links, version, privacy summary).
- **Safe Persistence & Sync:** Atomic keystroke auto-save, automatic **Archive Snapshots** whenever you clear or replace `*scratch*` (or manually snapshot), plus optional security-scoped **Files / iCloud Drive plain-text file sync** (`.txt`, `.md`, or `.org`, readable directly in Emacs/Linux/Mac).
- **All 6 Native iOS 26 Integrations:**
  1. **Slim Keyboard Accessory Bar** (`=`, `⇥`, Paste, Undo/Redo, Hide KB — plus Fold/Checkbox pills only when Org-Mode is ON).
  2. **Share Sheet Extension (`"Append to *scratch*"`)** — send selected text or URLs from Safari, Messages, or any app straight to the bottom of `*scratch*`.
  3. **Home Screen & Lock Screen Widgets** — preview top or pinned lines of `*scratch*` with 1-tap launch straight to your cursor.
  4. **Control Center & Action Button Control** — 1-tap open straight into `*scratch*`.
  5. **Dynamic Island Quick-Pin** — long-press/pin any line or snippet from `*scratch*` to keep it visible in the Dynamic Island while switching apps (with 1-tap Copy & Dismiss).
  6. **Siri & App Shortcuts** — `"Append to scratch"` and `"Read scratch"` App Intents.

### Non-Goals
- **NOT a full Lisp REPL or CAS calculator** — that's what `scalk` is for. No macros, no symbolic calculus, no matrices, no plots, no calculator keypad.
- **NOT a folder/tag/tabbed notes manager** — zero tabs, zero multi-notebook tree, zero WYSIWYG rich-text formatting toolbars, zero attachments/images/drawings.
- **NOT a cloud SaaS** — zero accounts, zero servers, zero telemetry, zero ads, zero IAP.

### Anti-Goals (Failure Even If It Works)
- Slow cold launch or keyboard delay on open.
- Aggressive math false-positives turning normal prose (`http://...`, `foo = bar`, `2026-12-19`) into broken math ghosts.
- Visual clutter in the top bar (keep ONLY a single minimal `*scratch* ▾` menu trigger, matching `scalk`'s discipline).
- Missing-glyph tofu squares (`□`) anywhere in the UI (especially the Copyleft mark).
- Nested Liquid Glass (`GlassEffectContainer` inside `.glassEffect`) or `@State` layout feedback loops on iPad.

---

## 3. Architectural Approaches Considered

| Approach | Description | Trade-offs | Decision |
|---|---|---|---|
| **Approach 1: Lean Pure-Rust Core (`scratchbuf-core`) + Native SwiftUI / TextKit 2** | Tiny `#![forbid(unsafe_code)]` Rust staticlib (`XCFramework`) handles lean `=` math evaluation and deterministic Org-mode folding AST/ranges over a strict C ABI JSON contract; SwiftUI + `UITextView` (TextKit 2) handles editing, amber ghost overlays, and all 6 iOS targets. | ~2 min longer CI builds for Rust cross-compilation, in exchange for <1ms deterministic parsing, zero-crash memory safety, 100% logic reuse across App/Widgets/Share/Intents, and identical proven `scalk-ios` XcodeGen + Cloud Signing CI/CD. | **Selected by TJ** |
| **Approach 2: Pure Swift 6** | Same TextKit 2 UI, with arithmetic/unit parsing and Org folding written directly in Swift 6. | Faster CI builds (~3–4 min), but drops the compiled Rust core contract and duplicates/couples parsing logic inside Swift targets. | Rejected |

---

## 4. Detailed System Architecture (Approach 1)

### 4.1 Pure-Rust Core (`Core/scratchbuf-core/`, `#![forbid(unsafe_code)]` on `engine`)
Strict NASA/JPL Power-of-10 bounds (no recursion in hot loops or bounded AST depth `MAX_AST_DEPTH = 32`, bounded buffer size `MAX_BUFFER_BYTES = 1_048_576`, bounded line count `MAX_LINES = 20_000`, zero panics).

1. **Inline `=` Math Evaluator (`engine/math.rs`):**
   - Scans lines (and evaluates simple top-down variable assignments like `rent = 1850`, `tax = 8.25%` without triggering ghosts on assignment lines).
   - **Prose-Safe Trigger Rule & Clause Boundaries (Zero False Positives):** A ghost answer appears ONLY when a line ends with `=` (optionally followed by trailing spaces) AND either the entire line OR the trailing clause after an explicit prose delimiter (`:`, `;`, `—`, `–`, or `|`) parses cleanly as a valid arithmetic/percentage/unit expression containing at least one operator (`+`, `-`, `*`, `/`, `^`, `%`, `to`/`in`) or known variable reference. Example: `Total: 200 + 15%=` and `2026-12-19: 5+5=` trigger cleanly; URLs (`https://...?a=1`), assignments (`foo = bar`), and undelimited prose (`Dinner 12-4=`) never false-trigger.
   - **Supported Everyday Math & First-Class `Percent` Type:**
     - `+`, `-`, `*`, `/`, `^`, unary minus, parentheses (PEMDAS), comma-grouped input (`1,250 + 350=`).
     - Natural percentages with a first-class `Percent(f64)` value type: `200 + 15%=` → `230`, `200 - 20%=` → `160`, `15% of 80=` → `12`. When stored in a variable (`tax = 8.25%`), `100 + tax=` applies relative markup (`108.25`) while `100 * tax=` applies ratio multiplication (`8.25`).
     - Simple variables (`rent = 1850` on an earlier line → `rent * 12=` → `22,200` or `22200`).
     - Basic everyday unit conversions via `to` or `in` (`60 mph to km/h=`, `72 F to C=`, `10 km to mi=`, `5 ft 8 in to cm=`, `12 lb to kg=`, `2 gal to L=`, `16 oz to g=`, `100 sq ft to sq m=`, plus bundled offline major currencies `USD/EUR/GBP/CAD/JPY/MXN/AUD`).
     - Clean formatting: exact integer when whole (`10`), stripped trailing zeros up to 6 decimals (`96.56`), optional thousands grouping matching Settings.
2. **Deterministic Markdown & Org-Mode Parser (`engine/markup.rs`, `engine/org.rs`):**
   - **Markdown (when `markdown_enabled == true`, default ON):** Emits UTF-16 highlight spans for `#`–`######` headings, `**bold**`, `*italic*`, `` `inline code` ``, fenced code blocks, `> blockquotes`, links, dimmed syntax punctuation, and interactive `- [ ]` / `- [x]` checkboxes.
   - **Org-Mode (when `org_mode_enabled == true`, default OFF):** Parses heading levels (`* `, `** `, `*** `, up to level 6), `TODO` / `DONE` keywords, checkbox lines (`- [ ] `, `- [x] `, `* [ ] `), and computes exact UTF-16 folding ranges (`heading_line`, `subtree_end_line`, `direct_children_lines`, `folded_summary`) for `Folded → Children → Expanded` cycling. When Org-Mode is OFF, zero Org nodes or folds are emitted.
3. **FFI Surface (`src/lib.rs`):**
   - `scratchbuf_analyze_json(text_utf8, options_json) -> *mut c_char` — returns compact JSON containing:
     - `ghosts`: `[{ line, utf16_offset, expression, formatted_result }]`
     - `spans`: `[{ utf16_start, utf16_len, kind }]` (Markdown & Org styling spans, empty when both toggles are OFF)
     - `org_headings`: `[{ line, level, title_range, subtree_end_line, todo_state, child_count }]` (empty when `org_mode_enabled == false`)
     - `checkboxes`: `[{ line, utf16_range, checked, source }]` (Markdown `- [ ]` when Markdown ON; Org `- [ ]`/`TODO` when Org ON)
     - `stats`: `{ lines, words, chars }`
   - `scratchbuf_free_string(ptr)` — paired deallocator.

### 4.2 Native SwiftUI + TextKit 2 Editor (`ScratchbufApp/`)
- **Single Minimal Top Bar:** Only `*scratch* ▾` (menu: Settings, Archive Snapshots, Clear Buffer [auto-archives first], Link iCloud/Files Sync, Export `.txt`/`.org`, Pin Line to Dynamic Island, About) — plus a subtle `Collapse/Expand All` button ONLY when Org-Mode is ON and headings exist.
- **`ScratchEditorView` (`UIViewRepresentable` wrapping `UITextView`):**
  - First-responder ready on launch; restores exact UTF-16 cursor offset and scroll position.
  - Renders **amber/yellow ghost answers** as non-editable overlay pills/labels positioned precisely at the end-of-line glyph rect right after `=` (via `UITextView.caretRect(for:)` — zero mutation of `textStorage` until committed!).
  - **Commit Gestures:** Tapping a ghost pill stamps ` <answer>` right after `=`; pressing `Return` while the caret sits immediately after `=` stamps ` <answer>\n` automatically; editing the expression updates the ghost live in <5ms.
  - **Org-Mode Visual Folding, Safe Editing & Persistence (when ON):**
    - Collapsed subtrees are hidden visually via a projected visible-text layer with bidirectional UTF-16 offset mapping while the underlying full plain-text buffer remains 100% lossless on disk.
    - **Tap Disambiguation:** Tapping the leading fold chevron/star gutter (`▸ *` / `▾ *`, 44×44pt hit target) cycles `Folded → Children → Expanded`; tapping the heading title text places the cursor normally for editing.
    - **Destructive-Edit Safety:** If Backspace, Cut, or a drag-delete crosses a folded heading boundary, the heading **auto-unfolds first without deleting hidden lines** so mobile users never accidentally wipe hidden notes.
    - **Fold State Persistence:** Collapsed heading states persist locally in `fold_state.json` alongside UTF-16 cursor & scroll offset so your workspace restores identically on relaunch.
    - Tapping a checkbox flips `[ ]` ↔ `[x]` or `TODO` ↔ `DONE` atomically with a crisp haptic tap.
  - **Data Detectors:** Native iOS phone number & URL detection on tap/long-press without breaking editing.
- **Slim Keyboard Accessory Bar (`UIInputView` / SwiftUI toolbar):**
  - Default (Org OFF): `=`, `⇥`, `Paste`, `Undo`, `Redo`, `Hide Keyboard`.
  - When Org ON: adds `*` (heading), `[ ]` (checkbox), and `Fold` toggle.
- **Full Settings (`SettingsSheet.swift`) & About (`AboutSheet.swift`):**
  - Settings: Org-Mode toggle (**default OFF**), Inline `=` Ghost Math toggle (default ON) + Ghost Color (Amber/Yellow default, Emerald, Cyan, Accent) + Thousands Grouping, 9 Color Themes + Pure-Black OLED toggle + Liquid Glass Finish + Font picker (`Intel One Mono`, `SF Mono`, `SF Pro`, `New York`) + Font Size slider + Line Spacing, Haptics & Key Acoustics, Files/iCloud Plain-Text Sync, Archive Snapshots retention.
  - About: Native vector `CopyleftSymbol` (`Image(systemName: "c.circle").scaleEffect(x: -1, y: 1)`) + `COPYLEFT 2027 william@theesfeld.net`, GNU GPLv3-or-later badge, GitHub Repo & Issues links, zero-data-collection privacy statement, version/build info.

### 4.3 Shared Storage, Cloud Signing & All 6 iOS Integrations
- **Shared Keychain Group ONLY (`$(AppIdentifierPrefix)com.theesfeld.scratchbuf.shared`)** — identical Cloud-Signing-safe pattern proven in `scalk-ios` (zero App Group / iCloud container entitlements that break headless `xcodebuild -exportArchive`).
- **Cross-Target IPC & Persistence:**
  - `ScratchbufApp` owns the full atomic plain-text buffer (`scratch.txt` / `scratch.org`, up to 1 MiB) and Archive Snapshots (`archives.json`, capped at 50 snapshots).
  - Keychain stores: (1) a compact `shared_snapshot` (`topLines`, `pinnedLine`, `updatedAt`, `theme`) for Widgets, Dynamic Island, and `ReadScratchIntent`, and (2) a bounded `pending_appends[]` inbox written by `ScratchbufShareExtension` and `AppendToScratchIntent`. Widgets and `ReadScratchIntent` compose `shared_snapshot` + `pending_appends` immediately (so shared/Siri appends show up right away), and `ScratchbufApp` atomically drains `pending_appends` into `scratch.txt` (and any linked sync file) on launch/foreground.
- **Two-Way Files / iCloud Drive Plain-Text Sync (Optional, Off by Default):**
  - Uses a security-scoped bookmark + `NSFileCoordinator` with SHA-256 content-hash tracking.
  - On initial link when both local `*scratch*` and the chosen file are non-empty, auto-archives local `*scratch*` first and prompts: *Keep Local & Push*, *Load Linked File*, or *Merge Both*.
  - On foreground/external change from Emacs/Mac/Linux: pulls remote updates cleanly; if both sides edited offline, applies the newest version and saves the displaced copy into **Archive Snapshots** (`"Sync Conflict Backup"`) so zero text is ever silently lost.
- **Targets in `project.yml`:**
  1. `ScratchbufApp` (`com.theesfeld.scratchbuf`) — Universal iPhone + iPad (all 4 iPad orientations, multi-window, `ITSAppUsesNonExemptEncryption = false`, `NSSupportsLiveActivities = true`, `PrivacyInfo.xcprivacy`).
  2. `ScratchbufWidgets` (`com.theesfeld.scratchbuf.widgets`) — Home Screen Small/Medium/Large + Lock Screen rectangular/inline preview widgets, Control Center quick-open control, Dynamic Island `ActivityAttributes` quick-pin Live Activity, and `AppendToScratchIntent` / `ReadScratchIntent` Siri Shortcuts (`PrivacyInfo.xcprivacy`).
  3. `ScratchbufShareExtension` (`com.theesfeld.scratchbuf.share`) — Share Sheet `"Append to *scratch*"` accepting text & URLs (`PrivacyInfo.xcprivacy`).
  4. `ScratchbufTests` — Swift Testing + XCTest unit suite covering Rust FFI, inline `=` math edge cases, prose false-positive guards, Org-mode folding ranges, Archive Snapshots, and Keychain sharing.

### 4.4 Engineering Standards & Delivery
- Public GitHub repo `https://github.com/theesfeld/scratchbuf-ios` with `LICENSE` (GNU GPLv3-or-later + Section 7 Attribution & Apple App Store Permission), `NOTICE`, `PRIVACY.md`, `README.md`, `CHANGELOG.md`, `docs/SRS.md`, `docs/SDD.md`, `docs/VERIFICATION.md`, and `.github/workflows/{ci.yml,testflight.yml}`.
- Directive 14 Plan & Approve Expert Panels (JSON/Metadata + UI/UX/Design) executed before and after implementation, plus generated custom app icon set (Light/Dark/Tinted + theme alternates) via `image-generator`.

---

## 5. Calls Made by Architect (Confirm or Override)

1. **Name & Repo:** **`scratchbuf`** (in-app header `*scratch*`, GitHub repo `theesfeld/scratchbuf-ios`, bundle ID `com.theesfeld.scratchbuf`). Let me know if you prefer **`scratched`** or another name before I create the repo!
2. **Prose Safety & `%` Variables:** Inline `=` ghosts trigger on full math lines or trailing clauses after `:`, `;`, `—`, `–`, or `|` (`Total: 200 + 15%=` works; `Dinner 12-4=` and URLs never false-trigger). Percentage variables (`tax = 8.25%`) preserve first-class `Percent` semantics so `100 + tax=` → `108.25` and `100 * tax=` → `8.25`.
3. **Org-Mode Folding Safety:** Tapping the leading chevron/star gutter (`▸ *`) cycles fold states while tapping the heading text edits normally; destructive edits crossing a folded heading auto-unfold first instead of silently deleting hidden lines; fold states persist across restarts while disk storage stays 100% lossless plain text.
4. **Cloud-Signing-Safe IPC & Two-Way Sync:** Extensions/Siri append via a Keychain `pending_appends` queue drained atomically by the main app (instant Widget/Siri visibility with zero App Group signing headaches); optional Files/iCloud sync is two-way with automatic Archive Snapshots on any conflict so zero text is ever lost.
5. **TestFlight Setup:** Just like `scalk-ios`, once the repo is created you'll register the 3 bundle IDs (`com.theesfeld.scratchbuf`, `.widgets`, `.share`) in App Store Connect and add the same 4 Apple signing secrets (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_BASE64`, `APPLE_TEAM_ID`) — I'll give you a 2-minute baby-steps checklist for that when ready.
