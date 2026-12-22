// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

private struct ShareLoadedPayload: Sendable {
    let text: String
    let attachments: [PendingAttachmentItem]
    let skippedOversizedCount: Int
}

private enum StageAttemptResult: Sendable {
    case staged(PendingAttachmentItem)
    case oversized
    case failed
}

/// Lightweight Share Sheet extension ("Append to *scratch*") accepting plain text, RTF/HTML,
/// web URLs, Safari web pages, photos, screenshots, PDFs, and files. Stages binary attachments
/// into the shared App Group container (<= 50 MB each), enqueues atomic IPC items, and refreshes
/// the preview widget timeline.
@MainActor
final class ShareViewController: UIViewController {
    private nonisolated static let maxTextFileBytes = 65_536
    private nonisolated static let maxRichTextFileBytes = 262_144
    private nonisolated static let maxStagedAttachmentsPerShare = 10

    private var hostingController: UIHostingController<ShareAppendSheet>?
    private var isCommitted = false
    private var isDismissingOrCancelled = false
    private let uncommittedStagedFilenames = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let sheet = ShareAppendSheet(
            loadContent: { [weak self] in
                guard let self else {
                    return ShareLoadedPayload(text: "", attachments: [], skippedOversizedCount: 0)
                }
                return await self.extractSharedPayload()
            },
            onAppend: { [weak self] finalText, attachments in
                guard let self else { return false }
                guard !self.isCommitted else { return true }
                let cleaned = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty || !attachments.isEmpty else { return false }

                var enqueuedAttachments: [PendingAttachmentItem] = []
                for attachment in attachments {
                    guard ScratchbufIPCStore.enqueuePendingAttachment(attachment) else {
                        if !enqueuedAttachments.isEmpty {
                            ScratchbufIPCStore.removeDrainedAttachments(
                                ids: Set(enqueuedAttachments.map(\.id)),
                                deleteStagedFiles: false
                            )
                        }
                        return false
                    }
                    enqueuedAttachments.append(attachment)
                }

                if !cleaned.isEmpty {
                    let item = PendingAppendItem(
                        text: cleaned,
                        source: .shareExtension
                    )
                    guard ScratchbufIPCStore.enqueueAppend(item) else {
                        if !enqueuedAttachments.isEmpty {
                            ScratchbufIPCStore.removeDrainedAttachments(
                                ids: Set(enqueuedAttachments.map(\.id)),
                                deleteStagedFiles: false
                            )
                        }
                        return false
                    }
                }

                self.isCommitted = true
                self.uncommittedStagedFilenames.withLock { $0.removeAll() }
                WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
                self.extensionContext?.completeRequest(returningItems: nil)
                return true
            },
            onCancel: { [weak self] in
                guard let self else { return }
                self.isDismissingOrCancelled = true
                self.cleanupUncommittedAttachments()
                self.extensionContext?.cancelRequest(
                    withError: NSError(domain: "com.theesfeld.scratchbuf.share", code: 0)
                )
            }
        )

        let host = UIHostingController(rootView: sheet)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        self.hostingController = host
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard !isCommitted else { return }
        if let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                guard let self, !context.isCancelled, !self.isCommitted else { return }
                self.isDismissingOrCancelled = true
                self.cleanupUncommittedAttachments()
            }
        } else if isBeingDismissed || isMovingFromParent {
            isDismissingOrCancelled = true
            cleanupUncommittedAttachments()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !isCommitted else { return }
        isDismissingOrCancelled = true
        cleanupUncommittedAttachments()
    }

    deinit {
        cleanupUncommittedAttachments()
    }

    private func recordStagedAttachment(_ attachment: PendingAttachmentItem) -> Bool {
        if isDismissingOrCancelled || Task.isCancelled {
            if let fileURL = ScratchbufIPCStore.stagedAttachmentFileURL(for: attachment) {
                try? FileManager.default.removeItem(at: fileURL)
            }
            return false
        }
        uncommittedStagedFilenames.withLock { _ = $0.insert(attachment.stagedFilename) }
        return true
    }

    private nonisolated func cleanupUncommittedAttachments() {
        let filenames = uncommittedStagedFilenames.withLock { current -> Set<String> in
            let snapshot = current
            current.removeAll()
            return snapshot
        }
        guard !filenames.isEmpty,
              let stagedDir = ScratchbufIPCStore.stagedAttachmentsDirectoryURL() else {
            return
        }
        for filename in filenames {
            let fileURL = stagedDir.appendingPathComponent(filename, isDirectory: false)
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // MARK: - Payload Extraction

    private func extractSharedPayload() async -> ShareLoadedPayload {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            return ShareLoadedPayload(text: "", attachments: [], skippedOversizedCount: 0)
        }

        var foundText: String?
        var foundURL: URL?
        var foundTitle: String?
        var stagedAttachments: [PendingAttachmentItem] = []
        var skippedOversizedCount = 0

        for item in items {
            if foundTitle == nil,
               let attrTitle = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrTitle.isEmpty {
                foundTitle = attrTitle
            }
            guard let providers = item.attachments else { continue }

            for provider in providers {
                guard !isDismissingOrCancelled && !Task.isCancelled else {
                    cleanupUncommittedAttachments()
                    return ShareLoadedPayload(text: "", attachments: [], skippedOversizedCount: 0)
                }
                let suggestedName = provider.suggestedName

                // 1. Photos & screenshots -> stage into App Group staged_attachments/
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if stagedAttachments.count < Self.maxStagedAttachmentsPerShare {
                        switch await stageImageProvider(provider, suggestedName: suggestedName) {
                        case .staged(let attachment):
                            if recordStagedAttachment(attachment) {
                                stagedAttachments.append(attachment)
                            }
                        case .oversized:
                            skippedOversizedCount += 1
                        case .failed:
                            break
                        }
                    }
                    continue
                }

                // 2. PDFs -> stage into App Group staged_attachments/
                if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                    if stagedAttachments.count < Self.maxStagedAttachmentsPerShare {
                        switch await stageFileProvider(
                            provider,
                            typeIdentifier: UTType.pdf.identifier,
                            suggestedName: suggestedName,
                            preferredExtension: "pdf",
                            isImage: false
                        ) {
                        case .staged(let attachment):
                            if recordStagedAttachment(attachment) {
                                stagedAttachments.append(attachment)
                            }
                        case .oversized:
                            skippedOversizedCount += 1
                        case .failed:
                            break
                        }
                    }
                    continue
                }

                // 3. Safari Web Page property list
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier),
                   let plistResult = await loadPropertyList(from: provider) {
                    if foundURL == nil, let url = plistResult.url, Self.isWebURL(url) {
                        foundURL = url
                    }
                    if foundTitle == nil, let title = plistResult.title {
                        foundTitle = title
                    }
                    if foundText == nil, let text = plistResult.text {
                        foundText = text
                    }
                }

                // 4. Non-text file URLs -> load actual file URL via UTType.fileURL and stage file content off MainActor
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) {
                    if let fileURL = await loadURL(from: provider, typeIdentifier: UTType.fileURL.identifier),
                       fileURL.isFileURL {
                        if stagedAttachments.count < Self.maxStagedAttachmentsPerShare {
                            let ext = fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension
                            let isImg = Self.isImageURL(fileURL)
                            let result = await Task.detached(priority: .userInitiated) {
                                Self.stageFileFromDisk(
                                    fileURL,
                                    suggestedName: suggestedName,
                                    preferredExtension: ext,
                                    isImage: isImg
                                )
                            }.value
                            switch result {
                            case .staged(let attachment):
                                if recordStagedAttachment(attachment) {
                                    stagedAttachments.append(attachment)
                                }
                                continue
                            case .oversized:
                                skippedOversizedCount += 1
                                continue
                            case .failed:
                                break
                            }
                        } else {
                            continue
                        }
                    }
                }

                // 4b. Web URL (and any non-text file URL advertised only under UTType.url)
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let url = await loadURL(from: provider, typeIdentifier: UTType.url.identifier) {
                        if Self.isWebURL(url) {
                            if foundURL == nil {
                                foundURL = url
                            }
                        } else if url.isFileURL,
                                  !provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                                  !provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier),
                                  !provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) {
                            if stagedAttachments.count < Self.maxStagedAttachmentsPerShare {
                                let ext = url.pathExtension.isEmpty ? nil : url.pathExtension
                                let isImg = Self.isImageURL(url)
                                let result = await Task.detached(priority: .userInitiated) {
                                    Self.stageFileFromDisk(
                                        url,
                                        suggestedName: suggestedName,
                                        preferredExtension: ext,
                                        isImage: isImg
                                    )
                                }.value
                                switch result {
                                case .staged(let attachment):
                                    if recordStagedAttachment(attachment) {
                                        stagedAttachments.append(attachment)
                                    }
                                case .oversized:
                                    skippedOversizedCount += 1
                                case .failed:
                                    break
                                }
                            }
                            continue
                        }
                    }
                }

                // 5. Plain text
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadPlainText(from: provider) {
                        foundText = text
                    }
                }

                // 6. RTF plain-text extraction (local parser only)
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier) {
                    if let text = await loadRTFText(from: provider) {
                        foundText = text
                    }
                }

                // 7. HTML plain-text extraction (pure offline stripper — NO WebKit)
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) {
                    if let text = await loadHTMLText(from: provider) {
                        foundText = text
                    }
                }

                // 8. Fallback for non-text binary file providers via a concrete non-fileURL type identifier
                if !provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier),
                   !provider.hasItemConformingToTypeIdentifier(UTType.html.identifier),
                   let fallbackTypeID = Self.nonFileURLFallbackTypeIdentifier(for: provider) {
                    if stagedAttachments.count < Self.maxStagedAttachmentsPerShare {
                        let preferredExt = UTType(fallbackTypeID)?.preferredFilenameExtension
                        switch await stageFileProvider(
                            provider,
                            typeIdentifier: fallbackTypeID,
                            suggestedName: suggestedName,
                            preferredExtension: preferredExt,
                            isImage: false
                        ) {
                        case .staged(let attachment):
                            if recordStagedAttachment(attachment) {
                                stagedAttachments.append(attachment)
                            }
                        case .oversized:
                            skippedOversizedCount += 1
                        case .failed:
                            break
                        }
                    }
                    continue
                }

                // 9. Generic UTF-8 Data fallback (bounded, never binary)
                if foundText == nil, foundURL == nil, stagedAttachments.isEmpty,
                   provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
                    if let text = await loadUTF8DataFallback(from: provider) {
                        foundText = text
                    } else if stagedAttachments.count < Self.maxStagedAttachmentsPerShare {
                        switch await stageFileProvider(
                            provider,
                            typeIdentifier: UTType.data.identifier,
                            suggestedName: suggestedName,
                            preferredExtension: nil,
                            isImage: false
                        ) {
                        case .staged(let attachment):
                            if recordStagedAttachment(attachment) {
                                stagedAttachments.append(attachment)
                            }
                        case .oversized:
                            skippedOversizedCount += 1
                        case .failed:
                            break
                        }
                    }
                }
            }

            if foundText == nil,
               let contentText = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !contentText.isEmpty {
                foundText = contentText
            }
        }

        let trimmedText = foundText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let urlString = foundURL?.absoluteString

        let resolvedText: String
        if !trimmedText.isEmpty, let urlString, !trimmedText.contains(urlString) {
            resolvedText = "\(trimmedText)\n\(urlString)"
        } else if !trimmedText.isEmpty {
            resolvedText = trimmedText
        } else if let urlString {
            if let title = foundTitle, !title.isEmpty, !title.contains(urlString) {
                resolvedText = "\(title) — \(urlString)"
            } else {
                resolvedText = urlString
            }
        } else if stagedAttachments.isEmpty {
            resolvedText = foundTitle ?? ""
        } else {
            resolvedText = ""
        }

        return ShareLoadedPayload(
            text: resolvedText,
            attachments: stagedAttachments,
            skippedOversizedCount: skippedOversizedCount
        )
    }

    // MARK: - Attachment Staging (Disk-Streamed, <= 50 MB, Security-Scoped)

    private func stageImageProvider(
        _ provider: NSItemProvider,
        suggestedName: String?
    ) async -> StageAttemptResult {
        let preferredType = Self.preferredImageTypeIdentifier(for: provider)
        let preferredExt = UTType(preferredType)?.preferredFilenameExtension ?? "jpg"

        let fileResult = await stageFileProvider(
            provider,
            typeIdentifier: preferredType,
            suggestedName: suggestedName,
            preferredExtension: preferredExt,
            isImage: true
        )
        switch fileResult {
        case .staged, .oversized:
            return fileResult
        case .failed:
            break
        }

        // Fallback for in-memory UIImage providers (e.g., screenshot markup sheets)
        if provider.canLoadObject(ofClass: UIImage.self) {
            let encoded: (data: Data, ext: String)? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                    guard let image = object as? UIImage else {
                        continuation.resume(returning: nil)
                        return
                    }
                    if let png = image.pngData() {
                        continuation.resume(returning: (png, "png"))
                    } else if let jpeg = image.jpegData(compressionQuality: 0.9) {
                        continuation.resume(returning: (jpeg, "jpg"))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let encoded {
                let fallbackName = Self.resolvedOriginalFilename(
                    suggestedName: suggestedName,
                    sourceURL: nil,
                    preferredExtension: encoded.ext,
                    isImage: true
                )
                let rawData = encoded.data
                return await Task.detached(priority: .userInitiated) {
                    Self.stageRawData(rawData, originalFilename: fallbackName, isImage: true)
                }.value
            }
        }

        return .failed
    }

    private func stageFileProvider(
        _ provider: NSItemProvider,
        typeIdentifier: String,
        suggestedName: String?,
        preferredExtension: String?,
        isImage: Bool
    ) async -> StageAttemptResult {
        // `public.file-url` returns the serialized URL string rather than file contents;
        // callers must resolve file URLs via `loadItem` + `stageFileFromDisk`.
        guard typeIdentifier != UTType.fileURL.identifier else {
            return .failed
        }
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: .failed)
                    return
                }
                let detectedImage = isImage || Self.isImageURL(tempURL)
                let result = Self.stageFileFromDisk(
                    tempURL,
                    suggestedName: suggestedName,
                    preferredExtension: preferredExtension,
                    isImage: detectedImage
                )
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func nonFileURLFallbackTypeIdentifier(for provider: NSItemProvider) -> String? {
        let excluded: Set<String> = [
            UTType.fileURL.identifier,
            UTType.url.identifier,
            UTType.data.identifier,
            UTType.item.identifier,
            UTType.content.identifier,
            UTType.propertyList.identifier,
        ]
        for typeID in provider.registeredTypeIdentifiers where !excluded.contains(typeID) {
            if let utType = UTType(typeID),
               utType.conforms(to: .data),
               !utType.conforms(to: .url),
               !utType.conforms(to: .text) {
                return typeID
            }
        }
        return nil
    }

    private nonisolated static func preferredImageTypeIdentifier(for provider: NSItemProvider) -> String {
        let candidates: [UTType] = [.heic, .png, .jpeg, .webP, .gif, .tiff, .image]
        for candidate in candidates where provider.hasItemConformingToTypeIdentifier(candidate.identifier) {
            return candidate.identifier
        }
        return UTType.image.identifier
    }

    private nonisolated static func stageFileFromDisk(
        _ sourceURL: URL,
        suggestedName: String?,
        preferredExtension: String?,
        isImage: Bool
    ) -> StageAttemptResult {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if values?.isDirectory == true {
            return .failed
        }
        if let fileSize = values?.fileSize, Int64(fileSize) > ScratchbufBranding.maxStagedAttachmentBytes {
            return .oversized
        }

        guard let stagedDir = ScratchbufIPCStore.stagedAttachmentsDirectoryURL() else {
            return .failed
        }

        let id = UUID().uuidString.lowercased()
        let originalFilename = resolvedOriginalFilename(
            suggestedName: suggestedName,
            sourceURL: sourceURL,
            preferredExtension: preferredExtension,
            isImage: isImage
        )
        let stagedFilename = makeStagedFilename(id: id, originalFilename: originalFilename)
        let destURL = stagedDir.appendingPathComponent(stagedFilename, isDirectory: false)

        do {
            try? FileManager.default.removeItem(at: destURL)
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: destURL.path
            )
            let copiedSize = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                .map { Int64($0) }
                ?? Int64(values?.fileSize ?? 0)
            if copiedSize > ScratchbufBranding.maxStagedAttachmentBytes {
                try? FileManager.default.removeItem(at: destURL)
                return .oversized
            }
            let item = PendingAttachmentItem(
                id: id,
                stagedFilename: stagedFilename,
                originalFilename: originalFilename,
                displayLabel: originalFilename,
                byteCount: copiedSize,
                isImage: isImage
            )
            return .staged(item)
        } catch {
            try? FileManager.default.removeItem(at: destURL)
            return .failed
        }
    }

    private nonisolated static func stageRawData(
        _ data: Data,
        originalFilename: String,
        isImage: Bool
    ) -> StageAttemptResult {
        let byteCount = Int64(data.count)
        guard byteCount > 0 else { return .failed }
        guard byteCount <= ScratchbufBranding.maxStagedAttachmentBytes else { return .oversized }
        guard let stagedDir = ScratchbufIPCStore.stagedAttachmentsDirectoryURL() else { return .failed }

        let id = UUID().uuidString.lowercased()
        let stagedFilename = makeStagedFilename(id: id, originalFilename: originalFilename)
        let destURL = stagedDir.appendingPathComponent(stagedFilename, isDirectory: false)

        do {
            do {
                try data.write(to: destURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                try data.write(to: destURL, options: [.atomic])
            }
            let item = PendingAttachmentItem(
                id: id,
                stagedFilename: stagedFilename,
                originalFilename: originalFilename,
                displayLabel: originalFilename,
                byteCount: byteCount,
                isImage: isImage
            )
            return .staged(item)
        } catch {
            try? FileManager.default.removeItem(at: destURL)
            return .failed
        }
    }

    private nonisolated static func resolvedOriginalFilename(
        suggestedName: String?,
        sourceURL: URL?,
        preferredExtension: String?,
        isImage: Bool
    ) -> String {
        let rawCandidate: String
        if let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty {
            rawCandidate = (suggested as NSString).lastPathComponent
        } else if let urlName = sourceURL?.lastPathComponent, !urlName.isEmpty, urlName != "/" {
            rawCandidate = urlName
        } else {
            rawCandidate = isImage ? "photo" : "attachment"
        }

        let candidateExt = (rawCandidate as NSString).pathExtension
        if candidateExt.isEmpty {
            let extFromURL = sourceURL?.pathExtension ?? ""
            let chosenExt = !extFromURL.isEmpty ? extFromURL : (preferredExtension ?? (isImage ? "jpg" : "bin"))
            return "\(rawCandidate).\(chosenExt)"
        }
        return rawCandidate
    }

    private nonisolated static func makeStagedFilename(id: String, originalFilename: String) -> String {
        let ext = sanitizeToken((originalFilename as NSString).pathExtension, maxLength: 16)
        let baseRaw = (originalFilename as NSString).deletingPathExtension
        let base = sanitizeToken(baseRaw, maxLength: 64)
        let safeBase = base.isEmpty ? "file" : base
        let suffix = ext.isEmpty ? safeBase : "\(safeBase).\(ext)"
        let combined = "\(id)-\(suffix)"
        return String(combined.prefix(128))
    }

    private nonisolated static func sanitizeToken(_ raw: String, maxLength: Int) -> String {
        var result = ""
        result.reserveCapacity(min(raw.count, maxLength))
        var prevDot = false
        for scalar in raw.unicodeScalars {
            let isAllowed = (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
                || scalar == "."
            if isAllowed {
                if scalar == "." {
                    if result.isEmpty || prevDot { continue }
                    prevDot = true
                } else {
                    prevDot = false
                }
                result.unicodeScalars.append(scalar)
            } else if scalar == " " {
                if !result.isEmpty && !result.hasSuffix("-") {
                    result.append("-")
                    prevDot = false
                }
            }
            if result.count >= maxLength { break }
        }
        while result.hasSuffix(".") || result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    private nonisolated static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private nonisolated static func isImageURL(_ url: URL) -> Bool {
        guard !url.pathExtension.isEmpty,
              let utType = UTType(filenameExtension: url.pathExtension) else {
            return false
        }
        return utType.conforms(to: .image)
    }

    // MARK: - Bounded Text / URL / Offline HTML Loaders

    private nonisolated static func readBoundedFileData(from url: URL, maxBytes: Int) -> Data? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]) {
            if values.isDirectory == true { return nil }
            if let fileSize = values.fileSize, fileSize > maxBytes {
                return nil
            }
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private func loadPropertyList(from provider: NSItemProvider) async -> (url: URL?, title: String?, text: String?)? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { item, _ in
                guard let dict = item as? [AnyHashable: Any] else {
                    continuation.resume(returning: nil)
                    return
                }
                let payload = (dict[NSExtensionJavaScriptPreprocessingResultsKey] as? [AnyHashable: Any]) ?? dict
                let urlStr = (payload["URL"] as? String)
                    ?? (payload["url"] as? String)
                    ?? (payload["href"] as? String)
                let title = (payload["title"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let selection = ((payload["selection"] as? String) ?? (payload["text"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let url = urlStr.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                let cleanTitle = (title?.isEmpty == false) ? title : nil
                let cleanText = (selection?.isEmpty == false) ? selection : nil
                if url != nil || cleanTitle != nil || cleanText != nil {
                    continuation.resume(returning: (url, cleanTitle, cleanText))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadURL(
        from provider: NSItemProvider,
        typeIdentifier: String = UTType.url.identifier
    ) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String,
                          let url = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines)),
                          url.scheme != nil {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          data.count <= Self.maxTextFileBytes {
                    if let url = URL(dataRepresentation: data, relativeTo: nil), url.scheme != nil {
                        continuation.resume(returning: url)
                    } else if let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              let url = URL(string: str),
                              url.scheme != nil {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(returning: nil)
                    }
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let attr = item as? NSAttributedString {
                    continuation.resume(returning: attr.string)
                } else if let data = item as? Data,
                          data.count <= Self.maxTextFileBytes,
                          let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else if let url = item as? URL,
                          let data = Self.readBoundedFileData(from: url, maxBytes: Self.maxTextFileBytes),
                          let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadRTFText(from provider: NSItemProvider) async -> String? {
        let rawData = await loadBoundedRichData(from: provider, type: .rtf)
        guard let rawData, !rawData.isEmpty else { return nil }
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: NSAttributedString.DocumentType.rtf]
        if let attr = try? NSAttributedString(data: rawData, options: options, documentAttributes: nil) {
            let trimmed = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private func loadHTMLText(from provider: NSItemProvider) async -> String? {
        let rawData = await loadBoundedRichData(from: provider, type: .html)
        guard let rawData, !rawData.isEmpty else { return nil }
        let htmlString = String(data: rawData, encoding: .utf8) ?? String(data: rawData, encoding: .isoLatin1)
        guard let htmlString else { return nil }
        let stripped = Self.stripHTMLToPlainText(htmlString)
        return stripped.isEmpty ? nil : stripped
    }

    private func loadBoundedRichData(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let data = item as? Data, data.count <= Self.maxRichTextFileBytes {
                    continuation.resume(returning: data)
                } else if let str = item as? String {
                    let data = Data(str.utf8)
                    continuation.resume(returning: data.count <= Self.maxRichTextFileBytes ? data : nil)
                } else if let url = item as? URL,
                          let data = Self.readBoundedFileData(from: url, maxBytes: Self.maxRichTextFileBytes) {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadUTF8DataFallback(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.data.identifier, options: nil) { item, _ in
                let data: Data?
                if let raw = item as? Data, raw.count <= Self.maxTextFileBytes {
                    data = raw
                } else if let url = item as? URL {
                    data = Self.readBoundedFileData(from: url, maxBytes: Self.maxTextFileBytes)
                } else {
                    data = nil
                }
                guard let data, !data.isEmpty, data.count <= Self.maxTextFileBytes,
                      !data.contains(0),
                      let str = String(data: data, encoding: .utf8) else {
                    continuation.resume(returning: nil)
                    return
                }
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
            }
        }
    }

    /// Pure offline HTML-to-plain-text stripper (zero WebKit, zero network access).
    private nonisolated static func stripHTMLToPlainText(_ html: String) -> String {
        var text = html

        let stripPatterns: [(pattern: String, replacement: String)] = [
            ("<!--([\\s\\S]*?)-->", ""),
            ("<script\\b[^>]*>[\\s\\S]*?</script>", ""),
            ("<style\\b[^>]*>[\\s\\S]*?</style>", ""),
            ("<br\\s*/?>", "\n"),
            ("</(p|div|li|tr|h[1-6]|blockquote)>", "\n"),
            ("<[^>]+>", ""),
        ]

        for entry in stripPatterns {
            if let regex = try? NSRegularExpression(pattern: entry.pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: entry.replacement)
            }
        }

        // Decode numeric HTML entities (&#123; and &#x1F;)
        if let numericRegex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|\\d+);", options: []) {
            let ns = text as NSString
            let matches = numericRegex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
            var decoded = text
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: decoded),
                      let codeRange = Range(match.range(at: 1), in: decoded) else {
                    continue
                }
                let token = String(decoded[codeRange])
                let codePoint: UInt32?
                if token.hasPrefix("x") || token.hasPrefix("X") {
                    codePoint = UInt32(token.dropFirst(), radix: 16)
                } else {
                    codePoint = UInt32(token, radix: 10)
                }
                if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                    decoded.replaceSubrange(fullRange, with: String(scalar))
                }
            }
            text = decoded
        }

        // Decode common named HTML entities (&amp; decoded last to avoid double-unescaping)
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")

        // Normalize CRLF and collapse excessive blank lines
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        while text.contains("\n\n\n") {
            text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Share Sheet View

private struct ShareAppendSheet: View {
    let loadContent: @MainActor () async -> ShareLoadedPayload
    let onAppend: @MainActor (String, [PendingAttachmentItem]) -> Bool
    let onCancel: @MainActor () -> Void

    @State private var text: String = ""
    @State private var attachments: [PendingAttachmentItem] = []
    @State private var skippedOversizedCount: Int = 0
    @State private var isLoaded = false
    @State private var hasCommitted = false
    @State private var saveErrorMessage: String?

    private var canAppend: Bool {
        !hasCommitted && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if !isLoaded {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Preparing…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .accessibilityElement(children: .combine)
                }

                if let saveErrorMessage {
                    Text(saveErrorMessage)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }

                if skippedOversizedCount > 0 {
                    Text(
                        "\(skippedOversizedCount) \(skippedOversizedCount == 1 ? "file" : "files") skipped (exceeds 50 MB limit)."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, saveErrorMessage == nil ? 8 : 0)
                }

                if !attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(attachments) { attachment in
                                HStack(spacing: 6) {
                                    Image(systemName: attachment.isImage ? "photo" : "doc.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(attachment.displayLabel)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(ByteCountFormatter.string(fromByteCount: attachment.byteCount, countStyle: .file))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, (saveErrorMessage == nil && skippedOversizedCount == 0) ? 12 : 0)
                }

                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("Note to append to *scratch*")
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty && !attachments.isEmpty {
                            Text("Optional note to append with \(attachments.count == 1 ? "attachment" : "attachments")…")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 17)
                                .padding(.vertical, 20)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, (isLoaded && attachments.isEmpty && saveErrorMessage == nil && skippedOversizedCount == 0) ? 12 : 0)
                    .padding(.bottom, 16)
            }
            .navigationTitle("Append to *scratch*")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Append") {
                        guard !hasCommitted else { return }
                        let ok = onAppend(text, attachments)
                        if ok {
                            hasCommitted = true
                            saveErrorMessage = nil
                        } else {
                            saveErrorMessage = "Could not save to *scratch*. Please try again."
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canAppend)
                }
            }
        }
        .task {
            guard !isLoaded else { return }
            let payload = await loadContent()
            text = payload.text
            attachments = payload.attachments
            skippedOversizedCount = payload.skippedOversizedCount
            isLoaded = true
        }
    }
}
