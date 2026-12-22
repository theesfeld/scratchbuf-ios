<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="ScratchbufApp/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png">
  <img src="ScratchbufApp/Assets.xcassets/AppIcon.appiconset/AppIcon-Light.png" alt="scratchbuf app icon" width="112" />
</picture>

# *scratch* (`scratchbuf`)

a persistent Emacs `*scratch*` buffer for iOS & iPadOS

[![CI](https://github.com/theesfeld/scratchbuf-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/theesfeld/scratchbuf-ios/actions/workflows/ci.yml)
[![iOS & iPadOS 26+](https://img.shields.io/badge/iOS%20%2F%20iPadOS-26%2B-0A84FF?logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Rust Core](https://img.shields.io/badge/Core-Rust-orange?logo=rust&logoColor=white)](Core/scratchbuf-core)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](https://github.com/the-shop/mitnc/blob/main/LICENSE)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-theesfeld-FFDD00?logo=buymeacoffee&logoColor=111111)](https://buymeacoffee.com/theesfeld)
[![GitHub Sponsors](https://img.shields.io/badge/Sponsor-theesfeld-ea4aaa?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/theesfeld)

[theesfeld.net](https://theesfeld.net)

</div>

---

i just wanted an Emacs `*scratch*` buffer on my phone that never forgets what i wrote. no folders, no tabs, no titles, no "create new note" button — you open it and you're already in the buffer right where you left off.

everything stays local on your device by default (zero accounts, zero tracking, zero network calls), and it's free forever.

## screenshots

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/01-scratch-math-markdown.png" alt="Inline ghost math and Markdown" width="220" /><br /><sub>markdown &amp; inline = math</sub></td>
    <td align="center"><img src="docs/screenshots/02-org-mode-folding.png" alt="Org-mode heading folding" width="220" /><br /><sub>optional org-mode folding</sub></td>
    <td align="center"><img src="docs/screenshots/03-daylight-paper.png" alt="Daylight theme" width="220" /><br /><sub>daylight theme</sub></td>
    <td align="center"><img src="docs/screenshots/05-appearance-settings.png" alt="Settings sheet" width="220" /><br /><sub>themes, fonts &amp; settings</sub></td>
  </tr>
</table>

## what it does

- **one persistent buffer**: saves automatically off the main thread, restores your cursor and scroll spot, and keeps searchable archive snapshots (automatic safety net plus manual checkpoints).
- **inline `=` math**: type `5+5=`, `200 + 15%=`, `0xff to bin=`, `2026-12-31 - 2026-12-21=`, `1h 30m + 45m=`, or `60 mph to km/h=` right inside your notes to get a live ghost answer after `=`. tap it, press `Tab`, or hit `Return` to keep it.
- **formatting & folding**: pick `None`, `Markdown` (default), or `Org-Mode` (`TODO`/`DONE` cycling + auto-synced progress cookies) in settings — mutually exclusive, with unified `#` / `*` heading folding, a quick heading jumper, and swipe-to-archive sections.
- **optional text & buffer tools**: selection transforms (`Transform ▸` for sort, deduplicate, unwrap, case, prefixes, and JSON), cursor-scoped block copy/clear, Emacs-style `Filter Lines…` (`Occur`, `⌘⇧F`), drag-to-reorder `Arrange Lines…` (`⌥↑`/`⌥↓`) + `Clear Completed Tasks`, and `Copy as Rich Text` (RTF/HTML).
- **clean pasting, attachments & live sync**: one-tap plain-text paste (with optional tracking-link stripping, daily date dividers, and prepend-to-top capture), Live Text camera scan (`Attach → Scan Text…`), share-sheet `"Append to *scratch*"` for text, links, photos, and PDFs, `.org`/`.md`/`.txt` import & export, and optional live two-way iCloud/Files file or folder sync (off by default).
- **privacy, widgets, spotlight & shortcuts**: opt-in Face ID / Touch ID / Passcode lock (blurs App Switcher, redacts widgets, pauses Spotlight), `Keep Screen Awake`, interactive checkbox Home/Lock Screen widgets, opt-out CoreSpotlight search, Control Center quick-capture, and Siri Shortcuts (append, read, search, math, archive & clear).

## building locally

Rust core checks work on Linux or macOS:

```sh
make lint
make test
make man-lint
```

on macOS with Xcode 26 + XcodeGen:

```sh
./scripts/build-xcframework.sh
xcodegen generate
xcodebuild test -project scratchbuf.xcodeproj -scheme ScratchbufApp \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

## docs & privacy

- [privacy policy](PRIVACY.md) (100% offline, collects zero data)
- [SRS](docs/SRS.md) · [SDD](docs/SDD.md) · [verification](docs/VERIFICATION.md) · [changelog](CHANGELOG.md)
- [contributing](CONTRIBUTING.md) · [security](SECURITY.md)

## license

`Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>`

source-available under the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE) (`SPDX-License-Identifier: LicenseRef-MITNC-1.0`, see [the-shop/mitnc](https://github.com/the-shop/mitnc) and [NOTICE](NOTICE)).
