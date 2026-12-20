# Contributing to `scratchbuf-ios` (`*scratch*`)

Thank you for your interest in contributing to **`*scratch*` (`scratchbuf`)** for iOS & iPadOS!

## Core Product Philosophy
`*scratch*` is intentionally minimal: **one immortal, persistent plain-text buffer** — zero tabs, zero folders, instant cursor-ready launch, local-only storage by default, prose-safe inline `=` math, and mutually exclusive `None` / `Markdown` / `Org-Mode` formatting. Please keep proposals aligned with this simplicity.

## Ways to Contribute
- **Report bugs** using the [Bug Report](https://github.com/theesfeld/scratchbuf-ios/issues/new?template=bug_report.yml) form.
- **Suggest enhancements** using the [Feature Request](https://github.com/theesfeld/scratchbuf-ios/issues/new?template=feature_request.yml) form.
- **Submit pull requests** for bug fixes, Rust core parser/math improvements, accessibility polish, or tests.

## Local Development & Verification

### 1. Pure-Rust Core (`Core/scratchbuf-core`)
You can build, lint, and test the Rust analysis engine on Linux or macOS without Xcode:

```sh
cd Core/scratchbuf-core
cargo clippy --all-targets -- -D warnings
cargo test
```

### 2. iOS / iPadOS App (macOS + Xcode 26)
```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
./scripts/build-xcframework.sh
xcodegen generate
open scratchbuf.xcodeproj
```

## Pull Request Guidelines
1. Fork the repository and create a descriptive branch (`feat/...`, `fix/...`, `docs/...`, `test/...`).
2. Keep changes focused and minimal; include unit tests for any parser, math, persistence, or projection changes.
3. Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `perf:`, `docs:`, `test:`, `refactor:`).
4. Ensure all CI checks (`Rust Core & iOS 26 Universal Build/Test`) pass before requesting review.
5. Never commit signing keys, `.p8` files, provisioning profiles, or personal credentials.

## Licensing
All contributions to `scratchbuf-ios` are licensed under the **MIT + NO CLAUDE License (MITNC-1.0)** (`SPDX-License-Identifier: LicenseRef-MITNC-1.0`, see [LICENSE](LICENSE) and [NOTICE](NOTICE)).
