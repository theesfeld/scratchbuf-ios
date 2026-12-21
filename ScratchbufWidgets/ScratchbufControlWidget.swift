// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AppIntents
import SwiftUI
import WidgetKit

/// iOS 26 Control Center, Lock Screen, and Action Button control for instant `*scratch*` open.
struct ScratchbufControlWidget: ControlWidget {
    static let kind = ScratchbufBranding.controlWidgetKind

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenScratchIntent()) {
                Label("*scratch*", systemImage: "doc.plaintext")
            }
        }
        .displayName("Open *scratch*")
        .description("Jump straight into your persistent *scratch* buffer from Control Center, Lock Screen, or Action Button.")
    }
}
