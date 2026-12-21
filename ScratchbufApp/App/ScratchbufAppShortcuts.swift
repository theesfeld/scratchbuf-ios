// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AppIntents

/// App-only Siri & Shortcuts registration (kept out of Widget extension to satisfy `appintentsmetadataprocessor`).
public struct ScratchbufAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenScratchIntent(),
            phrases: [
                "Open \(.applicationName)",
                "Open my scratch buffer in \(.applicationName)",
            ],
            shortTitle: "Open *scratch*",
            systemImageName: "doc.plaintext"
        )
        AppShortcut(
            intent: AppendToScratchIntent(),
            phrases: [
                "Append to \(.applicationName)",
                "Add a note to \(.applicationName)",
            ],
            shortTitle: "Append to *scratch*",
            systemImageName: "plus.square.on.square"
        )
        AppShortcut(
            intent: ReadScratchIntent(),
            phrases: [
                "Read \(.applicationName)",
                "What's in \(.applicationName)",
            ],
            shortTitle: "Read *scratch*",
            systemImageName: "text.alignleft"
        )
        AppShortcut(
            intent: EvaluateMathIntent(),
            phrases: [
                "Calculate in \(.applicationName)",
                "Evaluate math in \(.applicationName)",
            ],
            shortTitle: "Evaluate Math",
            systemImageName: "function"
        )
    }
}
