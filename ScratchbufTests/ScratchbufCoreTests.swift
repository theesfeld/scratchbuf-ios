// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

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
                thousandsSep: true
            )
        )
        #expect(dto.mathGhosts.count == 3)
        #expect(dto.mathGhosts[0].formattedResult == "2,090")
        #expect(dto.mathGhosts[1].formattedResult == "230")
        #expect(dto.mathGhosts[2].formattedResult.contains("96.56"))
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
                thousandsSep: true
            )
        )
        #expect(dto.mathGhosts.isEmpty)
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
                thousandsSep: true
            )
        )
        #expect(dto.mathGhosts.count == 1)
        let ghost = dto.mathGhosts[0]
        // "🚀" is 2 UTF-16 code units + " 5+5=" is 5 UTF-16 code units => offset 7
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
                thousandsSep: true
            )
        )
        #expect(dto.spans.contains(where: { $0.kind == "md_h1" }))
        #expect(dto.spans.contains(where: { $0.kind == "md_bold" }))
        #expect(dto.spans.contains(where: { $0.kind == "md_code" }))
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
                thousandsSep: true
            )
        )
        #expect(off.orgHeadings.isEmpty)

        let on = bridge.analyze(
            text: buffer,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: true,
                orgModeEnabled: true,
                ghostMathEnabled: true,
                thousandsSep: true
            )
        )
        #expect(on.orgHeadings.count == 2)
        #expect(on.orgHeadings[0].level == 1)
        #expect(on.orgHeadings[0].childCount == 1)
        #expect(on.checkboxes.contains(where: { $0.source == "org_todo" }))
    }
}
