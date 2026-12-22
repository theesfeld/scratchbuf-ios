// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Testing
@testable import ScratchbufApp

@Suite("ScratchbufTextUtilities, URL Cleaner, Buffer Tools, Rich Text & v1.3.0 Preferences")
struct ScratchbufTextUtilitiesTests {
    private let bridge = ScratchbufBridge()

    private func makeUTCDate(year: Int, month: Int, day: Int) -> (date: Date, calendar: Calendar) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = DateComponents(year: year, month: month, day: day, hour: 12, minute: 0, second: 0)
        let date = calendar.date(from: components) ?? Date(timeIntervalSince1970: 1_797_854_400)
        return (date, calendar)
    }

    // MARK: - Selection Text Transforms & JSON Validation

    @Test("Applies all 13 ScratchbufSelectionTransform cases and validates JSON cleanly")
    func appliesAllSelectionTransformsAndValidatesJSON() throws {
        #expect(ScratchbufSelectionTransform.allCases.count == 13)

        // Line ordering, deduplication, unwrapping, blank removal
        #expect(
            ScratchbufSelectionTransform.apply(.sortAscending, to: "banana\napple\ncherry")
                == "apple\nbanana\ncherry"
        )
        #expect(
            ScratchbufSelectionTransform.apply(.sortDescending, to: "apple\ncherry\nbanana")
                == "cherry\nbanana\napple"
        )
        #expect(
            ScratchbufSelectionTransform.apply(.deduplicateLines, to: "alpha\nbeta\nalpha\ngamma\nbeta")
                == "alpha\nbeta\ngamma"
        )
        #expect(
            ScratchbufSelectionTransform.apply(.unwrapJoinLines, to: "first line\nsecond line\nthird line")
                == "first line second line third line"
        )
        #expect(
            ScratchbufSelectionTransform.apply(.removeBlankLines, to: "one\n\n   \ntwo\n\t\nthree")
                == "one\ntwo\nthree"
        )

        // Case transforms
        #expect(ScratchbufSelectionTransform.apply(.uppercase, to: "Hello World") == "HELLO WORLD")
        #expect(ScratchbufSelectionTransform.apply(.lowercase, to: "Hello World") == "hello world")
        #expect(ScratchbufSelectionTransform.apply(.titleCase, to: "hello scratch world") == "Hello Scratch World")

        // Prefix toggles (add on plain lines, remove when already prefixed)
        let addedBullets = ScratchbufSelectionTransform.apply(.toggleBulletPrefix, to: "milk\neggs")
        #expect(addedBullets == "- milk\n- eggs")
        #expect(ScratchbufSelectionTransform.apply(.toggleBulletPrefix, to: addedBullets) == "milk\neggs")

        let addedCheckboxes = ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "ship\nverify")
        #expect(addedCheckboxes == "- [ ] ship\n- [ ] verify")
        #expect(ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: addedCheckboxes) == "ship\nverify")

        let addedQuotes = ScratchbufSelectionTransform.apply(.toggleQuotePrefix, to: "line one\nline two")
        #expect(addedQuotes == "> line one\n> line two")
        #expect(ScratchbufSelectionTransform.apply(.toggleQuotePrefix, to: addedQuotes) == "line one\nline two")

        // JSON validation, pretty-print, and minify
        let compactJSON = #"{"a":1,"b":[2,3]}"#
        #expect(ScratchbufSelectionTransform.isValidJSON(compactJSON) == true)
        #expect(ScratchbufSelectionTransform.isValidJSON("[1, 2, 3]") == true)
        #expect(ScratchbufSelectionTransform.isValidJSON("just plain prose") == false)
        #expect(ScratchbufSelectionTransform.isValidJSON("") == false)
        #expect(ScratchbufSelectionTransform.isValidJSON("{broken") == false)

        let prettyJSON = ScratchbufSelectionTransform.apply(.prettyPrintJSON, to: compactJSON)
        #expect(prettyJSON.contains("\n"))
        #expect(ScratchbufSelectionTransform.isValidJSON(prettyJSON) == true)
        let prettyObj = try JSONSerialization.jsonObject(with: Data(prettyJSON.utf8)) as? [String: Any]
        #expect(prettyObj?["a"] as? Int == 1)

        let minifiedJSON = ScratchbufSelectionTransform.apply(.minifyJSON, to: prettyJSON)
        #expect(!minifiedJSON.contains("\n"))
        #expect(ScratchbufSelectionTransform.isValidJSON(minifiedJSON) == true)
        let minifiedObj = try JSONSerialization.jsonObject(with: Data(minifiedJSON.utf8)) as? [String: Any]
        #expect(minifiedObj?["a"] as? Int == 1)
    }

    // MARK: - Tracking Link Cleaner

    @Test("Strips tracking parameters while preserving functional params, fragments, punctuation, and clean URLs")
    func cleansTrackingLinksWithoutCorruptingCleanURLs() {
        let input = """
        Read (https://example.com/post?utm_source=newsletter&id=42&fbclid=abc#comments),
        watch [demo](https://youtu.be/dQw4w9WgXcQ?si=track123&t=90),
        and visit https://example.org/clean?q=swift&page=2.
        Also https://example.net/article?utm_medium=social&gclid=xyz!
        """

        let result = ScratchbufURLCleaner.cleanTrackingLinks(in: input)
        #expect(result.strippedCount == 3)
        #expect(result.cleaned.contains("(https://example.com/post?id=42#comments),"))
        #expect(result.cleaned.contains("[demo](https://youtu.be/dQw4w9WgXcQ?t=90),"))
        #expect(result.cleaned.contains("https://example.org/clean?q=swift&page=2."))
        #expect(result.cleaned.contains("https://example.net/article!"))
        #expect(!result.cleaned.contains("utm_source"))
        #expect(!result.cleaned.contains("fbclid"))
        #expect(!result.cleaned.contains("si="))
        #expect(!result.cleaned.contains("gclid"))
        #expect(!result.cleaned.contains("article?"))

        // Zero false positives on already-clean text & URLs
        let cleanText = "Docs: https://developer.apple.com/documentation/swift?language=swift#overview and notes."
        let cleanResult = ScratchbufURLCleaner.cleanTrackingLinks(in: cleanText)
        #expect(cleanResult.strippedCount == 0)
        #expect(cleanResult.cleaned == cleanText)

        let plainProse = "No links here, just utm_source=foo in plain text."
        let plainResult = ScratchbufURLCleaner.cleanTrackingLinks(in: plainProse)
        #expect(plainResult.strippedCount == 0)
        #expect(plainResult.cleaned == plainProse)
    }

    // MARK: - Block Range, Section Range & Occur Line Filtering

    @Test("Computes blank-line-delimited blockRange and heading sectionRange accurately")
    func computesBlockRangeAndSectionRange() {
        #expect(ScratchbufBufferTools.blockRange(in: "", around: 0) == nil)
        #expect(ScratchbufBufferTools.blockRange(in: "   \n\n\t ", around: 2) == nil)

        let blocks = "First line\nSecond line\n\nMiddle block\nLine 2\n\nLast block"
        let nsBlocks = blocks as NSString

        let firstRange = ScratchbufBufferTools.blockRange(in: blocks, around: 3)
        #expect(firstRange != nil)
        if let firstRange {
            #expect(nsBlocks.substring(with: firstRange) == "First line\nSecond line")
        }

        let middleOffset = nsBlocks.range(of: "Middle").location + 2
        let middleRange = ScratchbufBufferTools.blockRange(in: blocks, around: middleOffset)
        #expect(middleRange != nil)
        if let middleRange {
            #expect(nsBlocks.substring(with: middleRange) == "Middle block\nLine 2")
        }

        let lastOffset = nsBlocks.range(of: "Last").location
        let lastRange = ScratchbufBufferTools.blockRange(in: blocks, around: lastOffset)
        #expect(lastRange != nil)
        if let lastRange {
            #expect(nsBlocks.substring(with: lastRange) == "Last block")
        }

        // Markdown heading sectionRange covers nested children and stops before next sibling
        let mdDoc = """
        # Alpha
        Alpha body
        ## Sub Alpha
        Sub body
        # Beta
        Beta body
        """
        let mdAnalysis = bridge.analyze(
            text: mdDoc,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        #expect(mdAnalysis.headings.count == 3)
        let alphaRange = ScratchbufBufferTools.sectionRange(
            in: mdDoc,
            for: mdAnalysis.headings[0],
            allHeadings: mdAnalysis.headings
        )
        let alphaSection = (mdDoc as NSString).substring(with: alphaRange)
        #expect(alphaSection.contains("# Alpha"))
        #expect(alphaSection.contains("## Sub Alpha"))
        #expect(alphaSection.contains("Sub body"))
        #expect(!alphaSection.contains("# Beta"))

        let betaRange = ScratchbufBufferTools.sectionRange(
            in: mdDoc,
            for: mdAnalysis.headings[2],
            allHeadings: mdAnalysis.headings
        )
        let betaSection = (mdDoc as NSString).substring(with: betaRange)
        #expect(betaSection.contains("# Beta"))
        #expect(betaSection.contains("Beta body"))

        // Org-Mode heading sectionRange
        let orgDoc = """
        * Work
        ** Subtask
        Detail
        * Home
        Groceries
        """
        let orgAnalysis = bridge.analyze(
            text: orgDoc,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        #expect(orgAnalysis.headings.count == 3)
        let workRange = ScratchbufBufferTools.sectionRange(
            in: orgDoc,
            for: orgAnalysis.headings[0],
            allHeadings: orgAnalysis.headings
        )
        let workSection = (orgDoc as NSString).substring(with: workRange)
        #expect(workSection.contains("* Work"))
        #expect(workSection.contains("Detail"))
        #expect(!workSection.contains("* Home"))
    }

    @Test("Filters matching lines with occurMatches using substring queries and openTasks/urls/math chips")
    func filtersLinesWithOccurMatches() {
        let buffer = """
        - [ ] Buy coffee
        - [x] Send invoice
        * TODO Call dentist
        Check https://swift.org for docs
        budget = 45 + 18=
        Plain note about Coffee
        """
        let analysis = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        let nsBuffer = buffer as NSString

        // Case-insensitive substring match + UTF-16 offset verification
        let coffeeMatches = ScratchbufBufferTools.occurMatches(
            in: buffer,
            query: "coffee",
            chip: nil,
            analysis: analysis
        )
        #expect(coffeeMatches.count == 2)
        #expect(coffeeMatches[0].lineNumber == 1)
        #expect(coffeeMatches[0].utf16Offset == 0)
        #expect(coffeeMatches[1].lineNumber == 6)
        #expect(coffeeMatches[1].utf16Offset == nsBuffer.range(of: "Plain note").location)

        // Open tasks chip matches unchecked checkboxes & Org TODO, skips completed [x]
        let taskMatches = ScratchbufBufferTools.occurMatches(
            in: buffer,
            query: "",
            chip: .openTasks,
            analysis: analysis
        )
        #expect(taskMatches.count == 2)
        #expect(taskMatches.contains(where: { $0.text.contains("Buy coffee") }))
        #expect(taskMatches.contains(where: { $0.text.contains("Call dentist") }))
        #expect(!taskMatches.contains(where: { $0.text.contains("Send invoice") }))

        // URLs chip
        let urlMatches = ScratchbufBufferTools.occurMatches(
            in: buffer,
            query: "",
            chip: .urls,
            analysis: analysis
        )
        #expect(urlMatches.count == 1)
        #expect(urlMatches[0].text.contains("https://swift.org"))

        // Math chip
        let mathMatches = ScratchbufBufferTools.occurMatches(
            in: buffer,
            query: "",
            chip: .math,
            analysis: analysis
        )
        #expect(mathMatches.count == 1)
        #expect(mathMatches[0].text.contains("45 + 18="))

        // Combined query + chip intersection
        let combined = ScratchbufBufferTools.occurMatches(
            in: buffer,
            query: "dentist",
            chip: .openTasks,
            analysis: analysis
        )
        #expect(combined.count == 1)
        #expect(combined[0].text.contains("Call dentist"))
    }

    // MARK: - Completed Task Counting & Sweeping

    @Test("Counts and sweeps completed tasks accurately in both Markdown and Org-Mode")
    func countsAndSweepsCompletedTasks() {
        let mdBuffer = """
        # Tasks
        - [ ] Open item
        - [x] Done dash
        - [X] Done upper
        * [x] Done star
        + [x] Done plus
        1. [x] Done numbered
        Keep regular line
        """
        #expect(ScratchbufBufferTools.countCompletedTasks(in: mdBuffer, formatMode: .markdown) == 5)
        let mdSwept = ScratchbufBufferTools.sweepCompletedTasks(in: mdBuffer, formatMode: .markdown)
        #expect(mdSwept.removedCount == 5)
        #expect(mdSwept.sweptLines.count == 5)
        #expect(mdSwept.updated.contains("- [ ] Open item"))
        #expect(mdSwept.updated.contains("Keep regular line"))
        #expect(!mdSwept.updated.contains("Done dash"))
        #expect(!mdSwept.updated.contains("Done numbered"))

        let orgBuffer = """
        * TODO Active project
        * DONE Shipped release
        ** DONE Closed subtask
        - [x] Checked box
        - [ ] Unchecked box
        """
        #expect(ScratchbufBufferTools.countCompletedTasks(in: orgBuffer, formatMode: .orgMode) == 3)
        let orgSwept = ScratchbufBufferTools.sweepCompletedTasks(in: orgBuffer, formatMode: .orgMode)
        #expect(orgSwept.removedCount == 3)
        #expect(orgSwept.sweptLines.count == 3)
        #expect(orgSwept.updated.contains("* TODO Active project"))
        #expect(orgSwept.updated.contains("- [ ] Unchecked box"))
        #expect(!orgSwept.updated.contains("Shipped release"))
        #expect(!orgSwept.updated.contains("Closed subtask"))

        // No completed tasks -> no-op
        let noDone = "- [ ] Still open\nNotes"
        let noop = ScratchbufBufferTools.sweepCompletedTasks(in: noDone, formatMode: .markdown)
        #expect(noop.removedCount == 0)
        #expect(noop.sweptLines.isEmpty)
        #expect(noop.updated == noDone)
    }

    // MARK: - Daily Date Dividers & Capture Insertion (Append vs Prepend)

    @Test("Formats daily date headings, detects existing dividers, and inserts captures cleanly")
    func formatsDailyDividersAndInsertsCapturedText() {
        let (date, calendar) = makeUTCDate(year: 2026, month: 12, day: 21)

        #expect(
            ScratchbufBufferTools.dailyDateHeading(for: date, formatMode: .markdown, calendar: calendar)
                == "## 2026-12-21"
        )
        #expect(
            ScratchbufBufferTools.dailyDateHeading(for: date, formatMode: .orgMode, calendar: calendar)
                == "* 2026-12-21"
        )
        #expect(
            ScratchbufBufferTools.dailyDateHeading(for: date, formatMode: .none, calendar: calendar)
                == "--- 2026-12-21 ---"
        )

        #expect(ScratchbufBufferTools.bufferContainsDailyDivider("## 2026-12-21\nHello", for: date, calendar: calendar) == true)
        #expect(ScratchbufBufferTools.bufferContainsDailyDivider("* 2026-12-21\nHello", for: date, calendar: calendar) == true)
        #expect(ScratchbufBufferTools.bufferContainsDailyDivider("--- 2026-12-21 ---\nHello", for: date, calendar: calendar) == true)
        #expect(ScratchbufBufferTools.bufferContainsDailyDivider("## 2026-12-20\nOld", for: date, calendar: calendar) == false)

        // Append without divider
        let appended = ScratchbufBufferTools.insertCapturedText(
            "New note",
            into: "Existing",
            prepend: false,
            dailyDivider: false,
            formatMode: .markdown,
            date: date,
            calendar: calendar
        )
        #expect(appended.hasPrefix("Existing"))
        #expect(appended.hasSuffix("New note"))

        // Prepend without divider
        let prepended = ScratchbufBufferTools.insertCapturedText(
            "Top note",
            into: "Existing",
            prepend: true,
            dailyDivider: false,
            formatMode: .markdown,
            date: date,
            calendar: calendar
        )
        #expect(prepended.hasPrefix("Top note"))
        #expect(prepended.hasSuffix("Existing"))

        // Append with daily divider deduplicates on second capture
        let firstAppend = ScratchbufBufferTools.insertCapturedText(
            "Morning item",
            into: "## 2026-12-20\nYesterday",
            prepend: false,
            dailyDivider: true,
            formatMode: .markdown,
            date: date,
            calendar: calendar
        )
        #expect(firstAppend.contains("## 2026-12-21"))
        #expect(firstAppend.contains("Morning item"))

        let secondAppend = ScratchbufBufferTools.insertCapturedText(
            "Afternoon item",
            into: firstAppend,
            prepend: false,
            dailyDivider: true,
            formatMode: .markdown,
            date: date,
            calendar: calendar
        )
        #expect(secondAppend.components(separatedBy: "## 2026-12-21").count == 2)
        #expect(secondAppend.hasSuffix("Afternoon item"))

        // Prepend with daily divider places captures right below today's heading without duplicating it
        let firstPrepend = ScratchbufBufferTools.insertCapturedText(
            "First capture",
            into: "## 2026-12-20\nOlder entry",
            prepend: true,
            dailyDivider: true,
            formatMode: .markdown,
            date: date,
            calendar: calendar
        )
        #expect(firstPrepend.hasPrefix("## 2026-12-21"))
        let secondPrepend = ScratchbufBufferTools.insertCapturedText(
            "Second capture",
            into: firstPrepend,
            prepend: true,
            dailyDivider: true,
            formatMode: .markdown,
            date: date,
            calendar: calendar
        )
        #expect(secondPrepend.hasPrefix("## 2026-12-21"))
        #expect(secondPrepend.components(separatedBy: "## 2026-12-21").count == 2)
        let secondPos = (secondPrepend as NSString).range(of: "Second capture").location
        let firstPos = (secondPrepend as NSString).range(of: "First capture").location
        let dividerPos = (secondPrepend as NSString).range(of: "## 2026-12-21").location
        #expect(dividerPos < secondPos)
        #expect(secondPos < firstPos)
    }

    // MARK: - Rich Text Builder (RTF & HTML)

    @Test("Builds non-empty RTF and HTML rich-text output for Markdown and Org-Mode")
    func buildsRichTextForMarkdownAndOrgMode() {
        let mdSample = """
        # Release Notes
        Ship **bold**, *italic*, `code`, ~~old~~, and [Swift](https://swift.org).
        - [ ] Verify build
        """
        let mdAnalysis = bridge.analyze(
            text: mdSample,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        let mdRich = ScratchbufRichTextBuilder.buildRichText(
            from: mdSample,
            formatMode: .markdown,
            analysis: mdAnalysis
        )
        #expect(!mdRich.plainText.isEmpty)
        #if canImport(UIKit)
        #expect(mdRich.rtfData != nil)
        #expect((mdRich.rtfData?.count ?? 0) > 0)
        if let rtfData = mdRich.rtfData, let rtfString = String(data: rtfData, encoding: .utf8) {
            #expect(rtfString.hasPrefix("{\\rtf"))
        }
        #expect(mdRich.htmlData != nil)
        #expect((mdRich.htmlData?.count ?? 0) > 0)
        if let htmlData = mdRich.htmlData, let htmlString = String(data: htmlData, encoding: .utf8) {
            #expect(htmlString.localizedCaseInsensitiveContains("<html"))
            #expect(htmlString.contains("Release Notes"))
        }
        #endif

        let orgSample = """
        * Project Plan
        Review *bold*, /italic/, ~code~, and [[https://orgmode.org][Org Mode]].
        """
        let orgAnalysis = bridge.analyze(
            text: orgSample,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        let orgRich = ScratchbufRichTextBuilder.buildRichText(
            from: orgSample,
            formatMode: .orgMode,
            analysis: orgAnalysis
        )
        #expect(!orgRich.plainText.isEmpty)
        #if canImport(UIKit)
        #expect(orgRich.rtfData != nil)
        #expect((orgRich.rtfData?.count ?? 0) > 0)
        #expect(orgRich.htmlData != nil)
        #expect((orgRich.htmlData?.count ?? 0) > 0)
        #endif
    }

    // MARK: - v1.3.0 Preferences Defaults, Presets & Placeholder

    @Test("Verifies v1.3.0 ScratchbufPreferences defaults, persistence, Raw Plain Text preset, restore, and placeholder")
    @MainActor
    func preferencesDefaultsPresetsAndPlaceholder() {
        let suiteName = "com.theesfeld.scratchbuf.tests.v130-prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = ScratchbufPreferences(defaults: defaults)

        // Locked defaults for v1.3.0 toggles
        #expect(prefs.textTransformsEnabled == true)
        #expect(prefs.blockSectionActionsEnabled == true)
        #expect(prefs.occurFilterEnabled == false)
        #expect(prefs.arrangeAndSweepTasksEnabled == false)
        #expect(prefs.copyRichTextEnabled == false)
        #expect(prefs.cleanTrackingLinksEnabled == false)
        #expect(prefs.dailyDateDividerEnabled == false)
        #expect(prefs.prependCapturesEnabled == false)
        #expect(prefs.cameraTextScanEnabled == true)
        #expect(prefs.biometricLockEnabled == false)
        #expect(prefs.keepScreenAwakeEnabled == false)
        #expect(prefs.editorBehaviorSummary == "Standard")
        #expect(prefs.isRawPlainTextMode == false)

        // Enable optional features and confirm Custom summary, placeholder labels, and UserDefaults persistence
        prefs.occurFilterEnabled = true
        prefs.cleanTrackingLinksEnabled = true
        prefs.dailyDateDividerEnabled = true
        prefs.prependCapturesEnabled = true
        prefs.biometricLockEnabled = true
        prefs.keepScreenAwakeEnabled = true
        #expect(prefs.editorBehaviorSummary == "Custom")

        let customPlaceholder = prefs.emptyBufferPlaceholderText(syncActive: false)
        #expect(customPlaceholder.hasPrefix(";; This is an iOS scratch buffer.\n;; Active: "))
        #expect(customPlaceholder.contains("Occur"))
        #expect(customPlaceholder.contains("Clean Links"))
        #expect(customPlaceholder.contains("Daily Divider"))
        #expect(customPlaceholder.contains("Prepend"))
        #expect(customPlaceholder.contains("Locked"))

        let reloaded = ScratchbufPreferences(defaults: defaults)
        #expect(reloaded.occurFilterEnabled == true)
        #expect(reloaded.cleanTrackingLinksEnabled == true)
        #expect(reloaded.dailyDateDividerEnabled == true)
        #expect(reloaded.prependCapturesEnabled == true)
        #expect(reloaded.biometricLockEnabled == true)
        #expect(reloaded.keepScreenAwakeEnabled == true)

        // Raw Plain Text preset disables writing/tool/capture toggles but leaves device/privacy/system toggles untouched
        prefs.applyRawPlainTextPreset()
        #expect(prefs.formatMode == .none)
        #expect(prefs.ghostMathEnabled == false)
        #expect(prefs.smartTypingEnabled == false)
        #expect(prefs.dataDetectionEnabled == false)
        #expect(prefs.headingFoldingEnabled == false)
        #expect(prefs.autocorrectEnabled == false)
        #expect(prefs.keyboardToolbarEnabled == false)
        #expect(prefs.textTransformsEnabled == false)
        #expect(prefs.blockSectionActionsEnabled == false)
        #expect(prefs.occurFilterEnabled == false)
        #expect(prefs.arrangeAndSweepTasksEnabled == false)
        #expect(prefs.copyRichTextEnabled == false)
        #expect(prefs.cleanTrackingLinksEnabled == false)
        #expect(prefs.dailyDateDividerEnabled == false)
        #expect(prefs.prependCapturesEnabled == false)
        #expect(prefs.isRawPlainTextMode == true)
        #expect(prefs.editorBehaviorSummary == "Raw Text")

        // Preserved device/privacy/integration preferences
        #expect(prefs.biometricLockEnabled == true)
        #expect(prefs.keepScreenAwakeEnabled == true)
        #expect(prefs.cameraTextScanEnabled == true)
        #expect(prefs.hapticsEnabled == true)
        #expect(prefs.spotlightIndexingEnabled == true)

        // Restore writing defaults returns to Standard
        prefs.restoreWritingDefaults()
        #expect(prefs.formatMode == .markdown)
        #expect(prefs.ghostMathEnabled == true)
        #expect(prefs.textTransformsEnabled == true)
        #expect(prefs.blockSectionActionsEnabled == true)
        #expect(prefs.occurFilterEnabled == false)
        #expect(prefs.arrangeAndSweepTasksEnabled == false)
        #expect(prefs.copyRichTextEnabled == false)
        #expect(prefs.cleanTrackingLinksEnabled == false)
        #expect(prefs.dailyDateDividerEnabled == false)
        #expect(prefs.prependCapturesEnabled == false)
        #expect(prefs.isRawPlainTextMode == false)
        #expect(prefs.editorBehaviorSummary == "Standard")
    }

    // MARK: - v1.3.1 Regression Tests (Rich Text, Org URL Cleaner, Bare Checkboxes, Gregorian Calendar, OPT Scans)

    @Test("ScratchbufRichTextBuilder preserves bare URLs, math expressions, and Org checkboxes/indented bullets")
    func richTextBuilderPreservesURLsMathAndOrgCheckboxes() {
        let orgInput = """
        * Heading One
        * [ ] Top checkbox
          * [ ] Indented subtask
          * Indented bullet
        Visit https://orgmode.org/manual/index.html
        Math: 1 + 2 + 3 and a = b = c and 2 * 3 * 4
        Mismatch: ~not-code=
        Valid: *bold*, /italic/, ~tilde~, =verbatim=, +struck+, [[https://orgmode.org][Org]]
        """
        let orgAnalysis = bridge.analyze(
            text: orgInput,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        let orgRich = ScratchbufRichTextBuilder.buildRichText(
            from: orgInput,
            formatMode: .orgMode,
            analysis: orgAnalysis
        )
        let orgHTML = orgRich.htmlData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        #expect(orgHTML.contains("<h1>Heading One</h1>"))
        #expect(!orgHTML.contains("<h1>[ ] Top checkbox</h1>"))
        #expect(!orgHTML.contains("<h1>[ ] Indented subtask</h1>"))
        #expect(!orgHTML.contains("<h1>Indented bullet</h1>"))
        #expect(orgHTML.contains("<li>☐ Top checkbox</li>"))
        #expect(orgHTML.contains("<li>☐ Indented subtask</li>"))
        #expect(orgHTML.contains("<li>Indented bullet</li>"))
        #expect(orgHTML.contains("https://orgmode.org/manual/index.html"))
        #expect(!orgHTML.contains("<em>orgmode.org</em>"))
        #expect(orgHTML.contains("1 + 2 + 3"))
        #expect(!orgHTML.contains("<del> 2 </del>"))
        #expect(orgHTML.contains("a = b = c"))
        #expect(!orgHTML.contains("<code> b </code>"))
        #expect(orgHTML.contains("2 * 3 * 4"))
        #expect(!orgHTML.contains("<strong> 3 </strong>"))
        #expect(orgHTML.contains("~not-code="))
        #expect(orgHTML.contains("<strong>bold</strong>"))
        #expect(orgHTML.contains("<em>italic</em>"))
        #expect(orgHTML.contains("<code>tilde</code>"))
        #expect(orgHTML.contains("<code>verbatim</code>"))
        #expect(orgHTML.contains("<del>struck</del>"))
        #expect(orgHTML.contains("<a href=\"https://orgmode.org\">Org</a>"))

        let mdInput = "Multiply 2 * 3 * 4 and keep **bold** and *italic* and https://example.com/a*b*c"
        let mdAnalysis = bridge.analyze(
            text: mdInput,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        let mdRich = ScratchbufRichTextBuilder.buildRichText(
            from: mdInput,
            formatMode: .markdown,
            analysis: mdAnalysis
        )
        let mdHTML = mdRich.htmlData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        #expect(mdHTML.contains("2 * 3 * 4"))
        #expect(!mdHTML.contains("<em> 3 </em>"))
        #expect(mdHTML.contains("<strong>bold</strong>"))
        #expect(mdHTML.contains("<em>italic</em>"))
        #expect(mdHTML.contains("https://example.com/a*b*c"))
    }

    @Test("ScratchbufURLCleaner cleans labeled Org links while preserving IPv6 and query brackets")
    func urlCleanerCleansLabeledOrgLinksAndPreservesBrackets() {
        let orgLabeled = "See [[https://example.com/post?utm_source=x&id=1][Article]] now"
        let cleanedOrg = ScratchbufURLCleaner.cleanTrackingLinks(in: orgLabeled)
        #expect(cleanedOrg.strippedCount == 1)
        #expect(cleanedOrg.cleaned == "See [[https://example.com/post?id=1][Article]] now")

        let brackets = "Local http://[::1]:8080/p?utm_source=x&ok=1 and https://example.com/s?a[]=1&utm_medium=y"
        let cleanedBrackets = ScratchbufURLCleaner.cleanTrackingLinks(in: brackets)
        #expect(cleanedBrackets.strippedCount == 2)
        #expect(cleanedBrackets.cleaned.contains("http://[::1]:8080/p?ok=1"))
        #expect(
            cleanedBrackets.cleaned.contains("https://example.com/s?a[]=1")
                || cleanedBrackets.cleaned.contains("https://example.com/s?a%5B%5D=1")
        )
        #expect(!cleanedBrackets.cleaned.contains("utm_medium"))
    }

    @Test("toggleCheckboxPrefix handles bare empty checkbox markers without duplicating prefixes")
    func toggleCheckboxPrefixHandlesBareCheckboxLinesWithoutDuplication() {
        #expect(ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "- [ ]") == "")
        #expect(ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "- [x]") == "")
        #expect(ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "* [ ]") == "")
        #expect(ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "[ ]") == "")
        #expect(ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "  - [-]") == "  ")

        let mixed = ScratchbufSelectionTransform.apply(.toggleCheckboxPrefix, to: "- [ ]\nBuy milk")
        #expect(mixed == "- [ ]\n- [ ] Buy milk")
    }

    @Test("Daily date divider helpers default to Gregorian ISO year")
    func dailyDateDividerDefaultsToGregorianCalendar() {
        let (date, _) = makeUTCDate(year: 2026, month: 12, day: 21)
        let heading = ScratchbufBufferTools.dailyDateHeading(for: date, formatMode: .markdown)
        // Allow ±1 day across local timezones around 2026-12-21T12:00Z, while verifying Gregorian 2026-12-2x year
        #expect(heading.hasPrefix("## 2026-12-2"))
        #expect(ScratchbufBufferTools.bufferContainsDailyDivider("\(heading)\nNote", for: date) == true)

        let inserted = ScratchbufBufferTools.insertCapturedText(
            "Captured",
            into: "Old",
            prepend: true,
            dailyDivider: true,
            formatMode: .markdown,
            date: date
        )
        #expect(inserted.hasPrefix(heading))
    }

    @Test("Zero-allocation countCompletedTasks matches sweepCompletedTasks across edge cases")
    func zeroAllocCountCompletedTasksMatchesSweepCompletedTasks() {
        let sample = [
            "- [x] basic lower",
            "- [X] basic upper",
            "  \t- [x] indented",
            "* [x] star",
            "+ [X] plus",
            "1. [x] numbered",
            "42.\t[X]\ttabbed",
            "[x] bare checked",
            "[X]",
            "- [x]",
            "- [x]\r",
            "- [ ] open",
            "- [-] partial",
            "- [x]nospace",
            "1.[x] nospace",
            "* DONE org done",
            "*** DONE\torg done tab",
            "* DONE",
            "* DONE\r",
            "* DONEnotspace",
            "  * DONE indented not heading",
            "* TODO org open",
            "",
            "Plain prose line",
        ].joined(separator: "\n")

        for mode in [ScratchbufFormatMode.markdown, .orgMode, .none] {
            let counted = ScratchbufBufferTools.countCompletedTasks(in: sample, formatMode: mode)
            let swept = ScratchbufBufferTools.sweepCompletedTasks(in: sample, formatMode: mode)
            #expect(counted == swept.removedCount)
        }

        // Verify expected exact counts
        #expect(ScratchbufBufferTools.countCompletedTasks(in: sample, formatMode: .markdown) == 11)
        #expect(ScratchbufBufferTools.countCompletedTasks(in: sample, formatMode: .orgMode) == 15)
        #expect(ScratchbufBufferTools.countCompletedTasks(in: sample, formatMode: .none) == 11)
    }

    @Test("occurMatches URLs chip uses linear monotonic link scan accurately across multiple links")
    func occurMatchesURLsChipHandlesMultipleLinksLinearly() {
        let doc = """
        Intro line
        See [One](https://one.example) here
        Middle plain line
        And [Two](https://two.example) plus [Three](https://three.example)
        Tail plain line
        Bare https://four.example
        """
        let analysis = bridge.analyze(
            text: doc,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        let matches = ScratchbufBufferTools.occurMatches(in: doc, query: "", chip: .urls, analysis: analysis)
        #expect(matches.map(\.lineNumber) == [2, 4, 6])

        let filtered = ScratchbufBufferTools.occurMatches(in: doc, query: "Three", chip: .urls, analysis: analysis)
        #expect(filtered.map(\.lineNumber) == [4])
    }
}
