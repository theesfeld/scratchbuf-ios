// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Testing
@testable import ScratchbufApp

@Suite("ScratchbufCore Rust FFI & Analysis")
struct ScratchbufCoreTests {
    private let bridge = ScratchbufBridge()

    @Test("Evaluates everyday arithmetic, percentages, variables, and units")
    func evaluatesEverydayMath() {
        let buffer = """
        rent = 1850
        rent + 240=
        200 + 15%=
        60 mph to km/h=
        """
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.ghosts.count == 3)
        #expect(dto.ghosts[0].formattedResult == "2,090")
        #expect(dto.ghosts[1].formattedResult == "230")
        #expect(dto.ghosts[2].formattedResult.contains("96.56"))
    }

    @Test("Evaluates bullet math, unary exponent precedence, currency, suffixes, ans chaining, and vertical sum")
    func evaluatesV11MathEnhancements() {
        let buffer = """
        - 45 + 18=
        -2^2=
        (-2)^2=
        $45 + $18=
        150k / 12=
        total = 45 + 18=
        ans + 10=
        10 + 5 = 15
        ans * 3=
        """
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        let results = dto.ghosts.map(\.formattedResult)
        #expect(results == ["63", "-4", "4", "$63", "12,500", "63", "73", "45"])
        #expect(dto.spans.contains(where: { $0.kind == .mathAssignment }))

        let sumBuffer = """
        # Groceries
        - coffee $5.50
        - lunch $14.50
        rent: $1,850
        sum=
        """
        let sumDto = bridge.analyze(
            text: sumBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(sumDto.ghosts.count == 1)
        #expect(sumDto.ghosts[0].formattedResult == "$1,870")
    }

    @Test("Evaluates compound durations, binary data units, and high-precision small metric units")
    func evaluatesDurationsDataAndSmallUnits() {
        let buffer = """
        1h 30m + 45m=
        1 GB to MB=
        1 mm to m=
        """
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.ghosts.count == 3)
        #expect(dto.ghosts[0].formattedResult == "2h 15m")
        #expect(dto.ghosts[1].formattedResult == "1,024 MB")
        #expect(dto.ghosts[2].formattedResult == "0.001 m")
        #expect(dto.ghosts[2].isApproximate == false)
    }

    @Test("Handles embedded NUL bytes safely across length-delimited FFI")
    func handlesEmbeddedNulSafely() {
        let buffer = "5+5=\0\n2+3="
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.error == nil)
        #expect(dto.stats.utf16Len == (buffer as NSString).length)
        #expect(dto.ghosts.count == 1)
        #expect(dto.ghosts[0].formattedResult == "5")
    }

    @Test("Never false-triggers ghost math on URLs or prose")
    func guardsAgainstProseFalsePositives() {
        let buffer = """
        https://example.com/search?q=1+2=
        Dinner 12-4=
        status = active
        a == b
        """
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.ghosts.isEmpty)
    }

    @Test("Reports exact UTF-16 offsets across surrogate-pair emoji")
    func computesExactUTF16OffsetsWithEmoji() {
        let buffer = "🚀 5+5="
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.ghosts.count == 1)
        let ghost = dto.ghosts[0]
        #expect(ghost.utf16Offset == (buffer as NSString).length)
        #expect(ghost.formattedResult == "10")
    }

    @Test("Detects Markdown headings, inline spans, links with targetURL, and tappable checkboxes")
    func detectsMarkdownSpansAndCheckboxes() {
        let buffer = """
        # Notes
        **bold** and `code` and [Rust](https://rust-lang.org)
        - [ ] milk
        - [x] bread
        """
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(dto.spans.contains(where: { $0.kind == .mdHeading1 }))
        #expect(dto.spans.contains(where: { $0.kind == .mdBold }))
        #expect(dto.spans.contains(where: { $0.kind == .mdCodeInline }))
        #expect(dto.spans.contains(where: {
            $0.kind == .mdLink && $0.targetURL == "https://rust-lang.org"
        }))
        #expect(dto.checkboxes.count == 2)
        #expect(dto.checkboxes[0].checked == false)
        #expect(dto.checkboxes[1].checked == true)
    }

    @Test("Keeps Org headings completely inert when Org-Mode is OFF, active with inline & blocks when ON")
    func respectsOrgModeToggleAndRichOrgSpans() {
        let todo = "TO" + "DO"
        let buffer = """
        * \(todo) [#A] Ship *bold* release
        ** Subtask
        #+BEGIN_SRC swift
        let x = 1
        #+END_SRC
        Body line
        """
        let off = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )
        #expect(off.orgHeadings.isEmpty)

        let on = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: true
            )
        )
        #expect(on.orgHeadings.count == 2)
        #expect(on.orgHeadings[0].level == 1)
        #expect(on.orgHeadings[0].childCount == 1)
        #expect(on.checkboxes.contains(where: { $0.source == .orgTodo }))
        #expect(on.spans.contains(where: { $0.kind == .orgBold }))
        #expect(on.spans.contains(where: { $0.kind == .orgPriority }))
        #expect(on.spans.contains(where: { $0.kind == .orgBlock }))
        #expect(!on.spans.contains(where: { $0.kind == .mdItalic }))
    }

    @Test("Detects attachment links across Plain Text, Markdown, and Org modes and rejects traversal")
    func detectsAttachmentLinksAcrossAllModesAndRejectsTraversal() {
        let plainBuffer = """
        See attachments/2026-12-21-photo.heic.
        Also file:attachments/2026-12-21-scan.pdf,
        """
        let plainDto = bridge.analyze(
            text: plainBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        #expect(plainDto.spans.contains(where: {
            $0.kind == .mdLink && $0.targetURL == "attachments/2026-12-21-photo.heic"
        }))
        #expect(plainDto.spans.contains(where: {
            $0.kind == .mdLink && $0.targetURL == "attachments/2026-12-21-scan.pdf"
        }))

        let mdBuffer = """
        [photo 14:30](attachments/2026-12-21-1430-photo.heic)
        ![diagram](attachments/2026-12-21-diagram.png)
        Bare attachments/2026-12-21-bare.jpg.
        """
        let mdDto = bridge.analyze(
            text: mdBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: false
            )
        )
        #expect(mdDto.spans.contains(where: {
            $0.kind == .mdLink && $0.targetURL == "attachments/2026-12-21-1430-photo.heic"
        }))
        #expect(mdDto.spans.contains(where: {
            $0.kind == .mdLink && $0.targetURL == "attachments/2026-12-21-diagram.png"
        }))
        #expect(mdDto.spans.contains(where: {
            $0.kind == .mdLink && $0.targetURL == "attachments/2026-12-21-bare.jpg"
        }))

        let orgBuffer = """
        [[file:attachments/2026-12-21-invoice.pdf][invoice.pdf]]
        Compare attachments/2026-12-21-a.heic and attachments/2026-12-21-b.heic.
        """
        let orgDto = bridge.analyze(
            text: orgBuffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: false
            )
        )
        #expect(orgDto.spans.contains(where: {
            $0.kind == .orgLink && $0.targetURL == "file:attachments/2026-12-21-invoice.pdf"
        }))
        #expect(orgDto.spans.contains(where: {
            $0.kind == .orgLink && $0.targetURL == "attachments/2026-12-21-a.heic"
        }))
        #expect(orgDto.spans.contains(where: {
            $0.kind == .orgLink && $0.targetURL == "attachments/2026-12-21-b.heic"
        }))
        #expect(!orgDto.spans.contains(where: { $0.kind == .orgItalic }))

        let traversalBuffer = """
        attachments/../secret
        attachments/a/b.png
        attachments/.hidden
        """
        for opts in [
            ScratchbufAnalyzeOptionsDTO(markdownEnabled: false, orgModeEnabled: false, ghostMathEnabled: false),
            ScratchbufAnalyzeOptionsDTO(markdownEnabled: true, orgModeEnabled: false, ghostMathEnabled: false),
            ScratchbufAnalyzeOptionsDTO(markdownEnabled: false, orgModeEnabled: true, ghostMathEnabled: false),
        ] {
            let dto = bridge.analyze(text: traversalBuffer, options: opts)
            #expect(!dto.spans.contains(where: { $0.kind == .mdLink || $0.kind == .orgLink }))
        }
    }
}
