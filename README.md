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

- **one persistent buffer**: saves automatically as you type, restores your cursor and scroll spot, and keeps archive snapshots if you ever clear it.
- **inline `=` math**: type `5+5=`, `200 + 15%=`, `rent + 240=`, or `60 mph to km/h=` right inside your notes to get a live ghost answer after `=`. tap it or hit return to keep it.
- **formatting modes**: pick `None`, `Markdown` (default), or `Org-Mode` (heading folding + `TODO`/`DONE` cycling) in settings — mutually exclusive so `*` org headings never fight markdown italics.
- **clean pasting & plain text I/O**: one-tap plain-text paste above the keyboard, share-sheet `"Append to *scratch*"`, `.org`/`.md`/`.txt` import & export, and optional iCloud/Files sync (off by default).
- **widgets & shortcuts**: home/lock screen preview widgets, control center quick-open, dynamic island quick-pin, and Siri shortcuts.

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
