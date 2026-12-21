// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import ScratchbufCore

// MARK: - Typed Forward-Compatible Rust FFI Enums

public enum ScratchbufGhostKind: String, Codable, Sendable, Equatable {
    case arithmetic
    case percent
    case variable
    case unitConversion = "unit_conversion"
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "unknown"
        self = ScratchbufGhostKind(rawValue: raw) ?? .unknown
    }
}

public enum ScratchbufSpanKind: String, Codable, Sendable, Equatable {
    // Markdown
    case mdHeading1 = "md_heading1"
    case mdHeading2 = "md_heading2"
    case mdHeading3 = "md_heading3"
    case mdBold = "md_bold"
    case mdItalic = "md_italic"
    case mdStrike = "md_strike"
    case mdCodeInline = "md_code_inline"
    case mdCodeBlock = "md_code_block"
    case mdQuote = "md_quote"
    case mdLink = "md_link"
    case mdRule = "md_rule"
    case mdBullet = "md_bullet"
    case mdCheckboxOpen = "md_checkbox_open"
    case mdCheckboxDone = "md_checkbox_done"
    case mdDimSyntax = "md_dim_syntax"
    // Org
    case orgHeading1 = "org_heading1"
    case orgHeading2 = "org_heading2"
    case orgHeading3 = "org_heading3"
    case orgTodo = "org_todo"
    case orgDone = "org_done"
    case orgDimSyntax = "org_dim_syntax"
    case orgBold = "org_bold"
    case orgItalic = "org_italic"
    case orgCode = "org_code"
    case orgStrike = "org_strike"
    case orgLink = "org_link"
    case orgPriority = "org_priority"
    case orgTag = "org_tag"
    case orgTimestamp = "org_timestamp"
    case orgProgress = "org_progress"
    case orgBlock = "org_block"
    // Math
    case mathAssignment = "math_assignment"
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "unknown"
        self = ScratchbufSpanKind(rawValue: raw) ?? .unknown
    }
}

public enum ScratchbufCheckboxSource: String, Codable, Sendable, Equatable {
    case markdown
    case orgCheckbox = "org_checkbox"
    case orgTodo = "org_todo"
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "unknown"
        self = ScratchbufCheckboxSource(rawValue: raw) ?? .unknown
    }
}

// MARK: - Rust FFI DTOs (Strict CodingKeys matching snake_case wire contract)

public struct ScratchbufAnalyzeOptionsDTO: Codable, Sendable {
    public let markdownEnabled: Bool
    public let orgModeEnabled: Bool
    public let ghostMathEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case markdownEnabled = "markdown_enabled"
        case orgModeEnabled = "org_mode_enabled"
        case ghostMathEnabled = "ghost_math_enabled"
    }

    public init(
        markdownEnabled: Bool,
        orgModeEnabled: Bool,
        ghostMathEnabled: Bool
    ) {
        self.markdownEnabled = markdownEnabled
        self.orgModeEnabled = orgModeEnabled
        self.ghostMathEnabled = ghostMathEnabled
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

    enum CodingKeys: String, CodingKey {
        case lines
        case words
        case chars
        case utf16Len = "utf16_len"
    }

    public static let zero = ScratchbufStatsDTO(lines: 0, words: 0, chars: 0, utf16Len: 0)
}

public struct ScratchbufMathGhostDTO: Codable, Sendable, Equatable, Identifiable {
    public let line: Int
    public let utf16Offset: Int
    public let utf16ReplaceLen: Int
    public let formattedResult: String
    public let kind: ScratchbufGhostKind
    public let isApproximate: Bool

    public var id: String { "\(line):\(utf16Offset):\(formattedResult)" }

    public var displayBadgeText: String {
        isApproximate ? "≈ \(formattedResult)" : formattedResult
    }

    enum CodingKeys: String, CodingKey {
        case line
        case utf16Offset = "utf16_offset"
        case utf16ReplaceLen = "utf16_replace_len"
        case formattedResult = "formatted_result"
        case kind
        case isApproximate = "is_approximate"
    }
}

public struct ScratchbufHighlightSpanDTO: Codable, Sendable, Equatable {
    public let utf16Start: Int
    public let utf16Len: Int
    public let kind: ScratchbufSpanKind
    public let targetURL: String?

    enum CodingKeys: String, CodingKey {
        case utf16Start = "utf16_start"
        case utf16Len = "utf16_len"
        case kind
        case targetURL = "target_url"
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
    public let subtreeEndLine: Int
    public let subtreeUtf16Start: Int
    public let subtreeUtf16Len: Int
    public let directChildrenLines: [Int]
    public let childCount: Int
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
        case subtreeEndLine = "subtree_end_line"
        case subtreeUtf16Start = "subtree_utf16_start"
        case subtreeUtf16Len = "subtree_utf16_len"
        case directChildrenLines = "direct_children_lines"
        case childCount = "child_count"
        case foldedSummary = "folded_summary"
        case headingFingerprint = "heading_fingerprint"
    }
}

public struct ScratchbufCheckboxDTO: Codable, Sendable, Equatable, Identifiable {
    public let line: Int
    public let utf16Start: Int
    public let utf16Len: Int
    public let checked: Bool
    public let source: ScratchbufCheckboxSource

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
    public let error: ScratchbufAnalyzeErrorDTO?
    public let truncated: Bool
    public let stats: ScratchbufStatsDTO
    public let ghosts: [ScratchbufMathGhostDTO]
    public let spans: [ScratchbufHighlightSpanDTO]
    public let orgHeadings: [ScratchbufOrgHeadingDTO]
    public let checkboxes: [ScratchbufCheckboxDTO]

    enum CodingKeys: String, CodingKey {
        case error
        case truncated
        case stats
        case ghosts
        case spans
        case orgHeadings = "org_headings"
        case checkboxes
    }

    public static let empty = ScratchbufAnalysisDTO(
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
        var utf8Text = text
        let optionsData = (try? ScratchbufCodec.makeSortedEncoder().encode(options)) ?? Data("{}".utf8)

        let rawPtr: UnsafeMutablePointer<CChar>? = utf8Text.withUTF8 { textBuf in
            optionsData.withUnsafeBytes { optBuf in
                let optPtr = optBuf.bindMemory(to: UInt8.self).baseAddress
                return scratchbuf_analyze_utf8(
                    textBuf.baseAddress,
                    textBuf.count,
                    optPtr,
                    optBuf.count
                )
            }
        }
        guard let ptr = rawPtr else { return .empty }
        defer { scratchbuf_free_string(ptr) }

        let byteCount = strlen(ptr)
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(ptr), count: byteCount, deallocator: .none)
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
