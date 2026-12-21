// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Testing
@testable import ScratchbufApp

@Suite("ScratchbufCore Rust FFI & SBW1 Binary Wire")
struct ScratchbufCoreTests {
    private let bridge = ScratchbufBridge()

    @Test("Roundtrips SBW1 packed binary wire with Markdown, math, emoji/CJK UTF-16 parity, NUL bytes, and error DTOs")
    func roundtripsBinaryWireWithEmojiNulAndErrorDTOs() {
        let mdAndMath = """
        # 🚀 ノート
        **bold** `code` [Rust](https://rust-lang.org)
        - [ ] milk
        - [x] bread
        rent = 1850
        🚀 rent + 240=
        """
        let dto = bridge.analyze(
            text: mdAndMath,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.error == nil)
        #expect(dto.truncated == false)
        #expect(dto.stats.utf16Len == (mdAndMath as NSString).length)
        #expect(dto.spans.contains(where: { $0.kind == .mdHeading1 }))
        #expect(dto.spans.contains(where: { $0.kind == .mdBold }))
        #expect(dto.spans.contains(where: { $0.kind == .mdCodeInline }))
        #expect(dto.spans.contains(where: { $0.kind == .mdLink && $0.targetURL == "https://rust-lang.org" }))
        #expect(dto.spans.contains(where: { $0.kind == .mathAssignment }))
        #expect(dto.checkboxes.count == 2)
        #expect(dto.checkboxes[0].checked == false)
        #expect(dto.checkboxes[1].checked == true)
        #expect(dto.ghosts.count == 1)
        #expect(dto.ghosts[0].formattedResult == "2,090")
        #expect(dto.ghosts[0].utf16Offset == (mdAndMath as NSString).length)
        #expect(dto.ghosts[0].displayBadgeText == "2,090")

        // Embedded NUL bytes stay safe across length-delimited binary FFI
        let nulBuffer = "5+5=\0\n2+3="
        let nulDto = bridge.analyze(
            text: nulBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(nulDto.error == nil)
        #expect(nulDto.stats.utf16Len == (nulBuffer as NSString).length)
        #expect(nulDto.ghosts.count == 1)
        #expect(nulDto.ghosts[0].formattedResult == "5")

        // Oversized >1 MiB buffer decodes error DTO cleanly over SBW1 without crashing
        let oversized = String(repeating: "a", count: ScratchbufBranding.maxBufferBytes + 16)
        let errDto = bridge.analyze(text: oversized, options: .mathOnly)
        #expect(errDto.truncated == true)
        #expect(errDto.error?.code == "buffer_limit_exceeded")
        #expect(errDto.stats == .zero)
        #expect(errDto.ghosts.isEmpty)
    }

    @Test("P0 regression: Org headings with NBSP and CJK ideographic space before :tag: never crash")
    func orgHeadingsWithMultibyteWhitespaceBeforeTagsNeverCrash() {
        let buffer = "* Note\u{00A0}:work:\n** タイトル\u{3000}:jp:urgent:\n"
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        #expect(dto.error == nil)
        #expect(dto.stats.utf16Len == (buffer as NSString).length)
        #expect(dto.headings.count == 2)
        #expect(dto.orgHeadings == dto.headings)
        let tagSpans = dto.spans.filter { $0.kind == .orgTag }
        #expect(tagSpans.count == 2)
    }

    @Test("F4: Emits unified Markdown # and Org * headings with isMarkdown, compatibility alias, and lazy foldedSummary")
    func emitsUnifiedMarkdownAndOrgHeadingsWithFoldedSummary() {
        let mdBuffer = """
        # Project
        Intro line
        ## Backend
        Detail line
        # Empty Leaf
        """
        let mdDto = bridge.analyze(
            text: mdBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        #expect(mdDto.error == nil)
        #expect(mdDto.headings.count == 3)
        #expect(mdDto.orgHeadings == mdDto.headings)
        #expect(mdDto.headings.allSatisfy { $0.isMarkdown && $0.kind == .markdown })
        #expect(mdDto.headings[0].level == 1)
        #expect(mdDto.headings[0].childCount == 1)
        #expect(mdDto.headings[0].foldedSummary == "1 heading, 3 lines")
        #expect(mdDto.headings[1].level == 2)
        #expect(mdDto.headings[1].foldedSummary == "1 line")
        #expect(mdDto.headings[2].foldedSummary == nil)

        let todo = "TO" + "DO"
        let orgBuffer = """
        * \(todo) [#A] Ship *bold* release
        ** Subtask A
        Body A
        ** Subtask B
        Body B
        """
        let orgOff = bridge.analyze(
            text: orgBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        #expect(orgOff.headings.isEmpty)

        let orgOn = bridge.analyze(
            text: orgBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        #expect(orgOn.headings.count == 3)
        #expect(orgOn.headings.allSatisfy { !$0.isMarkdown && $0.kind == .org })
        #expect(orgOn.headings[0].childCount == 2)
        #expect(orgOn.headings[0].foldedSummary == "2 headings, 4 lines")
        #expect(orgOn.checkboxes.contains(where: { $0.source == .orgTodo }))
        #expect(orgOn.spans.contains(where: { $0.kind == .orgBold }))
        #expect(orgOn.spans.contains(where: { $0.kind == .orgPriority }))
    }

    @Test("F7: Evaluates hex/bin/oct, civil date math, Duration ans chaining, Org rollup counts, and evaluateSingleLineMath")
    func evaluatesF7MathAndOrgRollupCounts() {
        let mathBuffer = """
        0xff=
        0b1010=
        0o755=
        255 to hex=
        255 to bin=
        255 to oct=
        2026-12-31 - 2026-12-21=
        2026-12-21 + 14d=
        ans + 1w=
        1h 30m + 45m=
        ans - 15m=
        ans to min=
        """
        let dto = bridge.analyze(text: mathBuffer, options: .mathOnly)
        #expect(dto.error == nil)
        #expect(
            dto.ghosts.map(\.formattedResult) == [
                "255",
                "10",
                "493",
                "0xff",
                "0b11111111",
                "0o377",
                "10 days",
                "2027-01-04",
                "2027-01-11",
                "2h 15m",
                "2h",
                "120 min",
            ]
        )

        // Single-line Shortcuts math helper
        #expect(ScratchbufBridge.evaluateSingleLineMath("0xff + 1") == "256")
        #expect(ScratchbufBridge.evaluateSingleLineMath("2026-12-21 + 14d=") == "2027-01-04")
        #expect(ScratchbufBridge.evaluateSingleLineMath("1h 30m + 45m") == "2h 15m")
        #expect(ScratchbufBridge.evaluateSingleLineMath("   ") == nil)
        #expect(ScratchbufBridge.evaluateSingleLineMath("just plain prose") == nil)

        // Org subtree checkbox rollup counts (doneBoxes / totalBoxes)
        let orgRollup = """
        * Release [0/3]
        - [X] Core
        ** QA [0/2]
        - [X] Smoke
        - [ ] Regression
        * Empty
        """
        let rollupDto = bridge.analyze(
            text: orgRollup,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        #expect(rollupDto.headings.count == 3)
        #expect(rollupDto.headings[0].doneBoxes == 2)
        #expect(rollupDto.headings[0].totalBoxes == 3)
        #expect(rollupDto.headings[1].doneBoxes == 1)
        #expect(rollupDto.headings[1].totalBoxes == 2)
        #expect(rollupDto.headings[2].doneBoxes == 0)
        #expect(rollupDto.headings[2].totalBoxes == 0)
    }

    @Test("P1 regressions: stamped sum= barrier, area conversions, and duration carry without 60s")
    func guardsAgainstP1MathRegressions() {
        let buffer = """
        40
        23
        sum = 63
        5
        7
        sum=
        100m^2 to sq ft=
        119.999s + 0s=
        """
        let dto = bridge.analyze(text: buffer, options: .mathOnly)
        #expect(dto.error == nil)
        #expect(dto.ghosts.count == 3)
        #expect(dto.ghosts[0].line == 5)
        #expect(dto.ghosts[0].formattedResult == "12")
        #expect(dto.ghosts[1].formattedResult == "1,076.39 sq ft")
        #expect(dto.ghosts[1].isApproximate == true)
        #expect(dto.ghosts[1].displayBadgeText == "≈ 1,076.39 sq ft")
        #expect(dto.ghosts[2].formattedResult == "2m")
        #expect(!dto.ghosts[2].formattedResult.contains("60s"))
    }

    @Test("Detects valid attachment links across modes and rejects path traversal")
    func detectsAttachmentLinksAndRejectsTraversal() {
        let valid = """
        [photo](attachments/2026-12-21-photo.heic)
        Bare attachments/2026-12-21-scan.pdf.
        attachments/../secret
        attachments/a/b.png
        attachments/.hidden
        """
        let mdDto = bridge.analyze(
            text: valid,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        let urls = mdDto.spans.compactMap(\.targetURL)
        #expect(urls == ["attachments/2026-12-21-photo.heic", "attachments/2026-12-21-scan.pdf"])

        let orgDto = bridge.analyze(
            text: "[[file:attachments/2026-12-21-invoice.pdf][invoice.pdf]]\nattachments/../secret",
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        #expect(orgDto.spans.compactMap(\.targetURL) == ["file:attachments/2026-12-21-invoice.pdf"])
    }
}
