// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import ScratchbufCore

// MARK: - Typed Rust FFI Enums (Matching Packed Binary Wire Discriminants)

public enum ScratchbufSpanKind: UInt8, Sendable, Equatable {
    // Markdown (0...14)
    case mdHeading1 = 0
    case mdHeading2 = 1
    case mdHeading3 = 2
    case mdBold = 3
    case mdItalic = 4
    case mdStrike = 5
    case mdCodeInline = 6
    case mdCodeBlock = 7
    case mdQuote = 8
    case mdLink = 9
    case mdRule = 10
    case mdBullet = 11
    case mdCheckboxOpen = 12
    case mdCheckboxDone = 13
    case mdDimSyntax = 14
    // Org (15...30)
    case orgHeading1 = 15
    case orgHeading2 = 16
    case orgHeading3 = 17
    case orgTodo = 18
    case orgDone = 19
    case orgDimSyntax = 20
    case orgBold = 21
    case orgItalic = 22
    case orgCode = 23
    case orgStrike = 24
    case orgLink = 25
    case orgPriority = 26
    case orgTag = 27
    case orgTimestamp = 28
    case orgProgress = 29
    case orgBlock = 30
    // Math (31)
    case mathAssignment = 31
    case unknown = 255
}

public enum ScratchbufHeadingKind: UInt8, Sendable, Equatable {
    case org = 0
    case markdown = 1
}

public enum ScratchbufCheckboxSource: UInt8, Sendable, Equatable {
    case markdown = 0
    case orgCheckbox = 1
    case orgTodo = 2
    case unknown = 255
}

// MARK: - Rust FFI DTOs

public struct ScratchbufAnalyzeOptionsDTO: Sendable, Equatable {
    public let markdownEnabled: Bool
    public let orgModeEnabled: Bool
    public let ghostMathEnabled: Bool

    public init(
        markdownEnabled: Bool,
        orgModeEnabled: Bool,
        ghostMathEnabled: Bool
    ) {
        self.markdownEnabled = markdownEnabled
        self.orgModeEnabled = orgModeEnabled
        self.ghostMathEnabled = ghostMathEnabled
    }

    public static let mathOnly = ScratchbufAnalyzeOptionsDTO(
        markdownEnabled: false,
        orgModeEnabled: false,
        ghostMathEnabled: true
    )

    internal var bitflags: UInt32 {
        var flags: UInt32 = 0
        if markdownEnabled { flags |= UInt32(SCRATCHBUF_OPT_MARKDOWN) }
        if orgModeEnabled { flags |= UInt32(SCRATCHBUF_OPT_ORG) }
        if ghostMathEnabled { flags |= UInt32(SCRATCHBUF_OPT_MATH) }
        return flags
    }
}

public struct ScratchbufAnalyzeErrorDTO: Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct ScratchbufStatsDTO: Sendable, Equatable {
    public let lines: Int
    public let words: Int
    public let chars: Int
    public let utf16Len: Int

    public init(lines: Int, words: Int, chars: Int, utf16Len: Int) {
        self.lines = lines
        self.words = words
        self.chars = chars
        self.utf16Len = utf16Len
    }

    public static let zero = ScratchbufStatsDTO(lines: 0, words: 0, chars: 0, utf16Len: 0)
}

public struct ScratchbufMathGhostDTO: Sendable, Equatable, Identifiable {
    public let line: Int
    public let utf16Offset: Int
    public let utf16ReplaceLen: Int
    public let formattedResult: String
    public let isApproximate: Bool

    public init(
        line: Int,
        utf16Offset: Int,
        utf16ReplaceLen: Int,
        formattedResult: String,
        isApproximate: Bool
    ) {
        self.line = line
        self.utf16Offset = utf16Offset
        self.utf16ReplaceLen = utf16ReplaceLen
        self.formattedResult = formattedResult
        self.isApproximate = isApproximate
    }

    public var id: String { "\(line):\(utf16Offset):\(formattedResult)" }

    public var displayBadgeText: String {
        isApproximate ? "≈ \(formattedResult)" : formattedResult
    }
}

public struct ScratchbufHighlightSpanDTO: Sendable, Equatable {
    public let utf16Start: Int
    public let utf16Len: Int
    public let kind: ScratchbufSpanKind
    public let targetURL: String?

    public init(
        utf16Start: Int,
        utf16Len: Int,
        kind: ScratchbufSpanKind,
        targetURL: String?
    ) {
        self.utf16Start = utf16Start
        self.utf16Len = utf16Len
        self.kind = kind
        self.targetURL = targetURL
    }
}

public struct ScratchbufOrgHeadingDTO: Sendable, Equatable, Identifiable {
    public let line: Int
    public let level: Int
    public let kind: ScratchbufHeadingKind
    public let lineUtf16Start: Int
    public let lineUtf16Len: Int
    public let gutterUtf16Len: Int
    public let titleUtf16Start: Int
    public let subtreeEndLine: Int
    public let subtreeUtf16Start: Int
    public let subtreeUtf16Len: Int
    public let directChildrenLines: [Int]
    public let doneBoxes: UInt16
    public let totalBoxes: UInt16
    public let headingFingerprint: String

    public init(
        line: Int,
        level: Int,
        kind: ScratchbufHeadingKind = .org,
        lineUtf16Start: Int,
        lineUtf16Len: Int,
        gutterUtf16Len: Int,
        titleUtf16Start: Int,
        subtreeEndLine: Int,
        subtreeUtf16Start: Int,
        subtreeUtf16Len: Int,
        directChildrenLines: [Int],
        doneBoxes: UInt16 = 0,
        totalBoxes: UInt16 = 0,
        headingFingerprint: String
    ) {
        self.line = line
        self.level = level
        self.kind = kind
        self.lineUtf16Start = lineUtf16Start
        self.lineUtf16Len = lineUtf16Len
        self.gutterUtf16Len = gutterUtf16Len
        self.titleUtf16Start = titleUtf16Start
        self.subtreeEndLine = subtreeEndLine
        self.subtreeUtf16Start = subtreeUtf16Start
        self.subtreeUtf16Len = subtreeUtf16Len
        self.directChildrenLines = directChildrenLines
        self.doneBoxes = doneBoxes
        self.totalBoxes = totalBoxes
        self.headingFingerprint = headingFingerprint
    }

    public var id: String { "\(line):\(headingFingerprint)" }
    public var isMarkdown: Bool { kind == .markdown }
    public var gutterUtf16Start: Int { lineUtf16Start }
    public var childCount: Int { directChildrenLines.count }

    /// Lazily computed folded summary string (zero wire/Rust allocation overhead).
    public var foldedSummary: String? {
        let bodyLines = max(0, subtreeEndLine - line)
        guard bodyLines > 0 else { return nil }
        let children = directChildrenLines.count
        let lineWord = bodyLines == 1 ? "line" : "lines"
        if children > 0 {
            let headingWord = children == 1 ? "heading" : "headings"
            return "\(children) \(headingWord), \(bodyLines) \(lineWord)"
        }
        return "\(bodyLines) \(lineWord)"
    }
}

public struct ScratchbufCheckboxDTO: Sendable, Equatable, Identifiable {
    public let line: Int
    public let utf16Start: Int
    public let utf16Len: Int
    public let checked: Bool
    public let source: ScratchbufCheckboxSource

    public init(
        line: Int,
        utf16Start: Int,
        utf16Len: Int,
        checked: Bool,
        source: ScratchbufCheckboxSource
    ) {
        self.line = line
        self.utf16Start = utf16Start
        self.utf16Len = utf16Len
        self.checked = checked
        self.source = source
    }

    public var id: String { "\(line):\(utf16Start)" }
}

public struct ScratchbufAnalysisDTO: Sendable, Equatable {
    public let error: ScratchbufAnalyzeErrorDTO?
    public let truncated: Bool
    public let stats: ScratchbufStatsDTO
    public let ghosts: [ScratchbufMathGhostDTO]
    public let spans: [ScratchbufHighlightSpanDTO]
    public let headings: [ScratchbufOrgHeadingDTO]
    public let checkboxes: [ScratchbufCheckboxDTO]

    /// Compatibility alias pointing to unified `headings` (Org `*` + Markdown `#`).
    public var orgHeadings: [ScratchbufOrgHeadingDTO] { headings }

    public init(
        error: ScratchbufAnalyzeErrorDTO?,
        truncated: Bool,
        stats: ScratchbufStatsDTO,
        ghosts: [ScratchbufMathGhostDTO],
        spans: [ScratchbufHighlightSpanDTO],
        headings: [ScratchbufOrgHeadingDTO],
        checkboxes: [ScratchbufCheckboxDTO]
    ) {
        self.error = error
        self.truncated = truncated
        self.stats = stats
        self.ghosts = ghosts
        self.spans = spans
        self.headings = headings
        self.checkboxes = checkboxes
    }

    public static let empty = ScratchbufAnalysisDTO(
        error: nil,
        truncated: false,
        stats: .zero,
        ghosts: [],
        spans: [],
        headings: [],
        checkboxes: []
    )

    public static func withError(code: String, message: String) -> ScratchbufAnalysisDTO {
        ScratchbufAnalysisDTO(
            error: ScratchbufAnalyzeErrorDTO(code: code, message: message),
            truncated: false,
            stats: .zero,
            ghosts: [],
            spans: [],
            headings: [],
            checkboxes: []
        )
    }
}

// MARK: - Packed Binary Wire Decoder (`SBW1`)

private enum WireLayout {
    static let headerBytes = 68
    static let ghostBytes = 24
    static let spanBytes = 20
    static let headingBytes = 56
    static let checkboxBytes = 16

    static let headerFlagTruncated: UInt32 = 1 << 0
    static let headerFlagHasError: UInt32 = 1 << 1
    static let ghostFlagApproximate: UInt32 = 1 << 0
    static let headingFlagIsMarkdown: UInt32 = 1 << 8
    static let checkboxFlagChecked: UInt32 = 1 << 8
}

private struct WireReader {
    let buffer: UnsafeBufferPointer<UInt8>
    var offset: Int = 0

    mutating func readUInt32() -> UInt32? {
        guard offset + 4 <= buffer.count else { return nil }
        let b0 = UInt32(buffer[offset])
        let b1 = UInt32(buffer[offset + 1]) << 8
        let b2 = UInt32(buffer[offset + 2]) << 16
        let b3 = UInt32(buffer[offset + 3]) << 24
        offset += 4
        return b0 | b1 | b2 | b3
    }

    func readPoolString(poolStart: Int, off: UInt32, len: UInt32) -> String? {
        guard len > 0 else { return "" }
        let start = poolStart + Int(off)
        let end = start + Int(len)
        guard start >= poolStart, end <= buffer.count else { return nil }
        let slice = UnsafeBufferPointer(rebasing: buffer[start..<end])
        return String(decoding: slice, as: UTF8.self)
    }
}

// MARK: - Thread-Safe Pure-Rust Bridge

public struct ScratchbufBridge: Sendable {
    public init() {}

    /// Convenience helper for Shortcuts (`EvaluateMathIntent`) to evaluate a single
    /// math expression line via the pure-Rust engine.
    public static func evaluateSingleLineMath(_ expression: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let query = trimmed.hasSuffix("=") ? trimmed : "\(trimmed)="
        let result = ScratchbufBridge().analyze(text: query, options: .mathOnly)
        guard result.error == nil else { return nil }
        return result.ghosts.last?.formattedResult
    }

    public func analyze(text: String, options: ScratchbufAnalyzeOptionsDTO) -> ScratchbufAnalysisDTO {
        var utf8Text = text
        let flags = options.bitflags
        var outLen: Int = 0

        let rawPtr: UnsafeMutablePointer<UInt8>? = utf8Text.withUTF8 { textBuf in
            scratchbuf_analyze_bin(
                textBuf.baseAddress,
                textBuf.count,
                flags,
                &outLen
            )
        }
        guard let ptr = rawPtr, outLen > 0 else {
            return .withError(
                code: "bridge_null_response",
                message: "Rust core returned a null or empty binary buffer"
            )
        }
        defer { scratchbuf_free_buffer(ptr, outLen) }

        let wireBuf = UnsafeBufferPointer(start: ptr, count: outLen)
        guard let decoded = decodeWireBuffer(wireBuf) else {
            return .withError(
                code: "bridge_decode_failed",
                message: "Failed to decode packed binary analysis buffer"
            )
        }
        // Verify UTF-16 length parity before exposing ranges to TextKit 2
        if decoded.error == nil && decoded.stats.utf16Len != (text as NSString).length {
            return .withError(
                code: "utf16_parity_mismatch",
                message: "UTF-16 length mismatch between Rust core (\(decoded.stats.utf16Len)) and NSString (\((text as NSString).length))"
            )
        }
        return decoded
    }

    private func decodeWireBuffer(_ buffer: UnsafeBufferPointer<UInt8>) -> ScratchbufAnalysisDTO? {
        guard buffer.count >= WireLayout.headerBytes else { return nil }
        var reader = WireReader(buffer: buffer)

        guard
            let magic = reader.readUInt32(),
            let version = reader.readUInt32(),
            magic == UInt32(SCRATCHBUF_WIRE_MAGIC),
            version == UInt32(SCRATCHBUF_WIRE_VERSION),
            let flags = reader.readUInt32(),
            let errCodeOff = reader.readUInt32(),
            let errCodeLen = reader.readUInt32(),
            let errMsgOff = reader.readUInt32(),
            let errMsgLen = reader.readUInt32(),
            let statsLines = reader.readUInt32(),
            let statsWords = reader.readUInt32(),
            let statsChars = reader.readUInt32(),
            let statsUtf16 = reader.readUInt32(),
            let ghostCount = reader.readUInt32(),
            let spanCount = reader.readUInt32(),
            let headingCount = reader.readUInt32(),
            let checkboxCount = reader.readUInt32(),
            let childLinesCount = reader.readUInt32(),
            let stringPoolLen = reader.readUInt32()
        else { return nil }

        let expectedLen = WireLayout.headerBytes
            + Int(ghostCount) * WireLayout.ghostBytes
            + Int(spanCount) * WireLayout.spanBytes
            + Int(headingCount) * WireLayout.headingBytes
            + Int(checkboxCount) * WireLayout.checkboxBytes
            + Int(childLinesCount) * 4
            + Int(stringPoolLen)
        guard expectedLen == buffer.count else { return nil }

        let poolStart = buffer.count - Int(stringPoolLen)
        let childStart = poolStart - Int(childLinesCount) * 4

        var allChildren: [Int] = []
        allChildren.reserveCapacity(Int(childLinesCount))
        var childReader = WireReader(buffer: buffer, offset: childStart)
        for _ in 0..<Int(childLinesCount) {
            guard let childLine = childReader.readUInt32() else { return nil }
            allChildren.append(Int(childLine))
        }

        var ghosts: [ScratchbufMathGhostDTO] = []
        ghosts.reserveCapacity(Int(ghostCount))
        for _ in 0..<Int(ghostCount) {
            guard
                let line = reader.readUInt32(),
                let utf16Offset = reader.readUInt32(),
                let utf16ReplaceLen = reader.readUInt32(),
                let resOff = reader.readUInt32(),
                let resLen = reader.readUInt32(),
                let gFlags = reader.readUInt32(),
                let formatted = reader.readPoolString(poolStart: poolStart, off: resOff, len: resLen)
            else { return nil }
            ghosts.append(ScratchbufMathGhostDTO(
                line: Int(line),
                utf16Offset: Int(utf16Offset),
                utf16ReplaceLen: Int(utf16ReplaceLen),
                formattedResult: formatted,
                isApproximate: (gFlags & WireLayout.ghostFlagApproximate) != 0
            ))
        }

        var spans: [ScratchbufHighlightSpanDTO] = []
        spans.reserveCapacity(Int(spanCount))
        for _ in 0..<Int(spanCount) {
            guard
                let start = reader.readUInt32(),
                let len = reader.readUInt32(),
                let kindRaw = reader.readUInt32(),
                let urlOff = reader.readUInt32(),
                let urlLen = reader.readUInt32()
            else { return nil }
            let url: String?
            if urlLen > 0 {
                guard let decodedURL = reader.readPoolString(poolStart: poolStart, off: urlOff, len: urlLen) else {
                    return nil
                }
                url = decodedURL
            } else {
                url = nil
            }
            spans.append(ScratchbufHighlightSpanDTO(
                utf16Start: Int(start),
                utf16Len: Int(len),
                kind: ScratchbufSpanKind(rawValue: UInt8(truncatingIfNeeded: kindRaw)) ?? .unknown,
                targetURL: url
            ))
        }

        var headings: [ScratchbufOrgHeadingDTO] = []
        headings.reserveCapacity(Int(headingCount))
        for _ in 0..<Int(headingCount) {
            guard
                let line = reader.readUInt32(),
                let levelAndFlags = reader.readUInt32(),
                let lineUtf16Start = reader.readUInt32(),
                let lineUtf16Len = reader.readUInt32(),
                let gutterUtf16Len = reader.readUInt32(),
                let titleUtf16Start = reader.readUInt32(),
                let subtreeEndLine = reader.readUInt32(),
                let subtreeUtf16Start = reader.readUInt32(),
                let subtreeUtf16Len = reader.readUInt32(),
                let chOff = reader.readUInt32(),
                let chLen = reader.readUInt32(),
                let boxesPacked = reader.readUInt32(),
                let fpOff = reader.readUInt32(),
                let fpLen = reader.readUInt32(),
                let fp = reader.readPoolString(poolStart: poolStart, off: fpOff, len: fpLen)
            else { return nil }
            let cStart = Int(chOff)
            let cEnd = cStart + Int(chLen)
            guard cEnd <= allChildren.count else { return nil }
            let kind: ScratchbufHeadingKind = (levelAndFlags & WireLayout.headingFlagIsMarkdown) != 0
                ? .markdown
                : .org
            headings.append(ScratchbufOrgHeadingDTO(
                line: Int(line),
                level: Int(levelAndFlags & 0xFF),
                kind: kind,
                lineUtf16Start: Int(lineUtf16Start),
                lineUtf16Len: Int(lineUtf16Len),
                gutterUtf16Len: Int(gutterUtf16Len),
                titleUtf16Start: Int(titleUtf16Start),
                subtreeEndLine: Int(subtreeEndLine),
                subtreeUtf16Start: Int(subtreeUtf16Start),
                subtreeUtf16Len: Int(subtreeUtf16Len),
                directChildrenLines: Array(allChildren[cStart..<cEnd]),
                doneBoxes: UInt16(boxesPacked & 0xFFFF),
                totalBoxes: UInt16((boxesPacked >> 16) & 0xFFFF),
                headingFingerprint: fp
            ))
        }

        var checkboxes: [ScratchbufCheckboxDTO] = []
        checkboxes.reserveCapacity(Int(checkboxCount))
        for _ in 0..<Int(checkboxCount) {
            guard
                let line = reader.readUInt32(),
                let start = reader.readUInt32(),
                let len = reader.readUInt32(),
                let srcAndFlags = reader.readUInt32()
            else { return nil }
            checkboxes.append(ScratchbufCheckboxDTO(
                line: Int(line),
                utf16Start: Int(start),
                utf16Len: Int(len),
                checked: (srcAndFlags & WireLayout.checkboxFlagChecked) != 0,
                source: ScratchbufCheckboxSource(rawValue: UInt8(truncatingIfNeeded: srcAndFlags & 0xFF)) ?? .unknown
            ))
        }

        let error: ScratchbufAnalyzeErrorDTO?
        if (flags & WireLayout.headerFlagHasError) != 0 {
            guard
                let code = reader.readPoolString(poolStart: poolStart, off: errCodeOff, len: errCodeLen),
                let msg = reader.readPoolString(poolStart: poolStart, off: errMsgOff, len: errMsgLen)
            else { return nil }
            error = ScratchbufAnalyzeErrorDTO(code: code, message: msg)
        } else {
            error = nil
        }

        return ScratchbufAnalysisDTO(
            error: error,
            truncated: (flags & WireLayout.headerFlagTruncated) != 0,
            stats: ScratchbufStatsDTO(
                lines: Int(statsLines),
                words: Int(statsWords),
                chars: Int(statsChars),
                utf16Len: Int(statsUtf16)
            ),
            ghosts: ghosts,
            spans: spans,
            headings: headings,
            checkboxes: checkboxes
        )
    }
}
