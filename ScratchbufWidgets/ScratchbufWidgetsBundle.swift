// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI
import WidgetKit

@main
struct ScratchbufWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ScratchbufPreviewWidget()
        ScratchbufControlWidget()
        ScratchbufLiveActivity()
    }
}
