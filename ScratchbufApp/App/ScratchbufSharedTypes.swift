// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CryptoKit
import Foundation
import Security
#if canImport(SwiftUI)
import SwiftUI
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
    public static let pendingTogglesAccount = "pending_checkbox_toggles"
    public static let previewWidgetKind = "com.theesfeld.scratchbuf.preview"
    public static let urlScheme = "scratchbuf"
    public static let maxPendingAppends = 64
    public static let maxPendingCheckboxToggles = 64
    public static let maxBufferBytes = 1_048_576
    public static let maxArchives = 50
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

    /// Deterministic lowercase 16-char hex FNV-1a 64-bit hash over UTF-8 bytes.
    public static func fnv1a64Hex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x00000100000001b3
        }
        let hex = String(hash, radix: 16, uppercase: false)
        if hex.count < 16 {
            return String(repeating: "0", count: 16 - hex.count) + hex
        }
        return hex
    }

    private struct ParsedCheckboxLine: Sendable {
        let checked: Bool
        let toggledLine: String
        let strippedText: String
    }

    private static func inspectCheckboxLine(_ line: String) -> ParsedCheckboxLine? {
        var idx = line.startIndex
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }

        var boxStart = idx
        let firstChar = line[idx]
        if firstChar == "-" || firstChar == "*" || firstChar == "+" {
            let afterBullet = line.index(after: idx)
            var spaceEnd = afterBullet
            while spaceEnd < line.endIndex && (line[spaceEnd] == " " || line[spaceEnd] == "\t") {
                spaceEnd = line.index(after: spaceEnd)
            }
            if spaceEnd > afterBullet {
                boxStart = spaceEnd
            }
        }

        let remaining = line[boxStart...]
        let matchedBox: String
        let checked: Bool
        if remaining.hasPrefix("[ ]") {
            matchedBox = "[ ]"
            checked = false
        } else if remaining.hasPrefix("[x]") {
            matchedBox = "[x]"
            checked = true
        } else if remaining.hasPrefix("[X]") {
            matchedBox = "[X]"
            checked = true
        } else if remaining.hasPrefix("[-]") {
            matchedBox = "[-]"
            checked = false
        } else {
            return nil
        }

        let afterBox = line.index(boxStart, offsetBy: matchedBox.count)
        if afterBox < line.endIndex {
            let boundary = line[afterBox]
            guard boundary == " " || boundary == "\t" else {
                return nil
            }
        }

        let replacementBox = checked ? "[ ]" : "[x]"
        let toggledLine = String(line[..<boxStart]) + replacementBox + String(line[afterBox...])

        var textStart = afterBox
        while textStart < line.endIndex && (line[textStart] == " " || line[textStart] == "\t") {
            textStart = line.index(after: textStart)
        }
        let strippedText = String(line[textStart...])

        return ParsedCheckboxLine(
            checked: checked,
            toggledLine: toggledLine,
            strippedText: strippedText
        )
    }

    /// Parses Markdown (`- [ ] `, `- [x] `, `- [X] `, `* [ ] `, `* [x] `, `+ [ ] `) and
    /// Org (`- [ ] `, `- [X] `, `- [-] `, `[-] `) checkbox lines, returning current checked state
    /// and the exact toggled line with leading indentation and list marker preserved.
    public static func parseCheckboxLine(_ line: String) -> (checked: Bool, toggledLine: String)? {
        guard let parsed = inspectCheckboxLine(line) else { return nil }
        return (checked: parsed.checked, toggledLine: parsed.toggledLine)
    }

    /// Returns task text with any leading Markdown/Org checkbox prefix removed for compact widget display.
    public static func strippedCheckboxText(_ line: String) -> String {
        inspectCheckboxLine(line)?.strippedText ?? line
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

// MARK: - Shared Theme IDs (5 Curated Palettes Across App, Widgets & Share Sheet)

public enum ScratchbufThemeID: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "system"
    case tokyoNight = "tokyo_night"
    case daylight = "daylight"
    case gruvbox = "gruvbox"
    case nord = "nord"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto"
        case .tokyoNight: "Tokyo Night"
        case .daylight: "Daylight Paper"
        case .gruvbox: "Gruvbox"
        case .nord: "Nord"
        }
    }

    /// Maps current and legacy persisted theme identifiers so existing users never lose preferences.
    public static func fromPersistedRawValue(_ raw: String?) -> ScratchbufThemeID {
        guard let raw else { return .auto }
        if let direct = ScratchbufThemeID(rawValue: raw) {
            return direct
        }
        switch raw {
        case "catppuccin", "dracula", "solarized_dark", "solarizedDark":
            return .tokyoNight
        case "solarized_light", "solarizedLight":
            return .daylight
        case "high_contrast", "highContrast":
            return .auto
        default:
            return .auto
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        self = Self.fromPersistedRawValue(raw)
    }
}

// MARK: - Single Source of Truth Palette (Shared Between App & Widgets)

public struct ScratchbufRGB: Sendable, Equatable, Hashable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(hex: UInt32) {
        self.red = Double((hex >> 16) & 0xFF) / 255.0
        self.green = Double((hex >> 8) & 0xFF) / 255.0
        self.blue = Double(hex & 0xFF) / 255.0
    }

    public var tuple: (Double, Double, Double) {
        (red, green, blue)
    }

    #if canImport(SwiftUI)
    public var color: Color {
        Color(red: red, green: green, blue: blue)
    }
    #endif
}

/// WCAG 2.1 AA/AAA verified shared palette for the 5 curated themes.
/// Used directly by `ScratchbufPreviewWidget` and `ScratchbufPalette` as one single source of truth.
public struct ScratchbufWidgetPalette: Sendable, Equatable {
    public let isDark: Bool
    public let bgRGB: ScratchbufRGB
    public let fgRGB: ScratchbufRGB
    public let mutedRGB: ScratchbufRGB
    public let accentRGB: ScratchbufRGB
    public let ghostRGB: ScratchbufRGB

    #if canImport(SwiftUI)
    public var bg: Color { bgRGB.color }
    public var fg: Color { fgRGB.color }
    public var muted: Color { mutedRGB.color }
    public var accent: Color { accentRGB.color }
    public var ghost: Color { ghostRGB.color }
    #endif

    public static func resolve(
        theme: ScratchbufThemeID,
        oledBlack: Bool = false,
        isDarkSystem: Bool = true,
        isHighContrast: Bool = false
    ) -> ScratchbufWidgetPalette {
        let effective: ScratchbufThemeID = switch theme {
        case .auto: isDarkSystem ? .tokyoNight : .daylight
        default: theme
        }

        switch effective {
        case .daylight:
            return ScratchbufWidgetPalette(
                isDark: false,
                bgRGB: ScratchbufRGB(hex: 0xFAF9F5),
                fgRGB: ScratchbufRGB(hex: 0x1C1D22),
                mutedRGB: ScratchbufRGB(hex: isHighContrast ? 0x1C1D22 : 0x4E5260),
                accentRGB: ScratchbufRGB(hex: isHighContrast ? 0x153BA8 : 0x1D4ED8),
                ghostRGB: ScratchbufRGB(hex: isHighContrast ? 0x6E3500 : 0x8A4300)
            )
        case .gruvbox:
            return ScratchbufWidgetPalette(
                isDark: true,
                bgRGB: ScratchbufRGB(hex: oledBlack ? 0x000000 : 0x282828),
                fgRGB: ScratchbufRGB(hex: 0xEBDBB2),
                mutedRGB: ScratchbufRGB(hex: isHighContrast ? 0xEBDBB2 : 0xC9BA9E),
                accentRGB: ScratchbufRGB(hex: isHighContrast ? 0xB8DDD0 : 0x9AC1B2),
                ghostRGB: ScratchbufRGB(hex: 0xFBBF24)
            )
        case .nord:
            return ScratchbufWidgetPalette(
                isDark: true,
                bgRGB: ScratchbufRGB(hex: oledBlack ? 0x000000 : 0x2E3440),
                fgRGB: ScratchbufRGB(hex: 0xECEFF4),
                mutedRGB: ScratchbufRGB(hex: isHighContrast ? 0xECEFF4 : 0xD8DEE9),
                accentRGB: ScratchbufRGB(hex: isHighContrast ? 0xB9E6F4 : 0x98D2E3),
                ghostRGB: ScratchbufRGB(hex: 0xFBBF24)
            )
        case .auto, .tokyoNight:
            return ScratchbufWidgetPalette(
                isDark: true,
                bgRGB: ScratchbufRGB(hex: oledBlack ? 0x000000 : 0x16161E),
                fgRGB: ScratchbufRGB(hex: 0xE4E8F5),
                mutedRGB: ScratchbufRGB(hex: isHighContrast ? 0xE4E8F5 : 0xA6AEC7),
                accentRGB: ScratchbufRGB(hex: isHighContrast ? 0xA8C5FF : 0x82AAFF),
                ghostRGB: ScratchbufRGB(hex: 0xFBBF24)
            )
        }
    }

    #if canImport(SwiftUI)
    public static func resolve(
        theme: ScratchbufThemeID,
        oledBlack: Bool = false,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> ScratchbufWidgetPalette {
        resolve(
            theme: theme,
            oledBlack: oledBlack,
            isDarkSystem: colorScheme == .dark,
            isHighContrast: contrast == .increased
        )
    }
    #endif
}

// MARK: - Shared Keychain IPC DTOs

public typealias ScratchbufKeychainSnapshot = SharedBufferSnapshot

public struct PendingCheckboxToggle: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let lineIndex: Int
    public let lineHash: String
    public let targetChecked: Bool
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case lineIndex = "line_index"
        case lineHash = "line_hash"
        case targetChecked = "target_checked"
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        lineIndex: Int,
        lineHash: String,
        targetChecked: Bool,
        createdAt: String = ScratchbufCodec.rfc3339UTC()
    ) {
        self.id = id
        self.lineIndex = max(0, lineIndex)
        self.lineHash = lineHash
        self.targetChecked = targetChecked
        self.createdAt = createdAt
    }
}

public struct SharedPreviewLine: Codable, Sendable, Equatable, Identifiable {
    public let lineIndex: Int
    public let text: String
    public let lineHash: String
    public let checkboxState: Bool?

    public var id: String { "\(lineIndex)-\(lineHash)" }

    enum CodingKeys: String, CodingKey {
        case lineIndex = "line_index"
        case text
        case lineHash = "line_hash"
        case checkboxState = "checkbox_state"
    }

    public init(
        lineIndex: Int,
        text: String,
        lineHash: String,
        checkboxState: Bool?
    ) {
        self.lineIndex = max(0, lineIndex)
        self.text = ScratchbufCodec.truncateUTF8(text, maxBytes: 256)
        self.lineHash = lineHash
        self.checkboxState = checkboxState
    }

    public init(lineIndex: Int, rawLine: String) {
        self.lineIndex = max(0, lineIndex)
        self.text = ScratchbufCodec.truncateUTF8(rawLine, maxBytes: 256)
        self.lineHash = ScratchbufCodec.fnv1a64Hex(rawLine)
        self.checkboxState = ScratchbufCodec.parseCheckboxLine(rawLine)?.checked
    }
}

public struct SharedBufferSnapshot: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let updatedAt: String
    public let tailLines: [String]
    public var tailLineItems: [SharedPreviewLine]?
    public let totalLineCount: Int
    public let themeID: ScratchbufThemeID
    public let oledBlack: Bool
    public let isEmpty: Bool
    public let lastDrainedAppendIDs: [String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at"
        case tailLines = "tail_lines"
        case tailLineItems = "tail_line_items"
        case legacyTopLines = "top_lines"
        case totalLineCount = "total_line_count"
        case legacyTotalLines = "total_lines"
        case themeID = "theme_id"
        case oledBlack = "oled_black"
        case isEmpty = "is_empty"
        case lastDrainedAppendIDs = "last_drained_append_ids"
    }

    public init(
        schemaVersion: Int = 2,
        updatedAt: String = ScratchbufCodec.rfc3339UTC(),
        tailLines: [String],
        tailLineItems: [SharedPreviewLine]? = nil,
        totalLineCount: Int,
        themeID: ScratchbufThemeID = .auto,
        oledBlack: Bool = false,
        isEmpty: Bool? = nil,
        lastDrainedAppendIDs: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        let clampedTail = Array(tailLines.suffix(24)).map { ScratchbufCodec.truncateUTF8($0, maxBytes: 256) }
        self.tailLines = clampedTail
        self.tailLineItems = tailLineItems.map { Array($0.suffix(24)) }
        self.totalLineCount = max(0, totalLineCount)
        self.themeID = themeID
        self.oledBlack = oledBlack
        self.isEmpty = isEmpty ?? (clampedTail.isEmpty && totalLineCount == 0)
        self.lastDrainedAppendIDs = Array(lastDrainedAppendIDs.suffix(ScratchbufBranding.maxPendingAppends))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ScratchbufCodec.rfc3339UTC()
        let lines = try c.decodeIfPresent([String].self, forKey: .tailLines)
            ?? c.decodeIfPresent([String].self, forKey: .legacyTopLines)
            ?? []
        self.tailLines = Array(lines.suffix(24)).map { ScratchbufCodec.truncateUTF8($0, maxBytes: 256) }
        let decodedItems = try c.decodeIfPresent([SharedPreviewLine].self, forKey: .tailLineItems)
        self.tailLineItems = decodedItems.map { Array($0.suffix(24)) }
        let lineCount = try c.decodeIfPresent(Int.self, forKey: .totalLineCount)
            ?? c.decodeIfPresent(Int.self, forKey: .legacyTotalLines)
            ?? self.tailLines.count
        self.totalLineCount = max(0, lineCount)
        self.themeID = try c.decodeIfPresent(ScratchbufThemeID.self, forKey: .themeID) ?? .auto
        self.oledBlack = try c.decodeIfPresent(Bool.self, forKey: .oledBlack) ?? false
        self.isEmpty = try c.decodeIfPresent(Bool.self, forKey: .isEmpty) ?? self.tailLines.isEmpty
        self.lastDrainedAppendIDs = try c.decodeIfPresent([String].self, forKey: .lastDrainedAppendIDs) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(tailLines, forKey: .tailLines)
        try c.encodeIfPresent(tailLineItems, forKey: .tailLineItems)
        try c.encode(totalLineCount, forKey: .totalLineCount)
        try c.encode(themeID, forKey: .themeID)
        try c.encode(oledBlack, forKey: .oledBlack)
        try c.encode(isEmpty, forKey: .isEmpty)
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

public struct PendingAppendItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let text: String
    public let source: PendingAppendSource
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case source
        case legacySourceTarget = "source_target"
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        text: String,
        source: PendingAppendSource,
        createdAt: String = ScratchbufCodec.rfc3339UTC()
    ) {
        self.id = id
        self.text = ScratchbufCodec.truncateUTF8(text, maxBytes: 8_192)
        self.source = source
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        let rawText = try c.decode(String.self, forKey: .text)
        self.text = ScratchbufCodec.truncateUTF8(rawText, maxBytes: 8_192)
        self.source = try c.decodeIfPresent(PendingAppendSource.self, forKey: .source)
            ?? c.decodeIfPresent(PendingAppendSource.self, forKey: .legacySourceTarget)
            ?? .unknown
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ScratchbufCodec.rfc3339UTC()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(text, forKey: .text)
        try c.encode(source, forKey: .source)
        try c.encode(createdAt, forKey: .createdAt)
    }

    public static func currentVersionLabel() -> String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(ver) (\(build))"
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
    private static let ipcLock = NSLock()

    private static var accessGroup: String? {
        guard let prefix = Bundle.main.infoDictionary?["AppIdentifierPrefix"] as? String,
              !prefix.isEmpty,
              prefix != ".",
              !prefix.contains("$(") else {
            return nil
        }
        return "\(prefix)\(ScratchbufBranding.sharedKeychainSuffix)"
    }

    /// Match query intentionally omits `kSecAttrAccessible` so lookups never fail across accessibility migrations.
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

    /// Atomic upsert: `SecItemUpdate` first, falling back to `SecItemAdd` on `errSecItemNotFound`
    /// so readers never observe a nil gap from delete-then-add.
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

    private static func loadPendingAppendsUnlocked() -> ScratchbufPendingAppendsEnvelope {
        guard let data = readData(account: ScratchbufBranding.pendingAppendsAccount),
              let envelope = try? JSONDecoder().decode(ScratchbufPendingAppendsEnvelope.self, from: data) else {
            return ScratchbufPendingAppendsEnvelope()
        }
        return envelope
    }

    private static func loadPendingCheckboxTogglesUnlocked() -> [PendingCheckboxToggle] {
        guard let data = readData(account: ScratchbufBranding.pendingTogglesAccount),
              let toggles = try? JSONDecoder().decode([PendingCheckboxToggle].self, from: data) else {
            return []
        }
        return toggles
    }

    @discardableResult
    public static func saveSnapshot(_ snapshot: SharedBufferSnapshot) -> Bool {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(snapshot),
              data.count <= 32_768 else {
            return false
        }
        return ipcLock.withLock {
            writeData(data, account: ScratchbufBranding.snapshotAccount)
        }
    }

    public static func loadSnapshot() -> SharedBufferSnapshot? {
        guard let data = readData(account: ScratchbufBranding.snapshotAccount) else {
            return nil
        }
        return try? JSONDecoder().decode(SharedBufferSnapshot.self, from: data)
    }

    public static func loadPendingAppends() -> ScratchbufPendingAppendsEnvelope {
        ipcLock.withLock {
            loadPendingAppendsUnlocked()
        }
    }

    @discardableResult
    public static func enqueueAppend(_ item: PendingAppendItem) -> Bool {
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return ipcLock.withLock {
            var envelope = loadPendingAppendsUnlocked()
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
    }

    /// Re-reads the current pending envelope immediately before writing back filtered items
    /// so concurrent Share/Siri enqueues are never dropped.
    @discardableResult
    public static func removeDrainedAppends(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return true }
        return ipcLock.withLock {
            var current = loadPendingAppendsUnlocked()
            let before = current.items.count
            current.items.removeAll { ids.contains($0.id) }
            guard current.items.count != before else { return true }
            current.updatedAt = ScratchbufCodec.rfc3339UTC()
            guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(current) else {
                return false
            }
            return writeData(data, account: ScratchbufBranding.pendingAppendsAccount)
        }
    }

    public static func readPendingCheckboxToggles() -> [PendingCheckboxToggle] {
        ipcLock.withLock {
            loadPendingCheckboxTogglesUnlocked()
        }
    }

    @discardableResult
    public static func enqueueCheckboxToggle(_ toggle: PendingCheckboxToggle) -> Bool {
        guard !toggle.lineHash.isEmpty else { return false }
        return ipcLock.withLock {
            var toggles = loadPendingCheckboxTogglesUnlocked()
            if toggles.contains(where: { $0.id == toggle.id }) {
                return true
            }
            toggles.append(toggle)
            if toggles.count > ScratchbufBranding.maxPendingCheckboxToggles {
                toggles.removeFirst(toggles.count - ScratchbufBranding.maxPendingCheckboxToggles)
            }
            let encoder = ScratchbufCodec.makeSortedEncoder()
            while let data = try? encoder.encode(toggles), data.count > 32_768, toggles.count > 1 {
                toggles.removeFirst()
            }
            guard let finalData = try? encoder.encode(toggles), finalData.count <= 32_768 else {
                return false
            }
            return writeData(finalData, account: ScratchbufBranding.pendingTogglesAccount)
        }
    }

    /// Re-reads pending checkbox toggles immediately before writing back filtered entries
    /// so concurrent widget taps are never dropped.
    @discardableResult
    public static func removeDrainedCheckboxToggles(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return true }
        return ipcLock.withLock {
            var current = loadPendingCheckboxTogglesUnlocked()
            let before = current.count
            current.removeAll { ids.contains($0.id) }
            guard current.count != before else { return true }
            guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(current) else {
                return false
            }
            return writeData(data, account: ScratchbufBranding.pendingTogglesAccount)
        }
    }

    /// Pure preview composition across a snapshot, undrained appends, and optimistic checkbox toggles.
    public static func composePreviewItems(
        snapshot: SharedBufferSnapshot?,
        pendingAppends: [PendingAppendItem],
        pendingToggles: [PendingCheckboxToggle],
        maxLines: Int = 24
    ) -> (items: [SharedPreviewLine], totalLineCount: Int, themeID: ScratchbufThemeID, oledBlack: Bool, isEmpty: Bool) {
        let cap = max(1, maxLines)
        let drained = Set(snapshot?.lastDrainedAppendIDs ?? [])
        let pending = pendingAppends.filter { !drained.contains($0.id) }

        var items: [SharedPreviewLine]
        if let snapshotItems = snapshot?.tailLineItems {
            items = snapshotItems
        } else if let tailLines = snapshot?.tailLines {
            let baseIndex = max(0, (snapshot?.totalLineCount ?? tailLines.count) - tailLines.count)
            items = tailLines.enumerated().map { offset, line in
                SharedPreviewLine(lineIndex: baseIndex + offset, rawLine: line)
            }
        } else {
            items = []
        }

        // Apply pending widget checkbox toggles optimistically so taps reflect immediately.
        for toggle in pendingToggles {
            guard let idx = items.firstIndex(where: {
                $0.lineIndex == toggle.lineIndex && $0.lineHash == toggle.lineHash
            }) else {
                continue
            }
            let current = items[idx]
            guard let parsed = ScratchbufCodec.parseCheckboxLine(current.text),
                  parsed.checked != toggle.targetChecked else {
                continue
            }
            let updatedText = parsed.toggledLine
            items[idx] = SharedPreviewLine(
                lineIndex: current.lineIndex,
                text: updatedText,
                lineHash: ScratchbufCodec.fnv1a64Hex(updatedText),
                checkboxState: toggle.targetChecked
            )
        }

        var nextLineIndex = max((items.last.map { $0.lineIndex + 1 } ?? 0), snapshot?.totalLineCount ?? 0)
        var addedLineCount = 0
        for appendItem in pending {
            let split = appendItem.text
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            for line in split {
                items.append(
                    SharedPreviewLine(
                        lineIndex: nextLineIndex,
                        text: line,
                        lineHash: ScratchbufCodec.fnv1a64Hex(line),
                        checkboxState: nil
                    )
                )
                nextLineIndex += 1
                addedLineCount += 1
            }
        }

        let tail = Array(items.suffix(cap))
        let totalCount = (snapshot?.totalLineCount ?? 0) + addedLineCount
        let empty = tail.isEmpty && (snapshot?.isEmpty ?? true) && pending.isEmpty
        return (
            items: tail,
            totalLineCount: max(totalCount, tail.count),
            themeID: snapshot?.themeID ?? .auto,
            oledBlack: snapshot?.oledBlack ?? false,
            isEmpty: empty
        )
    }

    /// Compose structured live preview items across `shared_snapshot`, undrained `pending_appends`,
    /// and optimistic `pending_checkbox_toggles` for interactive Home Screen widgets.
    public static func composedPreviewItems(
        maxLines: Int = 24
    ) -> (items: [SharedPreviewLine], totalLineCount: Int, themeID: ScratchbufThemeID, oledBlack: Bool, isEmpty: Bool) {
        let snapshot = loadSnapshot()
        let pendingAppends = loadPendingAppends().items
        let pendingToggles = readPendingCheckboxToggles()
        return composePreviewItems(
            snapshot: snapshot,
            pendingAppends: pendingAppends,
            pendingToggles: pendingToggles,
            maxLines: maxLines
        )
    }

    /// Compose live preview lines across `shared_snapshot` + undrained `pending_appends`
    /// + optimistic `pending_checkbox_toggles` for Widgets and `ReadScratchIntent`,
    /// returning the latest (bottom) lines so appended Share/Siri notes and checkbox flips appear immediately.
    public static func composedPreviewLines(
        maxLines: Int = 24
    ) -> (lines: [String], totalLineCount: Int, themeID: ScratchbufThemeID, oledBlack: Bool, isEmpty: Bool) {
        let composed = composedPreviewItems(maxLines: maxLines)
        return (
            lines: composed.items.map(\.text),
            totalLineCount: composed.totalLineCount,
            themeID: composed.themeID,
            oledBlack: composed.oledBlack,
            isEmpty: composed.isEmpty
        )
    }
}
