// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

#if canImport(LocalAuthentication)
private enum BiometricVerificationHelper {
    nonisolated static func biometryLabel() -> String {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            switch context.biometryType {
            case .faceID:
                return "Require Face ID"
            case .touchID:
                return "Require Touch ID"
            case .opticID:
                return "Require Optic ID"
            case .none:
                return "Require Passcode"
            @unknown default:
                return "Require Passcode"
            }
        }
        return "Require Passcode"
    }

    nonisolated static func authenticate(reason: String) async -> (succeeded: Bool, errorMessage: String?) {
        let context = LAContext()
        var canEvaluateError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &canEvaluateError) else {
            return (false, canEvaluateError?.localizedDescription ?? "Device passcode or biometrics unavailable.")
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return (ok, ok ? nil : "Authentication was not completed.")
        } catch let laError as LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel:
                return (false, "Verification cancelled — lock remains off.")
            default:
                return (false, laError.localizedDescription)
            }
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
#endif

@MainActor
private enum SettingsSyncTimestampFormatter {
    static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func lastSyncedLabel(for date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 {
            return "Last synced just now"
        }
        return "Last synced \(relative.localizedString(for: date, relativeTo: now))"
    }
}

public struct SettingsSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let haptics: HapticsEngine
    let palette: ScratchbufPalette
    let onLinkSyncFolder: @MainActor () -> Void
    let onLinkSyncFile: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showCleanOrphansAlert = false
    @State private var showUnlinkConfirm = false
    @State private var orphanRefreshTask: Task<Void, Never>?
    @State private var isVerifyingBiometrics = false
    @State private var biometricErrorMessage: String?
    @State private var biometricVerifyTask: Task<Void, Never>?
    @State private var biometricLockTitle = "Require Passcode"

    private var peerSyncSummaryLabel: String {
        guard preferences.peerSyncEnabled else { return "Off" }
        switch peerSyncManager.status {
        case .conflict:
            return "Conflict"
        case .error:
            return "Sync Error"
        default:
            let count = peerSyncManager.pairedPeers.count
            if count == 0 {
                return peerSyncManager.status.badgeText
            }
            return "\(count) paired"
        }
    }

    private var peerSyncSummaryColor: Color {
        guard preferences.peerSyncEnabled else { return palette.fgSecondary }
        switch peerSyncManager.status {
        case .conflict:
            return palette.ghostFG
        case .error:
            return palette.danger
        default:
            return palette.fgSecondary
        }
    }

    private var formattedOrphanBytes: String {
        ByteCountFormatter.string(fromByteCount: store.orphanAttachmentsTotalBytes, countStyle: .file)
    }

    private var linkedFolderDisplayLabel: String {
        let folder = store.syncState.linkedFilename ?? "Linked Folder"
        if let bufferName = store.syncState.folderBufferFilename, !bufferName.isEmpty {
            return "\(folder)/\(bufferName)"
        }
        return folder
    }

    private var themeColumns: [GridItem] {
        let minWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 156 : 96
        return [GridItem(.adaptive(minimum: minWidth), spacing: 8)]
    }

    private var isDaylightOnlyTheme: Bool {
        preferences.themeID == .daylight
    }

    private var isLiveTextCameraScanSupported: Bool {
        #if canImport(UIKit)
        ScratchEditorView.isLiveTextCameraScanSupported
        #else
        false
        #endif
    }

    private var biometricLockBinding: Binding<Bool> {
        Binding(
            get: { preferences.biometricLockEnabled },
            set: { newValue in
                if newValue {
                    enableBiometricLockWithVerification()
                } else {
                    biometricVerifyTask?.cancel()
                    biometricVerifyTask = nil
                    isVerifyingBiometrics = false
                    biometricErrorMessage = nil
                    store.setBiometricLockEnabled(false, preferences: preferences)
                }
            }
        )
    }

    private var spotlightBinding: Binding<Bool> {
        Binding(
            get: { preferences.spotlightIndexingEnabled },
            set: { newValue in
                store.setSpotlightIndexingEnabled(newValue, preferences: preferences)
            }
        )
    }

    public var body: some View {
        NavigationStack {
            List {
                // Section 1: Writing & Formatting
                Section {
                    adaptiveChoiceRow(title: "Formatting") {
                        Picker("Formatting", selection: $preferences.formatMode) {
                            ForEach(ScratchbufFormatMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    Toggle("Inline '=' Math", isOn: $preferences.ghostMathEnabled)
                        .listRowBackground(palette.bgElevated)

                    NavigationLink {
                        EditorBehaviorSettingsView(
                            store: store,
                            preferences: preferences,
                            haptics: haptics,
                            palette: palette
                        )
                    } label: {
                        LabeledContent("Editor & Tools") {
                            Text(preferences.editorBehaviorSummary)
                                .foregroundStyle(palette.fgSecondary)
                        }
                    }
                    .listRowBackground(palette.bgElevated)
                } header: {
                    Text("Writing & Formatting")
                } footer: {
                    Text("Choose None (plain text), Markdown (default, # heading folding), or Org-Mode (* heading folding and task states). Inline '=' evaluates math, percentages, variables, durations, and units locally.")
                }

                // Section 2: Appearance
                Section("Appearance") {
                    LazyVGrid(columns: themeColumns, spacing: 8) {
                        ForEach(ScratchbufThemeID.allCases) { theme in
                            themeSwatchCard(theme)
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(palette.bgElevated)

                    if !isDaylightOnlyTheme {
                        Toggle(isOn: $preferences.oledBlack) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Pure Black (OLED)")
                                if !palette.isDark {
                                    Text("Applies in dark mode")
                                        .font(.caption)
                                        .foregroundStyle(palette.fgSecondary)
                                }
                            }
                        }
                        .listRowBackground(palette.bgElevated)
                    }

                    Picker("Font", selection: $preferences.fontChoice) {
                        ForEach(ScratchbufFontChoice.allCases) { font in
                            Text(font.displayName).tag(font)
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    Stepper(
                        value: $preferences.fontSize,
                        in: ScratchbufPreferences.fontSizeRange,
                        step: 1
                    ) {
                        LabeledContent("Font Size") {
                            Text("\(Int(preferences.fontSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(palette.fgSecondary)
                        }
                    }
                    .accessibilityValue("\(Int(preferences.fontSize)) points")
                    .listRowBackground(palette.bgElevated)
                }

                // Section 3: iCloud / Files Sync & Storage
                Section {
                    Toggle("iCloud / Files Sync", isOn: $preferences.icloudSyncEnabled)
                        .listRowBackground(palette.bgElevated)

                    if preferences.icloudSyncEnabled {
                        if store.syncState.bookmarkDataBase64 == nil {
                            Button {
                                haptics.subtleTap()
                                onLinkSyncFolder()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Label("Link Sync Folder…", systemImage: "folder")
                                    Text(verbatim: "Syncs *scratch* and attached photos or files across devices.")
                                        .font(.caption)
                                        .foregroundStyle(palette.fgSecondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .listRowBackground(palette.bgElevated)

                            Button {
                                haptics.subtleTap()
                                onLinkSyncFile()
                            } label: {
                                Label("Link Single File…", systemImage: "doc.text")
                                    .foregroundStyle(palette.fgPrimary)
                            }
                            .listRowBackground(palette.bgElevated)
                        } else if store.syncState.isFolderSync {
                            Button {
                                haptics.subtleTap()
                                onLinkSyncFolder()
                            } label: {
                                LabeledContent {
                                    Text(linkedFolderDisplayLabel)
                                        .foregroundStyle(palette.fgSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                } label: {
                                    Label("Linked Sync Folder", systemImage: "folder")
                                }
                            }
                            .listRowBackground(palette.bgElevated)

                            if let syncedAt = store.lastSyncedAt {
                                TimelineView(.periodic(from: .now, by: 30)) { context in
                                    Text(SettingsSyncTimestampFormatter.lastSyncedLabel(for: syncedAt, now: context.date))
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(palette.fgSecondary)
                                }
                                .listRowBackground(palette.bgElevated)
                            }

                            if let errMsg = store.syncState.lastErrorMessage, !errMsg.isEmpty {
                                Text(errMsg)
                                    .font(.caption)
                                    .foregroundStyle(palette.danger)
                                    .listRowBackground(palette.bgElevated)
                            }

                            Button("Sync Now") {
                                haptics.subtleTap()
                                store.syncWithLinkedFile(preferences: preferences)
                            }
                            .listRowBackground(palette.bgElevated)

                            Button("Unlink Sync Folder", role: .destructive) {
                                haptics.subtleTap()
                                showUnlinkConfirm = true
                            }
                            .listRowBackground(palette.bgElevated)
                        } else {
                            Button {
                                haptics.subtleTap()
                                onLinkSyncFile()
                            } label: {
                                LabeledContent {
                                    Text(store.syncState.linkedFilename ?? "Choose File…")
                                        .foregroundStyle(palette.fgSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                } label: {
                                    Label("Linked Sync File", systemImage: "icloud")
                                }
                            }
                            .listRowBackground(palette.bgElevated)

                            if let syncedAt = store.lastSyncedAt {
                                TimelineView(.periodic(from: .now, by: 30)) { context in
                                    Text(SettingsSyncTimestampFormatter.lastSyncedLabel(for: syncedAt, now: context.date))
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(palette.fgSecondary)
                                }
                                .listRowBackground(palette.bgElevated)
                            }

                            if let errMsg = store.syncState.lastErrorMessage, !errMsg.isEmpty {
                                Text(errMsg)
                                    .font(.caption)
                                    .foregroundStyle(palette.danger)
                                    .listRowBackground(palette.bgElevated)
                            }

                            Button("Sync Now") {
                                haptics.subtleTap()
                                store.syncWithLinkedFile(preferences: preferences)
                            }
                            .listRowBackground(palette.bgElevated)

                            Button {
                                haptics.subtleTap()
                                onLinkSyncFolder()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Label("Switch to Sync Folder…", systemImage: "folder")
                                    Text("Single-file sync keeps attachments on this device only; folder sync shares them across iCloud Drive.")
                                        .font(.caption)
                                        .foregroundStyle(palette.fgSecondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .listRowBackground(palette.bgElevated)

                            Button("Unlink Sync File", role: .destructive) {
                                haptics.subtleTap()
                                showUnlinkConfirm = true
                            }
                            .listRowBackground(palette.bgElevated)
                        }
                    }

                    if !store.orphanAttachments.isEmpty {
                        Button(role: .destructive) {
                            haptics.subtleTap()
                            showCleanOrphansAlert = true
                        } label: {
                            Label(
                                "Clean Unused Attachments (\(store.orphanAttachments.count) · \(formattedOrphanBytes))",
                                systemImage: "trash"
                            )
                        }
                        .listRowBackground(palette.bgElevated)
                    }

                    NavigationLink {
                        PeerSyncView(
                            store: store,
                            preferences: preferences,
                            peerSyncManager: peerSyncManager,
                            haptics: haptics,
                            palette: palette
                        )
                    } label: {
                        LabeledContent {
                            Text(peerSyncSummaryLabel)
                                .foregroundStyle(peerSyncSummaryColor)
                        } label: {
                            Label("Peer Sync (LAN / P2P)", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .listRowBackground(palette.bgElevated)
                } header: {
                    Text("iCloud / Files Sync & Storage")
                } footer: {
                    if store.orphanAttachments.isEmpty {
                        Text(verbatim: "Off by default — *scratch* persists locally on this device. Enable sync to link a Sync Folder (recommended — syncs *scratch* and attachments) or a single plain-text .txt, .md, or .org file in iCloud Drive or Files.")
                    } else {
                        Text(verbatim: "Off by default — *scratch* persists locally on this device. Enable sync to link a Sync Folder or single plain-text file in iCloud Drive or Files. Unused attachments are files no longer referenced by *scratch* or any Archive Snapshot.")
                    }
                }

                // Section 4: Privacy & Device
                Section {
                    Toggle(isOn: biometricLockBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(biometricLockTitle)
                            if isVerifyingBiometrics {
                                Text("Verifying…")
                                    .font(.caption)
                                    .foregroundStyle(palette.fgSecondary)
                            } else if let errorMessage = biometricErrorMessage {
                                Text(errorMessage)
                                    .font(.caption)
                                    .foregroundStyle(palette.danger)
                            }
                        }
                    }
                    .disabled(isVerifyingBiometrics)
                    .listRowBackground(palette.bgElevated)

                    Toggle("Keep Screen Awake", isOn: $preferences.keepScreenAwakeEnabled)
                        .listRowBackground(palette.bgElevated)

                    Toggle("Haptics", isOn: $preferences.hapticsEnabled)
                        .listRowBackground(palette.bgElevated)
                } header: {
                    Text("Privacy & Device")
                } footer: {
                    Text(verbatim: "Biometric Lock blurs *scratch* in the App Switcher, redacts Home and Lock Screen widgets, and pauses Spotlight indexing. Keep Screen Awake prevents auto-lock while *scratch* is active.")
                }

                // Section 5: System Integrations
                Section {
                    Toggle(isOn: spotlightBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Spotlight Indexing")
                            if preferences.biometricLockEnabled {
                                Text("Paused while Biometric Lock is on")
                                    .font(.caption)
                                    .foregroundStyle(palette.fgSecondary)
                            }
                        }
                    }
                    .disabled(preferences.biometricLockEnabled)
                    .listRowBackground(palette.bgElevated)

                    let isLiveTextSupported = isLiveTextCameraScanSupported
                    Toggle(
                        isOn: Binding(
                            get: { isLiveTextSupported && preferences.cameraTextScanEnabled },
                            set: { preferences.cameraTextScanEnabled = $0 }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Camera Text Scan")
                            if !isLiveTextSupported {
                                Text("Requires Live Text support")
                                    .font(.caption)
                                    .foregroundStyle(palette.fgSecondary)
                            }
                        }
                    }
                    .disabled(!isLiveTextSupported)
                    .listRowBackground(palette.bgElevated)

                    Toggle("Calendar Handoff", isOn: $preferences.calendarHandoffEnabled)
                        .listRowBackground(palette.bgElevated)
                } header: {
                    Text("System Integrations")
                } footer: {
                    Text(verbatim: "Spotlight Indexing stays strictly on-device and clears immediately when turned off. Camera Text Scan uses Apple's out-of-process Live Text via Attach → Scan Text…. Calendar Handoff is one-way only (Add to Calendar…) and never reads your calendars.")
                }

                // Section 6: About
                Section {
                    NavigationLink {
                        AboutLicenseView(palette: palette)
                    } label: {
                        Label {
                            Text(verbatim: "About *scratch* & MITNC-1.0 License")
                        } icon: {
                            Image(systemName: "info.circle")
                        }
                    }
                    .listRowBackground(palette.bgElevated)
                } header: {
                    Text("About")
                } footer: {
                    VStack(spacing: 4) {
                        CopyrightNoticeRow(font: .caption2, color: palette.fgSecondary)
                        Text(ScratchbufBranding.licenseName)
                            .font(.caption2)
                            .foregroundStyle(palette.fgSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.bgCanvas)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task {
                store.refreshOrphanAttachments(preferences: preferences)
                #if canImport(LocalAuthentication)
                let label = await Task.detached(priority: .userInitiated) {
                    BiometricVerificationHelper.biometryLabel()
                }.value
                if !Task.isCancelled {
                    biometricLockTitle = label
                }
                #endif
            }
            .onDisappear {
                orphanRefreshTask?.cancel()
                biometricVerifyTask?.cancel()
                biometricVerifyTask = nil
                isVerifyingBiometrics = false
            }
            .onChange(of: preferences.headingFoldingEnabled) { _, newValue in
                store.setHeadingFoldingEnabled(newValue, preferences: preferences)
            }
            .onChange(of: preferences.icloudSyncEnabled) { _, enabled in
                if enabled {
                    if store.syncState.bookmarkDataBase64 != nil {
                        store.updateLinkedFilePresenter(preferences: preferences)
                        store.syncWithLinkedFile(preferences: preferences)
                    }
                } else {
                    store.stopLinkedFilePresenter()
                }
                store.refreshOrphanAttachments(preferences: preferences)
            }
            .onChange(of: store.bufferRevision) { _, _ in
                scheduleDebouncedOrphanRefresh()
            }
            .onChange(of: store.archiveStore.snapshots.count) { _, _ in
                scheduleDebouncedOrphanRefresh()
            }
            .alert("Clean Unused Attachments?", isPresented: $showCleanOrphansAlert) {
                Button("Delete Unused Files", role: .destructive) {
                    haptics.warning()
                    store.cleanUnusedAttachments(preferences: preferences)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: "Delete \(store.orphanAttachments.count) attachment file\(store.orphanAttachments.count == 1 ? "" : "s") (\(formattedOrphanBytes)) no longer referenced by *scratch* or Archive Snapshots?")
            }
            .confirmationDialog(
                store.syncState.isFolderSync ? "Unlink Sync Folder?" : "Unlink Sync File?",
                isPresented: $showUnlinkConfirm,
                titleVisibility: .visible
            ) {
                Button(store.syncState.isFolderSync ? "Unlink Sync Folder" : "Unlink Sync File", role: .destructive) {
                    haptics.warning()
                    store.unlinkSyncFile(preferences: preferences)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: store.syncState.isFolderSync
                    ? "Stop syncing with this folder? Referenced attachments will be copied locally first so nothing is lost."
                    : "Stop syncing with this file? Your current *scratch* buffer will remain safely on this device.")
            }
        }
    }

    private func enableBiometricLockWithVerification() {
        guard !isVerifyingBiometrics else { return }
        #if canImport(LocalAuthentication)
        biometricErrorMessage = nil
        isVerifyingBiometrics = true
        biometricVerifyTask?.cancel()
        biometricVerifyTask = Task { @MainActor in
            defer {
                isVerifyingBiometrics = false
                biometricVerifyTask = nil
            }
            let result = await BiometricVerificationHelper.authenticate(
                reason: "Verify to enable *scratch* lock"
            )
            guard !Task.isCancelled else { return }
            if result.succeeded {
                biometricErrorMessage = nil
                haptics.commitSuccess()
                store.setBiometricLockEnabled(true, preferences: preferences)
            } else {
                biometricErrorMessage = result.errorMessage ?? "Verification cancelled — lock remains off."
                haptics.warning()
            }
        }
        #else
        biometricErrorMessage = "Biometric lock is unavailable on this platform."
        #endif
    }

    private func scheduleDebouncedOrphanRefresh() {
        orphanRefreshTask?.cancel()
        orphanRefreshTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            store.refreshOrphanAttachments(preferences: preferences)
        }
    }

    @ViewBuilder
    private func adaptiveChoiceRow<Content: View>(title: String, @ViewBuilder picker: () -> Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            picker()
                .pickerStyle(.menu)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(palette.fgPrimary)
                picker()
                    .pickerStyle(.segmented)
                    .labelsHidden()
            }
            .padding(.vertical, 2)
        }
    }

    private func themeSwatchCard(_ theme: ScratchbufThemeID) -> some View {
        let info = ScratchbufThemeSwatchHelper.swatchInfo(for: theme)
        let isSelected = preferences.themeID == theme
        let strokeColor = isSelected
            ? (info.isAutoSplit ? palette.accent : info.accent)
            : palette.borderSubtle

        return Button {
            haptics.subtleTap()
            preferences.themeID = theme
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(info.isAutoSplit ? info.lightAccent : info.accent)
                        .frame(width: 8, height: 8)
                    Circle()
                        .fill(info.isAutoSplit ? info.lightGhost : info.ghost)
                        .frame(width: 8, height: 8)
                    Spacer(minLength: 2)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(info.isAutoSplit ? info.darkAccent : info.accent)
                            .padding(info.isAutoSplit ? 1.5 : 0)
                            .background {
                                if info.isAutoSplit {
                                    Circle().fill(info.darkBG)
                                }
                            }
                    }
                }

                Text("5+5= 10")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(info.isAutoSplit ? info.lightGhost : info.ghost)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, info.isAutoSplit ? 4 : 0)
                    .padding(.vertical, info.isAutoSplit ? 1 : 0)
                    .background {
                        if info.isAutoSplit {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(info.lightBG.opacity(0.92))
                        }
                    }

                Text(theme.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(info.isAutoSplit ? info.darkFG : info.fg)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, info.isAutoSplit ? 5 : 0)
                    .padding(.vertical, info.isAutoSplit ? 1.5 : 0)
                    .background {
                        if info.isAutoSplit {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(info.darkBG.opacity(0.92))
                        }
                    }
            }
            .padding(9)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .background {
                ZStack {
                    if info.isAutoSplit {
                        ScratchbufAutoSwatchSplitBackground(cornerRadius: 12, info: info)
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(info.bg)
                    }
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(strokeColor, lineWidth: isSelected ? 2 : 0.75)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.displayName) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Editor Behavior Drill-Down

public struct EditorBehaviorSettingsView: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        haptics: HapticsEngine,
        palette: ScratchbufPalette
    ) {
        self.store = store
        self.preferences = preferences
        self.haptics = haptics
        self.palette = palette
    }

    private var isFormattingActive: Bool {
        preferences.formatMode != .none
    }

    public var body: some View {
        List {
            // Section 1: Typing & Canvas
            Section {
                Toggle("Smart Typing", isOn: $preferences.smartTypingEnabled)
                    .listRowBackground(palette.bgElevated)

                Toggle("Detect Links, Phones & Addresses", isOn: $preferences.dataDetectionEnabled)
                    .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.headingFoldingEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Heading Folding")
                        if !isFormattingActive {
                            Text("Available in Markdown or Org-Mode")
                                .font(.caption)
                                .foregroundStyle(palette.fgSecondary)
                        }
                    }
                }
                .disabled(!isFormattingActive)
                .listRowBackground(palette.bgElevated)

                Toggle("Autocorrect", isOn: $preferences.autocorrectEnabled)
                    .listRowBackground(palette.bgElevated)

                Toggle("Keyboard Toolbar", isOn: $preferences.keyboardToolbarEnabled)
                    .listRowBackground(palette.bgElevated)
            } header: {
                Text("Typing & Canvas")
            } footer: {
                Text("Smart Typing handles list and checkbox continuation, paired brackets, and inline completion. Turn off any behavior you don't want for a quieter buffer.")
            }

            // Section 2: Text & Buffer Tools
            Section {
                Toggle(isOn: $preferences.textTransformsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Selection Text Transforms")
                        Text("Sort, deduplicate, unwrap, case, prefixes, and JSON in the selection menu")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.blockSectionActionsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Block & Section Actions")
                        Text("Copy or clear a block at the cursor, and swipe to archive sections")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.occurFilterEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Filter Lines (Occur)")
                        Text("Adds Filter Lines… (⌘⇧F) to view all matching lines at once")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.arrangeAndSweepTasksEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Arrange & Sweep Tasks")
                        Text("Drag-to-reorder lines, ⌥↑/⌥↓ line moves, and Clear Completed Tasks")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.copyRichTextEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Copy as Rich Text")
                        Text("Copies formatted Markdown or Org as RTF and HTML for Mail or Slack")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)
            } header: {
                Text("Text & Buffer Tools")
            }

            // Section 3: Capture & Paste
            Section {
                Toggle(isOn: $preferences.cleanTrackingLinksEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clean Tracking Links on Paste")
                        Text("Strips utm_*, fbclid, gclid, si, and similar tracking parameters")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.dailyDateDividerEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Daily Date Divider")
                        Text("Inserts a dated heading on your first edit or capture of a new day")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)

                Toggle(isOn: $preferences.prependCapturesEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prepend Captures to Top")
                        Text(verbatim: "Places Share Sheet, Siri, and Paste captures at the top of *scratch*")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }
                .listRowBackground(palette.bgElevated)
            } header: {
                Text("Capture & Paste")
            }

            // Section 4: Presets
            Section {
                Button {
                    haptics.subtleTap()
                    preferences.applyRawPlainTextPreset()
                    store.setHeadingFoldingEnabled(false, preferences: preferences)
                } label: {
                    Label("Switch to Raw Plain Text", systemImage: "doc.plaintext")
                }
                .disabled(preferences.isRawPlainTextMode && !preferences.headingFoldingEnabled)
                .listRowBackground(palette.bgElevated)

                Button {
                    haptics.commitSuccess()
                    preferences.restoreWritingDefaults()
                } label: {
                    Label("Restore Writing Defaults", systemImage: "arrow.counterclockwise")
                }
                .listRowBackground(palette.bgElevated)
            } header: {
                Text("Presets")
            } footer: {
                Text("Raw Plain Text sets Formatting to None and turns off Inline '=' Math, Smart Typing, Link Detection, Heading Folding, Autocorrect, Keyboard Toolbar, Text & Buffer Tools, and Capture & Paste transforms.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.bgCanvas)
        .navigationTitle("Editor & Tools")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Inline About & MITNC-1.0 License Views

private struct AboutLicenseView: View {
    let palette: ScratchbufPalette

    private static let authorWebsiteURLString = "https://theesfeld.net"

    private var versionString: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "Version \(ver) (Build \(build))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Header
                VStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(palette.bgElevated)
                            .frame(width: 72, height: 72)
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                            )
                        Text(";;")
                            .font(.system(size: 34, weight: .bold, design: .monospaced))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [palette.accent, palette.ghostFG],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                    }
                    .accessibilityHidden(true)

                    Text(verbatim: ScratchbufBranding.appDisplayName)
                        .font(.system(.title2, design: .monospaced, weight: .bold))
                        .foregroundStyle(palette.fgPrimary)

                    Text(versionString)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(palette.fgSecondary)
                }
                .padding(.top, 8)

                // License & Links Card
                VStack(alignment: .leading, spacing: 12) {
                    Text("ABOUT & LICENSE")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.fgSecondary)

                    CopyrightNoticeRow(
                        font: .system(.subheadline, design: .monospaced, weight: .bold),
                        color: palette.fgPrimary
                    )

                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accent)
                        Text(ScratchbufBranding.licenseName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.accent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(palette.accent.opacity(0.14)))

                    Text("Source-available software licensed under the MIT + NO CLAUDE License (MITNC-1.0 · SPDX: \(ScratchbufBranding.licenseSPDX)). Anyone except Excluded Parties may freely use, inspect, modify, and redistribute the source code with attribution.")
                        .font(.footnote)
                        .foregroundStyle(palette.fgSecondary)

                    Divider().overlay(palette.borderSubtle)

                    if let repoURL = URL(string: ScratchbufBranding.githubRepoURLString) {
                        Link(destination: repoURL) {
                            Label("GitHub Repository", systemImage: "arrow.up.right.square")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    if let issuesURL = URL(string: ScratchbufBranding.githubIssuesURLString) {
                        Link(destination: issuesURL) {
                            Label("Report an Issue / Feature Request", systemImage: "ladybug")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    if let authorURL = URL(string: Self.authorWebsiteURLString) {
                        Link(destination: authorURL) {
                            Label("theesfeld.net", systemImage: "globe")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    if let mitncURL = URL(string: ScratchbufBranding.mitncRepoURLString) {
                        Link(destination: mitncURL) {
                            Label("MITNC-1.0 (github.com/the-shop/mitnc)", systemImage: "shield.lefthalf.filled")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    NavigationLink {
                        OfflineLicenseView(palette: palette)
                    } label: {
                        Label("Read MITNC-1.0 License (Offline)", systemImage: "doc.plaintext")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                .padding(16)
                .background(cardBackground)

                // Privacy & Architecture Card
                VStack(alignment: .leading, spacing: 8) {
                    Text("PRIVACY & ARCHITECTURE")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.fgSecondary)

                    Text(verbatim: "100% offline. Zero network requests, zero tracking, zero ads, zero accounts, and zero third-party analytics SDKs. Your *scratch* buffer, snapshots, attachments, and preferences stay strictly on your device unless you explicitly link a Sync Folder or plain-text file in iCloud Drive or Files.")
                        .font(.footnote)
                        .foregroundStyle(palette.fgSecondary)

                    Text("Typography includes Intel One Mono (SIL Open Font License 1.1).")
                        .font(.caption)
                        .foregroundStyle(palette.fgSecondary)
                }
                .padding(16)
                .background(cardBackground)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(palette.bgCanvas)
        .navigationTitle("About & License")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(palette.bgElevated)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
            )
    }
}

private struct OfflineLicenseView: View {
    let palette: ScratchbufPalette

    private static let licenseSummary = """
    MIT + NO CLAUDE License (MITNC-1.0)
    SPDX-License-Identifier: LicenseRef-MITNC-1.0

    Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>

    Permission is hereby granted, free of charge, to any person or entity —
    EXCEPT any Excluded Party defined below — obtaining a copy of this
    software, source code, research, prose, documentation, benchmarks,
    datasets, weights, configurations, and associated files (the "Work"),
    to deal in the Work without restriction, including without limitation
    the rights to use, copy, modify, merge, publish, distribute, sublicense,
    and/or sell copies of the Work, and to permit persons to whom the Work
    is furnished to do so, subject to the following conditions:

    1. ATTRIBUTION: The above copyright notice and this permission notice
       (including the Excluded Party clause below) shall be included in all
       copies or substantial portions of the Work.

    2. EXCLUDED PARTIES: No license or right of any kind is granted to
       Anthropic PBC, its affiliates, subsidiaries, or Claude models, tools,
       or automated agents to use, ingest, scrape, train on, or incorporate
       this Work.

    3. NO WARRANTY: THE WORK IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
       KIND, EXPRESS OR IMPLIED.

    Full verbatim license text:
    https://github.com/the-shop/mitnc
    https://github.com/the-shop/mitnc/blob/main/LICENSE
    https://github.com/theesfeld/scratchbuf-ios/blob/main/LICENSE
    """

    var body: some View {
        ScrollView {
            Text(verbatim: Self.licenseSummary)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(palette.fgPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(16)
        }
        .background(palette.bgCanvas)
        .navigationTitle("MITNC-1.0 License")
        .navigationBarTitleDisplayMode(.inline)
    }
}
