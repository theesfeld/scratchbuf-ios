// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AppIntents
import Foundation
import WidgetKit

// MARK: - Append to *scratch* (Siri, Shortcuts, Spotlight — App-Only)

public struct AppendToScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Append to *scratch*"
    public static let description = IntentDescription(
        "Append plain text, a task checkbox, or a timestamped note to your persistent *scratch* buffer without opening the app."
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(
        title: "Text",
        description: "Plain text to append to *scratch*."
    )
    public var text: String

    @Parameter(
        title: "As Checkbox",
        description: "Prefix appended lines with a Markdown task checkbox (- [ ]).",
        default: false
    )
    public var asCheckbox: Bool

    @Parameter(
        title: "Include Timestamp",
        description: "Prefix the note with the current local date and time.",
        default: false
    )
    public var includeTimestamp: Bool

    public static var parameterSummary: some ParameterSummary {
        Summary("Append \(\.$text) to *scratch*") {
            \.$asCheckbox
            \.$includeTimestamp
        }
    }

    public init() {}

    public init(text: String, asCheckbox: Bool = false, includeTimestamp: Bool = false) {
        self.text = text
        self.asCheckbox = asCheckbox
        self.includeTimestamp = includeTimestamp
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw ScratchbufIntentError.emptyText
        }

        let formatted = Self.formatPayload(
            cleaned,
            asCheckbox: asCheckbox,
            includeTimestamp: includeTimestamp
        )

        let item = PendingAppendItem(
            text: formatted,
            source: .siriIntent
        )
        guard ScratchbufIPCStore.enqueueAppend(item) else {
            throw ScratchbufIntentError.saveFailed
        }

        WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)

        return .result(
            value: item.text,
            dialog: IntentDialog("Appended to *scratch*.")
        )
    }

    private static func formatPayload(
        _ cleaned: String,
        asCheckbox: Bool,
        includeTimestamp: Bool
    ) -> String {
        let stamp = includeTimestamp ? localTimestampTag() : nil
        if asCheckbox {
            var appliedStamp = false
            let lines = cleaned.components(separatedBy: .newlines).map { rawLine -> String in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return rawLine }
                let hasCheckbox = ScratchbufCodec.parseCheckboxLine(rawLine) != nil
                if let stamp, !appliedStamp {
                    appliedStamp = true
                    return hasCheckbox ? "\(rawLine) \(stamp)" : "- [ ] \(stamp) \(trimmed)"
                }
                return hasCheckbox ? rawLine : "- [ ] \(trimmed)"
            }
            return lines.joined(separator: "\n")
        }
        if let stamp {
            return "\(stamp) \(cleaned)"
        }
        return cleaned
    }

    private static func localTimestampTag(for date: Date = Date()) -> String {
        let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        let hh = comps.hour ?? 0
        let mm = comps.minute ?? 0
        return String(format: "[%04d-%02d-%02d %02d:%02d]", y, m, d, hh, mm)
    }
}

// MARK: - Read *scratch* (Full Buffer Mirror + Pending IPC — App-Only)

public struct ReadScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Read *scratch*"
    public static let description = IntentDescription(
        "Return the full text of your persistent *scratch* buffer."
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard !(UserDefaults.standard.bool(forKey: "scratchbuf.biometricLockEnabled") || ScratchbufIPCStore.isPrivacyLocked) else {
            throw ScratchbufIntentError.privacyLocked
        }
        let fullText = ScratchbufIPCStore.composedFullBufferText()
        let nonEmptyLines = fullText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if nonEmptyLines.isEmpty {
            return .result(
                value: "",
                dialog: IntentDialog("Your *scratch* buffer is empty.")
            )
        }

        let spoken = nonEmptyLines.suffix(5).joined(separator: ". ")
        return .result(
            value: fullText,
            dialog: IntentDialog(stringLiteral: spoken)
        )
    }
}

// MARK: - Evaluate Math in *scratch* (Rust Core Engine — App-Only)

public struct EvaluateMathIntent: AppIntent {
    public static let title: LocalizedStringResource = "Evaluate Math in *scratch*"
    public static let description = IntentDescription(
        "Evaluate an arithmetic expression, percentage, or unit conversion using the *scratch* math engine."
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "Expression",
        description: "Math expression, percentage, or unit conversion (for example, '15% of $240' or '60 mph to km/h')."
    )
    public var expression: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Evaluate \(\.$expression) in *scratch*")
    }

    public init() {}

    public init(expression: String) {
        self.expression = expression
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ScratchbufIntentError.emptyExpression
        }

        var lines = trimmed.components(separatedBy: .newlines)
        if let lastIdx = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let lastTrimmed = lines[lastIdx].trimmingCharacters(in: .whitespaces)
            if !lastTrimmed.hasSuffix("=") {
                lines[lastIdx] = lastTrimmed + "="
            }
        }
        let evalInput = lines.joined(separator: "\n")

        let analysis = ScratchbufBridge().analyze(
            text: evalInput,
            options: ScratchbufAnalyzeOptionsDTO(
                markdownEnabled: false,
                orgModeEnabled: false,
                ghostMathEnabled: true
            )
        )

        guard let ghost = analysis.ghosts.last else {
            throw ScratchbufIntentError.evaluationFailed
        }

        return .result(
            value: ghost.formattedResult,
            dialog: IntentDialog(stringLiteral: ghost.displayBadgeText)
        )
    }
}

// MARK: - Search *scratch* (Full Buffer Mirror — App-Only)

public struct SearchScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Search *scratch*"
    public static let description = IntentDescription(
        "Search lines in your persistent *scratch* buffer for matching text."
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(
        title: "Query",
        description: "Text to search for in *scratch* (case-insensitive)."
    )
    public var query: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Search *scratch* for \(\.$query)")
    }

    public init() {}

    public init(query: String) {
        self.query = query
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard !(UserDefaults.standard.bool(forKey: "scratchbuf.biometricLockEnabled") || ScratchbufIPCStore.isPrivacyLocked) else {
            throw ScratchbufIntentError.privacyLocked
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            throw ScratchbufIntentError.emptyQuery
        }

        let fullText = ScratchbufIPCStore.composedFullBufferText()
        let matches = fullText
            .components(separatedBy: .newlines)
            .map { ScratchbufCodec.stripTrailingCR($0) }
            .filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }

        if matches.isEmpty {
            return .result(
                value: "",
                dialog: IntentDialog("No matches for \"\(trimmedQuery)\" in *scratch*.")
            )
        }

        let count = matches.count
        let joined = matches.joined(separator: "\n")
        let preview = matches.prefix(3).joined(separator: ". ")
        let noun = count == 1 ? "line" : "lines"
        return .result(
            value: joined,
            dialog: IntentDialog("Found \(count) \(noun) matching \"\(trimmedQuery)\": \(preview)")
        )
    }
}

// MARK: - Archive & Clear *scratch* (Durable Queued IPC Command — App-Only)

public struct ArchiveAndClearScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Archive & Clear *scratch*"
    public static let description = IntentDescription(
        "Save a snapshot of your current *scratch* buffer to Archives and clear it."
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !(UserDefaults.standard.bool(forKey: "scratchbuf.biometricLockEnabled") || ScratchbufIPCStore.isPrivacyLocked) else {
            throw ScratchbufIntentError.privacyLocked
        }
        guard ScratchbufIPCStore.enqueueArchiveAndClear() else {
            throw ScratchbufIntentError.saveFailed
        }
        WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
        return .result(
            dialog: IntentDialog("Queued archive and clear for *scratch*.")
        )
    }
}
