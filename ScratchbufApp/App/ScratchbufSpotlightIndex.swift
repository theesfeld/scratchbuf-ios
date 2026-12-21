// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
import Foundation
import os
import UniformTypeIdentifiers

/// CoreSpotlight indexer for `*scratch*` logical buffer sections.
///
/// Splits plain-text buffer content into bounded section chunks with exact UTF-16
/// start offsets so opening a Spotlight result scrolls directly to the matching
/// section without spamming Spotlight with per-line noise.
public enum ScratchbufSpotlightIndex: Sendable {
    public static let domainIdentifier = "com.theesfeld.scratchbuf.buffer"
    public static let itemIDPrefix = "scratchbuf.utf16."

    private static let genericTitlePrefix = "*scratch* · "
    private static let maxTitleLength = 80
    private static let maxSnippetLength = 350
    private static let paragraphBreakLineThreshold = 6
    private static let paragraphBreakCharThreshold = 400

    private static let generationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    /// A logical section of the buffer indexed as one CoreSpotlight item.
    public struct SectionChunk: Sendable, Equatable {
        public let utf16Offset: Int
        public let title: String
        public let snippet: String

        public init(utf16Offset: Int, title: String, snippet: String) {
            self.utf16Offset = utf16Offset
            self.title = title
            self.snippet = snippet
        }
    }

    /// Splits `text` on `\n` into logical section chunks with exact UTF-16 start offsets.
    ///
    /// Starts a new chunk on:
    /// - Markdown `#` / `##` / `###` (up to `######`) headings
    /// - Org `*` / `**` / `***` (up to 6 stars at column 0) headings
    /// - Blank-line paragraph breaks once the active chunk reaches at least 6 lines or 400 characters
    ///
    /// Caps output at `maxChunks` (default 20).
    public static func buildChunks(from text: String, maxChunks: Int = 20) -> [SectionChunk] {
        guard maxChunks > 0 else { return [] }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let lines = splitLinesWithUTF16Offsets(text)
        var chunks: [SectionChunk] = []
        chunks.reserveCapacity(min(maxChunks, 20))

        var currentStartOffset: Int?
        var currentHeadingTitle: String?
        var currentLines: [String] = []
        var currentCharCount = 0

        func flushCurrentChunk() {
            guard let startOffset = currentStartOffset, !currentLines.isEmpty else {
                currentStartOffset = nil
                currentHeadingTitle = nil
                currentLines.removeAll(keepingCapacity: true)
                currentCharCount = 0
                return
            }

            let title: String
            let snippetSource: String
            if let headingTitle = currentHeadingTitle {
                title = truncate(headingTitle, maxLength: maxTitleLength)
                let bodyLines = currentLines.dropFirst()
                if bodyLines.isEmpty {
                    snippetSource = headingTitle
                } else {
                    snippetSource = bodyLines.joined(separator: "\n")
                }
            } else {
                let firstLine = currentLines[0]
                title = truncate(genericTitlePrefix + firstLine, maxLength: maxTitleLength)
                snippetSource = currentLines.joined(separator: "\n")
            }

            let snippet = truncate(snippetSource, maxLength: maxSnippetLength)
            chunks.append(
                SectionChunk(
                    utf16Offset: startOffset,
                    title: title,
                    snippet: snippet
                )
            )

            currentStartOffset = nil
            currentHeadingTitle = nil
            currentLines.removeAll(keepingCapacity: true)
            currentCharCount = 0
        }

        for line in lines {
            if chunks.count >= maxChunks {
                break
            }

            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !currentLines.isEmpty,
                   currentLines.count >= paragraphBreakLineThreshold || currentCharCount >= paragraphBreakCharThreshold {
                    flushCurrentChunk()
                }
                continue
            }

            if let headingTitle = parseHeadingTitle(from: line.text) {
                if !currentLines.isEmpty {
                    flushCurrentChunk()
                    if chunks.count >= maxChunks {
                        break
                    }
                }
                currentStartOffset = line.utf16Offset
                currentHeadingTitle = headingTitle
                currentLines.append(trimmed)
                currentCharCount += trimmed.count
                continue
            }

            if currentStartOffset == nil {
                currentStartOffset = line.utf16Offset
            }
            currentLines.append(trimmed)
            currentCharCount += trimmed.count
        }

        if chunks.count < maxChunks {
            flushCurrentChunk()
        }

        return chunks
    }

    /// Reindexes the buffer in CoreSpotlight off the main actor.
    ///
    /// If `bufferText` is empty or whitespace-only, clears the Spotlight domain so
    /// deleted/cleared buffer content never lingers in search results.
    public static func reindex(bufferText: String) {
        let generation = nextGeneration()
        Task.detached(priority: .utility) {
            await SpotlightIndexQueue.shared.enqueue {
                await performReindex(bufferText: bufferText, generation: generation)
            }
        }
    }

    /// Removes all `*scratch*` searchable items from CoreSpotlight off the main actor.
    public static func clearIndex() {
        let generation = nextGeneration()
        Task.detached(priority: .utility) {
            await SpotlightIndexQueue.shared.enqueue {
                await performClear(generation: generation)
            }
        }
    }

    /// Extracts the target UTF-16 offset from a CoreSpotlight `NSUserActivity`, if valid.
    public static func utf16Offset(from userActivity: NSUserActivity) -> Int? {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              identifier.hasPrefix(itemIDPrefix) else {
            return nil
        }
        let suffix = identifier.dropFirst(itemIDPrefix.count)
        guard let offset = Int(suffix), offset >= 0 else {
            return nil
        }
        return offset
    }

    // MARK: - Private Indexing Helpers

    private static func nextGeneration() -> UInt64 {
        generationLock.withLock { value in
            value &+= 1
            return value
        }
    }

    private static func isCurrentGeneration(_ generation: UInt64) -> Bool {
        generationLock.withLock { $0 == generation }
    }

    private static func performReindex(bufferText: String, generation: UInt64) async {
        guard isCurrentGeneration(generation) else { return }
        guard CSSearchableIndex.isIndexingAvailable() else { return }

        if bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? await CSSearchableIndex.default().deleteSearchableItems(
                withDomainIdentifiers: [domainIdentifier]
            )
            return
        }

        let chunks = buildChunks(from: bufferText)
        try? await CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [domainIdentifier]
        )

        guard isCurrentGeneration(generation), !chunks.isEmpty else { return }

        let items: [CSSearchableItem] = chunks.map { chunk in
            let attributeSet = CSSearchableItemAttributeSet(contentType: .plainText)
            attributeSet.title = chunk.title
            attributeSet.contentDescription = chunk.snippet
            attributeSet.keywords = ["scratch", "notes"]
            let item = CSSearchableItem(
                uniqueIdentifier: "\(itemIDPrefix)\(chunk.utf16Offset)",
                domainIdentifier: domainIdentifier,
                attributeSet: attributeSet
            )
            item.expirationDate = .distantFuture
            return item
        }

        try? await CSSearchableIndex.default().indexSearchableItems(items)
    }

    private static func performClear(generation: UInt64) async {
        guard isCurrentGeneration(generation) else { return }
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try? await CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [domainIdentifier]
        )
    }

    // MARK: - Pure Text Parsing Helpers

    private struct LineSpan {
        let utf16Offset: Int
        let text: String
    }

    private static func splitLinesWithUTF16Offsets(_ text: String) -> [LineSpan] {
        var result: [LineSpan] = []
        let utf16 = text.utf16
        var lineStart = utf16.startIndex
        var lineStartOffset = 0
        var cursor = utf16.startIndex
        var offset = 0

        while cursor < utf16.endIndex {
            if utf16[cursor] == 0x0A { // '\n'
                let raw = String(decoding: utf16[lineStart..<cursor], as: UTF16.self)
                let cleaned = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
                result.append(LineSpan(utf16Offset: lineStartOffset, text: cleaned))
                cursor = utf16.index(after: cursor)
                offset += 1
                lineStart = cursor
                lineStartOffset = offset
            } else {
                cursor = utf16.index(after: cursor)
                offset += 1
            }
        }

        let tailRaw = String(decoding: utf16[lineStart..<utf16.endIndex], as: UTF16.self)
        let tailCleaned = tailRaw.hasSuffix("\r") ? String(tailRaw.dropLast()) : tailRaw
        result.append(LineSpan(utf16Offset: lineStartOffset, text: tailCleaned))
        return result
    }

    private static func parseHeadingTitle(from rawLine: String) -> String? {
        // Markdown ATX heading: 0-3 leading spaces, 1-6 '#', then space/tab, then non-empty text.
        if let mdTitle = parseMarkdownHeading(rawLine) {
            return mdTitle
        }
        // Org-mode heading: column-0 1-6 '*', then space/tab, then non-empty non-checkbox text.
        if let orgTitle = parseOrgHeading(rawLine) {
            return orgTitle
        }
        return nil
    }

    private static func parseMarkdownHeading(_ rawLine: String) -> String? {
        var index = rawLine.startIndex
        var leadingSpaces = 0
        while index < rawLine.endIndex, rawLine[index] == " ", leadingSpaces < 3 {
            index = rawLine.index(after: index)
            leadingSpaces += 1
        }
        var hashes = 0
        while index < rawLine.endIndex, rawLine[index] == "#", hashes < 6 {
            index = rawLine.index(after: index)
            hashes += 1
        }
        guard hashes > 0, index < rawLine.endIndex else { return nil }
        let sep = rawLine[index]
        guard sep == " " || sep == "\t" else { return nil }
        let remainder = rawLine[rawLine.index(after: index)...]
            .trimmingCharacters(in: .whitespaces)
        return remainder.isEmpty ? nil : remainder
    }

    private static func parseOrgHeading(_ rawLine: String) -> String? {
        var index = rawLine.startIndex
        var stars = 0
        while index < rawLine.endIndex, rawLine[index] == "*", stars < 6 {
            index = rawLine.index(after: index)
            stars += 1
        }
        guard stars > 0, index < rawLine.endIndex else { return nil }
        let sep = rawLine[index]
        guard sep == " " || sep == "\t" else { return nil }
        let remainder = rawLine[rawLine.index(after: index)...]
            .trimmingCharacters(in: .whitespaces)
        guard !remainder.isEmpty else { return nil }
        // Avoid splitting Markdown `* [ ] ` / `* [x] ` checklist bullets as Org headings.
        if stars == 1,
           remainder.hasPrefix("[ ]") || remainder.hasPrefix("[x]") || remainder.hasPrefix("[X]") || remainder.hasPrefix("[-]") {
            return nil
        }
        return remainder
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }
        guard text.count > maxLength else { return text }
        if maxLength == 1 { return "…" }
        return String(text.prefix(maxLength - 1)) + "…"
    }
}

/// Serializes Spotlight index updates so a `clearIndex()` call cannot be overwritten
/// by an earlier in-flight `reindex(bufferText:)` operation.
private actor SpotlightIndexQueue {
    static let shared = SpotlightIndexQueue()
    private var previousTask: Task<Void, Never>?

    func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let prior = previousTask
        let next = Task.detached(priority: .utility) {
            await prior?.value
            await operation()
        }
        previousTask = next
    }
}
