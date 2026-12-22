// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation

/// Lossless bidirectional UTF-16 projection between the raw `*scratch*` buffer and the visible
/// editor text when Org (`*`) or Markdown (`#`) heading subtrees are folded.
public struct VisibleProjection: Sendable {
    public struct LineSegment: Sendable, Equatable {
        public let rawLine: Int
        public let rawStart: Int
        public let rawLength: Int
        public let visibleStart: Int
        public let visibleLength: Int

        public init(
            rawLine: Int,
            rawStart: Int,
            rawLength: Int,
            visibleStart: Int,
            visibleLength: Int
        ) {
            self.rawLine = rawLine
            self.rawStart = rawStart
            self.rawLength = rawLength
            self.visibleStart = visibleStart
            self.visibleLength = visibleLength
        }
    }

    public let visibleText: String
    public let segments: [LineSegment]
    public let hiddenLines: Set<Int>
    public let isIdentity: Bool
    let hasTrailingHiddenLines: Bool
    let lastVisibleNewlineLength: Int

    public init(
        visibleText: String,
        segments: [LineSegment],
        hiddenLines: Set<Int>,
        isIdentity: Bool,
        hasTrailingHiddenLines: Bool = false,
        lastVisibleNewlineLength: Int = 0
    ) {
        self.visibleText = visibleText
        self.segments = segments
        self.hiddenLines = hiddenLines
        self.isIdentity = isIdentity
        self.hasTrailingHiddenLines = hasTrailingHiddenLines
        self.lastVisibleNewlineLength = lastVisibleNewlineLength
    }

    /// Splits raw buffer lines strictly on `\n` (`U+000A`), matching Rust `split_lines_verbatim`
    /// (never splitting on bare `\r`, `U+2028`, or `U+2029`).
    public static func build(rawText: String, hiddenLines: Set<Int>) -> VisibleProjection {
        if hiddenLines.isEmpty {
            return VisibleProjection(
                visibleText: rawText,
                segments: [],
                hiddenLines: [],
                isIdentity: true
            )
        }

        let ns = rawText as NSString
        let totalLen = ns.length
        var segments: [LineSegment] = []
        var visibleOut = String()
        visibleOut.reserveCapacity(rawText.count)

        var rawPos = 0
        var visPos = 0
        var lineIdx = 0
        var lastHiddenLine = -1
        var lastVisibleNewlineLen = 0

        while rawPos < totalLen {
            let searchRange = NSRange(location: rawPos, length: totalLen - rawPos)
            let lfRange = ns.range(of: "\n", options: .literal, range: searchRange)
            let segEnd: Int
            let nlLen: Int
            if lfRange.location != NSNotFound {
                segEnd = lfRange.location + 1
                if lfRange.location > rawPos && ns.character(at: lfRange.location - 1) == 0x000D {
                    nlLen = 2
                } else {
                    nlLen = 1
                }
            } else {
                segEnd = totalLen
                nlLen = 0
            }
            let segLen = segEnd - rawPos

            if hiddenLines.contains(lineIdx) {
                lastHiddenLine = lineIdx
            } else {
                let piece = ns.substring(with: NSRange(location: rawPos, length: segLen))
                visibleOut.append(piece)
                segments.append(
                    LineSegment(
                        rawLine: lineIdx,
                        rawStart: rawPos,
                        rawLength: segLen,
                        visibleStart: visPos,
                        visibleLength: segLen
                    )
                )
                visPos += segLen
                lastVisibleNewlineLen = nlLen
            }
            rawPos = segEnd
            lineIdx += 1
        }

        let hasTrailingHidden: Bool
        if let last = segments.last {
            hasTrailingHidden = lastHiddenLine > last.rawLine
        } else {
            hasTrailingHidden = lastHiddenLine >= 0
        }

        return VisibleProjection(
            visibleText: visibleOut,
            segments: segments,
            hiddenLines: hiddenLines,
            isIdentity: false,
            hasTrailingHiddenLines: hasTrailingHidden,
            lastVisibleNewlineLength: lastVisibleNewlineLen
        )
    }

    /// Maps a raw UTF-16 offset into visible text coordinates in `O(log L)` via binary search.
    /// Uses strict `<` for start/point lookups so hidden lines immediately following a visible segment never alias onto visible lines.
    public func rawToVisible(_ rawOffset: Int, isEndBound: Bool = false) -> Int? {
        if isIdentity { return rawOffset }
        guard !segments.isEmpty else { return nil }

        var lo = 0
        var hi = segments.count - 1
        var candidate = -1
        while lo <= hi {
            let mid = lo + ((hi - lo) >> 1)
            if segments[mid].rawStart <= rawOffset {
                candidate = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }

        if candidate >= 0 {
            let seg = segments[candidate]
            let segEnd = seg.rawStart + seg.rawLength
            if isEndBound {
                if rawOffset <= segEnd {
                    return seg.visibleStart + (rawOffset - seg.rawStart)
                }
            } else if rawOffset < segEnd {
                return seg.visibleStart + (rawOffset - seg.rawStart)
            }
        }

        if !hasTrailingHiddenLines,
           let last = segments.last,
           rawOffset == last.rawStart + last.rawLength {
            return last.visibleStart + last.visibleLength
        }
        return nil
    }

    /// Maps a 0-based raw line index to its 0-based visible line index in `O(1)` (identity) or `O(log L)` (folded).
    public func rawLineToVisibleLine(_ rawLine: Int) -> Int? {
        if isIdentity { return rawLine >= 0 ? rawLine : nil }
        var lo = 0
        var hi = segments.count - 1
        while lo <= hi {
            let mid = lo + ((hi - lo) >> 1)
            let midLine = segments[mid].rawLine
            if midLine == rawLine {
                return mid
            } else if midLine < rawLine {
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return nil
    }

    public func visibleToRawRange(_ visRange: NSRange) -> NSRange {
        if isIdentity { return visRange }
        let start = visibleToRawOffset(visRange.location, isEndBound: false)
        if visRange.length == 0 {
            return NSRange(location: start, length: 0)
        }
        let end = visibleToRawOffset(visRange.location + visRange.length, isEndBound: true)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// Maps a visible UTF-16 offset to a raw UTF-16 offset in `O(log L)` via binary search.
    /// - When `isEndBound == false` and trailing lines are hidden, EOF maps to the end of the last visible line
    ///   BEFORE its trailing newline so typing never vanishes inside a hidden subtree.
    /// - When `isEndBound == true`, EOF maps through the full last visible segment so non-empty deletions across
    ///   the trailing newline before a hidden subtree trigger auto-unfold safety cleanly.
    public func visibleToRawOffset(_ visOffset: Int, isEndBound: Bool = false) -> Int {
        if isIdentity { return visOffset }
        guard !segments.isEmpty else { return 0 }

        var lo = 0
        var hi = segments.count - 1
        var candidate = -1
        while lo <= hi {
            let mid = lo + ((hi - lo) >> 1)
            if segments[mid].visibleStart <= visOffset {
                candidate = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }

        if candidate >= 0 {
            let seg = segments[candidate]
            let visEnd = seg.visibleStart + seg.visibleLength
            if visOffset < visEnd {
                return seg.rawStart + (visOffset - seg.visibleStart)
            }
        }

        if let last = segments.last {
            if !isEndBound && hasTrailingHiddenLines {
                return last.rawStart + max(0, last.rawLength - lastVisibleNewlineLength)
            }
            return last.rawStart + last.rawLength
        }
        return 0
    }

    /// Returns folded headings whose gutter or hidden subtree overlaps a destructive raw edit range.
    public func touchedFoldedHeadings(
        forRawRange rawRange: NSRange,
        headings: [ScratchbufOrgHeadingDTO],
        isFolded: (ScratchbufOrgHeadingDTO) -> Bool
    ) -> [ScratchbufOrgHeadingDTO] {
        guard !isIdentity, rawRange.length > 0 else { return [] }
        let editStart = rawRange.location
        let editEnd = rawRange.location + rawRange.length
        return headings.filter { heading in
            guard isFolded(heading) else { return false }
            let gutterEnd = heading.gutterUtf16Start + heading.gutterUtf16Len
            let touchesGutter = editStart < gutterEnd && editEnd > heading.gutterUtf16Start
            let hiddenStart = heading.lineUtf16Start + heading.lineUtf16Len
            let hiddenEnd = heading.subtreeUtf16Start + heading.subtreeUtf16Len
            return touchesGutter || (editStart < hiddenEnd && editEnd > hiddenStart)
        }
    }

    /// Returns folded headings currently hiding `rawOffset` so navigation/jump can unfold them.
    public func enclosingFoldedHeadings(
        forRawOffset rawOffset: Int,
        headings: [ScratchbufOrgHeadingDTO],
        isFolded: (ScratchbufOrgHeadingDTO) -> Bool
    ) -> [ScratchbufOrgHeadingDTO] {
        guard !isIdentity, rawToVisible(rawOffset, isEndBound: false) == nil else { return [] }
        return headings.filter { heading in
            isFolded(heading)
                && rawOffset > heading.lineUtf16Start + heading.lineUtf16Len
                && rawOffset <= heading.subtreeUtf16Start + heading.subtreeUtf16Len
        }
    }
}
