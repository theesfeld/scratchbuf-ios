// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import AppIntents
import SwiftUI
import WidgetKit

/// iOS 26 Control Center, Lock Screen, and Action Button control for instant `*scratch*` open.
struct ScratchbufControlWidget: ControlWidget {
    static let kind = "com.theesfeld.scratchbuf.control.open"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenScratchIntent()) {
                Label("*scratch*", systemImage: "asterisk")
            }
        }
        .displayName("Open *scratch*")
        .description("Jump straight into your persistent *scratch* buffer from Control Center, Lock Screen, or Action Button.")
    }
}
