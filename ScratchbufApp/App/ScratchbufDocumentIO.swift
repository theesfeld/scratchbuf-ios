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
    public var defaultFilename: String { "scratch.\(rawValue)" }
    public var contentType: UTType {
        switch self {
        case .txt: .plainText
        case .md: .scratchbufMarkdown
        case .org: .scratchbufOrg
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

public struct ScratchbufModeFlags: Codable, Sendable, Equatable {
    public let markdownEnabled: Bool
    public let orgModeEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case markdownEnabled = "markdown_enabled"
        case orgModeEnabled = "org_mode_enabled"
    }
}

public struct ScratchbufArchiveSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let schemaVersion: Int
    public let createdAt: String
    public let bufferModifiedAt: String?
    public let reason: ArchiveReason
    public let reasonLabel: String
    public let sourceOrigin: String
    public let sourceFilename: String?
    public let sourceAppVersion: String
    public let parentSnapshotID: String?
    public let content: String
    public let contentSHA256: String
    public let byteCount: Int
    public let lineCount: Int
    public let wordCount: Int
    public let charCount: Int
    public let previewExcerpt: String
    public let writingModeFlags: ScratchbufModeFlags

    enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion = "schema_version"
        case createdAt = "created_at"
        case bufferModifiedAt = "buffer_modified_at"
        case reason
        case reasonLabel = "reason_label"
        case sourceOrigin = "source_origin"
        case sourceFilename = "source_filename"
        case sourceAppVersion = "source_app_version"
        case parentSnapshotID = "parent_snapshot_id"
        case content
        case contentSHA256 = "content_sha256"
        case byteCount = "byte_count"
        case lineCount = "line_count"
        case wordCount = "word_count"
        case charCount = "char_count"
        case previewExcerpt = "preview_excerpt"
        case writingModeFlags = "writing_mode_flags"
    }

    public init(
        content: String,
        reason: ArchiveReason,
        bufferModifiedAt: String? = nil,
        sourceOrigin: String = "local_buffer",
        sourceFilename: String? = nil,
        parentSnapshotID: String? = nil,
        markdownEnabled: Bool = true,
        orgModeEnabled: Bool = false
    ) {
        self.id = UUID().uuidString.lowercased()
        self.schemaVersion = 1
        self.createdAt = ScratchbufCodec.rfc3339UTC()
        let trimmedMod = bufferModifiedAt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bufferModifiedAt = (trimmedMod?.isEmpty == false) ? trimmedMod : nil
        self.reason = reason
        self.reasonLabel = reason.displayLabel
        self.sourceOrigin = sourceOrigin
        let trimmedFilename = sourceFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceFilename = (trimmedFilename?.isEmpty == false) ? trimmedFilename : nil
        self.sourceAppVersion = PendingAppendItem.currentVersionLabel()
        let trimmedParent = parentSnapshotID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.parentSnapshotID = (trimmedParent?.isEmpty == false) ? trimmedParent : nil
        self.content = content
        self.contentSHA256 = ScratchbufCodec.sha256Hex(content)
        self.byteCount = Data(content.utf8).count
        let normalizedNewlines = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedNewlines.isEmpty ? [] : normalizedNewlines.components(separatedBy: "\n")
        self.lineCount = lines.count
        self.wordCount = content.split(whereSeparator: \.isWhitespace).count
        self.charCount = content.unicodeScalars.count
        let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        self.previewExcerpt = ScratchbufCodec.truncateUTF8(firstNonEmpty.trimmingCharacters(in: .whitespaces), maxBytes: 160)
        self.writingModeFlags = ScratchbufModeFlags(markdownEnabled: markdownEnabled, orgModeEnabled: orgModeEnabled)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(bufferModifiedAt, forKey: .bufferModifiedAt)
        try c.encode(reason, forKey: .reason)
        try c.encode(reasonLabel, forKey: .reasonLabel)
        try c.encode(sourceOrigin, forKey: .sourceOrigin)
        try c.encode(sourceFilename, forKey: .sourceFilename)
        try c.encode(sourceAppVersion, forKey: .sourceAppVersion)
        try c.encode(parentSnapshotID, forKey: .parentSnapshotID)
        try c.encode(content, forKey: .content)
        try c.encode(contentSHA256, forKey: .contentSHA256)
        try c.encode(byteCount, forKey: .byteCount)
        try c.encode(lineCount, forKey: .lineCount)
        try c.encode(wordCount, forKey: .wordCount)
        try c.encode(charCount, forKey: .charCount)
        try c.encode(previewExcerpt, forKey: .previewExcerpt)
        try c.encode(writingModeFlags, forKey: .writingModeFlags)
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
                .filter { $0.foldVisibility != .expanded && $0.lineIndex >= 0 && (1...6).contains($0.headingLevel) }
                .prefix(5_000)
        )
        return copy
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(bufferSHA256, forKey: .bufferSHA256)
        try c.encode(bufferByteCount, forKey: .bufferByteCount)
        try c.encode(bufferUtf16Len, forKey: .bufferUtf16Len)
        try c.encode(cursorUtf16Location, forKey: .cursorUtf16Location)
        try c.encode(cursorUtf16Length, forKey: .cursorUtf16Length)
        try c.encode(scrollContentOffsetY, forKey: .scrollContentOffsetY)
        try c.encode(orgModeEnabledAtSave, forKey: .orgModeEnabledAtSave)
        try c.encode(foldedHeadings, forKey: .foldedHeadings)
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
    public var syncID: String
    public var status: SyncStatus
    public var updatedAt: String
    public var bookmarkDataBase64: String?
    public var bookmarkCreatedAt: String?
    public var bookmarkRefreshedAt: String?
    public var linkedFilename: String?
    public var linkedUTI: String?
    public var linkedIsUbiquitous: Bool?
    public var lastSyncedSHA256: String?
    public var lastLocalSHA256: String?
    public var lastRemoteSHA256: String?
    public var lastSyncedAt: String?
    public var lastSyncDirection: String?
    public var lastLocalModifiedAt: String?
    public var lastRemoteModifiedAt: String?
    public var syncRevision: Int64
    public var lastConflictArchiveID: String?
    public var lastErrorMessage: String?
    public var lastErrorAt: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case syncID = "sync_id"
        case status
        case updatedAt = "updated_at"
        case bookmarkDataBase64 = "bookmark_data_base64"
        case bookmarkCreatedAt = "bookmark_created_at"
        case bookmarkRefreshedAt = "bookmark_refreshed_at"
        case linkedFilename = "linked_filename"
        case linkedUTI = "linked_uti"
        case linkedIsUbiquitous = "linked_is_ubiquitous"
        case lastSyncedSHA256 = "last_synced_sha256"
        case lastLocalSHA256 = "last_local_sha256"
        case lastRemoteSHA256 = "last_remote_sha256"
        case lastSyncedAt = "last_synced_at"
        case lastSyncDirection = "last_sync_direction"
        case lastLocalModifiedAt = "last_local_modified_at"
        case lastRemoteModifiedAt = "last_remote_modified_at"
        case syncRevision = "sync_revision"
        case lastConflictArchiveID = "last_conflict_archive_id"
        case lastErrorMessage = "last_error_message"
        case lastErrorAt = "last_error_at"
    }

    public init() {
        self.schemaVersion = 1
        self.syncID = UUID().uuidString.lowercased()
        self.status = .unlinked
        self.updatedAt = ScratchbufCodec.rfc3339UTC()
        self.syncRevision = 0
    }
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
        let data = Data(text.utf8)
        guard data.count <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: data.count)
        }
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try data.write(to: bufferURL, options: .atomic)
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

    /// Read any UTF-8 plain-text file (`.txt`, `.md`, `.org`, source) with 1 MiB safety bound.
    public func readExternalPlainText(from url: URL) throws -> (text: String, filename: String, modifiedAt: Date?) {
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
        return (text, url.lastPathComponent, modDate)
    }

    public func writeExternalPlainText(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        guard data.count <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: data.count)
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { writeURL in
            do {
                try data.write(to: writeURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let err = coordError { throw err }
        if let err = writeError { throw err }
    }

    public func makeBookmark(for url: URL) throws -> (base64: String, isUbiquitous: Bool) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey])
        return (data.base64EncodedString(), values?.isUbiquitousItem ?? false)
    }

    public func resolveBookmark(base64: String) throws -> (url: URL, refreshedBookmark: String?) {
        guard let data = Data(base64Encoded: base64) else {
            throw ScratchbufIOError.bookmarkUnresolvable
        }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        var refreshed: String?
        if stale, let fresh = try? makeBookmark(for: url) {
            refreshed = fresh.base64
        }
        return (url, refreshed)
    }
}
