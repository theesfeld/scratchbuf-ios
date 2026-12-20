# Verification & Validation Matrix — `scratchbuf` (`*scratch*`)

| Requirement | Verification Method | Evidence / Test Target |
|---|---|---|
| `REQ-BUF-01` | Unit Test + Simulator Build | `ScratchbufStoreTests` cursor/scroll restore & auto-save |
| `REQ-BUF-02` | Unit Test | `ScratchbufStoreTests` auto-archive on clear, import-replace, FIFO 50 cap |
| `REQ-BUF-03` | Unit Test + Code Audit | `ScratchbufStoreTests` universal UTF-8 import/export & 1 MiB cap + plain-text paste |
| `REQ-BUF-04` | Unit Test | `ScratchbufStoreTests` 3-way SHA-256 sync & automatic conflict archiving |
| `REQ-MATH-01` | Rust Unit Tests + Swift FFI Tests | `cargo test` (`engine::math::tests::*`) + `ScratchbufCoreTests` |
| `REQ-MATH-02` | Rust Unit Tests | `engine::math::tests::prose_false_positive_guards` |
| `REQ-MATH-03` | Rust Unit Tests + Swift Store Tests | `utf16_emoji_ghost_offset`, `commitGhost` single-step replacement |
| `REQ-MD-01` | Rust Unit Tests | `engine::markup::tests::*` (enabled vs. disabled) |
| `REQ-ORG-01` | Rust Unit Tests + UI Audit | `org_disabled_emits_zero_headings`, default `orgModeEnabled == false` |
| `REQ-ORG-02` | Rust Unit Tests + Swift Store Tests | `engine::org::tests::*`, `ScratchbufStoreTests` fold cycling & destructive auto-unfold |
| `REQ-UI-01` | Phase 2 UI/UX Expert Panels + CI | WCAG AA contrast tokens, 760pt iPad layout, non-nested Liquid Glass |
| `REQ-UI-02` | Code Inspection + Phase 2 Review | `CopyrightNoticeRow` + `MITNC-1.0` (`LicenseRef-MITNC-1.0`) across Settings & About |
| `REQ-IOS-01` | Simulator Tests + iPad Universal Build | `ci.yml` builds all 3 targets + `ScratchbufStoreTests` Keychain queue drain |
| `REQ-PRIV-01` | Static Audit + `agy-harness audit .` | `PrivacyInfo.xcprivacy` in all 3 targets, zero `URLSession` / network calls |
