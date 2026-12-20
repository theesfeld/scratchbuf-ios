// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class HapticsEngine {
    private let preferences: ScratchbufPreferences
    private let sound: SoundEngine
    #if canImport(UIKit)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let selectionGen = UISelectionFeedbackGenerator()
    private let notificationGen = UINotificationFeedbackGenerator()
    #endif

    public init(preferences: ScratchbufPreferences, sound: SoundEngine = SoundEngine()) {
        self.preferences = preferences
        self.sound = sound
    }

    public func prepare() {
        #if canImport(UIKit)
        lightImpact.prepare()
        selectionGen.prepare()
        #endif
    }

    public func subtleTap() {
        sound.playClick(style: preferences.keyAcoustics)
        guard preferences.hapticsEnabled else { return }
        #if canImport(UIKit)
        lightImpact.impactOccurred(intensity: 0.72)
        #endif
    }

    public func foldCycle() {
        sound.playClick(style: preferences.keyAcoustics)
        guard preferences.hapticsEnabled else { return }
        #if canImport(UIKit)
        selectionGen.selectionChanged()
        #endif
    }

    public func commitSuccess() {
        sound.playClick(style: preferences.keyAcoustics)
        guard preferences.hapticsEnabled else { return }
        #if canImport(UIKit)
        mediumImpact.impactOccurred(intensity: 0.65)
        #endif
    }

    public func stopAudio() {
        sound.stop()
    }

    public func warning() {
        guard preferences.hapticsEnabled else { return }
        #if canImport(UIKit)
        notificationGen.notificationOccurred(.warning)
        #endif
    }
}
