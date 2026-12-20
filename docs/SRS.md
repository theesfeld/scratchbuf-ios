# Software Requirements Specification (SRS) — `scratchbuf` (`*scratch*`)

**Standard:** NASA NPR 7150.2 (Concise Traceable Requirements)  
**Product:** `scratchbuf` (`*scratch*`) for iOS 26 & iPadOS 26 (`com.theesfeld.scratchbuf`)  
**License:** MIT + NO CLAUDE License (`MITNC-1.0`, `SPDX-License-Identifier: LicenseRef-MITNC-1.0`, `Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>`)

## 1. Functional Requirements

| ID | Requirement | Bounds / Contract |
|---|---|---|
| `REQ-BUF-01` | Provide one persistent, zero-tab plain-text `*scratch*` buffer opening directly to the last saved UTF-16 cursor & scroll offset. | `MAX_BUFFER_BYTES = 1_048_576`, `MAX_LINES = 20_000` |
| `REQ-BUF-02` | Auto-save atomically on edits; create automatic `Archive Snapshot` before clear, import-replace, restore, or sync conflict. | `MAX_ARCHIVES = 50` (FIFO with `pruned_count`) |
| `REQ-BUF-03` | Support universal plain-text import & export (`.txt`, `.md`, `.org`, `.log`, `.csv`, `.json`, `.toml`, `.yaml`, UTF-8 source) and first-class clean plain-text pasting. | Rejects > `1 MiB` cleanly without silent truncation |
| `REQ-BUF-04` | Support optional two-way Files / iCloud Drive plain-text file sync via security-scoped bookmark + `NSFileCoordinator` + 3-way SHA-256 detection. | Displaced conflict copy always archived |
| `REQ-MATH-01` | Evaluate everyday inline trailing-`=` math expressions (`+`, `-`, `*`, `/`, `^`, PEMDAS, first-class `Percent`, simple variables, everyday units & offline currencies) and emit UTF-16 anchored ghost results. | `MAX_AST_DEPTH = 32`, `MAX_GHOSTS = 2_000`, finite `f64` only |
| `REQ-MATH-02` | Enforce prose-safe delimiter guards so URLs, plain assignments (`rent = 1850`, `foo = bar`), and undelimited prose (`Dinner 12-4=`) produce zero ghosts. | Delimiters: `:`, `;`, `—`, `–`, `|` |
| `REQ-MATH-03` | Display ghosted amber/yellow answers inline right after `=` (with `≈` prefix on rounded/converted/offline-FX results); tap ghost or press `Return` to commit into plain text. | Single Undo step on commit |
| `REQ-MD-01` | Provide toggleable Markdown Formatting (**default ON**) styling `#` headings, `**bold**`, `*italic*`, `` `code` ``, `> blockquotes`, links, dimmed punctuation, and tappable `- [ ]`/`- [x]` checkboxes without mutating plain text. | Exact UTF-16 spans (`MAX_SPANS = 50_000`) |
| `REQ-ORG-01` | Provide a master **Org-Mode** toggle (**default OFF**). When OFF, zero Org UI, zero Org keyboard pills, zero Org folds exist. | Strictly gated on `org_mode_enabled` |
| `REQ-ORG-02` | When Org-Mode is ON, parse `*`..`******` headings, `TODO`/`DONE`, `- [ ]`/`- [x]` checkboxes, fold cycling (`Folded → Children → Expanded`) via 44×44pt leading gutter tap, Collapse/Expand All, persistent `fold_state.json`, and destructive-edit auto-unfold safety. | `MAX_ORG_HEADINGS = 5_000` |
| `REQ-UI-01` | Provide 9 WCAG 2.1 AA/AAA color themes + Auto, Pure-Black OLED mode, Liquid Glass Finish (`Clear`/`Frosted`/`Matte`), 4 fonts (`Intel One Mono`, `SF Mono`, `SF Pro`, `New York`), theme-matched alternate app icons, haptics & key acoustics, and centered `760pt` iPadOS editorial layout. | Zero nested `.glassEffect`, zero `@State` layout loops |
| `REQ-UI-02` | Render `CopyrightNoticeRow` and `MITNC-1.0 (MIT + No Claude)` license metadata consistently across Settings and About with offline license text and upstream `the-shop/mitnc` link. | Full Dynamic Type + VoiceOver |
| `REQ-IOS-01` | Provide all 6 iOS 26 system surfaces: slim adaptive Keyboard Accessory Bar, Share Sheet `"Append to *scratch*"`, Home/Lock Screen Widgets, Control Center quick-open, Dynamic Island Quick-Pin (Copy + Dismiss intents), and Siri App Shortcuts (`AppendToScratchIntent`, `ReadScratchIntent`). | Shared Keychain Group IPC (`MAX_PENDING_APPENDS = 64`) |
| `REQ-PRIV-01` | Zero network requests, zero tracking, zero ads, zero third-party analytics SDKs; bundle `PrivacyInfo.xcprivacy` (`CA92.1`, `C617.1`) in all 3 targets and `ITSAppUsesNonExemptEncryption = false`. | 100% offline verifiable |
