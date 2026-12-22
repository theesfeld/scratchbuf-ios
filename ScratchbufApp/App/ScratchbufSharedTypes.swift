// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreFoundation
import CryptoKit
import Foundation
import Security
#if canImport(SwiftUI)
import SwiftUI
#endif

// MARK: - Branding & Identifiers

public enum ScratchbufBranding: Sendable {
    public static let appDisplayName = "*scratch*"
    public static let copyrightNotice = "Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>"
    public static let licenseName = "MITNC-1.0 (MIT + No Claude)"
    public static let licenseSPDX = "LicenseRef-MITNC-1.0"
    public static let mitncRepoURLString = "https://github.com/the-shop/mitnc"
    public static let githubRepoURLString = "https://github.com/theesfeld/scratchbuf-ios"
    public static let githubIssuesURLString = "https://github.com/theesfeld/scratchbuf-ios/issues"

    public static let appGroupIdentifier = "group.com.theesfeld.scratchbuf"
    public static let sharedKeychainSuffix = "com.theesfeld.scratchbuf.shared"
    public static let keychainService = "com.theesfeld.scratchbuf.ipc"
    public static let snapshotAccount = "shared_snapshot"
    public static let pendingAppendsAccount = "pending_appends"
    public static let pendingTogglesAccount = "pending_checkbox_toggles"

    public static let previewWidgetKind = "com.theesfeld.scratchbuf.preview"
    public static let controlWidgetKind = "com.theesfeld.scratchbuf.control.open"

    public static let ipcChangedDarwinNotification = "com.theesfeld.scratchbuf.ipc.changed"
    public static let quickCaptureDarwinNotification = "com.theesfeld.scratchbuf.ipc.quickcapture"

    public static let urlScheme = "scratchbuf"
    public static let maxPendingAppends = 64
    public static let maxPendingCheckboxToggles = 64
    public static let maxPendingAttachments = 32
    public static let maxStagedAttachmentBytes: Int64 = 50 * 1024 * 1024
    public static let maxBufferBytes = 1_048_576
    public static let maxArchives = 50
}

// MARK: - Swift 6 Concurrency Helpers

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

private final class LockedRFC3339Formatters: @unchecked Sendable {
    private let lock = NSLock()
    private let fractional: ISO8601DateFormatter
    private let plain: ISO8601DateFormatter

    init() {
        let utc = TimeZone(secondsFromGMT: 0)

        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        withFrac.timeZone = utc
        self.fractional = withFrac

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        standard.timeZone = utc
        self.plain = standard
    }

    func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return fractional.string(from: date)
    }

    func date(from value: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return fractional.date(from: value) ?? plain.date(from: value)
    }
}

// MARK: - Canonical Timestamp & Digest Utilities

public enum ScratchbufCodec: Sendable {
    private static let rfc3339Formatters = LockedRFC3339Formatters()

    /// Format `date` as strict RFC 3339 UTC with fractional milliseconds (`Z` suffix).
    public static func rfc3339UTC(_ date: Date = Date()) -> String {
        rfc3339Formatters.string(from: date)
    }

    public static func parseRFC3339(_ value: String) -> Date? {
        rfc3339Formatters.date(from: value)
    }

    /// Lowercase 64-char hex SHA-256 over canonical UTF-8 bytes without allocating a full-buffer `Data` copy.
    public static func sha256Hex(_ text: String) -> String {
        var hasher = SHA256()
        let hashedContiguously = text.utf8.withContiguousStorageIfAvailable { buffer -> Bool in
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
            return true
        } ?? false
        if !hashedContiguously {
            var utf8Text = text
            utf8Text.withUTF8 { buffer in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
            }
        }
        let digest = hasher.finalize()
        let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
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

    /// Strip a single trailing `\r` scalar (CRLF line ending normalization).
    public static func stripTrailingCR(_ line: String) -> String {
        guard line.unicodeScalars.last == "\r" else { return line }
        return String(line.unicodeScalars.dropLast())
    }

    /// Canonical checkbox line hash shared identically by `SharedPreviewLine`,
    /// `ScratchbufIPCStore.composePreviewItems`, and `ScratchbufStore.applyPendingCheckboxToggles`.
    /// Strips trailing `\r` and truncates to 256 UTF-8 bytes before FNV-1a hashing so lines
    /// longer than 256 bytes or using CRLF endings never diverge between widgets and the app.
    public static func checkboxLineHash(for rawLine: String) -> String {
        let stripped = stripTrailingCR(rawLine)
        let truncated = truncateUTF8(stripped, maxBytes: 256)
        return fnv1a64Hex(truncated)
    }

    private struct ParsedCheckboxLine: Sendable {
        let checked: Bool
        let toggledLine: String
        let strippedText: String
    }

    private static func inspectCheckboxLine(
        _ line: String,
        preferOrgStyle: Bool = false
    ) -> ParsedCheckboxLine? {
        let hadTrailingCR = line.unicodeScalars.last == "\r"
        let cleanLine = hadTrailingCR ? String(line.unicodeScalars.dropLast()) : line

        var idx = cleanLine.startIndex
        while idx < cleanLine.endIndex && (cleanLine[idx] == " " || cleanLine[idx] == "\t") {
            idx = cleanLine.index(after: idx)
        }
        guard idx < cleanLine.endIndex else { return nil }

        var boxStart = idx
        let firstChar = cleanLine[idx]
        if firstChar == "-" || firstChar == "*" || firstChar == "+" {
            let afterBullet = cleanLine.index(after: idx)
            var spaceEnd = afterBullet
            while spaceEnd < cleanLine.endIndex && (cleanLine[spaceEnd] == " " || cleanLine[spaceEnd] == "\t") {
                spaceEnd = cleanLine.index(after: spaceEnd)
            }
            if spaceEnd > afterBullet {
                boxStart = spaceEnd
            }
        }

        let remaining = cleanLine[boxStart...]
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

        let afterBox = cleanLine.index(boxStart, offsetBy: matchedBox.count)
        if afterBox < cleanLine.endIndex {
            let boundary = cleanLine[afterBox]
            guard boundary == " " || boundary == "\t" else {
                return nil
            }
        }

        // Preserve Org uppercase `[X]` style when toggling Org `[-]` checkboxes or when requested.
        let replacementBox: String
        if checked {
            replacementBox = "[ ]"
        } else if matchedBox == "[-]" || preferOrgStyle {
            replacementBox = "[X]"
        } else {
            replacementBox = "[x]"
        }

        var toggledLine = String(cleanLine[..<boxStart]) + replacementBox + String(cleanLine[afterBox...])
        if hadTrailingCR {
            toggledLine.append("\r")
        }

        var textStart = afterBox
        while textStart < cleanLine.endIndex && (cleanLine[textStart] == " " || cleanLine[textStart] == "\t") {
            textStart = cleanLine.index(after: textStart)
        }
        let strippedText = String(cleanLine[textStart...])

        return ParsedCheckboxLine(
            checked: checked,
            toggledLine: toggledLine,
            strippedText: strippedText
        )
    }

    /// Parses Markdown (`- [ ] `, `- [x] `, `- [X] `, `* [ ] `, `* [x] `, `+ [ ] `) and
    /// Org (`- [ ] `, `- [X] `, `- [-] `, `[-] `) checkbox lines, returning current checked state
    /// and the exact toggled line with leading indentation, list marker, Org style, and CRLF preserved.
    public static func parseCheckboxLine(
        _ line: String,
        preferOrgStyle: Bool = false
    ) -> (checked: Bool, toggledLine: String)? {
        guard let parsed = inspectCheckboxLine(line, preferOrgStyle: preferOrgStyle) else { return nil }
        return (checked: parsed.checked, toggledLine: parsed.toggledLine)
    }

    /// Returns task text with any leading Markdown/Org checkbox prefix and trailing `\r` removed for compact widget display.
    public static func strippedCheckboxText(_ line: String) -> String {
        inspectCheckboxLine(line)?.strippedText ?? stripTrailingCR(line)
    }

    /// Truncate string cleanly on a UTF-8 scalar boundary.
    public static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard text.utf8.count > maxBytes else { return text }
        let data = Data(text.utf8)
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

// MARK: - Shared IPC DTOs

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
        let stripped = ScratchbufCodec.stripTrailingCR(text)
        self.lineIndex = max(0, lineIndex)
        self.text = ScratchbufCodec.truncateUTF8(stripped, maxBytes: 256)
        self.lineHash = lineHash
        self.checkboxState = checkboxState
    }

    public init(lineIndex: Int, rawLine: String) {
        let stripped = ScratchbufCodec.stripTrailingCR(rawLine)
        let truncated = ScratchbufCodec.truncateUTF8(stripped, maxBytes: 256)
        self.lineIndex = max(0, lineIndex)
        self.text = truncated
        self.lineHash = ScratchbufCodec.checkboxLineHash(for: rawLine)
        self.checkboxState = ScratchbufCodec.parseCheckboxLine(stripped)?.checked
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
    public var isPrivacyLocked: Bool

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
        case isPrivacyLocked = "is_privacy_locked"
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
        lastDrainedAppendIDs: [String] = [],
        isPrivacyLocked: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        let clampedTail = Array(tailLines.suffix(24)).map {
            ScratchbufCodec.truncateUTF8(ScratchbufCodec.stripTrailingCR($0), maxBytes: 256)
        }
        self.tailLines = clampedTail
        self.tailLineItems = tailLineItems.map { Array($0.suffix(24)) }
        self.totalLineCount = max(0, totalLineCount)
        self.themeID = themeID
        self.oledBlack = oledBlack
        self.isEmpty = isEmpty ?? (clampedTail.isEmpty && totalLineCount == 0)
        self.lastDrainedAppendIDs = Array(lastDrainedAppendIDs.suffix(ScratchbufBranding.maxPendingAppends))
        self.isPrivacyLocked = isPrivacyLocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ScratchbufCodec.rfc3339UTC()
        let decodedItems = try c.decodeIfPresent([SharedPreviewLine].self, forKey: .tailLineItems)
            .map { Array($0.suffix(24)) }
        self.tailLineItems = decodedItems

        let legacyLines = try c.decodeIfPresent([String].self, forKey: .tailLines)
            ?? c.decodeIfPresent([String].self, forKey: .legacyTopLines)
        if let legacyLines {
            self.tailLines = Array(legacyLines.suffix(24)).map {
                ScratchbufCodec.truncateUTF8(ScratchbufCodec.stripTrailingCR($0), maxBytes: 256)
            }
        } else if let decodedItems {
            self.tailLines = decodedItems.map(\.text)
        } else {
            self.tailLines = []
        }

        let lineCount = try c.decodeIfPresent(Int.self, forKey: .totalLineCount)
            ?? c.decodeIfPresent(Int.self, forKey: .legacyTotalLines)
            ?? self.tailLines.count
        self.totalLineCount = max(0, lineCount)
        self.themeID = try c.decodeIfPresent(ScratchbufThemeID.self, forKey: .themeID) ?? .auto
        self.oledBlack = try c.decodeIfPresent(Bool.self, forKey: .oledBlack) ?? false
        self.isEmpty = try c.decodeIfPresent(Bool.self, forKey: .isEmpty)
            ?? (self.tailLines.isEmpty && (self.tailLineItems?.isEmpty ?? true))
        self.lastDrainedAppendIDs = try c.decodeIfPresent([String].self, forKey: .lastDrainedAppendIDs) ?? []
        self.isPrivacyLocked = try c.decodeIfPresent(Bool.self, forKey: .isPrivacyLocked) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(updatedAt, forKey: .updatedAt)
        // Avoid duplicating `tail_lines` when structured `tail_line_items` is present.
        if let items = tailLineItems {
            try c.encode(items, forKey: .tailLineItems)
        } else if !tailLines.isEmpty {
            try c.encode(tailLines, forKey: .tailLines)
        }
        try c.encode(totalLineCount, forKey: .totalLineCount)
        try c.encode(themeID, forKey: .themeID)
        try c.encode(oledBlack, forKey: .oledBlack)
        try c.encode(isEmpty, forKey: .isEmpty)
        try c.encode(lastDrainedAppendIDs, forKey: .lastDrainedAppendIDs)
        try c.encode(isPrivacyLocked, forKey: .isPrivacyLocked)
    }
}

public enum PendingAppendSource: String, Codable, Sendable {
    case shareExtension = "share_extension"
    case siriIntent = "siri_intent"
    case urlScheme = "url_scheme"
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

public struct PendingAttachmentItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let stagedFilename: String
    public let originalFilename: String
    public let displayLabel: String
    public let byteCount: Int64
    public let createdAt: String
    public let isImage: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case stagedFilename = "staged_filename"
        case originalFilename = "original_filename"
        case displayLabel = "display_label"
        case byteCount = "byte_count"
        case createdAt = "created_at"
        case isImage = "is_image"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        stagedFilename: String,
        originalFilename: String,
        displayLabel: String,
        byteCount: Int64,
        createdAt: String = ScratchbufCodec.rfc3339UTC(),
        isImage: Bool
    ) {
        self.id = id
        self.stagedFilename = stagedFilename
        self.originalFilename = originalFilename
        self.displayLabel = displayLabel
        self.byteCount = max(0, byteCount)
        self.createdAt = createdAt
        self.isImage = isImage
    }
}

public struct PendingArchiveAndClearCommand: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        createdAt: String = ScratchbufCodec.rfc3339UTC()
    ) {
        self.id = id
        self.createdAt = createdAt
    }
}

// MARK: - Darwin Notification Observer

/// Lightweight Darwin notification observer for cross-process wakeups (Share Extension / Widgets / Intents -> App).
public final class ScratchbufDarwinNotificationObserver: @unchecked Sendable {
    private let notificationName: String
    private let handler: @Sendable () -> Void

    public init(name: String, handler: @escaping @Sendable () -> Void) {
        self.notificationName = name
        self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let instance = Unmanaged<ScratchbufDarwinNotificationObserver>
                    .fromOpaque(observer)
                    .takeUnretainedValue()
                instance.handler()
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(
            center,
            observer,
            CFNotificationName(notificationName as CFString),
            nil
        )
    }
}

// MARK: - App Group Container IPC Store (with Per-UUID Keychain Fallback)

/// Compatibility alias preserving Wave 1/2/test references while transitioning to `ScratchbufIPCStore`.
public typealias ScratchbufKeychainStore = ScratchbufIPCStore

public enum ScratchbufIPCStore: Sendable {
    private static let ipcLock = NSLock()
    private static let testOverrideContainerBox = LockedBox<URL?>(nil)

    private static let appendAccountPrefix = "pending_append."
    private static let toggleAccountPrefix = "pending_toggle."
    private static let attachmentAccountPrefix = "pending_attachment."
    private static let fullBufferMirrorAccount = "full_buffer_mirror"
    private static let quickCaptureAccount = "quick_capture_requested"
    private static let archiveAndClearAccount = "pending_archive_and_clear"

    /// Injectable container override for unit tests so tests never touch the real App Group or Keychain.
    public static var testOverrideContainerURL: URL? {
        get { testOverrideContainerBox.get() }
        set { testOverrideContainerBox.set(newValue) }
    }

    /// Active App Group container URL (or test override when configured).
    public static var containerURL: URL? {
        if let override = testOverrideContainerURL {
            return override
        }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: ScratchbufBranding.appGroupIdentifier
        )
    }

    /// Directory where Share Extension stages media/document attachments prior to app drain.
    public static func stagedAttachmentsDirectoryURL() -> URL? {
        guard let base = containerURL else { return nil }
        let dir = base.appendingPathComponent("ipc/staged_attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Validated file URL for a staged attachment inside `ipc/staged_attachments/`.
    public static func stagedAttachmentFileURL(for item: PendingAttachmentItem) -> URL? {
        guard let dir = stagedAttachmentsDirectoryURL(),
              isSafeFilename(item.stagedFilename) else {
            return nil
        }
        return dir.appendingPathComponent(item.stagedFilename, isDirectory: false)
    }

    /// Broadcasts a Darwin notification so the running foreground app drains IPC immediately.
    /// Skipped when `testOverrideContainerURL` is set so unit tests do not signal the host app.
    public static func postDarwinNotification(_ name: String) {
        guard testOverrideContainerURL == nil else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }

    // MARK: - App Group Paths & Coordinated File I/O

    private static func ipcRootURL(in base: URL) -> URL {
        base.appendingPathComponent("ipc", isDirectory: true)
    }

    private static func snapshotFileURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("snapshot.json", isDirectory: false)
    }

    private static func fullBufferFileURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("full_buffer.txt", isDirectory: false)
    }

    private static func appendsDirectoryURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("appends", isDirectory: true)
    }

    private static func togglesDirectoryURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("toggles", isDirectory: true)
    }

    private static func attachmentsDirectoryURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("attachments", isDirectory: true)
    }

    private static func quickCaptureFileURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("quick_capture.flag", isDirectory: false)
    }

    private static func archiveAndClearFileURL(in base: URL) -> URL {
        ipcRootURL(in: base).appendingPathComponent("archive_and_clear.json", isDirectory: false)
    }

    private static func isSafeFilename(_ name: String) -> Bool {
        guard !name.isEmpty,
              name.count <= 255,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("..") else {
            return false
        }
        return true
    }

    private static func safeItemFilename(for id: String) -> String? {
        let filtered = String(String.UnicodeScalarView(id.unicodeScalars.filter {
            ($0 >= "a" && $0 <= "z")
                || ($0 >= "A" && $0 <= "Z")
                || ($0 >= "0" && $0 <= "9")
                || $0 == "-"
                || $0 == "_"
        }))
        guard !filtered.isEmpty, filtered.count <= 128 else { return nil }
        return "\(filtered).json"
    }

    private static func coordinatedRead(at url: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var coordinatorError: NSError?
        var result: Data?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            result = try? Data(contentsOf: readURL)
        }
        return result
    }

    private static func coordinatedWrite(_ data: Data, to url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            return false
        }
        var coordinatorError: NSError?
        var wrote = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { writeURL in
            do {
                try data.write(
                    to: writeURL,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
                wrote = true
            } catch {
                wrote = (try? data.write(to: writeURL, options: [.atomic])) != nil
            }
        }
        return wrote && coordinatorError == nil
    }

    private static func coordinatedDelete(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var coordinatorError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &coordinatorError) { deleteURL in
            try? FileManager.default.removeItem(at: deleteURL)
        }
    }

    private static func coordinatedListJSONFiles(in dir: URL) -> [URL] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        var coordinatorError: NSError?
        var urls: [URL] = []
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: dir, options: [], error: &coordinatorError) { readDir in
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: readDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            urls = contents.filter { $0.pathExtension == "json" }
        }
        return urls
    }

    // MARK: - Per-UUID Keychain Fallback (Unsigned Simulator / Unavailable App Group)

    private static var accessGroup: String? {
        guard let prefix = Bundle.main.infoDictionary?["AppIdentifierPrefix"] as? String,
              !prefix.isEmpty,
              prefix != ".",
              !prefix.contains("$(") else {
            return nil
        }
        return "\(prefix)\(ScratchbufBranding.sharedKeychainSuffix)"
    }

    /// Match query omits `kSecAttrAccessGroup` ONLY when `accessGroup == nil` (zero private/shared split-brain).
    private static func keychainMatchQuery(account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ScratchbufBranding.keychainService,
        ]
        if let account {
            query[kSecAttrAccount as String] = account
        }
        if let group = accessGroup {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    /// Atomic upsert: `SecItemUpdate` first, falling back to `SecItemAdd` on `errSecItemNotFound`.
    private static func keychainUpsert(_ data: Data, account: String) -> Bool {
        let query = keychainMatchQuery(account: account)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    private static func keychainRead(account: String) -> Data? {
        var query = keychainMatchQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return data
    }

    private static func keychainDelete(account: String) {
        let query = keychainMatchQuery(account: account)
        _ = SecItemDelete(query as CFDictionary)
    }

    private static func keychainReadAllWithPrefix(_ prefix: String) -> [(account: String, data: Data)] {
        var query = keychainMatchQuery(account: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let rows = result as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let account = row[kSecAttrAccount as String] as? String,
                  account.hasPrefix(prefix),
                  let data = row[kSecValueData as String] as? Data else {
                return nil
            }
            return (account, data)
        }
    }

    // MARK: - Snapshot IPC

    @discardableResult
    public static func saveSnapshot(_ snapshot: SharedBufferSnapshot) -> Bool {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(snapshot),
              data.count <= 32_768 else {
            return false
        }
        return ipcLock.withLock {
            if let base = containerURL {
                return coordinatedWrite(data, to: snapshotFileURL(in: base))
            }
            return keychainUpsert(data, account: ScratchbufBranding.snapshotAccount)
        }
    }

    public static var isPrivacyLocked: Bool {
        loadSnapshot()?.isPrivacyLocked ?? false
    }

    public static func loadSnapshot() -> SharedBufferSnapshot? {
        let data: Data? = ipcLock.withLock {
            if let base = containerURL {
                return coordinatedRead(at: snapshotFileURL(in: base))
            }
            return keychainRead(account: ScratchbufBranding.snapshotAccount)
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(SharedBufferSnapshot.self, from: data)
    }

    // MARK: - Full Buffer Mirror IPC (ReadScratchIntent & SearchScratchIntent)

    @discardableResult
    public static func saveFullBufferMirror(_ text: String) -> Bool {
        let data = Data(text.utf8)
        guard data.count <= ScratchbufBranding.maxBufferBytes else {
            return false
        }
        return ipcLock.withLock {
            if let base = containerURL {
                return coordinatedWrite(data, to: fullBufferFileURL(in: base))
            }
            guard data.count <= 65_536 else {
                let truncated = Data(ScratchbufCodec.truncateUTF8(text, maxBytes: 65_536).utf8)
                return keychainUpsert(truncated, account: fullBufferMirrorAccount)
            }
            return keychainUpsert(data, account: fullBufferMirrorAccount)
        }
    }

    public static func loadFullBufferMirror() -> String? {
        let data: Data? = ipcLock.withLock {
            if let base = containerURL {
                return coordinatedRead(at: fullBufferFileURL(in: base))
            }
            return keychainRead(account: fullBufferMirrorAccount)
        }
        guard let data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func clearFullBufferMirror() {
        ipcLock.withLock {
            if let base = containerURL {
                coordinatedDelete(at: fullBufferFileURL(in: base))
            }
            if testOverrideContainerURL == nil {
                keychainDelete(account: fullBufferMirrorAccount)
            }
        }
    }

    // MARK: - Pending Appends IPC (Per-UUID Files / Per-UUID Keychain Items)

    public static func loadPendingAppends() -> ScratchbufPendingAppendsEnvelope {
        ipcLock.withLock {
            let decoder = JSONDecoder()
            var byID: [String: PendingAppendItem] = [:]

            if let base = containerURL {
                let files = coordinatedListJSONFiles(in: appendsDirectoryURL(in: base))
                for file in files {
                    guard let data = coordinatedRead(at: file),
                          let item = try? decoder.decode(PendingAppendItem.self, from: data) else {
                        continue
                    }
                    byID[item.id] = item
                }
            } else {
                // Per-UUID Keychain items
                for entry in keychainReadAllWithPrefix(appendAccountPrefix) {
                    if let item = try? decoder.decode(PendingAppendItem.self, from: entry.data) {
                        byID[item.id] = item
                    }
                }
                // One-way read migration for any legacy monolithic envelope
                if let legacyData = keychainRead(account: ScratchbufBranding.pendingAppendsAccount),
                   let legacyEnvelope = try? decoder.decode(ScratchbufPendingAppendsEnvelope.self, from: legacyData) {
                    for item in legacyEnvelope.items where byID[item.id] == nil {
                        byID[item.id] = item
                    }
                }
            }

            let sorted = byID.values.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
            return ScratchbufPendingAppendsEnvelope(items: sorted)
        }
    }

    @discardableResult
    public static func enqueueAppend(_ item: PendingAppendItem) -> Bool {
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(item),
              data.count <= 16_384 else {
            return false
        }

        let ok: Bool = ipcLock.withLock {
            if let base = containerURL {
                guard let filename = safeItemFilename(for: item.id) else { return false }
                let dir = appendsDirectoryURL(in: base)
                let target = dir.appendingPathComponent(filename, isDirectory: false)
                guard coordinatedWrite(data, to: target) else { return false }
                pruneExcessFiles(
                    in: dir,
                    maxCount: ScratchbufBranding.maxPendingAppends,
                    decodeTimestamp: { fileData in
                        (try? JSONDecoder().decode(PendingAppendItem.self, from: fileData))?.createdAt ?? ""
                    }
                )
                return true
            } else {
                let account = "\(appendAccountPrefix)\(item.id)"
                guard keychainUpsert(data, account: account) else { return false }
                pruneExcessKeychainItems(
                    prefix: appendAccountPrefix,
                    maxCount: ScratchbufBranding.maxPendingAppends,
                    decodeTimestamp: { itemData in
                        (try? JSONDecoder().decode(PendingAppendItem.self, from: itemData))?.createdAt ?? ""
                    }
                )
                return true
            }
        }

        if ok {
            postDarwinNotification(ScratchbufBranding.ipcChangedDarwinNotification)
        }
        return ok
    }

    @discardableResult
    public static func removeDrainedAppends(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return true }
        return ipcLock.withLock {
            if let base = containerURL {
                let dir = appendsDirectoryURL(in: base)
                for id in ids {
                    if let filename = safeItemFilename(for: id) {
                        coordinatedDelete(at: dir.appendingPathComponent(filename, isDirectory: false))
                    }
                }
                return true
            } else {
                for id in ids {
                    keychainDelete(account: "\(appendAccountPrefix)\(id)")
                }
                // Clean up legacy monolithic Keychain envelope if drained
                if let legacyData = keychainRead(account: ScratchbufBranding.pendingAppendsAccount),
                   var legacyEnvelope = try? JSONDecoder().decode(ScratchbufPendingAppendsEnvelope.self, from: legacyData) {
                    let before = legacyEnvelope.items.count
                    legacyEnvelope.items.removeAll { ids.contains($0.id) }
                    if legacyEnvelope.items.isEmpty {
                        keychainDelete(account: ScratchbufBranding.pendingAppendsAccount)
                    } else if legacyEnvelope.items.count != before,
                              let updated = try? ScratchbufCodec.makeSortedEncoder().encode(legacyEnvelope) {
                        _ = keychainUpsert(updated, account: ScratchbufBranding.pendingAppendsAccount)
                    }
                }
                return true
            }
        }
    }

    // MARK: - Pending Checkbox Toggles IPC (Per-UUID Files / Per-UUID Keychain Items)

    public static func readPendingCheckboxToggles() -> [PendingCheckboxToggle] {
        ipcLock.withLock {
            let decoder = JSONDecoder()
            var byID: [String: PendingCheckboxToggle] = [:]

            if let base = containerURL {
                let files = coordinatedListJSONFiles(in: togglesDirectoryURL(in: base))
                for file in files {
                    guard let data = coordinatedRead(at: file),
                          let toggle = try? decoder.decode(PendingCheckboxToggle.self, from: data) else {
                        continue
                    }
                    byID[toggle.id] = toggle
                }
            } else {
                for entry in keychainReadAllWithPrefix(toggleAccountPrefix) {
                    if let toggle = try? decoder.decode(PendingCheckboxToggle.self, from: entry.data) {
                        byID[toggle.id] = toggle
                    }
                }
                // One-way read migration for any legacy monolithic toggle array
                if let legacyData = keychainRead(account: ScratchbufBranding.pendingTogglesAccount),
                   let legacyToggles = try? decoder.decode([PendingCheckboxToggle].self, from: legacyData) {
                    for toggle in legacyToggles where byID[toggle.id] == nil {
                        byID[toggle.id] = toggle
                    }
                }
            }

            return byID.values.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
        }
    }

    @discardableResult
    public static func enqueueCheckboxToggle(_ toggle: PendingCheckboxToggle) -> Bool {
        guard !toggle.lineHash.isEmpty else { return false }
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(toggle),
              data.count <= 4_096 else {
            return false
        }

        let ok: Bool = ipcLock.withLock {
            if let base = containerURL {
                guard let filename = safeItemFilename(for: toggle.id) else { return false }
                let dir = togglesDirectoryURL(in: base)
                let target = dir.appendingPathComponent(filename, isDirectory: false)
                guard coordinatedWrite(data, to: target) else { return false }
                pruneExcessFiles(
                    in: dir,
                    maxCount: ScratchbufBranding.maxPendingCheckboxToggles,
                    decodeTimestamp: { fileData in
                        (try? JSONDecoder().decode(PendingCheckboxToggle.self, from: fileData))?.createdAt ?? ""
                    }
                )
                return true
            } else {
                let account = "\(toggleAccountPrefix)\(toggle.id)"
                guard keychainUpsert(data, account: account) else { return false }
                pruneExcessKeychainItems(
                    prefix: toggleAccountPrefix,
                    maxCount: ScratchbufBranding.maxPendingCheckboxToggles,
                    decodeTimestamp: { itemData in
                        (try? JSONDecoder().decode(PendingCheckboxToggle.self, from: itemData))?.createdAt ?? ""
                    }
                )
                return true
            }
        }

        if ok {
            postDarwinNotification(ScratchbufBranding.ipcChangedDarwinNotification)
        }
        return ok
    }

    @discardableResult
    public static func removeDrainedCheckboxToggles(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return true }
        return ipcLock.withLock {
            if let base = containerURL {
                let dir = togglesDirectoryURL(in: base)
                for id in ids {
                    if let filename = safeItemFilename(for: id) {
                        coordinatedDelete(at: dir.appendingPathComponent(filename, isDirectory: false))
                    }
                }
                return true
            } else {
                for id in ids {
                    keychainDelete(account: "\(toggleAccountPrefix)\(id)")
                }
                if let legacyData = keychainRead(account: ScratchbufBranding.pendingTogglesAccount),
                   var legacyToggles = try? JSONDecoder().decode([PendingCheckboxToggle].self, from: legacyData) {
                    let before = legacyToggles.count
                    legacyToggles.removeAll { ids.contains($0.id) }
                    if legacyToggles.isEmpty {
                        keychainDelete(account: ScratchbufBranding.pendingTogglesAccount)
                    } else if legacyToggles.count != before,
                              let updated = try? ScratchbufCodec.makeSortedEncoder().encode(legacyToggles) {
                        _ = keychainUpsert(updated, account: ScratchbufBranding.pendingTogglesAccount)
                    }
                }
                return true
            }
        }
    }

    // MARK: - Pending Attachments IPC (Share Extension -> App)

    public static func loadPendingAttachments() -> [PendingAttachmentItem] {
        ipcLock.withLock {
            let decoder = JSONDecoder()
            var byID: [String: PendingAttachmentItem] = [:]

            if let base = containerURL {
                let files = coordinatedListJSONFiles(in: attachmentsDirectoryURL(in: base))
                for file in files {
                    guard let data = coordinatedRead(at: file),
                          let item = try? decoder.decode(PendingAttachmentItem.self, from: data) else {
                        continue
                    }
                    byID[item.id] = item
                }
            } else {
                for entry in keychainReadAllWithPrefix(attachmentAccountPrefix) {
                    if let item = try? decoder.decode(PendingAttachmentItem.self, from: entry.data) {
                        byID[item.id] = item
                    }
                }
            }

            return byID.values.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id < rhs.id
            }
        }
    }

    @discardableResult
    public static func enqueuePendingAttachment(_ item: PendingAttachmentItem) -> Bool {
        guard isSafeFilename(item.stagedFilename),
              item.byteCount <= ScratchbufBranding.maxStagedAttachmentBytes,
              let data = try? ScratchbufCodec.makeSortedEncoder().encode(item),
              data.count <= 8_192 else {
            return false
        }

        let ok: Bool = ipcLock.withLock {
            if let base = containerURL {
                guard let filename = safeItemFilename(for: item.id) else { return false }
                let dir = attachmentsDirectoryURL(in: base)
                let target = dir.appendingPathComponent(filename, isDirectory: false)
                guard coordinatedWrite(data, to: target) else { return false }
                let stagedDir = base.appendingPathComponent("ipc/staged_attachments", isDirectory: true)
                pruneExcessFiles(
                    in: dir,
                    maxCount: ScratchbufBranding.maxPendingAttachments,
                    decodeTimestamp: { fileData in
                        (try? JSONDecoder().decode(PendingAttachmentItem.self, from: fileData))?.createdAt ?? ""
                    },
                    onPrune: { fileData in
                        if let pruned = try? JSONDecoder().decode(PendingAttachmentItem.self, from: fileData),
                           isSafeFilename(pruned.stagedFilename) {
                            coordinatedDelete(at: stagedDir.appendingPathComponent(pruned.stagedFilename, isDirectory: false))
                        }
                    }
                )
                return true
            } else {
                return keychainUpsert(data, account: "\(attachmentAccountPrefix)\(item.id)")
            }
        }

        if ok {
            postDarwinNotification(ScratchbufBranding.ipcChangedDarwinNotification)
        }
        return ok
    }

    @discardableResult
    public static func removeDrainedAttachments(
        ids: Set<String>,
        deleteStagedFiles: Bool = false
    ) -> Bool {
        guard !ids.isEmpty else { return true }
        return ipcLock.withLock {
            if let base = containerURL {
                let dir = attachmentsDirectoryURL(in: base)
                let stagedDir = base.appendingPathComponent("ipc/staged_attachments", isDirectory: true)
                for id in ids {
                    guard let filename = safeItemFilename(for: id) else { continue }
                    let metaURL = dir.appendingPathComponent(filename, isDirectory: false)
                    if deleteStagedFiles,
                       let data = coordinatedRead(at: metaURL),
                       let item = try? JSONDecoder().decode(PendingAttachmentItem.self, from: data),
                       isSafeFilename(item.stagedFilename) {
                        coordinatedDelete(at: stagedDir.appendingPathComponent(item.stagedFilename, isDirectory: false))
                    }
                    coordinatedDelete(at: metaURL)
                }
                return true
            } else {
                for id in ids {
                    keychainDelete(account: "\(attachmentAccountPrefix)\(id)")
                }
                return true
            }
        }
    }

    /// Removes orphaned binaries in `ipc/staged_attachments/` older than `minAge` (default 5 minutes)
    /// that are not referenced by any live pending attachment metadata file.
    @discardableResult
    public static func sweepOrphanedStagedAttachments(
        minAge: TimeInterval = 300,
        now: Date = Date()
    ) -> Int {
        ipcLock.withLock {
            guard let base = containerURL else { return 0 }
            let stagedDir = base.appendingPathComponent("ipc/staged_attachments", isDirectory: true)
            let fm = FileManager.default
            guard fm.fileExists(atPath: stagedDir.path) else { return 0 }

            let decoder = JSONDecoder()
            var liveStagedFilenames = Set<String>()
            let metaFiles = coordinatedListJSONFiles(in: attachmentsDirectoryURL(in: base))
            for file in metaFiles {
                if let data = coordinatedRead(at: file),
                   let item = try? decoder.decode(PendingAttachmentItem.self, from: data) {
                    liveStagedFilenames.insert(item.stagedFilename)
                }
            }

            guard let stagedItems = try? fm.contentsOfDirectory(
                at: stagedDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                return 0
            }

            let cutoff = now.addingTimeInterval(-max(0, minAge))
            var removedCount = 0
            for fileURL in stagedItems {
                let filename = fileURL.lastPathComponent
                if liveStagedFilenames.contains(filename) {
                    continue
                }
                let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .isDirectoryKey])
                let fileDate = values?.contentModificationDate ?? values?.creationDate ?? Date.distantPast
                if fileDate <= cutoff {
                    coordinatedDelete(at: fileURL)
                    removedCount += 1
                }
            }
            return removedCount
        }
    }

    // MARK: - Quick-Capture Flag (OpenScratchIntent / Control Widget)

    public static func markQuickCaptureRequested() {
        let payload = Data(ScratchbufCodec.rfc3339UTC().utf8)
        ipcLock.withLock {
            if let base = containerURL {
                _ = coordinatedWrite(payload, to: quickCaptureFileURL(in: base))
            } else {
                _ = keychainUpsert(payload, account: quickCaptureAccount)
            }
        }
        postDarwinNotification(ScratchbufBranding.quickCaptureDarwinNotification)
    }

    public static func consumeQuickCaptureRequested() -> Bool {
        ipcLock.withLock {
            if let base = containerURL {
                let flagURL = quickCaptureFileURL(in: base)
                guard FileManager.default.fileExists(atPath: flagURL.path) else {
                    return false
                }
                coordinatedDelete(at: flagURL)
                return true
            } else {
                guard keychainRead(account: quickCaptureAccount) != nil else {
                    return false
                }
                keychainDelete(account: quickCaptureAccount)
                return true
            }
        }
    }

    // MARK: - Pending Archive & Clear Command (ArchiveAndClearScratchIntent)

    @discardableResult
    public static func enqueueArchiveAndClear(
        _ command: PendingArchiveAndClearCommand = PendingArchiveAndClearCommand()
    ) -> Bool {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(command) else {
            return false
        }
        let ok: Bool = ipcLock.withLock {
            if let base = containerURL {
                return coordinatedWrite(data, to: archiveAndClearFileURL(in: base))
            }
            return keychainUpsert(data, account: archiveAndClearAccount)
        }
        if ok {
            postDarwinNotification(ScratchbufBranding.ipcChangedDarwinNotification)
        }
        return ok
    }

    /// Compares two RFC 3339 timestamps cleanly (handling fractional vs non-fractional seconds).
    public static func isTimestamp(_ lhs: String, after rhs: String) -> Bool {
        if let lDate = ScratchbufCodec.parseRFC3339(lhs),
           let rDate = ScratchbufCodec.parseRFC3339(rhs) {
            return lDate > rDate
        }
        return lhs > rhs
    }

    public static func loadPendingArchiveAndClear() -> PendingArchiveAndClearCommand? {
        ipcLock.withLock {
            if let base = containerURL {
                let url = archiveAndClearFileURL(in: base)
                guard let data = coordinatedRead(at: url) else {
                    return nil
                }
                return try? JSONDecoder().decode(PendingArchiveAndClearCommand.self, from: data)
            } else {
                guard let data = keychainRead(account: archiveAndClearAccount) else {
                    return nil
                }
                return try? JSONDecoder().decode(PendingArchiveAndClearCommand.self, from: data)
            }
        }
    }

    public static func hasPendingArchiveAndClear() -> Bool {
        loadPendingArchiveAndClear() != nil
    }

    public static func removePendingArchiveAndClear(matchingID expectedID: String? = nil) {
        ipcLock.withLock {
            if let base = containerURL {
                let url = archiveAndClearFileURL(in: base)
                if let expectedID,
                   let data = coordinatedRead(at: url),
                   let current = try? JSONDecoder().decode(PendingArchiveAndClearCommand.self, from: data),
                   current.id != expectedID {
                    return
                }
                coordinatedDelete(at: url)
            } else {
                if let expectedID,
                   let data = keychainRead(account: archiveAndClearAccount),
                   let current = try? JSONDecoder().decode(PendingArchiveAndClearCommand.self, from: data),
                   current.id != expectedID {
                    return
                }
                keychainDelete(account: archiveAndClearAccount)
            }
        }
    }

    public static func consumePendingArchiveAndClear() -> PendingArchiveAndClearCommand? {
        ipcLock.withLock {
            if let base = containerURL {
                let url = archiveAndClearFileURL(in: base)
                guard let data = coordinatedRead(at: url),
                      let cmd = try? JSONDecoder().decode(PendingArchiveAndClearCommand.self, from: data) else {
                    coordinatedDelete(at: url)
                    return nil
                }
                coordinatedDelete(at: url)
                return cmd
            } else {
                guard let data = keychainRead(account: archiveAndClearAccount) else {
                    return nil
                }
                keychainDelete(account: archiveAndClearAccount)
                return try? JSONDecoder().decode(PendingArchiveAndClearCommand.self, from: data)
            }
        }
    }

    // MARK: - Queue Cap Pruning Helpers

    private static func pruneExcessFiles(
        in dir: URL,
        maxCount: Int,
        decodeTimestamp: (Data) -> String,
        onPrune: ((Data) -> Void)? = nil
    ) {
        let files = coordinatedListJSONFiles(in: dir)
        guard files.count > maxCount else { return }
        let stamped: [(url: URL, data: Data?, timestamp: String)] = files.map { url in
            let data = coordinatedRead(at: url)
            let ts = data.map(decodeTimestamp) ?? ""
            return (url, data, ts)
        }
        let sorted = stamped.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }
        let overflow = sorted.count - maxCount
        for entry in sorted.prefix(overflow) {
            if let onPrune, let data = entry.data {
                onPrune(data)
            }
            coordinatedDelete(at: entry.url)
        }
    }

    private static func pruneExcessKeychainItems(
        prefix: String,
        maxCount: Int,
        decodeTimestamp: (Data) -> String
    ) {
        let rows = keychainReadAllWithPrefix(prefix)
        guard rows.count > maxCount else { return }
        let stamped = rows.map { row in
            (account: row.account, timestamp: decodeTimestamp(row.data))
        }
        let sorted = stamped.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.account < rhs.account
        }
        let overflow = sorted.count - maxCount
        for entry in sorted.prefix(overflow) {
            keychainDelete(account: entry.account)
        }
    }

    // MARK: - Pure Preview & Full Buffer Composition

    /// Pure preview composition across a snapshot, undrained appends, optimistic checkbox toggles,
    /// and any pending `ArchiveAndClearScratchIntent` command.
    public static func composePreviewItems(
        snapshot: SharedBufferSnapshot?,
        pendingAppends: [PendingAppendItem],
        pendingToggles: [PendingCheckboxToggle],
        pendingArchiveAndClear: PendingArchiveAndClearCommand? = nil,
        maxLines: Int = 24
    ) -> (items: [SharedPreviewLine], totalLineCount: Int, themeID: ScratchbufThemeID, oledBlack: Bool, isEmpty: Bool, isPrivacyLocked: Bool) {
        let isPrivacyLocked = snapshot?.isPrivacyLocked ?? false
        if isPrivacyLocked {
            return (
                items: [],
                totalLineCount: 0,
                themeID: snapshot?.themeID ?? .auto,
                oledBlack: snapshot?.oledBlack ?? false,
                isEmpty: true,
                isPrivacyLocked: true
            )
        }
        let cap = max(1, maxLines)
        let drained = Set(snapshot?.lastDrainedAppendIDs ?? [])
        let pending = pendingAppends.filter { item in
            guard !drained.contains(item.id) else { return false }
            if let clearCmd = pendingArchiveAndClear {
                return isTimestamp(item.createdAt, after: clearCmd.createdAt)
            }
            return true
        }
        let effectiveToggles: [PendingCheckboxToggle]
        if let clearCmd = pendingArchiveAndClear {
            effectiveToggles = pendingToggles.filter { isTimestamp($0.createdAt, after: clearCmd.createdAt) }
        } else {
            effectiveToggles = pendingToggles
        }

        let baseTotalLineCount: Int
        let baseIsEmpty: Bool
        var items: [SharedPreviewLine]
        if pendingArchiveAndClear != nil {
            items = []
            baseTotalLineCount = 0
            baseIsEmpty = true
        } else if let snapshotItems = snapshot?.tailLineItems {
            items = snapshotItems
            baseTotalLineCount = snapshot?.totalLineCount ?? snapshotItems.count
            baseIsEmpty = snapshot?.isEmpty ?? snapshotItems.isEmpty
        } else if let tailLines = snapshot?.tailLines {
            let baseIndex = max(0, (snapshot?.totalLineCount ?? tailLines.count) - tailLines.count)
            items = tailLines.enumerated().map { offset, line in
                SharedPreviewLine(lineIndex: baseIndex + offset, rawLine: line)
            }
            baseTotalLineCount = snapshot?.totalLineCount ?? tailLines.count
            baseIsEmpty = snapshot?.isEmpty ?? tailLines.isEmpty
        } else {
            items = []
            baseTotalLineCount = 0
            baseIsEmpty = true
        }

        // Apply pending widget checkbox toggles optimistically so taps reflect immediately.
        for toggle in effectiveToggles {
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
            let updatedText = ScratchbufCodec.stripTrailingCR(parsed.toggledLine)
            items[idx] = SharedPreviewLine(
                lineIndex: current.lineIndex,
                text: updatedText,
                lineHash: ScratchbufCodec.checkboxLineHash(for: updatedText),
                checkboxState: toggle.targetChecked
            )
        }

        var nextLineIndex = max((items.last.map { $0.lineIndex + 1 } ?? 0), baseTotalLineCount)
        var addedLineCount = 0
        for appendItem in pending {
            let split = appendItem.text
                .components(separatedBy: .newlines)
                .map { ScratchbufCodec.stripTrailingCR($0) }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            for line in split {
                items.append(
                    SharedPreviewLine(
                        lineIndex: nextLineIndex,
                        text: line,
                        lineHash: ScratchbufCodec.checkboxLineHash(for: line),
                        checkboxState: nil
                    )
                )
                nextLineIndex += 1
                addedLineCount += 1
            }
        }

        let tail = Array(items.suffix(cap))
        let totalCount = baseTotalLineCount + addedLineCount
        let empty = tail.isEmpty && baseIsEmpty && pending.isEmpty
        return (
            items: tail,
            totalLineCount: max(totalCount, tail.count),
            themeID: snapshot?.themeID ?? .auto,
            oledBlack: snapshot?.oledBlack ?? false,
            isEmpty: empty,
            isPrivacyLocked: false
        )
    }

    /// Compose structured live preview items across `snapshot`, undrained `appends`,
    /// optimistic `toggles`, and any pending `archive_and_clear` command for interactive Home Screen widgets.
    public static func composedPreviewItems(
        maxLines: Int = 24
    ) -> (items: [SharedPreviewLine], totalLineCount: Int, themeID: ScratchbufThemeID, oledBlack: Bool, isEmpty: Bool, isPrivacyLocked: Bool) {
        let snapshot = loadSnapshot()
        let pendingAppends = loadPendingAppends().items
        let pendingToggles = readPendingCheckboxToggles()
        let pendingArchiveAndClear = loadPendingArchiveAndClear()
        return composePreviewItems(
            snapshot: snapshot,
            pendingAppends: pendingAppends,
            pendingToggles: pendingToggles,
            pendingArchiveAndClear: pendingArchiveAndClear,
            maxLines: maxLines
        )
    }

    /// Compose live preview lines across `snapshot` + undrained `appends`
    /// + optimistic `toggles`, returning the latest (bottom) lines.
    public static func composedPreviewLines(
        maxLines: Int = 24
    ) -> (lines: [String], totalLineCount: Int, themeID: ScratchbufThemeID, oledBlack: Bool, isEmpty: Bool, isPrivacyLocked: Bool) {
        let composed = composedPreviewItems(maxLines: maxLines)
        return (
            lines: composed.items.map(\.text),
            totalLineCount: composed.totalLineCount,
            themeID: composed.themeID,
            oledBlack: composed.oledBlack,
            isEmpty: composed.isEmpty,
            isPrivacyLocked: composed.isPrivacyLocked
        )
    }

    /// Compose the live full buffer from `full_buffer.txt` (falling back to snapshot tail lines),
    /// honoring any pending `ArchiveAndClearScratchIntent` command, undrained checkbox toggles,
    /// and undrained appends for `ReadScratchIntent` and `SearchScratchIntent`.
    public static func composedFullBufferText() -> String {
        let snapshot = loadSnapshot()
        if snapshot?.isPrivacyLocked == true {
            return ""
        }
        let pendingArchiveAndClear = loadPendingArchiveAndClear()

        var text: String
        if pendingArchiveAndClear != nil {
            text = ""
        } else if let mirror = loadFullBufferMirror() {
            text = mirror
        } else if let items = snapshot?.tailLineItems {
            text = items.map(\.text).joined(separator: "\n")
        } else if let lines = snapshot?.tailLines {
            text = lines.joined(separator: "\n")
        } else {
            text = ""
        }

        let allToggles = readPendingCheckboxToggles()
        let pendingToggles: [PendingCheckboxToggle]
        if let clearCmd = pendingArchiveAndClear {
            pendingToggles = allToggles.filter { isTimestamp($0.createdAt, after: clearCmd.createdAt) }
        } else {
            pendingToggles = allToggles
        }
        if !pendingToggles.isEmpty, !text.isEmpty {
            var lines = text.components(separatedBy: "\n")
            var modified = false
            for toggle in pendingToggles {
                guard lines.indices.contains(toggle.lineIndex) else { continue }
                let currentLine = lines[toggle.lineIndex]
                guard ScratchbufCodec.checkboxLineHash(for: currentLine) == toggle.lineHash else { continue }
                guard let parsed = ScratchbufCodec.parseCheckboxLine(currentLine),
                      parsed.checked != toggle.targetChecked else {
                    continue
                }
                lines[toggle.lineIndex] = parsed.toggledLine
                modified = true
            }
            if modified {
                text = lines.joined(separator: "\n")
            }
        }

        let drained = Set(snapshot?.lastDrainedAppendIDs ?? [])
        let pendingAppends = loadPendingAppends().items
            .filter { !drained.contains($0.id) }
            .filter { item in
                guard let clearCmd = pendingArchiveAndClear else { return true }
                return isTimestamp(item.createdAt, after: clearCmd.createdAt)
            }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if !pendingAppends.isEmpty {
            let joined = pendingAppends.joined(separator: "\n\n")
            let sep = text.isEmpty ? "" : (text.hasSuffix("\n") ? "\n" : "\n\n")
            text += sep + joined
        }

        return text
    }
}
