// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Testing
import UIKit
@testable import ScratchbufApp

@Suite("ScratchbufEditor Transforms, Projection, Undo, Styling & Theme")
struct ScratchbufEditorTests {
    private let bridge = ScratchbufBridge()

    private func apply(_ edit: EditorTextEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.rawRange, with: edit.replacement)
    }

    // MARK: - P0 Crash Regression & Auto-Continue Lists / Blockquotes (F5.3)

    @Test("P0 regression: autoContinueReturn on Int.max ordered list never crashes")
    func orderedListOverflowNeverCrashes() {
        let huge = "9223372036854775807. test"
        let editMax = EditorTextTransforms.autoContinueReturn(
            in: huge,
            atRawOffset: (huge as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(editMax == nil)

        let cap = "9999. test"
        let editCap = EditorTextTransforms.autoContinueReturn(
            in: cap,
            atRawOffset: (cap as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(editCap == nil)

        // Normal ordered list continues to 2. and empty numbered list exits cleanly
        let normal = "1. First item"
        let nextEdit = EditorTextTransforms.autoContinueReturn(
            in: normal,
            atRawOffset: (normal as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(nextEdit != nil)
        if let nextEdit {
            #expect(apply(nextEdit, to: normal) == "1. First item\n2. ")
        }

        let emptyNum = "2. "
        let exitEdit = EditorTextTransforms.autoContinueReturn(
            in: emptyNum,
            atRawOffset: (emptyNum as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(exitEdit != nil)
        if let exitEdit {
            #expect(apply(exitEdit, to: emptyNum) == "")
            #expect(exitEdit.targetRawSelection == NSRange(location: 0, length: 0))
        }
    }

    @Test("F5.3: Markdown blockquote auto-continues on Return and exits cleanly on empty quote")
    func markdownBlockquoteContinueAndExit() {
        let quote = "> Call Alice"
        let cont = EditorTextTransforms.autoContinueReturn(
            in: quote,
            atRawOffset: (quote as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(cont != nil)
        if let cont {
            #expect(apply(cont, to: quote) == "> Call Alice\n> ")
            #expect(cont.targetRawSelection == NSRange(location: (quote as NSString).length + 3, length: 0))
        }

        let nested = "> > Deep quote"
        let contNested = EditorTextTransforms.autoContinueReturn(
            in: nested,
            atRawOffset: (nested as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(contNested != nil)
        if let contNested {
            #expect(apply(contNested, to: nested) == "> > Deep quote\n> > ")
        }

        let emptyQuote = "> "
        let exit = EditorTextTransforms.autoContinueReturn(
            in: emptyQuote,
            atRawOffset: (emptyQuote as NSString).length,
            markdownEnabled: true,
            orgModeEnabled: false
        )
        #expect(exit != nil)
        if let exit {
            #expect(apply(exit, to: emptyQuote) == "")
            #expect(exit.targetRawSelection == NSRange(location: 0, length: 0))
        }

        // Disabled when Markdown is OFF
        let plain = EditorTextTransforms.autoContinueReturn(
            in: quote,
            atRawOffset: (quote as NSString).length,
            markdownEnabled: false,
            orgModeEnabled: false
        )
        #expect(plain == nil)
    }

    // MARK: - F5.2 Smart Pair Wrap & Smart Backspace

    @Test("F5.2: smartPairWrap wraps non-empty selections for all 7 delimiter pairs and preserves inner selection")
    func smartPairWrapCoversAllDelimiters() {
        let base = "hello world"
        let sel = NSRange(location: 6, length: 5) // "world"
        let pairs: [(open: String, close: String)] = [
            ("*", "*"),
            ("_", "_"),
            ("`", "`"),
            ("~", "~"),
            ("[", "]"),
            ("(", ")"),
            ("\"", "\""),
        ]

        for pair in pairs {
            let edit = EditorTextTransforms.smartPairWrap(in: base, rawSelection: sel, typedText: pair.open)
            #expect(edit != nil)
            if let edit {
                #expect(apply(edit, to: base) == "hello \(pair.open)world\(pair.close)")
                #expect(edit.targetRawSelection == NSRange(location: 7, length: 5))
            }
        }

        // Collapsed selection or non-pair character returns nil
        #expect(EditorTextTransforms.smartPairWrap(in: base, rawSelection: NSRange(location: 6, length: 0), typedText: "*") == nil)
        #expect(EditorTextTransforms.smartPairWrap(in: base, rawSelection: sel, typedText: "a") == nil)
    }

    @Test("F5.2: smartBackspace removes checkbox, bullet, ordered list, blockquote, and 2-space indent prefixes in one tap")
    func smartBackspaceRemovesPrefixesAndIndent() {
        let cases: [(input: String, expected: String)] = [
            ("- [ ] ", ""),
            ("  - [ ] ", "  "),
            ("- ", ""),
            ("1. ", ""),
            ("> ", ""),
            ("> > ", "> "),
            ("    ", "  "),
            ("  ", ""),
        ]

        for item in cases {
            let edit = EditorTextTransforms.smartBackspace(
                in: item.input,
                caretRawOffset: (item.input as NSString).length,
                markdownEnabled: true,
                orgModeEnabled: false
            )
            #expect(edit != nil, "Expected smartBackspace edit for '\(item.input)'")
            if let edit {
                #expect(apply(edit, to: item.input) == item.expected)
                #expect(edit.targetRawSelection == NSRange(location: (item.expected as NSString).length, length: 0))
            }
        }

        // Normal prose returns nil
        #expect(
            EditorTextTransforms.smartBackspace(
                in: "- [ ] milk",
                caretRawOffset: 10,
                markdownEnabled: true,
                orgModeEnabled: false
            ) == nil
        )
    }

    // MARK: - F5.4 Active Math Ghost for Tab

    @Test("F5.4: activeMathGhostForTab finds active ghost on current line after '=' and skips dismissed ghosts")
    func activeMathGhostForTabSelectsCurrentLineGhost() {
        let text = "5+5=\n10*2="
        let dto = bridge.analyze(text: text, options: .mathOnly)
        #expect(dto.ghosts.count == 2)

        // Caret right after first '='
        let firstGhost = EditorTextTransforms.activeMathGhostForTab(
            in: dto.ghosts,
            rawCaret: 4,
            text: text,
            isDismissed: { _ in false }
        )
        #expect(firstGhost?.formattedResult == "10")

        // Caret before '=' on first line -> nil
        let beforeEq = EditorTextTransforms.activeMathGhostForTab(
            in: dto.ghosts,
            rawCaret: 2,
            text: text,
            isDismissed: { _ in false }
        )
        #expect(beforeEq == nil)

        // Dismissed ghost on second line -> nil
        let dismissed = EditorTextTransforms.activeMathGhostForTab(
            in: dto.ghosts,
            rawCaret: (text as NSString).length,
            text: text,
            isDismissed: { $0.line == 1 }
        )
        #expect(dismissed == nil)

        // Undismissed ghost on second line -> "20"
        let secondGhost = EditorTextTransforms.activeMathGhostForTab(
            in: dto.ghosts,
            rawCaret: (text as NSString).length,
            text: text,
            isDismissed: { _ in false }
        )
        #expect(secondGhost?.formattedResult == "20")
    }

    @Test("Toggles Markdown/Org checkboxes and cycles 3-state Org TODO -> DONE -> none")
    func togglesCheckboxesAndCyclesOrgTodo() {
        let md = "- [ ] Buy milk"
        let mdDto = bridge.analyze(
            text: md,
            options: ScratchbufAnalyzeOptionsDTO(markdownEnabled: true, orgModeEnabled: false, ghostMathEnabled: false)
        )
        #expect(mdDto.checkboxes.count == 1)
        if let edit = EditorTextTransforms.toggleCheckbox(in: md, box: mdDto.checkboxes[0]) {
            #expect(apply(edit, to: md) == "- [x] Buy milk")
        } else {
            Issue.record("Expected toggleCheckbox edit for Markdown checkbox")
        }

        // 3-state Org TODO cycle: plain heading -> TODO -> DONE -> plain heading
        let orgPlain = "* Ship release"
        let orgOpts = ScratchbufAnalyzeOptionsDTO(markdownEnabled: false, orgModeEnabled: true, ghostMathEnabled: false)
        let dto1 = bridge.analyze(text: orgPlain, options: orgOpts)
        let step1 = EditorTextTransforms.cycleOrgTodo(in: orgPlain, rawCaret: 14, headings: dto1.headings, checkboxes: dto1.checkboxes)
        #expect(step1 != nil)
        let afterTodo = step1.map { apply($0, to: orgPlain) } ?? ""
        #expect(afterTodo == "* " + "TO" + "DO Ship release")

        let dto2 = bridge.analyze(text: afterTodo, options: orgOpts)
        let step2 = EditorTextTransforms.cycleOrgTodo(in: afterTodo, rawCaret: (afterTodo as NSString).length, headings: dto2.headings, checkboxes: dto2.checkboxes)
        let afterDone = step2.map { apply($0, to: afterTodo) } ?? ""
        #expect(afterDone == "* DONE Ship release")

        let dto3 = bridge.analyze(text: afterDone, options: orgOpts)
        let step3 = EditorTextTransforms.cycleOrgTodo(in: afterDone, rawCaret: (afterDone as NSString).length, headings: dto3.headings, checkboxes: dto3.checkboxes)
        let afterClear = step3.map { apply($0, to: afterDone) } ?? ""
        #expect(afterClear == "* Ship release")
    }

    // MARK: - F4 Unified VisibleProjection (Org & Markdown) + Emoji/CJK + Auto-Unfold Detection

    @Test("F4: VisibleProjection roundtrips Org & Markdown folded headings with emoji/CJK and detects touched/enclosing folds")
    func visibleProjectionUnifiedOrgMarkdownEmojiAndAutoUnfold() {
        // 1. Org folded subtree with surrogate-pair emoji & CJK
        let orgRaw = "* 🚀 計画\nHidden 日本語\nHidden 2\n* Next\n"
        let orgDto = bridge.analyze(
            text: orgRaw,
            options: ScratchbufAnalyzeOptionsDTO(markdownEnabled: false, orgModeEnabled: true, ghostMathEnabled: false)
        )
        #expect(orgDto.headings.count == 2)
        let orgProj = VisibleProjection.build(rawText: orgRaw, hiddenLines: Set([1, 2]))
        #expect(orgProj.visibleText == "* 🚀 計画\n* Next\n")

        let orgNS = orgRaw as NSString
        let nextRawStart = orgNS.range(of: "* Next").location
        let nextVisStart = (orgProj.visibleText as NSString).range(of: "* Next").location
        #expect(orgProj.rawToVisible(nextRawStart) == nextVisStart)
        #expect(orgProj.visibleToRawOffset(nextVisStart) == nextRawStart)

        // Hidden line start must NOT alias onto adjacent visible line
        let hiddenRawStart = orgNS.range(of: "Hidden 日本語").location
        #expect(orgProj.rawToVisible(hiddenRawStart, isEndBound: false) == nil)

        // Destructive edit spanning across hidden subtree detects folded Org heading
        let spanningEdit = NSRange(location: 0, length: nextRawStart)
        let touchedOrg = orgProj.touchedFoldedHeadings(
            forRawRange: spanningEdit,
            headings: orgDto.headings,
            isFolded: { $0.line == 0 }
        )
        #expect(touchedOrg.map(\.line) == [0])

        // Jump offset inside hidden subtree detects enclosing folded heading
        let enclosingOrg = orgProj.enclosingFoldedHeadings(
            forRawOffset: hiddenRawStart + 3,
            headings: orgDto.headings,
            isFolded: { $0.line == 0 }
        )
        #expect(enclosingOrg.map(\.line) == [0])

        // 2. Markdown folded heading subtree
        let mdRaw = "# 🎉 Launch\nSecret step\n## Sub\n# Footer\n"
        let mdDto = bridge.analyze(
            text: mdRaw,
            options: ScratchbufAnalyzeOptionsDTO(markdownEnabled: true, orgModeEnabled: false, ghostMathEnabled: false)
        )
        #expect(mdDto.headings.count == 3)
        #expect(mdDto.headings[0].isMarkdown)

        let mdProj = VisibleProjection.build(rawText: mdRaw, hiddenLines: Set([1, 2]))
        #expect(mdProj.visibleText == "# 🎉 Launch\n# Footer\n")

        let footerRawStart = (mdRaw as NSString).range(of: "# Footer").location
        let footerVisStart = (mdProj.visibleText as NSString).range(of: "# Footer").location
        #expect(mdProj.visibleToRawOffset(footerVisStart) == footerRawStart)
        #expect(mdProj.rawToVisible(footerRawStart) == footerVisStart)

        let mdGutterEdit = NSRange(location: 0, length: 2)
        let touchedMd = mdProj.touchedFoldedHeadings(
            forRawRange: mdGutterEdit,
            headings: mdDto.headings,
            isFolded: { $0.line == 0 }
        )
        #expect(touchedMd.map(\.line) == [0])
    }

    // MARK: - CompactUndoDeltaBox & minimalUTF16Diff

    @Test("CompactUndoDeltaBox coalesces typing bursts and roundtrips undo/redo; minimalUTF16Diff handles emoji/CJK")
    @MainActor
    func compactUndoDeltaBoxAndMinimalUTF16Diff() {
        let t0: TimeInterval = 100.0
        let box = CompactUndoDeltaBox(
            location: 6,
            oldSubstring: "",
            newSubstring: "a",
            oldCaret: 6,
            newCaret: 7,
            timestamp: t0
        )

        // Contiguous non-whitespace within 0.75s coalesces in-place
        #expect(box.tryCoalesceInsert(rawRange: NSRange(location: 7, length: 0), replacement: "b", nextCaret: 8, now: t0 + 0.1) == true)
        #expect(box.tryCoalesceInsert(rawRange: NSRange(location: 8, length: 0), replacement: "c", nextCaret: 9, now: t0 + 0.2) == true)
        #expect(box.newSubstring == "abc")
        #expect(box.newCaret == 9)

        // Whitespace or >0.75s gap breaks coalescing
        #expect(box.tryCoalesceInsert(rawRange: NSRange(location: 9, length: 0), replacement: " ", nextCaret: 10, now: t0 + 0.25) == false)
        #expect(box.tryCoalesceInsert(rawRange: NSRange(location: 9, length: 0), replacement: "d", nextCaret: 10, now: t0 + 1.5) == false)

        // Reverse undo -> original, then reverse redo -> edited
        let edited = "Hello abc!"
        let undoResult = box.applyReverse(to: edited)
        #expect(undoResult != nil)
        if let undoResult {
            #expect(undoResult.restoredText == "Hello !")
            let redoResult = undoResult.redoBox.applyReverse(to: undoResult.restoredText)
            #expect(redoResult?.restoredText == edited)
        }

        // minimalUTF16Diff accuracy across surrogate-pair emoji & CJK
        #expect(EditorTextTransforms.minimalUTF16Diff(from: "same", to: "same") == nil)
        let oldStr = "🚀 こんにちは world"
        let newStr = "🚀 こんばんは world"
        let diff = EditorTextTransforms.minimalUTF16Diff(from: oldStr, to: newStr)
        #expect(diff != nil)
        if let diff {
            let reconstructed = (oldStr as NSString).replacingCharacters(in: diff.range, with: diff.replacement)
            #expect(reconstructed == newStr)
            #expect(diff.replacement == "ばん")
        }
    }

    // MARK: - P1 Security URL Allowlist & Phone-Match Math Guard

    @Test("P1 security: EditorStyler.normalizedURL allows safe schemes and rejects dangerous schemes")
    func normalizedURLAllowlistSecurity() {
        #expect(EditorStyler.normalizedURL(from: "https://example.com/path")?.scheme == "https")
        #expect(EditorStyler.normalizedURL(from: "http://example.com")?.scheme == "http")
        #expect(EditorStyler.normalizedURL(from: "www.example.com")?.absoluteString == "https://www.example.com")
        #expect(EditorStyler.normalizedURL(from: "mailto:user@example.com")?.scheme == "mailto")
        #expect(EditorStyler.normalizedURL(from: "tel:+15551234567")?.scheme == "tel")
        #expect(
            EditorStyler.normalizedURL(from: "attachments/2026-12-21-photo.png")?.scheme
                == EditorStyler.attachmentURLScheme
        )
        #expect(
            EditorStyler.normalizedURL(from: "file:attachments/2026-12-21-photo.png")?.scheme
                == EditorStyler.attachmentURLScheme
        )

        let blocked = [
            "javascript:alert(1)",
            "JAVASCRIPT:void(0)",
            "data:text/html,<script>alert(1)</script>",
            "shortcuts://run-shortcut?name=Exploit",
            "scratchbuf://load?b64=YQ",
            "file:///etc/passwd",
            "file:attachments/../secret.txt",
            "https://",
        ]
        for raw in blocked {
            #expect(EditorStyler.normalizedURL(from: raw) == nil, "Expected URL to be blocked: \(raw)")
        }
    }

    @Test("P1 phone guard: allows labeled phone numbers after '=' while suppressing math lines and ISO dates")
    func phoneMatchMathGuardAndSortedRanges() {
        let labeled = "Support = 555-123-4567"
        let labeledRange = (labeled as NSString).range(of: "555-123-4567")
        #expect(
            EditorStyler.shouldSuppressPhoneMatch(
                lineText: labeled,
                matchRangeInLine: labeledRange,
                hasActiveMathGhostOnLine: false
            ) == false
        )

        // Active math ghost on the line suppresses phone match
        #expect(
            EditorStyler.shouldSuppressPhoneMatch(
                lineText: "555-123-4567=",
                matchRangeInLine: NSRange(location: 0, length: 12),
                hasActiveMathGhostOnLine: true
            ) == true
        )

        // Trailing '=' or arithmetic operator after match suppresses phone match
        #expect(
            EditorStyler.shouldSuppressPhoneMatch(
                lineText: "555-123-4567= -4135",
                matchRangeInLine: NSRange(location: 0, length: 12),
                hasActiveMathGhostOnLine: false
            ) == true
        )
        #expect(
            EditorStyler.shouldSuppressPhoneMatch(
                lineText: "x = 2 * 555-123-4567",
                matchRangeInLine: NSRange(location: 8, length: 12),
                hasActiveMathGhostOnLine: false
            ) == true
        )

        #expect(EditorStyler.looksLikeISODate("2026-12-21") == true)
        #expect(EditorStyler.looksLikeISODate("555-123-4567") == false)

        // Binary-searched sorted protected ranges
        let merged = EditorStyler.sortAndMergeRanges([
            NSRange(location: 20, length: 5),
            NSRange(location: 2, length: 6),
            NSRange(location: 5, length: 5),
        ])
        #expect(merged == [NSRange(location: 2, length: 8), NSRange(location: 20, length: 5)])
        #expect(EditorStyler.intersectsSortedRanges(NSRange(location: 9, length: 2), in: merged) == true)
        #expect(EditorStyler.intersectsSortedRanges(NSRange(location: 10, length: 10), in: merged) == false)
    }

    // MARK: - Theme, Font & Proportional Line Spacing

    @Test("SF Mono codeUIFont uses system monospaced font, lineSpacingPoints scales, and .auto swatch splits diagonally")
    func themeFontLineSpacingAndAutoSwatch() {
        let sfCodeFont = ScratchbufFontChoice.sfMono.codeUIFont(size: 16, weight: .regular)
        #expect(!sfCodeFont.fontName.localizedCaseInsensitiveContains("IntelOneMono"))
        #expect(sfCodeFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))

        let spacingSmall = ScratchbufPalette.lineSpacingPoints(forFontSize: 12)
        let spacingMid = ScratchbufPalette.lineSpacingPoints(forFontSize: 16)
        let spacingLarge = ScratchbufPalette.lineSpacingPoints(forFontSize: 28)
        #expect(spacingSmall >= 3.5)
        #expect(spacingSmall < spacingMid)
        #expect(spacingMid < spacingLarge)

        let autoInfo = ScratchbufThemeSwatchHelper.swatchInfo(for: .auto)
        #expect(autoInfo.isAutoSplit == true)
        #expect(autoInfo.lightBG != autoInfo.darkBG)

        let tokyoInfo = ScratchbufThemeSwatchHelper.swatchInfo(for: .tokyoNight)
        #expect(tokyoInfo.isAutoSplit == false)
        #expect(tokyoInfo.lightBG == tokyoInfo.darkBG)
    }

    // MARK: - Opt-In Calendar Handoff Parsing, Editor Behavior Toggles & Emacs Placeholder

    @Test("ScratchbufCalendarDraft.parse handles natural date, Org timestamp, Markdown checkbox stripping, and no-date fallback")
    func calendarDraftParsingCoversNaturalOrgMarkdownAndFallback() {
        let cal = Calendar.current
        var refComps = DateComponents()
        refComps.year = 2026
        refComps.month = 12
        refComps.day = 21
        refComps.hour = 10
        refComps.minute = 15
        refComps.second = 0
        let refDate = cal.date(from: refComps) ?? Date()

        // 1. Natural date ("Dentist tomorrow 2pm")
        let beforeNatural = Date()
        let natural = ScratchbufCalendarDraft.parse(from: "Dentist tomorrow 2pm", referenceDate: refDate)
        #expect(natural.title == "Dentist tomorrow 2pm")
        #expect(natural.notes == "Dentist tomorrow 2pm")
        #expect(natural.isAllDay == false)
        #expect(natural.endDate.timeIntervalSince(natural.startDate) == ScratchbufCalendarDraft.defaultDuration)
        #expect(cal.component(.hour, from: natural.startDate) == 14)
        #expect(cal.component(.minute, from: natural.startDate) == 0)
        if let expectedTomorrow = cal.date(byAdding: .day, value: 1, to: beforeNatural) {
            #expect(cal.isDate(natural.startDate, inSameDayAs: expectedTomorrow))
        }

        // 2. Org timestamp with heading + task keyword prefix
        let orgRaw = "* " + "TO" + "DO Call Mike <2026-12-24 Thu 14:00>"
        let orgDraft = ScratchbufCalendarDraft.parse(from: orgRaw, referenceDate: refDate)
        #expect(orgDraft.title == "Call Mike <2026-12-24 Thu 14:00>")
        #expect(orgDraft.notes == orgRaw)
        #expect(orgDraft.isAllDay == false)
        let orgComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: orgDraft.startDate)
        #expect(orgComps.year == 2026)
        #expect(orgComps.month == 12)
        #expect(orgComps.day == 24)
        #expect(orgComps.hour == 14)
        #expect(orgComps.minute == 0)
        #expect(orgDraft.endDate.timeIntervalSince(orgDraft.startDate) == ScratchbufCalendarDraft.defaultDuration)

        // 3. Markdown checkbox prefix stripping
        let checkboxDraft = ScratchbufCalendarDraft.parse(from: "- [ ] Pay bill", referenceDate: refDate)
        #expect(checkboxDraft.title == "Pay bill")
        #expect(checkboxDraft.notes == "- [ ] Pay bill")

        // 4. No-date fallback -> next top-of-hour after referenceDate (10:15 -> 11:00..12:00)
        let fallback = ScratchbufCalendarDraft.parse(from: "Buy coffee beans", referenceDate: refDate)
        #expect(fallback.title == "Buy coffee beans")
        #expect(fallback.isAllDay == false)
        let fbComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fallback.startDate)
        #expect(fbComps.year == 2026)
        #expect(fbComps.month == 12)
        #expect(fbComps.day == 21)
        #expect(fbComps.hour == 11)
        #expect(fbComps.minute == 0)
        #expect(fallback.endDate.timeIntervalSince(fallback.startDate) == ScratchbufCalendarDraft.defaultDuration)
    }

    @Test("ScratchbufPreferences presets, editorBehaviorSummary, and dynamic Emacs ;; placeholder reflect active toggles")
    @MainActor
    func preferencesPresetsSummaryAndEmacsPlaceholder() {
        let suiteName = "com.theesfeld.scratchbuf.tests.editor-behavior.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let prefs = ScratchbufPreferences(defaults: defaults)

        // Default mode -> Standard
        #expect(prefs.smartTypingEnabled == true)
        #expect(prefs.dataDetectionEnabled == true)
        #expect(prefs.headingFoldingEnabled == true)
        #expect(prefs.autocorrectEnabled == true)
        #expect(prefs.keyboardToolbarEnabled == true)
        #expect(prefs.calendarHandoffEnabled == false)
        #expect(prefs.isRawPlainTextMode == false)
        #expect(prefs.editorBehaviorSummary == "Standard")

        let defaultPlaceholder = prefs.emptyBufferPlaceholderText(syncActive: false)
        #expect(defaultPlaceholder.hasPrefix(";; This is an iOS scratch buffer.\n;; Active: "))
        #expect(defaultPlaceholder.contains("Markdown"))
        #expect(defaultPlaceholder.contains("Inline '=' Math"))
        #expect(defaultPlaceholder.contains("Folding"))
        #expect(defaultPlaceholder.contains("Smart Typing"))
        #expect(defaultPlaceholder.contains("Links"))
        #expect(defaultPlaceholder.contains("Autocorrect"))
        #expect(defaultPlaceholder.contains("Toolbar"))
        #expect(!defaultPlaceholder.contains("Sync"))
        #expect(!defaultPlaceholder.contains("Calendar"))

        // Custom mode when one behavior toggle is flipped
        prefs.autocorrectEnabled = false
        #expect(prefs.isRawPlainTextMode == false)
        #expect(prefs.editorBehaviorSummary == "Custom")

        // Raw Plain Text preset -> Raw Text + minimal ;; Active: Plain Text placeholder
        prefs.applyRawPlainTextPreset()
        #expect(prefs.formatMode == .none)
        #expect(prefs.ghostMathEnabled == false)
        #expect(prefs.smartTypingEnabled == false)
        #expect(prefs.dataDetectionEnabled == false)
        #expect(prefs.headingFoldingEnabled == false)
        #expect(prefs.autocorrectEnabled == false)
        #expect(prefs.keyboardToolbarEnabled == false)
        #expect(prefs.isRawPlainTextMode == true)
        #expect(prefs.editorBehaviorSummary == "Raw Text")
        #expect(prefs.emptyBufferPlaceholderText(syncActive: false) == ";; This is an iOS scratch buffer.\n;; Active: Plain Text")

        // Restore writing defaults -> back to Standard
        prefs.restoreWritingDefaults()
        #expect(prefs.formatMode == .markdown)
        #expect(prefs.ghostMathEnabled == true)
        #expect(prefs.smartTypingEnabled == true)
        #expect(prefs.dataDetectionEnabled == true)
        #expect(prefs.headingFoldingEnabled == true)
        #expect(prefs.autocorrectEnabled == true)
        #expect(prefs.keyboardToolbarEnabled == true)
        #expect(prefs.isRawPlainTextMode == false)
        #expect(prefs.editorBehaviorSummary == "Standard")

        // Org-Mode + Sync + Calendar mode
        prefs.formatMode = .orgMode
        prefs.calendarHandoffEnabled = true
        let orgPlaceholder = prefs.emptyBufferPlaceholderText(syncActive: true)
        #expect(orgPlaceholder.hasPrefix(";; This is an iOS scratch buffer.\n;; Active: Org-Mode"))
        #expect(orgPlaceholder.contains("Sync"))
        #expect(orgPlaceholder.contains("Calendar"))
    }
}
