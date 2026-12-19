// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import Foundation
import ScratchbufCore

// MARK: - Rust FFI DTOs (Strict CodingKeys matching snake_case wire contract)

public struct ScratchbufAnalyzeOptionsDTO: Codable, Sendable {
    public let schemaVersion: Int
    public let markdownEnabled: Bool
    public let orgModeEnabled: Bool
    public let ghostMathEnabled: Bool
    public let thousandsSep: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case markdownEnabled = "markdown_enabled"
        case orgModeEnabled = "org_mode_enabled"
        case ghostMathEnabled = "ghost_math_enabled"
        case thousandsSep = "thousands_sep"
    }

    public init(
        markdownEnabled: Bool,
        orgModeEnabled: Bool,
        ghostMathEnabled: Bool,
        thousandsSep: ScratchbufThousandsSep
    ) {
        self.schemaVersion = 1
        self.markdownEnabled = markdownEnabled
        self.orgModeEnabled = orgModeEnabled
        self.ghostMathEnabled = ghostMathEnabled
        self.thousandsSep = thousandsSep.rawValue
    }
}

public struct ScratchbufAnalyzeErrorDTO: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
}

public struct ScratchbufStatsDTO: Codable, Sendable, Equatable {
    public let lines: Int
    public let words: Int
    public let chars: Int
    public let utf16Len: Int
    public let utf8Bytes: Int

    enum CodingKeys: String, CodingKey {
        case lines
        case words
        case chars
        case utf16Len = "utf16_len"
        case utf8Bytes = "utf8_bytes"
    }

    public static let zero = ScratchbufStatsDTO(lines: 0, words: 0, chars: 0, utf16Len: 0, utf8Bytes: 0)
}

public struct ScratchbufMathGhostDTO: Codable, Sendable, Equatable, Identifiable {
    public let line: Int
    public let utf16Offset: Int
    public let utf16ReplaceLen: Int
    public let expression: String
    public let formattedResult: String
    public let numericValue: Double
    public let unit: String?
    public let kind: String
    public let isApproximate: Bool

    public var id: String { "\(line):\(utf16Offset):\(formattedResult)" }

    public var displayBadgeText: String {
        isApproximate ? "≈ \(formattedResult)" : formattedResult
    }

    enum CodingKeys: String, CodingKey {
        case line
        case utf16Offset = "utf16_offset"
        case utf16ReplaceLen = "utf16_replace_len"
        case expression
        case formattedResult = "formatted_result"
        case numericValue = "numeric_value"
        case unit
        case kind
        case isApproximate = "is_approximate"
    }
}

public struct ScratchbufHighlightSpanDTO: Codable, Sendable, Equatable {
    public let utf16Start: Int
    public let utf16Len: Int
    public let kind: String

    enum CodingKeys: String, CodingKey {
        case utf16Start = "utf16_start"
        case utf16Len = "utf16_len"
        case kind
    }
}

public struct ScratchbufOrgHeadingDTO: Codable, Sendable, Equatable, Identifiable {
    public let line: Int
    public let level: Int
    public let lineUtf16Start: Int
    public let lineUtf16Len: Int
    public let gutterUtf16Start: Int
    public let gutterUtf16Len: Int
    public let titleUtf16Start: Int
    public let titleUtf16Len: Int
    public let subtreeEndLine: Int
    public let subtreeUtf16Start: Int
    public let subtreeUtf16Len: Int
    public let directChildrenLines: [Int]
    public let childCount: Int
    public let todoState: String?
    public let foldedSummary: String?
    public let headingFingerprint: String

    public var id: String { "\(line):\(headingFingerprint)" }

    enum CodingKeys: String, CodingKey {
        case line
        case level
        case lineUtf16Start = "line_utf16_start"
        case lineUtf16Len = "line_utf16_len"
        case gutterUtf16Start = "gutter_utf16_start"
        case gutterUtf16Len = "gutter_utf16_len"
        case titleUtf16Start = "title_utf16_start"
        case titleUtf16Len = "title_utf16_len"
        case subtreeEndLine = "subtree_end_line"
        case subtreeUtf16Start = "subtree_utf16_start"
        case subtreeUtf16Len = "subtree_utf16_len"
        case directChildrenLines = "direct_children_lines"
        case childCount = "child_count"
        case todoState = "todo_state"
        case foldedSummary = "folded_summary"
        case headingFingerprint = "heading_fingerprint"
    }
}

public struct ScratchbufCheckboxDTO: Codable, Sendable, Equatable, Identifiable {
    public let line: Int
    public let utf16Start: Int
    public let utf16Len: Int
    public let checked: Bool
    public let source: String

    public var id: String { "\(line):\(utf16Start)" }

    enum CodingKeys: String, CodingKey {
        case line
        case utf16Start = "utf16_start"
        case utf16Len = "utf16_len"
        case checked
        case source
    }
}

public struct ScratchbufAnalysisDTO: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let coreVersion: String
    public let error: ScratchbufAnalyzeErrorDTO?
    public let truncated: Bool
    public let stats: ScratchbufStatsDTO
    public let ghosts: [ScratchbufMathGhostDTO]
    public let spans: [ScratchbufHighlightSpanDTO]
    public let orgHeadings: [ScratchbufOrgHeadingDTO]
    public let checkboxes: [ScratchbufCheckboxDTO]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case coreVersion = "core_version"
        case error
        case truncated
        case stats
        case ghosts
        case spans
        case orgHeadings = "org_headings"
        case checkboxes
    }

    public static let empty = ScratchbufAnalysisDTO(
        schemaVersion: 1,
        coreVersion: "1.0.0",
        error: nil,
        truncated: false,
        stats: .zero,
        ghosts: [],
        spans: [],
        orgHeadings: [],
        checkboxes: []
    )
}

// MARK: - Thread-Safe Pure-Rust Bridge

public struct ScratchbufBridge: Sendable {
    public init() {}

    public func analyze(text: String, options: ScratchbufAnalyzeOptionsDTO) -> ScratchbufAnalysisDTO {
        let optionsJSON = (try? ScratchbufCodec.makeSortedEncoder().encode(options))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        let rawPtr: UnsafeMutablePointer<CChar>? = text.withCString { cText in
            optionsJSON.withCString { cOpts in
                scratchbuf_analyze_json(cText, cOpts)
            }
        }
        guard let ptr = rawPtr else { return .empty }
        defer { scratchbuf_free_string(ptr) }

        let byteCount = strlen(ptr)
        let data = Data(bytes: ptr, count: byteCount)
        let decoder = JSONDecoder()
        guard let decoded = try? decoder.decode(ScratchbufAnalysisDTO.self, from: data) else {
            return .empty
        }
        // Verify UTF-16 length parity before exposing ranges to TextKit 2
        if decoded.error == nil && decoded.stats.utf16Len != (text as NSString).length {
            return .empty
        }
        return decoded
    }
}
