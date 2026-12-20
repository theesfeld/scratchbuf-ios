// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI

@main
struct ScratchbufApp: App {
    @State private var preferences: ScratchbufPreferences
    @State private var store: ScratchbufStore
    private let haptics: HapticsEngine

    init() {
        let prefs = ScratchbufPreferences()
        let hapticsEngine = HapticsEngine(preferences: prefs)
        let bufferStore = ScratchbufStore()
        bufferStore.reanalyze(preferences: prefs)
        _preferences = State(initialValue: prefs)
        _store = State(initialValue: bufferStore)
        self.haptics = hapticsEngine
    }

    var body: some Scene {
        WindowGroup {
            ScratchbufSceneContainer(
                store: store,
                preferences: preferences,
                haptics: haptics
            )
        }
    }
}

private struct ScratchbufSceneContainer: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScratchbufRootView(
            store: store,
            preferences: preferences,
            haptics: haptics
        )
        .onAppear {
            haptics.prepare()
            _ = store.drainKeychainAppendQueue(preferences: preferences)
            store.syncWithLinkedFile(preferences: preferences)
            store.reanalyze(preferences: preferences)
            store.publishKeychainSnapshot(preferences: preferences)
            AppIconManager.syncIfNeeded(theme: preferences.themeID, matchIconToTheme: preferences.matchIconToTheme)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                _ = store.drainKeychainAppendQueue(preferences: preferences)
                store.syncWithLinkedFile(preferences: preferences)
                store.reanalyze(preferences: preferences)
            case .inactive, .background:
                store.flushPersistence(preferences: preferences)
                if phase == .background {
                    haptics.stopAudio()
                }
            @unknown default:
                break
            }
        }
        .onOpenURL { url in
            store.handleDeepLink(url, preferences: preferences)
        }
    }
}
