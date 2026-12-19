// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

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
    @State private var showAboutSheet = false
    @State private var showFileImporter = false
    @State private var showLinkSyncPicker = false
    @State private var showFileExporter = false
    @State private var exportFormat: ScratchbufExportFormat = .txt
    @State private var exportDocument = ScratchbufExportDocument(content: "")

    private var palette: ScratchbufPalette {
        preferences.resolvedPalette(colorScheme: systemColorScheme, contrast: systemContrast)
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            palette.bgCanvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChromeBar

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
            }

            if let toast = store.toast {
                toastOverlay(toast)
                    .padding(.bottom, 14)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .preferredColorScheme(preferences.preferredColorScheme)
        .tint(palette.accent)
        .onChange(of: preferences.markdownEnabled) { _, _ in
            store.reanalyze(preferences: preferences)
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .onChange(of: preferences.orgModeEnabled) { _, enabled in
            if !enabled {
                store.foldState.foldedHeadings.removeAll()
            }
            store.reanalyze(preferences: preferences)
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .onChange(of: preferences.ghostMathEnabled) { _, _ in
            store.reanalyze(preferences: preferences)
        }
        .onChange(of: preferences.thousandsSep) { _, _ in
            store.reanalyze(preferences: preferences)
        }
        .onChange(of: preferences.themeID) { _, newTheme in
            AppIconManager.syncIfNeeded(theme: newTheme, matchIconToTheme: preferences.matchIconToTheme)
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .onChange(of: preferences.oledBlack) { _, _ in
            store.publishKeychainSnapshot(preferences: preferences)
        }
        .onChange(of: preferences.matchIconToTheme) { _, match in
            AppIconManager.syncIfNeeded(theme: preferences.themeID, matchIconToTheme: match)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheet(
                store: store,
                preferences: preferences,
                haptics: haptics,
                palette: palette,
                onOpenArchives: {
                    showSettingsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showArchivesSheet = true
                    }
                },
                onLinkSyncFile: {
                    showSettingsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showLinkSyncPicker = true
                    }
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
        .sheet(isPresented: $showAboutSheet) {
            AboutSheet(palette: palette)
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
            Text("Choose whether to append this file to *scratch* or replace the current buffer (a backup snapshot is saved automatically).")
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
                if let url = store.pendingLinkURL, let remote = store.pendingLinkRemoteText {
                    try? store.completeLinkSyncFile(url: url, remoteText: remote, choice: .keepLocalAndPush, preferences: preferences)
                }
            }
            Button("Load Linked File") {
                if let url = store.pendingLinkURL, let remote = store.pendingLinkRemoteText {
                    try? store.completeLinkSyncFile(url: url, remoteText: remote, choice: .loadLinkedFile, preferences: preferences)
                }
            }
            Button("Merge Both") {
                if let url = store.pendingLinkURL, let remote = store.pendingLinkRemoteText {
                    try? store.completeLinkSyncFile(url: url, remoteText: remote, choice: .mergeBoth, preferences: preferences)
                }
            }
            Button("Cancel", role: .cancel) {
                store.pendingLinkURL = nil
                store.pendingLinkRemoteText = nil
            }
        } message: {
            Text("Both *scratch* and this file contain text. Your current buffer will be saved to Archive Snapshots before syncing.")
        }
    }

    // MARK: - Single Unobtrusive Top Bar (`*scratch* ▾` + conditional Org Collapse/Expand)

    private var topChromeBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Menu {
                    Section {
                        Button {
                            haptics.subtleTap()
                            store.pasteAndAppendFromClipboard(preferences: preferences)
                        } label: {
                            Label("Paste & Append to Bottom", systemImage: "doc.on.clipboard")
                        }

                        Button {
                            haptics.subtleTap()
                            #if canImport(UIKit)
                            UIPasteboard.general.string = store.bufferText
                            #endif
                            store.showToast("Copied \(store.analysis.stats.lines) lines")
                        } label: {
                            Label("Copy Entire Buffer", systemImage: "doc.on.doc")
                        }
                        .disabled(store.bufferText.isEmpty)
                    }

                    Section {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Import File (.org / .md / .txt)…", systemImage: "square.and.arrow.down")
                        }

                        Menu {
                            ForEach(ScratchbufExportFormat.allCases) { fmt in
                                Button(fmt.label) {
                                    exportFormat = fmt
                                    exportDocument = ScratchbufExportDocument(content: store.bufferText)
                                    showFileExporter = true
                                }
                            }
                        } label: {
                            Label("Export Buffer…", systemImage: "square.and.arrow.up")
                        }
                        .disabled(store.bufferText.isEmpty)

                        if store.syncState.status == .active || store.syncState.status == .conflictResolved {
                            Button {
                                store.syncWithLinkedFile(preferences: preferences)
                            } label: {
                                Label("Sync Now (\(store.syncState.linkedFilename ?? "File"))", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Button(role: .destructive) {
                                store.unlinkSyncFile()
                            } label: {
                                Label("Unlink File Sync", systemImage: "icloud.slash")
                            }
                        } else {
                            Button {
                                showLinkSyncPicker = true
                            } label: {
                                Label("Link Files / iCloud Sync…", systemImage: "icloud")
                            }
                        }
                    }

                    Section {
                        if store.liveActivity.isPinned {
                            Button {
                                store.unpinDynamicIsland(preferences: preferences)
                            } label: {
                                Label("Unpin from Dynamic Island", systemImage: "pin.slash")
                            }
                        } else {
                            Button {
                                store.pinCurrentLineToDynamicIsland(preferences: preferences)
                            } label: {
                                Label("Pin Current Line to Island", systemImage: "pin")
                            }
                            .disabled(store.bufferText.isEmpty)
                        }

                        Button {
                            showArchivesSheet = true
                        } label: {
                            Label("Archive Snapshots (\(store.archiveStore.snapshots.count))", systemImage: "archivebox")
                        }

                        Button(role: .destructive) {
                            haptics.warning()
                            store.clearBufferWithAutoArchive(preferences: preferences)
                        } label: {
                            Label("Clear Buffer (Auto-Archives)", systemImage: "trash")
                        }
                        .disabled(store.bufferText.isEmpty)
                    }

                    Section {
                        Button {
                            showSettingsSheet = true
                        } label: {
                            Label("Appearance & Settings", systemImage: "slider.horizontal.3")
                        }

                        Button {
                            showAboutSheet = true
                        } label: {
                            Label("About *scratch*", systemImage: "info.circle")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(ScratchbufBranding.appDisplayName)
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(palette.fgPrimary)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.fgSecondary)
                        if store.syncState.status == .active {
                            Circle()
                                .fill(palette.checkboxDone)
                                .frame(width: 6, height: 6)
                        } else if store.syncState.status == .error {
                            Circle()
                                .fill(palette.danger)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .contentShape(Capsule())
                }
                .scratchbufChromePill(palette: palette, finish: preferences.glassFinish)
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
                            .frame(width: 36, height: 36)
                            .contentShape(Capsule())
                    }
                    .scratchbufChromePill(palette: palette, finish: preferences.glassFinish)
                    .accessibilityLabel("Collapse or expand all Org headings")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func toastOverlay(_ toast: ScratchbufToastMessage) -> some View {
        HStack(spacing: 12) {
            Text(toast.text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(toast.isError ? palette.danger : palette.fgPrimary)
                .lineLimit(2)

            if toast.canUndo {
                Button("Undo") {
                    haptics.subtleTap()
                    store.undoLastClear(preferences: preferences)
                }
                .font(.footnote.weight(.bold))
                .foregroundStyle(palette.accent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .scratchbufChromePill(palette: palette, finish: preferences.glassFinish)
        .padding(.horizontal, 20)
        .onTapGesture {
            store.dismissToast()
        }
    }

    private func handleHardwareShortcut(_ action: String) {
        switch action {
        case "settings": showSettingsSheet = true
        case "archives": showArchivesSheet = true
        case "clear": store.clearBufferWithAutoArchive(preferences: preferences)
        default: break
        }
    }
}
