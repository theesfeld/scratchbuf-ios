// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Exported Document & UTType Support

extension UTType {
    public static let scratchbufOrg = UTType(exportedAs: "com.theesfeld.scratchbuf.org", conformingTo: .plainText)
    public static let scratchbufMarkdown = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}

public enum ScratchbufExportFormat: String, CaseIterable, Identifiable, Sendable {
    case txt
    case md
    case org

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .txt: "Plain Text (.txt)"
        case .md: "Markdown (.md)"
        case .org: "Org-Mode (.org)"
        }
    }
    public var fileExtension: String { ".\(rawValue)" }
    public var defaultFilename: String { "scratch.\(rawValue)" }
    public var contentType: UTType {
        switch self {
        case .txt: .plainText
        case .md: .scratchbufMarkdown
        case .org: .scratchbufOrg
        }
    }

    public static func defaultFormat(for mode: ScratchbufFormatMode) -> ScratchbufExportFormat {
        switch mode {
        case .markdown: .md
        case .orgMode: .org
        case .none: .txt
        }
    }
}

public struct ScratchbufExportDocument: FileDocument, Sendable {
    public static var readableContentTypes: [UTType] { [.plainText, .text, .scratchbufMarkdown, .scratchbufOrg] }
    public let content: String

    public init(content: String) {
        self.content = content
    }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.content = text
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(content.utf8))
    }
}

// MARK: - Archive Snapshots, Fold State & Sync State Persisted Models

public enum ArchiveReason: String, Codable, Sendable {
    case manual = "manual"
    case clearBuffer = "clear_buffer"
    case importReplace = "import_replace"
    case restoreBackup = "restore_backup"
    case syncInitialLink = "sync_initial_link"
    case syncConflictLocal = "sync_conflict_local"
    case syncConflictRemote = "sync_conflict_remote"

    public var displayLabel: String {
        switch self {
        case .manual: "Manual Snapshot"
        case .clearBuffer: "Cleared Buffer"
        case .importReplace: "Before Import"
        case .restoreBackup: "Before Restore"
        case .syncInitialLink: "Before File Link"
        case .syncConflictLocal: "Sync Conflict (Local)"
        case .syncConflictRemote: "Sync Conflict (Remote)"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "manual"
        self = ArchiveReason(rawValue: raw) ?? .manual
    }
}

public struct ScratchbufArchiveSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let schemaVersion: Int
    public let createdAt: String
    public let reason: ArchiveReason
    public let content: String
    public let contentSHA256: String
    public let lineCount: Int
    public let wordCount: Int
    public let charCount: Int
    public let previewExcerpt: String

    public var reasonLabel: String { reason.displayLabel }

    enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion = "schema_version"
        case createdAt = "created_at"
        case reason
        case content
        case contentSHA256 = "content_sha256"
        case lineCount = "line_count"
        case wordCount = "word_count"
        case charCount = "char_count"
        case previewExcerpt = "preview_excerpt"
    }

    public init(content: String, reason: ArchiveReason) {
        self.id = UUID().uuidString.lowercased()
        self.schemaVersion = 1
        self.createdAt = ScratchbufCodec.rfc3339UTC()
        self.reason = reason
        self.content = content
        self.contentSHA256 = ScratchbufCodec.sha256Hex(content)
        let normalizedNewlines = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedNewlines.isEmpty ? [] : normalizedNewlines.components(separatedBy: "\n")
        self.lineCount = lines.count
        self.wordCount = content.split(whereSeparator: \.isWhitespace).count
        self.charCount = content.unicodeScalars.count
        let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        self.previewExcerpt = ScratchbufCodec.truncateUTF8(firstNonEmpty.trimmingCharacters(in: .whitespaces), maxBytes: 160)
    }
}

public struct ScratchbufArchiveStoreDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: String
    public var maxSnapshots: Int
    public var prunedCount: Int
    public var snapshots: [ScratchbufArchiveSnapshot]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case maxSnapshots = "max_snapshots"
        case prunedCount = "pruned_count"
        case snapshots
    }

    public init(
        schemaVersion: Int = 1,
        updatedAt: String = ScratchbufCodec.rfc3339UTC(),
        maxSnapshots: Int = ScratchbufBranding.maxArchives,
        prunedCount: Int = 0,
        snapshots: [ScratchbufArchiveSnapshot] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.maxSnapshots = maxSnapshots
        self.prunedCount = max(0, prunedCount)
        self.snapshots = snapshots
    }
}

public enum OrgFoldVisibility: String, Codable, Sendable {
    case folded
    case children
    case expanded

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "expanded"
        self = OrgFoldVisibility(rawValue: raw) ?? .expanded
    }
}

public struct FoldedHeadingEntry: Codable, Sendable, Equatable {
    public let lineIndex: Int
    public let headingLevel: Int
    public let headingFingerprint: String
    public let foldVisibility: OrgFoldVisibility
    public let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case lineIndex = "line_index"
        case headingLevel = "heading_level"
        case headingFingerprint = "heading_fingerprint"
        case foldVisibility = "fold_visibility"
        case updatedAt = "updated_at"
    }
}

public struct ScratchbufFoldStateDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: String
    public var bufferSHA256: String?
    public var bufferByteCount: Int
    public var bufferUtf16Len: Int
    public var cursorUtf16Location: Int
    public var cursorUtf16Length: Int
    public var scrollContentOffsetY: Double
    public var orgModeEnabledAtSave: Bool
    public var foldedHeadings: [FoldedHeadingEntry]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case bufferSHA256 = "buffer_sha256"
        case bufferByteCount = "buffer_byte_count"
        case bufferUtf16Len = "buffer_utf16_len"
        case cursorUtf16Location = "cursor_utf16_location"
        case cursorUtf16Length = "cursor_utf16_length"
        case scrollContentOffsetY = "scroll_content_offset_y"
        case orgModeEnabledAtSave = "org_mode_enabled_at_save"
        case foldedHeadings = "folded_headings"
    }

    public init(
        bufferSHA256: String? = nil,
        bufferByteCount: Int = 0,
        bufferUtf16Len: Int = 0,
        cursorUtf16Location: Int = 0,
        cursorUtf16Length: Int = 0,
        scrollContentOffsetY: Double = 0,
        orgModeEnabledAtSave: Bool = false,
        foldedHeadings: [FoldedHeadingEntry] = []
    ) {
        self.schemaVersion = 1
        self.updatedAt = ScratchbufCodec.rfc3339UTC()
        self.bufferSHA256 = bufferSHA256
        self.bufferByteCount = max(0, bufferByteCount)
        self.bufferUtf16Len = max(0, bufferUtf16Len)
        self.cursorUtf16Location = max(0, cursorUtf16Location)
        self.cursorUtf16Length = max(0, cursorUtf16Length)
        self.scrollContentOffsetY = scrollContentOffsetY.isFinite ? max(0, scrollContentOffsetY) : 0
        self.orgModeEnabledAtSave = orgModeEnabledAtSave
        self.foldedHeadings = foldedHeadings
    }

    public func sanitized() -> ScratchbufFoldStateDocument {
        var copy = self
        copy.bufferByteCount = max(0, bufferByteCount)
        copy.bufferUtf16Len = max(0, bufferUtf16Len)
        copy.cursorUtf16Location = max(0, cursorUtf16Location)
        copy.cursorUtf16Length = max(0, cursorUtf16Length)
        copy.scrollContentOffsetY = scrollContentOffsetY.isFinite ? max(0, scrollContentOffsetY) : 0
        copy.foldedHeadings = Array(
            foldedHeadings
                .filter { $0.foldVisibility != .expanded && $0.lineIndex >= 0 && (1...12).contains($0.headingLevel) }
                .prefix(5_000)
        )
        return copy
    }
}

public enum SyncStatus: String, Codable, Sendable {
    case unlinked
    case active
    case bookmarkStale = "bookmark_stale"
    case conflictResolved = "conflict_resolved"
    case error

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "unlinked"
        self = SyncStatus(rawValue: raw) ?? .unlinked
    }
}

public struct ScratchbufSyncStateDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var status: SyncStatus
    public var updatedAt: String
    public var bookmarkDataBase64: String?
    public var linkedFilename: String?
    public var lastSyncedSHA256: String?
    public var lastSyncedAt: String?
    public var lastRemoteModifiedAt: String?
    public var lastErrorMessage: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case status
        case updatedAt = "updated_at"
        case bookmarkDataBase64 = "bookmark_data_base64"
        case linkedFilename = "linked_filename"
        case lastSyncedSHA256 = "last_synced_sha256"
        case lastSyncedAt = "last_synced_at"
        case lastRemoteModifiedAt = "last_remote_modified_at"
        case lastErrorMessage = "last_error_message"
    }

    public init() {
        self.schemaVersion = 1
        self.status = .unlinked
        self.updatedAt = ScratchbufCodec.rfc3339UTC()
    }
}

// MARK: - Coordinated External I/O Transfer Types

public struct ExternalTextReadResult: Sendable {
    public let text: String
    public let filename: String
    public let modifiedAt: Date?
}

public struct ResolvedBookmarkResult: Sendable {
    public let url: URL
    public let refreshedBookmark: String?
}

public enum CoordinatedPushOutcome: Sendable {
    case written(refreshedBookmark: String?, remoteModifiedAt: Date?)
    case remoteChanged(refreshedBookmark: String?, remoteURL: URL, remoteText: String, filename: String, remoteModifiedAt: Date?)
}

// MARK: - Atomic Local Persistence & Coordinated Two-Way File Sync

public enum ScratchbufIOError: LocalizedError, Sendable {
    case exceedsSizeLimit(bytes: Int)
    case unreadableUTF8
    case bookmarkUnresolvable

    public var errorDescription: String? {
        switch self {
        case .exceedsSizeLimit:
            "File exceeds the 1 MB scratch buffer limit."
        case .unreadableUTF8:
            "This file could not be read as UTF-8 plain text."
        case .bookmarkUnresolvable:
            "The linked file could not be accessed. Please re-link it in Settings."
        }
    }
}

public struct ScratchbufDocumentIO: Sendable {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let dir = baseDirectory {
            self.baseDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent("scratchbuf", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    private var bufferURL: URL { baseDirectory.appendingPathComponent("scratch.txt") }
    private var archivesURL: URL { baseDirectory.appendingPathComponent("archives.json") }
    private var foldStateURL: URL { baseDirectory.appendingPathComponent("fold_state.json") }
    private var syncStateURL: URL { baseDirectory.appendingPathComponent("sync_state.json") }

    public func loadBufferModificationDate() -> Date? {
        guard let values = try? bufferURL.resourceValues(forKeys: [.contentModificationDateKey]) else {
            return nil
        }
        return values.contentModificationDate
    }

    public func loadBuffer() -> String {
        guard let data = try? Data(contentsOf: bufferURL),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    public func saveBuffer(_ text: String) throws {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: bufferURL, options: .atomic)
    }

    public func loadArchives() -> ScratchbufArchiveStoreDocument {
        guard let data = try? Data(contentsOf: archivesURL),
              let doc = try? JSONDecoder().decode(ScratchbufArchiveStoreDocument.self, from: data) else {
            return ScratchbufArchiveStoreDocument()
        }
        return doc
    }

    public func saveArchives(_ doc: ScratchbufArchiveStoreDocument) {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(doc) else { return }
        try? data.write(to: archivesURL, options: .atomic)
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
        try? data.write(to: foldStateURL, options: .atomic)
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
        try? data.write(to: syncStateURL, options: .atomic)
    }

    // MARK: - Synchronous Coordinated Primitives (Call Off MainActor)

    /// Read any UTF-8 plain-text file (`.txt`, `.md`, `.org`, source) with 1 MiB safety bound.
    public func readExternalPlainText(from url: URL) throws -> ExternalTextReadResult {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordError: NSError?
        var readResult: Result<(String, Date?), Error> = .failure(ScratchbufIOError.unreadableUTF8)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            do {
                let attrs = try? readURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                if let size = attrs?.fileSize, size > ScratchbufBranding.maxBufferBytes {
                    readResult = .failure(ScratchbufIOError.exceedsSizeLimit(bytes: size))
                    return
                }
                let data = try Data(contentsOf: readURL)
                if data.count > ScratchbufBranding.maxBufferBytes {
                    readResult = .failure(ScratchbufIOError.exceedsSizeLimit(bytes: data.count))
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    readResult = .failure(ScratchbufIOError.unreadableUTF8)
                    return
                }
                readResult = .success((text, attrs?.contentModificationDate))
            } catch {
                readResult = .failure(error)
            }
        }
        if let err = coordError { throw err }
        let (text, modDate) = try readResult.get()
        return ExternalTextReadResult(text: text, filename: url.lastPathComponent, modifiedAt: modDate)
    }

    @discardableResult
    public func writeExternalPlainText(_ text: String, to url: URL) throws -> Date? {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        let data = Data(text.utf8)
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordError: NSError?
        var writeResult: Result<Date?, Error> = .success(nil)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { writeURL in
            do {
                try data.write(to: writeURL, options: .atomic)
                let attrs = try? writeURL.resourceValues(forKeys: [.contentModificationDateKey])
                writeResult = .success(attrs?.contentModificationDate ?? Date())
            } catch {
                writeResult = .failure(error)
            }
        }
        if let err = coordError { throw err }
        return try writeResult.get()
    }

    public func makeBookmark(for url: URL) throws -> String {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return data.base64EncodedString()
    }

    public func resolveBookmark(base64: String) throws -> ResolvedBookmarkResult {
        guard let data = Data(base64Encoded: base64) else {
            throw ScratchbufIOError.bookmarkUnresolvable
        }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        var refreshed: String?
        if stale, let fresh = try? makeBookmark(for: url) {
            refreshed = fresh
        }
        return ResolvedBookmarkResult(url: url, refreshedBookmark: refreshed)
    }

    /// Atomically verifies under a single `NSFileCoordinator` lock that the remote file has not
    /// changed since `expectedBaseSHA256` before writing local edits; returns `.remoteChanged`
    /// if a concurrent Mac/iPad edit occurred so the caller can conflict-archive without clobbering.
    public func pushIfRemoteUnchanged(
        text: String,
        localSHA256: String,
        expectedBaseSHA256: String?,
        bookmarkBase64: String
    ) throws -> CoordinatedPushOutcome {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        let resolved = try resolveBookmark(base64: bookmarkBase64)
        let url = resolved.url
        let data = Data(text.utf8)

        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordError: NSError?
        var outcomeResult: Result<CoordinatedPushOutcome, Error> = .failure(ScratchbufIOError.bookmarkUnresolvable)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: url,
            options: [],
            writingItemAt: url,
            options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            do {
                if FileManager.default.fileExists(atPath: readURL.path) {
                    let attrs = try? readURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    if let size = attrs?.fileSize, size > ScratchbufBranding.maxBufferBytes {
                        outcomeResult = .failure(ScratchbufIOError.exceedsSizeLimit(bytes: size))
                        return
                    }
                    let remoteData = try Data(contentsOf: readURL)
                    if remoteData.count > ScratchbufBranding.maxBufferBytes {
                        outcomeResult = .failure(ScratchbufIOError.exceedsSizeLimit(bytes: remoteData.count))
                        return
                    }
                    guard let remoteText = String(data: remoteData, encoding: .utf8) else {
                        outcomeResult = .failure(ScratchbufIOError.unreadableUTF8)
                        return
                    }
                    let remoteSHA = ScratchbufCodec.sha256Hex(remoteText)
                    if remoteSHA == localSHA256 {
                        outcomeResult = .success(
                            .written(refreshedBookmark: resolved.refreshedBookmark, remoteModifiedAt: attrs?.contentModificationDate)
                        )
                        return
                    }
                    let remoteDiverged = if let expectedBaseSHA256 {
                        remoteSHA != expectedBaseSHA256
                    } else {
                        !remoteText.isEmpty
                    }
                    if remoteDiverged {
                        outcomeResult = .success(
                            .remoteChanged(
                                refreshedBookmark: resolved.refreshedBookmark,
                                remoteURL: url,
                                remoteText: remoteText,
                                filename: url.lastPathComponent,
                                remoteModifiedAt: attrs?.contentModificationDate
                            )
                        )
                        return
                    }
                }
                try data.write(to: writeURL, options: .atomic)
                let writtenAttrs = try? writeURL.resourceValues(forKeys: [.contentModificationDateKey])
                outcomeResult = .success(
                    .written(
                        refreshedBookmark: resolved.refreshedBookmark,
                        remoteModifiedAt: writtenAttrs?.contentModificationDate ?? Date()
                    )
                )
            } catch {
                outcomeResult = .failure(error)
            }
        }
        if let err = coordError { throw err }
        return try outcomeResult.get()
    }

    // MARK: - Async Off-MainActor Coordinated Helpers (Never Block UI on Evicted .icloud Files)

    public func readExternalPlainTextAsync(from url: URL) async throws -> ExternalTextReadResult {
        try await Task.detached(priority: .utility) {
            try self.readExternalPlainText(from: url)
        }.value
    }

    @discardableResult
    public func writeExternalPlainTextAsync(_ text: String, to url: URL) async throws -> Date? {
        try await Task.detached(priority: .utility) {
            try self.writeExternalPlainText(text, to: url)
        }.value
    }

    public func makeBookmarkAsync(for url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            try self.makeBookmark(for: url)
        }.value
    }

    public func makeBookmarkAndReadAsync(for url: URL) async throws -> (bookmarkBase64: String, read: ExternalTextReadResult) {
        try await Task.detached(priority: .utility) {
            let bookmark = try self.makeBookmark(for: url)
            let read = try self.readExternalPlainText(from: url)
            return (bookmarkBase64: bookmark, read: read)
        }.value
    }

    public func resolveBookmarkAndReadAsync(base64: String) async throws -> (resolved: ResolvedBookmarkResult, read: ExternalTextReadResult) {
        try await Task.detached(priority: .utility) {
            let resolved = try self.resolveBookmark(base64: base64)
            let read = try self.readExternalPlainText(from: resolved.url)
            return (resolved: resolved, read: read)
        }.value
    }

    public func pushIfRemoteUnchangedAsync(
        text: String,
        localSHA256: String,
        expectedBaseSHA256: String?,
        bookmarkBase64: String
    ) async throws -> CoordinatedPushOutcome {
        try await Task.detached(priority: .utility) {
            try self.pushIfRemoteUnchanged(
                text: text,
                localSHA256: localSHA256,
                expectedBaseSHA256: expectedBaseSHA256,
                bookmarkBase64: bookmarkBase64
            )
        }.value
    }
}
