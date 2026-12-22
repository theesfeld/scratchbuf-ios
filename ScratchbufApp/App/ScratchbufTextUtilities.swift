// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Compatibility alias matching both `ScratchbufAnalysis` and `ScratchbufAnalysisDTO`.
public typealias ScratchbufAnalysis = ScratchbufAnalysisDTO

// MARK: - Selection Text Transforms

public enum ScratchbufSelectionTransform: String, CaseIterable, Sendable {
    case sortAscending
    case sortDescending
    case deduplicateLines
    case unwrapJoinLines
    case removeBlankLines
    case uppercase
    case lowercase
    case titleCase
    case toggleBulletPrefix
    case toggleCheckboxPrefix
    case toggleQuotePrefix
    case prettyPrintJSON
    case minifyJSON

    public static func isValidJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let first = trimmed.first,
              first == "{" || first == "[" else {
            return false
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data, options: [])) != nil
    }

    public static func apply(_ transform: ScratchbufSelectionTransform, to text: String) -> String {
        guard !text.isEmpty else { return text }

        switch transform {
        case .sortAscending:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                lines.sorted { lhs, rhs in
                    let order = lhs.localizedStandardCompare(rhs)
                    return order == .orderedSame ? lhs < rhs : order == .orderedAscending
                }
            }

        case .sortDescending:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                lines.sorted { lhs, rhs in
                    let order = lhs.localizedStandardCompare(rhs)
                    return order == .orderedSame ? lhs > rhs : order == .orderedDescending
                }
            }

        case .deduplicateLines:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                var seen = Set<String>()
                var result: [String] = []
                result.reserveCapacity(lines.count)
                for line in lines where seen.insert(line).inserted {
                    result.append(line)
                }
                return result
            }

        case .unwrapJoinLines:
            return unwrapLines(in: text)

        case .removeBlankLines:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }

        case .uppercase:
            return text.uppercased()

        case .lowercase:
            return text.lowercased()

        case .titleCase:
            return text.localizedCapitalized

        case .toggleBulletPrefix:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                toggleBullet(in: lines)
            }

        case .toggleCheckboxPrefix:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                toggleCheckbox(in: lines)
            }

        case .toggleQuotePrefix:
            return transformLinesPreservingTrailingNewline(in: text) { lines in
                toggleQuote(in: lines)
            }

        case .prettyPrintJSON:
            return formatJSON(text, pretty: true)

        case .minifyJSON:
            return formatJSON(text, pretty: false)
        }
    }

    // MARK: - Private Transform Helpers

    private static func transformLinesPreservingTrailingNewline(
        in text: String,
        body: ([String]) -> [String]
    ) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let hadTrailingLF = normalized.hasSuffix("\n")
        let core = hadTrailingLF ? String(normalized.dropLast()) : normalized
        let lines = core.components(separatedBy: "\n")
        let transformed = body(lines)
        guard !transformed.isEmpty else { return "" }
        let joined = transformed.joined(separator: "\n")
        return hadTrailingLF ? (joined + "\n") : joined
    }

    private static func unwrapLines(in text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let hadTrailingLF = normalized.hasSuffix("\n")
        let core = hadTrailingLF ? String(normalized.dropLast()) : normalized
        let lines = core.components(separatedBy: "\n")

        var paragraphs: [String] = []
        var current: [String] = []

        func flushParagraph() {
            guard !current.isEmpty else { return }
            paragraphs.append(current.joined(separator: " "))
            current.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
            } else {
                current.append(trimmed)
            }
        }
        flushParagraph()

        let joined = paragraphs.joined(separator: "\n\n")
        return (hadTrailingLF && !joined.isEmpty) ? (joined + "\n") : joined
    }

    private static func splitIndent(_ line: String) -> (indent: String, rest: Substring) {
        var idx = line.startIndex
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
        }
        return (String(line[..<idx]), line[idx...])
    }

    private static func toggleBullet(in lines: [String]) -> [String] {
        let nonBlank = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonBlank.isEmpty else { return lines }

        let allBulleted = nonBlank.allSatisfy { line in
            let (_, rest) = splitIndent(line)
            return rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ")
        }

        return lines.map { line in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
            let (indent, rest) = splitIndent(line)
            if allBulleted {
                if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                    return indent + String(rest.dropFirst(2))
                }
                return line
            } else {
                if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                    return line
                }
                return indent + "- " + rest
            }
        }
    }

    private static let checkboxMarkers = [
        "- [ ] ", "- [x] ", "- [X] ", "- [-] ",
        "* [ ] ", "* [x] ", "* [X] ", "* [-] ",
        "+ [ ] ", "+ [x] ", "+ [X] ", "+ [-] ",
        "[ ] ", "[x] ", "[X] ", "[-] ",
    ]

    private static let bareCheckboxMarkers = [
        "- [ ]", "- [x]", "- [X]", "- [-]",
        "* [ ]", "* [x]", "* [X]", "* [-]",
        "+ [ ]", "+ [x]", "+ [X]", "+ [-]",
        "[ ]", "[x]", "[X]", "[-]",
    ]

    private static func matchingCheckboxMarker(in rest: Substring) -> String? {
        for marker in checkboxMarkers where rest.hasPrefix(marker) {
            return marker
        }
        for bare in bareCheckboxMarkers where rest == bare {
            return bare
        }
        return nil
    }

    private static func toggleCheckbox(in lines: [String]) -> [String] {
        let nonBlank = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonBlank.isEmpty else { return lines }

        let allCheckboxes = nonBlank.allSatisfy { line in
            let (_, rest) = splitIndent(line)
            return matchingCheckboxMarker(in: rest) != nil
        }

        return lines.map { line in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
            let (indent, rest) = splitIndent(line)
            if allCheckboxes {
                if let marker = matchingCheckboxMarker(in: rest) {
                    return indent + String(rest.dropFirst(marker.count))
                }
                return line
            } else {
                if matchingCheckboxMarker(in: rest) != nil {
                    return line
                }
                if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                    return indent + "- [ ] " + rest.dropFirst(2)
                }
                return indent + "- [ ] " + rest
            }
        }
    }

    private static func toggleQuote(in lines: [String]) -> [String] {
        let nonBlank = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonBlank.isEmpty else { return lines }

        let allQuoted = nonBlank.allSatisfy { line in
            let (_, rest) = splitIndent(line)
            return rest.hasPrefix("> ") || rest == ">"
        }

        return lines.map { line in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
            let (indent, rest) = splitIndent(line)
            if allQuoted {
                if rest.hasPrefix("> ") {
                    return indent + String(rest.dropFirst(2))
                }
                if rest.hasPrefix(">") {
                    return indent + String(rest.dropFirst(1))
                }
                return line
            } else {
                if rest.hasPrefix("> ") {
                    return line
                }
                return indent + "> " + rest
            }
        }
    }

    private static func formatJSON(_ text: String, pretty: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let first = trimmed.first,
              first == "{" || first == "[",
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return text
        }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty {
            options.insert(.prettyPrinted)
        }
        guard let outputData = try? JSONSerialization.data(withJSONObject: object, options: options),
              let formatted = String(data: outputData, encoding: .utf8) else {
            return text
        }
        return formatted
    }
}

// MARK: - Tracking URL Cleaner

public enum ScratchbufURLCleaner: Sendable {
    private static let exactTrackingParamNames: Set<String> = [
        "fbclid",
        "gclid",
        "gbraid",
        "wbraid",
        "dclid",
        "mc_cid",
        "mc_eid",
        "si",
        "igsh",
        "igshid",
        "ref_",
        "ref_src",
        "ref_url",
        "spm",
        "msclkid",
        "yclid",
        "twclid",
        "_hsenc",
        "_hsmi",
        "mkt_tok",
        "vero_id",
        "oly_anon_id",
        "oly_enc_id",
    ]

    private static let urlTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "https?://(?:(?!\\]\\[)[^\\s<>\"'])+",
        options: [.caseInsensitive]
    )

    private static func isTrackingParameter(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("utm_") {
            return true
        }
        return exactTrackingParamNames.contains(lower)
    }

    /// Strips tracking query parameters from `http://` and `https://` URLs while preserving
    /// functional query parameters, `#fragment`, and surrounding punctuation.
    /// Returns the cleaned string and the number of URLs that had tracking parameters removed.
    public static func cleanTrackingLinks(in text: String) -> (cleaned: String, strippedCount: Int) {
        guard !text.isEmpty,
              let regex = urlTokenRegex,
              text.contains("://") else {
            return (text, 0)
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return (text, 0) }

        var replacements: [(range: NSRange, value: String)] = []
        var strippedURLCount = 0

        for match in matches {
            let rawToken = nsText.substring(with: match.range)
            let (urlCandidate, trailingPunctuationUTF16Len) = stripTrailingPunctuation(from: rawToken)
            guard !urlCandidate.isEmpty, urlCandidate.contains("?") else { continue }

            guard var components = URLComponents(string: urlCandidate),
                  let items = components.percentEncodedQueryItems,
                  !items.isEmpty else {
                continue
            }

            let filtered = items.filter { item in
                let decodedName = item.name.removingPercentEncoding ?? item.name
                return !isTrackingParameter(decodedName)
            }
            guard filtered.count < items.count else { continue }

            components.percentEncodedQueryItems = filtered.isEmpty ? nil : filtered
            guard let cleanedURL = components.string else { continue }

            let urlRange = NSRange(
                location: match.range.location,
                length: match.range.length - trailingPunctuationUTF16Len
            )
            replacements.append((range: urlRange, value: cleanedURL))
            strippedURLCount += 1
        }

        guard !replacements.isEmpty else { return (text, 0) }
        let mutable = NSMutableString(string: text)
        for item in replacements.reversed() {
            mutable.replaceCharacters(in: item.range, with: item.value)
        }
        return (String(mutable), strippedURLCount)
    }

    private static func stripTrailingPunctuation(from token: String) -> (candidate: String, trimmedUTF16Len: Int) {
        var end = token.endIndex
        var trimmedUTF16 = 0

        while end > token.startIndex {
            let prev = token.index(before: end)
            let ch = token[prev]
            if ch == "." || ch == "," || ch == ";" || ch == ":" || ch == "!" || ch == ">" {
                end = prev
                trimmedUTF16 += String(ch).utf16.count
            } else if ch == ")" {
                let prefix = token[..<end]
                let openCount = prefix.filter { $0 == "(" }.count
                let closeCount = prefix.filter { $0 == ")" }.count
                if closeCount > openCount {
                    end = prev
                    trimmedUTF16 += 1
                } else {
                    break
                }
            } else if ch == "]" {
                let prefix = token[..<end]
                let openCount = prefix.filter { $0 == "[" }.count
                let closeCount = prefix.filter { $0 == "]" }.count
                if closeCount > openCount {
                    end = prev
                    trimmedUTF16 += 1
                } else {
                    break
                }
            } else {
                break
            }
        }

        return (String(token[..<end]), trimmedUTF16)
    }
}

// MARK: - Occur Filter & Buffer Structure Tools

public enum OccurFilterChip: String, CaseIterable, Identifiable, Sendable {
    case openTasks
    case urls
    case math

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openTasks: "Open [ ]"
        case .urls: "URLs"
        case .math: "Math"
        }
    }
}

public struct OccurLineMatch: Identifiable, Sendable, Equatable {
    public let id: Int
    public let lineIndex: Int
    public let lineNumber: Int
    public let utf16Offset: Int
    public let text: String

    public init(id: Int, lineIndex: Int, lineNumber: Int, utf16Offset: Int, text: String) {
        self.id = id
        self.lineIndex = lineIndex
        self.lineNumber = lineNumber
        self.utf16Offset = utf16Offset
        self.text = text
    }
}

public enum ScratchbufBufferTools: Sendable {
    private struct LineSpan: Sendable {
        let index: Int
        let utf16Start: Int
        let contentUTF16Len: Int
        let fullUTF16Len: Int
        let text: String

        var isBlank: Bool {
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static let checkedCheckboxRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^[ \\t]*(?:(?:[-*+]|\\d+\\.)[ \\t]+)?\\[[xX]\\](?:[ \\t]|$)",
        options: []
    )

    private static let openCheckboxRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^[ \\t]*(?:(?:[-*+]|\\d+\\.)[ \\t]+)?\\[[ -]\\](?:[ \\t]|$)",
        options: []
    )

    private static let orgDoneHeadingRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^\\*+[ \\t]+DONE(?:[ \\t]|$)",
        options: []
    )

    private static let orgOpenTaskHeadingRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^\\*+[ \\t]+(?:" + "TO" + "DO|NEXT|WAITING)(?:[ \\t]|$)",
        options: []
    )

    private static func splitLinesWithOffsets(_ text: String) -> [LineSpan] {
        let ns = text as NSString
        let total = ns.length
        guard total > 0 else { return [] }

        var result: [LineSpan] = []
        var pos = 0
        var lineIndex = 0

        while pos <= total {
            let lf = ns.range(of: "\n", options: .literal, range: NSRange(location: pos, length: total - pos))
            let hasLF = lf.location != NSNotFound
            let segEnd = hasLF ? lf.location : total
            var contentEnd = segEnd
            if contentEnd > pos && ns.character(at: contentEnd - 1) == 0x000D {
                contentEnd -= 1
            }
            let contentLen = contentEnd - pos
            let fullLen = hasLF ? (segEnd + 1 - pos) : (total - pos)
            let lineText = ns.substring(with: NSRange(location: pos, length: contentLen))
            result.append(
                LineSpan(
                    index: lineIndex,
                    utf16Start: pos,
                    contentUTF16Len: contentLen,
                    fullUTF16Len: fullLen,
                    text: lineText
                )
            )
            if !hasLF { break }
            pos = segEnd + 1
            lineIndex += 1
        }

        return result
    }

    /// Returns the UTF-16 `NSRange` of the blank-line-delimited block containing `utf16Offset`,
    /// or `nil` if the buffer is empty/whitespace-only or the offset rests on a blank separator line.
    public static func blockRange(in text: String, around utf16Offset: Int) -> NSRange? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let lines = splitLinesWithOffsets(text)
        guard !lines.isEmpty else { return nil }

        let nsLen = (text as NSString).length
        let clamped = min(max(0, utf16Offset), nsLen)

        var targetIdx = lines.count - 1
        for span in lines {
            let spanEnd = span.utf16Start + span.fullUTF16Len
            if clamped < spanEnd || (clamped == spanEnd && span.index == lines.count - 1) {
                targetIdx = span.index
                break
            }
        }

        // If cursor is on the synthetic empty line right after a single trailing '\n', step back one line.
        if lines[targetIdx].isBlank {
            if targetIdx == lines.count - 1,
               lines[targetIdx].contentUTF16Len == 0,
               clamped == nsLen,
               targetIdx > 0,
               !lines[targetIdx - 1].isBlank {
                targetIdx -= 1
            } else {
                return nil
            }
        }

        var startIdx = targetIdx
        while startIdx > 0 && !lines[startIdx - 1].isBlank {
            startIdx -= 1
        }
        var endIdx = targetIdx
        while endIdx + 1 < lines.count && !lines[endIdx + 1].isBlank {
            endIdx += 1
        }

        let startOffset = lines[startIdx].utf16Start
        let endOffset = lines[endIdx].utf16Start + lines[endIdx].contentUTF16Len
        guard endOffset > startOffset else { return nil }
        return NSRange(location: startOffset, length: endOffset - startOffset)
    }

    /// Returns the UTF-16 `NSRange` from `heading`'s line start through the end of its subtree
    /// (right before the next heading with `level <= heading.level`, or EOF).
    public static func sectionRange(
        in text: String,
        for heading: ScratchbufOrgHeadingDTO,
        allHeadings: [ScratchbufOrgHeadingDTO]
    ) -> NSRange {
        let totalLen = (text as NSString).length
        let startOffset = min(max(0, heading.lineUtf16Start), totalLen)
        let sortedHeadings = allHeadings.sorted { $0.line < $1.line }
        let nextBoundary = sortedHeadings.first { candidate in
            candidate.line > heading.line && candidate.level <= heading.level
        }
        let endOffset: Int
        if let next = nextBoundary {
            endOffset = min(max(startOffset, next.lineUtf16Start), totalLen)
        } else {
            endOffset = totalLen
        }
        return NSRange(location: startOffset, length: endOffset - startOffset)
    }

    /// Filters buffer lines by case-insensitive substring `query` and/or `OccurFilterChip`.
    public static func occurMatches(
        in text: String,
        query: String,
        chip: OccurFilterChip?,
        analysis: ScratchbufAnalysisDTO
    ) -> [OccurLineMatch] {
        guard !text.isEmpty else { return [] }
        let lines = splitLinesWithOffsets(text)
        guard !lines.isEmpty else { return [] }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let mathLines: Set<Int> = chip == .math ? Set(analysis.ghosts.map(\.line)) : []
        let openCheckboxLines: Set<Int> = chip == .openTasks
            ? Set(analysis.checkboxes.filter { !$0.checked }.map(\.line))
            : []
        let linkSpans: [ScratchbufHighlightSpanDTO] = chip == .urls
            ? analysis.spans
                .filter { $0.kind == .mdLink || $0.kind == .orgLink }
                .sorted { lhs, rhs in
                    if lhs.utf16Start != rhs.utf16Start {
                        return lhs.utf16Start < rhs.utf16Start
                    }
                    return lhs.utf16Len < rhs.utf16Len
                }
            : []
        var linkCursor = 0

        var matches: [OccurLineMatch] = []
        for span in lines {
            if trimmedQuery.isEmpty && chip == nil && span.isBlank {
                continue
            }
            if !trimmedQuery.isEmpty && !span.text.localizedCaseInsensitiveContains(trimmedQuery) {
                continue
            }
            if let chip {
                let chipMatched: Bool
                switch chip {
                case .openTasks:
                    chipMatched = openCheckboxLines.contains(span.index) || isOpenTaskLine(span.text)
                case .urls:
                    chipMatched = containsURLLikeLink(
                        line: span,
                        linkSpans: linkSpans,
                        linkCursor: &linkCursor
                    )
                case .math:
                    chipMatched = mathLines.contains(span.index)
                }
                guard chipMatched else { continue }
            }
            matches.append(
                OccurLineMatch(
                    id: span.index,
                    lineIndex: span.index,
                    lineNumber: span.index + 1,
                    utf16Offset: span.utf16Start,
                    text: span.text
                )
            )
        }
        return matches
    }

    public static func countCompletedTasks(in text: String, formatMode: ScratchbufFormatMode) -> Int {
        guard !text.isEmpty else { return 0 }
        let checkOrgDone = (formatMode == .orgMode)
        if let fastCount = text.utf8.withContiguousStorageIfAvailable({ buffer in
            countCompletedTasksUTF8(buffer, checkOrgDone: checkOrgDone)
        }) {
            return fastCount
        }
        return countCompletedTasksUTF8(text.utf8, checkOrgDone: checkOrgDone)
    }

    private static func countCompletedTasksUTF8<C: BidirectionalCollection>(
        _ bytes: C,
        checkOrgDone: Bool
    ) -> Int where C.Element == UInt8 {
        var count = 0
        var lineStart = bytes.startIndex
        let end = bytes.endIndex

        while true {
            var scan = lineStart
            while scan < end && bytes[scan] != 0x0A { // '\n'
                bytes.formIndex(after: &scan)
            }
            var lineEnd = scan
            if lineEnd > lineStart {
                let prev = bytes.index(before: lineEnd)
                if bytes[prev] == 0x0D { // '\r'
                    lineEnd = prev
                }
            }
            if isCompletedTaskLineUTF8(bytes, from: lineStart, to: lineEnd, checkOrgDone: checkOrgDone) {
                count += 1
            }
            if scan == end { break }
            lineStart = bytes.index(after: scan)
        }
        return count
    }

    private static func isCompletedTaskLineUTF8<C: BidirectionalCollection>(
        _ bytes: C,
        from lineStart: C.Index,
        to lineEnd: C.Index,
        checkOrgDone: Bool
    ) -> Bool where C.Element == UInt8 {
        guard lineStart < lineEnd else { return false }

        // 1. Org-Mode DONE heading: ^\*+[ \t]+DONE(?:[ \t]|$)
        if checkOrgDone && bytes[lineStart] == 0x2A { // '*'
            var idx = lineStart
            while idx < lineEnd && bytes[idx] == 0x2A {
                bytes.formIndex(after: &idx)
            }
            let wsStart = idx
            while idx < lineEnd && (bytes[idx] == 0x20 || bytes[idx] == 0x09) {
                bytes.formIndex(after: &idx)
            }
            if idx > wsStart,
               idx < lineEnd, bytes[idx] == 0x44 { // 'D'
                bytes.formIndex(after: &idx)
                if idx < lineEnd, bytes[idx] == 0x4F { // 'O'
                    bytes.formIndex(after: &idx)
                    if idx < lineEnd, bytes[idx] == 0x4E { // 'N'
                        bytes.formIndex(after: &idx)
                        if idx < lineEnd, bytes[idx] == 0x45 { // 'E'
                            bytes.formIndex(after: &idx)
                            if idx == lineEnd || bytes[idx] == 0x20 || bytes[idx] == 0x09 {
                                return true
                            }
                        }
                    }
                }
            }
        }

        // 2. Checked checkbox: ^[ \t]*(?:(?:[-*+]|\d+\.)[ \t]+)?\[[xX]\](?:[ \t]|$)
        var idx = lineStart
        while idx < lineEnd && (bytes[idx] == 0x20 || bytes[idx] == 0x09) {
            bytes.formIndex(after: &idx)
        }
        guard idx < lineEnd else { return false }

        let first = bytes[idx]
        if first == 0x2D || first == 0x2A || first == 0x2B { // '-', '*', '+'
            bytes.formIndex(after: &idx)
            let wsStart = idx
            while idx < lineEnd && (bytes[idx] == 0x20 || bytes[idx] == 0x09) {
                bytes.formIndex(after: &idx)
            }
            guard idx > wsStart, idx < lineEnd else { return false }
        } else if first >= 0x30 && first <= 0x39 { // '0'...'9'
            while idx < lineEnd && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
                bytes.formIndex(after: &idx)
            }
            guard idx < lineEnd, bytes[idx] == 0x2E else { return false } // '.'
            bytes.formIndex(after: &idx)
            let wsStart = idx
            while idx < lineEnd && (bytes[idx] == 0x20 || bytes[idx] == 0x09) {
                bytes.formIndex(after: &idx)
            }
            guard idx > wsStart, idx < lineEnd else { return false }
        } else if first != 0x5B { // '['
            return false
        }

        guard bytes[idx] == 0x5B else { return false } // '['
        bytes.formIndex(after: &idx)
        guard idx < lineEnd, bytes[idx] == 0x78 || bytes[idx] == 0x58 else { return false } // 'x' / 'X'
        bytes.formIndex(after: &idx)
        guard idx < lineEnd, bytes[idx] == 0x5D else { return false } // ']'
        bytes.formIndex(after: &idx)
        return idx == lineEnd || bytes[idx] == 0x20 || bytes[idx] == 0x09
    }

    public static func sweepCompletedTasks(
        in text: String,
        formatMode: ScratchbufFormatMode
    ) -> (updated: String, sweptLines: [String], removedCount: Int) {
        guard !text.isEmpty else { return (text, [], 0) }
        let rawLines = text.components(separatedBy: "\n")
        var kept: [String] = []
        var swept: [String] = []
        kept.reserveCapacity(rawLines.count)

        for line in rawLines {
            let clean = ScratchbufCodec.stripTrailingCR(line)
            if isCompletedTaskLine(clean, formatMode: formatMode) {
                swept.append(clean)
            } else {
                kept.append(line)
            }
        }

        guard !swept.isEmpty else {
            return (text, [], 0)
        }
        return (updated: kept.joined(separator: "\n"), sweptLines: swept, removedCount: swept.count)
    }

    public static func dailyDateHeading(
        for date: Date,
        formatMode: ScratchbufFormatMode,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> String {
        let stamp = formattedDayStamp(for: date, calendar: calendar)
        switch formatMode {
        case .markdown:
            return "## \(stamp)"
        case .orgMode:
            return "* \(stamp)"
        case .none:
            return "--- \(stamp) ---"
        }
    }

    public static func bufferContainsDailyDivider(
        _ text: String,
        for date: Date,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Bool {
        guard !text.isEmpty else { return false }
        let stamp = formattedDayStamp(for: date, calendar: calendar)
        let mdHeading = "## \(stamp)"
        let orgHeading = "* \(stamp)"
        let plainHeading = "--- \(stamp) ---"

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = ScratchbufCodec.stripTrailingCR(rawLine).trimmingCharacters(in: .whitespaces)
            if trimmed == mdHeading
                || trimmed == orgHeading
                || trimmed == plainHeading
                || trimmed.hasPrefix("\(mdHeading) ")
                || trimmed.hasPrefix("\(orgHeading) ") {
                return true
            }
        }
        return false
    }

    public static func insertCapturedText(
        _ incoming: String,
        into existing: String,
        prepend: Bool,
        dailyDivider: Bool,
        formatMode: ScratchbufFormatMode,
        date: Date = Date(),
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> String {
        let normalizedIncoming = incoming
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedIncoming.isEmpty else { return existing }

        let heading = dailyDateHeading(for: date, formatMode: formatMode, calendar: calendar)
        let hasDivider = dailyDivider && bufferContainsDailyDivider(existing, for: date, calendar: calendar)

        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return dailyDivider ? "\(heading)\n\(normalizedIncoming)" : normalizedIncoming
        }

        if prepend {
            if dailyDivider {
                if hasDivider, let dividerIndex = dailyDividerLineIndex(in: existing, for: date, calendar: calendar) {
                    var lines = existing.components(separatedBy: "\n")
                    let incomingLines = normalizedIncoming.components(separatedBy: "\n")
                    lines.insert(contentsOf: incomingLines, at: dividerIndex + 1)
                    return lines.joined(separator: "\n")
                } else {
                    return "\(heading)\n\(normalizedIncoming)\n\n\(existing)"
                }
            } else {
                return "\(normalizedIncoming)\n\(existing)"
            }
        } else {
            if dailyDivider && !hasDivider {
                let sep = existing.hasSuffix("\n") ? "\n" : "\n\n"
                return existing + sep + heading + "\n" + normalizedIncoming
            } else {
                let sep = existing.hasSuffix("\n") ? "" : "\n"
                return existing + sep + normalizedIncoming
            }
        }
    }

    // MARK: - Private Buffer Tool Helpers

    private static func formattedDayStamp(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func dailyDividerLineIndex(
        in text: String,
        for date: Date,
        calendar: Calendar
    ) -> Int? {
        let stamp = formattedDayStamp(for: date, calendar: calendar)
        let mdHeading = "## \(stamp)"
        let orgHeading = "* \(stamp)"
        let plainHeading = "--- \(stamp) ---"
        let lines = text.components(separatedBy: "\n")
        for (idx, rawLine) in lines.enumerated() {
            let trimmed = ScratchbufCodec.stripTrailingCR(rawLine).trimmingCharacters(in: .whitespaces)
            if trimmed == mdHeading
                || trimmed == orgHeading
                || trimmed == plainHeading
                || trimmed.hasPrefix("\(mdHeading) ")
                || trimmed.hasPrefix("\(orgHeading) ") {
                return idx
            }
        }
        return nil
    }

    private static func isCompletedTaskLine(_ line: String, formatMode: ScratchbufFormatMode) -> Bool {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let regex = checkedCheckboxRegex,
           regex.firstMatch(in: line, options: [], range: range) != nil {
            return true
        }
        if formatMode == .orgMode,
           let orgRegex = orgDoneHeadingRegex,
           orgRegex.firstMatch(in: line, options: [], range: range) != nil {
            return true
        }
        return false
    }

    private static func isOpenTaskLine(_ line: String) -> Bool {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let regex = openCheckboxRegex,
           regex.firstMatch(in: line, options: [], range: range) != nil {
            return true
        }
        if let orgRegex = orgOpenTaskHeadingRegex,
           orgRegex.firstMatch(in: line, options: [], range: range) != nil {
            return true
        }
        return false
    }

    private static func containsURLLikeLink(
        line: LineSpan,
        linkSpans: [ScratchbufHighlightSpanDTO],
        linkCursor: inout Int
    ) -> Bool {
        let lower = line.text.lowercased()
        if lower.contains("http://") || lower.contains("https://") {
            return true
        }
        let lineStart = line.utf16Start
        let lineEnd = lineStart + line.contentUTF16Len
        while linkCursor < linkSpans.count {
            let candidate = linkSpans[linkCursor]
            if candidate.utf16Start + candidate.utf16Len <= lineStart {
                linkCursor += 1
            } else {
                break
            }
        }
        guard linkCursor < linkSpans.count else { return false }
        return linkSpans[linkCursor].utf16Start < lineEnd
    }
}

// MARK: - Rich Text Builder (RTF + Semantic HTML + Plain Text)

public enum ScratchbufRichTextBuilder: Sendable {
    private struct ParsedLine: Sendable {
        enum Kind: Sendable {
            case blank
            case heading(level: Int, text: String)
            case checkbox(checked: Bool, text: String)
            case bullet(text: String)
            case quote(text: String)
            case codeFence
            case codeLine(text: String)
            case paragraph(text: String)
        }

        let kind: Kind
    }

    private enum InlineSegment: Sendable {
        case text(String)
        case bold(String)
        case italic(String)
        case code(String)
        case strike(String)
        case link(label: String, url: String)
    }

    public static func buildRichText(
        from text: String,
        formatMode: ScratchbufFormatMode,
        analysis: ScratchbufAnalysisDTO,
        baseFontSize: CGFloat = 15
    ) -> (rtfData: Data?, htmlData: Data?, plainText: String) {
        _ = analysis
        guard !text.isEmpty else {
            return (nil, nil, "")
        }

        let parsedLines = parseLines(from: text, formatMode: formatMode)
        let htmlString = renderHTML(parsedLines, formatMode: formatMode)
        let htmlData = Data(htmlString.utf8)

        #if canImport(UIKit)
        let attributed = renderAttributedString(
            parsedLines,
            formatMode: formatMode,
            baseFontSize: max(10, baseFontSize)
        )
        let fullRange = NSRange(location: 0, length: attributed.length)
        let rtfData = try? attributed.data(
            from: fullRange,
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        return (rtfData: rtfData, htmlData: htmlData, plainText: text)
        #else
        return (rtfData: nil, htmlData: htmlData, plainText: text)
        #endif
    }

    private static func parseLines(from text: String, formatMode: ScratchbufFormatMode) -> [ParsedLine] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var result: [ParsedLine] = []
        result.reserveCapacity(rawLines.count)
        var inCodeBlock = false

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if formatMode == .markdown && trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                result.append(ParsedLine(kind: .codeFence))
                continue
            }
            if formatMode == .orgMode {
                let lower = trimmed.lowercased()
                if lower.hasPrefix("#+begin_src") || lower.hasPrefix("#+begin_example") {
                    inCodeBlock = true
                    result.append(ParsedLine(kind: .codeFence))
                    continue
                }
                if lower.hasPrefix("#+end_src") || lower.hasPrefix("#+end_example") {
                    inCodeBlock = false
                    result.append(ParsedLine(kind: .codeFence))
                    continue
                }
            }
            if inCodeBlock {
                result.append(ParsedLine(kind: .codeLine(text: rawLine)))
                continue
            }
            if trimmed.isEmpty {
                result.append(ParsedLine(kind: .blank))
                continue
            }

            if formatMode == .markdown, let (level, body) = parseMarkdownHeading(trimmed) {
                result.append(ParsedLine(kind: .heading(level: level, text: body)))
                continue
            }
            if formatMode == .orgMode, let (level, body) = parseOrgHeading(rawLine) {
                result.append(ParsedLine(kind: .heading(level: level, text: body)))
                continue
            }

            if formatMode != .none, let parsedBox = ScratchbufCodec.parseCheckboxLine(rawLine) {
                let body = ScratchbufCodec.strippedCheckboxText(rawLine)
                result.append(ParsedLine(kind: .checkbox(checked: parsedBox.checked, text: body)))
                continue
            }

            if formatMode == .markdown && (trimmed.hasPrefix("> ") || trimmed == ">") {
                let body = trimmed == ">" ? "" : String(trimmed.dropFirst(2))
                result.append(ParsedLine(kind: .quote(text: body)))
                continue
            }

            let isStarBullet = trimmed.hasPrefix("* ")
                && (formatMode == .markdown || (formatMode == .orgMode && (rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t"))))
            if formatMode != .none,
               trimmed.hasPrefix("- ") || trimmed.hasPrefix("+ ") || isStarBullet {
                result.append(ParsedLine(kind: .bullet(text: String(trimmed.dropFirst(2)))))
                continue
            }

            result.append(ParsedLine(kind: .paragraph(text: rawLine)))
        }

        return result
    }

    private static func parseMarkdownHeading(_ trimmed: String) -> (level: Int, body: String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " else { return nil }
        return (hashes, String(trimmed.dropFirst(hashes + 1)))
    }

    private static func parseOrgHeading(_ rawLine: String) -> (level: Int, body: String)? {
        guard !rawLine.hasPrefix(" "), !rawLine.hasPrefix("\t") else { return nil }
        var stars = 0
        for ch in rawLine {
            if ch == "*" { stars += 1 } else { break }
        }
        guard (1...6).contains(stars), rawLine.dropFirst(stars).first == " " else { return nil }
        let body = String(rawLine.dropFirst(stars + 1))
        if stars == 1 {
            let trimmedBody = body.trimmingCharacters(in: .whitespaces)
            if trimmedBody.hasPrefix("[ ]")
                || trimmedBody.hasPrefix("[x]")
                || trimmedBody.hasPrefix("[X]")
                || trimmedBody.hasPrefix("[-]") {
                return nil
            }
        }
        return (stars, body)
    }

    private static let markdownInlineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)|`([^`\\n]+)`|https?://[^\\s<>\"')]+|\\*\\*([^\\s*\\n](?:[^*\\n]*[^\\s*\\n])?)\\*\\*|~~([^\\s~\\n](?:[^~\\n]*[^\\s~\\n])?)~~|(?<![\\w*])\\*([^\\s*\\n](?:[^*\\n]*[^\\s*\\n])?)\\*(?![\\w*])",
        options: []
    )

    private static let orgInlineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\[\\[([^\\]\\n]+)\\]\\[([^\\]\\n]+)\\]\\]|\\[\\[([^\\]\\n]+)\\]\\]|https?://[^\\s<>\"'\\]]+|(?<![\\w~])~([^\\s~\\n](?:[^~\\n]*[^\\s~\\n])?)~(?![\\w~])|(?<![\\w=])=([^\\s=\\n](?:[^=\\n]*[^\\s=\\n])?)=(?![\\w=])|(?<![\\w*])\\*([^\\s*\\n](?:[^*\\n]*[^\\s*\\n])?)\\*(?![\\w*])|(?<![\\w/:])/([^\\s/\\n](?:[^/\\n]*[^\\s/\\n])?)/(?![\\w/])|(?<![\\w+])\\+([^\\s+\\n](?:[^+\\n]*[^\\s+\\n])?)\\+(?![\\w+])",
        options: []
    )

    private static func parseInlineSegments(_ text: String, formatMode: ScratchbufFormatMode) -> [InlineSegment] {
        guard formatMode != .none, !text.isEmpty else { return [.text(text)] }
        let regex = (formatMode == .orgMode) ? orgInlineRegex : markdownInlineRegex
        guard let regex else { return [.text(text)] }

        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [.text(text)] }

        var segments: [InlineSegment] = []
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                let plain = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                segments.append(.text(plain))
            }

            if formatMode == .markdown {
                if match.range(at: 1).location != NSNotFound, match.range(at: 2).location != NSNotFound {
                    segments.append(.link(label: ns.substring(with: match.range(at: 1)), url: ns.substring(with: match.range(at: 2))))
                } else if match.range(at: 3).location != NSNotFound {
                    segments.append(.code(ns.substring(with: match.range(at: 3))))
                } else if match.range(at: 4).location != NSNotFound {
                    segments.append(.bold(ns.substring(with: match.range(at: 4))))
                } else if match.range(at: 5).location != NSNotFound {
                    segments.append(.strike(ns.substring(with: match.range(at: 5))))
                } else if match.range(at: 6).location != NSNotFound {
                    segments.append(.italic(ns.substring(with: match.range(at: 6))))
                } else {
                    segments.append(.text(ns.substring(with: match.range)))
                }
            } else {
                if match.range(at: 1).location != NSNotFound, match.range(at: 2).location != NSNotFound {
                    segments.append(.link(label: ns.substring(with: match.range(at: 2)), url: ns.substring(with: match.range(at: 1))))
                } else if match.range(at: 3).location != NSNotFound {
                    let url = ns.substring(with: match.range(at: 3))
                    segments.append(.link(label: url, url: url))
                } else if match.range(at: 4).location != NSNotFound {
                    segments.append(.code(ns.substring(with: match.range(at: 4))))
                } else if match.range(at: 5).location != NSNotFound {
                    segments.append(.code(ns.substring(with: match.range(at: 5))))
                } else if match.range(at: 6).location != NSNotFound {
                    segments.append(.bold(ns.substring(with: match.range(at: 6))))
                } else if match.range(at: 7).location != NSNotFound {
                    segments.append(.italic(ns.substring(with: match.range(at: 7))))
                } else if match.range(at: 8).location != NSNotFound {
                    segments.append(.strike(ns.substring(with: match.range(at: 8))))
                } else {
                    segments.append(.text(ns.substring(with: match.range)))
                }
            }

            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            segments.append(.text(ns.substring(from: cursor)))
        }
        return segments
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func renderInlineHTML(_ text: String, formatMode: ScratchbufFormatMode) -> String {
        let segments = parseInlineSegments(text, formatMode: formatMode)
        var out = ""
        for segment in segments {
            switch segment {
            case .text(let s):
                out += escapeHTML(s)
            case .bold(let s):
                out += "<strong>\(escapeHTML(s))</strong>"
            case .italic(let s):
                out += "<em>\(escapeHTML(s))</em>"
            case .code(let s):
                out += "<code>\(escapeHTML(s))</code>"
            case .strike(let s):
                out += "<del>\(escapeHTML(s))</del>"
            case .link(let label, let url):
                out += "<a href=\"\(escapeHTML(url))\">\(escapeHTML(label))</a>"
            }
        }
        return out
    }

    private static func renderHTML(_ lines: [ParsedLine], formatMode: ScratchbufFormatMode) -> String {
        var blocks: [String] = []
        var listItems: [String] = []
        var codeBuffer: [String] = []

        func flushList() {
            guard !listItems.isEmpty else { return }
            blocks.append("<ul>\n" + listItems.joined(separator: "\n") + "\n</ul>")
            listItems.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            guard !codeBuffer.isEmpty else { return }
            blocks.append("<pre><code>" + escapeHTML(codeBuffer.joined(separator: "\n")) + "</code></pre>")
            codeBuffer.removeAll(keepingCapacity: true)
        }

        for line in lines {
            switch line.kind {
            case .codeFence:
                flushList()
                flushCode()
            case .codeLine(let text):
                flushList()
                codeBuffer.append(text)
            case .bullet(let text):
                flushCode()
                listItems.append("<li>\(renderInlineHTML(text, formatMode: formatMode))</li>")
            case .checkbox(let checked, let text):
                flushCode()
                let glyph = checked ? "☑" : "☐"
                let body = renderInlineHTML(text, formatMode: formatMode)
                let content = checked ? "<del>\(body)</del>" : body
                listItems.append("<li>\(glyph) \(content)</li>")
            case .heading(let level, let text):
                flushList()
                flushCode()
                let clamped = min(max(1, level), 6)
                blocks.append("<h\(clamped)>\(renderInlineHTML(text, formatMode: formatMode))</h\(clamped)>")
            case .quote(let text):
                flushList()
                flushCode()
                blocks.append("<blockquote>\(renderInlineHTML(text, formatMode: formatMode))</blockquote>")
            case .paragraph(let text):
                flushList()
                flushCode()
                blocks.append("<p>\(renderInlineHTML(text, formatMode: formatMode))</p>")
            case .blank:
                flushList()
                flushCode()
            }
        }
        flushList()
        flushCode()

        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>"
            + blocks.joined(separator: "\n")
            + "</body></html>"
    }

    #if canImport(UIKit)
    private static func renderAttributedString(
        _ lines: [ParsedLine],
        formatMode: ScratchbufFormatMode,
        baseFontSize: CGFloat
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseFont = UIFont.systemFont(ofSize: baseFontSize)
        let boldFont = UIFont.boldSystemFont(ofSize: baseFontSize)
        let italicFont = UIFont.italicSystemFont(ofSize: baseFontSize)
        let monoFont = UIFont.monospacedSystemFont(ofSize: max(10, baseFontSize - 1), weight: .regular)

        let visibleLines = lines.filter {
            if case .codeFence = $0.kind { return false }
            return true
        }

        for (index, line) in visibleLines.enumerated() {
            switch line.kind {
            case .blank:
                break
            case .codeFence:
                continue
            case .codeLine(let text):
                result.append(NSAttributedString(string: text, attributes: [.font: monoFont]))
            case .heading(let level, let text):
                let scale: CGFloat = switch level {
                case 1: 1.45
                case 2: 1.25
                case 3: 1.12
                default: 1.05
                }
                let headingFont = UIFont.boldSystemFont(ofSize: round(baseFontSize * scale))
                appendInline(
                    text,
                    formatMode: formatMode,
                    baseFont: headingFont,
                    boldFont: headingFont,
                    italicFont: italicFont,
                    monoFont: monoFont,
                    strikethrough: false,
                    into: result
                )
            case .checkbox(let checked, let text):
                let prefix = checked ? "☑ " : "☐ "
                result.append(NSAttributedString(string: prefix, attributes: [.font: baseFont]))
                appendInline(
                    text,
                    formatMode: formatMode,
                    baseFont: baseFont,
                    boldFont: boldFont,
                    italicFont: italicFont,
                    monoFont: monoFont,
                    strikethrough: checked,
                    into: result
                )
            case .bullet(let text):
                result.append(NSAttributedString(string: "• ", attributes: [.font: baseFont]))
                appendInline(
                    text,
                    formatMode: formatMode,
                    baseFont: baseFont,
                    boldFont: boldFont,
                    italicFont: italicFont,
                    monoFont: monoFont,
                    strikethrough: false,
                    into: result
                )
            case .quote(let text):
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.headIndent = 14
                paragraphStyle.firstLineHeadIndent = 14
                let start = result.length
                appendInline(
                    text,
                    formatMode: formatMode,
                    baseFont: italicFont,
                    boldFont: boldFont,
                    italicFont: italicFont,
                    monoFont: monoFont,
                    strikethrough: false,
                    into: result
                )
                if result.length > start {
                    result.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: start, length: result.length - start))
                }
            case .paragraph(let text):
                appendInline(
                    text,
                    formatMode: formatMode,
                    baseFont: baseFont,
                    boldFont: boldFont,
                    italicFont: italicFont,
                    monoFont: monoFont,
                    strikethrough: false,
                    into: result
                )
            }

            if index + 1 < visibleLines.count {
                result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
            }
        }

        return result
    }

    private static func appendInline(
        _ text: String,
        formatMode: ScratchbufFormatMode,
        baseFont: UIFont,
        boldFont: UIFont,
        italicFont: UIFont,
        monoFont: UIFont,
        strikethrough: Bool,
        into target: NSMutableAttributedString
    ) {
        let segments = parseInlineSegments(text, formatMode: formatMode)
        for segment in segments {
            var attrs: [NSAttributedString.Key: Any] = [.font: baseFont]
            if strikethrough {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            switch segment {
            case .text(let s):
                target.append(NSAttributedString(string: s, attributes: attrs))
            case .bold(let s):
                attrs[.font] = boldFont
                target.append(NSAttributedString(string: s, attributes: attrs))
            case .italic(let s):
                attrs[.font] = italicFont
                target.append(NSAttributedString(string: s, attributes: attrs))
            case .code(let s):
                attrs[.font] = monoFont
                target.append(NSAttributedString(string: s, attributes: attrs))
            case .strike(let s):
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                target.append(NSAttributedString(string: s, attributes: attrs))
            case .link(let label, let urlString):
                if let url = URL(string: urlString) {
                    attrs[.link] = url
                }
                target.append(NSAttributedString(string: label, attributes: attrs))
            }
        }
    }
    #endif
}
