# `scratchbuf` (`*scratch*`) for iOS & iPadOS

An immortal, zero-clutter **Emacs `*scratch*` buffer** built natively for iOS 26 & iPadOS 26 — powered by a `#![forbid(unsafe_code)]` pure-Rust core and a native TextKit 2 editor.

- **One Immortal `*scratch*` Buffer:** Opens straight to your blinking cursor. Zero tabs, zero folders, zero titles, zero "New Note" prompts.
- **First-Class Pasting:** One-tap clean plain-text Paste right above the keyboard, plus system-wide **"Append to `*scratch*`"** Share Sheet extension.
- **Effortless Inline `=` Ghost Math:** Type `5+5=`, `200 + 15%=`, `rent + 240=`, or `60 mph to km/h=` anywhere in your notes to see a live amber/yellow ghost answer right after `=` (tap or press Return to stamp it into your text).
- **Markdown Formatting Toggle (Default ON):** Subtle plain-text Markdown styling (`#` headings, `**bold**`, `*italic*`, `` `code` ``, `> quotes`, links, tappable `- [ ]` checkboxes) while keeping 100% real plain text.
- **Org-Mode Master Toggle (Default OFF):** Flip ON in Settings to unlock `*` / `**` / `***` heading folding (`Folded → Children → Expanded`), Collapse/Expand All, `TODO`/`DONE` cycling, and Org keyboard pills.
- **Universal Import/Export & Sync:** Import/export `.org`, `.md`, `.txt`, and any UTF-8 plain-text file, automatic Archive Snapshots (up to 50), and optional two-way Files / iCloud Drive plain-text sync.
- **Native Apple Integrations:** Home & Lock Screen Widgets, Control Center quick-open, Dynamic Island quick-pin, Share Sheet `"Append to *scratch*"`, and Siri App Shortcuts.
- **100% Free, Offline & Copyleft Open Source:** GNU GPLv3-or-later (`(ɔ) COPYLEFT 2027 william@theesfeld.net`). Zero network calls, zero telemetry, zero ads.

## Building & Testing

```sh
make test       # Rust clippy (-D warnings) + Rust unit tests
make lint       # Rust clippy warnings-as-errors check
make build      # Optimized Rust release staticlib build
```

On macOS with Xcode 26 + XcodeGen:
```sh
./scripts/build-xcframework.sh
xcodegen generate
xcodebuild test -project scratchbuf.xcodeproj -scheme ScratchbufApp \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

## License

GNU General Public License v3.0 or later (`GPL-3.0-or-later`) with Section 7 Attribution & Apple App Store Additional Permission. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
