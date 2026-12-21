// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class HapticsEngine {
    private let preferences: ScratchbufPreferences
    #if canImport(UIKit)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let selectionGen = UISelectionFeedbackGenerator()
    private let notificationGen = UINotificationFeedbackGenerator()
    #endif

    public var isEnabled: Bool {
        preferences.hapticsEnabled
    }

    public init(preferences: ScratchbufPreferences) {
        self.preferences = preferences
    }

    public func prepare() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        lightImpact.prepare()
        mediumImpact.prepare()
        selectionGen.prepare()
        notificationGen.prepare()
        #endif
    }

    public func subtleTap() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        lightImpact.impactOccurred(intensity: 0.72)
        #endif
    }

    public func foldCycle() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        selectionGen.selectionChanged()
        #endif
    }

    public func commitSuccess() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        mediumImpact.impactOccurred(intensity: 0.65)
        #endif
    }

    public func warning() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        notificationGen.notificationOccurred(.warning)
        #endif
    }
}
