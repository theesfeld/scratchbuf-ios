// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import os

// MARK: - Serial Background File Actor

/// Serial background actor that executes disk and coordinated I/O off `@MainActor`
/// without spawning ad-hoc detached tasks or racing concurrent writes.
public actor ScratchbufFileActor {
    public init() {}

    public func perform<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
        try work()
    }

    public func perform<T: Sendable>(_ work: @Sendable () -> T) -> T {
        work()
    }
}

// MARK: - Live NSFilePresenter Observer (F6.1)

/// Lightweight, Swift-6-safe `NSFilePresenter` that observes external edits to a linked
/// iCloud Drive / Files document (for example, edits from a Mac or Split View editor).
public final class ScratchbufLinkedFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    public let presentedItemURL: URL?
    public let presentedItemOperationQueue: OperationQueue

    private let securityScopeURL: URL
    private let onExternalChange: @Sendable () -> Void

    private struct LifecycleState: Sendable {
        var isRegistered: Bool = false
        var didStartScope: Bool = false
    }

    private let stateLock = OSAllocatedUnfairLock<LifecycleState>(initialState: LifecycleState())

    public init(
        presentedItemURL: URL,
        securityScopeURL: URL? = nil,
        onExternalChange: @escaping @Sendable () -> Void
    ) {
        self.presentedItemURL = presentedItemURL
        self.securityScopeURL = securityScopeURL ?? presentedItemURL
        self.onExternalChange = onExternalChange
        let queue = OperationQueue()
        queue.name = "com.theesfeld.scratchbuf.filepresenter"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        self.presentedItemOperationQueue = queue
        super.init()
    }

    public func start() {
        let shouldRegister: Bool = stateLock.withLock { state in
            guard !state.isRegistered else { return false }
            state.didStartScope = securityScopeURL.startAccessingSecurityScopedResource()
            state.isRegistered = true
            return true
        }
        if shouldRegister {
            NSFileCoordinator.addFilePresenter(self)
        }
    }

    public func stop() {
        let teardown: (unregister: Bool, stopScope: Bool) = stateLock.withLock { state in
            let wasRegistered = state.isRegistered
            let hadScope = state.didStartScope
            state.isRegistered = false
            state.didStartScope = false
            return (wasRegistered, hadScope)
        }
        if teardown.unregister {
            NSFileCoordinator.removeFilePresenter(self)
        }
        if teardown.stopScope {
            securityScopeURL.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        stop()
    }

    public func presentedItemDidChange() {
        onExternalChange()
    }
}

// MARK: - Atomic Local Persistence, Split Archives & Coordinated Two-Way File Sync

public struct ScratchbufDocumentIO: Sendable {
    public static let maxAttachmentBytes: Int = 52_428_800
    public static let maxAttachmentFilenameBytes: Int = 128

    private static let staleTempPrefixes = [
        "scratchbuf-incoming-",
        "scratchbuf-photo-",
        "scratchbuf-scan-",
        "scratchbuf-attach-",
    ]

    public let baseDirectory: URL
    public let quickLookStagingDirectory: URL
    public let isDefaultStorage: Bool

    /// Serializes local sandbox persistence (`scratch.txt`, `fold_state.json`, archives, IPC mirror).
    public let localActor = ScratchbufFileActor()
    /// Serializes external/iCloud `NSFileCoordinator` operations separately so slow downloads never stall local saves.
    private let externalActor = ScratchbufFileActor()

    public init(baseDirectory: URL? = nil, quickLookStagingDirectory: URL? = nil) {
        self.isDefaultStorage = (baseDirectory == nil)
        if let dir = baseDirectory {
            self.baseDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent("scratchbuf", isDirectory: true)
        }
        if let qlDir = quickLookStagingDirectory {
            self.quickLookStagingDirectory = qlDir
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.quickLookStagingDirectory = caches.appendingPathComponent("ql-preview", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    public var attachmentsDirectory: URL {
        baseDirectory.appendingPathComponent("attachments", isDirectory: true)
    }

    public var archivesDirectory: URL {
        baseDirectory.appendingPathComponent("archives", isDirectory: true)
    }

    private var bufferURL: URL { baseDirectory.appendingPathComponent("scratch.txt") }
    private var archivesIndexURL: URL { baseDirectory.appendingPathComponent("archives_index.json") }
    private var legacyArchivesURL: URL { baseDirectory.appendingPathComponent("archives.json") }
    private var foldStateURL: URL { baseDirectory.appendingPathComponent("fold_state.json") }
    private var syncStateURL: URL { baseDirectory.appendingPathComponent("sync_state.json") }

    // MARK: - Local Buffer, Fold State & Sync State Persistence

    public func loadBufferModificationDate() -> Date? {
        guard let values = try? bufferURL.resourceValues(forKeys: [.contentModificationDateKey]) else {
            return nil
        }
        return values.contentModificationDate
    }

    /// Loads `scratch.txt`, distinguishing missing file (fresh install) from corrupt UTF-8 or I/O errors.
    /// Corrupt files are quarantined to `scratch.txt.corrupt-<timestamp>` rather than silently clobbered.
    public func loadBuffer() -> ScratchbufBufferLoadResult {
        do {
            let data = try Data(contentsOf: bufferURL)
            guard let text = String(data: data, encoding: .utf8) else {
                let warning = quarantineFile(at: bufferURL, reason: "Unreadable UTF-8 in scratch.txt")
                return ScratchbufBufferLoadResult(text: "", warning: warning)
            }
            return ScratchbufBufferLoadResult(text: text, warning: nil)
        } catch {
            if Self.isNoSuchFileError(error) {
                return ScratchbufBufferLoadResult(text: "", warning: nil)
            }
            let warning = quarantineFile(at: bufferURL, reason: error.localizedDescription)
            return ScratchbufBufferLoadResult(text: "", warning: warning)
        }
    }

    public func saveBuffer(_ text: String) throws {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        try Self.writeProtected(Data(text.utf8), to: bufferURL)
    }

    public func saveBufferAsync(_ text: String) async throws {
        try await localActor.perform {
            try self.saveBuffer(text)
        }
    }

    public func loadFoldState() -> ScratchbufFoldStateDocument {
        guard let data = try? Data(contentsOf: foldStateURL),
              let doc = try? JSONDecoder().decode(ScratchbufFoldStateDocument.self, from: data) else {
            return ScratchbufFoldStateDocument()
        }
        return doc.sanitized()
    }

    public func saveFoldState(_ doc: ScratchbufFoldStateDocument) {
        let clean = doc.sanitized()
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(clean) else { return }
        try? Self.writeProtected(data, to: foldStateURL)
    }

    public func saveFoldStateAsync(_ doc: ScratchbufFoldStateDocument) async {
        await localActor.perform {
            self.saveFoldState(doc)
        }
    }

    public func loadSyncState() -> ScratchbufSyncStateDocument {
        guard let data = try? Data(contentsOf: syncStateURL),
              let doc = try? JSONDecoder().decode(ScratchbufSyncStateDocument.self, from: data) else {
            return ScratchbufSyncStateDocument()
        }
        return doc
    }

    public func saveSyncState(_ doc: ScratchbufSyncStateDocument) {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(doc) else { return }
        try? Self.writeProtected(data, to: syncStateURL)
    }

    public func saveSyncStateAsync(_ doc: ScratchbufSyncStateDocument) async {
        await localActor.perform {
            self.saveSyncState(doc)
        }
    }

    // MARK: - Split Archive Index (`archives_index.json`) + Lazy Body Files (`archives/<id>.txt`)

    /// Loads `archives_index.json`, transparently migrating legacy monolithic `archives.json` once if present.
    /// Quarantines corrupt index files to `<name>.corrupt-<timestamp>` instead of silently discarding history.
    public func loadArchivesIndex() -> ScratchbufArchivesLoadResult {
        do {
            let data = try Data(contentsOf: archivesIndexURL)
            do {
                let doc = try JSONDecoder().decode(ScratchbufArchiveStoreDocument.self, from: data)
                return ScratchbufArchivesLoadResult(document: doc, warning: nil)
            } catch {
                let warning = quarantineFile(at: archivesIndexURL, reason: "Corrupt archive index JSON")
                return ScratchbufArchivesLoadResult(document: ScratchbufArchiveStoreDocument(), warning: warning)
            }
        } catch {
            if Self.isNoSuchFileError(error) {
                return migrateLegacyMonolithicArchivesIfPresent()
            }
            let warning = quarantineFile(at: archivesIndexURL, reason: error.localizedDescription)
            return ScratchbufArchivesLoadResult(document: ScratchbufArchiveStoreDocument(), warning: warning)
        }
    }

    private func migrateLegacyMonolithicArchivesIfPresent() -> ScratchbufArchivesLoadResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyArchivesURL.path) else {
            return ScratchbufArchivesLoadResult(document: ScratchbufArchiveStoreDocument(), warning: nil)
        }
        do {
            let data = try Data(contentsOf: legacyArchivesURL)
            let legacy = try JSONDecoder().decode(LegacyMonolithicArchiveStoreDocument.self, from: data)
            try fm.createDirectory(at: archivesDirectory, withIntermediateDirectories: true)

            var migratedSnapshots: [ScratchbufArchiveSnapshot] = []
            migratedSnapshots.reserveCapacity(legacy.snapshots.count)

            for item in legacy.snapshots {
                let safeID = Self.isValidArchiveID(item.id) ? item.id : UUID().uuidString.lowercased()
                let content = item.content
                let normalized = content
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                let lines = normalized.isEmpty ? [] : normalized.components(separatedBy: "\n")
                let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                let excerpt = item.previewExcerpt ?? ScratchbufCodec.truncateUTF8(
                    firstNonEmpty.trimmingCharacters(in: .whitespaces),
                    maxBytes: 160
                )
                let snap = ScratchbufArchiveSnapshot(
                    id: safeID,
                    schemaVersion: 2,
                    createdAt: item.createdAt ?? ScratchbufCodec.rfc3339UTC(),
                    reason: item.reason ?? .manual,
                    contentSHA256: item.contentSHA256 ?? ScratchbufCodec.sha256Hex(content),
                    lineCount: item.lineCount ?? lines.count,
                    wordCount: item.wordCount ?? content.split(whereSeparator: \.isWhitespace).count,
                    charCount: item.charCount ?? content.unicodeScalars.count,
                    previewExcerpt: excerpt,
                    referencedAttachments: Self.extractReferencedAttachmentFilenames(from: [content]).sorted()
                )
                if let bodyURL = archiveContentURL(for: snap.id) {
                    try Self.writeProtected(Data(content.utf8), to: bodyURL)
                }
                migratedSnapshots.append(snap)
            }

            let newDoc = ScratchbufArchiveStoreDocument(
                schemaVersion: 2,
                updatedAt: legacy.updatedAt ?? ScratchbufCodec.rfc3339UTC(),
                snapshots: migratedSnapshots
            )
            if saveArchivesIndex(newDoc) {
                try? fm.removeItem(at: legacyArchivesURL)
            }
            return ScratchbufArchivesLoadResult(document: newDoc, warning: nil)
        } catch {
            let warning = quarantineFile(at: legacyArchivesURL, reason: "Failed to migrate legacy archives.json")
            return ScratchbufArchivesLoadResult(document: ScratchbufArchiveStoreDocument(), warning: warning)
        }
    }

    public func loadArchiveContent(id: String) -> String? {
        guard let bodyURL = archiveContentURL(for: id),
              let data = try? Data(contentsOf: bodyURL) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func loadArchiveContent(id: UUID) -> String? {
        loadArchiveContent(id: id.uuidString.lowercased())
    }

    public func loadArchiveContentAsync(id: String) async -> String? {
        await localActor.perform {
            self.loadArchiveContent(id: id)
        }
    }

    @discardableResult
    public func saveArchivesIndex(_ doc: ScratchbufArchiveStoreDocument) -> Bool {
        do {
            let data = try ScratchbufCodec.makeSortedEncoder().encode(doc)
            try Self.writeProtected(data, to: archivesIndexURL)
            return true
        } catch {
            return false
        }
    }

    /// Writes `archives/<snapshot.id>.txt` with file protection FIRST, removes any pruned body files,
    /// and atomically persists `archives_index.json`.
    public func saveArchive(
        snapshot: ScratchbufArchiveSnapshot,
        content: String,
        index: ScratchbufArchiveStoreDocument? = nil,
        prunedIDs: [String] = []
    ) {
        if let bodyURL = archiveContentURL(for: snapshot.id) {
            try? Self.writeProtected(Data(content.utf8), to: bodyURL)
        }

        var doc: ScratchbufArchiveStoreDocument
        var idsToRemove = prunedIDs
        if let provided = index {
            doc = provided
        } else {
            doc = loadArchivesIndex().document
            doc.snapshots.removeAll { $0.id == snapshot.id }
            doc.snapshots.insert(snapshot, at: 0)
            while doc.snapshots.count > ScratchbufBranding.maxArchives {
                let removed = doc.snapshots.removeLast()
                idsToRemove.append(removed.id)
            }
            doc.updatedAt = ScratchbufCodec.rfc3339UTC()
        }

        saveArchivesIndex(doc)
        let fm = FileManager.default
        for id in idsToRemove {
            if let url = archiveContentURL(for: id), fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
    }

    public func saveArchiveAsync(
        snapshot: ScratchbufArchiveSnapshot,
        content: String,
        index: ScratchbufArchiveStoreDocument? = nil,
        prunedIDs: [String] = []
    ) async {
        await localActor.perform {
            self.saveArchive(snapshot: snapshot, content: content, index: index, prunedIDs: prunedIDs)
        }
    }

    public func deleteArchive(id: String, index: ScratchbufArchiveStoreDocument? = nil) {
        deleteArchives(ids: [id], index: index)
    }

    public func deleteArchive(id: UUID, index: ScratchbufArchiveStoreDocument? = nil) {
        deleteArchives(ids: [id.uuidString.lowercased()], index: index)
    }

    public func deleteArchives(ids: Set<String>, index: ScratchbufArchiveStoreDocument? = nil) {
        guard !ids.isEmpty else { return }
        let fm = FileManager.default
        for id in ids {
            if let url = archiveContentURL(for: id), fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        var doc = index ?? loadArchivesIndex().document
        if index == nil {
            doc.snapshots.removeAll { ids.contains($0.id) }
            doc.updatedAt = ScratchbufCodec.rfc3339UTC()
        }
        saveArchivesIndex(doc)
    }

    public func deleteArchives(ids: Set<UUID>, index: ScratchbufArchiveStoreDocument? = nil) {
        deleteArchives(ids: Set(ids.map { $0.uuidString.lowercased() }), index: index)
    }

    public func deleteArchivesAsync(ids: Set<String>, index: ScratchbufArchiveStoreDocument? = nil) async {
        await localActor.perform {
            self.deleteArchives(ids: ids, index: index)
        }
    }

    public func deleteAllArchives() {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: archivesDirectory, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
        let empty = ScratchbufArchiveStoreDocument(updatedAt: ScratchbufCodec.rfc3339UTC(), snapshots: [])
        saveArchivesIndex(empty)
    }

    public func deleteAllArchivesAsync() async {
        await localActor.perform {
            self.deleteAllArchives()
        }
    }

    // MARK: - Launch Temporary File Sweep

    /// Cleans stale QuickLook staging files, `Documents/Inbox/`, and picker temp files
    /// (`scratchbuf-{incoming,photo,scan}-*`) off `@MainActor` on app launch.
    public func sweepStaleTemporaryFilesOnLaunch(
        documentsDirectory: URL? = nil,
        temporaryDirectory: URL? = nil,
        includeQuickLookCache: Bool = true
    ) {
        let io = self
        Task(priority: .utility) {
            await io.sweepStaleTemporaryFilesOnLaunchAsync(
                documentsDirectory: documentsDirectory,
                temporaryDirectory: temporaryDirectory,
                includeQuickLookCache: includeQuickLookCache
            )
        }
    }

    public func sweepStaleTemporaryFilesOnLaunchAsync(
        documentsDirectory: URL? = nil,
        temporaryDirectory: URL? = nil,
        includeQuickLookCache: Bool = true
    ) async {
        // 1. Caches/ql-preview/ — serialize on externalActor alongside attachment staging & deletion
        if includeQuickLookCache {
            await clearQuickLookStagingCacheAsync()
        }

        await localActor.perform {
            let fm = FileManager.default

            // 2. Documents/Inbox/
            let docsDir = documentsDirectory
                ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first
            if let inboxDir = docsDir?.appendingPathComponent("Inbox", isDirectory: true),
               let inboxItems = try? fm.contentsOfDirectory(at: inboxDir, includingPropertiesForKeys: nil) {
                for item in inboxItems {
                    try? fm.removeItem(at: item)
                }
            }

            // 3. tmp/scratchbuf-{incoming,photo,scan}-*
            let tmpDir = temporaryDirectory ?? fm.temporaryDirectory
            if let tmpItems = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
                for item in tmpItems {
                    let name = item.lastPathComponent
                    if Self.staleTempPrefixes.contains(where: { name.hasPrefix($0) }) {
                        try? fm.removeItem(at: item)
                    }
                }
            }

            // 4. App Group ipc/staged_attachments/ orphans (> 5 minutes old and unreferenced by pending metadata)
            _ = ScratchbufIPCStore.sweepOrphanedStagedAttachments(minAge: 300)
        }
    }

    // MARK: - Pure Attachment Filename Validation, Sanitization & Reference Extraction

    /// Strict single-component ASCII attachment filename check.
    /// Accepts non-empty names `<= 128` bytes containing only `[A-Za-z0-9._-]`,
    /// rejecting `/`, `\`, `..`, NUL, and leading `.`.
    public static func isValidAttachmentFilename(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= maxAttachmentFilenameBytes else { return false }
        guard !name.hasPrefix("."), !name.contains("..") else { return false }
        for byte in name.utf8 {
            if !isValidAttachmentByte(byte) {
                return false
            }
        }
        return true
    }

    /// Generates a safe, space-free ASCII attachment filename and clean display label.
    /// Always uses Gregorian calendar (`Calendar(identifier: .gregorian)`) for deterministic ISO date prefixes.
    public static func sanitizeAttachmentFilename(
        suggestedName: String?,
        fileExtension: String,
        date: Date = Date()
    ) -> (filename: String, displayLabel: String) {
        let gregorian = Calendar(identifier: .gregorian)
        let comps = gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let datePrefix = String(format: "%04d-%02d-%02d", year, month, day)
        let timeCompact = String(format: "%02d%02d", hour, minute)
        let timeDisplay = String(format: "%02d:%02d", hour, minute)

        let rawSuggested = (suggestedName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawComponent = rawSuggested.isEmpty
            ? ""
            : (rawSuggested as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)

        var cleanExt = sanitizeExtension(fileExtension)
        if cleanExt.isEmpty, !rawComponent.isEmpty {
            cleanExt = sanitizeExtension((rawComponent as NSString).pathExtension)
        }
        let extSuffix = cleanExt.isEmpty ? "" : ".\(cleanExt)"

        if rawComponent.isEmpty {
            let filename = "\(datePrefix)-\(timeCompact)-photo\(extSuffix)"
            return (filename: filename, displayLabel: "photo \(timeDisplay)")
        }

        let rawExt = (rawComponent as NSString).pathExtension
        let rawStem = rawExt.isEmpty
            ? rawComponent
            : (rawComponent as NSString).deletingPathExtension

        var slug = sanitizeSlug(rawStem, maxLength: 64)
        if slug.isEmpty {
            slug = "\(timeCompact)-file"
        }

        let candidate = "\(datePrefix)-\(slug)\(extSuffix)"
        let filename = isValidAttachmentFilename(candidate)
            ? candidate
            : "\(datePrefix)-\(timeCompact)-file\(extSuffix)"
        let displayLabel = sanitizeDisplayLabel(rawComponent, fallback: filename)
        return (filename: filename, displayLabel: displayLabel)
    }

    /// Extracts every valid `attachments/<name>` filename referenced across `texts`
    /// (covering Markdown links, image links, Org `[[file:attachments/...]]`, `./attachments/...`, and bare links).
    public static func extractReferencedAttachmentFilenames(from texts: [String]) -> Set<String> {
        var found = Set<String>()
        let prefixBytes = Array("attachments/".utf8)
        let prefixLen = prefixBytes.count

        for text in texts where !text.isEmpty {
            let bytes = Array(text.utf8)
            let count = bytes.count
            guard count > prefixLen else { continue }

            var i = 0
            while i <= count - prefixLen {
                var matched = true
                for j in 0..<prefixLen where bytes[i + j] != prefixBytes[j] {
                    matched = false
                    break
                }
                guard matched else {
                    i += 1
                    continue
                }

                var boundaryOK = false
                if i == 0 {
                    boundaryOK = true
                } else {
                    let prev = bytes[i - 1]
                    if isAttachmentPrefixBoundary(prev) {
                        boundaryOK = true
                    } else if prev == 47 /* / */ && i >= 2 && bytes[i - 2] == 46 /* . */ {
                        if i == 2 || isAttachmentPrefixBoundary(bytes[i - 3]) {
                            boundaryOK = true
                        }
                    }
                }

                let nameStart = i + prefixLen
                guard boundaryOK else {
                    i = nameStart
                    continue
                }

                var nameEnd = nameStart
                while nameEnd < count && isValidAttachmentByte(bytes[nameEnd]) {
                    nameEnd += 1
                }

                if nameEnd < count && bytes[nameEnd] == 47 /* / */ {
                    i = nameEnd + 1
                    continue
                }

                var trimmedEnd = nameEnd
                while trimmedEnd > nameStart && bytes[trimmedEnd - 1] == 46 /* . */ {
                    trimmedEnd -= 1
                }

                if trimmedEnd > nameStart {
                    let candidate = String(decoding: bytes[nameStart..<trimmedEnd], as: UTF8.self)
                    if isValidAttachmentFilename(candidate) {
                        found.insert(candidate)
                    }
                }

                i = max(nameEnd, nameStart)
            }
        }
        return found
    }

    /// Verifies `childURL` is directly inside `parentDirectory` after resolving symlinks,
    /// and strictly rejects symbolic links.
    /// Resolves symlinks along the deepest existing ancestor of `url`, then re-appends
    /// any not-yet-created tail components so `/var/...` vs `/private/var/...` compare
    /// identically even before a subdirectory (e.g., `archives/` or `attachments/`) exists.
    private static func canonicalPath(for url: URL) -> String {
        let fm = FileManager.default
        var current = url.standardizedFileURL
        var tail: [String] = []
        var steps = 0
        while steps < 64 && !fm.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            tail.append(current.lastPathComponent)
            current = parent
            steps += 1
        }
        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for component in tail.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    public static func isContained(_ childURL: URL, inside parentDirectory: URL) -> Bool {
        if let vals = try? childURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
           vals.isSymbolicLink == true {
            return false
        }
        let resolvedParent = canonicalPath(for: parentDirectory)
        let resolvedChild = canonicalPath(for: childURL)
        let resolvedChildParent = URL(fileURLWithPath: resolvedChild).deletingLastPathComponent().standardizedFileURL.path
        return resolvedChildParent == resolvedParent
    }

    // MARK: - Synchronous Coordinated Primitives (Call Off MainActor)

    public func readExternalPlainText(from url: URL, securityScopeURL: URL? = nil) throws -> ExternalTextReadResult {
        let scopeURL = securityScopeURL ?? url
        return try Self.withSecurityScopedAccess(to: scopeURL) {
            try readCoordinatedPlainText(at: url)
        }
    }

    @discardableResult
    public func writeExternalPlainText(_ text: String, to url: URL, securityScopeURL: URL? = nil) throws -> Date? {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        let data = Data(text.utf8)
        let scopeURL = securityScopeURL ?? url
        return try Self.withSecurityScopedAccess(to: scopeURL) {
            try Self.coordinateWrite(at: url, options: .forReplacing) { writeURL in
                try data.write(to: writeURL, options: .atomic)
                let attrs = try? writeURL.resourceValues(forKeys: [.contentModificationDateKey])
                return attrs?.contentModificationDate ?? Date()
            }
        }
    }

    public func makeBookmark(for url: URL) throws -> String {
        try Self.withSecurityScopedAccess(to: url) {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            return data.base64EncodedString()
        }
    }

    public func resolveBookmark(base64: String) throws -> ResolvedBookmarkResult {
        guard let data = Data(base64Encoded: base64) else {
            throw ScratchbufIOError.bookmarkUnresolvable
        }
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw ScratchbufIOError.bookmarkUnresolvable
        }
        var refreshed: String?
        if stale, let fresh = try? makeBookmark(for: url) {
            refreshed = fresh
        }
        return ResolvedBookmarkResult(url: url, refreshedBookmark: refreshed)
    }

    public func makeFolderBookmarkAndProbe(
        folderURL: URL,
        preferredFormat: ScratchbufFormatMode
    ) throws -> FolderProbeResult {
        try Self.withSecurityScopedAccess(to: folderURL) {
            let values = try? folderURL.resourceValues(forKeys: [.isDirectoryKey])
            if let isDir = values?.isDirectory, !isDir {
                throw ScratchbufIOError.folderNotAccessible
            }
            let bookmarkData = try folderURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let bookmarkBase64 = bookmarkData.base64EncodedString()
            let candidates = Self.folderBufferCandidates(for: preferredFormat)

            for candidate in candidates where Self.remoteItemExists(candidate, in: folderURL) {
                let candidateURL = folderURL.appendingPathComponent(candidate)
                let read = try readCoordinatedPlainText(at: candidateURL)
                return FolderProbeResult(
                    bookmarkBase64: bookmarkBase64,
                    folderName: folderURL.lastPathComponent,
                    bufferFilename: candidate,
                    existingText: read.text,
                    modifiedAt: read.modifiedAt
                )
            }

            let chosen = candidates.first ?? ScratchbufExportFormat.defaultFormat(for: preferredFormat).defaultFilename
            return FolderProbeResult(
                bookmarkBase64: bookmarkBase64,
                folderName: folderURL.lastPathComponent,
                bufferFilename: chosen,
                existingText: nil,
                modifiedAt: nil
            )
        }
    }

    public func pushIfRemoteUnchanged(
        text: String,
        localSHA256: String,
        expectedBaseSHA256: String?,
        bookmarkBase64: String,
        targetKind: ScratchbufSyncTargetKind = .file,
        folderBufferFilename: String? = nil
    ) throws -> CoordinatedPushOutcome {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        let resolved = try resolveBookmark(base64: bookmarkBase64)
        let rootURL = resolved.url
        let targetURL = targetKind == .folder
            ? rootURL.appendingPathComponent(Self.normalizedFolderBufferFilename(folderBufferFilename))
            : rootURL
        let data = Data(text.utf8)

        return try Self.withSecurityScopedAccess(to: rootURL) {
            let fm = FileManager.default
            if targetKind == .folder {
                let evictedURL = rootURL.appendingPathComponent(".\(targetURL.lastPathComponent).icloud")
                if fm.fileExists(atPath: evictedURL.path) {
                    try? fm.startDownloadingUbiquitousItem(at: targetURL)
                }
            } else {
                try? fm.startDownloadingUbiquitousItem(at: targetURL)
            }

            return try Self.coordinateReadWrite(at: targetURL) { readURL, writeURL in
                if fm.fileExists(atPath: readURL.path) {
                    let (remoteText, modDate) = try Self.readValidatedPlainTextData(at: readURL)
                    let remoteSHA = ScratchbufCodec.sha256Hex(remoteText)
                    if remoteSHA == localSHA256 {
                        return .written(refreshedBookmark: resolved.refreshedBookmark, remoteModifiedAt: modDate)
                    }
                    let remoteDiverged = if let expectedBaseSHA256 {
                        remoteSHA != expectedBaseSHA256
                    } else {
                        !remoteText.isEmpty
                    }
                    if remoteDiverged {
                        return .remoteChanged(
                            refreshedBookmark: resolved.refreshedBookmark,
                            remoteURL: targetURL,
                            securityScopeURL: rootURL,
                            remoteText: remoteText,
                            filename: targetURL.lastPathComponent,
                            remoteModifiedAt: modDate
                        )
                    }
                }
                try data.write(to: writeURL, options: .atomic)
                let writtenAttrs = try? writeURL.resourceValues(forKeys: [.contentModificationDateKey])
                return .written(
                    refreshedBookmark: resolved.refreshedBookmark,
                    remoteModifiedAt: writtenAttrs?.contentModificationDate ?? Date()
                )
            }
        }
    }

    // MARK: - Actor-Backed Async External & Attachment Helpers

    public func readExternalPlainTextAsync(
        from url: URL,
        securityScopeURL: URL? = nil
    ) async throws -> ExternalTextReadResult {
        try await externalActor.perform {
            try self.readExternalPlainText(from: url, securityScopeURL: securityScopeURL)
        }
    }

    @discardableResult
    public func writeExternalPlainTextAsync(
        _ text: String,
        to url: URL,
        securityScopeURL: URL? = nil
    ) async throws -> Date? {
        try await externalActor.perform {
            try self.writeExternalPlainText(text, to: url, securityScopeURL: securityScopeURL)
        }
    }

    public func makeBookmarkAsync(for url: URL) async throws -> String {
        try await externalActor.perform {
            try self.makeBookmark(for: url)
        }
    }

    public func resolveBookmarkAsync(base64: String) async throws -> ResolvedBookmarkResult {
        try await externalActor.perform {
            try self.resolveBookmark(base64: base64)
        }
    }

    public func makeBookmarkAndReadAsync(for url: URL) async throws -> (bookmarkBase64: String, read: ExternalTextReadResult) {
        try await externalActor.perform {
            let bookmark = try self.makeBookmark(for: url)
            let read = try self.readExternalPlainText(from: url)
            return (bookmarkBase64: bookmark, read: read)
        }
    }

    public func makeFolderBookmarkAndProbeAsync(
        folderURL: URL,
        preferredFormat: ScratchbufFormatMode
    ) async throws -> FolderProbeResult {
        try await externalActor.perform {
            try self.makeFolderBookmarkAndProbe(folderURL: folderURL, preferredFormat: preferredFormat)
        }
    }

    public func resolveBookmarkAndReadAsync(
        base64: String,
        targetKind: ScratchbufSyncTargetKind = .file,
        folderBufferFilename: String? = nil
    ) async throws -> (resolved: ResolvedBookmarkResult, read: ExternalTextReadResult) {
        try await externalActor.perform {
            let resolved = try self.resolveBookmark(base64: base64)
            if targetKind == .folder {
                let filename = Self.normalizedFolderBufferFilename(folderBufferFilename)
                let read = try Self.withSecurityScopedAccess(to: resolved.url) { () throws -> ExternalTextReadResult in
                    if Self.remoteItemExists(filename, in: resolved.url) {
                        return try self.readCoordinatedPlainText(at: resolved.url.appendingPathComponent(filename))
                    }
                    return ExternalTextReadResult(text: "", filename: filename, modifiedAt: nil)
                }
                return (resolved: resolved, read: read)
            }
            let read = try self.readExternalPlainText(from: resolved.url)
            return (resolved: resolved, read: read)
        }
    }

    public func pushIfRemoteUnchangedAsync(
        text: String,
        localSHA256: String,
        expectedBaseSHA256: String?,
        bookmarkBase64: String,
        targetKind: ScratchbufSyncTargetKind = .file,
        folderBufferFilename: String? = nil
    ) async throws -> CoordinatedPushOutcome {
        try await externalActor.perform {
            try self.pushIfRemoteUnchanged(
                text: text,
                localSHA256: localSHA256,
                expectedBaseSHA256: expectedBaseSHA256,
                bookmarkBase64: bookmarkBase64,
                targetKind: targetKind,
                folderBufferFilename: folderBufferFilename
            )
        }
    }

    public func saveAttachmentAsync(
        sourceFileURL: URL,
        suggestedName: String?,
        preferredExtension: String?,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async throws -> SavedAttachmentResult {
        try await externalActor.perform {
            try self.saveAttachmentSync(
                sourceFileURL: sourceFileURL,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func saveAttachmentDataAsync(
        data: Data,
        suggestedName: String?,
        preferredExtension: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async throws -> SavedAttachmentResult {
        try await externalActor.perform {
            try self.saveAttachmentDataSync(
                data: data,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func stageAttachmentForPreviewAsync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async throws -> URL {
        guard Self.isValidAttachmentFilename(filename) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        return try await externalActor.perform {
            try self.stageAttachmentForPreviewSync(
                filename: filename,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func clearQuickLookStagingCacheAsync() async {
        await externalActor.perform {
            guard !Task.isCancelled else { return }
            self.clearQuickLookStagingCacheSync()
        }
    }

    public func clearQuickLookStagingCache() {
        let io = self
        Task(priority: .utility) {
            await io.clearQuickLookStagingCacheAsync()
        }
    }

    public func deleteAttachmentAsync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async throws {
        guard Self.isValidAttachmentFilename(filename) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        try await externalActor.perform {
            try self.deleteAttachmentSync(
                filename: filename,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func migrateLocalAttachmentsToFolderAsync(
        folderBookmarkBase64: String,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async -> Int {
        await externalActor.perform {
            self.migrateLocalAttachmentsToFolderSync(
                folderBookmarkBase64: folderBookmarkBase64,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func preserveFolderAttachmentsLocallyAsync(
        filenames: Set<String>,
        folderBookmarkBase64: String,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async -> Int {
        await preserveFolderAttachmentsLocallyDetailedAsync(
            filenames: filenames,
            folderBookmarkBase64: folderBookmarkBase64,
            onBookmarkRefreshed: onBookmarkRefreshed
        ).preservedCount
    }

    public func preserveFolderAttachmentsLocallyDetailedAsync(
        filenames: Set<String>,
        folderBookmarkBase64: String,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async -> PreserveAttachmentsResult {
        await externalActor.perform {
            self.preserveFolderAttachmentsLocallySync(
                filenames: filenames,
                folderBookmarkBase64: folderBookmarkBase64,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func scanOrphanAttachmentsAsync(
        referenced: Set<String>,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async -> [ScratchbufOrphanAttachment] {
        await externalActor.perform {
            self.scanOrphanAttachmentsSync(
                referenced: referenced,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    public func deleteOrphanAttachmentsAsync(
        _ orphans: [ScratchbufOrphanAttachment],
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)? = nil
    ) async -> Int {
        await externalActor.perform {
            self.deleteOrphanAttachmentsSync(
                orphans,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync,
                onBookmarkRefreshed: onBookmarkRefreshed
            )
        }
    }

    // MARK: - Private Synchronous Attachment Primitives

    private func saveAttachmentSync(
        sourceFileURL: URL,
        suggestedName: String?,
        preferredExtension: String?,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) throws -> SavedAttachmentResult {
        let fm = FileManager.default
        let tempCopyURL = fm.temporaryDirectory.appendingPathComponent("scratchbuf-attach-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempCopyURL) }

        let byteCount: Int64 = try Self.withSecurityScopedAccess(to: sourceFileURL) {
            try Self.coordinateRead(at: sourceFileURL, triggerDownload: true) { readURL in
                let vals = try? readURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if vals?.isDirectory == true {
                    throw ScratchbufIOError.invalidAttachmentFilename(readURL.lastPathComponent)
                }
                if let size = vals?.fileSize, size > Self.maxAttachmentBytes {
                    throw ScratchbufIOError.attachmentExceedsSizeLimit(bytes: Int64(size))
                }
                try fm.copyItem(at: readURL, to: tempCopyURL)
                let copiedBytes = Int64((try? tempCopyURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                if copiedBytes > Int64(Self.maxAttachmentBytes) {
                    throw ScratchbufIOError.attachmentExceedsSizeLimit(bytes: copiedBytes)
                }
                return copiedBytes
            }
        }

        let effectiveExt: String = {
            if let pref = preferredExtension?.trimmingCharacters(in: .whitespacesAndNewlines), !pref.isEmpty {
                return pref
            }
            return sourceFileURL.pathExtension
        }()
        let (desiredFilename, displayLabel) = Self.sanitizeAttachmentFilename(
            suggestedName: suggestedName,
            fileExtension: effectiveExt
        )

        let (finalFilename, refreshed) = try writeStagedTempFileToAttachmentStore(
            tempFileURL: tempCopyURL,
            desiredFilename: desiredFilename,
            folderBookmarkBase64: folderBookmarkBase64,
            isFolderSync: isFolderSync,
            onBookmarkRefreshed: onBookmarkRefreshed
        )
        return SavedAttachmentResult(
            filename: finalFilename,
            displayLabel: displayLabel,
            byteCount: byteCount,
            refreshedBookmark: refreshed
        )
    }

    private func saveAttachmentDataSync(
        data: Data,
        suggestedName: String?,
        preferredExtension: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) throws -> SavedAttachmentResult {
        let byteCount = Int64(data.count)
        guard byteCount <= Int64(Self.maxAttachmentBytes) else {
            throw ScratchbufIOError.attachmentExceedsSizeLimit(bytes: byteCount)
        }
        let (desiredFilename, displayLabel) = Self.sanitizeAttachmentFilename(
            suggestedName: suggestedName,
            fileExtension: preferredExtension
        )

        let fm = FileManager.default
        let tempCopyURL = fm.temporaryDirectory.appendingPathComponent("scratchbuf-attach-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempCopyURL) }
        try data.write(to: tempCopyURL, options: .atomic)

        let (finalFilename, refreshed) = try writeStagedTempFileToAttachmentStore(
            tempFileURL: tempCopyURL,
            desiredFilename: desiredFilename,
            folderBookmarkBase64: folderBookmarkBase64,
            isFolderSync: isFolderSync,
            onBookmarkRefreshed: onBookmarkRefreshed
        )
        return SavedAttachmentResult(
            filename: finalFilename,
            displayLabel: displayLabel,
            byteCount: byteCount,
            refreshedBookmark: refreshed
        )
    }

    private func writeStagedTempFileToAttachmentStore(
        tempFileURL: URL,
        desiredFilename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) throws -> (filename: String, refreshedBookmark: String?) {
        let fm = FileManager.default

        if isFolderSync, let bookmark = folderBookmarkBase64 {
            let (finalName, refreshed): (String, String?) = try withResolvedSyncFolder(
                bookmarkBase64: bookmark,
                onBookmarkRefreshed: onBookmarkRefreshed
            ) { _, remoteDir in
                try fm.createDirectory(at: remoteDir, withIntermediateDirectories: true)
                let name = Self.resolveUniqueAttachmentFilename(desired: desiredFilename) { candidate in
                    Self.remoteItemExists(candidate, in: remoteDir)
                }
                let destURL = remoteDir.appendingPathComponent(name)
                guard Self.isContained(destURL, inside: remoteDir) else {
                    throw ScratchbufIOError.invalidAttachmentFilename(name)
                }
                try coordinatedAtomicCopy(from: tempFileURL, to: destURL)
                return name
            }
            return (finalName, refreshed)
        }

        try fm.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
        let finalName = Self.resolveUniqueAttachmentFilename(desired: desiredFilename) { candidate in
            fm.fileExists(atPath: attachmentsDirectory.appendingPathComponent(candidate).path)
        }
        let destURL = attachmentsDirectory.appendingPathComponent(finalName)
        guard Self.isContained(destURL, inside: attachmentsDirectory) else {
            throw ScratchbufIOError.invalidAttachmentFilename(finalName)
        }
        try atomicCopyLocal(from: tempFileURL, to: destURL)
        return (finalName, nil)
    }

    private func stageAttachmentForPreviewSync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) throws -> URL {
        guard Self.isValidAttachmentFilename(filename) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: quickLookStagingDirectory, withIntermediateDirectories: true)
        let stagedURL = quickLookStagingDirectory.appendingPathComponent(filename)
        guard Self.isContained(stagedURL, inside: quickLookStagingDirectory) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }

        if isFolderSync, let bookmark = folderBookmarkBase64,
           let (stagedFromFolder, _) = try? withResolvedSyncFolder(
               bookmarkBase64: bookmark,
               onBookmarkRefreshed: onBookmarkRefreshed,
               { _, remoteDir -> Bool in
                   let remoteURL = remoteDir.appendingPathComponent(filename)
                   guard Self.isContained(remoteURL, inside: remoteDir) else {
                       throw ScratchbufIOError.invalidAttachmentFilename(filename)
                   }
                   guard Self.remoteItemExists(filename, in: remoteDir) else {
                       return false
                   }
                   try Self.coordinateRead(at: remoteURL, triggerDownload: true) { readURL in
                       try self.atomicCopyLocal(from: readURL, to: stagedURL)
                   }
                   return true
               }
           ),
           stagedFromFolder {
            return stagedURL
        }

        let localURL = attachmentsDirectory.appendingPathComponent(filename)
        guard Self.isContained(localURL, inside: attachmentsDirectory) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        guard fm.fileExists(atPath: localURL.path) else {
            throw ScratchbufIOError.attachmentNotFound(filename)
        }
        try atomicCopyLocal(from: localURL, to: stagedURL)
        return stagedURL
    }

    private func clearQuickLookStagingCacheSync() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: quickLookStagingDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    private func deleteAttachmentSync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) throws {
        guard Self.isValidAttachmentFilename(filename) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        let fm = FileManager.default

        let localURL = attachmentsDirectory.appendingPathComponent(filename)
        if Self.isContained(localURL, inside: attachmentsDirectory), fm.fileExists(atPath: localURL.path) {
            try fm.removeItem(at: localURL)
        }

        let stagedURL = quickLookStagingDirectory.appendingPathComponent(filename)
        if Self.isContained(stagedURL, inside: quickLookStagingDirectory), fm.fileExists(atPath: stagedURL.path) {
            try? fm.removeItem(at: stagedURL)
        }

        if isFolderSync, let bookmark = folderBookmarkBase64 {
            _ = try withResolvedSyncFolder(
                bookmarkBase64: bookmark,
                onBookmarkRefreshed: onBookmarkRefreshed
            ) { _, remoteDir in
                try Self.removeCoordinatedRemoteItem(named: filename, in: remoteDir)
            }
        }
    }

    private func migrateLocalAttachmentsToFolderSync(
        folderBookmarkBase64: String,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) -> Int {
        let fm = FileManager.default
        guard let localItems = try? fm.contentsOfDirectory(
            at: attachmentsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ), !localItems.isEmpty else {
            return 0
        }
        return (try? withResolvedSyncFolder(
            bookmarkBase64: folderBookmarkBase64,
            onBookmarkRefreshed: onBookmarkRefreshed
        ) { _, remoteDir -> Int in
            try fm.createDirectory(at: remoteDir, withIntermediateDirectories: true)
            var migrated = 0
            for localURL in localItems {
                let name = localURL.lastPathComponent
                guard Self.isValidAttachmentFilename(name) else { continue }
                let vals = try? localURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else { continue }
                let destURL = remoteDir.appendingPathComponent(name)
                guard Self.isContained(destURL, inside: remoteDir),
                      !Self.remoteItemExists(name, in: remoteDir) else {
                    continue
                }
                if (try? coordinatedAtomicCopy(from: localURL, to: destURL)) != nil {
                    migrated += 1
                }
            }
            return migrated
        })?.value ?? 0
    }

    private func preserveFolderAttachmentsLocallySync(
        filenames: Set<String>,
        folderBookmarkBase64: String,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) -> PreserveAttachmentsResult {
        let validNames = filenames.filter { Self.isValidAttachmentFilename($0) }
        guard !validNames.isEmpty else {
            return PreserveAttachmentsResult(preservedCount: 0, failedCount: 0, bookmarkUnresolvable: false)
        }
        let fm = FileManager.default
        do {
            let (result, _) = try withResolvedSyncFolder(
                bookmarkBase64: folderBookmarkBase64,
                onBookmarkRefreshed: onBookmarkRefreshed
            ) { _, remoteDir in
                var preserved = 0
                var failed = 0
                for name in validNames {
                    let localURL = attachmentsDirectory.appendingPathComponent(name)
                    guard Self.isContained(localURL, inside: attachmentsDirectory) else { continue }
                    if fm.fileExists(atPath: localURL.path) { continue }

                    let remoteURL = remoteDir.appendingPathComponent(name)
                    guard Self.isContained(remoteURL, inside: remoteDir),
                          Self.remoteItemExists(name, in: remoteDir) else {
                        continue
                    }
                    do {
                        try Self.coordinateRead(at: remoteURL, triggerDownload: true) { readURL in
                            try fm.createDirectory(at: self.attachmentsDirectory, withIntermediateDirectories: true)
                            try self.atomicCopyLocal(from: readURL, to: localURL)
                        }
                        preserved += 1
                    } catch {
                        failed += 1
                    }
                }
                return PreserveAttachmentsResult(
                    preservedCount: preserved,
                    failedCount: failed,
                    bookmarkUnresolvable: false
                )
            }
            return result
        } catch {
            return PreserveAttachmentsResult(
                preservedCount: 0,
                failedCount: validNames.count,
                bookmarkUnresolvable: true
            )
        }
    }

    private func scanOrphanAttachmentsSync(
        referenced: Set<String>,
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) -> [ScratchbufOrphanAttachment] {
        let fm = FileManager.default
        var bytesByFilename: [String: Int64] = [:]

        if let localItems = try? fm.contentsOfDirectory(
            at: attachmentsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        ) {
            for url in localItems {
                let name = url.lastPathComponent
                guard Self.isValidAttachmentFilename(name), !referenced.contains(name) else { continue }
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard vals?.isSymbolicLink != true, vals?.isRegularFile == true else { continue }
                let size = Int64(vals?.fileSize ?? 0)
                bytesByFilename[name, default: 0] += size
            }
        }

        if isFolderSync, let bookmark = folderBookmarkBase64 {
            _ = try? withResolvedSyncFolder(
                bookmarkBase64: bookmark,
                onBookmarkRefreshed: onBookmarkRefreshed
            ) { _, remoteDir in
                guard let remoteItems = try? fm.contentsOfDirectory(
                    at: remoteDir,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
                ) else {
                    return
                }
                for url in remoteItems {
                    let rawName = url.lastPathComponent
                    let resolvedName: String
                    if Self.isValidAttachmentFilename(rawName) {
                        resolvedName = rawName
                    } else if let unwrapped = Self.unwrappedEvictedICloudFilename(rawName) {
                        resolvedName = unwrapped
                    } else {
                        continue
                    }
                    guard !referenced.contains(resolvedName) else { continue }
                    let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard vals?.isSymbolicLink != true, vals?.isRegularFile != false else { continue }
                    let size = Int64(vals?.fileSize ?? 0)
                    // Sum local + remote bytes when an orphan exists in both stores.
                    bytesByFilename[resolvedName, default: 0] += size
                }
            }
        }

        return bytesByFilename
            .map { ScratchbufOrphanAttachment(filename: $0.key, byteCount: $0.value) }
            .sorted { $0.filename < $1.filename }
    }

    private func deleteOrphanAttachmentsSync(
        _ orphans: [ScratchbufOrphanAttachment],
        folderBookmarkBase64: String?,
        isFolderSync: Bool,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?
    ) -> Int {
        guard !orphans.isEmpty else { return 0 }
        let fm = FileManager.default
        var deletedFilenames = Set<String>()

        for orphan in orphans {
            let name = orphan.filename
            guard Self.isValidAttachmentFilename(name) else { continue }

            let localURL = attachmentsDirectory.appendingPathComponent(name)
            if Self.isContained(localURL, inside: attachmentsDirectory), fm.fileExists(atPath: localURL.path) {
                if (try? fm.removeItem(at: localURL)) != nil {
                    deletedFilenames.insert(name)
                }
            }

            let stagedURL = quickLookStagingDirectory.appendingPathComponent(name)
            if Self.isContained(stagedURL, inside: quickLookStagingDirectory), fm.fileExists(atPath: stagedURL.path) {
                try? fm.removeItem(at: stagedURL)
            }
        }

        if isFolderSync, let bookmark = folderBookmarkBase64 {
            _ = try? withResolvedSyncFolder(
                bookmarkBase64: bookmark,
                onBookmarkRefreshed: onBookmarkRefreshed
            ) { _, remoteDir in
                for orphan in orphans {
                    let name = orphan.filename
                    guard Self.isValidAttachmentFilename(name) else { continue }
                    if (try? Self.removeCoordinatedRemoteItem(named: name, in: remoteDir)) == true {
                        deletedFilenames.insert(name)
                    }
                }
            }
        }

        return deletedFilenames.count
    }

    // MARK: - Unified Coordination, Protection & Quarantine Helpers

    private func withResolvedSyncFolder<T>(
        bookmarkBase64: String,
        onBookmarkRefreshed: (@Sendable (String) -> Void)?,
        _ body: (URL, URL) throws -> T
    ) throws -> (value: T, refreshedBookmark: String?) {
        let resolved = try resolveBookmark(base64: bookmarkBase64)
        if let fresh = resolved.refreshedBookmark {
            onBookmarkRefreshed?(fresh)
        }
        let folderURL = resolved.url
        let value = try Self.withSecurityScopedAccess(to: folderURL) {
            let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
            return try body(folderURL, remoteDir)
        }
        return (value: value, refreshedBookmark: resolved.refreshedBookmark)
    }

    private func readCoordinatedPlainText(at url: URL) throws -> ExternalTextReadResult {
        let (text, modDate) = try Self.coordinateRead(at: url, triggerDownload: true) { readURL in
            try Self.readValidatedPlainTextData(at: readURL)
        }
        return ExternalTextReadResult(text: text, filename: url.lastPathComponent, modifiedAt: modDate)
    }

    private static func readValidatedPlainTextData(at readURL: URL) throws -> (String, Date?) {
        let attrs = try? readURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if let size = attrs?.fileSize, size > ScratchbufBranding.maxBufferBytes {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: size)
        }
        let data = try Data(contentsOf: readURL)
        if data.count > ScratchbufBranding.maxBufferBytes {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: data.count)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ScratchbufIOError.unreadableUTF8
        }
        return (text, attrs?.contentModificationDate)
    }

    private static func coordinateRead<T>(
        at url: URL,
        triggerDownload: Bool = true,
        _ body: (URL) throws -> T
    ) throws -> T {
        if triggerDownload {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        var coordError: NSError?
        var innerResult: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            innerResult = Result { try body(readURL) }
        }
        if let err = coordError { throw err }
        guard let result = innerResult else {
            throw ScratchbufIOError.unreadableUTF8
        }
        return try result.get()
    }

    private static func coordinateWrite<T>(
        at url: URL,
        options: NSFileCoordinator.WritingOptions = .forReplacing,
        _ body: (URL) throws -> T
    ) throws -> T {
        var coordError: NSError?
        var innerResult: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: options, error: &coordError) { writeURL in
            innerResult = Result { try body(writeURL) }
        }
        if let err = coordError { throw err }
        guard let result = innerResult else {
            throw ScratchbufIOError.folderNotAccessible
        }
        return try result.get()
    }

    private static func coordinateReadWrite<T>(
        at url: URL,
        _ body: (URL, URL) throws -> T
    ) throws -> T {
        var coordError: NSError?
        var innerResult: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: url,
            options: [],
            writingItemAt: url,
            options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            innerResult = Result { try body(readURL, writeURL) }
        }
        if let err = coordError { throw err }
        guard let result = innerResult else {
            throw ScratchbufIOError.bookmarkUnresolvable
        }
        return try result.get()
    }

    @discardableResult
    private static func removeCoordinatedRemoteItem(named name: String, in remoteDir: URL) throws -> Bool {
        let fm = FileManager.default
        let remoteURL = remoteDir.appendingPathComponent(name)
        let evictedURL = remoteDir.appendingPathComponent(".\(name).icloud")
        guard isContained(remoteURL, inside: remoteDir) else {
            throw ScratchbufIOError.invalidAttachmentFilename(name)
        }
        guard fm.fileExists(atPath: remoteURL.path) || fm.fileExists(atPath: evictedURL.path) else {
            return false
        }
        return try coordinateWrite(at: remoteURL, options: .forDeleting) { deleteURL in
            if fm.fileExists(atPath: deleteURL.path) {
                try fm.removeItem(at: deleteURL)
                return true
            }
            if fm.fileExists(atPath: evictedURL.path) {
                try fm.removeItem(at: evictedURL)
                return true
            }
            return false
        }
    }

    private static func remoteItemExists(_ name: String, in directory: URL) -> Bool {
        let fm = FileManager.default
        let direct = directory.appendingPathComponent(name)
        let evicted = directory.appendingPathComponent(".\(name).icloud")
        return fm.fileExists(atPath: direct.path) || fm.fileExists(atPath: evicted.path)
    }

    private static func writeProtected(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            try data.write(to: url, options: [.atomic])
        }
    }

    private func atomicCopyLocal(from sourceURL: URL, to destURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tempDest = parentDir.appendingPathComponent(".tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempDest) }
        try fm.copyItem(at: sourceURL, to: tempDest)
        try? fm.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: tempDest.path
        )
        if fm.fileExists(atPath: destURL.path) {
            _ = try fm.replaceItemAt(destURL, withItemAt: tempDest)
        } else {
            try fm.moveItem(at: tempDest, to: destURL)
        }
    }

    private func coordinatedAtomicCopy(from sourceURL: URL, to destURL: URL) throws {
        let fm = FileManager.default
        try Self.coordinateWrite(at: destURL, options: .forReplacing) { writeURL in
            if fm.fileExists(atPath: writeURL.path) {
                let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
                try data.write(to: writeURL, options: .atomic)
            } else {
                try fm.copyItem(at: sourceURL, to: writeURL)
            }
        }
    }

    private func quarantineFile(at url: URL, reason: String) -> ScratchbufQuarantinedFileWarning {
        let fm = FileManager.default
        let originalName = url.lastPathComponent
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = gregorian.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let stamp = String(
            format: "%04d%02d%02d-%02d%02d%02d",
            c.year ?? 2026, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
        let parent = url.deletingLastPathComponent()
        var candidateName = "\(originalName).corrupt-\(stamp)"
        var destURL = parent.appendingPathComponent(candidateName)
        if fm.fileExists(atPath: destURL.path) {
            let shortID = String(UUID().uuidString.lowercased().prefix(6))
            candidateName = "\(originalName).corrupt-\(stamp)-\(shortID)"
            destURL = parent.appendingPathComponent(candidateName)
        }
        if fm.fileExists(atPath: url.path) {
            try? fm.moveItem(at: url, to: destURL)
        }
        return ScratchbufQuarantinedFileWarning(
            originalFilename: originalName,
            quarantinedFilename: candidateName,
            reason: reason
        )
    }

    private static func isNoSuchFileError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) {
            return true
        }
        return false
    }

    private func archiveContentURL(for id: String) -> URL? {
        guard Self.isValidArchiveID(id) else { return nil }
        let url = archivesDirectory.appendingPathComponent("\(id).txt")
        guard Self.isContained(url, inside: archivesDirectory) else { return nil }
        return url
    }

    private static func isValidArchiveID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64 else { return false }
        for byte in id.utf8 {
            let ok = (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || (byte >= 48 && byte <= 57)
                || byte == 45 || byte == 95
            if !ok { return false }
        }
        return true
    }

    // MARK: - Static String & Path Helpers

    private static func isValidAttachmentByte(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122)
            || (byte >= 48 && byte <= 57)
            || byte == 46 || byte == 95 || byte == 45
    }

    private static func isAttachmentPrefixBoundary(_ byte: UInt8) -> Bool {
        switch byte {
        case 9, 10, 13, 32, 34, 39, 40, 58, 60, 91:
            return true
        default:
            return false
        }
    }

    private static func sanitizeExtension(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        var out = ""
        out.reserveCapacity(min(trimmed.count, 16))
        for scalar in trimmed.unicodeScalars where out.count < 16 {
            let v = scalar.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func sanitizeSlug(_ raw: String, maxLength: Int) -> String {
        let folded = raw.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        var result = ""
        result.reserveCapacity(min(folded.count, maxLength))
        var lastWasDash = false
        var lastWasDot = false

        for scalar in folded.unicodeScalars {
            let v = scalar.value
            let isAlnum = (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
            if isAlnum || v == 95 /* _ */ {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
                lastWasDot = false
            } else if v == 46 /* . */ {
                if !lastWasDot && !result.isEmpty {
                    result.append(".")
                    lastWasDot = true
                    lastWasDash = false
                }
            } else if !lastWasDash && !result.isEmpty {
                result.append("-")
                lastWasDash = true
                lastWasDot = false
            }
            if result.count >= maxLength {
                break
            }
        }

        return result.trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
    }

    private static func sanitizeDisplayLabel(_ raw: String, fallback: String) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(raw.count)
        var lastWasSpace = false
        for ch in raw {
            if ch == "[" || ch == "]" || ch == "(" || ch == ")" {
                continue
            }
            if ch == "\n" || ch == "\r" || ch == "\t" || ch == " " {
                if !lastWasSpace && !cleaned.isEmpty {
                    cleaned.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            cleaned.append(ch)
            lastWasSpace = false
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func resolveUniqueAttachmentFilename(
        desired: String,
        exists: (String) -> Bool
    ) -> String {
        if !exists(desired) {
            return desired
        }
        let stem: String
        let dotExt: String
        if let dotIdx = desired.lastIndex(of: "."), dotIdx > desired.startIndex {
            stem = String(desired[..<dotIdx])
            dotExt = String(desired[dotIdx...])
        } else {
            stem = desired
            dotExt = ""
        }

        for counter in 2...9_999 {
            let suffix = "-\(counter)"
            let maxStemBytes = max(1, maxAttachmentFilenameBytes - suffix.utf8.count - dotExt.utf8.count)
            let clippedStem = String(stem.prefix(maxStemBytes))
                .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
            let base = clippedStem.isEmpty ? "file" : clippedStem
            let candidate = "\(base)\(suffix)\(dotExt)"
            if isValidAttachmentFilename(candidate), !exists(candidate) {
                return candidate
            }
        }

        let shortID = String(UUID().uuidString.lowercased().prefix(8))
        let maxStemBytes = max(1, maxAttachmentFilenameBytes - 1 - shortID.utf8.count - dotExt.utf8.count)
        let base = String(stem.prefix(maxStemBytes)).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        return "\(base.isEmpty ? "file" : base)-\(shortID)\(dotExt)"
    }

    private static func unwrappedEvictedICloudFilename(_ name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 else { return nil }
        let start = name.index(after: name.startIndex)
        let end = name.index(name.endIndex, offsetBy: -7)
        let inner = String(name[start..<end])
        return isValidAttachmentFilename(inner) ? inner : nil
    }

    private static func withSecurityScopedAccess<T>(to rootURL: URL, _ body: () throws -> T) rethrows -> T {
        let didAccess = rootURL.startAccessingSecurityScopedResource()
        defer { if didAccess { rootURL.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    private static func normalizedFolderBufferFilename(_ name: String?) -> String {
        if let name, isValidAttachmentFilename(name) {
            return name
        }
        return "scratch.md"
    }

    private static func folderBufferCandidates(for preferredFormat: ScratchbufFormatMode) -> [String] {
        let preferred = ScratchbufExportFormat.defaultFormat(for: preferredFormat).defaultFilename
        let defaults = ["scratch.md", "scratch.org", "scratch.txt"]
        return [preferred] + defaults.filter { $0 != preferred }
    }
}
