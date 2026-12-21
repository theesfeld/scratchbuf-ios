// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
public final class ScratchbufQuickActionRouter {
    public static let shared = ScratchbufQuickActionRouter()

    public enum Action: String, Sendable, Equatable {
        case jumpToBottom = "com.theesfeld.scratchbuf.shortcut.bottom"
        case find = "com.theesfeld.scratchbuf.shortcut.find"
    }

    public var pendingAction: Action?

    private init() {}

    @discardableResult
    public func handle(shortcutType: String) -> Bool {
        guard let action = Action(rawValue: shortcutType) else {
            return false
        }
        pendingAction = action
        return true
    }

    public func consumePendingAction() -> Action? {
        defer { pendingAction = nil }
        return pendingAction
    }
}

@MainActor
final class ScratchbufSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem {
            _ = ScratchbufQuickActionRouter.shared.handle(shortcutType: shortcutItem.type)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let handled = ScratchbufQuickActionRouter.shared.handle(shortcutType: shortcutItem.type)
        completionHandler(handled)
    }
}

@MainActor
final class ScratchbufAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let shortcutItem = options.shortcutItem {
            _ = ScratchbufQuickActionRouter.shared.handle(shortcutType: shortcutItem.type)
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = ScratchbufSceneDelegate.self
        return config
    }
}

@main
struct ScratchbufApp: App {
    @UIApplicationDelegateAdaptor(ScratchbufAppDelegate.self) private var appDelegate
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
                haptics: haptics,
                quickActionRouter: ScratchbufQuickActionRouter.shared
            )
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    store.requestOpenSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(after: .newItem) {
                Button("Archive Snapshots…") {
                    store.requestOpenArchives()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])

                Button("Export File…") {
                    store.requestExport()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.bufferText.isEmpty)
            }

            CommandMenu(ScratchbufBranding.appDisplayName) {
                Button("Find in Buffer…") {
                    store.requestFind()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store.bufferText.isEmpty)

                Button("Jump to Bottom") {
                    store.requestJumpToBottom()
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(store.bufferText.isEmpty)

                Divider()

                Button("Collapse All") {
                    haptics.foldCycle()
                    store.collapseAllOrgHeadings(preferences: preferences)
                }
                .disabled(!preferences.orgModeEnabled || !store.hasFoldableOrgHeadings)

                Button("Expand All") {
                    haptics.foldCycle()
                    store.expandAllOrgHeadings(preferences: preferences)
                }
                .disabled(!preferences.orgModeEnabled || store.foldState.foldedHeadings.isEmpty)

                Divider()

                Button("Clear Buffer", role: .destructive) {
                    haptics.warning()
                    store.clearBufferWithAutoArchive(preferences: preferences)
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(store.bufferText.isEmpty)
            }
        }
    }
}

private struct ScratchbufSceneContainer: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let quickActionRouter: ScratchbufQuickActionRouter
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
            store.publishKeychainSnapshot(preferences: preferences, reloadWidgets: false)
            dispatchPendingQuickActionIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                _ = store.drainKeychainAppendQueue(preferences: preferences)
                store.syncWithLinkedFile(preferences: preferences)
                store.reanalyze(preferences: preferences)
                dispatchPendingQuickActionIfNeeded()
            case .inactive, .background:
                store.flushPersistence(preferences: preferences, reloadWidgets: true)
            @unknown default:
                break
            }
        }
        .onChange(of: quickActionRouter.pendingAction) { _, _ in
            dispatchPendingQuickActionIfNeeded()
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            store.openSpotlightActivity(activity)
        }
        .onOpenURL { url in
            store.handleDeepLink(url, preferences: preferences)
        }
    }

    private func dispatchPendingQuickActionIfNeeded() {
        guard let action = quickActionRouter.consumePendingAction() else {
            return
        }
        switch action {
        case .jumpToBottom:
            store.requestJumpToBottom()
        case .find:
            store.requestFind()
        }
    }
}
