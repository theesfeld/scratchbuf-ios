// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CryptoKit
import Foundation
import Security
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Branding & Identifiers

public enum ScratchbufBranding: Sendable {
    public static let appDisplayName = "*scratch*"
    public static let repoName = "scratchbuf"
    public static let copyrightNotice = "Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>"
    public static let licenseName = "MITNC-1.0 (MIT + No Claude)"
    public static let licenseSPDX = "LicenseRef-MITNC-1.0"
    public static let mitncLicenseURLString = "https://github.com/the-shop/mitnc/blob/main/LICENSE"
    public static let mitncRepoURLString = "https://github.com/the-shop/mitnc"
    public static let githubRepoURLString = "https://github.com/theesfeld/scratchbuf-ios"
    public static let githubIssuesURLString = "https://github.com/theesfeld/scratchbuf-ios/issues"
    public static let privacyPolicyURLString = "https://github.com/theesfeld/scratchbuf-ios/blob/main/PRIVACY.md"
    public static let sharedKeychainSuffix = "com.theesfeld.scratchbuf.shared"
    public static let keychainService = "com.theesfeld.scratchbuf.ipc"
    public static let snapshotAccount = "shared_snapshot"
    public static let pendingAppendsAccount = "pending_appends"
    public static let urlScheme = "scratchbuf"
    public static let handoffActivityType = "com.theesfeld.scratchbuf.buffer"
    public static let maxPendingAppends = 64
    public static let maxBufferBytes = 1_048_576
    public static let maxArchives = 50
    public static let offlineFXDate = "2026-12-19"
}

// MARK: - Canonical Timestamp & Digest Utilities

public enum ScratchbufCodec: Sendable {
    /// Format `date` as strict RFC 3339 UTC with fractional milliseconds (`Z` suffix).
    public static func rfc3339UTC(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func parseRFC3339(_ value: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: value) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    /// Lowercase 64-char hex SHA-256 over canonical UTF-8 bytes.
    public static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Truncate string cleanly on a UTF-8 scalar boundary.
    public static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        let data = Data(text.utf8)
        guard data.count > maxBytes else { return text }
        var end = maxBytes
        while end > 0 && (data[end] & 0xC0) == 0x80 {
            end -= 1
        }
        return String(decoding: data.prefix(end), as: UTF8.self)
    }

    public static func makeSortedEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

// MARK: - Shared Theme IDs (Used Across App, Widgets, Share Sheet & Live Activity)

public enum ScratchbufThemeID: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "system"
    case tokyoNight = "tokyo_night"
    case daylight = "daylight"
    case catppuccin = "catppuccin"
    case gruvbox = "gruvbox"
    case nord = "nord"
    case dracula = "dracula"
    case solarizedDark = "solarized_dark"
    case solarizedLight = "solarized_light"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .tokyoNight: "Tokyo Night"
        case .daylight: "Daylight Paper"
        case .catppuccin: "Catppuccin"
        case .gruvbox: "Gruvbox"
        case .nord: "Nord"
        case .dracula: "Dracula"
        case .solarizedDark: "Solarized Dark"
        case .solarizedLight: "Solarized Light"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "system"
        self = ScratchbufThemeID(rawValue: raw) ?? .auto
    }
}

// MARK: - Shared Keychain IPC DTOs (JSONphile + Metadataphile Compliant)

public struct ScratchbufKeychainSnapshot: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let snapshotID: String
    public let updatedAt: String
    public let bufferSHA256: String
    public let bufferRevision: Int64
    public let topLines: [String]
    public let pinnedLine: String?
    public let pinnedLineIndex: Int?
    public let pinnedAt: String?
    public let themeID: ScratchbufThemeID
    public let oledBlack: Bool
    public let totalLines: Int
    public let totalWords: Int
    public let totalChars: Int
    public let isTruncated: Bool
    public let markdownEnabled: Bool
    public let orgModeEnabled: Bool
    public let lastDrainedAppendIDs: [String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case snapshotID = "snapshot_id"
        case updatedAt = "updated_at"
        case bufferSHA256 = "buffer_sha256"
        case bufferRevision = "buffer_revision"
        case topLines = "top_lines"
        case pinnedLine = "pinned_line"
        case pinnedLineIndex = "pinned_line_index"
        case pinnedAt = "pinned_at"
        case themeID = "theme_id"
        case oledBlack = "oled_black"
        case totalLines = "total_lines"
        case totalWords = "total_words"
        case totalChars = "total_chars"
        case isTruncated = "is_truncated"
        case markdownEnabled = "markdown_enabled"
        case orgModeEnabled = "org_mode_enabled"
        case lastDrainedAppendIDs = "last_drained_append_ids"
    }

    public init(
        schemaVersion: Int = 1,
        snapshotID: String = UUID().uuidString.lowercased(),
        updatedAt: String = ScratchbufCodec.rfc3339UTC(),
        bufferSHA256: String,
        bufferRevision: Int64,
        topLines: [String],
        pinnedLine: String? = nil,
        pinnedLineIndex: Int? = nil,
        pinnedAt: String? = nil,
        themeID: ScratchbufThemeID = .auto,
        oledBlack: Bool = false,
        totalLines: Int,
        totalWords: Int,
        totalChars: Int,
        isTruncated: Bool = false,
        markdownEnabled: Bool = true,
        orgModeEnabled: Bool = false,
        lastDrainedAppendIDs: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.snapshotID = snapshotID
        self.updatedAt = updatedAt
        self.bufferSHA256 = bufferSHA256
        self.bufferRevision = bufferRevision
        self.topLines = Array(topLines.prefix(24)).map { ScratchbufCodec.truncateUTF8($0, maxBytes: 256) }
        let cleanedPin = pinnedLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pin = cleanedPin, !pin.isEmpty {
            self.pinnedLine = ScratchbufCodec.truncateUTF8(pin, maxBytes: 512)
            self.pinnedLineIndex = pinnedLineIndex
            self.pinnedAt = pinnedAt ?? updatedAt
        } else {
            self.pinnedLine = nil
            self.pinnedLineIndex = nil
            self.pinnedAt = nil
        }
        self.themeID = themeID
        self.oledBlack = oledBlack
        self.totalLines = max(0, totalLines)
        self.totalWords = max(0, totalWords)
        self.totalChars = max(0, totalChars)
        self.isTruncated = isTruncated
        self.markdownEnabled = markdownEnabled
        self.orgModeEnabled = orgModeEnabled
        self.lastDrainedAppendIDs = Array(lastDrainedAppendIDs.suffix(ScratchbufBranding.maxPendingAppends))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(snapshotID, forKey: .snapshotID)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(bufferSHA256, forKey: .bufferSHA256)
        try c.encode(bufferRevision, forKey: .bufferRevision)
        try c.encode(topLines, forKey: .topLines)
        try c.encode(pinnedLine, forKey: .pinnedLine)
        try c.encode(pinnedLineIndex, forKey: .pinnedLineIndex)
        try c.encode(pinnedAt, forKey: .pinnedAt)
        try c.encode(themeID, forKey: .themeID)
        try c.encode(oledBlack, forKey: .oledBlack)
        try c.encode(totalLines, forKey: .totalLines)
        try c.encode(totalWords, forKey: .totalWords)
        try c.encode(totalChars, forKey: .totalChars)
        try c.encode(isTruncated, forKey: .isTruncated)
        try c.encode(markdownEnabled, forKey: .markdownEnabled)
        try c.encode(orgModeEnabled, forKey: .orgModeEnabled)
        try c.encode(lastDrainedAppendIDs, forKey: .lastDrainedAppendIDs)
    }
}

public enum PendingAppendSource: String, Codable, Sendable {
    case shareExtension = "share_extension"
    case siriIntent = "siri_intent"
    case urlScheme = "url_scheme"
    case widgetAction = "widget_action"
    case unknown = "unknown"

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "unknown"
        self = PendingAppendSource(rawValue: raw) ?? .unknown
    }
}

public enum PendingAppendContentKind: String, Codable, Sendable {
    case plainText = "plain_text"
    case url = "url"
    case urlWithText = "url_with_text"

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "plain_text"
        self = PendingAppendContentKind(rawValue: raw) ?? .plainText
    }
}

public struct PendingAppendItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let schemaVersion: Int
    public let createdAt: String
    public let sourceTarget: PendingAppendSource
    public let sourceBundleID: String
    public let sourceAppVersion: String
    public let contentKind: PendingAppendContentKind
    public let text: String
    public let textSHA256: String
    public let byteCount: Int
    public let sourceURL: String?
    public let sourceTitle: String?
    public let sourceUTI: String?
    public let truncated: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion = "schema_version"
        case createdAt = "created_at"
        case sourceTarget = "source_target"
        case sourceBundleID = "source_bundle_id"
        case sourceAppVersion = "source_app_version"
        case contentKind = "content_kind"
        case text
        case textSHA256 = "text_sha256"
        case byteCount = "byte_count"
        case sourceURL = "source_url"
        case sourceTitle = "source_title"
        case sourceUTI = "source_uti"
        case truncated
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        createdAt: String = ScratchbufCodec.rfc3339UTC(),
        sourceTarget: PendingAppendSource,
        sourceBundleID: String = Bundle.main.bundleIdentifier ?? "com.theesfeld.scratchbuf",
        sourceAppVersion: String = Self.currentVersionLabel(),
        contentKind: PendingAppendContentKind = .plainText,
        text: String,
        sourceURL: String? = nil,
        sourceTitle: String? = nil,
        sourceUTI: String? = nil
    ) {
        let rawBytes = Data(text.utf8).count
        let clamped = ScratchbufCodec.truncateUTF8(text, maxBytes: 8_192)
        self.id = id
        self.schemaVersion = 1
        self.createdAt = createdAt
        self.sourceTarget = sourceTarget
        self.sourceBundleID = sourceBundleID
        self.sourceAppVersion = sourceAppVersion
        self.contentKind = contentKind
        self.text = clamped
        self.textSHA256 = ScratchbufCodec.sha256Hex(clamped)
        self.byteCount = Data(clamped.utf8).count
        let trimmedURL = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceURL = (trimmedURL?.isEmpty == false) ? ScratchbufCodec.truncateUTF8(trimmedURL!, maxBytes: 2_048) : nil
        let trimmedTitle = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceTitle = (trimmedTitle?.isEmpty == false) ? ScratchbufCodec.truncateUTF8(trimmedTitle!, maxBytes: 256) : nil
        let trimmedUTI = sourceUTI?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceUTI = (trimmedUTI?.isEmpty == false) ? trimmedUTI : nil
        self.truncated = rawBytes > 8_192
    }

    public static func currentVersionLabel() -> String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(ver) (\(build))"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(sourceTarget, forKey: .sourceTarget)
        try c.encode(sourceBundleID, forKey: .sourceBundleID)
        try c.encode(sourceAppVersion, forKey: .sourceAppVersion)
        try c.encode(contentKind, forKey: .contentKind)
        try c.encode(text, forKey: .text)
        try c.encode(textSHA256, forKey: .textSHA256)
        try c.encode(byteCount, forKey: .byteCount)
        try c.encode(sourceURL, forKey: .sourceURL)
        try c.encode(sourceTitle, forKey: .sourceTitle)
        try c.encode(sourceUTI, forKey: .sourceUTI)
        try c.encode(truncated, forKey: .truncated)
    }
}

public struct ScratchbufPendingAppendsEnvelope: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: String
    public var droppedCount: Int
    public var items: [PendingAppendItem]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case droppedCount = "dropped_count"
        case items
    }

    public init(
        schemaVersion: Int = 1,
        updatedAt: String = ScratchbufCodec.rfc3339UTC(),
        droppedCount: Int = 0,
        items: [PendingAppendItem] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.droppedCount = max(0, droppedCount)
        self.items = items
    }
}

// MARK: - Shared Keychain Group IPC Store

public enum ScratchbufKeychainStore: Sendable {
    private static var accessGroup: String? {
        guard let prefix = Bundle.main.infoDictionary?["AppIdentifierPrefix"] as? String,
              !prefix.isEmpty,
              prefix != ".",
              !prefix.contains("$(") else {
            return nil
        }
        return "\(prefix)\(ScratchbufBranding.sharedKeychainSuffix)"
    }

    private static func matchQuery(account: String, includeAccessGroup: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ScratchbufBranding.keychainService,
            kSecAttrAccount as String: account,
        ]
        if includeAccessGroup, let group = accessGroup {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    private static func upsertData(_ data: Data, account: String, includeAccessGroup: Bool) -> OSStatus {
        let query = matchQuery(account: account, includeAccessGroup: includeAccessGroup)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return errSecSuccess
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil)
        }
        return updateStatus
    }

    private static func writeData(_ data: Data, account: String) -> Bool {
        let primary = upsertData(data, account: account, includeAccessGroup: true)
        if primary == errSecSuccess {
            return true
        }
        if accessGroup != nil {
            return upsertData(data, account: account, includeAccessGroup: false) == errSecSuccess
        }
        return false
    }

    private static func readData(account: String) -> Data? {
        var query = matchQuery(account: account, includeAccessGroup: true)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data {
            return data
        }
        if accessGroup != nil {
            var fallback = matchQuery(account: account, includeAccessGroup: false)
            fallback[kSecReturnData as String] = true
            fallback[kSecMatchLimit as String] = kSecMatchLimitOne
            var fbResult: AnyObject?
            if SecItemCopyMatching(fallback as CFDictionary, &fbResult) == errSecSuccess,
               let data = fbResult as? Data {
                return data
            }
        }
        return nil
    }

    @discardableResult
    public static func saveSnapshot(_ snapshot: ScratchbufKeychainSnapshot) -> Bool {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(snapshot),
              data.count <= 32_768 else {
            return false
        }
        return writeData(data, account: ScratchbufBranding.snapshotAccount)
    }

    public static func loadSnapshot() -> ScratchbufKeychainSnapshot? {
        guard let data = readData(account: ScratchbufBranding.snapshotAccount) else {
            return nil
        }
        return try? JSONDecoder().decode(ScratchbufKeychainSnapshot.self, from: data)
    }

    public static func loadPendingAppends() -> ScratchbufPendingAppendsEnvelope {
        guard let data = readData(account: ScratchbufBranding.pendingAppendsAccount),
              let envelope = try? JSONDecoder().decode(ScratchbufPendingAppendsEnvelope.self, from: data) else {
            return ScratchbufPendingAppendsEnvelope()
        }
        return envelope
    }

    @discardableResult
    public static func enqueueAppend(_ item: PendingAppendItem) -> Bool {
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        var envelope = loadPendingAppends()
        if envelope.items.contains(where: { $0.id == item.id }) {
            return true
        }
        envelope.items.append(item)
        while envelope.items.count > ScratchbufBranding.maxPendingAppends {
            envelope.items.removeFirst()
            envelope.droppedCount += 1
        }
        envelope.updatedAt = ScratchbufCodec.rfc3339UTC()

        // Enforce 64 KiB cap by dropping oldest items cleanly with droppedCount accounting
        let encoder = ScratchbufCodec.makeSortedEncoder()
        while let data = try? encoder.encode(envelope), data.count > 65_536, envelope.items.count > 1 {
            envelope.items.removeFirst()
            envelope.droppedCount += 1
        }
        guard let finalData = try? encoder.encode(envelope), finalData.count <= 65_536 else {
            return false
        }
        return writeData(finalData, account: ScratchbufBranding.pendingAppendsAccount)
    }

    /// Atomically remove only the specific drained IDs so concurrent appends are never lost.
    @discardableResult
    public static func removeDrainedAppends(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return true }
        var envelope = loadPendingAppends()
        let before = envelope.items.count
        envelope.items.removeAll { ids.contains($0.id) }
        guard envelope.items.count != before else { return true }
        envelope.updatedAt = ScratchbufCodec.rfc3339UTC()
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(envelope) else {
            return false
        }
        return writeData(data, account: ScratchbufBranding.pendingAppendsAccount)
    }

    /// Compose live preview lines across `shared_snapshot` + undrained `pending_appends`
    /// for Widgets and `ReadScratchIntent`.
    public static func composedPreviewLines() -> (lines: [String], pinned: String?, themeID: ScratchbufThemeID, oledBlack: Bool) {
        let snapshot = loadSnapshot()
        let drained = Set(snapshot?.lastDrainedAppendIDs ?? [])
        let pending = loadPendingAppends().items.filter { !drained.contains($0.id) }

        var lines = snapshot?.topLines ?? []
        for item in pending {
            let split = item.text.components(separatedBy: .newlines).filter { !$0.isEmpty }
            lines.append(contentsOf: split)
        }
        return (
            lines: Array(lines.prefix(24)),
            pinned: snapshot?.pinnedLine,
            themeID: snapshot?.themeID ?? .auto,
            oledBlack: snapshot?.oledBlack ?? false
        )
    }
}

// MARK: - Dynamic Island Quick-Pin Activity Attributes

#if canImport(ActivityKit)
public struct ScratchbufPinAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var pinnedText: String
        public var lineNumber: Int
        public var pinnedAt: String
        public var themeID: ScratchbufThemeID
        public var oledBlack: Bool
        public var didCopy: Bool

        enum CodingKeys: String, CodingKey {
            case pinnedText = "pinned_text"
            case lineNumber = "line_number"
            case pinnedAt = "pinned_at"
            case themeID = "theme_id"
            case oledBlack = "oled_black"
            case didCopy = "did_copy"
        }

        public init(
            pinnedText: String,
            lineNumber: Int,
            pinnedAt: String = ScratchbufCodec.rfc3339UTC(),
            themeID: ScratchbufThemeID = .auto,
            oledBlack: Bool = false,
            didCopy: Bool = false
        ) {
            self.pinnedText = ScratchbufCodec.truncateUTF8(pinnedText, maxBytes: 256)
            self.lineNumber = max(1, lineNumber)
            self.pinnedAt = pinnedAt
            self.themeID = themeID
            self.oledBlack = oledBlack
            self.didCopy = didCopy
        }
    }

    public init() {}
}
#endif
