// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation

/// A pure, range-scoped buffer mutation produced by `EditorTextTransforms`.
public struct EditorTextEdit: Sendable, Equatable {
    public let rawRange: NSRange
    public let replacement: String
    public let targetRawSelection: NSRange

    public init(rawRange: NSRange, replacement: String, targetRawSelection: NSRange) {
        self.rawRange = rawRange
        self.replacement = replacement
        self.targetRawSelection = targetRawSelection
    }

    public init(rawRange: NSRange, replacement: String, targetRawCaret: Int) {
        self.rawRange = rawRange
        self.replacement = replacement
        self.targetRawSelection = NSRange(location: targetRawCaret, length: 0)
    }
}

/// Compact O(delta) undo record with burst coalescing (prevents full-buffer 100+ MB undo RAM growth).
@MainActor
public final class CompactUndoDeltaBox {
    public var location: Int
    public var oldSubstring: String
    public var newSubstring: String
    public var oldCaret: Int
    public var newCaret: Int
    public var timestamp: TimeInterval

    public init(
        location: Int,
        oldSubstring: String,
        newSubstring: String,
        oldCaret: Int,
        newCaret: Int,
        timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) {
        self.location = location
        self.oldSubstring = oldSubstring
        self.newSubstring = newSubstring
        self.oldCaret = oldCaret
        self.newCaret = newCaret
        self.timestamp = timestamp
    }

    /// Coalesces a contiguous single-character non-whitespace insertion within `0.75s` in-place.
    public func tryCoalesceInsert(rawRange: NSRange, replacement: String, nextCaret: Int, now: TimeInterval) -> Bool {
        guard rawRange.length == 0,
              replacement.count == 1,
              !(replacement.first?.isWhitespace ?? true),
              now - timestamp < 0.75,
              rawRange.location == location + (newSubstring as NSString).length else {
            return false
        }
        newSubstring.append(replacement)
        newCaret = nextCaret
        timestamp = now
        return true
    }

    /// Applies the reverse of this delta to `currentText`, returning the restored buffer and paired redo delta.
    public func applyReverse(to currentText: String) -> (restoredText: String, redoBox: CompactUndoDeltaBox)? {
        let ns = currentText as NSString
        let expectedLen = (newSubstring as NSString).length
        guard location >= 0, location + expectedLen <= ns.length else { return nil }
        let currentRange = NSRange(location: location, length: expectedLen)
        guard ns.substring(with: currentRange) == newSubstring else { return nil }
        let restored = ns.replacingCharacters(in: currentRange, with: oldSubstring)
        let redo = CompactUndoDeltaBox(
            location: location,
            oldSubstring: newSubstring,
            newSubstring: oldSubstring,
            oldCaret: newCaret,
            newCaret: oldCaret
        )
        return (restored, redo)
    }
}

/// Pure, unit-testable text editing transforms with strict `\n` (`U+000A`) parity with Rust `split_lines_verbatim`.
public enum EditorTextTransforms: Sendable {
    // MARK: - Strict `\n` Line Helpers

    public static func strictLFLineRange(in ns: NSString, at utf16Offset: Int) -> NSRange {
        let totalLen = ns.length
        guard totalLen > 0 else { return NSRange(location: 0, length: 0) }
        let clamped = min(max(0, utf16Offset), totalLen)

        var lineStart = 0
        if clamped > 0 {
            let backRange = NSRange(location: 0, length: clamped)
            let prevLF = ns.range(of: "\n", options: [.literal, .backwards], range: backRange)
            if prevLF.location != NSNotFound {
                lineStart = prevLF.location + 1
            }
        }

        let fwdRange = NSRange(location: lineStart, length: totalLen - lineStart)
        let nextLF = ns.range(of: "\n", options: .literal, range: fwdRange)
        let lineEnd = nextLF.location != NSNotFound ? (nextLF.location + 1) : totalLen
        return NSRange(location: lineStart, length: lineEnd - lineStart)
    }

    public static func strictLFLineContentRange(in ns: NSString, lineRange: NSRange) -> NSRange {
        var len = lineRange.length
        if len > 0 && ns.character(at: lineRange.location + len - 1) == 0x000A {
            len -= 1
        }
        if len > 0 && ns.character(at: lineRange.location + len - 1) == 0x000D {
            len -= 1
        }
        return NSRange(location: lineRange.location, length: len)
    }

    public static func strictLFLineIndex(in ns: NSString, at utf16Offset: Int) -> Int {
        let limit = min(max(0, utf16Offset), ns.length)
        var count = 0
        var pos = 0
        while pos < limit {
            let lf = ns.range(of: "\n", options: .literal, range: NSRange(location: pos, length: limit - pos))
            if lf.location == NSNotFound { break }
            count += 1
            pos = lf.location + 1
        }
        return count
    }

    public static func strictLFLineText(in text: String, lineIndex targetLine: Int) -> String? {
        guard targetLine >= 0 else { return nil }
        let ns = text as NSString
        let total = ns.length
        var pos = 0
        var current = 0
        while pos <= total {
            let lf = ns.range(of: "\n", options: .literal, range: NSRange(location: pos, length: total - pos))
            let segEnd = lf.location != NSNotFound ? lf.location : total
            if current == targetLine {
                var contentEnd = segEnd
                if contentEnd > pos && ns.character(at: contentEnd - 1) == 0x000D {
                    contentEnd -= 1
                }
                return ns.substring(with: NSRange(location: pos, length: contentEnd - pos))
            }
            if lf.location == NSNotFound { break }
            pos = lf.location + 1
            current += 1
        }
        return nil
    }

    /// Computes the minimal UTF-16 `(range, replacement)` transforming `oldText` into `newText`.
    public static func minimalUTF16Diff(from oldText: String, to newText: String) -> (range: NSRange, replacement: String)? {
        guard oldText != newText else { return nil }
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length
        let minLen = min(oldLen, newLen)

        var prefix = 0
        while prefix < minLen && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }

        var suffix = 0
        let maxSuffix = minLen - prefix
        while suffix < maxSuffix
            && oldNS.character(at: oldLen - 1 - suffix) == newNS.character(at: newLen - 1 - suffix) {
            suffix += 1
        }

        let replaceRange = NSRange(location: prefix, length: oldLen - prefix - suffix)
        let insertedRange = NSRange(location: prefix, length: newLen - prefix - suffix)
        return (range: replaceRange, replacement: newNS.substring(with: insertedRange))
    }

    // MARK: - Auto-Continue Lists, Checkboxes, Blockquotes & Indentation on Return (P0 Overflow Fix + F5.3)

    private static let checkboxPrefixes = [" [ ] ", " [x] ", " [X] ", " [-] "]

    public static func autoContinueReturn(
        in text: String,
        atRawOffset rawLoc: Int,
        markdownEnabled: Bool,
        orgModeEnabled: Bool
    ) -> EditorTextEdit? {
        let ns = text as NSString
        let clampedLoc = min(max(0, rawLoc), ns.length)
        let lineRange = strictLFLineRange(in: ns, at: clampedLoc)
        let contentRange = strictLFLineContentRange(in: ns, lineRange: lineRange)
        let lineContent = ns.substring(with: contentRange)
        let cursorCol = clampedLoc - lineRange.location

        var indentEndIdx = lineContent.startIndex
        while indentEndIdx < lineContent.endIndex && (lineContent[indentEndIdx] == " " || lineContent[indentEndIdx] == "\t") {
            indentEndIdx = lineContent.index(after: indentEndIdx)
        }
        let indent = String(lineContent[..<indentEndIdx])
        let rest = String(lineContent[indentEndIdx...])
        let indentU16 = (indent as NSString).length

        if markdownEnabled || orgModeEnabled {
            // 1. Checkbox prefix: `- [ ] `, `- [x] `, `- [X] `, `- [-] ` (and `+` or indented/Markdown `*`)
            if let bullet = rest.first,
               bullet == "-" || bullet == "+" || (bullet == "*" && (!orgModeEnabled || !indent.isEmpty)) {
                let afterBullet = rest.dropFirst()
                for boxPrefix in checkboxPrefixes {
                    if afterBullet.hasPrefix(boxPrefix) {
                        let fullPrefixLen = indentU16 + 1 + (boxPrefix as NSString).length
                        guard cursorCol >= fullPrefixLen else { return nil }
                        let remainder = String(afterBullet.dropFirst(boxPrefix.count))
                        if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                            return EditorTextEdit(rawRange: contentRange, replacement: "", targetRawCaret: contentRange.location)
                        }
                        let nextPrefix = "\n\(indent)\(bullet) [ ] "
                        return EditorTextEdit(
                            rawRange: NSRange(location: clampedLoc, length: 0),
                            replacement: nextPrefix,
                            targetRawCaret: clampedLoc + (nextPrefix as NSString).length
                        )
                    }
                }

                // 2. Unordered bullet prefix: `- `, `+ `, or `* ` (never top-level Org heading `* `)
                if afterBullet.hasPrefix(" ") {
                    let fullPrefixLen = indentU16 + 2
                    guard cursorCol >= fullPrefixLen else { return nil }
                    let remainder = String(afterBullet.dropFirst())
                    if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                        return EditorTextEdit(rawRange: contentRange, replacement: "", targetRawCaret: contentRange.location)
                    }
                    let nextPrefix = "\n\(indent)\(bullet) "
                    return EditorTextEdit(
                        rawRange: NSRange(location: clampedLoc, length: 0),
                        replacement: nextPrefix,
                        targetRawCaret: clampedLoc + (nextPrefix as NSString).length
                    )
                }
            }

            // 3. Ordered numbered list prefix: `1. `, `2. `, ... (capped to <= 4 digits + overflow-safe!)
            var digitEnd = rest.startIndex
            var digitCount = 0
            while digitEnd < rest.endIndex && rest[digitEnd].isASCII && rest[digitEnd].isNumber {
                digitEnd = rest.index(after: digitEnd)
                digitCount += 1
                if digitCount > 4 { break }
            }
            if digitCount >= 1 && digitCount <= 4,
               rest[digitEnd...].hasPrefix(". "),
               let num = Int(rest[..<digitEnd]),
               num < 9999 {
                let (nextNum, didOverflow) = num.addingReportingOverflow(1)
                if !didOverflow {
                    let fullPrefixLen = indentU16 + digitCount + 2
                    guard cursorCol >= fullPrefixLen else { return nil }
                    let remainder = String(rest[digitEnd...].dropFirst(2))
                    if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                        return EditorTextEdit(rawRange: contentRange, replacement: "", targetRawCaret: contentRange.location)
                    }
                    let nextPrefix = "\n\(indent)\(nextNum). "
                    return EditorTextEdit(
                        rawRange: NSRange(location: clampedLoc, length: 0),
                        replacement: nextPrefix,
                        targetRawCaret: clampedLoc + (nextPrefix as NSString).length
                    )
                }
            }

            // 4. F5.3 Markdown blockquote continuation / exit (`> `, `> > `, `>> `)
            if markdownEnabled && rest.hasPrefix(">") {
                var idx = rest.startIndex
                while idx < rest.endIndex && rest[idx] == ">" {
                    idx = rest.index(after: idx)
                    if idx < rest.endIndex && rest[idx] == " " {
                        idx = rest.index(after: idx)
                    }
                }
                let quotePrefix = String(rest[..<idx])
                let quotePrefixU16 = (quotePrefix as NSString).length
                let remainder = String(rest[idx...])
                if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                    guard cursorCol >= indentU16 + quotePrefixU16 else { return nil }
                    return EditorTextEdit(rawRange: contentRange, replacement: "", targetRawCaret: contentRange.location)
                }
                if quotePrefix.hasSuffix(" ") && cursorCol >= indentU16 + quotePrefixU16 {
                    let nextPrefix = "\n\(indent)\(quotePrefix)"
                    return EditorTextEdit(
                        rawRange: NSRange(location: clampedLoc, length: 0),
                        replacement: nextPrefix,
                        targetRawCaret: clampedLoc + (nextPrefix as NSString).length
                    )
                }
            }
        }

        // 5. Preserve leading spaces/tabs indentation on Return when line has non-whitespace content
        if !indent.isEmpty && !rest.isEmpty && cursorCol >= indentU16 {
            let nextPrefix = "\n\(indent)"
            return EditorTextEdit(
                rawRange: NSRange(location: clampedLoc, length: 0),
                replacement: nextPrefix,
                targetRawCaret: clampedLoc + (nextPrefix as NSString).length
            )
        }

        return nil
    }

    // MARK: - F5.2 Selection-Wrap Smart Pairs

    private static let smartPairClosing: [String: String] = [
        "*": "*",
        "_": "_",
        "`": "`",
        "~": "~",
        "[": "]",
        "(": ")",
        "\"": "\"",
    ]

    /// When typing `*`, `_`, `` ` ``, `~`, `[`, `(`, or `"` over a non-empty selection, wraps the selected
    /// text with the matching pair and preserves the selection inside the delimiters.
    public static func smartPairWrap(
        in text: String,
        rawSelection: NSRange,
        typedText: String
    ) -> EditorTextEdit? {
        guard rawSelection.length > 0,
              let close = smartPairClosing[typedText] else {
            return nil
        }
        let ns = text as NSString
        guard rawSelection.location >= 0,
              rawSelection.location + rawSelection.length <= ns.length else {
            return nil
        }
        let selected = ns.substring(with: rawSelection)
        let wrapped = "\(typedText)\(selected)\(close)"
        let openLen = (typedText as NSString).length
        return EditorTextEdit(
            rawRange: rawSelection,
            replacement: wrapped,
            targetRawSelection: NSRange(location: rawSelection.location + openLen, length: rawSelection.length)
        )
    }

    // MARK: - F5.2 Smart Backspace

    /// Deletes an auto-inserted list/checkbox/quote prefix or 2-space indent unit in one tap when pressing
    /// Backspace on an empty cursor immediately following that prefix/indent.
    public static func smartBackspace(
        in text: String,
        caretRawOffset: Int,
        markdownEnabled: Bool,
        orgModeEnabled: Bool
    ) -> EditorTextEdit? {
        let ns = text as NSString
        guard caretRawOffset > 0, caretRawOffset <= ns.length else { return nil }
        let lineRange = strictLFLineRange(in: ns, at: caretRawOffset)
        let col = caretRawOffset - lineRange.location
        guard col > 0 else { return nil }

        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: col))

        var indentEndIdx = beforeCaret.startIndex
        while indentEndIdx < beforeCaret.endIndex && (beforeCaret[indentEndIdx] == " " || beforeCaret[indentEndIdx] == "\t") {
            indentEndIdx = beforeCaret.index(after: indentEndIdx)
        }
        let indent = String(beforeCaret[..<indentEndIdx])
        let rest = String(beforeCaret[indentEndIdx...])
        let indentU16 = (indent as NSString).length
        let restStart = lineRange.location + indentU16

        if rest.isEmpty {
            // Empty cursor right after a 2-space indent unit at line start
            if indent.hasSuffix("  ") {
                return EditorTextEdit(
                    rawRange: NSRange(location: caretRawOffset - 2, length: 2),
                    replacement: "",
                    targetRawCaret: caretRawOffset - 2
                )
            }
            return nil
        }

        if markdownEnabled || orgModeEnabled {
            // Checkbox prefix: `- [ ] `, `- [x] `, `- [X] `, `- [-] ` (and `+` or indented/Markdown `*`)
            if let bullet = rest.first,
               bullet == "-" || bullet == "+" || (bullet == "*" && (!orgModeEnabled || !indent.isEmpty)) {
                let afterBullet = String(rest.dropFirst())
                if checkboxPrefixes.contains(afterBullet) || afterBullet == " " {
                    return EditorTextEdit(
                        rawRange: NSRange(location: restStart, length: caretRawOffset - restStart),
                        replacement: "",
                        targetRawCaret: restStart
                    )
                }
            }

            // Ordered list prefix: `<1..4 digits>. `
            if rest.hasSuffix(". ") {
                let digitsPart = rest.dropLast(2)
                if !digitsPart.isEmpty && digitsPart.count <= 4 && digitsPart.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    return EditorTextEdit(
                        rawRange: NSRange(location: restStart, length: caretRawOffset - restStart),
                        replacement: "",
                        targetRawCaret: restStart
                    )
                }
            }

            // Markdown blockquote prefix: `> ` (removes one trailing `> ` unit at a time)
            if markdownEnabled && rest.hasSuffix("> ") {
                let prefixBeforeUnit = rest.dropLast(2)
                if prefixBeforeUnit.allSatisfy({ $0 == ">" || $0 == " " }) {
                    let removeStart = caretRawOffset - 2
                    return EditorTextEdit(
                        rawRange: NSRange(location: removeStart, length: 2),
                        replacement: "",
                        targetRawCaret: removeStart
                    )
                }
            }
        }

        return nil
    }

    // MARK: - F5.4 Active Math Ghost For Tab

    /// Returns the active math ghost on the current line when the caret sits after `=` so `Tab` stamps in-place.
    public static func activeMathGhostForTab(
        in ghosts: [ScratchbufMathGhostDTO],
        rawCaret: Int,
        text: String,
        isDismissed: (ScratchbufMathGhostDTO) -> Bool
    ) -> ScratchbufMathGhostDTO? {
        guard !ghosts.isEmpty else { return nil }
        let currentLine = strictLFLineIndex(in: text as NSString, at: rawCaret)
        return ghosts.first { ghost in
            ghost.line == currentLine
                && !isDismissed(ghost)
                && rawCaret >= ghost.utf16Offset
        }
    }

    // MARK: - Whole-Line Indent & Outdent

    public static func indentLines(in text: String, rawSelection: NSRange) -> EditorTextEdit? {
        let ns = text as NSString
        guard rawSelection.location >= 0, rawSelection.location + rawSelection.length <= ns.length else { return nil }
        let firstLine = strictLFLineRange(in: ns, at: rawSelection.location)
        let endAnchor = rawSelection.length > 0 ? max(rawSelection.location, rawSelection.location + rawSelection.length - 1) : rawSelection.location
        let lastLine = strictLFLineRange(in: ns, at: endAnchor)
        let blockRange = NSRange(location: firstLine.location, length: (lastLine.location + lastLine.length) - firstLine.location)
        let blockText = ns.substring(with: blockRange)

        let lines = blockText.components(separatedBy: "\n")
        var indentedLines: [String] = []
        indentedLines.reserveCapacity(lines.count)
        var indentedCount = 0

        for (idx, line) in lines.enumerated() {
            if idx == lines.count - 1 && line.isEmpty && blockText.hasSuffix("\n") {
                indentedLines.append("")
            } else {
                indentedLines.append("  " + line)
                indentedCount += 1
            }
        }

        guard indentedCount > 0 else { return nil }
        let replacement = indentedLines.joined(separator: "\n")
        let newSelStart = rawSelection.location + 2
        let newSelLen = rawSelection.length > 0 ? (rawSelection.length + max(0, (indentedCount - 1) * 2)) : 0
        return EditorTextEdit(
            rawRange: blockRange,
            replacement: replacement,
            targetRawSelection: NSRange(location: newSelStart, length: newSelLen)
        )
    }

    public static func outdentLines(in text: String, rawSelection: NSRange) -> EditorTextEdit? {
        let ns = text as NSString
        guard rawSelection.location >= 0, rawSelection.location + rawSelection.length <= ns.length else { return nil }
        let firstLine = strictLFLineRange(in: ns, at: rawSelection.location)
        let endAnchor = rawSelection.length > 0 ? max(rawSelection.location, rawSelection.location + rawSelection.length - 1) : rawSelection.location
        let lastLine = strictLFLineRange(in: ns, at: endAnchor)
        let blockRange = NSRange(location: firstLine.location, length: (lastLine.location + lastLine.length) - firstLine.location)
        let blockText = ns.substring(with: blockRange)

        let lines = blockText.components(separatedBy: "\n")
        var outdentedLines: [String] = []
        outdentedLines.reserveCapacity(lines.count)
        var totalRemoved = 0
        var removedOnFirstLine = 0

        for (idx, line) in lines.enumerated() {
            if idx == lines.count - 1 && line.isEmpty && blockText.hasSuffix("\n") {
                outdentedLines.append("")
                continue
            }
            let removed: Int
            if line.hasPrefix("  ") {
                outdentedLines.append(String(line.dropFirst(2)))
                removed = 2
            } else if line.hasPrefix(" ") || line.hasPrefix("\t") {
                outdentedLines.append(String(line.dropFirst(1)))
                removed = 1
            } else {
                outdentedLines.append(line)
                removed = 0
            }
            if idx == 0 {
                removedOnFirstLine = removed
            }
            totalRemoved += removed
        }

        guard totalRemoved > 0 else { return nil }
        let replacement = outdentedLines.joined(separator: "\n")
        let startShift = min(removedOnFirstLine, max(0, rawSelection.location - firstLine.location))
        let newSelStart = max(firstLine.location, rawSelection.location - startShift)
        let newSelLen = rawSelection.length > 0 ? max(0, rawSelection.length - (totalRemoved - startShift)) : 0
        return EditorTextEdit(
            rawRange: blockRange,
            replacement: replacement,
            targetRawSelection: NSRange(location: newSelStart, length: newSelLen)
        )
    }

    // MARK: - Org Heading Promote/Insert, Consistent 3-State Org TODO Cycling & Checkbox Toggle

    /// Cycles Org heading level cleanly: `plain -> * -> ** -> *** -> **** -> plain` (zero dead-end).
    public static func promoteOrInsertOrgHeading(in text: String, rawCaret: Int) -> EditorTextEdit {
        let ns = text as NSString
        let clampedCaret = min(max(0, rawCaret), ns.length)
        let lineRange = strictLFLineRange(in: ns, at: clampedCaret)
        let lineStr = ns.substring(with: lineRange)

        var starCount = 0
        for ch in lineStr {
            if ch == "*" { starCount += 1 } else { break }
        }
        let hasHeadingSpace = starCount > 0 && lineStr.dropFirst(starCount).first == " "

        if hasHeadingSpace && starCount >= 4 {
            let removeLen = starCount + 1
            let newCaret = max(lineRange.location, clampedCaret - removeLen)
            return EditorTextEdit(
                rawRange: NSRange(location: lineRange.location, length: removeLen),
                replacement: "",
                targetRawCaret: newCaret
            )
        } else if hasHeadingSpace {
            return EditorTextEdit(
                rawRange: NSRange(location: lineRange.location, length: 0),
                replacement: "*",
                targetRawCaret: clampedCaret + 1
            )
        } else {
            return EditorTextEdit(
                rawRange: NSRange(location: lineRange.location, length: 0),
                replacement: "* ",
                targetRawCaret: clampedCaret + 2
            )
        }
    }

    /// Toggles a checkbox (`[ ]` <-> `[x]`/`[X]`) or advances an Org TODO token through the consistent
    /// 3-state cycle (`TODO -> DONE -> none`).
    public static func toggleCheckbox(
        in text: String,
        box: ScratchbufCheckboxDTO,
        rawCaret: Int? = nil,
        preferOrgStyle: Bool = false
    ) -> EditorTextEdit? {
        let ns = text as NSString
        guard box.utf16Start >= 0, box.utf16Start + box.utf16Len <= ns.length else { return nil }
        let tokenRange = NSRange(location: box.utf16Start, length: box.utf16Len)
        let current = ns.substring(with: tokenRange)
        let caret = rawCaret ?? (tokenRange.location + tokenRange.length)

        if box.source == .orgTodo {
            if current == "DONE" {
                var removeLen = tokenRange.length
                if tokenRange.location + removeLen < ns.length,
                   ns.character(at: tokenRange.location + removeLen) == 0x0020 {
                    removeLen += 1
                }
                let newCaret = caret > tokenRange.location
                    ? max(tokenRange.location, caret - removeLen)
                    : caret
                return EditorTextEdit(
                    rawRange: NSRange(location: tokenRange.location, length: removeLen),
                    replacement: "",
                    targetRawCaret: newCaret
                )
            } else {
                return EditorTextEdit(
                    rawRange: tokenRange,
                    replacement: "DONE",
                    targetRawCaret: caret
                )
            }
        }

        let replacement: String
        if box.checked {
            replacement = "[ ]"
        } else if preferOrgStyle || current == "[-]" {
            replacement = "[X]"
        } else {
            replacement = "[x]"
        }
        return EditorTextEdit(
            rawRange: tokenRange,
            replacement: replacement,
            targetRawCaret: caret
        )
    }

    /// Consistent 3-state Org task cycling on the current line: `none -> TODO -> DONE -> none`.
    public static func cycleOrgTodo(
        in text: String,
        rawCaret: Int,
        headings: [ScratchbufOrgHeadingDTO],
        checkboxes: [ScratchbufCheckboxDTO]
    ) -> EditorTextEdit? {
        let ns = text as NSString
        let clampedCaret = min(max(0, rawCaret), ns.length)
        let lineRange = strictLFLineRange(in: ns, at: clampedCaret)
        let todoKeyword = "TO" + "DO"

        if let existing = checkboxes.first(where: {
            $0.source == .orgTodo
                && $0.utf16Start >= lineRange.location
                && $0.utf16Start < lineRange.location + lineRange.length
        }) {
            return toggleCheckbox(in: text, box: existing, rawCaret: clampedCaret, preferOrgStyle: true)
        }

        if let heading = headings.first(where: { !$0.isMarkdown && $0.lineUtf16Start == lineRange.location }) {
            let insertPos = heading.titleUtf16Start
            let prefix = "\(todoKeyword) "
            let newCaret = clampedCaret >= insertPos ? (clampedCaret + (prefix as NSString).length) : clampedCaret
            return EditorTextEdit(
                rawRange: NSRange(location: insertPos, length: 0),
                replacement: prefix,
                targetRawCaret: newCaret
            )
        }

        let prefix = "* \(todoKeyword) "
        return EditorTextEdit(
            rawRange: NSRange(location: lineRange.location, length: 0),
            replacement: prefix,
            targetRawCaret: clampedCaret + (prefix as NSString).length
        )
    }

    /// Smart checkbox pill: toggles `[ ]` <-> `[x]`/`[X]` if the current line has one, otherwise inserts `- [ ] `.
    public static func insertOrToggleCheckbox(
        in text: String,
        rawCaret: Int,
        checkboxes: [ScratchbufCheckboxDTO],
        preferOrgStyle: Bool = false
    ) -> EditorTextEdit {
        let ns = text as NSString
        let clampedCaret = min(max(0, rawCaret), ns.length)
        let lineRange = strictLFLineRange(in: ns, at: clampedCaret)

        if let existing = checkboxes.first(where: {
            $0.source != .orgTodo
                && $0.utf16Start >= lineRange.location
                && $0.utf16Start < lineRange.location + lineRange.length
        }), let edit = toggleCheckbox(in: text, box: existing, rawCaret: clampedCaret, preferOrgStyle: preferOrgStyle) {
            return edit
        }

        return EditorTextEdit(
            rawRange: NSRange(location: lineRange.location, length: 0),
            replacement: "- [ ] ",
            targetRawCaret: clampedCaret + 6
        )
    }

    // MARK: - Block Deletion Range & Move Lines Up/Down

    /// Expands a blank-line-delimited block range to also consume its trailing line break and at most
    /// one adjacent blank separator line so clearing a block never leaves orphaned double blank lines.
    public static func expandedBlockDeletionRange(for blockRange: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        let totalLen = ns.length
        guard blockRange.location >= 0,
              blockRange.length > 0,
              blockRange.location + blockRange.length <= totalLen else {
            return blockRange
        }
        var start = blockRange.location
        var end = blockRange.location + blockRange.length
        let blockEndedWithLF = ns.character(at: end - 1) == 0x000A

        if !blockEndedWithLF && end < totalLen {
            if ns.character(at: end) == 0x000D && end + 1 < totalLen && ns.character(at: end + 1) == 0x000A {
                end += 2
            } else if ns.character(at: end) == 0x000A {
                end += 1
            }
        }

        var consumedTrailingBlankLine = false
        if end < totalLen {
            let nextLineRange = strictLFLineRange(in: ns, at: end)
            let nextContent = strictLFLineContentRange(in: ns, lineRange: nextLineRange)
            if ns.substring(with: nextContent).trimmingCharacters(in: .whitespaces).isEmpty {
                end = nextLineRange.location + nextLineRange.length
                consumedTrailingBlankLine = true
            }
        }

        if !consumedTrailingBlankLine && end == totalLen && start > 0 {
            let prevLineRange = strictLFLineRange(in: ns, at: start - 1)
            let prevContent = strictLFLineContentRange(in: ns, lineRange: prevLineRange)
            if ns.substring(with: prevContent).trimmingCharacters(in: .whitespaces).isEmpty {
                start = prevLineRange.location
                let originalHadTrailingLF = blockEndedWithLF || (blockRange.location + blockRange.length < totalLen)
                if !originalHadTrailingLF && start > 0 && ns.character(at: start - 1) == 0x000A {
                    start -= 1
                    if start > 0 && ns.character(at: start - 1) == 0x000D {
                        start -= 1
                    }
                }
            }
        }

        return NSRange(location: start, length: end - start)
    }

    /// Moves the current line (or full span of selected lines) up (`direction < 0`) or down (`direction > 0`)
    /// by one line, preserving line endings and adjusting the selection/caret cleanly.
    public static func moveLines(in text: String, rawSelection: NSRange, direction: Int) -> EditorTextEdit? {
        guard direction != 0 else { return nil }
        let ns = text as NSString
        let totalLen = ns.length
        guard totalLen > 0,
              rawSelection.location >= 0,
              rawSelection.location + rawSelection.length <= totalLen else {
            return nil
        }

        let firstLine = strictLFLineRange(in: ns, at: rawSelection.location)
        let endAnchor = rawSelection.length > 0
            ? max(rawSelection.location, rawSelection.location + rawSelection.length - 1)
            : rawSelection.location
        let lastLine = strictLFLineRange(in: ns, at: endAnchor)
        let blockRange = NSRange(location: firstLine.location, length: (lastLine.location + lastLine.length) - firstLine.location)

        let topRange: NSRange
        let bottomRange: NSRange
        let movingUp = direction < 0

        if movingUp {
            guard blockRange.location > 0 else { return nil }
            topRange = strictLFLineRange(in: ns, at: blockRange.location - 1)
            bottomRange = blockRange
        } else {
            let blockEnd = blockRange.location + blockRange.length
            guard blockEnd < totalLen else { return nil }
            topRange = blockRange
            bottomRange = strictLFLineRange(in: ns, at: blockEnd)
        }

        guard topRange.length > 0 else { return nil }
        let swapRange = NSRange(location: topRange.location, length: topRange.length + bottomRange.length)
        let bottomHasLF = bottomRange.length > 0
            && ns.character(at: bottomRange.location + bottomRange.length - 1) == 0x000A

        let replacement: String
        let selShift: Int
        if bottomHasLF {
            replacement = ns.substring(with: bottomRange) + ns.substring(with: topRange)
            selShift = movingUp ? -topRange.length : bottomRange.length
        } else {
            let topEndsCRLF = topRange.length >= 2
                && ns.character(at: topRange.location + topRange.length - 1) == 0x000A
                && ns.character(at: topRange.location + topRange.length - 2) == 0x000D
            let topEndingLen = topEndsCRLF ? 2 : 1
            let topLineEnding = topEndsCRLF ? "\r\n" : "\n"
            let topContent = ns.substring(with: NSRange(location: topRange.location, length: max(0, topRange.length - topEndingLen)))
            let bottomText = ns.substring(with: bottomRange)
            replacement = bottomText + topLineEnding + topContent
            selShift = movingUp ? -topRange.length : (bottomRange.length + topEndingLen)
        }

        let swapEnd = swapRange.location + (replacement as NSString).length
        let newSelStart = min(max(swapRange.location, rawSelection.location + selShift), swapEnd)
        let newSelLen = min(rawSelection.length, max(0, swapEnd - newSelStart))
        return EditorTextEdit(
            rawRange: swapRange,
            replacement: replacement,
            targetRawSelection: NSRange(location: newSelStart, length: newSelLen)
        )
    }
}

#if canImport(UIKit)
import UIKit

// MARK: - Coordinator Editing Actions & Hardware Shortcut Dispatch

extension ScratchEditorView.Coordinator {
    func commitGhost(_ ghost: ScratchbufMathGhostDTO, expectedRevision: Int64?, appendNewline: Bool, in tv: ScratchUITextView) {
        let ns = store.bufferText as NSString
        guard (expectedRevision == nil || expectedRevision == store.bufferRevision),
              ghost.utf16Offset >= 1,
              ghost.utf16Offset + ghost.utf16ReplaceLen <= ns.length,
              ns.character(at: ghost.utf16Offset - 1) == 0x003D else {
            refreshOverlays(in: tv, force: true)
            return
        }
        haptics.commitSuccess()
        overlayManager.clearDismissedGhost(ghost)
        let stamped = " \(ghost.formattedResult)\(appendNewline ? "\n" : "")"
        replaceRawRangeUndoably(
            NSRange(location: ghost.utf16Offset, length: ghost.utf16ReplaceLen),
            with: stamped,
            targetRawCaret: ghost.utf16Offset + (stamped as NSString).length,
            in: tv
        )
    }

    func toggleCheckboxPreservingUndo(_ box: ScratchbufCheckboxDTO, in tv: ScratchUITextView, restoreSelection: NSRange?) {
        let currentRaw = store.bufferText
        let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
        guard let edit = EditorTextTransforms.toggleCheckbox(
            in: currentRaw,
            box: box,
            rawCaret: rawCaret,
            preferOrgStyle: preferences.orgModeEnabled
        ) else { return }
        let candidate = (currentRaw as NSString).replacingCharacters(in: edit.rawRange, with: edit.replacement)
        let finalText = preferences.orgModeEnabled
            ? store.syncedOrgProgressCookiesText(afterTogglingCheckboxIn: candidate, preferences: preferences)
            : candidate
        let diff = finalText != candidate ? EditorTextTransforms.minimalUTF16Diff(from: currentRaw, to: finalText) : nil
        let range = diff?.range ?? edit.rawRange
        let repl = diff?.replacement ?? edit.replacement

        if let restoreSelection {
            // Non-intrusive canvas tap: toggle WITHOUT moving caret or popping software keyboard
            let delta = (repl as NSString).length - range.length
            let oldRawSel = projection.visibleToRawRange(restoreSelection)
            let adjustedLoc = oldRawSel.location > range.location + range.length
                ? max(0, oldRawSel.location + delta) : oldRawSel.location
            applyCompactRawMutation(
                rawRange: range,
                replacement: repl,
                targetRawSelection: NSRange(location: adjustedLoc, length: oldRawSel.length),
                in: tv
            )
        } else {
            replaceRawRangeUndoably(range, with: repl, targetRawSelection: edit.targetRawSelection, in: tv)
        }
    }

    @discardableResult
    func insertText(_ snippet: String, into tv: ScratchUITextView) -> Bool {
        haptics.subtleTap()
        let rawRange = projection.visibleToRawRange(resolvedInsertionVisibleRange(dropVisibleOffset: nil, in: tv))
        return replaceRawRangeUndoably(rawRange, with: snippet, targetRawCaret: rawRange.location + (snippet as NSString).length, in: tv)
    }

    func moveSelectedLines(direction: Int, in tv: ScratchUITextView) {
        let rawSel = projection.visibleToRawRange(clampedVisibleSelection(in: tv))
        guard let edit = EditorTextTransforms.moveLines(in: store.bufferText, rawSelection: rawSel, direction: direction) else {
            return
        }
        haptics.subtleTap()
        replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: tv)
    }

    func applySelectionTransform(_ transform: ScratchbufSelectionTransform, visibleRange: NSRange, in tv: ScratchUITextView) {
        let storageLen = tv.textStorage.length
        guard visibleRange.location >= 0,
              visibleRange.length > 0,
              visibleRange.location + visibleRange.length <= storageLen else {
            return
        }
        let rawRange = projection.visibleToRawRange(visibleRange)
        if unfoldIfMutationTouchesFolded(rawRange, in: tv) { return }
        let selectedText = (tv.textStorage.string as NSString).substring(with: visibleRange)
        let transformed = ScratchbufSelectionTransform.apply(transform, to: selectedText)
        guard transformed != selectedText else {
            haptics.subtleTap()
            return
        }
        let targetSel = NSRange(location: rawRange.location, length: (transformed as NSString).length)
        if replaceRawRangeUndoably(rawRange, with: transformed, targetRawSelection: targetSel, in: tv) {
            haptics.subtleTap()
        }
    }

    func copyAndClearBlock(visibleBlockRange: NSRange, in tv: ScratchUITextView) {
        let visibleText = tv.textStorage.string
        let ns = visibleText as NSString
        guard visibleBlockRange.location >= 0,
              visibleBlockRange.length > 0,
              visibleBlockRange.location + visibleBlockRange.length <= ns.length else {
            return
        }
        let blockText = ns.substring(with: visibleBlockRange)
        let deleteVisRange = EditorTextTransforms.expandedBlockDeletionRange(for: visibleBlockRange, in: visibleText)
        let rawDeleteRange = projection.visibleToRawRange(deleteVisRange)
        if unfoldIfMutationTouchesFolded(rawDeleteRange, in: tv) { return }
        UIPasteboard.general.string = blockText
        if replaceRawRangeUndoably(rawDeleteRange, with: "", targetRawCaret: rawDeleteRange.location, in: tv) {
            haptics.warning()
            store.showToast("Copied & cleared block")
        }
    }

    func indentSelectedLines(in tv: ScratchUITextView) {
        let rawSel = projection.visibleToRawRange(clampedVisibleSelection(in: tv))
        // F5.4: Tab after '=' immediately stamps active math ghost in-place (no newline)
        if preferences.ghostMathEnabled, rawSel.length == 0,
           let ghost = EditorTextTransforms.activeMathGhostForTab(
               in: store.analysis.ghosts,
               rawCaret: rawSel.location,
               text: store.bufferText,
               isDismissed: { overlayManager.isGhostDismissed($0, rawText: store.bufferText) }
           ) {
            commitGhost(ghost, expectedRevision: store.bufferRevision, appendNewline: false, in: tv)
            return
        }
        // In Org/Markdown with heading folding enabled and collapsed caret on a heading line, Tab cycles that heading's fold
        if preferences.headingFoldingEnabled && (preferences.orgModeEnabled || preferences.markdownEnabled), rawSel.length == 0,
           let heading = store.analysis.headings.first(where: { rawSel.location >= $0.lineUtf16Start && rawSel.location <= $0.lineUtf16Start + $0.lineUtf16Len }) {
            if heading.subtreeUtf16Len > 0 {
                haptics.foldCycle()
                store.cycleOrgFold(for: heading, preferences: preferences)
                UIAccessibility.post(notification: .announcement, argument: "Heading \(store.foldVisibility(for: heading).rawValue)")
            } else {
                haptics.subtleTap()
            }
            return
        }
        guard let edit = EditorTextTransforms.indentLines(in: store.bufferText, rawSelection: rawSel) else { return }
        haptics.subtleTap()
        replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: tv)
    }

    func outdentSelectedLines(in tv: ScratchUITextView) {
        guard let edit = EditorTextTransforms.outdentLines(in: store.bufferText, rawSelection: projection.visibleToRawRange(clampedVisibleSelection(in: tv))) else { return }
        haptics.subtleTap()
        replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: tv)
    }

    func promoteOrInsertOrgHeading(in tv: ScratchUITextView) {
        haptics.subtleTap()
        let edit = EditorTextTransforms.promoteOrInsertOrgHeading(in: store.bufferText, rawCaret: projection.visibleToRawOffset(tv.selectedRange.location))
        replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: tv)
    }

    func insertOrToggleCheckbox(in tv: ScratchUITextView) {
        haptics.subtleTap()
        let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
        let ns = store.bufferText as NSString
        let lineRange = EditorTextTransforms.strictLFLineRange(in: ns, at: min(rawCaret, ns.length))
        if let existing = store.analysis.checkboxes.first(where: {
            $0.source != .orgTodo && $0.utf16Start >= lineRange.location && $0.utf16Start < lineRange.location + lineRange.length
        }) {
            toggleCheckboxPreservingUndo(existing, in: tv, restoreSelection: nil)
            return
        }
        let edit = EditorTextTransforms.insertOrToggleCheckbox(
            in: store.bufferText,
            rawCaret: rawCaret,
            checkboxes: store.analysis.checkboxes,
            preferOrgStyle: preferences.orgModeEnabled
        )
        replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: tv)
    }

    func cycleOrgTodoOnCurrentLine(in tv: ScratchUITextView) {
        guard let edit = EditorTextTransforms.cycleOrgTodo(
            in: store.bufferText,
            rawCaret: projection.visibleToRawOffset(tv.selectedRange.location),
            headings: store.analysis.headings,
            checkboxes: store.analysis.checkboxes
        ) else { return }
        haptics.subtleTap()
        replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: tv)
    }

    func cycleHeadingFoldAtCaret(in tv: ScratchUITextView) {
        guard preferences.headingFoldingEnabled && (preferences.orgModeEnabled || preferences.markdownEnabled) else { return }
        let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
        if let heading = store.analysis.headings.last(where: { $0.lineUtf16Start <= rawCaret && $0.subtreeUtf16Len > 0 }) {
            haptics.foldCycle()
            store.cycleOrgFold(for: heading, preferences: preferences)
            UIAccessibility.post(notification: .announcement, argument: "Heading \(store.foldVisibility(for: heading).rawValue)")
        }
    }

    func cycleGlobalOutlineVisibility(in tv: ScratchUITextView) {
        guard preferences.headingFoldingEnabled && (preferences.orgModeEnabled || preferences.markdownEnabled) else { return }
        let foldable = store.analysis.headings.filter { $0.subtreeUtf16Len > 0 }
        guard !foldable.isEmpty else { return }
        let minLevel = foldable.map(\.level).min() ?? 1
        let topLevel = foldable.filter { $0.level == minLevel }
        haptics.foldCycle()
        if !foldable.contains(where: { store.foldVisibility(for: $0) != .expanded }) {
            store.setAllFoldVisibilities(.folded, preferences: preferences)
            UIAccessibility.post(notification: .announcement, argument: "Outline visibility: Overview")
        } else if topLevel.allSatisfy({ store.foldVisibility(for: $0) == .folded }) && topLevel.contains(where: { $0.childCount > 0 }) {
            store.setAllFoldVisibilities(.children, preferences: preferences)
            UIAccessibility.post(notification: .announcement, argument: "Outline visibility: Contents")
        } else {
            store.setAllFoldVisibilities(.expanded, preferences: preferences)
            UIAccessibility.post(notification: .announcement, argument: "Outline visibility: Show All")
        }
        applyAll(to: tv, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
    }

    func handleHardwareShortcut(_ action: String, textView: ScratchUITextView) {
        switch action {
        case "literal_newline":
            insertText("\n", into: textView)
        case "indent":
            indentSelectedLines(in: textView)
        case "outdent":
            outdentSelectedLines(in: textView)
        case "shift_tab":
            if (preferences.orgModeEnabled || preferences.markdownEnabled) && preferences.headingFoldingEnabled {
                if !store.analysis.headings.isEmpty {
                    cycleGlobalOutlineVisibility(in: textView)
                } else {
                    outdentSelectedLines(in: textView)
                }
            } else {
                outdentSelectedLines(in: textView)
            }
        case "cancel", "escape":
            let rawCaret = projection.visibleToRawOffset(textView.selectedRange.location)
            if let ghost = store.analysis.ghosts.first(where: {
                !overlayManager.isGhostDismissed($0, rawText: store.bufferText)
                    && rawCaret >= $0.utf16Offset - 32
                    && rawCaret <= $0.utf16Offset + $0.utf16ReplaceLen
            }) {
                overlayManager.dismissGhost(ghost, rawText: store.bufferText)
                refreshOverlays(in: textView, force: true)
            } else if action == "cancel" {
                textView.selectedRange = NSRange(location: textView.selectedRange.location, length: 0)
            } else {
                textView.resignFirstResponder()
            }
        case "toggle_checkbox":
            if preferences.markdownEnabled || preferences.orgModeEnabled {
                insertOrToggleCheckbox(in: textView)
            }
        case "cycle_todo":
            if preferences.orgModeEnabled {
                cycleOrgTodoOnCurrentLine(in: textView)
            }
        case "occur_filter":
            if preferences.occurFilterEnabled {
                haptics.subtleTap()
                store.requestOccurFilter()
            }
        case "move_line_up":
            if preferences.arrangeAndSweepTasksEnabled {
                moveSelectedLines(direction: -1, in: textView)
            }
        case "move_line_down":
            if preferences.arrangeAndSweepTasksEnabled {
                moveSelectedLines(direction: 1, in: textView)
            }
        default:
            onHardwareShortcut(action)
        }
    }
}
#endif
