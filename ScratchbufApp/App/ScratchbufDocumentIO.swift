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
}

public struct ScratchbufOrphanAttachment: Identifiable, Sendable, Equatable {
    public let filename: String
    public let byteCount: Int64
    public let isInSyncFolder: Bool
    public var id: String { filename }

    public init(filename: String, byteCount: Int64, isInSyncFolder: Bool) {
        self.filename = filename
        self.byteCount = byteCount
        self.isInSyncFolder = isInSyncFolder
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
    case remoteChanged(
        refreshedBookmark: String?,
        remoteURL: URL,
        securityScopeURL: URL,
        remoteText: String,
        filename: String,
        remoteModifiedAt: Date?
    )
}

// MARK: - Atomic Local Persistence & Coordinated Two-Way File Sync

public enum ScratchbufIOError: LocalizedError, Sendable, Equatable {
    case exceedsSizeLimit(bytes: Int)
    case unreadableUTF8
    case bookmarkUnresolvable
    case attachmentExceedsSizeLimit(bytes: Int64)
    case invalidAttachmentFilename(String)
    case attachmentNotFound(String)
    case folderNotAccessible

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
        }
    }
}

public struct ScratchbufDocumentIO: Sendable {
    public static let maxAttachmentBytes: Int = 52_428_800

    public let baseDirectory: URL
    public let quickLookStagingDirectory: URL

    public init(baseDirectory: URL? = nil, quickLookStagingDirectory: URL? = nil) {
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

    // MARK: - Pure Attachment Filename Validation, Sanitization & Reference Extraction

    /// Strict single-component ASCII attachment filename check.
    /// Accepts non-empty names `<= 128` bytes containing only `[A-Za-z0-9._-]`,
    /// rejecting `/`, `\`, `..`, NUL, and leading `.`.
    public static func isValidAttachmentFilename(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128 else { return false }
        guard !name.hasPrefix("."), !name.contains("..") else { return false }
        for byte in name.utf8 {
            let isUpper = byte >= 65 && byte <= 90
            let isLower = byte >= 97 && byte <= 122
            let isDigit = byte >= 48 && byte <= 57
            let isAllowedPunct = byte == 46 || byte == 95 || byte == 45 // . _ -
            if !(isUpper || isLower || isDigit || isAllowedPunct) {
                return false
            }
        }
        return true
    }

    /// Generates a safe, space-free ASCII attachment filename and clean display label.
    /// - Unnamed photos/clipboard images (`suggestedName == nil` or blank):
    ///   `YYYY-MM-DD-HHmm-photo.<ext>` with display label `photo HH:mm`.
    /// - Named files:
    ///   `YYYY-MM-DD-<slug>.<ext>` with display label stripping `[ ] ( ) \r \n`.
    public static func sanitizeAttachmentFilename(
        suggestedName: String?,
        fileExtension: String,
        date: Date = Date()
    ) -> (filename: String, displayLabel: String) {
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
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
        let rawStem: String
        if !rawExt.isEmpty {
            rawStem = (rawComponent as NSString).deletingPathExtension
        } else {
            rawStem = rawComponent
        }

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

                // Ensure valid boundary before `attachments/` (allows start, whitespace, `(`, `[`, `:`, `<`, quotes, or `./`).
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

                // Reject nested paths like `attachments/sub/file.png`.
                if nameEnd < count && bytes[nameEnd] == 47 /* / */ {
                    i = nameEnd + 1
                    continue
                }

                // Strip trailing sentence punctuation `.` if present.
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

    private static func isValidAttachmentByte(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122)
            || (byte >= 48 && byte <= 57)
            || byte == 46 || byte == 95 || byte == 45
    }

    private static func isAttachmentPrefixBoundary(_ byte: UInt8) -> Bool {
        switch byte {
        case 9, 10, 13, 32, // \t \n \r space
             34, 39,        // " '
             40,            // (
             58,            // :
             60,            // <
             91:            // [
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
            let isUpper = v >= 65 && v <= 90
            let isLower = v >= 97 && v <= 122
            let isDigit = v >= 48 && v <= 57
            if isUpper || isLower || isDigit || v == 95 /* _ */ {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
                lastWasDot = false
            } else if v == 46 /* . */ {
                if !lastWasDot && !result.isEmpty {
                    result.append(".")
                    lastWasDot = true
                    lastWasDash = false
                }
            } else {
                if !lastWasDash && !result.isEmpty {
                    result.append("-")
                    lastWasDash = true
                    lastWasDot = false
                }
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
            let maxStemBytes = max(1, 128 - suffix.utf8.count - dotExt.utf8.count)
            let clippedStem = String(stem.prefix(maxStemBytes))
                .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
            let base = clippedStem.isEmpty ? "file" : clippedStem
            let candidate = "\(base)\(suffix)\(dotExt)"
            if isValidAttachmentFilename(candidate), !exists(candidate) {
                return candidate
            }
        }

        let shortID = String(UUID().uuidString.lowercased().prefix(8))
        let maxStemBytes = max(1, 128 - 1 - shortID.utf8.count - dotExt.utf8.count)
        let base = String(stem.prefix(maxStemBytes)).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        return "\(base.isEmpty ? "file" : base)-\(shortID)\(dotExt)"
    }

    private static func isContained(_ childURL: URL, inside parentDirectory: URL) -> Bool {
        childURL.standardizedFileURL.deletingLastPathComponent() == parentDirectory.standardizedFileURL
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

    // MARK: - Synchronous Coordinated Primitives (Call Off MainActor)

    /// Read any UTF-8 plain-text file (`.txt`, `.md`, `.org`, source) with 1 MiB safety bound.
    /// Pass `securityScopeURL` when reading a child file inside a security-scoped folder bookmark.
    public func readExternalPlainText(from url: URL, securityScopeURL: URL? = nil) throws -> ExternalTextReadResult {
        let scopeURL = securityScopeURL ?? url
        return try Self.withSecurityScopedAccess(to: scopeURL) {
            try readCoordinatedPlainText(at: url)
        }
    }

    private func readCoordinatedPlainText(at url: URL) throws -> ExternalTextReadResult {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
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
    public func writeExternalPlainText(_ text: String, to url: URL, securityScopeURL: URL? = nil) throws -> Date? {
        let byteLen = text.utf8.count
        guard byteLen <= ScratchbufBranding.maxBufferBytes else {
            throw ScratchbufIOError.exceedsSizeLimit(bytes: byteLen)
        }
        let data = Data(text.utf8)
        let scopeURL = securityScopeURL ?? url
        return try Self.withSecurityScopedAccess(to: scopeURL) {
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
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        var refreshed: String?
        if stale, let fresh = try? makeBookmark(for: url) {
            refreshed = fresh
        }
        return ResolvedBookmarkResult(url: url, refreshedBookmark: refreshed)
    }

    /// Creates a bookmark for `folderURL`, checks for an existing `scratch.md` / `scratch.org` / `scratch.txt`
    /// (preferring `preferredFormat` when creating a new file), and reads any existing text.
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
            let fm = FileManager.default

            for candidate in candidates {
                let candidateURL = folderURL.appendingPathComponent(candidate)
                let evictedURL = folderURL.appendingPathComponent(".\(candidate).icloud")
                if fm.fileExists(atPath: candidateURL.path) || fm.fileExists(atPath: evictedURL.path) {
                    let read = try readCoordinatedPlainText(at: candidateURL)
                    return FolderProbeResult(
                        bookmarkBase64: bookmarkBase64,
                        folderName: folderURL.lastPathComponent,
                        bufferFilename: candidate,
                        existingText: read.text,
                        modifiedAt: read.modifiedAt
                    )
                }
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

    /// Atomically verifies under a single `NSFileCoordinator` lock that the remote file has not
    /// changed since `expectedBaseSHA256` before writing local edits; returns `.remoteChanged`
    /// if a concurrent Mac/iPad edit occurred so the caller can conflict-archive without clobbering.
    /// Supports both single-file bookmarks (`.file`) and folder bookmarks (`.folder`).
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
        let targetURL: URL
        if targetKind == .folder {
            let filename = Self.normalizedFolderBufferFilename(folderBufferFilename)
            targetURL = rootURL.appendingPathComponent(filename)
        } else {
            targetURL = rootURL
        }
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

            var coordError: NSError?
            var outcomeResult: Result<CoordinatedPushOutcome, Error> = .failure(ScratchbufIOError.bookmarkUnresolvable)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(
                readingItemAt: targetURL,
                options: [],
                writingItemAt: targetURL,
                options: .forReplacing,
                error: &coordError
            ) { readURL, writeURL in
                do {
                    if fm.fileExists(atPath: readURL.path) {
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
                                    remoteURL: targetURL,
                                    securityScopeURL: rootURL,
                                    remoteText: remoteText,
                                    filename: targetURL.lastPathComponent,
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
    }

    // MARK: - Async Off-MainActor Coordinated Helpers (Never Block UI on Evicted .icloud Files)

    public func readExternalPlainTextAsync(
        from url: URL,
        securityScopeURL: URL? = nil
    ) async throws -> ExternalTextReadResult {
        try await Task.detached(priority: .utility) {
            try self.readExternalPlainText(from: url, securityScopeURL: securityScopeURL)
        }.value
    }

    @discardableResult
    public func writeExternalPlainTextAsync(
        _ text: String,
        to url: URL,
        securityScopeURL: URL? = nil
    ) async throws -> Date? {
        try await Task.detached(priority: .utility) {
            try self.writeExternalPlainText(text, to: url, securityScopeURL: securityScopeURL)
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

    public func makeFolderBookmarkAndProbeAsync(
        folderURL: URL,
        preferredFormat: ScratchbufFormatMode
    ) async throws -> FolderProbeResult {
        try await Task.detached(priority: .utility) {
            try self.makeFolderBookmarkAndProbe(folderURL: folderURL, preferredFormat: preferredFormat)
        }.value
    }

    public func resolveBookmarkAndReadAsync(
        base64: String,
        targetKind: ScratchbufSyncTargetKind = .file,
        folderBufferFilename: String? = nil
    ) async throws -> (resolved: ResolvedBookmarkResult, read: ExternalTextReadResult) {
        try await Task.detached(priority: .utility) {
            let resolved = try self.resolveBookmark(base64: base64)
            if targetKind == .folder {
                let filename = Self.normalizedFolderBufferFilename(folderBufferFilename)
                let read = try Self.withSecurityScopedAccess(to: resolved.url) { () throws -> ExternalTextReadResult in
                    let fileURL = resolved.url.appendingPathComponent(filename)
                    let evictedURL = resolved.url.appendingPathComponent(".\(filename).icloud")
                    let fm = FileManager.default
                    if fm.fileExists(atPath: fileURL.path) || fm.fileExists(atPath: evictedURL.path) {
                        return try self.readCoordinatedPlainText(at: fileURL)
                    }
                    return ExternalTextReadResult(text: "", filename: filename, modifiedAt: nil)
                }
                return (resolved: resolved, read: read)
            } else {
                let read = try self.readExternalPlainText(from: resolved.url)
                return (resolved: resolved, read: read)
            }
        }.value
    }

    public func pushIfRemoteUnchangedAsync(
        text: String,
        localSHA256: String,
        expectedBaseSHA256: String?,
        bookmarkBase64: String,
        targetKind: ScratchbufSyncTargetKind = .file,
        folderBufferFilename: String? = nil
    ) async throws -> CoordinatedPushOutcome {
        try await Task.detached(priority: .utility) {
            try self.pushIfRemoteUnchanged(
                text: text,
                localSHA256: localSHA256,
                expectedBaseSHA256: expectedBaseSHA256,
                bookmarkBase64: bookmarkBase64,
                targetKind: targetKind,
                folderBufferFilename: folderBufferFilename
            )
        }.value
    }

    // MARK: - Off-MainActor Attachment I/O (Local-First + Optional Folder Sync)

    public func saveAttachmentAsync(
        sourceFileURL: URL,
        suggestedName: String?,
        preferredExtension: String?,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) async throws -> (filename: String, displayLabel: String, byteCount: Int64) {
        try await Task.detached(priority: .utility) {
            try self.saveAttachmentSync(
                sourceFileURL: sourceFileURL,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync
            )
        }.value
    }

    public func saveAttachmentDataAsync(
        data: Data,
        suggestedName: String?,
        preferredExtension: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) async throws -> (filename: String, displayLabel: String, byteCount: Int64) {
        try await Task.detached(priority: .utility) {
            try self.saveAttachmentDataSync(
                data: data,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync
            )
        }.value
    }

    public func stageAttachmentForPreviewAsync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) async throws -> URL {
        guard Self.isValidAttachmentFilename(filename) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        return try await Task.detached(priority: .utility) {
            try self.stageAttachmentForPreviewSync(
                filename: filename,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync
            )
        }.value
    }

    public func clearQuickLookStagingCache() {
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

    public func deleteAttachmentAsync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) async throws {
        guard Self.isValidAttachmentFilename(filename) else {
            throw ScratchbufIOError.invalidAttachmentFilename(filename)
        }
        try await Task.detached(priority: .utility) {
            try self.deleteAttachmentSync(
                filename: filename,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync
            )
        }.value
    }

    public func migrateLocalAttachmentsToFolderAsync(folderBookmarkBase64: String) async -> Int {
        await Task.detached(priority: .utility) {
            self.migrateLocalAttachmentsToFolderSync(folderBookmarkBase64: folderBookmarkBase64)
        }.value
    }

    public func preserveFolderAttachmentsLocallyAsync(
        filenames: Set<String>,
        folderBookmarkBase64: String
    ) async -> Int {
        await Task.detached(priority: .utility) {
            self.preserveFolderAttachmentsLocallySync(
                filenames: filenames,
                folderBookmarkBase64: folderBookmarkBase64
            )
        }.value
    }

    public func scanOrphanAttachmentsAsync(
        referenced: Set<String>,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) async -> [ScratchbufOrphanAttachment] {
        await Task.detached(priority: .utility) {
            self.scanOrphanAttachmentsSync(
                referenced: referenced,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync
            )
        }.value
    }

    public func deleteOrphanAttachmentsAsync(
        _ orphans: [ScratchbufOrphanAttachment],
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) async -> Int {
        await Task.detached(priority: .utility) {
            self.deleteOrphanAttachmentsSync(
                orphans,
                folderBookmarkBase64: folderBookmarkBase64,
                isFolderSync: isFolderSync
            )
        }.value
    }

    // MARK: - Private Synchronous Attachment Primitives (Always Invoked Off MainActor)

    private func saveAttachmentSync(
        sourceFileURL: URL,
        suggestedName: String?,
        preferredExtension: String?,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) throws -> (filename: String, displayLabel: String, byteCount: Int64) {
        let fm = FileManager.default
        let tempCopyURL = fm.temporaryDirectory
            .appendingPathComponent("scratchbuf-attach-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempCopyURL) }

        // Step 1: Read/copy source under its own security scope & coordinator (never nest coordinators).
        let byteCount: Int64 = try Self.withSecurityScopedAccess(to: sourceFileURL) {
            try? fm.startDownloadingUbiquitousItem(at: sourceFileURL)
            var coordError: NSError?
            var copyResult: Result<Int64, Error> = .failure(ScratchbufIOError.attachmentNotFound(sourceFileURL.lastPathComponent))
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: sourceFileURL, options: [], error: &coordError) { readURL in
                do {
                    let vals = try? readURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                    if vals?.isDirectory == true {
                        copyResult = .failure(ScratchbufIOError.invalidAttachmentFilename(readURL.lastPathComponent))
                        return
                    }
                    if let size = vals?.fileSize, size > Self.maxAttachmentBytes {
                        copyResult = .failure(ScratchbufIOError.attachmentExceedsSizeLimit(bytes: Int64(size)))
                        return
                    }
                    try fm.copyItem(at: readURL, to: tempCopyURL)
                    let copiedVals = try? tempCopyURL.resourceValues(forKeys: [.fileSizeKey])
                    let copiedBytes = Int64(copiedVals?.fileSize ?? 0)
                    if copiedBytes > Int64(Self.maxAttachmentBytes) {
                        copyResult = .failure(ScratchbufIOError.attachmentExceedsSizeLimit(bytes: copiedBytes))
                        return
                    }
                    copyResult = .success(copiedBytes)
                } catch {
                    copyResult = .failure(error)
                }
            }
            if let err = coordError { throw err }
            return try copyResult.get()
        }

        let effectiveExt: String
        if let pref = preferredExtension?.trimmingCharacters(in: .whitespacesAndNewlines), !pref.isEmpty {
            effectiveExt = pref
        } else {
            effectiveExt = sourceFileURL.pathExtension
        }
        let (desiredFilename, displayLabel) = Self.sanitizeAttachmentFilename(
            suggestedName: suggestedName,
            fileExtension: effectiveExt
        )

        // Step 2: Persist atomically into folder sync `attachments/` or local `<AppSupport>/scratchbuf/attachments/`.
        let finalFilename = try writeStagedTempFileToAttachmentStore(
            tempFileURL: tempCopyURL,
            desiredFilename: desiredFilename,
            folderBookmarkBase64: folderBookmarkBase64,
            isFolderSync: isFolderSync
        )
        return (filename: finalFilename, displayLabel: displayLabel, byteCount: byteCount)
    }

    private func saveAttachmentDataSync(
        data: Data,
        suggestedName: String?,
        preferredExtension: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) throws -> (filename: String, displayLabel: String, byteCount: Int64) {
        let byteCount = Int64(data.count)
        guard byteCount <= Int64(Self.maxAttachmentBytes) else {
            throw ScratchbufIOError.attachmentExceedsSizeLimit(bytes: byteCount)
        }
        let (desiredFilename, displayLabel) = Self.sanitizeAttachmentFilename(
            suggestedName: suggestedName,
            fileExtension: preferredExtension
        )

        let fm = FileManager.default
        let tempCopyURL = fm.temporaryDirectory
            .appendingPathComponent("scratchbuf-attach-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempCopyURL) }
        try data.write(to: tempCopyURL, options: .atomic)

        let finalFilename = try writeStagedTempFileToAttachmentStore(
            tempFileURL: tempCopyURL,
            desiredFilename: desiredFilename,
            folderBookmarkBase64: folderBookmarkBase64,
            isFolderSync: isFolderSync
        )
        return (filename: finalFilename, displayLabel: displayLabel, byteCount: byteCount)
    }

    private func writeStagedTempFileToAttachmentStore(
        tempFileURL: URL,
        desiredFilename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) throws -> String {
        let fm = FileManager.default

        if isFolderSync, let bookmark = folderBookmarkBase64 {
            let resolved = try resolveBookmark(base64: bookmark)
            let folderURL = resolved.url
            return try Self.withSecurityScopedAccess(to: folderURL) {
                let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
                try fm.createDirectory(at: remoteDir, withIntermediateDirectories: true)
                let finalName = Self.resolveUniqueAttachmentFilename(desired: desiredFilename) { candidate in
                    let candidateURL = remoteDir.appendingPathComponent(candidate)
                    let evictedURL = remoteDir.appendingPathComponent(".\(candidate).icloud")
                    return fm.fileExists(atPath: candidateURL.path) || fm.fileExists(atPath: evictedURL.path)
                }
                let destURL = remoteDir.appendingPathComponent(finalName)
                guard Self.isContained(destURL, inside: remoteDir) else {
                    throw ScratchbufIOError.invalidAttachmentFilename(finalName)
                }
                try coordinatedAtomicCopy(from: tempFileURL, to: destURL)
                return finalName
            }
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
        return finalName
    }

    private func stageAttachmentForPreviewSync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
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

        // 1. If folder sync is active, prefer `<folder>/attachments/<filename>` (downloads evicted `.icloud` transparently).
        if isFolderSync, let bookmark = folderBookmarkBase64, let resolved = try? resolveBookmark(base64: bookmark) {
            let folderURL = resolved.url
            let stagedFromFolder: Bool = try Self.withSecurityScopedAccess(to: folderURL) {
                let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
                let remoteURL = remoteDir.appendingPathComponent(filename)
                let evictedURL = remoteDir.appendingPathComponent(".\(filename).icloud")
                guard Self.isContained(remoteURL, inside: remoteDir) else {
                    throw ScratchbufIOError.invalidAttachmentFilename(filename)
                }
                guard fm.fileExists(atPath: remoteURL.path) || fm.fileExists(atPath: evictedURL.path) else {
                    return false
                }
                try? fm.startDownloadingUbiquitousItem(at: remoteURL)
                var coordError: NSError?
                var copyResult: Result<Void, Error> = .failure(ScratchbufIOError.attachmentNotFound(filename))
                let coordinator = NSFileCoordinator(filePresenter: nil)
                coordinator.coordinate(readingItemAt: remoteURL, options: [], error: &coordError) { readURL in
                    do {
                        try self.atomicCopyLocal(from: readURL, to: stagedURL)
                        copyResult = .success(())
                    } catch {
                        copyResult = .failure(error)
                    }
                }
                if let err = coordError { throw err }
                try copyResult.get()
                return true
            }
            if stagedFromFolder {
                return stagedURL
            }
        }

        // 2. Local fallback (`<AppSupport>/scratchbuf/attachments/<filename>`).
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

    private func deleteAttachmentSync(
        filename: String,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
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
            let resolved = try resolveBookmark(base64: bookmark)
            let folderURL = resolved.url
            try Self.withSecurityScopedAccess(to: folderURL) {
                let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
                let remoteURL = remoteDir.appendingPathComponent(filename)
                let evictedURL = remoteDir.appendingPathComponent(".\(filename).icloud")
                guard Self.isContained(remoteURL, inside: remoteDir) else {
                    throw ScratchbufIOError.invalidAttachmentFilename(filename)
                }
                guard fm.fileExists(atPath: remoteURL.path) || fm.fileExists(atPath: evictedURL.path) else {
                    return
                }
                var coordError: NSError?
                var deleteError: Error?
                let coordinator = NSFileCoordinator(filePresenter: nil)
                coordinator.coordinate(writingItemAt: remoteURL, options: .forDeleting, error: &coordError) { deleteURL in
                    do {
                        if fm.fileExists(atPath: deleteURL.path) {
                            try fm.removeItem(at: deleteURL)
                        } else if fm.fileExists(atPath: evictedURL.path) {
                            try fm.removeItem(at: evictedURL)
                        }
                    } catch {
                        deleteError = error
                    }
                }
                if let err = coordError { throw err }
                if let err = deleteError { throw err }
            }
        }
    }

    private func migrateLocalAttachmentsToFolderSync(folderBookmarkBase64: String) -> Int {
        let fm = FileManager.default
        guard let localItems = try? fm.contentsOfDirectory(
            at: attachmentsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ), !localItems.isEmpty else {
            return 0
        }
        guard let resolved = try? resolveBookmark(base64: folderBookmarkBase64) else {
            return 0
        }
        let folderURL = resolved.url
        return Self.withSecurityScopedAccess(to: folderURL) {
            let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
            do {
                try fm.createDirectory(at: remoteDir, withIntermediateDirectories: true)
            } catch {
                return 0
            }

            var migrated = 0
            for localURL in localItems {
                let name = localURL.lastPathComponent
                guard Self.isValidAttachmentFilename(name) else { continue }
                let vals = try? localURL.resourceValues(forKeys: [.isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }

                let destURL = remoteDir.appendingPathComponent(name)
                let evictedURL = remoteDir.appendingPathComponent(".\(name).icloud")
                guard Self.isContained(destURL, inside: remoteDir) else { continue }
                // Never overwrite existing remote files.
                if fm.fileExists(atPath: destURL.path) || fm.fileExists(atPath: evictedURL.path) {
                    continue
                }
                if (try? coordinatedAtomicCopy(from: localURL, to: destURL)) != nil {
                    migrated += 1
                }
            }
            return migrated
        }
    }

    private func preserveFolderAttachmentsLocallySync(
        filenames: Set<String>,
        folderBookmarkBase64: String
    ) -> Int {
        let validNames = filenames.filter { Self.isValidAttachmentFilename($0) }
        guard !validNames.isEmpty else { return 0 }
        guard let resolved = try? resolveBookmark(base64: folderBookmarkBase64) else {
            return 0
        }
        let fm = FileManager.default
        let folderURL = resolved.url
        return Self.withSecurityScopedAccess(to: folderURL) {
            let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
            var preserved = 0
            for name in validNames {
                let localURL = attachmentsDirectory.appendingPathComponent(name)
                guard Self.isContained(localURL, inside: attachmentsDirectory) else { continue }
                if fm.fileExists(atPath: localURL.path) { continue }

                let remoteURL = remoteDir.appendingPathComponent(name)
                let evictedURL = remoteDir.appendingPathComponent(".\(name).icloud")
                guard Self.isContained(remoteURL, inside: remoteDir) else { continue }
                guard fm.fileExists(atPath: remoteURL.path) || fm.fileExists(atPath: evictedURL.path) else {
                    continue
                }
                try? fm.startDownloadingUbiquitousItem(at: remoteURL)

                var coordError: NSError?
                var copied = false
                let coordinator = NSFileCoordinator(filePresenter: nil)
                coordinator.coordinate(readingItemAt: remoteURL, options: [], error: &coordError) { readURL in
                    do {
                        try fm.createDirectory(at: self.attachmentsDirectory, withIntermediateDirectories: true)
                        try self.atomicCopyLocal(from: readURL, to: localURL)
                        copied = true
                    } catch {
                        copied = false
                    }
                }
                if coordError == nil && copied {
                    preserved += 1
                }
            }
            return preserved
        }
    }

    private func scanOrphanAttachmentsSync(
        referenced: Set<String>,
        folderBookmarkBase64: String?,
        isFolderSync: Bool
    ) -> [ScratchbufOrphanAttachment] {
        let fm = FileManager.default
        var byFilename: [String: ScratchbufOrphanAttachment] = [:]

        if let localItems = try? fm.contentsOfDirectory(
            at: attachmentsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) {
            for url in localItems {
                let name = url.lastPathComponent
                guard Self.isValidAttachmentFilename(name), !referenced.contains(name) else { continue }
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard vals?.isRegularFile == true else { continue }
                let size = Int64(vals?.fileSize ?? 0)
                byFilename[name] = ScratchbufOrphanAttachment(
                    filename: name,
                    byteCount: size,
                    isInSyncFolder: false
                )
            }
        }

        if isFolderSync, let bookmark = folderBookmarkBase64, let resolved = try? resolveBookmark(base64: bookmark) {
            let folderURL = resolved.url
            Self.withSecurityScopedAccess(to: folderURL) {
                let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
                guard let remoteItems = try? fm.contentsOfDirectory(
                    at: remoteDir,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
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
                    let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard vals?.isRegularFile != false else { continue }
                    let size = Int64(vals?.fileSize ?? 0)
                    let existingSize = byFilename[resolvedName]?.byteCount ?? 0
                    byFilename[resolvedName] = ScratchbufOrphanAttachment(
                        filename: resolvedName,
                        byteCount: max(size, existingSize),
                        isInSyncFolder: true
                    )
                }
            }
        }

        return byFilename.values.sorted { $0.filename < $1.filename }
    }

    private func deleteOrphanAttachmentsSync(
        _ orphans: [ScratchbufOrphanAttachment],
        folderBookmarkBase64: String?,
        isFolderSync: Bool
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

        if isFolderSync, let bookmark = folderBookmarkBase64, let resolved = try? resolveBookmark(base64: bookmark) {
            let folderURL = resolved.url
            Self.withSecurityScopedAccess(to: folderURL) {
                let remoteDir = folderURL.appendingPathComponent("attachments", isDirectory: true)
                let coordinator = NSFileCoordinator(filePresenter: nil)
                for orphan in orphans {
                    let name = orphan.filename
                    guard Self.isValidAttachmentFilename(name) else { continue }
                    let remoteURL = remoteDir.appendingPathComponent(name)
                    let evictedURL = remoteDir.appendingPathComponent(".\(name).icloud")
                    guard Self.isContained(remoteURL, inside: remoteDir) else { continue }
                    guard fm.fileExists(atPath: remoteURL.path) || fm.fileExists(atPath: evictedURL.path) else {
                        continue
                    }
                    var coordError: NSError?
                    var removed = false
                    coordinator.coordinate(writingItemAt: remoteURL, options: .forDeleting, error: &coordError) { deleteURL in
                        if fm.fileExists(atPath: deleteURL.path) {
                            removed = (try? fm.removeItem(at: deleteURL)) != nil
                        } else if fm.fileExists(atPath: evictedURL.path) {
                            removed = (try? fm.removeItem(at: evictedURL)) != nil
                        }
                    }
                    if coordError == nil && removed {
                        deletedFilenames.insert(name)
                    }
                }
            }
        }

        return deletedFilenames.count
    }

    private func atomicCopyLocal(from sourceURL: URL, to destURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tempDest = parentDir.appendingPathComponent(".tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempDest) }
        try fm.copyItem(at: sourceURL, to: tempDest)
        if fm.fileExists(atPath: destURL.path) {
            _ = try fm.replaceItemAt(destURL, withItemAt: tempDest)
        } else {
            try fm.moveItem(at: tempDest, to: destURL)
        }
    }

    private func coordinatedAtomicCopy(from sourceURL: URL, to destURL: URL) throws {
        let fm = FileManager.default
        var coordError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: destURL, options: .forReplacing, error: &coordError) { writeURL in
            do {
                if fm.fileExists(atPath: writeURL.path) {
                    let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
                    try data.write(to: writeURL, options: .atomic)
                } else {
                    try fm.copyItem(at: sourceURL, to: writeURL)
                }
            } catch {
                writeError = error
            }
        }
        if let err = coordError { throw err }
        if let err = writeError { throw err }
    }
}
