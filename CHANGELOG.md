# Changelog

All notable changes to `scratchbuf-ios` are documented here.  
Format: [Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/) · [SemVer 2.0.0](https://semver.org/).

## [Unreleased]

### Changed
- **License Migration (`MITNC-1.0`)**: Relicensed `scratchbuf-ios` to the MIT + NO CLAUDE License (`MITNC-1.0`, `SPDX-License-Identifier: LicenseRef-MITNC-1.0`, `Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>`) across `LICENSE`, `NOTICE`, `Core/scratchbuf-core/Cargo.toml` (`license-file = "../../LICENSE"`), source SPDX headers, in-app Settings/About/Offline License views, and repository documentation.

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
