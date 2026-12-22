// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AppIntents
import Foundation
import WidgetKit

// MARK: - Shared Intent Errors

public enum ScratchbufIntentError: Error, Sendable, CustomLocalizedStringResourceConvertible {
    case emptyText
    case saveFailed
    case emptyExpression
    case evaluationFailed
    case emptyQuery
    case privacyLocked

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyText:
            return "Please provide text to append to *scratch*."
        case .saveFailed:
            return "Could not queue update for *scratch*."
        case .emptyExpression:
            return "Please provide a math expression to evaluate."
        case .evaluationFailed:
            return "Could not evaluate that expression in *scratch*."
        case .emptyQuery:
            return "Please provide search text for *scratch*."
        case .privacyLocked:
            return "*scratch* is locked. Open and unlock the app first."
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
        ScratchbufIPCStore.markQuickCaptureRequested()
        return .result()
    }
}

// MARK: - Interactive Widget Checkbox Toggle (Background WidgetKit Intent)

public struct ToggleScratchCheckboxIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Checkbox in *scratch*"
    public static let description = IntentDescription(
        "Toggle a Markdown or Org checkbox line in your persistent *scratch* buffer directly from a Home Screen widget."
    )
    public static let supportedModes: IntentModes = .background
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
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
        guard !ScratchbufIPCStore.isPrivacyLocked else {
            throw ScratchbufIntentError.privacyLocked
        }
        let toggle = PendingCheckboxToggle(
            lineIndex: lineIndex,
            lineHash: lineHash,
            targetChecked: targetChecked
        )
        guard ScratchbufIPCStore.enqueueCheckboxToggle(toggle) else {
            throw ScratchbufIntentError.saveFailed
        }
        WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
        return .result()
    }
}
