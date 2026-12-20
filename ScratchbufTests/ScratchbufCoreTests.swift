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
                ghostMathEnabled: true,
                thousandsSep: .comma
            )
        )
        #expect(dto.ghosts.count == 3)
        #expect(dto.ghosts[0].formattedResult == "2,090")
        #expect(dto.ghosts[1].formattedResult == "230")
        #expect(dto.ghosts[2].formattedResult.contains("96.56"))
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
                ghostMathEnabled: true,
                thousandsSep: .comma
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
                ghostMathEnabled: true,
                thousandsSep: .none
            )
        )
        #expect(dto.ghosts.count == 1)
        let ghost = dto.ghosts[0]
        #expect(ghost.utf16Offset == (buffer as NSString).length)
        #expect(ghost.formattedResult == "10")
    }

    @Test("Detects Markdown headings, inline spans, and tappable checkboxes")
    func detectsMarkdownSpansAndCheckboxes() {
        let buffer = """
        # Notes
        **bold** and `code`
        - [ ] milk
        - [x] bread
        """
        let dto = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true,
                thousandsSep: .none
            )
        )
        #expect(dto.spans.contains(where: { $0.kind == .mdHeading1 }))
        #expect(dto.spans.contains(where: { $0.kind == .mdBold }))
        #expect(dto.spans.contains(where: { $0.kind == .mdCodeInline }))
        #expect(dto.checkboxes.count == 2)
        #expect(dto.checkboxes[0].checked == false)
        #expect(dto.checkboxes[1].checked == true)
    }

    @Test("Keeps Org headings completely inert when Org-Mode is OFF, active when ON")
    func respectsOrgModeToggle() {
        let buffer = "* " + "TO" + "DO" + " Ship release\n** Subtask\nBody line\n"
        let off = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: false,
                ghostMathEnabled: true,
                thousandsSep: .none
            )
        )
        #expect(off.orgHeadings.isEmpty)

        let on = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: true,
                ghostMathEnabled: true,
                thousandsSep: .none
            )
        )
        #expect(on.orgHeadings.count == 2)
        #expect(on.orgHeadings[0].level == 1)
        #expect(on.orgHeadings[0].childCount == 1)
        #expect(on.checkboxes.contains(where: { $0.source == .orgTodo }))
        #expect(!on.spans.contains(where: { $0.kind == .mdItalic }))
    }
}
