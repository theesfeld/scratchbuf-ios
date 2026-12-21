// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
import Observation
import os
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
public final class ScratchbufQuickActionRouter {
    public static let shared = ScratchbufQuickActionRouter()

    public enum Action: String, Sendable, Equatable {
        case jumpToBottom = "com.theesfeld.scratchbuf.shortcut.bottom"
        case find = "com.theesfeld.scratchbuf.shortcut.find"
        case pasteAppend = "com.theesfeld.scratchbuf.quickaction.paste_append"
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

#if canImport(UIKit)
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
        // Cold-launch shortcutItem is dispatched exclusively in `ScratchbufSceneDelegate.scene(_:willConnectTo:options:)`
        // to avoid duplicate execution.
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = ScratchbufSceneDelegate.self
        return config
    }
}

/// Swift-6-safe wrapper around `UIApplication.beginBackgroundTask` guaranteeing single completion.
private final class SceneBackgroundTaskBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int>(initialState: UIBackgroundTaskIdentifier.invalid.rawValue)

    @MainActor
    init(name: String) {
        let box = self
        let id = UIApplication.shared.beginBackgroundTask(withName: name) {
            box.end()
        }
        lock.withLock { $0 = id.rawValue }
    }

    func end() {
        let rawID = lock.withLock { current -> Int in
            let previous = current
            current = UIBackgroundTaskIdentifier.invalid.rawValue
            return previous
        }
        guard rawID != UIBackgroundTaskIdentifier.invalid.rawValue else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: rawID))
        }
    }
}
#endif

@main
struct ScratchbufApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(ScratchbufAppDelegate.self) private var appDelegate
    #endif
    @State private var preferences: ScratchbufPreferences
    @State private var store: ScratchbufStore
    @State private var importTriggerID: Int = 0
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
                quickActionRouter: ScratchbufQuickActionRouter.shared,
                importTriggerID: importTriggerID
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

                Button("Import File…") {
                    importTriggerID &+= 1
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("Export File…") {
                    store.requestExport()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!store.hasBufferText)
            }

            CommandMenu(ScratchbufBranding.appDisplayName) {
                Button("Find in Buffer…") {
                    store.requestFind()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!store.hasBufferText)

                Button("Jump to Bottom") {
                    store.requestJumpToBottom()
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(!store.hasBufferText)

                Button("Insert Timestamp") {
                    haptics.subtleTap()
                    store.insertTimestamp(preferences: preferences)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("Collapse All Headings") {
                    haptics.foldCycle()
                    store.setAllFoldVisibilities(.folded, preferences: preferences)
                }
                .disabled(!store.hasFoldableHeadings || !store.isAnyHeadingExpanded)

                Button("Expand All Headings") {
                    haptics.foldCycle()
                    store.setAllFoldVisibilities(.expanded, preferences: preferences)
                }
                .disabled(!store.hasFoldableHeadings || store.foldState.foldedHeadings.isEmpty)

                if preferences.icloudSyncEnabled && store.syncState.bookmarkDataBase64 != nil {
                    Divider()

                    Button("Sync Now") {
                        haptics.subtleTap()
                        store.syncWithLinkedFile(preferences: preferences)
                    }
                }

                Divider()

                Button("Clear Buffer (Auto-Archives)", role: .destructive) {
                    haptics.warning()
                    store.clearBufferWithAutoArchive(preferences: preferences)
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(!store.hasBufferText)
            }
        }
    }
}

private struct ScratchbufSceneContainer: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let quickActionRouter: ScratchbufQuickActionRouter
    let importTriggerID: Int
    @Environment(\.scenePhase) private var scenePhase

    @State private var hasBootstrapped = false
    @State private var hasSeenActivePhase = false
    @State private var showQuarantineAlert = false

    private var quarantineAlertMessage: String {
        let lines = store.startupQuarantineWarnings.map { warning in
            "• \(warning.originalFilename) → \(warning.quarantinedFilename)"
        }
        return "One or more corrupted data files were moved aside safely so *scratch* could recover without crashing:\n\n" + lines.joined(separator: "\n")
    }

    var body: some View {
        ScratchbufRootView(
            store: store,
            preferences: preferences,
            haptics: haptics,
            importTriggerID: importTriggerID
        )
        .onAppear {
            bootstrapIfNeeded()
            if scenePhase == .active {
                hasSeenActivePhase = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if !hasBootstrapped {
                    bootstrapIfNeeded()
                    hasSeenActivePhase = true
                } else if !hasSeenActivePhase {
                    // Skip redundant first `.active` transition immediately following cold-launch `onAppear`.
                    hasSeenActivePhase = true
                } else {
                    handleForegroundResume()
                }
            case .inactive:
                // Avoid premature persistence flush & duplicate WidgetKit reload on transient interruptions.
                break
            case .background:
                hasSeenActivePhase = true
                handleEnterBackground()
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
        .alert("Recovered From Corrupt File", isPresented: $showQuarantineAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: quarantineAlertMessage)
        }
    }

    private func bootstrapIfNeeded() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        haptics.prepare()
        store.activateIPCListeners(preferences: preferences)
        // `drainPendingIPCQueues` also schedules serialized `drainPendingAttachmentsAsync`
        // and consumes any pending Quick Capture request without double-draining.
        _ = store.drainPendingIPCQueues(preferences: preferences)
        if ScratchbufIPCStore.consumeQuickCaptureRequested() {
            store.triggerQuickCapture()
        }
        store.updateLinkedFilePresenter(preferences: preferences)
        store.syncWithLinkedFile(preferences: preferences)
        store.publishKeychainSnapshot(preferences: preferences, reloadWidgets: false)
        dispatchPendingQuickActionIfNeeded()

        Task { @MainActor in
            if store.documentIO.isDefaultStorage {
                await store.documentIO.sweepStaleTemporaryFilesOnLaunchAsync()
            }
        }

        if !store.startupQuarantineWarnings.isEmpty {
            showQuarantineAlert = true
        }
    }

    private func handleForegroundResume() {
        haptics.prepare()
        _ = store.drainPendingIPCQueues(preferences: preferences)
        if ScratchbufIPCStore.consumeQuickCaptureRequested() {
            store.triggerQuickCapture()
        }
        store.updateLinkedFilePresenter(preferences: preferences)
        store.syncWithLinkedFile(preferences: preferences)
        dispatchPendingQuickActionIfNeeded()
    }

    private func handleEnterBackground() {
        store.stopLinkedFilePresenter()
        #if canImport(UIKit)
        let bgBox = SceneBackgroundTaskBox(name: "scratchbuf.backgroundFlush")
        Task { @MainActor in
            defer { bgBox.end() }
            await store.flushPersistenceAsync(preferences: preferences, reloadWidgets: true)
        }
        #else
        store.flushPersistence(preferences: preferences, reloadWidgets: true)
        #endif
    }

    private func dispatchPendingQuickActionIfNeeded() {
        guard let action = quickActionRouter.consumePendingAction() else {
            return
        }
        switch action {
        case .jumpToBottom:
            store.requestJumpToBottom()
        case .find:
            if store.hasBufferText {
                store.requestFind()
            } else {
                store.showToast("Buffer is empty")
            }
        case .pasteAppend:
            haptics.subtleTap()
            store.pasteAndAppendFromClipboard(preferences: preferences)
        }
    }
}
