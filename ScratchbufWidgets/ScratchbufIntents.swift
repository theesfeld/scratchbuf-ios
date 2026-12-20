// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import ActivityKit
import AppIntents
import Foundation
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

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
            sourceTarget: .siriIntent,
            contentKind: .plainText,
            text: cleaned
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
        let spoken = preview.lines.prefix(5).joined(separator: ". ")
        return .result(
            value: body,
            dialog: IntentDialog(stringLiteral: spoken)
        )
    }
}

// MARK: - Dynamic Island Quick-Pin Live Activity Intents

public struct CopyPinnedSnippetIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Copy Pinned *scratch* Line"
    public static let description = IntentDescription(
        "Copy the pinned *scratch* line from the Dynamic Island to your clipboard."
    )
    public static let supportedModes: IntentModes = .background

    public init() {}

    public func perform() async throws -> some IntentResult {
        let running = Activity<ScratchbufPinAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        let textToCopy: String
        if let first = running.first {
            textToCopy = first.content.state.pinnedText
        } else {
            textToCopy = ScratchbufKeychainStore.loadSnapshot()?.pinnedLine ?? ""
        }
        guard !textToCopy.isEmpty else { return .result() }

        #if canImport(UIKit)
        await MainActor.run {
            UIPasteboard.general.string = textToCopy
        }
        #endif

        for activity in running {
            var updated = activity.content.state
            updated.didCopy = true
            await activity.update(ActivityContent(state: updated, staleDate: activity.content.staleDate))
        }

        if !running.isEmpty {
            try? await Task.sleep(for: .milliseconds(1500))
            for activity in Activity<ScratchbufPinAttributes>.activities
            where activity.activityState == .active || activity.activityState == .stale {
                var cleared = activity.content.state
                if cleared.didCopy {
                    cleared.didCopy = false
                    await activity.update(ActivityContent(state: cleared, staleDate: activity.content.staleDate))
                }
            }
        }

        return .result()
    }
}

public struct DismissPinnedSnippetIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Dismiss Pinned *scratch* Line"
    public static let description = IntentDescription(
        "Dismiss the active *scratch* Dynamic Island Quick-Pin."
    )
    public static let supportedModes: IntentModes = .background

    public init() {}

    public func perform() async throws -> some IntentResult {
        for activity in Activity<ScratchbufPinAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        if let snap = ScratchbufKeychainStore.loadSnapshot(), snap.pinnedLine != nil {
            let cleared = ScratchbufKeychainStore.loadSnapshot().map {
                ScratchbufKeychainSnapshot(
                    bufferSHA256: $0.bufferSHA256,
                    bufferRevision: $0.bufferRevision,
                    topLines: $0.topLines,
                    pinnedLine: nil,
                    pinnedLineIndex: nil,
                    pinnedAt: nil,
                    themeID: $0.themeID,
                    oledBlack: $0.oledBlack,
                    totalLines: $0.totalLines,
                    totalWords: $0.totalWords,
                    totalChars: $0.totalChars,
                    isTruncated: $0.isTruncated,
                    markdownEnabled: $0.markdownEnabled,
                    orgModeEnabled: $0.orgModeEnabled,
                    lastDrainedAppendIDs: $0.lastDrainedAppendIDs
                )
            }
            if let cleared {
                ScratchbufKeychainStore.saveSnapshot(cleared)
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
        return .result()
    }
}
