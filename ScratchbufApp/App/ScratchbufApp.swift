// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif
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

/// Window-level privacy blur shield attached directly above all `presentedViewController`
/// sheets and QuickLook previews while Biometric Lock is active in `.inactive` / App Switcher
/// (and `.background` until sheet dismissal finishes).
@MainActor
private final class PrivacyWindowShield {
    static let shared = PrivacyWindowShield()

    private struct ShieldEntry {
        let blurView: UIVisualEffectView
        let emblemLabel: UILabel
        let titleLabel: UILabel
    }

    private var shields: [ObjectIdentifier: ShieldEntry] = [:]

    private init() {}

    func setVisible(
        _ visible: Bool,
        accentColor: UIColor,
        primaryTextColor: UIColor,
        isDark: Bool,
        bgCanvasColor: UIColor,
        isHighContrast: Bool
    ) {
        guard visible else {
            removeAll()
            return
        }

        let normalWindows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden && $0.windowLevel == .normal }

        var activeIDs = Set<ObjectIdentifier>()
        for window in normalWindows {
            let key = ObjectIdentifier(window)
            activeIDs.insert(key)
            if let existing = shields[key] {
                existing.blurView.frame = window.bounds
                applyAppearance(
                    to: existing,
                    accentColor: accentColor,
                    primaryTextColor: primaryTextColor,
                    isDark: isDark,
                    bgCanvasColor: bgCanvasColor,
                    isHighContrast: isHighContrast
                )
                if existing.blurView.superview !== window {
                    window.addSubview(existing.blurView)
                }
                window.bringSubviewToFront(existing.blurView)
            } else {
                let entry = makeShieldEntry(
                    frame: window.bounds,
                    accentColor: accentColor,
                    primaryTextColor: primaryTextColor,
                    isDark: isDark,
                    bgCanvasColor: bgCanvasColor,
                    isHighContrast: isHighContrast
                )
                window.addSubview(entry.blurView)
                window.bringSubviewToFront(entry.blurView)
                shields[key] = entry
            }
        }

        for (key, entry) in shields where !activeIDs.contains(key) {
            entry.blurView.removeFromSuperview()
            shields.removeValue(forKey: key)
        }
    }

    func removeAll() {
        for entry in shields.values {
            entry.blurView.removeFromSuperview()
        }
        shields.removeAll()
    }

    private func applyAppearance(
        to entry: ShieldEntry,
        accentColor: UIColor,
        primaryTextColor: UIColor,
        isDark: Bool,
        bgCanvasColor: UIColor,
        isHighContrast: Bool
    ) {
        entry.blurView.overrideUserInterfaceStyle = isDark ? .dark : .light
        if UIAccessibility.isReduceTransparencyEnabled || isHighContrast {
            entry.blurView.effect = nil
            entry.blurView.backgroundColor = bgCanvasColor
        } else {
            entry.blurView.effect = UIBlurEffect(style: .systemUltraThinMaterial)
            entry.blurView.backgroundColor = .clear
        }
        entry.emblemLabel.textColor = accentColor
        entry.titleLabel.textColor = primaryTextColor
    }

    private func makeShieldEntry(
        frame: CGRect,
        accentColor: UIColor,
        primaryTextColor: UIColor,
        isDark: Bool,
        bgCanvasColor: UIColor,
        isHighContrast: Bool
    ) -> ShieldEntry {
        let blurView = UIVisualEffectView(effect: nil)
        blurView.frame = frame
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.isUserInteractionEnabled = true
        blurView.isAccessibilityElement = true
        blurView.accessibilityLabel = "*scratch* Locked"
        blurView.accessibilityViewIsModal = true

        let emblemLabel = UILabel()
        emblemLabel.text = ";;"
        emblemLabel.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(
            for: UIFont.monospacedSystemFont(ofSize: 44, weight: .bold)
        )
        emblemLabel.textAlignment = .center
        emblemLabel.adjustsFontForContentSizeCategory = true

        let titleLabel = UILabel()
        titleLabel.text = "*scratch* Locked"
        titleLabel.font = UIFont.preferredFont(forTextStyle: .title3)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true

        let stack = UIStackView(arrangedSubviews: [emblemLabel, titleLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        blurView.contentView.addSubview(stack)
        let safeArea = blurView.contentView.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: safeArea.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -24),
        ])

        let entry = ShieldEntry(
            blurView: blurView,
            emblemLabel: emblemLabel,
            titleLabel: titleLabel
        )
        applyAppearance(
            to: entry,
            accentColor: accentColor,
            primaryTextColor: primaryTextColor,
            isDark: isDark,
            bgCanvasColor: bgCanvasColor,
            isHighContrast: isHighContrast
        )
        return entry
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
    @State private var peerSyncManager: ScratchbufPeerSyncManager
    @State private var importTriggerID: Int = 0
    @State private var isAppPrivacyLocked: Bool
    private let haptics: HapticsEngine

    init() {
        let prefs = ScratchbufPreferences()
        let hapticsEngine = HapticsEngine(preferences: prefs)
        let bufferStore = ScratchbufStore()
        let syncManager = ScratchbufPeerSyncManager()
        bufferStore.reanalyze(preferences: prefs)
        _preferences = State(initialValue: prefs)
        _store = State(initialValue: bufferStore)
        _peerSyncManager = State(initialValue: syncManager)
        _isAppPrivacyLocked = State(initialValue: prefs.biometricLockEnabled)
        self.haptics = hapticsEngine
    }

    var body: some Scene {
        WindowGroup {
            ScratchbufSceneContainer(
                store: store,
                preferences: preferences,
                peerSyncManager: peerSyncManager,
                haptics: haptics,
                quickActionRouter: ScratchbufQuickActionRouter.shared,
                importTriggerID: importTriggerID,
                isAppPrivacyLocked: $isAppPrivacyLocked
            )
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    guard !isAppPrivacyLocked else { return }
                    store.requestOpenSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(isAppPrivacyLocked)
            }

            CommandGroup(after: .newItem) {
                Button("Archive Snapshots…") {
                    guard !isAppPrivacyLocked else { return }
                    store.requestOpenArchives()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(isAppPrivacyLocked)

                Button("Import File…") {
                    guard !isAppPrivacyLocked else { return }
                    importTriggerID &+= 1
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(isAppPrivacyLocked)

                Button("Export File…") {
                    guard !isAppPrivacyLocked else { return }
                    store.requestExport()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(isAppPrivacyLocked || !store.hasBufferText)
            }

            CommandMenu(ScratchbufBranding.appDisplayName) {
                Button("Find in Buffer…") {
                    guard !isAppPrivacyLocked else { return }
                    store.requestFind()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(isAppPrivacyLocked || !store.hasBufferText)

                if preferences.occurFilterEnabled {
                    Button("Filter Lines…") {
                        guard !isAppPrivacyLocked else { return }
                        store.requestOccurFilter()
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(isAppPrivacyLocked || !store.hasBufferText)
                }

                Button("Jump to Bottom") {
                    guard !isAppPrivacyLocked else { return }
                    store.requestJumpToBottom()
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(isAppPrivacyLocked || !store.hasBufferText)

                Button("Insert Timestamp") {
                    guard !isAppPrivacyLocked else { return }
                    haptics.subtleTap()
                    store.insertTimestamp(preferences: preferences)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(isAppPrivacyLocked)

                Divider()

                Button("Collapse All Headings") {
                    guard !isAppPrivacyLocked else { return }
                    haptics.foldCycle()
                    store.setAllFoldVisibilities(.folded, preferences: preferences)
                }
                .disabled(isAppPrivacyLocked || !store.hasFoldableHeadings || !store.isAnyHeadingExpanded)

                Button("Expand All Headings") {
                    guard !isAppPrivacyLocked else { return }
                    haptics.foldCycle()
                    store.setAllFoldVisibilities(.expanded, preferences: preferences)
                }
                .disabled(isAppPrivacyLocked || !store.hasFoldableHeadings || !store.hasFoldedHeadings)

                if preferences.icloudSyncEnabled && store.syncState.bookmarkDataBase64 != nil {
                    Divider()

                    Button("Sync Now") {
                        guard !isAppPrivacyLocked else { return }
                        haptics.subtleTap()
                        store.syncWithLinkedFile(preferences: preferences)
                    }
                    .disabled(isAppPrivacyLocked)
                }

                Divider()

                Button("Clear Buffer (Auto-Archives)", role: .destructive) {
                    guard !isAppPrivacyLocked else { return }
                    haptics.warning()
                    store.clearBufferWithAutoArchive(preferences: preferences)
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(isAppPrivacyLocked || !store.hasBufferText)
            }
        }
    }
}

private struct ScratchbufSceneContainer: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let haptics: HapticsEngine
    let quickActionRouter: ScratchbufQuickActionRouter
    let importTriggerID: Int
    @Binding var isAppPrivacyLocked: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .largeTitle) private var lockEmblemSize: CGFloat = 44

    @State private var hasBootstrapped = false
    @State private var didEnterBackground = false
    @State private var isPeerSyncResumed = false
    @State private var hasPendingUnlockedSyncAndDrain = false
    @State private var showQuarantineAlert = false
    @State private var isUnlocked: Bool
    @State private var isAuthenticating = false
    @State private var shouldAutoPromptUnlock: Bool
    @State private var lockErrorMessage: String?
    @State private var lockErrorIsFailure = false
    @State private var pendingDeepLinkURL: URL?
    @State private var pendingSpotlightActivity: NSUserActivity?

    init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        peerSyncManager: ScratchbufPeerSyncManager,
        haptics: HapticsEngine,
        quickActionRouter: ScratchbufQuickActionRouter,
        importTriggerID: Int,
        isAppPrivacyLocked: Binding<Bool>
    ) {
        self.store = store
        self.preferences = preferences
        self.peerSyncManager = peerSyncManager
        self.haptics = haptics
        self.quickActionRouter = quickActionRouter
        self.importTriggerID = importTriggerID
        self._isAppPrivacyLocked = isAppPrivacyLocked
        self._isUnlocked = State(initialValue: !preferences.biometricLockEnabled)
        self._shouldAutoPromptUnlock = State(initialValue: preferences.biometricLockEnabled)
    }

    private var palette: ScratchbufPalette {
        preferences.resolvedPalette(
            colorScheme: systemColorScheme,
            contrast: systemContrast
        )
    }

    private var isSessionLocked: Bool {
        preferences.biometricLockEnabled && !isUnlocked
    }

    private var shouldShowPrivacyOverlay: Bool {
        preferences.biometricLockEnabled && (scenePhase != .active || !isUnlocked)
    }

    private var shouldShowWindowPrivacyShield: Bool {
        shouldShowPrivacyOverlay && (isUnlocked || scenePhase == .background)
    }

    private var quarantineAlertMessage: String {
        let lines = store.startupQuarantineWarnings.map { warning in
            "• \(warning.originalFilename) → \(warning.quarantinedFilename)"
        }
        return "One or more corrupted data files were moved aside safely so *scratch* could recover without crashing:\n\n" + lines.joined(separator: "\n")
    }

    var body: some View {
        let base = ZStack {
            ScratchbufRootView(
                store: store,
                preferences: preferences,
                peerSyncManager: peerSyncManager,
                haptics: haptics,
                importTriggerID: importTriggerID,
                isPrivacyLocked: isSessionLocked
            )
            .allowsHitTesting(!shouldShowPrivacyOverlay)
            .accessibilityHidden(shouldShowPrivacyOverlay)

            if shouldShowPrivacyOverlay {
                privacyLockOverlay
                    .transition(reduceMotion ? .identity : .opacity)
                    .zIndex(100)
            }
        }
        .preferredColorScheme(preferences.preferredColorScheme)
        .tint(palette.accent)
        .animation(
            (reduceMotion || shouldShowPrivacyOverlay) ? nil : .easeInOut(duration: 0.18),
            value: shouldShowPrivacyOverlay
        )

        return withExternalHandlers(withPrivacyObservers(withSceneObservers(base)))
    }

    private func withSceneObservers<Content: View>(_ content: Content) -> some View {
        content
            .onAppear {
                bootstrapIfNeeded()
                syncIdleTimer(for: scenePhase)
                if isAppPrivacyLocked != shouldShowPrivacyOverlay {
                    isAppPrivacyLocked = shouldShowPrivacyOverlay
                }
                if scenePhase == .active,
                   preferences.biometricLockEnabled,
                   !isUnlocked,
                   shouldAutoPromptUnlock {
                    evaluateBiometricUnlock()
                }
            }
            .onDisappear {
                #if canImport(UIKit)
                PrivacyWindowShield.shared.removeAll()
                #endif
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase)
            }
            .onChange(of: preferences.keepScreenAwakeEnabled) { _, _ in
                syncIdleTimer(for: scenePhase)
            }
    }

    private func withPrivacyObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: shouldShowPrivacyOverlay) { _, locked in
                guard hasBootstrapped else { return }
                if isAppPrivacyLocked != locked {
                    isAppPrivacyLocked = locked
                }
                syncIdleTimer(for: scenePhase)
                if locked {
                    suspendPeerSyncIfNeeded()
                } else {
                    if scenePhase == .active {
                        resumePeerSyncIfNeeded()
                    }
                    flushDeferredActionsIfUnlocked()
                }
            }
            .onChange(of: shouldShowWindowPrivacyShield, initial: true) { _, showShield in
                syncWindowPrivacyShield(showShield)
            }
            .onChange(of: palette) { _, _ in
                if shouldShowWindowPrivacyShield {
                    syncWindowPrivacyShield(true)
                }
            }
            .onChange(of: reduceTransparency) { _, _ in
                if shouldShowWindowPrivacyShield {
                    syncWindowPrivacyShield(true)
                }
            }
            .onChange(of: isUnlocked) { _, _ in
                syncIdleTimer(for: scenePhase)
            }
            .onChange(of: preferences.biometricLockEnabled) { _, isEnabled in
                handleBiometricToggleChange(isEnabled)
            }
    }

    private func withExternalHandlers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: quickActionRouter.pendingAction) { _, _ in
                dispatchPendingQuickActionIfNeeded()
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if shouldShowPrivacyOverlay {
                    pendingSpotlightActivity = activity
                } else {
                    store.openSpotlightActivity(activity)
                }
            }
            .onOpenURL { url in
                if shouldShowPrivacyOverlay {
                    pendingDeepLinkURL = url
                } else {
                    store.handleDeepLink(url, preferences: preferences)
                }
            }
            .alert("Recovered From Corrupt File", isPresented: $showQuarantineAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: quarantineAlertMessage)
            }
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        syncIdleTimer(for: phase)
        switch phase {
        case .active:
            if !hasBootstrapped {
                bootstrapIfNeeded()
            } else if didEnterBackground {
                didEnterBackground = false
                handleForegroundResume()
            } else if !shouldShowPrivacyOverlay {
                resumePeerSyncIfNeeded()
                flushDeferredActionsIfUnlocked()
            }
            if preferences.biometricLockEnabled && !isUnlocked && shouldAutoPromptUnlock {
                evaluateBiometricUnlock()
            }
        case .inactive:
            // Only suspend Peer Sync on `.inactive` when Biometric Lock is enabled so transient
            // Local Network / Bluetooth permission prompts and Control Center never break pairing.
            if preferences.biometricLockEnabled {
                suspendPeerSyncIfNeeded()
            }
        case .background:
            didEnterBackground = true
            peerSyncManager.flushPendingVersionVector()
            suspendPeerSyncIfNeeded(force: true)
            if preferences.biometricLockEnabled {
                isUnlocked = false
                shouldAutoPromptUnlock = true
                lockErrorMessage = nil
                lockErrorIsFailure = false
                #if canImport(UIKit)
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder),
                    to: nil,
                    from: nil,
                    for: nil
                )
                #endif
            }
            handleEnterBackground()
        @unknown default:
            break
        }
    }

    private func handleBiometricToggleChange(_ isEnabled: Bool) {
        if isEnabled {
            // User just verified biometrics in Settings — keep current session unlocked.
            isUnlocked = true
            shouldAutoPromptUnlock = false
            lockErrorMessage = nil
            lockErrorIsFailure = false
        } else {
            isUnlocked = true
            shouldAutoPromptUnlock = false
            lockErrorMessage = nil
            lockErrorIsFailure = false
            flushDeferredActionsIfUnlocked()
        }
        syncIdleTimer(for: scenePhase)
    }

    private var privacyLockOverlay: some View {
        ZStack {
            Group {
                if reduceTransparency || palette.isHighContrast {
                    palette.bgCanvas
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
            }
            .ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        Text(";;")
                            .font(.system(size: lockEmblemSize, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)

                        Text(verbatim: "*scratch* Locked")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(palette.fgPrimary)
                            .multilineTextAlignment(.center)

                        if let errorMessage = lockErrorMessage, !errorMessage.isEmpty {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(lockErrorIsFailure ? palette.danger : palette.fgSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }

                        Button {
                            evaluateBiometricUnlock()
                        } label: {
                            Label(isAuthenticating ? "Unlocking…" : "Unlock", systemImage: "lock.open.fill")
                                .font(.headline)
                                .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                                .frame(minWidth: 160, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                        .buttonBorderShape(.capsule)
                        .disabled(isAuthenticating)
                        .padding(.top, 4)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("*scratch* Locked")
    }

    private func syncIdleTimer(for phase: ScenePhase) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = (phase == .active && preferences.keepScreenAwakeEnabled && !isSessionLocked)
        #endif
    }

    private func syncWindowPrivacyShield(_ visible: Bool) {
        #if canImport(UIKit)
        PrivacyWindowShield.shared.setVisible(
            visible,
            accentColor: palette.uiAccent,
            primaryTextColor: palette.uiFgPrimary,
            isDark: palette.isDark,
            bgCanvasColor: palette.uiBgCanvas,
            isHighContrast: palette.isHighContrast
        )
        #else
        _ = visible
        #endif
    }

    private func evaluateBiometricUnlock() {
        guard preferences.biometricLockEnabled, !isUnlocked, !isAuthenticating else { return }
        shouldAutoPromptUnlock = false
        #if canImport(LocalAuthentication)
        isAuthenticating = true
        lockErrorMessage = nil
        lockErrorIsFailure = false
        Task { @MainActor in
            defer { isAuthenticating = false }
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Bool, Error> in
                let context = LAContext()
                var authError: NSError?
                guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
                    return .failure(authError ?? NSError(
                        domain: LAErrorDomain,
                        code: LAError.passcodeNotSet.rawValue,
                        userInfo: [NSLocalizedDescriptionKey: "Device authentication is unavailable."]
                    ))
                }
                do {
                    let granted = try await context.evaluatePolicy(
                        .deviceOwnerAuthentication,
                        localizedReason: "Unlock *scratch*"
                    )
                    return .success(granted)
                } catch {
                    return .failure(error)
                }
            }.value

            guard preferences.biometricLockEnabled else { return }
            switch outcome {
            case .success(true):
                isUnlocked = true
                lockErrorMessage = nil
                lockErrorIsFailure = false
                haptics.commitSuccess()
                flushDeferredActionsIfUnlocked()
            case .success(false):
                lockErrorIsFailure = true
                lockErrorMessage = "Authentication did not complete. Tap Unlock to try again."
            case .failure(let error):
                let nsError = error as NSError
                if nsError.domain == LAErrorDomain,
                   nsError.code == LAError.userCancel.rawValue
                    || nsError.code == LAError.systemCancel.rawValue
                    || nsError.code == LAError.appCancel.rawValue {
                    lockErrorIsFailure = false
                    lockErrorMessage = "Tap Unlock to authenticate."
                } else {
                    lockErrorIsFailure = true
                    lockErrorMessage = error.localizedDescription
                }
            }
        }
        #else
        isUnlocked = true
        flushDeferredActionsIfUnlocked()
        #endif
    }

    private func resumePeerSyncIfNeeded() {
        guard hasBootstrapped, scenePhase == .active, !shouldShowPrivacyOverlay else { return }
        guard !isPeerSyncResumed else { return }
        isPeerSyncResumed = true
        peerSyncManager.resumeIfEnabled(
            store: store,
            preferences: preferences,
            isPrivacyLocked: false
        )
    }

    private func suspendPeerSyncIfNeeded(force: Bool = false) {
        guard force || isPeerSyncResumed else { return }
        isPeerSyncResumed = false
        peerSyncManager.suspendForLock()
    }

    private func bootstrapIfNeeded() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        haptics.prepare()
        store.onLocalBufferEdit = { [weak peerSyncManager, weak store, weak preferences] newText in
            guard let peerSyncManager, let store, let preferences else { return }
            peerSyncManager.handleLocalBufferEdit(
                newText: newText,
                store: store,
                preferences: preferences,
                isPrivacyLocked: false
            )
        }
        if scenePhase == .active && !shouldShowPrivacyOverlay {
            resumePeerSyncIfNeeded()
            store.activateIPCListeners(preferences: preferences)
            store.updateLinkedFilePresenter(preferences: preferences)
            store.syncWithLinkedFile(preferences: preferences)
            flushDeferredActionsIfUnlocked()
            Task { @MainActor in
                // Load initial drained append IDs + drain pending IPC queues off `@MainActor`,
                // then publish the snapshot/mirror only if dirty compared to disk.
                _ = await store.drainPendingIPCQueuesAsync(preferences: preferences)
                store.publishKeychainSnapshot(preferences: preferences, reloadWidgets: false)
            }
        } else {
            hasPendingUnlockedSyncAndDrain = true
            suspendPeerSyncIfNeeded(force: true)
            store.publishKeychainSnapshot(preferences: preferences, reloadWidgets: false)
        }

        if !store.startupQuarantineWarnings.isEmpty {
            showQuarantineAlert = true
        }
    }

    private func handleForegroundResume() {
        haptics.prepare()
        if shouldShowPrivacyOverlay {
            hasPendingUnlockedSyncAndDrain = true
            return
        }
        resumePeerSyncIfNeeded()
        store.activateIPCListeners(preferences: preferences)
        store.updateLinkedFilePresenter(preferences: preferences)
        store.syncWithLinkedFile(preferences: preferences)
        flushDeferredActionsIfUnlocked()
        Task { @MainActor in
            _ = await store.drainPendingIPCQueuesAsync(preferences: preferences)
        }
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

    private func flushDeferredActionsIfUnlocked() {
        guard hasBootstrapped, !shouldShowPrivacyOverlay else { return }
        if scenePhase == .active {
            resumePeerSyncIfNeeded()
        }
        if hasPendingUnlockedSyncAndDrain {
            hasPendingUnlockedSyncAndDrain = false
            store.activateIPCListeners(preferences: preferences)
            store.updateLinkedFilePresenter(preferences: preferences)
            store.syncWithLinkedFile(preferences: preferences)
            Task { @MainActor in
                _ = await store.drainPendingIPCQueuesAsync(preferences: preferences)
                store.publishKeychainSnapshot(preferences: preferences, reloadWidgets: false)
            }
        }
        dispatchPendingQuickActionIfNeeded()
        if let url = pendingDeepLinkURL {
            pendingDeepLinkURL = nil
            store.handleDeepLink(url, preferences: preferences)
        }
        if let activity = pendingSpotlightActivity {
            pendingSpotlightActivity = nil
            store.openSpotlightActivity(activity)
        }
    }

    private func dispatchPendingQuickActionIfNeeded() {
        guard !shouldShowPrivacyOverlay else { return }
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
