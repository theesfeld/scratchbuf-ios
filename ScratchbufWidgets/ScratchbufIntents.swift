// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AppIntents
import Foundation
import WidgetKit

// MARK: - Intent Errors

public enum ScratchbufIntentError: Error, Sendable, CustomLocalizedStringResourceConvertible {
    case emptyText
    case saveFailed

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyText:
            return "Please provide text to append to *scratch*."
        case .saveFailed:
            return "Could not queue text for *scratch*."
        }
    }
}

// MARK: - Open *scratch* (Control Center, Lock Screen, Action Button, Siri)

public struct OpenScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open *scratch*"
    public static let description = IntentDescription(
        "Open your persistent *scratch* buffer ready to type."
    )
    public static let supportedModes: IntentModes = .foreground
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    public init() {}

    public func perform() async throws -> some IntentResult {
        .result()
    }
}

// MARK: - Append to *scratch* (Siri, Shortcuts, Spotlight)

public struct AppendToScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Append to *scratch*"
    public static let description = IntentDescription(
        "Append a line of plain text to your persistent *scratch* buffer without opening the app."
    )
    public static let supportedModes: IntentModes = .background

    @Parameter(
        title: "Text",
        description: "Plain text to append to *scratch*."
    )
    public var text: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Append \(\.$text) to *scratch*")
    }

    public init() {}

    public init(text: String) {
        self.text = text
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw ScratchbufIntentError.emptyText
        }

        let item = PendingAppendItem(
            text: cleaned,
            source: .siriIntent
        )
        guard ScratchbufKeychainStore.enqueueAppend(item) else {
            throw ScratchbufIntentError.saveFailed
        }

        WidgetCenter.shared.reloadAllTimelines()

        return .result(
            value: cleaned,
            dialog: IntentDialog("Appended to *scratch*.")
        )
    }
}

// MARK: - Read *scratch* (Siri & Shortcuts)

public struct ReadScratchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Read *scratch*"
    public static let description = IntentDescription(
        "Return the latest lines from your persistent *scratch* buffer."
    )
    public static let supportedModes: IntentModes = .background

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let preview = ScratchbufKeychainStore.composedPreviewLines()
        if preview.lines.isEmpty {
            return .result(
                value: "",
                dialog: IntentDialog("Your *scratch* buffer is empty.")
            )
        }
        let body = preview.lines.joined(separator: "\n")
        let spoken = preview.lines.suffix(5).joined(separator: ". ")
        return .result(
            value: body,
            dialog: IntentDialog(stringLiteral: spoken)
        )
    }
}

// MARK: - Interactive Widget Checkbox Toggle (Background WidgetKit Intent)

public struct ToggleScratchCheckboxIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Checkbox in *scratch*"
    public static let description = IntentDescription(
        "Toggle a Markdown or Org checkbox line in your persistent *scratch* buffer directly from a Home Screen widget."
    )
    public static let supportedModes: IntentModes = .background
    public static let isDiscoverable: Bool = false

    @Parameter(title: "Line Index")
    public var lineIndex: Int

    @Parameter(title: "Line Hash")
    public var lineHash: String

    @Parameter(title: "Checked")
    public var targetChecked: Bool

    public init() {}

    public init(lineIndex: Int, lineHash: String, targetChecked: Bool) {
        self.lineIndex = lineIndex
        self.lineHash = lineHash
        self.targetChecked = targetChecked
    }

    public func perform() async throws -> some IntentResult {
        let toggle = PendingCheckboxToggle(
            lineIndex: lineIndex,
            lineHash: lineHash,
            targetChecked: targetChecked
        )
        _ = ScratchbufKeychainStore.enqueueCheckboxToggle(toggle)
        WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
        return .result()
    }
}
