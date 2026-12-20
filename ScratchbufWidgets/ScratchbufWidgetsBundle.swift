// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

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
