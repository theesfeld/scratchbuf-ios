// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// CoreSpotlight indexer for `*scratch*` logical buffer sections.
///
/// Splits plain-text buffer content into bounded, recency-first section chunks
/// with exact UTF-16 start offsets so opening a Spotlight result scrolls directly
/// to the matching section. Indexing uses a depth-1 coalescing latest-value slot
/// with a 3-second debounce so rapid typing never pins multiple 1 MB copies.
public enum ScratchbufSpotlightIndex: Sendable {
    public static let domainIdentifier = "com.theesfeld.scratchbuf.buffer"
    public static let itemIDPrefix = "scratchbuf.utf16."

    private static let genericTitlePrefix = "*scratch* · "
    private static let maxTitleLength = 80
    private static let maxSnippetLength = 350
    private static let paragraphBreakLineThreshold = 6
    private static let paragraphBreakCharThreshold = 400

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
    /// - Markdown `#`..`######` headings
    /// - Org `*`..`******` headings (at column 0, excluding `* [ ]` checkboxes)
    /// - Blank-line paragraph breaks once the active chunk reaches at least 6 lines or 400 characters
    ///
    /// **Recency-first**: when the buffer has more than `maxChunks` (default 20) sections,
    /// retains the `maxChunks` **bottom-most (newest)** sections in document order so newly
    /// appended notes are never dropped from Spotlight.
    public static func buildChunks(from text: String, maxChunks: Int = 20) -> [SectionChunk] {
        guard maxChunks > 0 else { return [] }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let lines = splitLinesWithUTF16Offsets(text)

        struct RawSection {
            let startOffset: Int
            let headingTitle: String?
            let trimmedLines: [String]
        }

        var sections: [RawSection] = []
        var currentStartOffset: Int?
        var currentHeadingTitle: String?
        var currentLines: [String] = []
        var currentCharCount = 0

        func flushCurrentSection() {
            guard let startOffset = currentStartOffset, !currentLines.isEmpty else {
                currentStartOffset = nil
                currentHeadingTitle = nil
                currentLines.removeAll(keepingCapacity: true)
                currentCharCount = 0
                return
            }
            sections.append(
                RawSection(
                    startOffset: startOffset,
                    headingTitle: currentHeadingTitle,
                    trimmedLines: currentLines
                )
            )
            currentStartOffset = nil
            currentHeadingTitle = nil
            currentLines.removeAll(keepingCapacity: true)
            currentCharCount = 0
        }

        for line in lines {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !currentLines.isEmpty,
                   currentLines.count >= paragraphBreakLineThreshold || currentCharCount >= paragraphBreakCharThreshold {
                    flushCurrentSection()
                }
                continue
            }

            if let headingTitle = parseHeadingTitle(from: line.text) {
                if !currentLines.isEmpty {
                    flushCurrentSection()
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

        flushCurrentSection()

        // Recency-first: keep the bottom-most `maxChunks` sections in document order.
        let recentSections = sections.suffix(maxChunks)
        var chunks: [SectionChunk] = []
        chunks.reserveCapacity(recentSections.count)

        for section in recentSections {
            let title: String
            let snippetSource: String
            if let headingTitle = section.headingTitle {
                title = truncate(headingTitle, maxLength: maxTitleLength)
                let bodyLines = section.trimmedLines.dropFirst()
                snippetSource = bodyLines.isEmpty ? headingTitle : bodyLines.joined(separator: "\n")
            } else {
                let firstLine = section.trimmedLines[0]
                title = truncate(genericTitlePrefix + firstLine, maxLength: maxTitleLength)
                snippetSource = section.trimmedLines.joined(separator: "\n")
            }

            chunks.append(
                SectionChunk(
                    utf16Offset: section.startOffset,
                    title: title,
                    snippet: truncate(snippetSource, maxLength: maxSnippetLength)
                )
            )
        }

        return chunks
    }

    /// Stable content fingerprint over materialized chunks so unchanged indexes skip CoreSpotlight IPC.
    public static func chunkFingerprint(_ chunks: [SectionChunk]) -> String {
        var combined = ""
        combined.reserveCapacity(chunks.count * 64)
        for chunk in chunks {
            combined.append("\(chunk.utf16Offset)|\(chunk.title)|\(chunk.snippet)\n")
        }
        return ScratchbufCodec.fnv1a64Hex(combined)
    }

    /// Schedules a debounced (3s) or immediate CoreSpotlight reindex using a depth-1 latest-value slot.
    ///
    /// No-op when `enabled == false`. If `bufferText` is empty or whitespace-only, clears the
    /// Spotlight domain so cleared buffer content never lingers in search results.
    public static func reindex(
        bufferText: String,
        enabled: Bool = true,
        immediate: Bool = false
    ) {
        guard enabled else { return }
        Task(priority: .utility) {
            await SpotlightIndexCoordinator.shared.scheduleReindex(
                bufferText: bufferText,
                immediate: immediate
            )
        }
    }

    /// Cancels any pending debounced reindex and immediately clears all `*scratch*` CoreSpotlight items.
    public static func clearIndex() {
        Task(priority: .utility) {
            await SpotlightIndexCoordinator.shared.scheduleClear()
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
        if let mdTitle = parseMarkdownHeading(rawLine) {
            return mdTitle
        }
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

// MARK: - Depth-1 Coalescing Spotlight Coordinator

/// Serializes Spotlight index updates with a depth-1 latest-value slot and 3-second debounce
/// so rapid typing never chains tasks or pins multiple copies of a 1 MB buffer in RAM.
internal actor SpotlightIndexCoordinator {
    static let shared = SpotlightIndexCoordinator()

    static let defaultDebounceDuration: Duration = .seconds(3)
    private static let clearedFingerprint = "__EMPTY__"

    private enum PendingRequest: Sendable {
        case reindex(String)
        case clear
    }

    private let debounceDuration: Duration
    private let isIndexingAvailable: @Sendable () -> Bool
    private let deleteDomain: @Sendable (String) async throws -> Void
    private let indexChunks: @Sendable ([ScratchbufSpotlightIndex.SectionChunk]) async throws -> Void

    private var pendingRequest: PendingRequest?
    private var debounceTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private var isDraining: Bool = false
    internal private(set) var lastIndexedFingerprint: String?

    init(
        debounceDuration: Duration = SpotlightIndexCoordinator.defaultDebounceDuration,
        isIndexingAvailable: @escaping @Sendable () -> Bool = { CSSearchableIndex.isIndexingAvailable() },
        deleteDomain: @escaping @Sendable (String) async throws -> Void = { domain in
            try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain])
        },
        indexChunks: @escaping @Sendable ([ScratchbufSpotlightIndex.SectionChunk]) async throws -> Void = { chunks in
            let items: [CSSearchableItem] = chunks.map { chunk in
                let attributeSet = CSSearchableItemAttributeSet(contentType: .plainText)
                attributeSet.title = chunk.title
                attributeSet.contentDescription = chunk.snippet
                attributeSet.keywords = ["scratch", "notes"]
                let item = CSSearchableItem(
                    uniqueIdentifier: "\(ScratchbufSpotlightIndex.itemIDPrefix)\(chunk.utf16Offset)",
                    domainIdentifier: ScratchbufSpotlightIndex.domainIdentifier,
                    attributeSet: attributeSet
                )
                item.expirationDate = .distantFuture
                return item
            }
            try await CSSearchableIndex.default().indexSearchableItems(items)
        }
    ) {
        self.debounceDuration = debounceDuration
        self.isIndexingAvailable = isIndexingAvailable
        self.deleteDomain = deleteDomain
        self.indexChunks = indexChunks
    }

    func scheduleReindex(bufferText: String, immediate: Bool) {
        pendingRequest = .reindex(bufferText)
        debounceTask?.cancel()
        debounceTask = nil

        if immediate {
            startDrainIfNeeded()
        } else {
            let delay = debounceDuration
            debounceTask = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self.onDebounceElapsed()
            }
        }
    }

    func scheduleClear() {
        pendingRequest = .clear
        debounceTask?.cancel()
        debounceTask = nil
        startDrainIfNeeded()
    }

    internal func waitForCurrentDrain() async {
        while let current = drainTask {
            await current.value
            if drainTask == nil && pendingRequest == nil {
                break
            }
        }
    }

    private func onDebounceElapsed() {
        debounceTask = nil
        startDrainIfNeeded()
    }

    private func startDrainIfNeeded() {
        guard !isDraining else { return }
        isDraining = true
        drainTask = Task(priority: .utility) {
            await self.drainLoop()
        }
    }

    private func drainLoop() async {
        defer {
            isDraining = false
            drainTask = nil
        }
        while let request = pendingRequest {
            pendingRequest = nil
            switch request {
            case .clear:
                await performClear()
            case .reindex(let text):
                await performReindex(bufferText: text)
            }
        }
    }

    private func performClear() async {
        guard isIndexingAvailable() else { return }
        guard lastIndexedFingerprint != Self.clearedFingerprint else { return }
        lastIndexedFingerprint = nil
        do {
            try await deleteDomain(ScratchbufSpotlightIndex.domainIdentifier)
            lastIndexedFingerprint = Self.clearedFingerprint
        } catch {
            lastIndexedFingerprint = nil
        }
    }

    private func performReindex(bufferText: String) async {
        guard isIndexingAvailable() else { return }

        if bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await performClear()
            return
        }

        let chunks = ScratchbufSpotlightIndex.buildChunks(from: bufferText)
        if chunks.isEmpty {
            await performClear()
            return
        }

        let fingerprint = ScratchbufSpotlightIndex.chunkFingerprint(chunks)
        guard fingerprint != lastIndexedFingerprint else { return }

        // Invalidate cached fingerprint immediately as soon as we delete existing items so
        // an edit -> undo arriving mid-delete never skips reindexing the restored text.
        lastIndexedFingerprint = nil
        do {
            try await deleteDomain(ScratchbufSpotlightIndex.domainIdentifier)
        } catch {
            return
        }

        // If a newer request arrived while deleting, let the loop process it immediately.
        guard pendingRequest == nil else { return }

        do {
            try await indexChunks(chunks)
            lastIndexedFingerprint = fingerprint
        } catch {
            lastIndexedFingerprint = nil
        }
    }
}
