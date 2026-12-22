// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

// MARK: - Transfer Payload Types

/// Staged incoming attachment payload ready to be persisted by `ScratchbufStore`.
public enum ScratchbufIncomingAttachmentPayload: Sendable {
    case stagedFile(url: URL, suggestedName: String?, preferredExtension: String?)
    case data(Data, suggestedName: String?, preferredExtension: String)

    public func cleanupStagedFileIfNeeded() {
        if case .stagedFile(let url, _, _) = self {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Ordered paste/drop item preserving BOTH attachments and plain text in their original sequence.
public enum ScratchbufIncomingTransferItem: Sendable {
    case attachment(ScratchbufIncomingAttachmentPayload)
    case plainText(String)

    public func cleanupStagedFileIfNeeded() {
        if case .attachment(let payload) = self {
            payload.cleanupStagedFileIfNeeded()
        }
    }
}

/// Aggregated result of an ordered multi-item paste or drag-and-drop batch.
public struct ScratchbufIncomingBatchResult: Sendable {
    public let items: [ScratchbufIncomingTransferItem]
    public let firstError: String?

    public var hasAttachments: Bool {
        items.contains {
            if case .attachment = $0 { return true }
            return false
        }
    }

    public var combinedPlainText: String? {
        var chunks: [String] = []
        for item in items {
            if case .plainText(let text) = item, !text.isEmpty {
                chunks.append(text)
            }
        }
        return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
    }

    public func cleanupAllStagedFiles() {
        for item in items {
            item.cleanupStagedFileIfNeeded()
        }
    }
}

// MARK: - Swift 6 Concurrency-Safe Staging Helpers

enum IncomingAttachmentStaging {
    static let plainTextExtensions: Set<String> = ["txt", "md", "markdown", "org"]

    enum StagedFileResult: Sendable {
        case staged(url: URL, originalFilename: String?, pathExtension: String)
        case plainText(String)
        case error(ScratchbufIOError)
        case failed
    }

    static func preferredExtension(forTypeIdentifier typeID: String) -> String? {
        guard let utType = UTType(typeID) else { return nil }
        if utType == .jpeg { return "jpg" }
        if utType == .webP { return "webp" }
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

    static func cleanExtensionToken(_ raw: String?) -> String {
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

    static func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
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
                    return .plainText(normalizeNewlines(rawText))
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

    static func stageFromFileURLItem(_ item: (any NSSecureCoding)?) -> StagedFileResult {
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

        return stageTempFile(
            fileURL,
            fallbackExtension: fileURL.pathExtension,
            treatPlainTextExtensionAsText: true
        )
    }

    /// Extracts plain text or non-file URL text from an `NSItemProvider` item.
    /// Never returns raw `file:///...` sandbox paths.
    static func extractTextFromLoadedItem(_ item: (any NSSecureCoding)?) -> String? {
        if let str = item as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("file:///") {
                return nil
            }
            return str
        }
        if let url = item as? URL {
            if url.isFileURL {
                let ext = cleanExtensionToken(url.pathExtension)
                guard plainTextExtensions.contains(ext) else { return nil }
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url),
                   data.count <= ScratchbufBranding.maxBufferBytes,
                   let text = String(data: data, encoding: .utf8) {
                    return text
                }
                return nil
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

// MARK: - Timeout-Guarded Ordered Batch Collector

@MainActor
private final class OrderedBatchCollector<ResultType: Sendable> {
    private var slots: [ResultType?]
    private var finishedMask: [Bool]
    private var remaining: Int
    private var didComplete = false
    private var timeoutTask: Task<Void, Never>?
    private var onComplete: (@MainActor ([ResultType]) -> Void)?
    private let onLateValue: (@MainActor (ResultType) -> Void)?

    init(
        count: Int,
        timeoutSeconds: Double = 15.0,
        onLateValue: (@MainActor (ResultType) -> Void)? = nil,
        onComplete: @escaping @MainActor ([ResultType]) -> Void
    ) {
        self.slots = Array(repeating: nil, count: count)
        self.finishedMask = Array(repeating: false, count: count)
        self.remaining = count
        self.onLateValue = onLateValue
        self.onComplete = onComplete

        if count == 0 {
            completeNow()
        } else {
            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled, let self else { return }
                self.completeNow()
            }
        }
    }

    func finish(index: Int, value: ResultType?) {
        guard index >= 0 && index < slots.count else {
            if let value { onLateValue?(value) }
            return
        }
        if didComplete || finishedMask[index] {
            if let value { onLateValue?(value) }
            return
        }
        finishedMask[index] = true
        slots[index] = value
        remaining -= 1
        if remaining <= 0 {
            completeNow()
        }
    }

    private func completeNow() {
        guard !didComplete else { return }
        didComplete = true
        timeoutTask?.cancel()
        timeoutTask = nil
        let callback = onComplete
        onComplete = nil
        callback?(slots.compactMap { $0 })
    }
}

// MARK: - Unified MainActor ItemProvider Loader (15s Timeout + WebP + Image/Code Precedence)

/// `@MainActor`-isolated loader so `NSItemProvider` is NEVER captured across actor boundaries under Swift 6 strict concurrency.
@MainActor
final class ProviderItemLoader {
    enum TransferMode: Sendable {
        case paste
        case attachmentDrop
    }

    enum Outcome: Sendable {
        case attachment(ScratchbufIncomingAttachmentPayload)
        case plainText(String)
        case error(String)
        case none

        func cleanupStagedFileIfNeeded() {
            if case .attachment(let payload) = self {
                payload.cleanupStagedFileIfNeeded()
            }
        }
    }

    private static let preferredImageTypes: [UTType] = [.heic, .png, .jpeg, .webP, .gif, .image]
    private static let loaderTimeoutSeconds: Double = 15.0

    private let provider: NSItemProvider
    private var onFinish: (@MainActor (Outcome) -> Void)?
    private var didFinish = false
    private var timeoutTask: Task<Void, Never>?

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

    func start(mode: TransferMode) {
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.loaderTimeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            self.complete(.none)
        }

        let trimmedSuggested: String? = {
            let s = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? nil : s
        }()

        let hasPDF = provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
        let hasImage = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        let hasRichText = provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.rtfd.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.html.identifier)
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

        // Precedence 2: Image (allow images even when Safari/Notes attaches alt text or URL;
        // only yield to text when rich HTML/RTF document content is present during paste).
        if hasImage && (mode == .attachmentDrop || !hasRichText) {
            var matched = Self.preferredImageTypes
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

        // Precedence 3: File items (any file URL on paste, or general files on attachment drop).
        // `.txt`/`.md`/`.markdown`/`.org` files decode inline as text; code/data/binary files
        // (`.json`, `.csv`, `.swift`, `.html`, `.zip`, media, etc.) stage cleanly as attachments
        // instead of pasting raw `file:///private/var/...` paths.
        if hasFileURL || mode == .attachmentDrop {
            suggestedName = trimmedSuggested
            useOriginalFilenameAsSuggestedName = true
            treatPlainTextExtensionAsText = true
            fallbackToFileURLItem = hasFileURL

            var attempts = provider.registeredTypeIdentifiers.filter {
                $0 != UTType.fileURL.identifier && $0 != UTType.url.identifier
            }
            let fallbackTypes: [String] = mode == .attachmentDrop
                ? [
                    UTType.audiovisualContent.identifier,
                    UTType.archive.identifier,
                    UTType.data.identifier,
                    UTType.item.identifier,
                ]
                : [UTType.item.identifier]
            for fallbackType in fallbackTypes where provider.hasItemConformingToTypeIdentifier(fallbackType) && !attempts.contains(fallbackType) {
                attempts.append(fallbackType)
            }
            fileAttemptTypes = attempts
            runNextFileAttempt()
            return
        }

        // Precedence 4: Clean plain-text / non-file URL paste
        var textTypes: [String] = []
        let orderedTextCandidates = [
            UTType.plainText.identifier,
            UTType.utf8PlainText.identifier,
            UTType.url.identifier,
            UTType.scratchbufOrg.identifier,
            UTType.scratchbufMarkdown.identifier,
            UTType.sourceCode.identifier,
            UTType.text.identifier,
        ]
        for typeID in orderedTextCandidates {
            if provider.hasItemConformingToTypeIdentifier(typeID) && !textTypes.contains(typeID) {
                if typeID == UTType.url.identifier && !hasURL { continue }
                textTypes.append(typeID)
            }
        }
        textAttemptTypes = textTypes
        runNextTextAttempt()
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
                self.handleFileStageResult(staged, fallbackExtension: fallbackExt, continueWithFileAttempts: true)
            }
        }
    }

    private func runFileURLItemAttempt() {
        guard !didFinish else { return }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable [self] item, _ in
            let result = IncomingAttachmentStaging.stageFromFileURLItem(item)
            Task { @MainActor in
                self.handleFileStageResult(result, fallbackExtension: nil, continueWithFileAttempts: false)
            }
        }
    }

    private func handleFileStageResult(
        _ result: IncomingAttachmentStaging.StagedFileResult,
        fallbackExtension: String?,
        continueWithFileAttempts: Bool
    ) {
        if didFinish {
            if case .staged(let url, _, _) = result {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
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
            if continueWithFileAttempts {
                runNextFileAttempt()
            } else {
                runNextDataAttempt()
            }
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
            complete(.plainText(IncomingAttachmentStaging.normalizeNewlines(raw)))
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
        if didFinish {
            outcome.cleanupStagedFileIfNeeded()
            return
        }
        didFinish = true
        timeoutTask?.cancel()
        timeoutTask = nil
        let finish = onFinish
        onFinish = nil
        finish?(outcome)
    }
}

// MARK: - Unified Paste & Drag-and-Drop Coordinator Helper

@MainActor
enum EditorPasteAndDropHandler {
    static let dropSupportedTypeIdentifiers: [String] = [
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

    private static func aggregateOutcomes(_ outcomes: [ProviderItemLoader.Outcome]) -> ScratchbufIncomingBatchResult {
        var items: [ScratchbufIncomingTransferItem] = []
        items.reserveCapacity(outcomes.count)
        var firstError: String?
        for outcome in outcomes {
            switch outcome {
            case .attachment(let payload):
                items.append(.attachment(payload))
            case .plainText(let text):
                if !text.isEmpty {
                    items.append(.plainText(text))
                }
            case .error(let msg):
                if firstError == nil { firstError = msg }
            case .none:
                break
            }
        }
        return ScratchbufIncomingBatchResult(items: items, firstError: firstError)
    }

    static func loadProviders(
        _ providers: [NSItemProvider],
        modeForProvider: (NSItemProvider) -> ProviderItemLoader.TransferMode,
        onComplete: @escaping @MainActor (ScratchbufIncomingBatchResult) -> Void
    ) {
        guard !providers.isEmpty else {
            onComplete(ScratchbufIncomingBatchResult(items: [], firstError: nil))
            return
        }

        let collector = OrderedBatchCollector<ProviderItemLoader.Outcome>(
            count: providers.count,
            timeoutSeconds: 15.0,
            onLateValue: { $0.cleanupStagedFileIfNeeded() },
            onComplete: { outcomes in
                onComplete(Self.aggregateOutcomes(outcomes))
            }
        )

        for (index, provider) in providers.enumerated() {
            let loader = ProviderItemLoader(provider: provider) { outcome in
                collector.finish(index: index, value: outcome)
            }
            loader.start(mode: modeForProvider(provider))
        }
    }

    static func loadProviders(
        _ providers: [NSItemProvider],
        mode: ProviderItemLoader.TransferMode,
        onComplete: @escaping @MainActor (ScratchbufIncomingBatchResult) -> Void
    ) {
        loadProviders(providers, modeForProvider: { _ in mode }, onComplete: onComplete)
    }

    /// Reads `UIPasteboard.general` without triggering duplicate system paste prompts when permission was denied.
    static func performDirectPasteboardFallback(
        onPlainText: @MainActor (String) -> Void,
        onTransferItems: @MainActor ([ScratchbufIncomingTransferItem]) -> Void,
        onEmpty: @MainActor () -> Void
    ) {
        let pb = UIPasteboard.general
        if pb.hasStrings, let raw = pb.string, !raw.isEmpty {
            onPlainText(IncomingAttachmentStaging.normalizeNewlines(raw))
            return
        }
        if pb.hasURLs, let url = pb.url, !url.isFileURL {
            onPlainText(IncomingAttachmentStaging.normalizeNewlines(url.absoluteString))
            return
        }
        if pb.hasImages, let image = pb.image, let pngData = image.pngData() {
            onTransferItems([.attachment(.data(pngData, suggestedName: nil, preferredExtension: "png"))])
            return
        }
        onEmpty()
    }

    static func proposalForDrop(_ drop: any UITextDropRequest) -> UITextDropProposal {
        if drop.isSameView {
            let proposal = UITextDropProposal(operation: .move)
            proposal.dropAction = .insert
            proposal.dropPerformer = .view
            return proposal
        }
        guard drop.dropSession.hasItemsConforming(toTypeIdentifiers: dropSupportedTypeIdentifiers) else {
            return UITextDropProposal(operation: .cancel)
        }
        let proposal = UITextDropProposal(operation: .copy)
        proposal.dropAction = .insert
        proposal.dropPerformer = .delegate
        return proposal
    }

    static func handleDrop(
        _ drop: any UITextDropRequest,
        onBatchResult: @escaping @MainActor (ScratchbufIncomingBatchResult) -> Void
    ) {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard !providers.isEmpty else { return }

        loadProviders(
            providers,
            modeForProvider: { provider in
                let hasFileOrBinary = provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.audiovisualContent.identifier)
                    || provider.hasItemConformingToTypeIdentifier(UTType.archive.identifier)
                    || provider.suggestedName != nil
                return hasFileOrBinary ? .attachmentDrop : .paste
            },
            onComplete: onBatchResult
        )
    }

    /// Persists incoming mixed attachments + plain text in original order and cleans up temporary staged files.
    static func resolveTransferItems(
        _ items: [ScratchbufIncomingTransferItem],
        store: ScratchbufStore,
        preferences: ScratchbufPreferences
    ) async -> (combinedText: String, attachmentCount: Int, cleanedLinksCount: Int) {
        defer { for item in items { item.cleanupStagedFileIfNeeded() } }
        var chunks: [String] = []
        var attachmentCount = 0
        var cleanedLinksCount = 0
        for item in items {
            switch item {
            case .plainText(let text):
                if !text.isEmpty {
                    if preferences.cleanTrackingLinksEnabled {
                        let result = ScratchbufURLCleaner.cleanTrackingLinks(in: text)
                        chunks.append(result.cleaned)
                        cleanedLinksCount += result.strippedCount
                    } else {
                        chunks.append(text)
                    }
                }
            case .attachment(.stagedFile(let url, let suggested, let ext)):
                if let link = await store.attachFromStagedFile(
                    url: url,
                    suggestedName: suggested,
                    preferredExtension: ext,
                    preferences: preferences,
                    insertViaPendingSnippet: false
                ) {
                    chunks.append(link)
                    attachmentCount += 1
                }
            case .attachment(.data(let data, let suggested, let ext)):
                if let link = await store.attachFromData(
                    data,
                    suggestedName: suggested,
                    preferredExtension: ext,
                    preferences: preferences,
                    insertViaPendingSnippet: false
                ) {
                    chunks.append(link)
                    attachmentCount += 1
                }
            }
        }
        return (chunks.joined(separator: "\n"), attachmentCount, cleanedLinksCount)
    }
}

// MARK: - TextKit 2 ScratchUITextView (Safe-Area & Overscroll Insets, Clean Paste, Zero Layout Loops)

public final class ScratchUITextView: UITextView {
    public typealias IncomingAttachmentPayload = ScratchbufIncomingAttachmentPayload

    private struct LayoutKey: Equatable {
        let width: CGFloat
        let height: CGFloat
        let safeLeft: CGFloat
        let safeRight: CGFloat
        let hasFoldGutter: Bool
        let topInset: CGFloat
    }

    public var markdownEnabled: Bool = true {
        didSet {
            if oldValue != markdownEnabled {
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }
    public var orgModeEnabled: Bool = false {
        didSet {
            if oldValue != orgModeEnabled {
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }
    public var headingFoldingEnabled: Bool = true {
        didSet {
            if oldValue != headingFoldingEnabled {
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }
    public var hasFoldGutter: Bool = false {
        didSet {
            if oldValue != hasFoldGutter {
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }
    public var arrangeAndSweepTasksEnabled: Bool = false
    public var cleanTrackingLinksEnabled: Bool = false
    public var prependCapturesEnabled: Bool = false

    public var onPlainTextPasteRequest: (@MainActor (String) -> Void)?
    public var onCleanedTrackingLinks: (@MainActor (Int) -> Void)?
    public var onTransferItemsPasteRequest: (@MainActor ([ScratchbufIncomingTransferItem]) -> Void)?
    public var onAttachmentError: (@MainActor (String) -> Void)?
    public var onEmptyClipboardPaste: (@MainActor () -> Void)?
    public var onHardwareShortcut: (@MainActor (String) -> Void)?
    public var onLayoutWidthChanged: (@MainActor () -> Void)?
    public var onContentSizeCategoryChanged: (@MainActor () -> Void)?
    public var onFirstValidLayout: (@MainActor () -> Void)?

    private struct PlaceholderStyleKey: Equatable {
        let text: String
        let fontName: String
        let fontSize: CGFloat
        let color: UIColor
        let lineSpacing: CGFloat
    }

    private var lastLayoutKey: LayoutKey?
    private var lastPlaceholderStyleKey: PlaceholderStyleKey?
    private var didReportFirstValidLayout = false
    private let placeholderLabel = UILabel()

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

        placeholderLabel.text = ";; This is an iOS scratch buffer."
        placeholderLabel.numberOfLines = 0
        placeholderLabel.lineBreakMode = .byWordWrapping
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: ScratchUITextView, _) in
            self.lastLayoutKey = nil
            self.setNeedsLayout()
            self.onContentSizeCategoryChanged?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        lastLayoutKey = nil
        setNeedsLayout()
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

    public func updatePlaceholder(isEmpty: Bool) {
        if placeholderLabel.isHidden == isEmpty {
            placeholderLabel.isHidden = !isEmpty
        }
    }

    public func updatePlaceholder(text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat) {
        let resolvedColor = color.resolvedColor(with: traitCollection)
        let key = PlaceholderStyleKey(
            text: text,
            fontName: font.fontName,
            fontSize: font.pointSize,
            color: resolvedColor,
            lineSpacing: lineSpacing
        )
        guard key != lastPlaceholderStyleKey else { return }
        lastPlaceholderStyleKey = key

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        placeholderLabel.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
        )
        layoutPlaceholder()
    }

    private func layoutPlaceholder() {
        guard bounds.width > 0 else { return }
        let padding = textContainer.lineFragmentPadding
        let leftX = textContainerInset.left + padding
        let rightEdge = bounds.width - textContainerInset.right - padding
        let availW = max(80, rightEdge - leftX)
        placeholderLabel.preferredMaxLayoutWidth = availW
        let fitted = placeholderLabel.sizeThatFits(CGSize(width: availW, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(
            x: leftX,
            y: textContainerInset.top,
            width: availW,
            height: max(24, ceil(fitted.height))
        )
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let topInset = scaledTopChromeInset
        let effectiveHasFoldGutter = hasFoldGutter && headingFoldingEnabled && (markdownEnabled || orgModeEnabled)
        let key = LayoutKey(
            width: bounds.width,
            height: bounds.height,
            safeLeft: safeAreaInsets.left,
            safeRight: safeAreaInsets.right,
            hasFoldGutter: effectiveHasFoldGutter,
            topInset: topInset
        )
        if bounds.width > 0 && key != lastLayoutKey {
            lastLayoutKey = key
            let usableWidth = max(0, bounds.width - safeAreaInsets.left - safeAreaInsets.right)
            let isWide = usableWidth > 808
            let baseHInset: CGFloat = isWide ? floor((usableWidth - 760) / 2.0) : 16
            let leftInset = safeAreaInsets.left + (effectiveHasFoldGutter ? max(baseHInset, 44) : baseHInset)
            let rightInset = safeAreaInsets.right + baseHInset
            let bottomInset = max(140, floor(bounds.height * 0.42))
            textContainerInset = UIEdgeInsets(top: topInset, left: leftInset, bottom: bottomInset, right: rightInset)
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
        handlePasteProviders(itemProviders)
    }

    /// Strips rich HTML on Cmd+V / system menu Paste and saves images/PDFs/files as attachments
    /// without re-reading `UIPasteboard.general` after `itemProviders` (avoids duplicate paste prompt).
    public override func paste(_ sender: Any?) {
        let providers = UIPasteboard.general.itemProviders
        if !providers.isEmpty {
            handlePasteProviders(providers)
            return
        }
        EditorPasteAndDropHandler.performDirectPasteboardFallback(
            onPlainText: { [weak self] text in self?.deliverPlainTextPaste(text) },
            onTransferItems: { [weak self] items in self?.onTransferItemsPasteRequest?(items) },
            onEmpty: { [weak self] in self?.onEmptyClipboardPaste?() }
        )
    }

    private func handlePasteProviders(_ providers: [NSItemProvider]) {
        EditorPasteAndDropHandler.loadProviders(providers, mode: .paste) { [weak self] result in
            guard let self else {
                result.cleanupAllStagedFiles()
                return
            }
            if result.hasAttachments {
                self.onTransferItemsPasteRequest?(result.items)
            } else if let text = result.combinedPlainText {
                self.deliverPlainTextPaste(text)
            } else if result.firstError == nil {
                self.onEmptyClipboardPaste?()
            }
            if let err = result.firstError {
                self.onAttachmentError?(err)
            }
        }
    }

    private func deliverPlainTextPaste(_ text: String) {
        let finalText: String
        let strippedCount: Int
        if cleanTrackingLinksEnabled {
            let result = ScratchbufURLCleaner.cleanTrackingLinks(in: text)
            finalText = result.cleaned
            strippedCount = result.strippedCount
        } else {
            finalText = text
            strippedCount = 0
        }
        if let handler = onPlainTextPasteRequest {
            handler(finalText)
        } else if let range = selectedTextRange {
            replace(range, withText: finalText)
        }
        if strippedCount > 0 {
            onCleanedTrackingLinks?(strippedCount)
        }
    }

    private static func makePriorityKeyCommand(title: String, action: Selector, input: String, modifierFlags: UIKeyModifierFlags) -> UIKeyCommand {
        let cmd = UIKeyCommand(title: title, action: action, input: input, modifierFlags: modifierFlags)
        cmd.wantsPriorityOverSystemBehavior = true
        return cmd
    }

    public override var keyCommands: [UIKeyCommand]? {
        var cmds: [UIKeyCommand] = [
            UIKeyCommand(
                title: prependCapturesEnabled ? "Paste & Prepend to Top" : "Paste & Append to Bottom",
                action: #selector(cmdPasteAppend),
                input: "v",
                modifierFlags: [.command, .shift, .alternate]
            ),
            Self.makePriorityKeyCommand(title: "Insert Literal Newline", action: #selector(cmdLiteralNewline), input: "\r", modifierFlags: .shift),
            Self.makePriorityKeyCommand(title: "Cancel Ghost / Selection", action: #selector(cmdCancel), input: "g", modifierFlags: .control),
            Self.makePriorityKeyCommand(title: "Dismiss Ghost / Hide Keyboard", action: #selector(cmdEscape), input: UIKeyCommand.inputEscape, modifierFlags: []),
            Self.makePriorityKeyCommand(title: "Indent Line", action: #selector(cmdIndent), input: "]", modifierFlags: .command),
            Self.makePriorityKeyCommand(title: "Outdent Line", action: #selector(cmdOutdent), input: "[", modifierFlags: .command),
        ]
        if (orgModeEnabled || markdownEnabled) && headingFoldingEnabled {
            cmds.append(Self.makePriorityKeyCommand(title: "Cycle Outline", action: #selector(cmdShiftTab), input: "\t", modifierFlags: .shift))
        } else {
            cmds.append(Self.makePriorityKeyCommand(title: "Outdent Line", action: #selector(cmdShiftTab), input: "\t", modifierFlags: .shift))
        }
        if markdownEnabled || orgModeEnabled {
            cmds.append(Self.makePriorityKeyCommand(title: "Toggle Checkbox", action: #selector(cmdToggleCheckbox), input: ".", modifierFlags: .command))
        }
        if orgModeEnabled {
            cmds.append(Self.makePriorityKeyCommand(title: "Cycle Org Task State", action: #selector(cmdCycleTodo), input: "t", modifierFlags: [.command, .shift]))
        }
        if arrangeAndSweepTasksEnabled {
            cmds.append(Self.makePriorityKeyCommand(title: "Move Line Up", action: #selector(cmdMoveLineUp), input: UIKeyCommand.inputUpArrow, modifierFlags: .alternate))
            cmds.append(Self.makePriorityKeyCommand(title: "Move Line Down", action: #selector(cmdMoveLineDown), input: UIKeyCommand.inputDownArrow, modifierFlags: .alternate))
        }
        return cmds
    }

    @objc private func cmdPasteAppend() { onHardwareShortcut?("paste_append") }
    @objc private func cmdLiteralNewline() { onHardwareShortcut?("literal_newline") }
    @objc private func cmdCancel() { onHardwareShortcut?("cancel") }
    @objc private func cmdEscape() { onHardwareShortcut?("escape") }
    @objc private func cmdIndent() { onHardwareShortcut?("indent") }
    @objc private func cmdOutdent() { onHardwareShortcut?("outdent") }
    @objc private func cmdShiftTab() { onHardwareShortcut?("shift_tab") }
    @objc private func cmdToggleCheckbox() { onHardwareShortcut?("toggle_checkbox") }
    @objc private func cmdCycleTodo() { onHardwareShortcut?("cycle_todo") }
    @objc private func cmdMoveLineUp() { onHardwareShortcut?("move_line_up") }
    @objc private func cmdMoveLineDown() { onHardwareShortcut?("move_line_down") }
}

// MARK: - Coordinator Drag-and-Drop Conformance (`UITextDropDelegate`)

extension ScratchEditorView.Coordinator: UITextDropDelegate {
    public func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willBecomeEditableForDrop drop: any UITextDropRequest) -> UITextDropEditability { .yes }

    public func textDroppableView(_ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: any UITextDropRequest) -> UITextDropProposal {
        EditorPasteAndDropHandler.proposalForDrop(drop)
    }

    public func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: any UITextDropRequest) {
        guard !drop.isSameView, let tv = textDroppableView as? ScratchUITextView else { return }
        let dropVisOffset = tv.offset(from: tv.beginningOfDocument, to: drop.dropPosition)
        EditorPasteAndDropHandler.handleDrop(drop) { [weak self, weak tv] result in
            guard let self, let tv else { result.cleanupAllStagedFiles(); return }
            if result.hasAttachments {
                self.handleIncomingTransferItems(result.items, dropVisibleOffset: dropVisOffset, in: tv)
            } else if let text = result.combinedPlainText {
                let finalText: String
                let strippedCount: Int
                if self.preferences.cleanTrackingLinksEnabled {
                    let cleaned = ScratchbufURLCleaner.cleanTrackingLinks(in: text)
                    finalText = cleaned.cleaned
                    strippedCount = cleaned.strippedCount
                } else {
                    finalText = text
                    strippedCount = 0
                }
                tv.selectedRange = NSRange(location: min(max(0, dropVisOffset), (tv.text as NSString).length), length: 0)
                let didApply = self.insertText(finalText, into: tv)
                if didApply && strippedCount > 0 {
                    let noun = strippedCount == 1 ? "link" : "links"
                    self.store.showToast("Cleaned \(strippedCount) tracking \(noun)")
                }
            }
            if let err = result.firstError { self.store.showToast(err, isError: true) }
        }
    }

    func handleIncomingTransferItems(_ items: [ScratchbufIncomingTransferItem], dropVisibleOffset: Int?, in tv: ScratchUITextView) {
        guard !items.isEmpty else { return }
        Task { @MainActor [weak self, weak tv] in
            guard let self, let tv else { items.forEach { $0.cleanupStagedFileIfNeeded() }; return }
            let (combined, attachmentCount, cleanedLinksCount) = await EditorPasteAndDropHandler.resolveTransferItems(items, store: self.store, preferences: self.preferences)
            guard !combined.isEmpty else { return }
            self.haptics.subtleTap()
            let rawRange = self.projection.visibleToRawRange(self.resolvedInsertionVisibleRange(dropVisibleOffset: dropVisibleOffset, in: tv))
            let targetRawCaret = rawRange.location + (combined as NSString).length
            let didApply = self.replaceRawRangeUndoably(rawRange, with: combined, targetRawCaret: targetRawCaret, in: tv)
            guard didApply else { return }
            let updatedMax = tv.textStorage.length
            let scrollRange: NSRange
            if self.didRewriteBufferDuringReplace {
                let liveSel = self.clampedVisibleSelection(in: tv)
                scrollRange = NSRange(location: liveSel.location, length: 0)
            } else {
                let visLoc = self.mapRawToVisibleCaret(targetRawCaret, fallbackLength: updatedMax)
                scrollRange = NSRange(location: visLoc, length: 0)
            }
            EditorOverlayManager.scrollToRangeCleanly(scrollRange, in: tv, toBottom: scrollRange.location >= updatedMax)
            if attachmentCount > 1 {
                self.store.showToast("Attached \(attachmentCount) items")
            } else if cleanedLinksCount > 0 {
                let noun = cleanedLinksCount == 1 ? "link" : "links"
                self.store.showToast("Cleaned \(cleanedLinksCount) tracking \(noun)")
            }
        }
    }
}
#endif
