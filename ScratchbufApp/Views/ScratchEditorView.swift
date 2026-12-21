// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

// MARK: - Lossless Visible Projection (Org-Mode Folding Bidirectional UTF-16 Map)

public struct VisibleProjection: Sendable {
    public struct LineSegment: Sendable {
        public let rawLine: Int
        public let rawStart: Int
        public let rawLength: Int
        public let visibleStart: Int
        public let visibleLength: Int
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
            } else {
                if rawOffset < segEnd {
                    return seg.visibleStart + (rawOffset - seg.rawStart)
                }
            }
        }

        if !hasTrailingHiddenLines,
           let last = segments.last,
           rawOffset == last.rawStart + last.rawLength {
            return last.visibleStart + last.visibleLength
        }
        return nil
    }

    public func visibleToRawRange(_ visRange: NSRange) -> NSRange {
        if isIdentity { return visRange }
        let start = visibleToRawOffset(visRange.location)
        if visRange.length == 0 {
            return NSRange(location: start, length: 0)
        }
        let end = visibleToRawEndOffset(visRange.location + visRange.length)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// Maps a visible UTF-16 offset to a raw UTF-16 offset in `O(log L)` via binary search.
    /// When trailing lines are hidden and the caret sits at EOF (`visOffset >= visibleLength`),
    /// maps to the end of the last visible line BEFORE its trailing newline so typing never vanishes inside a hidden subtree.
    public func visibleToRawOffset(_ visOffset: Int) -> Int {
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
            if hasTrailingHiddenLines {
                return last.rawStart + max(0, last.rawLength - lastVisibleNewlineLength)
            }
            return last.rawStart + last.rawLength
        }
        return 0
    }

    /// End-bound variant for non-empty deletion/selection ranges so deleting the trailing newline before a hidden subtree
    /// maps through the full last visible segment and triggers destructive-edit auto-unfold safety cleanly.
    private func visibleToRawEndOffset(_ visOffset: Int) -> Int {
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
            return last.rawStart + last.rawLength
        }
        return 0
    }
}

// MARK: - Pooled Expanded-Hitbox Overlay Buttons (44x44pt HIG Compliance)

private final class GhostPillButton: UIButton {
    var ghostDTO: ScratchbufMathGhostDTO?
    var lastStyleSignature: String = ""
    var isPlacedBelowLine: Bool = false

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let vPad = max(0, (44 - bounds.height) / 2)
        let extraRight = max(12, 44 - bounds.width - 2)
        let expanded = CGRect(
            x: bounds.minX - 2,
            y: bounds.minY - vPad,
            width: bounds.width + 2 + extraRight,
            height: bounds.height + vPad * 2
        )
        return expanded.contains(point)
    }
}

private final class ExpandedHitButton: UIButton {
    var headingDTO: ScratchbufOrgHeadingDTO?
    var lastStyleSignature: String = ""

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let hPad = max(0, (44 - bounds.width) / 2)
        let vPad = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -hPad, dy: -vPad).contains(point)
    }
}

// MARK: - Swift 6 Concurrency-Safe Attachment Staging & ItemProvider Loader

private enum IncomingAttachmentStaging {
    static let plainTextExtensions: Set<String> = ["txt", "md", "markdown", "org"]

    enum StagedFileResult: Sendable {
        case staged(url: URL, originalFilename: String?, pathExtension: String)
        case plainText(String)
        case error(ScratchbufIOError)
        case failed
    }

    enum FileURLItemResult: Sendable {
        case staged(url: URL, originalFilename: String?, pathExtension: String)
        case plainText(String)
        case error(ScratchbufIOError)
        case failed
    }

    static func preferredExtension(forTypeIdentifier typeID: String) -> String? {
        guard let utType = UTType(typeID) else { return nil }
        if utType == .jpeg { return "jpg" }
        return utType.preferredFilenameExtension
    }

    static func inferredImageExtension(from data: Data, fallback: String? = nil) -> String {
        if let fallback, !fallback.isEmpty {
            return fallback
        }
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3,
           bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 4,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = String(decoding: bytes[8..<12], as: UTF8.self)
            if brand == "heic" || brand == "heix" || brand == "mif1" || brand == "msf1" {
                return "heic"
            }
        }
        return "png"
    }

    private static func cleanExtensionToken(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        var out = ""
        for scalar in trimmed.unicodeScalars where out.count < 16 {
            let v = scalar.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Synchronously copies `tempURL` to a unique file in `FileManager.default.temporaryDirectory`
    /// BEFORE `loadFileRepresentation` returns (UIKit deletes `tempURL` immediately upon return).
    static func stageTempFile(
        _ tempURL: URL?,
        fallbackExtension: String?,
        treatPlainTextExtensionAsText: Bool = false
    ) -> StagedFileResult {
        guard let tempURL else { return .failed }
        let fm = FileManager.default
        let vals = try? tempURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if vals?.isDirectory == true {
            return .failed
        }

        let rawExt = cleanExtensionToken(tempURL.pathExtension)
        let effectiveExt = rawExt.isEmpty ? cleanExtensionToken(fallbackExtension) : rawExt

        if treatPlainTextExtensionAsText && plainTextExtensions.contains(effectiveExt) {
            if let size = vals?.fileSize, size > ScratchbufBranding.maxBufferBytes {
                return .error(.exceedsSizeLimit(bytes: size))
            }
            if let data = try? Data(contentsOf: tempURL) {
                if data.count > ScratchbufBranding.maxBufferBytes {
                    return .error(.exceedsSizeLimit(bytes: data.count))
                }
                if let rawText = String(data: data, encoding: .utf8), !rawText.isEmpty {
                    let cleaned = rawText
                        .replacingOccurrences(of: "\r\n", with: "\n")
                        .replacingOccurrences(of: "\r", with: "\n")
                    return .plainText(cleaned)
                }
            }
            return .failed
        }

        if let size = vals?.fileSize, size > ScratchbufDocumentIO.maxAttachmentBytes {
            return .error(.attachmentExceedsSizeLimit(bytes: Int64(size)))
        }

        let extSuffix = effectiveExt.isEmpty ? "" : ".\(effectiveExt)"
        let destURL = fm.temporaryDirectory
            .appendingPathComponent("scratchbuf-incoming-\(UUID().uuidString)\(extSuffix)")

        do {
            try fm.copyItem(at: tempURL, to: destURL)
            let copiedVals = try? destURL.resourceValues(forKeys: [.fileSizeKey])
            if let copiedSize = copiedVals?.fileSize, copiedSize > ScratchbufDocumentIO.maxAttachmentBytes {
                try? fm.removeItem(at: destURL)
                return .error(.attachmentExceedsSizeLimit(bytes: Int64(copiedSize)))
            }
            let originalName = tempURL.lastPathComponent.isEmpty ? nil : tempURL.lastPathComponent
            return .staged(url: destURL, originalFilename: originalName, pathExtension: effectiveExt)
        } catch {
            try? fm.removeItem(at: destURL)
            return .failed
        }
    }

    static func stageFromFileURLItem(_ item: (any NSSecureCoding)?) -> FileURLItemResult {
        let resolvedURL: URL?
        if let url = item as? URL, url.isFileURL {
            resolvedURL = url
        } else if let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.isFileURL {
            resolvedURL = url
        } else if let str = item as? String,
                  let url = URL(string: str),
                  url.isFileURL {
            resolvedURL = url
        } else {
            resolvedURL = nil
        }

        guard let fileURL = resolvedURL else { return .failed }
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer { if didAccess { fileURL.stopAccessingSecurityScopedResource() } }

        switch stageTempFile(
            fileURL,
            fallbackExtension: fileURL.pathExtension,
            treatPlainTextExtensionAsText: true
        ) {
        case .staged(let url, let originalFilename, let pathExtension):
            return .staged(url: url, originalFilename: originalFilename, pathExtension: pathExtension)
        case .plainText(let text):
            return .plainText(text)
        case .error(let ioErr):
            return .error(ioErr)
        case .failed:
            return .failed
        }
    }

    static func extractTextFromLoadedItem(_ item: (any NSSecureCoding)?) -> String? {
        if let str = item as? String {
            return str
        }
        if let url = item as? URL {
            if url.isFileURL {
                let ext = cleanExtensionToken(url.pathExtension)
                if plainTextExtensions.contains(ext) {
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       data.count <= ScratchbufBranding.maxBufferBytes,
                       let text = String(data: data, encoding: .utf8) {
                        return text
                    }
                }
            }
            return url.absoluteString
        }
        if let attr = item as? NSAttributedString {
            return attr.string
        }
        if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
            return str
        }
        return nil
    }
}

@MainActor
private final class OrderedBatchCollector<ResultType: Sendable> {
    private var slots: [ResultType?]
    private var remaining: Int
    private var onComplete: (@MainActor ([ResultType]) -> Void)?

    init(count: Int, onComplete: @escaping @MainActor ([ResultType]) -> Void) {
        self.slots = Array(repeating: nil, count: count)
        self.remaining = count
        self.onComplete = onComplete
    }

    func finish(index: Int, value: ResultType?) {
        guard index >= 0 && index < slots.count, remaining > 0 else { return }
        slots[index] = value
        remaining -= 1
        if remaining == 0 {
            let callback = onComplete
            onComplete = nil
            callback?(slots.compactMap { $0 })
        }
    }
}

/// `@MainActor`-isolated loader so `NSItemProvider` is NEVER captured across actor boundaries under Swift 6 strict concurrency.
@MainActor
private final class ProviderItemLoader {
    enum Outcome: Sendable {
        case attachment(ScratchUITextView.IncomingAttachmentPayload)
        case plainText(String)
        case error(String)
        case none
    }

    private let provider: NSItemProvider
    private var onFinish: (@MainActor (Outcome) -> Void)?
    private var didFinish = false

    private var fileAttemptTypes: [String] = []
    private var dataAttemptTypes: [String] = []
    private var textAttemptTypes: [String] = []
    private var suggestedName: String?
    private var useOriginalFilenameAsSuggestedName = false
    private var treatPlainTextExtensionAsText = false
    private var fixedPreferredExtension: String?
    private var isImageLoad = false
    private var fallbackToFileURLItem = false

    init(provider: NSItemProvider, onFinish: @escaping @MainActor (Outcome) -> Void) {
        self.provider = provider
        self.onFinish = onFinish
    }

    func startForPaste() {
        let trimmedSuggested: String? = {
            let s = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? nil : s
        }()

        let hasPDF = provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
        let hasImage = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        let hasPlainText = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
        let hasTextFileType = hasPlainText
            || provider.hasItemConformingToTypeIdentifier(UTType.scratchbufOrg.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.scratchbufMarkdown.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.sourceCode.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.text.identifier)
        let hasFileURL = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        let hasURL = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)

        // Precedence 1: PDF -> always save as attachment
        if hasPDF {
            suggestedName = trimmedSuggested
            useOriginalFilenameAsSuggestedName = true
            fixedPreferredExtension = "pdf"
            fileAttemptTypes = [UTType.pdf.identifier]
            dataAttemptTypes = [UTType.pdf.identifier]
            runNextFileAttempt()
            return
        }

        // Precedence 2: Image when NOT rich-text-with-plain-text (Photos, Screenshots, Safari Copy Image)
        if hasImage && !hasPlainText {
            let preferredImageTypes: [UTType] = [.heic, .png, .jpeg, .gif, .image]
            var matched = preferredImageTypes
                .filter { provider.hasItemConformingToTypeIdentifier($0.identifier) }
                .map(\.identifier)
            if matched.isEmpty {
                matched = [UTType.image.identifier]
            }
            suggestedName = trimmedSuggested
            useOriginalFilenameAsSuggestedName = false
            isImageLoad = true
            fileAttemptTypes = matched
            dataAttemptTypes = matched
            runNextFileAttempt()
            return
        }

        // Precedence 3: Non-text UTType.fileURL (e.g. copied ZIP/audio/video/document from Files app)
        if hasFileURL && !hasTextFileType {
            suggestedName = trimmedSuggested
            useOriginalFilenameAsSuggestedName = true
            treatPlainTextExtensionAsText = true
            fallbackToFileURLItem = true
            let concreteTypes = provider.registeredTypeIdentifiers.filter {
                $0 != UTType.fileURL.identifier && $0 != UTType.url.identifier
            }
            var attempts = concreteTypes
            if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier),
               !attempts.contains(UTType.item.identifier) {
                attempts.append(UTType.item.identifier)
            }
            fileAttemptTypes = attempts
            runNextFileAttempt()
            return
        }

        // Precedence 4: Clean plain-text / URL paste
        var textTypes: [String] = []
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            textTypes.append(UTType.plainText.identifier)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier),
           !textTypes.contains(UTType.utf8PlainText.identifier) {
            textTypes.append(UTType.utf8PlainText.identifier)
        }
        if hasURL, !textTypes.contains(UTType.url.identifier) {
            textTypes.append(UTType.url.identifier)
        }
        if hasTextFileType {
            for t in [
                UTType.scratchbufOrg.identifier,
                UTType.scratchbufMarkdown.identifier,
                UTType.sourceCode.identifier,
                UTType.text.identifier,
            ] where provider.hasItemConformingToTypeIdentifier(t) && !textTypes.contains(t) {
                textTypes.append(t)
            }
        }
        textAttemptTypes = textTypes
        runNextTextAttempt()
    }

    func startForAttachmentDrop() {
        let trimmedSuggested: String? = {
            let s = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? nil : s
        }()

        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            suggestedName = trimmedSuggested
            useOriginalFilenameAsSuggestedName = true
            fixedPreferredExtension = "pdf"
            fileAttemptTypes = [UTType.pdf.identifier]
            dataAttemptTypes = [UTType.pdf.identifier]
            runNextFileAttempt()
            return
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let preferredImageTypes: [UTType] = [.heic, .png, .jpeg, .gif, .image]
            var matched = preferredImageTypes
                .filter { provider.hasItemConformingToTypeIdentifier($0.identifier) }
                .map(\.identifier)
            if matched.isEmpty {
                matched = [UTType.image.identifier]
            }
            suggestedName = trimmedSuggested
            useOriginalFilenameAsSuggestedName = false
            isImageLoad = true
            fileAttemptTypes = matched
            dataAttemptTypes = matched
            runNextFileAttempt()
            return
        }

        suggestedName = trimmedSuggested
        useOriginalFilenameAsSuggestedName = true
        treatPlainTextExtensionAsText = true
        fallbackToFileURLItem = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)

        var attempts = provider.registeredTypeIdentifiers.filter {
            $0 != UTType.fileURL.identifier && $0 != UTType.url.identifier
        }
        for fallbackType in [
            UTType.audiovisualContent.identifier,
            UTType.archive.identifier,
            UTType.data.identifier,
            UTType.item.identifier,
        ] where provider.hasItemConformingToTypeIdentifier(fallbackType) && !attempts.contains(fallbackType) {
            attempts.append(fallbackType)
        }
        fileAttemptTypes = attempts
        runNextFileAttempt()
    }

    private func runNextFileAttempt() {
        guard !didFinish else { return }
        guard !fileAttemptTypes.isEmpty else {
            if fallbackToFileURLItem {
                fallbackToFileURLItem = false
                runFileURLItemAttempt()
            } else {
                runNextDataAttempt()
            }
            return
        }
        let typeID = fileAttemptTypes.removeFirst()
        let fallbackExt = fixedPreferredExtension ?? IncomingAttachmentStaging.preferredExtension(forTypeIdentifier: typeID)
        let checkPlainText = treatPlainTextExtensionAsText

        _ = provider.loadFileRepresentation(forTypeIdentifier: typeID) { @Sendable [self] tempURL, _ in
            let staged = IncomingAttachmentStaging.stageTempFile(
                tempURL,
                fallbackExtension: fallbackExt,
                treatPlainTextExtensionAsText: checkPlainText
            )
            Task { @MainActor in
                self.handleFileStageResult(staged, fallbackExtension: fallbackExt)
            }
        }
    }

    private func handleFileStageResult(_ result: IncomingAttachmentStaging.StagedFileResult, fallbackExtension: String?) {
        guard !didFinish else { return }
        switch result {
        case .staged(let url, let originalFilename, let pathExtension):
            let resolvedSuggested = resolvedSuggestedName(originalFilename: originalFilename)
            let preferredExt = fixedPreferredExtension
                ?? (pathExtension.isEmpty ? fallbackExtension : pathExtension)
            complete(.attachment(.stagedFile(url: url, suggestedName: resolvedSuggested, preferredExtension: preferredExt)))
        case .plainText(let text):
            complete(.plainText(text))
        case .error(let ioErr):
            complete(.error(ioErr.localizedDescription))
        case .failed:
            runNextFileAttempt()
        }
    }

    private func runFileURLItemAttempt() {
        guard !didFinish else { return }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable [self] item, _ in
            let result = IncomingAttachmentStaging.stageFromFileURLItem(item)
            Task { @MainActor in
                self.handleFileURLItemResult(result)
            }
        }
    }

    private func handleFileURLItemResult(_ result: IncomingAttachmentStaging.FileURLItemResult) {
        guard !didFinish else { return }
        switch result {
        case .staged(let url, let originalFilename, let pathExtension):
            let resolvedSuggested = resolvedSuggestedName(originalFilename: originalFilename)
            let preferredExt = fixedPreferredExtension ?? (pathExtension.isEmpty ? nil : pathExtension)
            complete(.attachment(.stagedFile(url: url, suggestedName: resolvedSuggested, preferredExtension: preferredExt)))
        case .plainText(let text):
            complete(.plainText(text))
        case .error(let ioErr):
            complete(.error(ioErr.localizedDescription))
        case .failed:
            runNextDataAttempt()
        }
    }

    private func runNextDataAttempt() {
        guard !didFinish else { return }
        guard !dataAttemptTypes.isEmpty else {
            complete(.none)
            return
        }
        let typeID = dataAttemptTypes.removeFirst()
        let fallbackExt = fixedPreferredExtension ?? IncomingAttachmentStaging.preferredExtension(forTypeIdentifier: typeID)

        _ = provider.loadDataRepresentation(forTypeIdentifier: typeID) { @Sendable [self] data, _ in
            let payloadData: Data? = data
            Task { @MainActor in
                self.handleDataResult(payloadData, fallbackExtension: fallbackExt)
            }
        }
    }

    private func handleDataResult(_ data: Data?, fallbackExtension: String?) {
        guard !didFinish else { return }
        guard let data, !data.isEmpty else {
            runNextDataAttempt()
            return
        }
        if data.count > ScratchbufDocumentIO.maxAttachmentBytes {
            complete(.error(ScratchbufIOError.attachmentExceedsSizeLimit(bytes: Int64(data.count)).localizedDescription))
            return
        }
        let ext: String
        if let fixed = fixedPreferredExtension, !fixed.isEmpty {
            ext = fixed
        } else if isImageLoad {
            ext = IncomingAttachmentStaging.inferredImageExtension(from: data, fallback: fallbackExtension)
        } else {
            ext = fallbackExtension ?? "bin"
        }
        complete(.attachment(.data(data, suggestedName: suggestedName, preferredExtension: ext)))
    }

    private func runNextTextAttempt() {
        guard !didFinish else { return }
        guard !textAttemptTypes.isEmpty else {
            complete(.none)
            return
        }
        let typeID = textAttemptTypes.removeFirst()
        provider.loadItem(forTypeIdentifier: typeID, options: nil) { @Sendable [self] item, _ in
            let extracted = IncomingAttachmentStaging.extractTextFromLoadedItem(item)
            Task { @MainActor in
                self.handleTextResult(extracted)
            }
        }
    }

    private func handleTextResult(_ extracted: String?) {
        guard !didFinish else { return }
        if let raw = extracted, !raw.isEmpty {
            let cleaned = raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            complete(.plainText(cleaned))
        } else {
            runNextTextAttempt()
        }
    }

    private func resolvedSuggestedName(originalFilename: String?) -> String? {
        guard useOriginalFilenameAsSuggestedName else {
            return suggestedName
        }
        if let suggested = suggestedName, !suggested.isEmpty {
            if (suggested as NSString).pathExtension.isEmpty,
               let orig = originalFilename, !orig.isEmpty,
               orig.lowercased().hasPrefix(suggested.lowercased() + ".") {
                return orig
            }
            return suggested
        }
        return originalFilename
    }

    private func complete(_ outcome: Outcome) {
        guard !didFinish else { return }
        didFinish = true
        let finish = onFinish
        onFinish = nil
        finish?(outcome)
    }
}

// MARK: - TextKit 2 ScratchUITextView (Zero Layout Loops, Native UIPasteControl Plain-Text & Attachment Paste)

public final class ScratchUITextView: UITextView {
    public enum IncomingAttachmentPayload: Sendable {
        case stagedFile(url: URL, suggestedName: String?, preferredExtension: String?)
        case data(Data, suggestedName: String?, preferredExtension: String)
    }

    public var markdownEnabled: Bool = true
    public var orgModeEnabled: Bool = false {
        didSet {
            if oldValue != orgModeEnabled {
                lastLayoutWidth = -1
                setNeedsLayout()
            }
        }
    }
    public var onPlainTextPasteRequest: (@MainActor (String) -> Void)?
    public var onAttachmentPasteRequest: (@MainActor ([IncomingAttachmentPayload]) -> Void)?
    public var onAttachmentError: (@MainActor (String) -> Void)?
    public var onEmptyClipboardPaste: (@MainActor () -> Void)?
    public var onHardwareShortcut: (@MainActor (String) -> Void)?
    public var onLayoutWidthChanged: (@MainActor () -> Void)?
    public var onFirstValidLayout: (@MainActor () -> Void)?

    private var lastLayoutWidth: CGFloat = -1
    private var lastPlaceholderFontSize: CGFloat = 0
    private var didReportFirstValidLayout = false
    private let placeholderLabel = UILabel()

    /// Dynamic Type-scaled clearance under the floating single-layer Liquid Glass `*scratch* v` top pill.
    private var scaledTopChromeInset: CGFloat {
        min(104, ceil(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 44)) + 18)
    }

    public init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        isFindInteractionEnabled = true
        autocorrectionType = .default
        smartQuotesType = .no
        smartDashesType = .no
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
            UTType.plainText.identifier,
            UTType.utf8PlainText.identifier,
            UTType.url.identifier,
            UTType.image.identifier,
            UTType.pdf.identifier,
            UTType.item.identifier,
        ])

        accessibilityLabel = "*scratch* buffer"
        accessibilityHint = "Start typing, paste text, or enter math ending with equals"

        placeholderLabel.text = "Start typing… paste anything or try 5+5="
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: ScratchUITextView, _) in
            self.lastLayoutWidth = -1
            self.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            let pb = UIPasteboard.general
            if isEditable && (pb.hasStrings || pb.hasURLs || pb.hasImages || pb.numberOfItems > 0) {
                return true
            }
        }
        return super.canPerformAction(action, withSender: sender)
    }

    public func updatePlaceholder(isEmpty: Bool, font: UIFont, color: UIColor) {
        placeholderLabel.isHidden = !isEmpty
        placeholderLabel.font = font
        placeholderLabel.textColor = color
        if abs(font.pointSize - lastPlaceholderFontSize) > 0.25 {
            lastPlaceholderFontSize = font.pointSize
            layoutPlaceholder()
        }
    }

    private func layoutPlaceholder() {
        let availW = max(80, bounds.width - textContainerInset.left - textContainerInset.right - (textContainer.lineFragmentPadding * 2))
        let fitted = placeholderLabel.sizeThatFits(CGSize(width: availW, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(
            x: textContainerInset.left + textContainer.lineFragmentPadding,
            y: textContainerInset.top,
            width: availW,
            height: max(24, ceil(fitted.height))
        )
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // Compute centered 760pt iPad editorial column strictly inside UIKit layoutSubviews (zero SwiftUI @State loop)
        if abs(bounds.width - lastLayoutWidth) > 0.5 && bounds.width > 0 {
            lastLayoutWidth = bounds.width
            let maxColumn: CGFloat = 760
            let isWide = bounds.width > 808
            let baseHInset: CGFloat = isWide ? floor((bounds.width - maxColumn) / 2.0) : 16
            let leftInset: CGFloat = orgModeEnabled ? max(baseHInset, 44) : baseHInset
            let topInset = scaledTopChromeInset
            textContainerInset = UIEdgeInsets(
                top: topInset,
                left: leftInset,
                bottom: 140,
                right: baseHInset
            )
            verticalScrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
            layoutPlaceholder()
            onLayoutWidthChanged?()
        }

        if !didReportFirstValidLayout && bounds.width > 0 && bounds.height > 0 {
            didReportFirstValidLayout = true
            onFirstValidLayout?()
        }
    }

    /// Invoked directly by `UIPasteControl` with zero iOS "Allow Paste" banner.
    public override func paste(itemProviders: [NSItemProvider]) {
        guard !itemProviders.isEmpty else {
            onEmptyClipboardPaste?()
            return
        }
        handlePaste(itemProviders: itemProviders, allowPasteboardFallback: false)
    }

    /// Always strips rich HTML formatting on Cmd+V or system menu Paste, and saves pasted images/PDFs/files as plain-text links.
    public override func paste(_ sender: Any?) {
        let providers = UIPasteboard.general.itemProviders
        if !providers.isEmpty {
            handlePaste(itemProviders: providers, allowPasteboardFallback: true)
            return
        }
        performDirectPasteboardFallback()
    }

    private func handlePaste(itemProviders: [NSItemProvider], allowPasteboardFallback: Bool) {
        let collector = OrderedBatchCollector<ProviderItemLoader.Outcome>(count: itemProviders.count) { [weak self] outcomes in
            guard let self else {
                for outcome in outcomes {
                    if case .attachment(.stagedFile(let stagedURL, _, _)) = outcome {
                        try? FileManager.default.removeItem(at: stagedURL)
                    }
                }
                return
            }
            var attachments: [IncomingAttachmentPayload] = []
            var plainTexts: [String] = []
            var firstError: String?

            for outcome in outcomes {
                switch outcome {
                case .attachment(let payload):
                    attachments.append(payload)
                case .plainText(let text):
                    if !text.isEmpty {
                        plainTexts.append(text)
                    }
                case .error(let msg):
                    if firstError == nil { firstError = msg }
                case .none:
                    break
                }
            }

            if !attachments.isEmpty {
                self.onAttachmentPasteRequest?(attachments)
                if let firstError {
                    self.onAttachmentError?(firstError)
                }
                return
            }

            if !plainTexts.isEmpty {
                let combined = plainTexts.joined(separator: "\n")
                if let handler = self.onPlainTextPasteRequest {
                    handler(combined)
                } else if let range = self.selectedTextRange {
                    self.replace(range, withText: combined)
                }
                return
            }

            if let firstError {
                self.onAttachmentError?(firstError)
                return
            }

            if allowPasteboardFallback {
                self.performDirectPasteboardFallback()
            } else {
                self.onEmptyClipboardPaste?()
            }
        }

        for (index, provider) in itemProviders.enumerated() {
            let loader = ProviderItemLoader(provider: provider) { outcome in
                collector.finish(index: index, value: outcome)
            }
            loader.startForPaste()
        }
    }

    private func performDirectPasteboardFallback() {
        let pb = UIPasteboard.general
        if let raw = pb.string ?? pb.url?.absoluteString, !raw.isEmpty {
            let cleaned = raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            if let handler = onPlainTextPasteRequest {
                handler(cleaned)
            } else if let range = selectedTextRange {
                replace(range, withText: cleaned)
            }
            return
        }
        if let image = pb.image, let pngData = image.pngData() {
            onAttachmentPasteRequest?([.data(pngData, suggestedName: nil, preferredExtension: "png")])
            return
        }
        onEmptyClipboardPaste?()
    }

    private static func makePriorityKeyCommand(
        title: String,
        action: Selector,
        input: String,
        modifierFlags: UIKeyModifierFlags
    ) -> UIKeyCommand {
        let cmd = UIKeyCommand(title: title, action: action, input: input, modifierFlags: modifierFlags)
        cmd.wantsPriorityOverSystemBehavior = true
        return cmd
    }

    public override var keyCommands: [UIKeyCommand]? {
        var cmds: [UIKeyCommand] = [
            UIKeyCommand(title: "Settings", action: #selector(cmdSettings), input: ",", modifierFlags: .command),
            UIKeyCommand(title: "Paste & Append to Bottom", action: #selector(cmdPasteAppend), input: "v", modifierFlags: [.command, .shift, .alternate]),
            UIKeyCommand(title: "Export Buffer", action: #selector(cmdExport), input: "e", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Archive Snapshots", action: #selector(cmdArchives), input: "a", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Clear Buffer", action: #selector(cmdClear), input: UIKeyCommand.inputDelete, modifierFlags: [.command, .shift]),
            Self.makePriorityKeyCommand(title: "Insert Literal Newline", action: #selector(cmdLiteralNewline), input: "\r", modifierFlags: .shift),
            Self.makePriorityKeyCommand(title: "Cancel Ghost / Selection", action: #selector(cmdCancel), input: "g", modifierFlags: .control),
            Self.makePriorityKeyCommand(title: "Dismiss Ghost / Hide Keyboard", action: #selector(cmdEscape), input: UIKeyCommand.inputEscape, modifierFlags: []),
            Self.makePriorityKeyCommand(title: "Indent Line", action: #selector(cmdIndent), input: "]", modifierFlags: .command),
            Self.makePriorityKeyCommand(title: "Outdent Line", action: #selector(cmdOutdent), input: "[", modifierFlags: .command),
            Self.makePriorityKeyCommand(
                title: orgModeEnabled ? "Cycle Org Outline" : "Outdent Line",
                action: #selector(cmdShiftTab),
                input: "\t",
                modifierFlags: .shift
            ),
        ]
        if markdownEnabled || orgModeEnabled {
            cmds.append(
                Self.makePriorityKeyCommand(title: "Toggle Checkbox", action: #selector(cmdToggleCheckbox), input: ".", modifierFlags: .command)
            )
        }
        if orgModeEnabled {
            cmds.append(
                Self.makePriorityKeyCommand(title: "Cycle Org Task State", action: #selector(cmdCycleTodo), input: "t", modifierFlags: [.command, .shift])
            )
        }
        return cmds
    }

    @objc private func cmdSettings() { onHardwareShortcut?("settings") }
    @objc private func cmdPasteAppend() { onHardwareShortcut?("paste_append") }
    @objc private func cmdExport() { onHardwareShortcut?("export") }
    @objc private func cmdArchives() { onHardwareShortcut?("archives") }
    @objc private func cmdClear() { onHardwareShortcut?("clear") }
    @objc private func cmdLiteralNewline() { onHardwareShortcut?("literal_newline") }
    @objc private func cmdCancel() { onHardwareShortcut?("cancel") }
    @objc private func cmdEscape() { onHardwareShortcut?("escape") }
    @objc private func cmdIndent() { onHardwareShortcut?("indent") }
    @objc private func cmdOutdent() { onHardwareShortcut?("outdent") }
    @objc private func cmdShiftTab() { onHardwareShortcut?("shift_tab") }
    @objc private func cmdToggleCheckbox() { onHardwareShortcut?("toggle_checkbox") }
    @objc private func cmdCycleTodo() { onHardwareShortcut?("cycle_todo") }
}

// MARK: - SwiftUI Bridge (`ScratchEditorView`)

public struct ScratchEditorView: UIViewRepresentable {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let haptics: HapticsEngine
    let onHardwareShortcut: @MainActor (String) -> Void

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        haptics: HapticsEngine,
        onHardwareShortcut: @escaping @MainActor (String) -> Void
    ) {
        self.store = store
        self.preferences = preferences
        self.palette = palette
        self.haptics = haptics
        self.onHardwareShortcut = onHardwareShortcut
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(store: store, preferences: preferences, haptics: haptics, onHardwareShortcut: onHardwareShortcut)
    }

    public func makeUIView(context: Context) -> ScratchUITextView {
        let tv = ScratchUITextView()
        tv.delegate = context.coordinator
        tv.textDropDelegate = context.coordinator
        tv.markdownEnabled = preferences.markdownEnabled
        tv.orgModeEnabled = preferences.orgModeEnabled
        tv.onPlainTextPasteRequest = { [weak coordinator = context.coordinator, weak tv] text in
            guard let tv else { return }
            coordinator?.insertText(text, into: tv)
        }
        tv.onAttachmentPasteRequest = { [weak coordinator = context.coordinator, weak tv] payloads in
            guard let tv else { return }
            coordinator?.handleIncomingAttachments(payloads, dropVisibleOffset: nil, in: tv)
        }
        tv.onAttachmentError = { [weak store] message in
            store?.showToast(message, isError: true)
        }
        tv.onEmptyClipboardPaste = { [weak store] in
            store?.showToast("Clipboard has nothing to paste")
        }
        tv.onHardwareShortcut = { [weak coordinator = context.coordinator, weak tv] action in
            guard let tv else { return }
            coordinator?.handleHardwareShortcut(action, textView: tv)
        }
        tv.onLayoutWidthChanged = { [weak coordinator = context.coordinator, weak tv] in
            guard let tv else { return }
            coordinator?.refreshOverlays(in: tv, force: true)
        }
        tv.onFirstValidLayout = { [weak coordinator = context.coordinator, weak tv] in
            guard let tv else { return }
            coordinator?.handleFirstValidLayout(in: tv)
        }

        let bar = KeyboardAccessoryBar(
            callbacks: KeyboardAccessoryBar.Callbacks(
                onInsertEquals: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.insertText("=", into: tv)
                },
                onInsertTab: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.indentSelectedLines(in: tv)
                },
                onOutdent: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.outdentSelectedLines(in: tv)
                },
                onInsertOrgHeading: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.promoteOrInsertOrgHeading(in: tv)
                },
                onCycleOrgTodo: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.cycleOrgTodoOnCurrentLine(in: tv)
                },
                onInsertCheckbox: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.insertOrToggleCheckbox(in: tv)
                },
                onCycleFold: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.cycleOrgFoldAtCaret(in: tv)
                },
                onUndo: { [weak tv] in tv?.undoManager?.undo() },
                onRedo: { [weak tv] in tv?.undoManager?.redo() },
                onDismissKeyboard: { [weak tv] in tv?.resignFirstResponder() }
            ),
            pasteTarget: tv
        )
        tv.inputAccessoryView = bar
        context.coordinator.accessoryBar = bar
        context.coordinator.textView = tv

        let tapGR = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleCanvasTap(_:)))
        tapGR.cancelsTouchesInView = false
        tapGR.delegate = context.coordinator
        tv.addGestureRecognizer(tapGR)

        context.coordinator.applyAll(to: tv, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
        return tv
    }

    public func updateUIView(_ uiView: ScratchUITextView, context: Context) {
        context.coordinator.store = store
        context.coordinator.preferences = preferences
        context.coordinator.palette = palette
        context.coordinator.applyAll(to: uiView, palette: palette, forceTextSync: false, allowExternalUndoRegistration: true)
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, UITextDropDelegate {
        private struct GhostKey: Hashable {
            let line: Int
            let anchorUtf16: Int
        }

        private struct AppliedStyleState: Equatable {
            let bufferRevision: Int64
            let styleFingerprint: String
            let visibleRange: NSRange
        }

        private struct PendingLaunchScrollRequest {
            let rawCaret: Int?
            let toBottom: Bool
        }

        private static let phoneAndAddressDetector: NSDataDetector? = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue
                | NSTextCheckingResult.CheckingType.address.rawValue
        )
        private static let plainTextDetector: NSDataDetector? = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue
                | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
                | NSTextCheckingResult.CheckingType.address.rawValue
        )

        var store: ScratchbufStore
        var preferences: ScratchbufPreferences
        var palette: ScratchbufPalette = ScratchbufPalette.resolve(theme: .auto, colorScheme: .dark)
        let haptics: HapticsEngine
        let onHardwareShortcut: @MainActor (String) -> Void

        weak var textView: ScratchUITextView?
        weak var accessoryBar: KeyboardAccessoryBar?

        private var projection: VisibleProjection = VisibleProjection(visibleText: "", segments: [], hiddenLines: [], isIdentity: true)
        private var isApplyingProgrammaticUpdate = false

        // Pooled overlay subviews (zero alloc/dealloc thrash during typing & scrolling)
        private var activeGhostButtons: [GhostKey: GhostPillButton] = [:]
        private var ghostPool: [GhostPillButton] = []
        private var activeGutterButtons: [Int: ExpandedHitButton] = [:]
        private var gutterPool: [ExpandedHitButton] = []
        private var activeSummaryButtons: [Int: ExpandedHitButton] = [:]
        private var summaryPool: [ExpandedHitButton] = []
        private let maxPoolSize = 48

        private var previousGhostLines: Set<Int> = []
        private var lastOverlayOffsetY: CGFloat = -.greatestFiniteMagnitude
        private var lastOverlayState: AppliedStyleState?
        private var lastOverlayGhostCaretLine: Int?
        private var lastAccessibilityCaretLine: Int = -1

        // Dismissed ghosts tracked by (line, anchorUtf16) -> raw line text at dismissal time
        private var dismissedGhosts: [GhostKey: String] = [:]

        // Render deduplication & external undo tracking
        private var lastAppliedRevision: Int64 = -1
        private var lastAppliedStyleFingerprint: String = ""
        private var lastDetectorScannedRange: NSRange = NSRange(location: 0, length: 0)
        private var lastProtectedLinkRanges: [NSRange] = []
        private var lastSyncedRawText: String = ""
        private var lastSyncedRawCaret: Int = 0

        // Trigger & launch restoration state
        private var lastHandledFindTriggerID: Int = 0
        private var lastHandledJumpToBottomTriggerID: Int = 0
        private var lastHandledInsertSnippetID: Int = -1
        private var hasCompletedInitialLayoutRestore = false
        private var didScrollToRequestedCursorOnLaunch = false
        private var pendingFindPresentationOnLaunch = false
        private var pendingLaunchScrollRequest: PendingLaunchScrollRequest?
        private var isWritingToolsActive = false

        init(
            store: ScratchbufStore,
            preferences: ScratchbufPreferences,
            haptics: HapticsEngine,
            onHardwareShortcut: @escaping @MainActor (String) -> Void
        ) {
            self.store = store
            self.preferences = preferences
            self.haptics = haptics
            self.onHardwareShortcut = onHardwareShortcut
            self.lastHandledFindTriggerID = 0
            self.lastHandledJumpToBottomTriggerID = 0
            self.lastSyncedRawText = store.bufferText
            self.lastSyncedRawCaret = store.liveCursorUTF16
        }

        // MARK: - Strict `\n` Line Helpers (100% Parity with Rust `split_lines_verbatim`)

        private static func strictLFLineRange(in ns: NSString, at utf16Offset: Int) -> NSRange {
            let totalLen = ns.length
            guard totalLen > 0 else { return NSRange(location: 0, length: 0) }
            let clamped = min(max(0, utf16Offset), totalLen)

            // Search backward for the preceding '\n'
            var lineStart = 0
            if clamped > 0 {
                let backRange = NSRange(location: 0, length: clamped)
                let prevLF = ns.range(of: "\n", options: [.literal, .backwards], range: backRange)
                if prevLF.location != NSNotFound {
                    lineStart = prevLF.location + 1
                }
            }

            // Search forward for the terminating '\n'
            let fwdRange = NSRange(location: lineStart, length: totalLen - lineStart)
            let nextLF = ns.range(of: "\n", options: .literal, range: fwdRange)
            let lineEnd = nextLF.location != NSNotFound ? (nextLF.location + 1) : totalLen
            return NSRange(location: lineStart, length: lineEnd - lineStart)
        }

        private static func strictLFLineContentRange(in ns: NSString, lineRange: NSRange) -> NSRange {
            var len = lineRange.length
            if len > 0 && ns.character(at: lineRange.location + len - 1) == 0x000A {
                len -= 1
            }
            if len > 0 && ns.character(at: lineRange.location + len - 1) == 0x000D {
                len -= 1
            }
            return NSRange(location: lineRange.location, length: len)
        }

        private static func strictLFLineIndex(in ns: NSString, at utf16Offset: Int) -> Int {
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

        private static func strictLFLineText(in text: String, lineIndex targetLine: Int) -> String? {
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

        // MARK: - Launch Viewport Restoration

        func handleFirstValidLayout(in tv: ScratchUITextView) {
            guard !hasCompletedInitialLayoutRestore else { return }
            hasCompletedInitialLayoutRestore = true

            // Pick up any cold-launch Quick Action or CoreSpotlight request that arrived before first layout.
            if store.findTriggerID != lastHandledFindTriggerID {
                lastHandledFindTriggerID = store.findTriggerID
                pendingFindPresentationOnLaunch = true
            }

            let didTriggerJumpToBottom = store.jumpToBottomTriggerID != lastHandledJumpToBottomTriggerID
            if didTriggerJumpToBottom {
                lastHandledJumpToBottomTriggerID = store.jumpToBottomTriggerID
            }

            let storeRequestedCaret = store.requestedCursorLocation
            let storeShouldScroll = store.shouldScrollToRequestedCursor || didTriggerJumpToBottom
            if storeRequestedCaret != nil {
                store.requestedCursorLocation = nil
            }
            if store.shouldScrollToRequestedCursor {
                store.shouldScrollToRequestedCursor = false
            }

            if didTriggerJumpToBottom {
                didScrollToRequestedCursorOnLaunch = true
                pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: nil, toBottom: true)
            } else if let targetRaw = storeRequestedCaret {
                didScrollToRequestedCursorOnLaunch = true
                if storeShouldScroll {
                    pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: targetRaw, toBottom: false)
                } else {
                    let maxLen = (tv.text as NSString).length
                    let visLoc = mapRawToVisibleCaret(targetRaw, fallbackLength: maxLen)
                    isApplyingProgrammaticUpdate = true
                    tv.selectedRange = NSRange(location: visLoc, length: 0)
                    isApplyingProgrammaticUpdate = false
                    lastSyncedRawCaret = projection.visibleToRawOffset(visLoc)
                }
            }

            let maxLen = (tv.text as NSString).length
            if let launchScroll = pendingLaunchScrollRequest {
                pendingLaunchScrollRequest = nil
                didScrollToRequestedCursorOnLaunch = true

                if let rawCaret = launchScroll.rawCaret,
                   scheduleUnfoldIfRawOffsetHidden(rawCaret, shouldScroll: true, in: tv) {
                    if !tv.isFirstResponder {
                        tv.becomeFirstResponder()
                    }
                    if pendingFindPresentationOnLaunch {
                        pendingFindPresentationOnLaunch = false
                        presentDeferredFindNavigator(in: tv)
                    }
                    return
                }

                let targetRange: NSRange
                let shouldScrollToBottom: Bool
                if launchScroll.toBottom {
                    targetRange = NSRange(location: maxLen, length: 0)
                    shouldScrollToBottom = true
                } else if let rawCaret = launchScroll.rawCaret {
                    let visLoc = mapRawToVisibleCaret(rawCaret, fallbackLength: maxLen)
                    targetRange = NSRange(location: visLoc, length: 0)
                    shouldScrollToBottom = visLoc >= maxLen
                } else {
                    targetRange = NSRange(location: maxLen, length: 0)
                    shouldScrollToBottom = true
                }

                isApplyingProgrammaticUpdate = true
                tv.selectedRange = targetRange
                isApplyingProgrammaticUpdate = false
                let resolvedRawCaret = projection.visibleToRawOffset(targetRange.location)
                lastSyncedRawCaret = resolvedRawCaret
                store.updateLiveCursorAndScroll(
                    location: resolvedRawCaret,
                    length: 0,
                    scrollY: Double(tv.contentOffset.y)
                )

                if !tv.isFirstResponder {
                    tv.becomeFirstResponder()
                }

                Task { @MainActor [weak self, weak tv] in
                    guard let self, let tv, tv.bounds.height > 0 else { return }
                    tv.layoutIfNeeded()
                    self.scrollToRangeCleanly(targetRange, in: tv, toBottom: shouldScrollToBottom, animated: false)
                    self.refreshOverlays(in: tv, force: true)
                }

                if pendingFindPresentationOnLaunch {
                    pendingFindPresentationOnLaunch = false
                    presentDeferredFindNavigator(in: tv)
                }
                return
            }

            let savedScrollY = CGFloat(store.liveScrollOffsetY)
            let savedLoc = store.liveCursorUTF16
            let savedLen = store.liveCursorUtf16Length

            if !didScrollToRequestedCursorOnLaunch {
                let visLoc = mapRawToVisibleCaret(savedLoc, fallbackLength: maxLen)
                let clampedLen = min(savedLen, max(0, maxLen - visLoc))
                isApplyingProgrammaticUpdate = true
                tv.selectedRange = NSRange(location: visLoc, length: clampedLen)
                isApplyingProgrammaticUpdate = false
                lastSyncedRawCaret = projection.visibleToRawOffset(visLoc)
            }

            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }

            if savedScrollY > 0 && !didScrollToRequestedCursorOnLaunch {
                Task { @MainActor [weak self, weak tv] in
                    guard let self, let tv, !self.didScrollToRequestedCursorOnLaunch else { return }
                    let maxY = max(0, tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom)
                    let clampedY = maxY > 0 ? min(savedScrollY, maxY) : savedScrollY
                    if clampedY > 0 {
                        tv.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
                    }
                    self.refreshOverlays(in: tv, force: true)
                }
            } else {
                refreshOverlays(in: tv, force: true)
            }

            if pendingFindPresentationOnLaunch {
                pendingFindPresentationOnLaunch = false
                presentDeferredFindNavigator(in: tv)
            }
        }

        private func triggerFindNavigator(in tv: ScratchUITextView) {
            if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                pendingFindPresentationOnLaunch = true
                return
            }
            if tv.window == nil {
                presentDeferredFindNavigator(in: tv)
                return
            }
            tv.isFindInteractionEnabled = true
            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
            tv.findInteraction?.presentFindNavigator(showingReplace: false)
        }

        private func presentDeferredFindNavigator(in tv: ScratchUITextView) {
            Task { @MainActor [weak tv] in
                guard let tv, tv.window != nil else { return }
                tv.isFindInteractionEnabled = true
                if !tv.isFirstResponder {
                    tv.becomeFirstResponder()
                }
                tv.findInteraction?.presentFindNavigator(showingReplace: false)
            }
        }

        private func scheduleUnfoldIfRawOffsetHidden(_ rawOffset: Int, shouldScroll: Bool, in tv: ScratchUITextView) -> Bool {
            guard preferences.orgModeEnabled,
                  !store.foldState.foldedHeadings.isEmpty,
                  !projection.isIdentity,
                  projection.rawToVisible(rawOffset, isEndBound: true) == nil else {
                return false
            }
            let enclosing = store.analysis.orgHeadings.filter { heading in
                store.foldVisibility(for: heading) != .expanded
                    && rawOffset > heading.lineUtf16Start + heading.lineUtf16Len
                    && rawOffset <= heading.subtreeUtf16Start + heading.subtreeUtf16Len
            }
            guard !enclosing.isEmpty else { return false }
            Task { @MainActor [weak self, weak tv] in
                guard let self, let tv else { return }
                for heading in enclosing {
                    self.store.setFoldVisibility(.expanded, for: heading, preferences: self.preferences)
                }
                self.store.requestedCursorLocation = rawOffset
                self.store.shouldScrollToRequestedCursor = shouldScroll
                self.applyAll(to: tv, palette: self.palette, forceTextSync: true, allowExternalUndoRegistration: false)
            }
            return true
        }

        // MARK: - Viewport UTF-16 Range (TextKit 2 Viewport Culling)

        private func visibleUTF16Range(in tv: ScratchUITextView, padding: Int = 256) -> NSRange {
            let totalLen = (tv.text as NSString).length
            guard totalLen > 0, tv.bounds.width > 0, tv.bounds.height > 0 else {
                return NSRange(location: 0, length: 0)
            }
            if let tlm = tv.textLayoutManager,
               let contentManager = tlm.textContentManager,
               let vpRange = tlm.textViewportLayoutController.viewportRange {
                let docStart = contentManager.documentRange.location
                let startOff = contentManager.offset(from: docStart, to: vpRange.location)
                let endOff = contentManager.offset(from: docStart, to: vpRange.endLocation)
                if startOff >= 0 && endOff >= startOff {
                    let s = max(0, startOff - padding)
                    let e = min(totalLen, endOff + padding)
                    return NSRange(location: s, length: max(0, e - s))
                }
            }
            let topPt = CGPoint(x: tv.textContainerInset.left, y: max(0, tv.bounds.minY - 120))
            let botPt = CGPoint(
                x: max(tv.textContainerInset.left, tv.bounds.maxX - tv.textContainerInset.right),
                y: tv.bounds.maxY + 120
            )
            let startPos = tv.closestPosition(to: topPt) ?? tv.beginningOfDocument
            let endPos = tv.closestPosition(to: botPt) ?? tv.endOfDocument
            let s = max(0, tv.offset(from: tv.beginningOfDocument, to: startPos))
            let e = min(totalLen, max(s, tv.offset(from: tv.beginningOfDocument, to: endPos)))
            return NSRange(location: s, length: e - s)
        }

        func mapRawToVisibleCaret(_ rawOffset: Int, fallbackLength: Int) -> Int {
            min(projection.rawToVisible(rawOffset, isEndBound: true) ?? fallbackLength, fallbackLength)
        }

        private func pruneChangedDismissedGhosts() {
            guard !dismissedGhosts.isEmpty else { return }
            var toRemove: [GhostKey] = []
            for (key, savedLineText) in dismissedGhosts {
                if Self.strictLFLineText(in: store.bufferText, lineIndex: key.line) != savedLineText {
                    toRemove.append(key)
                }
            }
            for key in toRemove {
                dismissedGhosts.removeValue(forKey: key)
            }
        }

        private func isGhostDismissed(_ ghost: ScratchbufMathGhostDTO) -> Bool {
            let key = GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset)
            guard let savedLine = dismissedGhosts[key] else { return false }
            return Self.strictLFLineText(in: store.bufferText, lineIndex: ghost.line) == savedLine
        }

        private func dismissGhost(_ ghost: ScratchbufMathGhostDTO, in tv: ScratchUITextView) {
            let key = GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset)
            let currentLine = Self.strictLFLineText(in: store.bufferText, lineIndex: ghost.line) ?? ""
            dismissedGhosts[key] = currentLine
            refreshOverlays(in: tv, force: true)
        }

        // MARK: - Main Sync Entry Point

        func applyAll(
            to tv: ScratchUITextView,
            palette: ScratchbufPalette,
            forceTextSync: Bool,
            allowExternalUndoRegistration: Bool = true
        ) {
            self.palette = palette
            tv.markdownEnabled = preferences.markdownEnabled
            tv.orgModeEnabled = preferences.orgModeEnabled
            tv.tintColor = palette.uiAccent
            tv.keyboardAppearance = palette.isDark ? .dark : .light
            tv.linkTextAttributes = [
                .foregroundColor: palette.uiLink,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]

            // Read observable triggers before any early exit so SwiftUI always tracks them
            let currentFindTrigger = store.findTriggerID
            let currentJumpTrigger = store.jumpToBottomTriggerID
            let pendingInsertSnippet = store.pendingInsertSnippet
            let currentRevision = store.bufferRevision
            let currentRawText = store.bufferText
            let hidden = store.hiddenOrgLines(preferences: preferences)

            // Do not overwrite textStorage or attributes while Apple Intelligence Writing Tools owns the session.
            guard !isWritingToolsActive else { return }

            pruneChangedDismissedGhosts()

            let contentSizeCat = tv.traitCollection.preferredContentSizeCategory.rawValue
            let foldedSig = store.foldState.foldedHeadings
                .map { "\($0.lineIndex):\($0.foldVisibility.rawValue)" }
                .joined(separator: ",")
            let styleFingerprint = "\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)|\(preferences.fontChoice.rawValue)|\(preferences.fontSize)|\(preferences.formatMode.rawValue)|\(preferences.ghostMathEnabled)|\(contentSizeCat)|\(store.analysis.spans.count)|\(store.analysis.ghosts.count)|\(foldedSig)|\(dismissedGhosts.count)"

            let baseFont = preferences.fontChoice.uiFont(size: CGFloat(preferences.fontSize))
            tv.updatePlaceholder(isEmpty: currentRawText.isEmpty, font: baseFont, color: palette.uiFgSyntaxDim)

            accessoryBar?.applyStyle(
                palette: palette,
                markdownEnabled: preferences.markdownEnabled,
                orgModeEnabled: preferences.orgModeEnabled,
                ghostMathEnabled: preferences.ghostMathEnabled,
                canUndo: tv.undoManager?.canUndo ?? false,
                canRedo: tv.undoManager?.canRedo ?? false
            )

            // Handle one-shot Find trigger
            if currentFindTrigger != lastHandledFindTriggerID {
                lastHandledFindTriggerID = currentFindTrigger
                triggerFindNavigator(in: tv)
            }

            // Handle one-shot Jump-to-Bottom trigger
            let didTriggerJumpToBottom = currentJumpTrigger != lastHandledJumpToBottomTriggerID
            if didTriggerJumpToBottom {
                lastHandledJumpToBottomTriggerID = currentJumpTrigger
            }

            // Consume explicit caret jump + scroll flag (Undo Clear, Restore Archive, Paste & Append, Share/Siri drain, Jump to Bottom, CoreSpotlight)
            let requestedRawCaret = store.requestedCursorLocation
            let shouldScrollToCaret = store.shouldScrollToRequestedCursor || didTriggerJumpToBottom
            if requestedRawCaret != nil {
                store.requestedCursorLocation = nil
            }
            if store.shouldScrollToRequestedCursor {
                store.shouldScrollToRequestedCursor = false
            }

            let needsRebuild = forceTextSync
                || currentRevision != lastAppliedRevision
                || styleFingerprint != lastAppliedStyleFingerprint

            if !needsRebuild {
                if didTriggerJumpToBottom {
                    let visLen = (tv.text as NSString).length
                    let endRange = NSRange(location: visLen, length: 0)
                    isApplyingProgrammaticUpdate = true
                    tv.selectedRange = endRange
                    isApplyingProgrammaticUpdate = false
                    lastSyncedRawCaret = projection.visibleToRawOffset(endRange.location)
                    didScrollToRequestedCursorOnLaunch = true
                    if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                        pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: nil, toBottom: true)
                    } else {
                        pendingLaunchScrollRequest = nil
                        scrollToRangeCleanly(endRange, in: tv, toBottom: true)
                        refreshOverlays(in: tv, force: true)
                    }
                } else if let targetRaw = requestedRawCaret {
                    if shouldScrollToCaret {
                        didScrollToRequestedCursorOnLaunch = true
                    }
                    if scheduleUnfoldIfRawOffsetHidden(targetRaw, shouldScroll: shouldScrollToCaret, in: tv) {
                        schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
                        return
                    }
                    let maxLen = (tv.text as NSString).length
                    let visLoc = mapRawToVisibleCaret(targetRaw, fallbackLength: maxLen)
                    let target = NSRange(location: visLoc, length: 0)
                    isApplyingProgrammaticUpdate = true
                    if tv.selectedRange != target {
                        tv.selectedRange = target
                    }
                    isApplyingProgrammaticUpdate = false
                    lastSyncedRawCaret = projection.visibleToRawOffset(visLoc)
                    if shouldScrollToCaret {
                        let toBottom = visLoc >= maxLen
                        if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                            pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: targetRaw, toBottom: toBottom)
                        } else {
                            pendingLaunchScrollRequest = nil
                            scrollToRangeCleanly(target, in: tv, toBottom: toBottom)
                        }
                    }
                    refreshOverlays(in: tv, force: false)
                }
                schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
                return
            }

            // Skip attributed rewrite during active IME marked text composition (before updating lastAppliedRevision!)
            guard tv.markedTextRange == nil else { return }

            let nextProjection = VisibleProjection.build(rawText: currentRawText, hiddenLines: hidden)
            let textChanged = tv.text != nextProjection.visibleText
            self.projection = nextProjection

            let previousRaw = lastSyncedRawText
            let previousCaret = lastSyncedRawCaret
            let isExternalRawMutation = allowExternalUndoRegistration
                && !forceTextSync
                && currentRawText != previousRaw

            lastAppliedRevision = currentRevision
            lastAppliedStyleFingerprint = styleFingerprint
            lastSyncedRawText = currentRawText

            isApplyingProgrammaticUpdate = true
            let prevSel = tv.selectedRange

            if textChanged {
                if isExternalRawMutation {
                    let targetCaret = requestedRawCaret ?? store.liveCursorUTF16
                    replaceTextUndoably(
                        in: tv,
                        newVisibleText: nextProjection.visibleText,
                        previousRawText: previousRaw,
                        previousRawCaret: previousCaret,
                        newRawText: currentRawText,
                        newRawCaret: targetCaret
                    )
                } else {
                    tv.text = nextProjection.visibleText
                }
            }

            applyAttributedStyling(to: tv)

            let maxLen = (tv.text as NSString).length
            let targetRange: NSRange
            if didTriggerJumpToBottom {
                targetRange = NSRange(location: maxLen, length: 0)
            } else if let targetRaw = requestedRawCaret {
                let visLoc = mapRawToVisibleCaret(targetRaw, fallbackLength: maxLen)
                targetRange = NSRange(location: visLoc, length: 0)
            } else {
                let clampedLoc = min(prevSel.location, maxLen)
                let clampedLen = min(prevSel.length, max(0, maxLen - clampedLoc))
                targetRange = NSRange(location: clampedLoc, length: clampedLen)
            }
            if tv.selectedRange != targetRange {
                tv.selectedRange = targetRange
            }
            lastSyncedRawCaret = projection.visibleToRawOffset(targetRange.location)
            isApplyingProgrammaticUpdate = false

            if shouldScrollToCaret && (requestedRawCaret != nil || didTriggerJumpToBottom) {
                didScrollToRequestedCursorOnLaunch = true
                if let targetRaw = requestedRawCaret,
                   !didTriggerJumpToBottom,
                   scheduleUnfoldIfRawOffsetHidden(targetRaw, shouldScroll: true, in: tv) {
                    // Deferred unfold will re-invoke applyAll with the revealed range.
                } else {
                    let toBottom = didTriggerJumpToBottom || targetRange.location >= maxLen
                    if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                        pendingLaunchScrollRequest = PendingLaunchScrollRequest(
                            rawCaret: didTriggerJumpToBottom ? nil : requestedRawCaret,
                            toBottom: toBottom
                        )
                    } else {
                        pendingLaunchScrollRequest = nil
                        scrollToRangeCleanly(targetRange, in: tv, toBottom: toBottom)
                    }
                }
            }

            accessoryBar?.applyStyle(
                palette: palette,
                markdownEnabled: preferences.markdownEnabled,
                orgModeEnabled: preferences.orgModeEnabled,
                ghostMathEnabled: preferences.ghostMathEnabled,
                canUndo: tv.undoManager?.canUndo ?? false,
                canRedo: tv.undoManager?.canRedo ?? false
            )

            refreshOverlays(in: tv, force: true)
            schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
        }

        private func schedulePendingInsertSnippetIfNeeded(
            _ snippet: (id: Int, text: String)?,
            in tv: ScratchUITextView
        ) {
            guard let snippet, snippet.id != lastHandledInsertSnippetID else { return }
            lastHandledInsertSnippetID = snippet.id
            let snippetID = snippet.id
            let snippetText = snippet.text
            // Defer state mutation off SwiftUI's updateUIView pass to avoid modifying @Observable state mid-update.
            Task { @MainActor [weak self, weak tv] in
                guard let self, let tv else { return }
                self.insertSnippetUndoablyAtCaretOrEnd(snippetText, in: tv)
                self.store.consumePendingInsertSnippet(id: snippetID)
            }
        }

        private func insertSnippetUndoablyAtCaretOrEnd(_ snippet: String, in tv: ScratchUITextView) {
            guard !snippet.isEmpty else { return }
            haptics.subtleTap()
            let maxLen = (tv.text as NSString).length
            let visRange: NSRange
            if tv.isFirstResponder, tv.selectedRange.location != NSNotFound {
                let loc = min(max(0, tv.selectedRange.location), maxLen)
                let len = min(max(0, tv.selectedRange.length), maxLen - loc)
                visRange = NSRange(location: loc, length: len)
            } else if tv.selectedTextRange != nil,
                      tv.selectedRange.location != NSNotFound,
                      tv.selectedRange.location <= maxLen {
                let loc = min(max(0, tv.selectedRange.location), maxLen)
                let len = min(max(0, tv.selectedRange.length), maxLen - loc)
                visRange = NSRange(location: loc, length: len)
            } else {
                visRange = NSRange(location: maxLen, length: 0)
            }
            let rawRange = projection.visibleToRawRange(visRange)
            let insertedLen = (snippet as NSString).length
            let targetRawCaret = rawRange.location + insertedLen
            replaceRawRangeUndoably(rawRange, with: snippet, targetRawCaret: targetRawCaret, in: tv)
            let updatedMaxLen = (tv.text as NSString).length
            let newVisLoc = mapRawToVisibleCaret(targetRawCaret, fallbackLength: updatedMaxLen)
            scrollToRangeCleanly(
                NSRange(location: newVisLoc, length: 0),
                in: tv,
                toBottom: newVisLoc >= updatedMaxLen
            )
        }

        private func scrollToRangeCleanly(
            _ range: NSRange,
            in tv: ScratchUITextView,
            toBottom: Bool,
            animated: Bool = true
        ) {
            guard tv.bounds.height > 0 else { return }
            tv.scrollRangeToVisible(range)
            if toBottom {
                Task { @MainActor [weak tv] in
                    guard let tv, tv.bounds.height > 0 else { return }
                    tv.scrollRangeToVisible(range)
                    let maxY = tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom
                    if maxY > tv.contentOffset.y {
                        tv.setContentOffset(CGPoint(x: 0, y: max(0, maxY)), animated: animated)
                    }
                }
            }
        }

        /// Replaces visible text while registering an undo/redo step on `tv.undoManager` so Shake-to-Undo and `Cmd+Z`
        /// work seamlessly across external updates (Clear Buffer, Restore Archive, Paste & Append, Import, Sync, Drag-Drop).
        private func replaceTextUndoably(
            in tv: ScratchUITextView,
            newVisibleText: String,
            previousRawText: String,
            previousRawCaret: Int,
            newRawText: String,
            newRawCaret: Int
        ) {
            tv.text = newVisibleText
            guard let undoManager = tv.undoManager else { return }
            undoManager.registerUndo(withTarget: self) { [weak tv] coordinator in
                guard let tv else { return }
                coordinator.performUndoableBufferTransition(
                    fromRaw: newRawText,
                    fromCaret: newRawCaret,
                    toRaw: previousRawText,
                    toCaret: previousRawCaret,
                    in: tv
                )
            }
        }

        private func performUndoableBufferTransition(
            fromRaw: String,
            fromCaret: Int,
            toRaw: String,
            toCaret: Int,
            in tv: ScratchUITextView
        ) {
            lastSyncedRawText = toRaw
            lastSyncedRawCaret = toCaret
            store.requestedCursorLocation = toCaret
            store.shouldScrollToRequestedCursor = true
            store.updateBufferText(toRaw, preferences: preferences)
            applyAll(to: tv, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)

            tv.undoManager?.registerUndo(withTarget: self) { [weak tv] coordinator in
                guard let tv else { return }
                coordinator.performUndoableBufferTransition(
                    fromRaw: toRaw,
                    fromCaret: toCaret,
                    toRaw: fromRaw,
                    toCaret: fromCaret,
                    in: tv
                )
            }
        }

        // MARK: - Attributed Styling (All 32 Wave 1 SpanKinds + Tappable Links/Attachments/Phones/Addresses)

        private static let attachmentURLScheme = "scratchbuf-attachment"

        private static func extractValidatedAttachmentFilename(from raw: String) -> String? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            var candidate = trimmed
            if candidate.hasPrefix("file:") {
                candidate = String(candidate.dropFirst(5))
            }
            if candidate.hasPrefix("./") {
                candidate = String(candidate.dropFirst(2))
            }
            guard candidate.hasPrefix("attachments/") else { return nil }
            let filename = String(candidate.dropFirst("attachments/".count))
            guard ScratchbufDocumentIO.isValidAttachmentFilename(filename) else { return nil }
            return filename
        }

        private static func attachmentFilename(from url: URL) -> String? {
            guard url.scheme?.lowercased() == attachmentURLScheme else { return nil }
            let filename = url.lastPathComponent
            guard ScratchbufDocumentIO.isValidAttachmentFilename(filename) else { return nil }
            return filename
        }

        private static func normalizedURL(from raw: String) -> URL? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let filename = extractValidatedAttachmentFilename(from: trimmed) {
                return URL(string: "\(attachmentURLScheme):///attachments/\(filename)")
            }
            // Reject invalid/traversal `file:` references instead of turning them into broken `file:` links.
            if trimmed.lowercased().hasPrefix("file:") {
                return nil
            }
            if let url = URL(string: trimmed), url.scheme != nil {
                return url
            }
            if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
               let url = URL(string: encoded), url.scheme != nil {
                return url
            }
            if trimmed.lowercased().hasPrefix("www.") {
                return URL(string: "https://\(trimmed)")
            }
            return nil
        }

        private func applyAttributedStyling(to tv: ScratchUITextView) {
            let storage = tv.textStorage
            let fullRange = NSRange(location: 0, length: storage.length)
            let baseSize = CGFloat(preferences.fontSize)
            let baseFont = preferences.fontChoice.uiFont(size: baseSize)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = ScratchbufPalette.defaultLineSpacingPoints

            let typingAttrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: palette.uiFgPrimary,
                .paragraphStyle: paragraph,
            ]
            tv.typingAttributes = typingAttrs
            guard fullRange.length > 0 else {
                lastDetectorScannedRange = NSRange(location: 0, length: 0)
                return
            }

            // Pre-compute scaled fonts once per pass instead of inside the span loop
            let h1Font = preferences.fontChoice.uiFont(size: baseSize * 1.24, weight: .bold)
            let h2Font = preferences.fontChoice.uiFont(size: baseSize * 1.13, weight: .semibold)
            let h3Font = preferences.fontChoice.uiFont(size: baseSize * 1.05, weight: .semibold)
            let boldFont = preferences.fontChoice.uiFont(size: baseSize, weight: .bold)
            let italicFont = preferences.fontChoice.uiFont(size: baseSize, italic: true)
            let codeFont = preferences.fontChoice.codeUIFont(size: baseSize * 0.94)
            let todoFont = preferences.fontChoice.uiFont(size: baseSize * 0.92, weight: .bold)
            let priorityFont = preferences.fontChoice.uiFont(size: baseSize * 0.95, weight: .bold)
            let tagFont = preferences.fontChoice.codeUIFont(size: baseSize * 0.88)
            let timestampFont = preferences.fontChoice.codeUIFont(size: baseSize * 0.92)
            let progressFont = preferences.fontChoice.codeUIFont(size: baseSize * 0.90)
            let ruleColor = palette.isHighContrast ? palette.uiFgSyntaxDim : palette.uiAccent.withAlphaComponent(0.55)
            let timestampColor = palette.isHighContrast ? palette.uiAccent : palette.uiAccent.withAlphaComponent(0.88)

            let storageNS = storage.string as NSString
            var protectedLinkRanges: [NSRange] = []

            storage.beginEditing()
            storage.setAttributes(typingAttrs, range: fullRange)

            for span in store.analysis.spans {
                guard let visStart = projection.rawToVisible(span.utf16Start, isEndBound: false) else { continue }
                guard let visEnd = projection.rawToVisible(span.utf16Start + span.utf16Len, isEndBound: true) else { continue }
                let visLen = visEnd - visStart
                guard visStart >= 0, visLen > 0, visStart + visLen <= storage.length else { continue }
                let r = NSRange(location: visStart, length: visLen)

                switch span.kind {
                // Markdown
                case .mdHeading1, .orgHeading1:
                    storage.addAttributes([
                        .font: h1Font,
                        .foregroundColor: palette.uiAccent,
                    ], range: r)
                case .mdHeading2, .orgHeading2:
                    storage.addAttributes([
                        .font: h2Font,
                        .foregroundColor: palette.uiAccent,
                    ], range: r)
                case .mdHeading3, .orgHeading3:
                    storage.addAttributes([
                        .font: h3Font,
                        .foregroundColor: palette.uiFgPrimary,
                    ], range: r)
                case .mdBold, .orgBold:
                    storage.addAttribute(.font, value: boldFont, range: r)
                case .mdItalic, .orgItalic:
                    storage.addAttribute(.font, value: italicFont, range: r)
                case .mdStrike, .orgStrike:
                    storage.addAttributes([
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .foregroundColor: palette.uiFgSecondary,
                    ], range: r)
                case .mdCodeInline, .mdCodeBlock, .orgCode, .orgBlock:
                    storage.addAttributes([
                        .font: codeFont,
                        .foregroundColor: palette.uiCodeInk,
                        .backgroundColor: palette.uiBgCodePill,
                    ], range: r)
                    protectedLinkRanges.append(r)
                case .mdQuote:
                    storage.addAttribute(.foregroundColor, value: palette.uiFgSecondary, range: r)
                case .mdLink, .orgLink:
                    let rawTarget = span.targetURL ?? storageNS.substring(with: r)
                    var linkAttrs: [NSAttributedString.Key: Any] = [
                        .foregroundColor: palette.uiLink,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ]
                    if let url = Self.normalizedURL(from: rawTarget) {
                        linkAttrs[.link] = url
                    }
                    storage.addAttributes(linkAttrs, range: r)
                    protectedLinkRanges.append(r)
                case .mdRule:
                    storage.addAttribute(.foregroundColor, value: ruleColor, range: r)
                case .mdBullet:
                    storage.addAttribute(.foregroundColor, value: palette.uiFgSyntaxDim, range: r)
                case .mdCheckboxOpen:
                    storage.addAttributes([
                        .font: boldFont,
                        .foregroundColor: palette.uiAccent,
                    ], range: r)
                case .mdCheckboxDone:
                    storage.addAttributes([
                        .font: boldFont,
                        .foregroundColor: palette.uiCheckboxDone,
                    ], range: r)
                case .mdDimSyntax, .orgDimSyntax:
                    storage.addAttribute(.foregroundColor, value: palette.uiFgSyntaxDim, range: r)
                    protectedLinkRanges.append(r)

                // Org-Mode
                case .orgTodo:
                    storage.addAttributes([
                        .font: todoFont,
                        .foregroundColor: palette.uiOrgTodoFG,
                        .backgroundColor: palette.uiOrgTodoBG,
                    ], range: r)
                case .orgDone:
                    storage.addAttributes([
                        .font: todoFont,
                        .foregroundColor: palette.uiOrgDoneFG,
                        .backgroundColor: palette.uiOrgDoneBG,
                    ], range: r)
                case .orgPriority:
                    storage.addAttributes([
                        .font: priorityFont,
                        .foregroundColor: palette.uiAccent,
                    ], range: r)
                case .orgTag:
                    storage.addAttributes([
                        .font: tagFont,
                        .foregroundColor: palette.uiFgSecondary,
                    ], range: r)
                case .orgTimestamp:
                    storage.addAttributes([
                        .font: timestampFont,
                        .foregroundColor: timestampColor,
                    ], range: r)
                    protectedLinkRanges.append(r)
                case .orgProgress:
                    storage.addAttributes([
                        .font: progressFont,
                        .foregroundColor: palette.uiCheckboxDone,
                    ], range: r)

                // Math
                case .mathAssignment:
                    storage.addAttribute(.foregroundColor, value: palette.uiGhostFG, range: r)

                case .unknown:
                    break
                }
            }

            // Detect phone numbers & addresses (plus bare URLs in Plain Text mode) scoped cleanly to the visible window
            lastProtectedLinkRanges = protectedLinkRanges
            let scanRange = detectorWindowRange(in: tv, storageLength: storage.length)
            applyDataDetectorLinks(to: storage, storageNS: storageNS, scanRange: scanRange, protectedRanges: protectedLinkRanges)
            lastDetectorScannedRange = scanRange

            storage.endEditing()
        }

        private func detectorWindowRange(in tv: ScratchUITextView, storageLength: Int) -> NSRange {
            guard storageLength > 0 else { return NSRange(location: 0, length: 0) }
            let maxWindow = 16_384
            if storageLength <= maxWindow {
                return NSRange(location: 0, length: storageLength)
            }
            let visRange = visibleUTF16Range(in: tv, padding: 2_048)
            if visRange.length == 0 {
                return NSRange(location: 0, length: min(storageLength, 8_192))
            }
            let clampedLen = min(visRange.length, maxWindow)
            let clampedLoc = min(max(0, visRange.location), max(0, storageLength - clampedLen))
            return NSRange(location: clampedLoc, length: clampedLen)
        }

        private func applyDataDetectorLinks(
            to storage: NSTextStorage,
            storageNS: NSString,
            scanRange: NSRange,
            protectedRanges: [NSRange]
        ) {
            guard scanRange.length > 0, scanRange.location + scanRange.length <= storage.length else { return }
            let isPlainMode = !preferences.markdownEnabled && !preferences.orgModeEnabled

            var effectiveProtected = protectedRanges
            // Belt-and-suspenders bare `attachments/<name>` detection in Plain Text mode (also protects timestamp filenames from NSDataDetector).
            if isPlainMode {
                let extraProtected = applyBareAttachmentLinksIfNeeded(
                    to: storage,
                    storageNS: storageNS,
                    scanRange: scanRange,
                    protectedRanges: effectiveProtected
                )
                if !extraProtected.isEmpty {
                    effectiveProtected.append(contentsOf: extraProtected)
                }
            }

            guard let detector = isPlainMode ? Self.plainTextDetector : Self.phoneAndAddressDetector else { return }

            let matches = detector.matches(in: storage.string, options: [], range: scanRange)
            guard !matches.isEmpty else { return }

            for match in matches {
                let r = match.range
                guard r.length > 0, r.location + r.length <= storage.length else { continue }
                if effectiveProtected.contains(where: { NSIntersectionRange($0, r).length > 0 }) { continue }
                if storage.attribute(.link, at: r.location, effectiveRange: nil) != nil { continue }

                var resolvedURL: URL?
                switch match.resultType {
                case .link:
                    resolvedURL = match.url
                case .phoneNumber:
                    let matchedText = storageNS.substring(with: r)
                    // Guard against ISO dates (YYYY-MM-DD) or math expressions ending with '='
                    if Self.looksLikeISODate(matchedText) { continue }
                    let lineRange = Self.strictLFLineRange(in: storageNS, at: r.location)
                    let lineStr = storageNS.substring(with: lineRange)
                    if lineStr.contains("=") { continue }
                    let digitsAndPlus = (match.phoneNumber ?? matchedText).filter { $0.isNumber || $0 == "+" }
                    let digitCount = digitsAndPlus.filter(\.isNumber).count
                    guard digitCount >= 7 else { continue }
                    resolvedURL = URL(string: "tel:\(digitsAndPlus)")
                case .address:
                    let matchedText = storageNS.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !matchedText.isEmpty else { continue }
                    var comps = URLComponents(string: "http://maps.apple.com/")
                    comps?.queryItems = [URLQueryItem(name: "q", value: matchedText)]
                    resolvedURL = comps?.url
                default:
                    continue
                }

                if let url = resolvedURL {
                    storage.addAttributes([
                        .link: url,
                        .foregroundColor: palette.uiLink,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: r)
                }
            }
        }

        private func applyBareAttachmentLinksIfNeeded(
            to storage: NSTextStorage,
            storageNS: NSString,
            scanRange: NSRange,
            protectedRanges: [NSRange]
        ) -> [NSRange] {
            var added: [NSRange] = []
            var cursor = scanRange.location
            let scanEnd = scanRange.location + scanRange.length
            let prefix = "attachments/"
            let prefixLen = 12

            while cursor + prefixLen < scanEnd {
                let searchRange = NSRange(location: cursor, length: scanEnd - cursor)
                let found = storageNS.range(of: prefix, options: .literal, range: searchRange)
                if found.location == NSNotFound { break }

                let prefixStart = found.location
                let nameStart = prefixStart + prefixLen

                // Verify valid left boundary (start of text, whitespace, or delimiter).
                if prefixStart > 0 {
                    let prev = storageNS.character(at: prefixStart - 1)
                    let isBoundary = prev == 0x20 || prev == 0x09 || prev == 0x0A || prev == 0x0D
                        || prev == 0x28 || prev == 0x5B || prev == 0x3C || prev == 0x22 || prev == 0x27 || prev == 0x3A
                    if !isBoundary {
                        cursor = nameStart
                        continue
                    }
                }

                var nameEnd = nameStart
                while nameEnd < scanEnd {
                    let ch = storageNS.character(at: nameEnd)
                    let isAllowed = (ch >= 0x41 && ch <= 0x5A)
                        || (ch >= 0x61 && ch <= 0x7A)
                        || (ch >= 0x30 && ch <= 0x39)
                        || ch == 0x2E || ch == 0x5F || ch == 0x2D
                    if !isAllowed { break }
                    nameEnd += 1
                }

                // Reject nested paths like `attachments/sub/file.png`.
                if nameEnd < scanEnd && storageNS.character(at: nameEnd) == 0x2F {
                    cursor = nameEnd + 1
                    continue
                }

                // Trim trailing sentence dot.
                var trimmedEnd = nameEnd
                while trimmedEnd > nameStart && storageNS.character(at: trimmedEnd - 1) == 0x2E {
                    trimmedEnd -= 1
                }

                if trimmedEnd > nameStart {
                    let fullRange = NSRange(location: prefixStart, length: trimmedEnd - prefixStart)
                    let filename = storageNS.substring(with: NSRange(location: nameStart, length: trimmedEnd - nameStart))
                    if ScratchbufDocumentIO.isValidAttachmentFilename(filename),
                       !protectedRanges.contains(where: { NSIntersectionRange($0, fullRange).length > 0 }),
                       storage.attribute(.link, at: fullRange.location, effectiveRange: nil) == nil,
                       let url = URL(string: "\(Self.attachmentURLScheme):///attachments/\(filename)") {
                        storage.addAttributes([
                            .link: url,
                            .foregroundColor: palette.uiLink,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: fullRange)
                        added.append(fullRange)
                    }
                }

                cursor = max(nameEnd, nameStart)
            }
            return added
        }

        private static func looksLikeISODate(_ s: String) -> Bool {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            let bytes = Array(trimmed.utf8)
            guard bytes.count == 10 else { return false }
            let isDigit: (UInt8) -> Bool = { $0 >= 48 && $0 <= 57 }
            return isDigit(bytes[0]) && isDigit(bytes[1]) && isDigit(bytes[2]) && isDigit(bytes[3])
                && bytes[4] == 45
                && isDigit(bytes[5]) && isDigit(bytes[6])
                && bytes[7] == 45
                && isDigit(bytes[8]) && isDigit(bytes[9])
        }

        private func ensureDataDetectorCoverageForViewport(in tv: ScratchUITextView) {
            let storage = tv.textStorage
            guard storage.length > 16_384, tv.markedTextRange == nil else { return }
            let visRange = visibleUTF16Range(in: tv, padding: 512)
            guard visRange.length > 0 else { return }
            let coveredStart = lastDetectorScannedRange.location
            let coveredEnd = lastDetectorScannedRange.location + lastDetectorScannedRange.length
            let visEnd = visRange.location + visRange.length
            guard visRange.location < coveredStart || visEnd > coveredEnd else { return }

            let nextWindow = detectorWindowRange(in: tv, storageLength: storage.length)
            storage.beginEditing()
            applyDataDetectorLinks(
                to: storage,
                storageNS: storage.string as NSString,
                scanRange: nextWindow,
                protectedRanges: lastProtectedLinkRanges
            )
            storage.endEditing()
            lastDetectorScannedRange = nextWindow
        }

        // MARK: - Pooled, Viewport-Culled Ghost Math Pills & Org Fold Gutter Overlays

        private func acquireGhostButton(for key: GhostKey, in tv: ScratchUITextView) -> (button: GhostPillButton, wasActive: Bool) {
            if let existing = activeGhostButtons.removeValue(forKey: key) {
                existing.isHidden = false
                return (existing, true)
            }
            if let pooled = ghostPool.popLast() {
                pooled.isHidden = false
                pooled.alpha = 1
                if pooled.superview !== tv {
                    tv.addSubview(pooled)
                }
                return (pooled, false)
            }
            let btn = GhostPillButton(type: .system)
            btn.showsMenuAsPrimaryAction = false
            btn.addTarget(self, action: #selector(handleGhostPillTap(_:)), for: .touchUpInside)
            tv.addSubview(btn)
            return (btn, false)
        }

        private func recycleGhostButtons(_ leftover: [GhostKey: GhostPillButton]) {
            for (_, btn) in leftover {
                btn.isHidden = true
                btn.ghostDTO = nil
                btn.menu = nil
                if ghostPool.count < maxPoolSize {
                    ghostPool.append(btn)
                } else {
                    btn.removeFromSuperview()
                }
            }
        }

        private func acquireOrgButton(
            for line: Int,
            active: inout [Int: ExpandedHitButton],
            pool: inout [ExpandedHitButton],
            in tv: ScratchUITextView
        ) -> ExpandedHitButton {
            if let existing = active.removeValue(forKey: line) {
                existing.isHidden = false
                return existing
            }
            if let pooled = pool.popLast() {
                pooled.isHidden = false
                if pooled.superview !== tv {
                    tv.addSubview(pooled)
                }
                return pooled
            }
            let btn = ExpandedHitButton(type: .system)
            btn.addTarget(self, action: #selector(handleOrgFoldButtonTap(_:)), for: .touchUpInside)
            tv.addSubview(btn)
            return btn
        }

        private func recycleOrgButtons(_ leftover: [Int: ExpandedHitButton], pool: inout [ExpandedHitButton]) {
            for (_, btn) in leftover {
                btn.isHidden = true
                btn.headingDTO = nil
                if pool.count < maxPoolSize {
                    pool.append(btn)
                } else {
                    btn.removeFromSuperview()
                }
            }
        }

        @objc private func handleGhostPillTap(_ sender: UIButton) {
            guard let pill = sender as? GhostPillButton,
                  let ghost = pill.ghostDTO,
                  let tv = textView else { return }
            commitGhost(ghost, appendNewline: false, in: tv)
        }

        @objc private func handleOrgFoldButtonTap(_ sender: UIButton) {
            guard let btn = sender as? ExpandedHitButton,
                  let heading = btn.headingDTO else { return }
            haptics.foldCycle()
            store.cycleOrgFold(for: heading, preferences: preferences)
            let nextVis = store.foldVisibility(for: heading)
            UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
        }

        private func makeGhostContextMenu(for ghost: ScratchbufMathGhostDTO) -> UIMenu {
            let commitAction = UIAction(
                title: "Commit Result",
                image: UIImage(systemName: "checkmark.circle")
            ) { [weak self] _ in
                guard let self, let tv = self.textView else { return }
                self.commitGhost(ghost, appendNewline: false, in: tv)
            }
            let copyAction = UIAction(
                title: "Copy Result",
                image: UIImage(systemName: "doc.on.doc")
            ) { [weak self] _ in
                guard let self else { return }
                self.haptics.subtleTap()
                UIPasteboard.general.string = ghost.formattedResult
                self.store.showToast("Copied \(ghost.formattedResult)")
            }
            let dismissAction = UIAction(
                title: "Dismiss",
                image: UIImage(systemName: "xmark.circle"),
                attributes: .destructive
            ) { [weak self] _ in
                guard let self, let tv = self.textView else { return }
                self.haptics.subtleTap()
                self.dismissGhost(ghost, in: tv)
            }
            return UIMenu(title: ghost.displayBadgeText, children: [commitAction, copyAction, dismissAction])
        }

        private func currentGhostCaretLine(in tv: ScratchUITextView) -> Int? {
            guard preferences.ghostMathEnabled, !store.analysis.ghosts.isEmpty else { return nil }
            let caretVis = tv.selectedRange.location
            let rawCaret = projection.visibleToRawOffset(caretVis)
            for ghost in store.analysis.ghosts where !isGhostDismissed(ghost) {
                if rawCaret >= ghost.utf16Offset && rawCaret <= ghost.utf16Offset + ghost.utf16ReplaceLen {
                    return ghost.line
                }
            }
            return nil
        }

        func refreshOverlays(in tv: ScratchUITextView, force: Bool = false) {
            guard tv.bounds.width > 0 else { return }

            let visRange = visibleUTF16Range(in: tv, padding: 256)
            let ghostCaretLine = currentGhostCaretLine(in: tv)
            let candidateState = AppliedStyleState(
                bufferRevision: store.bufferRevision,
                styleFingerprint: lastAppliedStyleFingerprint,
                visibleRange: visRange
            )

            if !force
                && lastOverlayState == candidateState
                && lastOverlayGhostCaretLine == ghostCaretLine
                && abs(tv.contentOffset.y - lastOverlayOffsetY) < 40 {
                return
            }

            lastOverlayState = candidateState
            lastOverlayGhostCaretLine = ghostCaretLine
            lastOverlayOffsetY = tv.contentOffset.y

            let visRangeStart = visRange.location
            let visRangeEnd = visRange.location + visRange.length
            let visibleBounds = tv.bounds.insetBy(dx: 0, dy: -220)
            let caretVis = tv.selectedRange.location
            let isWide = tv.bounds.width > 808
            let maxRight = isWide ? (tv.bounds.width - 12) : (tv.bounds.width - tv.textContainerInset.right - 4)
            let minLeft = tv.textContainerInset.left
            let allowMotion = !UIAccessibility.isReduceMotionEnabled

            var nextActiveGhosts: [GhostKey: GhostPillButton] = [:]
            var currentGhostLines = Set<Int>()

            // 1. Render Amber Inline '=' Ghost Math Pills (Viewport UTF-16 Culled BEFORE TextKit 2 geometry queries)
            if preferences.ghostMathEnabled && !store.analysis.ghosts.isEmpty {
                let rawGhostFont = UIFont.monospacedDigitSystemFont(ofSize: CGFloat(preferences.fontSize) * 0.92, weight: .semibold)
                let ghostFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: rawGhostFont)
                let paletteKey = "\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)|\(preferences.fontSize)"

                for ghost in store.analysis.ghosts {
                    if isGhostDismissed(ghost) { continue }
                    currentGhostLines.insert(ghost.line)
                    guard let visOffset = projection.rawToVisible(ghost.utf16Offset, isEndBound: true) else { continue }

                    // Cull strictly by visible UTF-16 range BEFORE touching tv.position / tv.caretRect!
                    guard visOffset >= visRangeStart && visOffset <= visRangeEnd else { continue }
                    guard let pos = tv.position(from: tv.beginningOfDocument, offset: visOffset) else { continue }

                    let caretRect = tv.caretRect(for: pos)
                    guard caretRect.origin.x.isFinite && caretRect.origin.y.isFinite else { continue }
                    guard caretRect.maxY >= visibleBounds.minY && caretRect.minY <= visibleBounds.maxY else { continue }

                    let caretAfterEq = (caretVis >= visOffset && caretVis <= visOffset + ghost.utf16ReplaceLen)
                    let labelText = caretAfterEq ? "\(ghost.displayBadgeText) ↵" : ghost.displayBadgeText
                    let key = GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset)
                    let (pill, wasActive) = acquireGhostButton(for: key, in: tv)

                    let inlineX = caretRect.maxX + 6
                    let baseSig = "\(labelText)|\(paletteKey)"

                    if pill.lastStyleSignature != baseSig || pill.ghostDTO != ghost {
                        var cfg = UIButton.Configuration.plain()
                        cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 7, bottom: 2, trailing: 7)
                        cfg.background.cornerRadius = 6
                        cfg.background.backgroundColor = palette.uiGhostBG
                        cfg.background.strokeColor = palette.uiGhostBorder
                        cfg.background.strokeWidth = 0.75
                        cfg.baseForegroundColor = palette.uiGhostFG
                        var attrTitle = AttributedString(labelText)
                        attrTitle.uiKit.font = ghostFont
                        cfg.attributedTitle = attrTitle
                        pill.configuration = cfg
                        pill.accessibilityLabel = "Math result \(ghost.displayBadgeText), tap to stamp into text, long press for options"
                        pill.menu = makeGhostContextMenu(for: ghost)
                        pill.ghostDTO = ghost
                        pill.lastStyleSignature = baseSig
                        pill.isPlacedBelowLine = false
                    }

                    let fitted = pill.sizeThatFits(CGSize(width: max(60, maxRight - minLeft), height: 40))
                    let pillW = min(fitted.width, max(60, maxRight - minLeft))
                    let pillH = max(24, fitted.height)

                    let needsBelow = inlineX + pillW > maxRight
                    if needsBelow != pill.isPlacedBelowLine, var updatedCfg = pill.configuration {
                        updatedCfg.background.backgroundColor = needsBelow ? palette.uiBgElevated : palette.uiGhostBG
                        pill.configuration = updatedCfg
                        pill.isPlacedBelowLine = needsBelow
                    }

                    let frame: CGRect
                    if !needsBelow {
                        frame = CGRect(x: floor(inlineX), y: floor(caretRect.midY - pillH / 2), width: ceil(pillW), height: ceil(pillH))
                    } else {
                        let belowX = max(minLeft, maxRight - pillW)
                        let belowY = caretRect.maxY + 2
                        frame = CGRect(x: floor(belowX), y: floor(belowY), width: ceil(pillW), height: ceil(pillH))
                    }

                    if pill.frame != frame {
                        pill.frame = frame
                    }

                    if allowMotion && !wasActive && !previousGhostLines.contains(ghost.line) {
                        pill.alpha = 0
                        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                            pill.alpha = 1
                        }
                    } else if pill.alpha < 1 {
                        pill.alpha = 1
                    }

                    nextActiveGhosts[key] = pill
                }
            }
            recycleGhostButtons(activeGhostButtons)
            activeGhostButtons = nextActiveGhosts
            previousGhostLines = currentGhostLines

            // 2. Render Org-Mode Fold Gutter Buttons & Folded Summary Badges (Viewport UTF-16 Culled + Pooled)
            var nextActiveGutters: [Int: ExpandedHitButton] = [:]
            var nextActiveSummaries: [Int: ExpandedHitButton] = [:]

            if preferences.orgModeEnabled && !store.analysis.orgHeadings.isEmpty {
                let gutterCenterX = max(22, tv.textContainerInset.left - 22)
                let summaryFont = UIFontMetrics(forTextStyle: .caption2).scaledFont(
                    for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                    maximumPointSize: 16
                )
                let themeKey = "\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)"

                for heading in store.analysis.orgHeadings where heading.subtreeUtf16Len > 0 {
                    guard let visLineStart = projection.rawToVisible(heading.lineUtf16Start, isEndBound: false) else { continue }

                    // Cull strictly by visible UTF-16 range BEFORE touching tv.position / tv.caretRect!
                    guard visLineStart >= visRangeStart && visLineStart <= visRangeEnd else { continue }
                    guard let startPos = tv.position(from: tv.beginningOfDocument, offset: visLineStart) else { continue }

                    let lineRect = tv.caretRect(for: startPos)
                    guard lineRect.origin.y.isFinite else { continue }
                    guard lineRect.maxY >= visibleBounds.minY && lineRect.minY <= visibleBounds.maxY else { continue }

                    let vis = store.foldVisibility(for: heading)
                    let symName = switch vis {
                    case .folded: "chevron.right"
                    case .children: "chevron.down.circle"
                    case .expanded: "chevron.down"
                    }

                    let gutterBtn = acquireOrgButton(for: heading.line, active: &activeGutterButtons, pool: &gutterPool, in: tv)
                    gutterBtn.headingDTO = heading
                    let gutterSig = "\(symName)|\(vis.rawValue)|\(themeKey)"
                    if gutterBtn.lastStyleSignature != gutterSig {
                        gutterBtn.setImage(
                            UIImage(systemName: symName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                            for: .normal
                        )
                        gutterBtn.tintColor = vis == .folded ? palette.uiAccent : palette.uiFgSyntaxDim
                        gutterBtn.accessibilityLabel = "Org heading fold control, currently \(vis.rawValue)"
                        gutterBtn.accessibilityHint = "Cycles folded, children, and expanded"
                        gutterBtn.lastStyleSignature = gutterSig
                    }
                    let gutterFrame = CGRect(x: floor(gutterCenterX - 22), y: floor(lineRect.midY - 22), width: 44, height: 44)
                    if gutterBtn.frame != gutterFrame {
                        gutterBtn.frame = gutterFrame
                    }
                    nextActiveGutters[heading.line] = gutterBtn

                    if vis != .expanded,
                       let summary = heading.foldedSummary,
                       let visEnd = projection.rawToVisible(heading.lineUtf16Start + heading.lineUtf16Len, isEndBound: true),
                       let endPos = tv.position(from: tv.beginningOfDocument, offset: visEnd) {
                        let endRect = tv.caretRect(for: endPos)
                        let badge = acquireOrgButton(for: heading.line, active: &activeSummaryButtons, pool: &summaryPool, in: tv)
                        badge.headingDTO = heading
                        let badgeSig = "\(summary)|\(themeKey)"
                        if badge.lastStyleSignature != badgeSig {
                            var cfg = UIButton.Configuration.plain()
                            cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
                            cfg.background.cornerRadius = 5
                            cfg.background.backgroundColor = palette.uiBgElevated
                            cfg.background.strokeColor = UIColor(palette.borderSubtle)
                            cfg.background.strokeWidth = 0.5
                            cfg.baseForegroundColor = palette.uiFgSecondary
                            var attr = AttributedString("(\(summary)) …")
                            attr.uiKit.font = summaryFont
                            cfg.attributedTitle = attr
                            badge.configuration = cfg
                            badge.accessibilityLabel = "Expand \(summary)"
                            badge.lastStyleSignature = badgeSig
                        }

                        let availW = max(72, maxRight - minLeft)
                        let sz = badge.sizeThatFits(CGSize(width: min(190, availW), height: 34))
                        let inlineX = endRect.maxX + 8
                        let badgeFrame: CGRect
                        if inlineX + sz.width <= maxRight {
                            badgeFrame = CGRect(x: floor(inlineX), y: floor(endRect.midY - sz.height / 2), width: ceil(sz.width), height: ceil(sz.height))
                        } else {
                            let bx = max(minLeft, maxRight - sz.width)
                            badgeFrame = CGRect(x: floor(bx), y: floor(endRect.maxY + 2), width: ceil(sz.width), height: ceil(sz.height))
                        }
                        if badge.frame != badgeFrame {
                            badge.frame = badgeFrame
                        }
                        nextActiveSummaries[heading.line] = badge
                    }
                }
            }
            recycleOrgButtons(activeGutterButtons, pool: &gutterPool)
            recycleOrgButtons(activeSummaryButtons, pool: &summaryPool)
            activeGutterButtons = nextActiveGutters
            activeSummaryButtons = nextActiveSummaries

            updateAccessibilityCustomActions(in: tv)
        }

        private func updateAccessibilityCustomActions(in tv: ScratchUITextView) {
            var actions: [UIAccessibilityCustomAction] = []
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            lastAccessibilityCaretLine = Self.strictLFLineIndex(in: ns, at: rawCaret)

            if preferences.ghostMathEnabled {
                for ghost in store.analysis.ghosts.prefix(6) where !isGhostDismissed(ghost) {
                    let name = ghost.isApproximate
                        ? "Insert approximate result: \(ghost.formattedResult)"
                        : "Insert math result: \(ghost.formattedResult)"
                    actions.append(UIAccessibilityCustomAction(name: name) { [weak self, weak tv] _ in
                        guard let self, let tv else { return false }
                        self.commitGhost(ghost, appendNewline: false, in: tv)
                        return true
                    })
                }
            }

            if preferences.orgModeEnabled,
               let heading = store.analysis.orgHeadings.last(where: { $0.lineUtf16Start <= rawCaret && $0.subtreeUtf16Len > 0 }) {
                let vis = store.foldVisibility(for: heading)
                actions.append(UIAccessibilityCustomAction(name: "Cycle Org heading fold (currently \(vis.rawValue))") { [weak self] _ in
                    guard let self else { return false }
                    self.haptics.foldCycle()
                    self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                    let nextVis = self.store.foldVisibility(for: heading)
                    UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
                    return true
                })
            }

            let lineRange = Self.strictLFLineRange(in: ns, at: min(rawCaret, ns.length))
            if let box = store.analysis.checkboxes.first(where: {
                $0.utf16Start >= lineRange.location && $0.utf16Start < lineRange.location + lineRange.length
            }) {
                let label = box.source == .orgTodo ? "Cycle Org task state on current line" : "Toggle checkbox on current line"
                actions.append(UIAccessibilityCustomAction(name: label) { [weak self, weak tv] _ in
                    guard let self, let tv else { return false }
                    self.haptics.subtleTap()
                    if box.source == .orgTodo {
                        self.cycleOrgTodoOnCurrentLine(in: tv)
                    } else {
                        self.toggleCheckboxPreservingUndo(box, in: tv)
                    }
                    return true
                })
            }

            // Attachment preview actions for VoiceOver (current line prioritized, then buffer links, capped at 6)
            var seenAttachments = Set<String>()
            var orderedAttachments: [String] = []
            let currentLineStr = ns.substring(with: lineRange)
            for name in ScratchbufDocumentIO.extractReferencedAttachmentFilenames(from: [currentLineStr]).sorted() {
                if seenAttachments.insert(name).inserted {
                    orderedAttachments.append(name)
                }
            }
            for span in store.analysis.spans where span.kind == .mdLink || span.kind == .orgLink {
                if orderedAttachments.count >= 6 { break }
                let rawTarget: String
                if let target = span.targetURL {
                    rawTarget = target
                } else if span.utf16Start >= 0, span.utf16Start + span.utf16Len <= ns.length {
                    rawTarget = ns.substring(with: NSRange(location: span.utf16Start, length: span.utf16Len))
                } else {
                    continue
                }
                if let filename = Self.extractValidatedAttachmentFilename(from: rawTarget),
                   seenAttachments.insert(filename).inserted {
                    orderedAttachments.append(filename)
                }
            }
            if orderedAttachments.count < 6 {
                for name in ScratchbufDocumentIO.extractReferencedAttachmentFilenames(from: [store.bufferText]).sorted() {
                    if orderedAttachments.count >= 6 { break }
                    if seenAttachments.insert(name).inserted {
                        orderedAttachments.append(name)
                    }
                }
            }
            for filename in orderedAttachments.prefix(6) {
                actions.append(UIAccessibilityCustomAction(name: "Preview attachment \(filename)") { [weak self] _ in
                    guard let self else { return false }
                    self.haptics.subtleTap()
                    self.store.openAttachmentPreview(filename: filename)
                    return true
                })
            }

            tv.accessibilityCustomActions = actions.isEmpty ? nil : actions
        }

        // MARK: - UITextViewDelegate (Links, Return Auto-Continue, Tab Indent/Fold & Auto-Unfold Safety)

        public func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content {
                if let filename = Self.attachmentFilename(from: url) {
                    return UIAction(title: "Preview") { [weak self] _ in
                        guard let self else { return }
                        self.haptics.subtleTap()
                        self.store.openAttachmentPreview(filename: filename)
                    }
                }
                return UIAction(title: "Open") { _ in
                    UIApplication.shared.open(url)
                }
            }
            return defaultAction
        }

        public func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }
            if let filename = Self.attachmentFilename(from: url) {
                let previewAction = UIAction(
                    title: "Preview",
                    image: UIImage(systemName: "eye")
                ) { [weak self] _ in
                    guard let self else { return }
                    self.haptics.subtleTap()
                    self.store.openAttachmentPreview(filename: filename)
                }
                let shareAction = UIAction(
                    title: "Share / Save…",
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { [weak self] _ in
                    guard let self else { return }
                    self.haptics.subtleTap()
                    self.store.prepareAttachmentShare(filename: filename)
                }
                let copyLinkAction = UIAction(
                    title: "Copy Link",
                    image: UIImage(systemName: "doc.on.doc")
                ) { [weak self] _ in
                    guard let self else { return }
                    self.haptics.subtleTap()
                    UIPasteboard.general.string = "attachments/\(filename)"
                    self.store.showToast("Copied link")
                }
                let deleteAction = UIAction(
                    title: "Delete File…",
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { [weak self] _ in
                    guard let self else { return }
                    self.haptics.subtleTap()
                    self.store.requestDeleteAttachment(filename: filename)
                }
                return UITextItem.MenuConfiguration(
                    menu: UIMenu(
                        title: filename,
                        children: [previewAction, shareAction, copyLinkAction, deleteAction]
                    )
                )
            }

            let scheme = url.scheme?.lowercased() ?? ""
            let isPhone = scheme == "tel"
            let isMaps = url.host?.lowercased().contains("maps.apple.com") == true
            let openTitle = isPhone ? "Call" : (isMaps ? "Open in Maps" : "Open Link")
            let openIcon = isPhone ? "phone" : (isMaps ? "map" : "safari")
            let copyTitle = isPhone ? "Copy Number" : (isMaps ? "Copy Address" : "Copy Link")
            let copyValue: String
            if isPhone {
                copyValue = url.absoluteString.replacingOccurrences(of: "tel:", with: "")
            } else if isMaps,
                      let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      let q = comps.queryItems?.first(where: { $0.name == "q" })?.value {
                copyValue = q
            } else {
                copyValue = url.absoluteString
            }

            let openAction = UIAction(title: openTitle, image: UIImage(systemName: openIcon)) { _ in
                UIApplication.shared.open(url)
            }
            let copyAction = UIAction(title: copyTitle, image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.haptics.subtleTap()
                UIPasteboard.general.string = copyValue
                self?.store.showToast("Copied")
            }
            return UITextItem.MenuConfiguration(menu: UIMenu(title: copyValue, children: [openAction, copyAction]))
        }

        // MARK: - Apple Intelligence Writing Tools Data-Loss Shield (`UITextViewDelegate`)

        public func textViewWritingToolsWillBegin(_ textView: UITextView) {
            guard let scratchTV = textView as? ScratchUITextView else { return }
            if preferences.orgModeEnabled && (!store.foldState.foldedHeadings.isEmpty || !projection.isIdentity) {
                let visLen = (scratchTV.text as NSString).length
                let currentVisSel: NSRange
                if scratchTV.selectedRange.location != NSNotFound {
                    let loc = min(max(0, scratchTV.selectedRange.location), visLen)
                    let len = min(max(0, scratchTV.selectedRange.length), visLen - loc)
                    currentVisSel = NSRange(location: loc, length: len)
                } else {
                    currentVisSel = NSRange(location: visLen, length: 0)
                }
                let rawSelection = projection.visibleToRawRange(currentVisSel)

                store.foldState.foldedHeadings.removeAll()
                if let lastHeading = store.analysis.orgHeadings.last {
                    store.setFoldVisibility(.expanded, for: lastHeading, preferences: preferences)
                }

                if scratchTV.markedTextRange != nil {
                    scratchTV.unmarkText()
                }
                isWritingToolsActive = false
                applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)

                let fullLen = (scratchTV.text as NSString).length
                let clampedLoc = min(max(0, rawSelection.location), fullLen)
                let clampedLen = min(max(0, rawSelection.length), fullLen - clampedLoc)
                let restoredSelection = NSRange(location: clampedLoc, length: clampedLen)

                isApplyingProgrammaticUpdate = true
                if scratchTV.selectedRange != restoredSelection {
                    scratchTV.selectedRange = restoredSelection
                }
                isApplyingProgrammaticUpdate = false
                lastSyncedRawCaret = restoredSelection.location
                store.updateLiveCursorAndScroll(
                    location: restoredSelection.location,
                    length: restoredSelection.length,
                    scrollY: Double(scratchTV.contentOffset.y)
                )
            }
            isWritingToolsActive = true
        }

        public func textViewWritingToolsDidEnd(_ textView: UITextView) {
            isWritingToolsActive = false
            guard let scratchTV = textView as? ScratchUITextView else { return }
            let updatedText = scratchTV.text ?? ""
            if updatedText.utf8.count <= ScratchbufBranding.maxBufferBytes {
                lastSyncedRawText = updatedText
            }
            store.updateBufferText(updatedText, preferences: preferences)
            applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)

            let maxLen = (scratchTV.text as NSString).length
            if scratchTV.selectedRange.location != NSNotFound {
                let loc = min(max(0, scratchTV.selectedRange.location), maxLen)
                let len = min(max(0, scratchTV.selectedRange.length), maxLen - loc)
                let rawSel = projection.visibleToRawRange(NSRange(location: loc, length: len))
                lastSyncedRawCaret = rawSel.location
                store.updateLiveCursorAndScroll(
                    location: rawSel.location,
                    length: rawSel.length,
                    scrollY: Double(scratchTV.contentOffset.y)
                )
            }
        }

        public func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive else { return true }

            // 1. Return immediately after '=' commits the inline ghost answer cleanly (unless dismissed)
            if text == "\n", range.length == 0, preferences.ghostMathEnabled {
                let rawLoc = projection.visibleToRawOffset(range.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    !isGhostDismissed($0)
                        && rawLoc >= $0.utf16Offset
                        && rawLoc <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    if let scratchTV = textView as? ScratchUITextView {
                        commitGhost(ghost, appendNewline: true, in: scratchTV)
                        return false
                    }
                }
            }

            // 1b. Auto-continue lists, checkboxes, numbered items, and indentation on Return
            if text == "\n", range.length == 0, let scratchTV = textView as? ScratchUITextView {
                if handleAutoContinueReturn(atVisibleOffset: range.location, in: scratchTV) {
                    return false
                }
            }

            // 1c. Hardware Tab indents whole line(s) OR smart-folds Org headings
            if text == "\t", let scratchTV = textView as? ScratchUITextView {
                indentSelectedLines(in: scratchTV)
                return false
            }

            // 2. Destructive-Edit Auto-Unfold Safety: unfold ONLY folded headings whose star gutter or hidden subtree overlaps a deletion!
            if preferences.orgModeEnabled && !projection.isIdentity && range.length > 0 {
                let rawRange = projection.visibleToRawRange(range)
                let editStart = rawRange.location
                let editEnd = rawRange.location + rawRange.length
                let touchedFolded = store.analysis.orgHeadings.filter { heading in
                    guard store.foldVisibility(for: heading) != .expanded else { return false }
                    let gutterStart = heading.gutterUtf16Start
                    let gutterEnd = heading.gutterUtf16Start + heading.gutterUtf16Len
                    let touchesGutter = editStart < gutterEnd && editEnd > gutterStart
                    let hiddenStart = heading.lineUtf16Start + heading.lineUtf16Len
                    let hiddenEnd = heading.subtreeUtf16Start + heading.subtreeUtf16Len
                    let touchesSubtree = editStart < hiddenEnd && editEnd > hiddenStart
                    return touchesGutter || touchesSubtree
                }
                if !touchedFolded.isEmpty {
                    haptics.warning()
                    for heading in touchedFolded {
                        store.setFoldVisibility(.expanded, for: heading, preferences: preferences)
                    }
                    if let scratchTV = textView as? ScratchUITextView {
                        applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                    }
                    store.showToast("Unfolded hidden lines — delete again to edit")
                    return false
                }
            }

            // 3. When Org projection is folded, map edits directly onto raw buffer cleanly
            if !projection.isIdentity {
                let rawRange = projection.visibleToRawRange(range)
                if let scratchTV = textView as? ScratchUITextView {
                    applyRawMutation(rawRange: rawRange, replacement: text, in: scratchTV)
                }
                return false
            }

            return true
        }

        public func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, projection.isIdentity else { return }
            let newText = textView.text ?? ""
            lastSyncedRawText = newText
            store.updateBufferText(newText, preferences: preferences)
            if let scratchTV = textView as? ScratchUITextView {
                applyAll(to: scratchTV, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false)
            }
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive else { return }
            let rawRange = projection.visibleToRawRange(textView.selectedRange)
            lastSyncedRawCaret = rawRange.location
            store.updateLiveCursorAndScroll(
                location: rawRange.location,
                length: rawRange.length,
                scrollY: Double(textView.contentOffset.y)
            )
            guard let scratchTV = textView as? ScratchUITextView else { return }
            // Avoid redundant overlay rebuilds during normal typing unless ghost hover state or viewport changed
            let ghostLine = currentGhostCaretLine(in: scratchTV)
            if ghostLine != lastOverlayGhostCaretLine {
                refreshOverlays(in: scratchTV, force: true)
            } else {
                let caretLine = Self.strictLFLineIndex(in: store.bufferText as NSString, at: rawRange.location)
                if caretLine != lastAccessibilityCaretLine {
                    updateAccessibilityCustomActions(in: scratchTV)
                }
            }
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            // @ObservationIgnored update: zero 120Hz SwiftUI invalidation!
            store.liveScrollOffsetY = scrollView.contentOffset.y.isFinite ? max(0, Double(scrollView.contentOffset.y)) : 0
            // Keep viewport-culled pooled ghost pills & Org chevrons alive during long continuous scrolls
            if abs(scrollView.contentOffset.y - lastOverlayOffsetY) > 90,
               let tv = scrollView as? ScratchUITextView {
                ensureDataDetectorCoverageForViewport(in: tv)
                refreshOverlays(in: tv, force: true)
            }
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                store.commitLiveScrollAndCursorToFoldState()
                if let tv = scrollView as? ScratchUITextView {
                    ensureDataDetectorCoverageForViewport(in: tv)
                    refreshOverlays(in: tv, force: true)
                }
            }
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            store.commitLiveScrollAndCursorToFoldState()
            if let tv = scrollView as? ScratchUITextView {
                ensureDataDetectorCoverageForViewport(in: tv)
                refreshOverlays(in: tv, force: true)
            }
        }

        public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            store.commitLiveScrollAndCursorToFoldState()
            if let tv = scrollView as? ScratchUITextView {
                ensureDataDetectorCoverageForViewport(in: tv)
                refreshOverlays(in: tv, force: true)
            }
        }

        // MARK: - Auto-Continue Lists, Checkboxes & Indentation on Return

        private func handleAutoContinueReturn(atVisibleOffset visOffset: Int, in tv: ScratchUITextView) -> Bool {
            let rawLoc = projection.visibleToRawOffset(visOffset)
            let ns = store.bufferText as NSString
            let lineRange = Self.strictLFLineRange(in: ns, at: rawLoc)
            let contentRange = Self.strictLFLineContentRange(in: ns, lineRange: lineRange)
            let lineContent = ns.substring(with: contentRange)
            let cursorCol = rawLoc - lineRange.location

            // Split leading whitespace (spaces/tabs)
            var indentEndIdx = lineContent.startIndex
            while indentEndIdx < lineContent.endIndex && (lineContent[indentEndIdx] == " " || lineContent[indentEndIdx] == "\t") {
                indentEndIdx = lineContent.index(after: indentEndIdx)
            }
            let indent = String(lineContent[..<indentEndIdx])
            let rest = String(lineContent[indentEndIdx...])
            let indentU16 = (indent as NSString).length

            if preferences.markdownEnabled || preferences.orgModeEnabled {
                // 1. Checkbox prefix: `- [ ] `, `- [x] `, `- [X] `, `- [-] ` (and `+` or indented/Markdown `*`)
                if let bullet = rest.first,
                   bullet == "-" || bullet == "+" || (bullet == "*" && (!preferences.orgModeEnabled || !indent.isEmpty)) {
                    let afterBullet = rest.dropFirst()
                    for boxPrefix in [" [ ] ", " [x] ", " [X] ", " [-] "] {
                        if afterBullet.hasPrefix(boxPrefix) {
                            let fullPrefixLen = indentU16 + 1 + (boxPrefix as NSString).length
                            guard cursorCol >= fullPrefixLen else { return false }
                            let remainder = String(afterBullet.dropFirst(boxPrefix.count))
                            if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                                // Empty checkbox line -> clear prefix cleanly
                                replaceRawRangeUndoably(contentRange, with: "", targetRawCaret: contentRange.location, in: tv)
                                return true
                            }
                            let nextPrefix = "\n\(indent)\(bullet) [ ] "
                            replaceRawRangeUndoably(
                                NSRange(location: rawLoc, length: 0),
                                with: nextPrefix,
                                targetRawCaret: rawLoc + (nextPrefix as NSString).length,
                                in: tv
                            )
                            return true
                        }
                    }

                    // 2. Unordered bullet prefix: `- `, `+ `, or `* ` (never top-level Org heading `* `)
                    if afterBullet.hasPrefix(" ") {
                        let fullPrefixLen = indentU16 + 2
                        guard cursorCol >= fullPrefixLen else { return false }
                        let remainder = String(afterBullet.dropFirst())
                        if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                            replaceRawRangeUndoably(contentRange, with: "", targetRawCaret: contentRange.location, in: tv)
                            return true
                        }
                        let nextPrefix = "\n\(indent)\(bullet) "
                        replaceRawRangeUndoably(
                            NSRange(location: rawLoc, length: 0),
                            with: nextPrefix,
                            targetRawCaret: rawLoc + (nextPrefix as NSString).length,
                            in: tv
                        )
                        return true
                    }
                }

                // 3. Ordered numbered list prefix: `1. `, `2. `, ...
                var digitEnd = rest.startIndex
                while digitEnd < rest.endIndex && rest[digitEnd].isASCII && rest[digitEnd].isNumber {
                    digitEnd = rest.index(after: digitEnd)
                }
                if digitEnd > rest.startIndex,
                   let num = Int(rest[..<digitEnd]),
                   rest[digitEnd...].hasPrefix(". ") {
                    let numStrLen = (String(rest[..<digitEnd]) as NSString).length
                    let fullPrefixLen = indentU16 + numStrLen + 2
                    guard cursorCol >= fullPrefixLen else { return false }
                    let remainder = String(rest[digitEnd...].dropFirst(2))
                    if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                        replaceRawRangeUndoably(contentRange, with: "", targetRawCaret: contentRange.location, in: tv)
                        return true
                    }
                    let nextPrefix = "\n\(indent)\(num + 1). "
                    replaceRawRangeUndoably(
                        NSRange(location: rawLoc, length: 0),
                        with: nextPrefix,
                        targetRawCaret: rawLoc + (nextPrefix as NSString).length,
                        in: tv
                    )
                    return true
                }
            }

            // 4. Preserve leading spaces/tabs indentation on Return when line has non-whitespace content
            if !indent.isEmpty && !rest.isEmpty && cursorCol >= indentU16 {
                let nextPrefix = "\n\(indent)"
                replaceRawRangeUndoably(
                    NSRange(location: rawLoc, length: 0),
                    with: nextPrefix,
                    targetRawCaret: rawLoc + (nextPrefix as NSString).length,
                    in: tv
                )
                return true
            }

            return false
        }

        // MARK: - Whole-Line Indent & Outdent (Tab / Shift+Tab / Cmd+] / Cmd+[)

        func indentSelectedLines(in tv: ScratchUITextView) {
            let visSel = tv.selectedRange
            let rawSel = projection.visibleToRawRange(visSel)

            // In Org-Mode with collapsed caret on an Org heading line, Tab cycles that heading's fold instead of corrupting `* Heading`
            if preferences.orgModeEnabled && rawSel.length == 0 {
                if let heading = store.analysis.orgHeadings.first(where: {
                    rawSel.location >= $0.lineUtf16Start && rawSel.location <= $0.lineUtf16Start + $0.lineUtf16Len
                }) {
                    if heading.subtreeUtf16Len > 0 {
                        haptics.foldCycle()
                        store.cycleOrgFold(for: heading, preferences: preferences)
                        let nextVis = store.foldVisibility(for: heading)
                        UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
                    } else {
                        haptics.subtleTap()
                    }
                    return
                }
            }

            let ns = store.bufferText as NSString
            let firstLine = Self.strictLFLineRange(in: ns, at: rawSel.location)
            let endAnchor = rawSel.length > 0 ? max(rawSel.location, rawSel.location + rawSel.length - 1) : rawSel.location
            let lastLine = Self.strictLFLineRange(in: ns, at: endAnchor)
            let blockRange = NSRange(location: firstLine.location, length: (lastLine.location + lastLine.length) - firstLine.location)
            let blockText = ns.substring(with: blockRange)

            let lines = blockText.components(separatedBy: "\n")
            var indentedLines: [String] = []
            indentedLines.reserveCapacity(lines.count)
            var indentedCount = 0

            for (idx, line) in lines.enumerated() {
                // If blockText ends with '\n', the final empty component after '\n' is the next line (not in blockRange)
                if idx == lines.count - 1 && line.isEmpty && blockText.hasSuffix("\n") {
                    indentedLines.append("")
                } else {
                    indentedLines.append("  " + line)
                    indentedCount += 1
                }
            }

            guard indentedCount > 0 else { return }
            haptics.subtleTap()
            let replacement = indentedLines.joined(separator: "\n")
            let newSelStart = rawSel.location + 2
            let newSelLen = rawSel.length > 0 ? (rawSel.length + max(0, (indentedCount - 1) * 2)) : 0
            replaceRawRangeUndoably(
                blockRange,
                with: replacement,
                targetRawSelection: NSRange(location: newSelStart, length: newSelLen),
                in: tv
            )
        }

        func outdentSelectedLines(in tv: ScratchUITextView) {
            let visSel = tv.selectedRange
            let rawSel = projection.visibleToRawRange(visSel)
            let ns = store.bufferText as NSString
            let firstLine = Self.strictLFLineRange(in: ns, at: rawSel.location)
            let endAnchor = rawSel.length > 0 ? max(rawSel.location, rawSel.location + rawSel.length - 1) : rawSel.location
            let lastLine = Self.strictLFLineRange(in: ns, at: endAnchor)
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

            guard totalRemoved > 0 else { return }
            haptics.subtleTap()
            let replacement = outdentedLines.joined(separator: "\n")
            let startShift = min(removedOnFirstLine, max(0, rawSel.location - firstLine.location))
            let newSelStart = max(firstLine.location, rawSel.location - startShift)
            let newSelLen = rawSel.length > 0 ? max(0, rawSel.length - (totalRemoved - startShift)) : 0
            replaceRawRangeUndoably(
                blockRange,
                with: replacement,
                targetRawSelection: NSRange(location: newSelStart, length: newSelLen),
                in: tv
            )
        }

        // MARK: - Interactive Checkbox Tap Handling (Full-Token Rect Hit-Testing)

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handleCanvasTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = textView else { return }
            guard preferences.markdownEnabled || preferences.orgModeEnabled else { return }
            let pt = recognizer.location(in: tv)
            guard let closest = tv.closestPosition(to: pt) else { return }
            let visOffset = tv.offset(from: tv.beginningOfDocument, to: closest)
            let rawOffset = projection.visibleToRawOffset(visOffset)

            if let box = store.analysis.checkboxes.first(where: {
                rawOffset >= $0.utf16Start - 1 && rawOffset <= $0.utf16Start + $0.utf16Len + 1
            }) {
                if let visBoxStart = projection.rawToVisible(box.utf16Start, isEndBound: false),
                   let visBoxEnd = projection.rawToVisible(box.utf16Start + box.utf16Len, isEndBound: true),
                   let startPos = tv.position(from: tv.beginningOfDocument, offset: visBoxStart),
                   let endPos = tv.position(from: tv.beginningOfDocument, offset: visBoxEnd),
                   let tokenRange = tv.textRange(from: startPos, to: endPos) {
                    let tokenRect = tv.firstRect(for: tokenRange)
                    let dx = -max(10, (44 - tokenRect.width) / 2)
                    let dy = -max(10, (44 - tokenRect.height) / 2)
                    if tokenRect.insetBy(dx: dx, dy: dy).contains(pt) {
                        haptics.subtleTap()
                        toggleCheckboxPreservingUndo(box, in: tv)
                    }
                }
            }
        }

        // MARK: - iPad File & Plain-Text Drag-and-Drop (`UITextDropDelegate`)

        public func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            willBecomeEditableForDrop drop: any UITextDropRequest
        ) -> UITextDropEditability {
            .yes
        }

        public func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            proposalForDrop drop: any UITextDropRequest
        ) -> UITextDropProposal {
            if drop.isSameView {
                let proposal = UITextDropProposal(operation: .move)
                proposal.dropAction = .insert
                proposal.dropPerformer = .view
                return proposal
            }

            let supportedTypes = [
                UTType.scratchbufOrg.identifier,
                UTType.scratchbufMarkdown.identifier,
                UTType.plainText.identifier,
                UTType.utf8PlainText.identifier,
                UTType.sourceCode.identifier,
                UTType.text.identifier,
                UTType.fileURL.identifier,
                UTType.pdf.identifier,
                UTType.image.identifier,
                UTType.audiovisualContent.identifier,
                UTType.archive.identifier,
                UTType.data.identifier,
            ]
            guard drop.dropSession.hasItemsConforming(toTypeIdentifiers: supportedTypes) else {
                return UITextDropProposal(operation: .cancel)
            }
            let proposal = UITextDropProposal(operation: .copy)
            proposal.dropAction = .insert
            proposal.dropPerformer = .delegate
            return proposal
        }

        public func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            willPerformDrop drop: any UITextDropRequest
        ) {
            guard !drop.isSameView, let tv = textDroppableView as? ScratchUITextView else { return }
            let dropVisOffset = tv.offset(from: tv.beginningOfDocument, to: drop.dropPosition)
            let fileTypePriority = [
                UTType.scratchbufOrg.identifier,
                UTType.scratchbufMarkdown.identifier,
                UTType.plainText.identifier,
                UTType.utf8PlainText.identifier,
                UTType.sourceCode.identifier,
                UTType.text.identifier,
            ]
            let attachmentTypeCandidates = [
                UTType.pdf.identifier,
                UTType.image.identifier,
                UTType.audiovisualContent.identifier,
                UTType.archive.identifier,
                UTType.data.identifier,
                UTType.fileURL.identifier,
            ]

            var attachmentProviders: [NSItemProvider] = []

            for item in drop.dropSession.items {
                let provider = item.itemProvider
                let isPDF = provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
                let hasPlainText = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                let isImageAttachment = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) && !hasPlainText

                if isPDF || isImageAttachment {
                    attachmentProviders.append(provider)
                    continue
                }

                if let matchedTypeID = fileTypePriority.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) {
                    let isFileDrop = provider.suggestedName != nil
                        || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    let suggestedName = provider.suggestedName ?? "Dropped File"

                    if isFileDrop {
                        _ = provider.loadFileRepresentation(forTypeIdentifier: matchedTypeID) { @Sendable [weak self] tempURL, _ in
                            let result: Result<(String, String), ScratchbufIOError>
                            if let tempURL {
                                do {
                                    let attrs = try? tempURL.resourceValues(forKeys: [.fileSizeKey])
                                    if let sz = attrs?.fileSize, sz > ScratchbufBranding.maxBufferBytes {
                                        result = .failure(.exceedsSizeLimit(bytes: sz))
                                    } else {
                                        let data = try Data(contentsOf: tempURL)
                                        if data.count > ScratchbufBranding.maxBufferBytes {
                                            result = .failure(.exceedsSizeLimit(bytes: data.count))
                                        } else if let text = String(data: data, encoding: .utf8) {
                                            let cleaned = text.replacingOccurrences(of: "\r\n", with: "\n")
                                                .replacingOccurrences(of: "\r", with: "\n")
                                            let name = tempURL.lastPathComponent.isEmpty ? suggestedName : tempURL.lastPathComponent
                                            result = .success((cleaned, name))
                                        } else {
                                            result = .failure(.unreadableUTF8)
                                        }
                                    }
                                } catch {
                                    result = .failure(.unreadableUTF8)
                                }
                            } else {
                                result = .failure(.unreadableUTF8)
                            }

                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                switch result {
                                case .success(let (cleaned, filename)):
                                    let isEmpty = self.store.bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    self.store.applyImportedText(
                                        cleaned,
                                        filename: filename,
                                        mode: isEmpty ? .replaceWithAutoArchive : .append,
                                        preferences: self.preferences
                                    )
                                case .failure(let ioErr):
                                    self.store.showToast(ioErr.localizedDescription, isError: true)
                                }
                            }
                        }
                    } else {
                        _ = provider.loadDataRepresentation(forTypeIdentifier: matchedTypeID) { @Sendable [weak self, weak tv] data, _ in
                            guard let data,
                                  data.count <= ScratchbufBranding.maxBufferBytes,
                                  let raw = String(data: data, encoding: .utf8),
                                  !raw.isEmpty else { return }
                            let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
                                .replacingOccurrences(of: "\r", with: "\n")
                            Task { @MainActor [weak self, weak tv] in
                                guard let self, let tv else { return }
                                let maxLen = (tv.text as NSString).length
                                let clamped = min(max(0, dropVisOffset), maxLen)
                                tv.selectedRange = NSRange(location: clamped, length: 0)
                                self.insertText(cleaned, into: tv)
                            }
                        }
                    }
                    continue
                }

                if attachmentTypeCandidates.contains(where: { provider.hasItemConformingToTypeIdentifier($0) }) {
                    attachmentProviders.append(provider)
                }
            }

            guard !attachmentProviders.isEmpty else { return }

            let collector = OrderedBatchCollector<ProviderItemLoader.Outcome>(count: attachmentProviders.count) { [weak self, weak tv] outcomes in
                guard let self, let tv else {
                    for outcome in outcomes {
                        if case .attachment(.stagedFile(let stagedURL, _, _)) = outcome {
                            try? FileManager.default.removeItem(at: stagedURL)
                        }
                    }
                    return
                }
                var payloads: [ScratchUITextView.IncomingAttachmentPayload] = []
                var plainTexts: [String] = []
                var firstError: String?

                for outcome in outcomes {
                    switch outcome {
                    case .attachment(let payload):
                        payloads.append(payload)
                    case .plainText(let text):
                        if !text.isEmpty {
                            plainTexts.append(text)
                        }
                    case .error(let msg):
                        if firstError == nil { firstError = msg }
                    case .none:
                        break
                    }
                }

                if !payloads.isEmpty {
                    self.handleIncomingAttachments(payloads, dropVisibleOffset: dropVisOffset, in: tv)
                } else if !plainTexts.isEmpty {
                    let combined = plainTexts.joined(separator: "\n")
                    let maxLen = (tv.text as NSString).length
                    let clamped = min(max(0, dropVisOffset), maxLen)
                    tv.selectedRange = NSRange(location: clamped, length: 0)
                    self.insertText(combined, into: tv)
                }

                if let firstError {
                    self.store.showToast(firstError, isError: true)
                }
            }

            for (index, provider) in attachmentProviders.enumerated() {
                let loader = ProviderItemLoader(provider: provider) { outcome in
                    collector.finish(index: index, value: outcome)
                }
                loader.startForAttachmentDrop()
            }
        }

        func handleIncomingAttachments(
            _ payloads: [ScratchUITextView.IncomingAttachmentPayload],
            dropVisibleOffset: Int?,
            in tv: ScratchUITextView
        ) {
            guard !payloads.isEmpty else { return }
            Task { @MainActor [weak self, weak tv] in
                defer {
                    for payload in payloads {
                        if case .stagedFile(let stagedURL, _, _) = payload {
                            try? FileManager.default.removeItem(at: stagedURL)
                        }
                    }
                }
                guard let self, let tv else { return }
                var links: [String] = []
                links.reserveCapacity(payloads.count)

                for payload in payloads {
                    switch payload {
                    case .stagedFile(let stagedURL, let suggestedName, let preferredExtension):
                        if let link = await self.store.attachFromStagedFile(
                            url: stagedURL,
                            suggestedName: suggestedName,
                            preferredExtension: preferredExtension,
                            preferences: self.preferences,
                            insertViaPendingSnippet: false
                        ) {
                            links.append(link)
                        }
                    case .data(let data, let suggestedName, let preferredExtension):
                        if let link = await self.store.attachFromData(
                            data,
                            suggestedName: suggestedName,
                            preferredExtension: preferredExtension,
                            preferences: self.preferences,
                            insertViaPendingSnippet: false
                        ) {
                            links.append(link)
                        }
                    }
                }

                guard !links.isEmpty else { return }
                let combined = links.joined(separator: "\n")
                self.haptics.subtleTap()
                let maxLen = (tv.text as NSString).length
                let visRange: NSRange
                if let dropVisibleOffset {
                    let clamped = min(max(0, dropVisibleOffset), maxLen)
                    visRange = NSRange(location: clamped, length: 0)
                } else if tv.isFirstResponder, tv.selectedRange.location != NSNotFound {
                    let loc = min(max(0, tv.selectedRange.location), maxLen)
                    let len = min(max(0, tv.selectedRange.length), maxLen - loc)
                    visRange = NSRange(location: loc, length: len)
                } else if tv.selectedTextRange != nil,
                          tv.selectedRange.location != NSNotFound,
                          tv.selectedRange.location <= maxLen {
                    let loc = min(max(0, tv.selectedRange.location), maxLen)
                    let len = min(max(0, tv.selectedRange.length), maxLen - loc)
                    visRange = NSRange(location: loc, length: len)
                } else {
                    visRange = NSRange(location: maxLen, length: 0)
                }

                let rawRange = self.projection.visibleToRawRange(visRange)
                let targetRawCaret = rawRange.location + (combined as NSString).length
                self.replaceRawRangeUndoably(rawRange, with: combined, targetRawCaret: targetRawCaret, in: tv)
                let updatedMaxLen = (tv.text as NSString).length
                let newVisLoc = self.mapRawToVisibleCaret(targetRawCaret, fallbackLength: updatedMaxLen)
                self.scrollToRangeCleanly(
                    NSRange(location: newVisLoc, length: 0),
                    in: tv,
                    toBottom: newVisLoc >= updatedMaxLen
                )
                if links.count > 1 {
                    self.store.showToast("Attached \(links.count) items")
                }
            }
        }

        // MARK: - Undo-Safe Actions & Folded-Safe Mutations

        private func replaceRawRangeUndoably(
            _ rawRange: NSRange,
            with replacement: String,
            targetRawCaret: Int? = nil,
            targetRawSelection: NSRange? = nil,
            in tv: ScratchUITextView
        ) {
            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: rawRange.location),
               let endPos = tv.position(from: tv.beginningOfDocument, offset: rawRange.location + rawRange.length),
               let textRange = tv.textRange(from: startPos, to: endPos) {
                tv.replace(textRange, withText: replacement)
                let maxLen = (tv.text as NSString).length
                if let sel = targetRawSelection {
                    let loc = min(max(0, sel.location), maxLen)
                    let len = min(max(0, sel.length), maxLen - loc)
                    tv.selectedRange = NSRange(location: loc, length: len)
                } else if let caret = targetRawCaret {
                    let loc = min(max(0, caret), maxLen)
                    tv.selectedRange = NSRange(location: loc, length: 0)
                }
            } else {
                let targetCaret = targetRawSelection?.location
                    ?? targetRawCaret
                    ?? (rawRange.location + (replacement as NSString).length)
                applyRawMutation(rawRange: rawRange, replacement: replacement, targetRawCaret: targetCaret, in: tv)
            }
        }

        private func applyRawMutation(
            rawRange: NSRange,
            replacement: String,
            targetRawCaret: Int? = nil,
            in tv: ScratchUITextView
        ) {
            let previousText = store.bufferText
            let previousCaret = rawRange.location
            let ns = previousText as NSString
            guard rawRange.location >= 0, rawRange.location + rawRange.length <= ns.length else { return }
            let updated = ns.replacingCharacters(in: rawRange, with: replacement)
            let nextRawCaret = targetRawCaret ?? (rawRange.location + (replacement as NSString).length)
            performUndoableBufferTransition(
                fromRaw: previousText,
                fromCaret: previousCaret,
                toRaw: updated,
                toCaret: nextRawCaret,
                in: tv
            )
        }

        private func toggleCheckboxPreservingUndo(_ box: ScratchbufCheckboxDTO, in tv: ScratchUITextView) {
            let ns = store.bufferText as NSString
            guard box.utf16Start >= 0, box.utf16Start + box.utf16Len <= ns.length else { return }
            let current = ns.substring(with: NSRange(location: box.utf16Start, length: box.utf16Len))
            let replacement: String
            if box.source == .orgTodo {
                replacement = current == "DONE" ? ("TO" + "DO") : "DONE"
            } else {
                replacement = box.checked ? "[ ]" : "[x]"
            }
            replaceRawRangeUndoably(
                NSRange(location: box.utf16Start, length: box.utf16Len),
                with: replacement,
                in: tv
            )
        }

        func commitGhost(_ ghost: ScratchbufMathGhostDTO, appendNewline: Bool, in tv: ScratchUITextView) {
            haptics.commitSuccess()
            dismissedGhosts.removeValue(forKey: GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset))
            let stamped = " \(ghost.formattedResult)\(appendNewline ? "\n" : "")"
            let newCaret = ghost.utf16Offset + (stamped as NSString).length
            replaceRawRangeUndoably(
                NSRange(location: ghost.utf16Offset, length: ghost.utf16ReplaceLen),
                with: stamped,
                targetRawCaret: newCaret,
                in: tv
            )
        }

        func insertText(_ snippet: String, into tv: ScratchUITextView) {
            haptics.subtleTap()
            if projection.isIdentity, let range = tv.selectedTextRange {
                tv.replace(range, withText: snippet)
            } else {
                let maxLen = (tv.text as NSString).length
                let visRange: NSRange
                if tv.selectedRange.location != NSNotFound {
                    let loc = min(max(0, tv.selectedRange.location), maxLen)
                    let len = min(max(0, tv.selectedRange.length), maxLen - loc)
                    visRange = NSRange(location: loc, length: len)
                } else {
                    visRange = NSRange(location: maxLen, length: 0)
                }
                let rawRange = projection.visibleToRawRange(visRange)
                replaceRawRangeUndoably(
                    rawRange,
                    with: snippet,
                    targetRawCaret: rawRange.location + (snippet as NSString).length,
                    in: tv
                )
            }
        }

        /// Cycles Org heading level cleanly: `plain -> * -> ** -> *** -> **** -> plain` (zero dead-end!).
        func promoteOrInsertOrgHeading(in tv: ScratchUITextView) {
            haptics.subtleTap()
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            let lineRange = Self.strictLFLineRange(in: ns, at: min(rawCaret, ns.length))
            let lineStr = ns.substring(with: lineRange)

            var starCount = 0
            for ch in lineStr {
                if ch == "*" { starCount += 1 } else { break }
            }
            let hasHeadingSpace = starCount > 0 && lineStr.dropFirst(starCount).first == " "

            if hasHeadingSpace && starCount >= 4 {
                // Demote back to plain text cleanly (remove stars + single space)
                let removeLen = starCount + 1
                let newCaret = max(lineRange.location, rawCaret - removeLen)
                replaceRawRangeUndoably(
                    NSRange(location: lineRange.location, length: removeLen),
                    with: "",
                    targetRawCaret: newCaret,
                    in: tv
                )
            } else if hasHeadingSpace {
                // Promote: `* ` -> `** ` -> `*** ` -> `**** `
                replaceRawRangeUndoably(
                    NSRange(location: lineRange.location, length: 0),
                    with: "*",
                    targetRawCaret: rawCaret + 1,
                    in: tv
                )
            } else {
                // Plain -> `* `
                replaceRawRangeUndoably(
                    NSRange(location: lineRange.location, length: 0),
                    with: "* ",
                    targetRawCaret: rawCaret + 2,
                    in: tv
                )
            }
        }

        /// Smart checkbox pill: toggles `[ ]` <-> `[x]` if current line has one, otherwise inserts `- [ ] `.
        func insertOrToggleCheckbox(in tv: ScratchUITextView) {
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            let lineRange = Self.strictLFLineRange(in: ns, at: min(rawCaret, ns.length))

            if let existing = store.analysis.checkboxes.first(where: {
                $0.source != .orgTodo
                    && $0.utf16Start >= lineRange.location
                    && $0.utf16Start < lineRange.location + lineRange.length
            }) {
                haptics.subtleTap()
                toggleCheckboxPreservingUndo(existing, in: tv)
                return
            }

            haptics.subtleTap()
            replaceRawRangeUndoably(
                NSRange(location: lineRange.location, length: 0),
                with: "- [ ] ",
                targetRawCaret: rawCaret + 6,
                in: tv
            )
        }

        /// 3-state Org task cycling: `none -> TODO -> DONE -> none` (clears DONE back to a plain heading).
        func cycleOrgTodoOnCurrentLine(in tv: ScratchUITextView) {
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            let lineRange = Self.strictLFLineRange(in: ns, at: min(rawCaret, ns.length))
            let todoKeyword = "TO" + "DO"

            if let existing = store.analysis.checkboxes.first(where: {
                $0.source == .orgTodo
                    && $0.utf16Start >= lineRange.location
                    && $0.utf16Start < lineRange.location + lineRange.length
            }) {
                let tokenRange = NSRange(location: existing.utf16Start, length: existing.utf16Len)
                guard tokenRange.location + tokenRange.length <= ns.length else { return }
                let current = ns.substring(with: tokenRange)
                haptics.subtleTap()
                if current == "DONE" {
                    // DONE -> none (also strip one trailing space if present)
                    var removeLen = tokenRange.length
                    if tokenRange.location + removeLen < ns.length,
                       ns.character(at: tokenRange.location + removeLen) == 0x0020 {
                        removeLen += 1
                    }
                    let newCaret = rawCaret > tokenRange.location
                        ? max(tokenRange.location, rawCaret - removeLen)
                        : rawCaret
                    replaceRawRangeUndoably(
                        NSRange(location: tokenRange.location, length: removeLen),
                        with: "",
                        targetRawCaret: newCaret,
                        in: tv
                    )
                } else {
                    // TODO -> DONE
                    replaceRawRangeUndoably(
                        tokenRange,
                        with: "DONE",
                        targetRawCaret: rawCaret,
                        in: tv
                    )
                }
                return
            }

            if let heading = store.analysis.orgHeadings.first(where: {
                $0.lineUtf16Start == lineRange.location
            }) {
                // none -> TODO on existing heading
                haptics.subtleTap()
                let insertPos = heading.titleUtf16Start
                let prefix = "\(todoKeyword) "
                let newCaret = rawCaret >= insertPos ? (rawCaret + (prefix as NSString).length) : rawCaret
                replaceRawRangeUndoably(
                    NSRange(location: insertPos, length: 0),
                    with: prefix,
                    targetRawCaret: newCaret,
                    in: tv
                )
            } else {
                // Plain line -> `* TODO `
                haptics.subtleTap()
                let prefix = "* \(todoKeyword) "
                replaceRawRangeUndoably(
                    NSRange(location: lineRange.location, length: 0),
                    with: prefix,
                    targetRawCaret: rawCaret + (prefix as NSString).length,
                    in: tv
                )
            }
        }

        func cycleOrgFoldAtCaret(in tv: ScratchUITextView) {
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            if let heading = store.analysis.orgHeadings.last(where: { $0.lineUtf16Start <= rawCaret && $0.subtreeUtf16Len > 0 }) {
                haptics.foldCycle()
                store.cycleOrgFold(for: heading, preferences: preferences)
                let nextVis = store.foldVisibility(for: heading)
                UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
            }
        }

        /// Emacs Org-Mode `Shift+Tab` 3-state global cycle: `OVERVIEW (all folded) -> CONTENTS (children) -> SHOW ALL (expanded)`.
        func cycleGlobalOrgVisibility(in tv: ScratchUITextView) {
            guard preferences.orgModeEnabled else { return }
            let foldable = store.analysis.orgHeadings.filter { $0.subtreeUtf16Len > 0 }
            guard !foldable.isEmpty else { return }

            let minLevel = foldable.map(\.level).min() ?? 1
            let topLevel = foldable.filter { $0.level == minLevel }
            guard let lastTop = topLevel.last else { return }

            let allTopFolded = topLevel.allSatisfy { store.foldVisibility(for: $0) == .folded }
            let anyNonExpanded = foldable.contains { store.foldVisibility(for: $0) != .expanded }
            let hasAnyChildren = topLevel.contains { $0.childCount > 0 }

            haptics.foldCycle()
            let now = ScratchbufCodec.rfc3339UTC()

            if !anyNonExpanded {
                // SHOW ALL -> OVERVIEW (fold all top-level headings)
                store.foldState.foldedHeadings.removeAll()
                for heading in topLevel.dropLast() {
                    store.foldState.foldedHeadings.append(
                        FoldedHeadingEntry(
                            lineIndex: heading.line,
                            headingLevel: heading.level,
                            headingFingerprint: heading.headingFingerprint,
                            foldVisibility: .folded,
                            updatedAt: now
                        )
                    )
                }
                store.setFoldVisibility(.folded, for: lastTop, preferences: preferences)
                UIAccessibility.post(notification: .announcement, argument: "Org visibility: Overview")
            } else if allTopFolded && hasAnyChildren {
                // OVERVIEW -> CONTENTS (show direct children of top-level headings)
                store.foldState.foldedHeadings.removeAll()
                for heading in topLevel.dropLast() {
                    let vis: OrgFoldVisibility = heading.childCount > 0 ? .children : .folded
                    store.foldState.foldedHeadings.append(
                        FoldedHeadingEntry(
                            lineIndex: heading.line,
                            headingLevel: heading.level,
                            headingFingerprint: heading.headingFingerprint,
                            foldVisibility: vis,
                            updatedAt: now
                        )
                    )
                }
                let lastVis: OrgFoldVisibility = lastTop.childCount > 0 ? .children : .folded
                store.setFoldVisibility(lastVis, for: lastTop, preferences: preferences)
                UIAccessibility.post(notification: .announcement, argument: "Org visibility: Contents")
            } else {
                // CONTENTS (or partial fold) -> SHOW ALL
                store.foldState.foldedHeadings.removeAll()
                store.setFoldVisibility(.expanded, for: lastTop, preferences: preferences)
                UIAccessibility.post(notification: .announcement, argument: "Org visibility: Show All")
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
                if preferences.orgModeEnabled && !store.analysis.orgHeadings.isEmpty {
                    cycleGlobalOrgVisibility(in: textView)
                } else {
                    outdentSelectedLines(in: textView)
                }
            case "cancel":
                let rawCaret = projection.visibleToRawOffset(textView.selectedRange.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    !isGhostDismissed($0)
                        && rawCaret >= $0.utf16Offset - 32
                        && rawCaret <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    dismissGhost(ghost, in: textView)
                } else {
                    textView.selectedRange = NSRange(location: textView.selectedRange.location, length: 0)
                }
            case "escape":
                let rawCaret = projection.visibleToRawOffset(textView.selectedRange.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    !isGhostDismissed($0)
                        && rawCaret >= $0.utf16Offset - 32
                        && rawCaret <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    dismissGhost(ghost, in: textView)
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
            default:
                onHardwareShortcut(action)
            }
        }
    }
}
#endif
