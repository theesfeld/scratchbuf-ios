# Verification & Validation Matrix — `scratchbuf` (`*scratch*`)

| Requirement | Verification Method | Evidence / Test Target |
|---|---|---|
| `REQ-BUF-01` | Unit Test + Simulator Build | `ScratchbufStoreTests` cursor/scroll persistence, `VisibleProjection` boundaries, Find & Jump-to-Bottom triggers |
| `REQ-BUF-02` | Unit Test | `ScratchbufStoreTests` auto-archive on clear, DEBUG `scratchbuf://load`, FIFO 50 cap |
| `REQ-BUF-03` | Unit Test + Code Audit | `ScratchbufStoreTests` mode-aware `exportDefaultFileExtension` (`.md`/`.org`/`.txt`), 1 MiB cap, native `PasteButton`/`UIPasteControl` |
| `REQ-BUF-04` | Unit Test + Code Audit | `ScratchbufDocumentIO` off-MainActor `NSFileCoordinator`, atomic `pushIfRemoteUnchanged` & automatic conflict archiving |
| `REQ-MATH-01` | Rust Unit Tests + Swift FFI Tests | `cargo test` (`engine::tests::*`, `ffi_tests::*`) + `ScratchbufCoreTests` (bullets, `-2^2`, currency, `k`/`M`, `sum=`, `ans`, durations, `GB→MB`, `mm→m`, embedded `\0`) |
| `REQ-MATH-02` | Rust Unit Tests + Swift FFI Tests | `prose_false_positive_guards`, `list_prefix_stripping_and_comma_validation_and_unary_power`, `code_blocks_are_skipped_by_math_evaluator` |
| `REQ-MATH-03` | Rust Unit Tests + Swift Store Tests | `utf16_emoji_ghost_offset_and_crlf`, `ScratchbufStoreTests.commitsGhostMathCleanly` |
| `REQ-MD-01` | Rust Unit Tests + Swift FFI Tests | `markdown_fixes_and_rich_spans`, `span_kind_serde_names_match_pinned_contract`, `ScratchbufCoreTests.detectsMarkdownSpansAndCheckboxes` (`targetURL`) |
| `REQ-ORG-01` | Rust Unit Tests + Swift Store Tests | `org_and_markdown_modes_are_mutually_exclusive`, `ScratchbufStoreTests.verifiesLockedProductDefaults` |
| `REQ-ORG-02` | Rust Unit Tests + Swift Store Tests | `org_mode_deep_headings_monotonic_stack_blocks_and_inline`, `ScratchbufCoreTests.respectsOrgModeToggleAndRichOrgSpans`, `ScratchbufStoreTests.cyclesOrgFoldVisibility` |
| `REQ-UI-01` | Unit Test + UI Audit + CI | `ScratchbufStoreTests.migratesLegacyThemeAndFontPreferences`, 5 WCAG AA themes, 760pt iPad layout, single-layer `.regular` Liquid Glass |
| `REQ-UI-02` | Code Inspection + UI Screenshot Suite | `CopyrightNoticeRow` + inline `About *scratch* & MITNC-1.0 License` in `SettingsSheet`, `ScratchbufScreenshotUITests` |
| `REQ-IOS-01` | Simulator Tests + Universal Build | `ci.yml` builds all 3 targets + `ScratchbufStoreTests` Keychain queue drain & tail-preview `SharedBufferSnapshot` |
| `REQ-PRIV-01` | Static Audit + Man Lint | `PrivacyInfo.xcprivacy` in all 3 targets, zero `URLSession` / network calls, `make man-lint` clean |
