## Summary
<!-- Briefly describe what this PR changes and why. -->

Fixes #

## Verification
- [ ] `cd Core/scratchbuf-core && cargo clippy --all-targets -- -D warnings && cargo test` passes locally
- [ ] Swift 6 strict concurrency / Xcode 26 CI checks pass
- [ ] Preserves core `*scratch*` simplicity (zero tabs, local-only default, mutually exclusive formatting modes)
- [ ] Zero hardcoded secrets, placeholders, or mock stubs

## License Agreement
- [ ] I confirm my contribution is original work (or properly licensed) and is contributed under the **MIT + NO CLAUDE License (MITNC-1.0)** (`SPDX-License-Identifier: LicenseRef-MITNC-1.0`, see `LICENSE`).
