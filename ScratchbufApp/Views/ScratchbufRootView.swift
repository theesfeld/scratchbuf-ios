// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Minimal, zero-tab root view for `*scratch*` on iPhone & iPadOS 26.
public struct ScratchbufRootView: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showSettingsSheet = false
    @State private var showArchivesSheet = false
    @State private var showFileImporter = false
    @State private var showLinkSyncPicker = false
    @State private var presentLinkSyncAfterSettings = false
    @State private var showFileExporter = false
    @State private var exportFormat: ScratchbufExportFormat = .md
    @State private var exportDocument = ScratchbufExportDocument(content: "")

    private var palette: ScratchbufPalette {
        ScratchbufPalette.resolve(
            theme: preferences.themeID,
            colorScheme: systemColorScheme,
            contrast: systemContrast,
            oledBlack: preferences.oledBlack
        )
    }

    private var isAnyOrgHeadingExpanded: Bool {
        store.analysis.orgHeadings.contains {
            $0.subtreeUtf16Len > 0 && store.foldVisibility(for: $0) == .expanded
        }
    }

    private var isSyncActive: Bool {
        preferences.icloudSyncEnabled
            && (store.syncState.status == .active || store.syncState.status == .conflictResolved)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            palette.bgCanvas
                .ignoresSafeArea()

            #if canImport(UIKit)
            ScratchEditorView(
                store: store,
                preferences: preferences,
                palette: palette,
                haptics: haptics,
                onHardwareShortcut: handleHardwareShortcut(_:)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif

            // Floating single-layer Liquid Glass chrome bar (text scrolls cleanly underneath)
            VStack(spacing: 8) {
                topChromeBar

                if let toast = store.toast {
                    toastOverlay(toast)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.86), value: store.toast?.id)
        }
        .preferredColorScheme(preferences.preferredColorScheme)
        .tint(palette.accent)
        .onChange(of: preferences.formatMode) { _, mode in
            if mode != .orgMode {
                store.foldState.foldedHeadings.removeAll()
            }
            store.reanalyze(preferences: preferences)
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .onChange(of: preferences.ghostMathEnabled) { _, _ in
            store.reanalyze(preferences: preferences)
        }
        .onChange(of: preferences.themeID) { _, _ in
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .onChange(of: preferences.oledBlack) { _, _ in
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .sheet(
            isPresented: $showSettingsSheet,
            onDismiss: {
                if presentLinkSyncAfterSettings {
                    presentLinkSyncAfterSettings = false
                    showLinkSyncPicker = true
                }
            }
        ) {
            SettingsSheet(
                store: store,
                preferences: preferences,
                haptics: haptics,
                palette: palette,
                onLinkSyncFile: {
                    presentLinkSyncAfterSettings = true
                    showSettingsSheet = false
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.bgCanvas)
        }
        .sheet(isPresented: $showArchivesSheet) {
            ArchivesSheet(store: store, preferences: preferences, haptics: haptics, palette: palette)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(palette.bgCanvas)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText, .text, .scratchbufMarkdown, .scratchbufOrg, .sourceCode, .json, .commaSeparatedText],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                store.beginImport(from: url, preferences: preferences)
            }
        }
        .fileImporter(
            isPresented: $showLinkSyncPicker,
            allowedContentTypes: [.plainText, .text, .scratchbufMarkdown, .scratchbufOrg],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                store.beginLinkSyncFile(url, preferences: preferences)
            }
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: exportFormat.contentType,
            defaultFilename: exportFormat.defaultFilename
        ) { result in
            if case .success = result {
                store.showToast("Exported \(exportFormat.defaultFilename)")
            }
        }
        .confirmationDialog(
            "Import \(store.pendingImportFilename ?? "File")",
            isPresented: Binding(
                get: { store.pendingImportText != nil },
                set: { if !$0 { store.pendingImportText = nil; store.pendingImportFilename = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Append to Bottom") {
                if let text = store.pendingImportText {
                    store.applyImportedText(text, filename: store.pendingImportFilename ?? "file", mode: .append, preferences: preferences)
                }
            }
            Button("Replace (Auto-Archives Current)", role: .destructive) {
                if let text = store.pendingImportText {
                    store.applyImportedText(text, filename: store.pendingImportFilename ?? "file", mode: .replaceWithAutoArchive, preferences: preferences)
                }
            }
            Button("Cancel", role: .cancel) {
                store.pendingImportText = nil
                store.pendingImportFilename = nil
            }
        } message: {
            Text(verbatim: "Choose whether to append this file to *scratch* or replace the current buffer (a backup snapshot is saved automatically).")
        }
        .confirmationDialog(
            "Link \(store.pendingLinkFilename ?? "File")",
            isPresented: Binding(
                get: { store.pendingLinkURL != nil },
                set: { if !$0 { store.pendingLinkURL = nil; store.pendingLinkRemoteText = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Keep Local & Push to File") {
                completePendingLink(choice: .keepLocalAndPush)
            }
            Button("Load Linked File") {
                completePendingLink(choice: .loadLinkedFile)
            }
            Button("Merge Both") {
                completePendingLink(choice: .mergeBoth)
            }
            Button("Cancel", role: .cancel) {
                store.pendingLinkURL = nil
                store.pendingLinkRemoteText = nil
            }
        } message: {
            Text(verbatim: "Both *scratch* and this file contain text. Your current buffer will be saved to Archive Snapshots before syncing.")
        }
    }

    private func completePendingLink(choice: ScratchbufInitialSyncChoice) {
        guard let url = store.pendingLinkURL, let remote = store.pendingLinkRemoteText else { return }
        store.completeLinkSyncFile(url: url, remoteText: remote, choice: choice, preferences: preferences)
    }

    private func presentDefaultExport() {
        guard !store.bufferText.isEmpty else { return }
        exportFormat = store.exportDefaultFormat(for: preferences)
        exportDocument = ScratchbufExportDocument(content: store.bufferText)
        showFileExporter = true
    }

    // MARK: - Single Unobtrusive Top Bar (`*scratch* ▾` + conditional Org Collapse/Expand)

    private var topChromeBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Menu {
                    Section {
                        Button {
                            haptics.subtleTap()
                            store.requestFind()
                        } label: {
                            Label("Find in Buffer…", systemImage: "magnifyingglass")
                        }
                        .disabled(store.bufferText.isEmpty)

                        Button {
                            haptics.subtleTap()
                            store.requestJumpToBottom()
                        } label: {
                            Label("Jump to Bottom", systemImage: "arrow.down.to.line")
                        }
                        .disabled(store.bufferText.isEmpty)

                        PasteButton(payloadType: String.self) { [store = self.store, preferences = self.preferences, haptics = self.haptics] strings in
                            let joined = strings.joined(separator: "\n")
                            Task { @MainActor in
                                haptics.subtleTap()
                                store.appendPastedText(joined, preferences: preferences)
                            }
                        }
                        .accessibilityLabel("Paste & Append to Bottom")
                    }

                    Section {
                        ShareLink(item: store.bufferText) {
                            Label("Share…", systemImage: "square.and.arrow.up")
                        }
                        .disabled(store.bufferText.isEmpty)

                        Button {
                            presentDefaultExport()
                        } label: {
                            Label("Export File…", systemImage: "doc.badge.arrow.up")
                        }
                        .disabled(store.bufferText.isEmpty)

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Import File…", systemImage: "square.and.arrow.down")
                        }
                    }

                    if (preferences.orgModeEnabled && !store.analysis.orgHeadings.isEmpty) || isSyncActive {
                        Section {
                            if preferences.orgModeEnabled && !store.analysis.orgHeadings.isEmpty {
                                Button {
                                    haptics.foldCycle()
                                    store.toggleCollapseExpandAll(preferences: preferences)
                                } label: {
                                    Label(
                                        isAnyOrgHeadingExpanded ? "Collapse All" : "Expand All",
                                        systemImage: isAnyOrgHeadingExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                                    )
                                }
                            }

                            if isSyncActive {
                                Button {
                                    store.syncWithLinkedFile(preferences: preferences)
                                } label: {
                                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                        }
                    }

                    Section {
                        Button {
                            showArchivesSheet = true
                        } label: {
                            Label("Archive Snapshots (\(store.archiveStore.snapshots.count))", systemImage: "archivebox")
                        }

                        Button(role: .destructive) {
                            haptics.warning()
                            store.clearBufferWithAutoArchive(preferences: preferences)
                        } label: {
                            Label("Clear Buffer", systemImage: "trash")
                        }
                        .disabled(store.bufferText.isEmpty)
                    }

                    Section {
                        Button {
                            showSettingsSheet = true
                        } label: {
                            Label("Settings", systemImage: "slider.horizontal.3")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: ScratchbufBranding.appDisplayName)
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(palette.fgPrimary)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.fgSecondary)
                        if preferences.icloudSyncEnabled && store.syncState.status == .active {
                            Circle()
                                .fill(palette.checkboxDone)
                                .frame(width: 6, height: 6)
                        } else if preferences.icloudSyncEnabled && store.syncState.status == .error {
                            Circle()
                                .fill(palette.danger)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .scratchbufGlassSurface(palette: palette)
                .accessibilityLabel("Scratch buffer menu")

                Spacer(minLength: 0)

                if preferences.orgModeEnabled && !store.analysis.orgHeadings.isEmpty {
                    Button {
                        haptics.foldCycle()
                        store.toggleCollapseExpandAll(preferences: preferences)
                    } label: {
                        Image(systemName: "arrow.up.and.down.text.horizontal")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.fgPrimary)
                            .frame(width: 44, height: 44)
                            .contentShape(Capsule())
                    }
                    .scratchbufGlassSurface(palette: palette)
                    .accessibilityLabel("Collapse or expand all Org headings")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func toastOverlay(_ toast: ScratchbufToastMessage) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: toast.text)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(toast.isError ? palette.danger : palette.fgPrimary)
                    .lineLimit(2)
                    .padding(.leading, 16)
                    .padding(.vertical, 10)
                    .padding(.trailing, toast.canUndo ? 4 : 16)

                if toast.canUndo {
                    Button {
                        haptics.subtleTap()
                        store.undoLastClear(preferences: preferences)
                    } label: {
                        Text("Undo")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                }
            }
            .scratchbufGlassSurface(palette: palette, interactive: toast.canUndo)
            .padding(.horizontal, 20)
            .contentShape(Capsule())
            .onTapGesture {
                if !toast.canUndo {
                    store.dismissToast()
                }
            }
        }
    }

    @MainActor
    private func handleHardwareShortcut(_ action: String) {
        switch action {
        case "settings":
            showSettingsSheet = true
        case "archives":
            showArchivesSheet = true
        case "clear":
            haptics.warning()
            store.clearBufferWithAutoArchive(preferences: preferences)
        case "paste_append":
            haptics.subtleTap()
            store.pasteAndAppendFromClipboard(preferences: preferences)
        case "export":
            presentDefaultExport()
        case "find":
            store.requestFind()
        case "jump_bottom":
            store.requestJumpToBottom()
        default:
            break
        }
    }
}
