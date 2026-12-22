// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreTransferable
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

public struct ScratchbufExportDocument: Transferable, Sendable {
    public let content: String
    public let format: ScratchbufExportFormat

    public var text: String { content }

    public init(content: String, format: ScratchbufExportFormat = .txt) {
        self.content = content
        self.format = format
    }

    public init(text: String, format: ScratchbufExportFormat = .txt) {
        self.content = text
        self.format = format
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .scratchbufMarkdown) { document in
            guard document.format == .md else {
                throw CocoaError(.fileWriteUnknown)
            }
            return Data(document.content.utf8)
        }
        .exportingCondition { $0.format == .md }

        DataRepresentation(exportedContentType: .scratchbufOrg) { document in
            guard document.format == .org else {
                throw CocoaError(.fileWriteUnknown)
            }
            return Data(document.content.utf8)
        }
        .exportingCondition { $0.format == .org }

        DataRepresentation(exportedContentType: .plainText) { document in
            guard document.format == .txt else {
                throw CocoaError(.fileWriteUnknown)
            }
            return Data(document.content.utf8)
        }
        .exportingCondition { $0.format == .txt }
    }
}

// MARK: - Archive Snapshots (Lightweight Index Metadata + Lazy Per-Snapshot Body Files)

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

/// Lightweight archive metadata stored in `archives_index.json`.
/// Full snapshot text is stored lazily in `archives/<id>.txt` and read on demand.
public struct ScratchbufArchiveSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let schemaVersion: Int
    public let createdAt: String
    public let reason: ArchiveReason
    public let contentSHA256: String
    public let lineCount: Int
    public let wordCount: Int
    public let charCount: Int
    public let previewExcerpt: String
    public let referencedAttachments: [String]

    public var reasonLabel: String { reason.displayLabel }
    public var uuid: UUID? { UUID(uuidString: id) }

    enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion = "schema_version"
        case createdAt = "created_at"
        case reason
        case contentSHA256 = "content_sha256"
        case lineCount = "line_count"
        case wordCount = "word_count"
        case charCount = "char_count"
        case previewExcerpt = "preview_excerpt"
        case referencedAttachments = "referenced_attachments"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        schemaVersion: Int = 2,
        createdAt: String = ScratchbufCodec.rfc3339UTC(),
        reason: ArchiveReason,
        contentSHA256: String,
        lineCount: Int,
        wordCount: Int,
        charCount: Int,
        previewExcerpt: String,
        referencedAttachments: [String] = []
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.reason = reason
        self.contentSHA256 = contentSHA256
        self.lineCount = max(0, lineCount)
        self.wordCount = max(0, wordCount)
        self.charCount = max(0, charCount)
        self.previewExcerpt = previewExcerpt
        self.referencedAttachments = referencedAttachments
    }

    public init(content: String, reason: ArchiveReason, contentSHA256: String? = nil) {
        self.id = UUID().uuidString.lowercased()
        self.schemaVersion = 2
        self.createdAt = ScratchbufCodec.rfc3339UTC()
        self.reason = reason
        self.contentSHA256 = contentSHA256 ?? ScratchbufCodec.sha256Hex(content)
        let normalizedNewlines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedNewlines.isEmpty ? [] : normalizedNewlines.components(separatedBy: "\n")
        self.lineCount = lines.count
        self.wordCount = content.split(whereSeparator: \.isWhitespace).count
        self.charCount = content.unicodeScalars.count
        let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        self.previewExcerpt = ScratchbufCodec.truncateUTF8(
            firstNonEmpty.trimmingCharacters(in: .whitespaces),
            maxBytes: 160
        )
        self.referencedAttachments = ScratchbufDocumentIO
            .extractReferencedAttachmentFilenames(from: [content])
            .sorted()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ScratchbufCodec.rfc3339UTC()
        self.reason = try c.decodeIfPresent(ArchiveReason.self, forKey: .reason) ?? .manual
        self.contentSHA256 = try c.decodeIfPresent(String.self, forKey: .contentSHA256) ?? ""
        self.lineCount = max(0, try c.decodeIfPresent(Int.self, forKey: .lineCount) ?? 0)
        self.wordCount = max(0, try c.decodeIfPresent(Int.self, forKey: .wordCount) ?? 0)
        self.charCount = max(0, try c.decodeIfPresent(Int.self, forKey: .charCount) ?? 0)
        self.previewExcerpt = try c.decodeIfPresent(String.self, forKey: .previewExcerpt) ?? ""
        self.referencedAttachments = try c.decodeIfPresent([String].self, forKey: .referencedAttachments) ?? []
    }
}

public typealias ScratchbufArchiveIndexDocument = ScratchbufArchiveStoreDocument

public struct ScratchbufArchiveStoreDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: String
    public var snapshots: [ScratchbufArchiveSnapshot]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case snapshots
    }

    public init(
        schemaVersion: Int = 2,
        updatedAt: String = ScratchbufCodec.rfc3339UTC(),
        snapshots: [ScratchbufArchiveSnapshot] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.snapshots = snapshots
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ScratchbufCodec.rfc3339UTC()
        self.snapshots = try c.decodeIfPresent([ScratchbufArchiveSnapshot].self, forKey: .snapshots) ?? []
    }
}

/// Internal legacy decoder for one-time migration from monolithic `archives.json`.
internal struct LegacyMonolithicArchiveSnapshot: Decodable, Sendable {
    let id: String
    let createdAt: String?
    let reason: ArchiveReason?
    let content: String
    let contentSHA256: String?
    let lineCount: Int?
    let wordCount: Int?
    let charCount: Int?
    let previewExcerpt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case reason
        case content
        case contentSHA256 = "content_sha256"
        case lineCount = "line_count"
        case wordCount = "word_count"
        case charCount = "char_count"
        case previewExcerpt = "preview_excerpt"
    }
}

internal struct LegacyMonolithicArchiveStoreDocument: Decodable, Sendable {
    let updatedAt: String?
    let snapshots: [LegacyMonolithicArchiveSnapshot]

    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case snapshots
    }
}

// MARK: - Fold State & Sync State Persisted Models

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

    public init(
        lineIndex: Int,
        headingLevel: Int,
        headingFingerprint: String,
        foldVisibility: OrgFoldVisibility,
        updatedAt: String
    ) {
        self.lineIndex = lineIndex
        self.headingLevel = headingLevel
        self.headingFingerprint = headingFingerprint
        self.foldVisibility = foldVisibility
        self.updatedAt = updatedAt
    }
}

public struct ScratchbufFoldStateDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: String
    public var cursorUtf16Location: Int
    public var cursorUtf16Length: Int
    public var scrollContentOffsetY: Double
    public var foldedHeadings: [FoldedHeadingEntry]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case cursorUtf16Location = "cursor_utf16_location"
        case cursorUtf16Length = "cursor_utf16_length"
        case scrollContentOffsetY = "scroll_content_offset_y"
        case foldedHeadings = "folded_headings"
    }

    public init(
        schemaVersion: Int = 2,
        updatedAt: String = ScratchbufCodec.rfc3339UTC(),
        cursorUtf16Location: Int = 0,
        cursorUtf16Length: Int = 0,
        scrollContentOffsetY: Double = 0,
        foldedHeadings: [FoldedHeadingEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.cursorUtf16Location = max(0, cursorUtf16Location)
        self.cursorUtf16Length = max(0, cursorUtf16Length)
        self.scrollContentOffsetY = scrollContentOffsetY.isFinite ? max(0, scrollContentOffsetY) : 0
        self.foldedHeadings = foldedHeadings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ScratchbufCodec.rfc3339UTC()
        self.cursorUtf16Location = max(0, try c.decodeIfPresent(Int.self, forKey: .cursorUtf16Location) ?? 0)
        self.cursorUtf16Length = max(0, try c.decodeIfPresent(Int.self, forKey: .cursorUtf16Length) ?? 0)
        let scroll = try c.decodeIfPresent(Double.self, forKey: .scrollContentOffsetY) ?? 0
        self.scrollContentOffsetY = scroll.isFinite ? max(0, scroll) : 0
        self.foldedHeadings = try c.decodeIfPresent([FoldedHeadingEntry].self, forKey: .foldedHeadings) ?? []
    }

    public func sanitized() -> ScratchbufFoldStateDocument {
        var copy = self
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

public enum ScratchbufSyncTargetKind: String, Codable, Sendable, Equatable {
    case file
    case folder

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "file"
        self = ScratchbufSyncTargetKind(rawValue: raw) ?? .file
    }
}

public struct ScratchbufSyncStateDocument: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var status: SyncStatus
    public var updatedAt: String
    public var bookmarkDataBase64: String?
    public var linkedFilename: String?
    public var targetKind: ScratchbufSyncTargetKind?
    public var folderBufferFilename: String?
    public var lastSyncedSHA256: String?
    public var lastSyncedAt: String?
    public var lastRemoteModifiedAt: String?
    public var lastErrorMessage: String?

    public var effectiveTargetKind: ScratchbufSyncTargetKind {
        targetKind ?? .file
    }

    public var isFolderSync: Bool {
        effectiveTargetKind == .folder
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case status
        case updatedAt = "updated_at"
        case bookmarkDataBase64 = "bookmark_data_base64"
        case linkedFilename = "linked_filename"
        case targetKind = "target_kind"
        case folderBufferFilename = "folder_buffer_filename"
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.status = try c.decodeIfPresent(SyncStatus.self, forKey: .status) ?? .unlinked
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ScratchbufCodec.rfc3339UTC()
        self.bookmarkDataBase64 = try c.decodeIfPresent(String.self, forKey: .bookmarkDataBase64)
        self.linkedFilename = try c.decodeIfPresent(String.self, forKey: .linkedFilename)
        self.targetKind = try c.decodeIfPresent(ScratchbufSyncTargetKind.self, forKey: .targetKind)
        self.folderBufferFilename = try c.decodeIfPresent(String.self, forKey: .folderBufferFilename)
        self.lastSyncedSHA256 = try c.decodeIfPresent(String.self, forKey: .lastSyncedSHA256)
        self.lastSyncedAt = try c.decodeIfPresent(String.self, forKey: .lastSyncedAt)
        self.lastRemoteModifiedAt = try c.decodeIfPresent(String.self, forKey: .lastRemoteModifiedAt)
        self.lastErrorMessage = try c.decodeIfPresent(String.self, forKey: .lastErrorMessage)
    }
}

// MARK: - Attachments, Load Warnings & Coordinated I/O Transfer Types

public struct ScratchbufOrphanAttachment: Identifiable, Sendable, Equatable {
    public let filename: String
    public let byteCount: Int64
    public var id: String { filename }

    public init(filename: String, byteCount: Int64) {
        self.filename = filename
        self.byteCount = max(0, byteCount)
    }
}

public struct SavedAttachmentResult: Sendable, Equatable {
    public let filename: String
    public let displayLabel: String
    public let byteCount: Int64
    public let refreshedBookmark: String?

    public init(
        filename: String,
        displayLabel: String,
        byteCount: Int64,
        refreshedBookmark: String? = nil
    ) {
        self.filename = filename
        self.displayLabel = displayLabel
        self.byteCount = byteCount
        self.refreshedBookmark = refreshedBookmark
    }
}

public struct PreserveAttachmentsResult: Sendable, Equatable {
    public let preservedCount: Int
    public let failedCount: Int
    public let bookmarkUnresolvable: Bool

    public init(preservedCount: Int, failedCount: Int, bookmarkUnresolvable: Bool) {
        self.preservedCount = preservedCount
        self.failedCount = failedCount
        self.bookmarkUnresolvable = bookmarkUnresolvable
    }
}

public struct FolderProbeResult: Sendable, Equatable {
    public let bookmarkBase64: String
    public let folderName: String
    public let bufferFilename: String
    public let existingText: String?
    public let modifiedAt: Date?

    public init(
        bookmarkBase64: String,
        folderName: String,
        bufferFilename: String,
        existingText: String?,
        modifiedAt: Date?
    ) {
        self.bookmarkBase64 = bookmarkBase64
        self.folderName = folderName
        self.bufferFilename = bufferFilename
        self.existingText = existingText
        self.modifiedAt = modifiedAt
    }
}

public struct ExternalTextReadResult: Sendable, Equatable {
    public let text: String
    public let filename: String
    public let modifiedAt: Date?

    public init(text: String, filename: String, modifiedAt: Date?) {
        self.text = text
        self.filename = filename
        self.modifiedAt = modifiedAt
    }
}

public struct ResolvedBookmarkResult: Sendable, Equatable {
    public let url: URL
    public let refreshedBookmark: String?

    public init(url: URL, refreshedBookmark: String?) {
        self.url = url
        self.refreshedBookmark = refreshedBookmark
    }
}

public enum CoordinatedPushOutcome: Sendable {
    case written(refreshedBookmark: String?, remoteModifiedAt: Date?)
    case remoteChanged(
        refreshedBookmark: String?,
        remoteURL: URL,
        securityScopeURL: URL,
        remoteText: String,
        filename: String,
        remoteModifiedAt: Date?
    )
}

public struct ScratchbufQuarantinedFileWarning: Sendable, Equatable {
    public let originalFilename: String
    public let quarantinedFilename: String
    public let reason: String

    public init(originalFilename: String, quarantinedFilename: String, reason: String) {
        self.originalFilename = originalFilename
        self.quarantinedFilename = quarantinedFilename
        self.reason = reason
    }
}

public struct ScratchbufBufferLoadResult: Sendable, Equatable {
    public let text: String
    public let warning: ScratchbufQuarantinedFileWarning?

    public init(text: String, warning: ScratchbufQuarantinedFileWarning? = nil) {
        self.text = text
        self.warning = warning
    }
}

public struct ScratchbufArchivesLoadResult: Sendable, Equatable {
    public let document: ScratchbufArchiveStoreDocument
    public let warning: ScratchbufQuarantinedFileWarning?

    public init(document: ScratchbufArchiveStoreDocument, warning: ScratchbufQuarantinedFileWarning? = nil) {
        self.document = document
        self.warning = warning
    }
}

// MARK: - Persistence & Attachment Errors

public enum ScratchbufIOError: LocalizedError, Sendable, Equatable {
    case exceedsSizeLimit(bytes: Int)
    case unreadableUTF8
    case bookmarkUnresolvable
    case attachmentExceedsSizeLimit(bytes: Int64)
    case invalidAttachmentFilename(String)
    case attachmentNotFound(String)
    case folderNotAccessible
    case corruptFileQuarantined(originalFilename: String, quarantinedFilename: String)

    public var errorDescription: String? {
        switch self {
        case .exceedsSizeLimit:
            "File exceeds the 1 MB scratch buffer limit."
        case .unreadableUTF8:
            "This file could not be read as UTF-8 plain text."
        case .bookmarkUnresolvable:
            "The linked file could not be accessed. Please re-link it in Settings."
        case .attachmentExceedsSizeLimit:
            "Attachment exceeds the 50 MB size limit."
        case .invalidAttachmentFilename:
            "Invalid attachment filename."
        case .attachmentNotFound(let name):
            "Attachment \"\(name)\" could not be found."
        case .folderNotAccessible:
            "The linked sync folder could not be accessed. Please re-link it in Settings."
        case .corruptFileQuarantined(let original, let quarantined):
            "Recovered from corrupt \(original) (saved as \(quarantined))."
        }
    }
}
