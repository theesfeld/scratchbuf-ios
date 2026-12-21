// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import PhotosUI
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
    @State private var activeFileImporter: ActiveFileImporterKind = .importText
    @State private var pendingSettingsFileImporter: ActiveFileImporterKind?
    @State private var showPhotosPicker = false
    @State private var showDocumentScanner = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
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
        .onChange(of: store.settingsTriggerID) { _, _ in
            showSettingsSheet = true
        }
        .onChange(of: store.archivesTriggerID) { _, _ in
            showArchivesSheet = true
        }
        .onChange(of: store.exportTriggerID) { _, _ in
            presentDefaultExport()
        }
        .sheet(
            isPresented: $showSettingsSheet,
            onDismiss: {
                if let pendingKind = pendingSettingsFileImporter {
                    pendingSettingsFileImporter = nil
                    presentFileImporter(pendingKind)
                }
            }
        ) {
            SettingsSheet(
                store: store,
                preferences: preferences,
                haptics: haptics,
                palette: palette,
                onLinkSyncFolder: {
                    pendingSettingsFileImporter = .linkSyncFolder
                    showSettingsSheet = false
                },
                onLinkSyncFile: {
                    pendingSettingsFileImporter = .linkSyncFile
                    showSettingsSheet = false
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.bgCanvas)
            .scratchbufTrailingSheet()
        }
        .sheet(isPresented: $showArchivesSheet) {
            ArchivesSheet(store: store, preferences: preferences, haptics: haptics, palette: palette)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(palette.bgCanvas)
                .scratchbufTrailingSheet()
        }
        .quickLookPreview($store.previewAttachmentURL)
        .onChange(of: store.previewAttachmentURL) { _, newVal in
            if newVal == nil {
                store.dismissAttachmentPreview()
            }
        }
        #if canImport(UIKit)
        .sheet(
            isPresented: Binding(
                get: { store.shareAttachmentURL != nil },
                set: { isPresented in
                    if !isPresented {
                        store.dismissAttachmentShare()
                    }
                }
            ),
            onDismiss: {
                store.dismissAttachmentShare()
            }
        ) {
            if let shareURL = store.shareAttachmentURL {
                AttachmentActivityShareView(url: shareURL) { [store = self.store] in
                    store.dismissAttachmentShare()
                }
                .ignoresSafeArea()
            }
        }
        .sheet(isPresented: $showDocumentScanner) {
            DocumentScannerView(
                onScanCompleted: { pdfURL in
                    showDocumentScanner = false
                    Task { @MainActor in
                        defer { try? FileManager.default.removeItem(at: pdfURL) }
                        _ = await store.attachFromStagedFile(
                            url: pdfURL,
                            suggestedName: "scan.pdf",
                            preferredExtension: "pdf",
                            preferences: preferences,
                            insertViaPendingSnippet: true
                        )
                    }
                },
                onCancel: {
                    showDocumentScanner = false
                },
                onError: { message in
                    showDocumentScanner = false
                    store.showToast(message, isError: true)
                }
            )
            .ignoresSafeArea()
        }
        #endif
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: 5,
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let picked = newItems
            selectedPhotoItems = []
            Task { @MainActor in
                await importPickedPhotos(picked)
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: activeFileImporter.allowedContentTypes,
            allowsMultipleSelection: activeFileImporter.allowsMultipleSelection
        ) { result in
            handleFileImporterResult(result, kind: activeFileImporter)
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
        .alert(
            "Delete Attachment?",
            isPresented: Binding(
                get: { store.pendingDeleteAttachmentFilename != nil },
                set: { if !$0 { store.cancelDeleteAttachment() } }
            )
        ) {
            Button("Delete File & Link", role: .destructive) {
                haptics.warning()
                store.confirmDeleteAttachment(preferences: preferences)
            }
            Button("Cancel", role: .cancel) {
                store.cancelDeleteAttachment()
            }
        } message: {
            if let filename = store.pendingDeleteAttachmentFilename {
                Text(verbatim: "Remove \"\(filename)\" and its link from *scratch*? This cannot be undone.")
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
            "Link \(store.pendingLinkFilename ?? (store.pendingLinkTargetKind == .folder ? "Folder" : "File"))",
            isPresented: Binding(
                get: { store.pendingLinkURL != nil },
                set: { if !$0 { store.cancelPendingLink() } }
            ),
            titleVisibility: .visible
        ) {
            Button(store.pendingLinkTargetKind == .folder ? "Keep Local & Push to Folder" : "Keep Local & Push to File") {
                store.completePendingLink(choice: .keepLocalAndPush, preferences: preferences)
            }
            Button(store.pendingLinkTargetKind == .folder ? "Load From Folder" : "Load Linked File") {
                store.completePendingLink(choice: .loadLinkedFile, preferences: preferences)
            }
            Button("Merge Both") {
                store.completePendingLink(choice: .mergeBoth, preferences: preferences)
            }
            Button("Cancel", role: .cancel) {
                store.cancelPendingLink()
            }
        } message: {
            Text(verbatim: store.pendingLinkTargetKind == .folder
                ? "Both *scratch* and this folder's buffer contain text. Your current buffer will be saved to Archive Snapshots before syncing."
                : "Both *scratch* and this file contain text. Your current buffer will be saved to Archive Snapshots before syncing.")
        }
    }

    private func presentFileImporter(_ kind: ActiveFileImporterKind) {
        activeFileImporter = kind
        showFileImporter = true
    }

    private func handleFileImporterResult(_ result: Result<[URL], Error>, kind: ActiveFileImporterKind) {
        switch result {
        case .failure(let error):
            let nsError = error as NSError
            if !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                store.showToast(error.localizedDescription, isError: true)
            }
        case .success(let urls):
            guard !urls.isEmpty else { return }
            switch kind {
            case .importText:
                if let url = urls.first {
                    store.beginImport(from: url, preferences: preferences)
                }
            case .linkSyncFolder:
                if let url = urls.first {
                    store.beginLinkSyncFolder(url: url, preferences: preferences)
                }
            case .linkSyncFile:
                if let url = urls.first {
                    store.beginLinkSyncFile(url, preferences: preferences)
                }
            case .attachFiles:
                Task { @MainActor in
                    await importPickedAttachmentFiles(urls)
                }
            }
        }
    }

    private func importPickedPhotos(_ items: [PhotosPickerItem]) async {
        var insertedLinks: [String] = []

        for item in items {
            let fallbackExt = item.supportedContentTypes
                .first(where: { $0.preferredFilenameExtension != nil })?
                .preferredFilenameExtension
            do {
                guard let staged = try await item.loadTransferable(type: StagedPhotoTransferable.self) else {
                    continue
                }
                defer { try? FileManager.default.removeItem(at: staged.stagedURL) }
                let ext = staged.fileExtension.isEmpty ? fallbackExt : staged.fileExtension
                if let link = await store.attachFromStagedFile(
                    url: staged.stagedURL,
                    suggestedName: nil,
                    preferredExtension: ext,
                    preferences: preferences,
                    insertViaPendingSnippet: items.count == 1
                ) {
                    insertedLinks.append(link)
                }
            } catch {
                store.showToast(error.localizedDescription, isError: true)
            }
        }

        if items.count > 1, !insertedLinks.isEmpty {
            store.queuePendingInsertSnippet(insertedLinks.joined(separator: "\n"))
            if insertedLinks.count > 1 {
                store.showToast("Attached \(insertedLinks.count) photos")
            }
        }
    }

    private func importPickedAttachmentFiles(_ urls: [URL]) async {
        var insertedLinks: [String] = []

        for url in urls {
            do {
                let staged = try await stageSecurityScopedFileForAttachment(url)
                defer { try? FileManager.default.removeItem(at: staged.stagedURL) }
                let ext = staged.fileExtension.isEmpty ? nil : staged.fileExtension
                if let link = await store.attachFromStagedFile(
                    url: staged.stagedURL,
                    suggestedName: staged.suggestedName,
                    preferredExtension: ext,
                    preferences: preferences,
                    insertViaPendingSnippet: urls.count == 1
                ) {
                    insertedLinks.append(link)
                }
            } catch {
                store.showToast(error.localizedDescription, isError: true)
            }
        }

        if urls.count > 1, !insertedLinks.isEmpty {
            store.queuePendingInsertSnippet(insertedLinks.joined(separator: "\n"))
            if insertedLinks.count > 1 {
                store.showToast("Attached \(insertedLinks.count) files")
            }
        }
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
                        Button {
                            haptics.subtleTap()
                            showPhotosPicker = true
                        } label: {
                            Label("Attach Photo…", systemImage: "photo")
                        }

                        Button {
                            haptics.subtleTap()
                            presentFileImporter(.attachFiles)
                        } label: {
                            Label("Attach File…", systemImage: "paperclip")
                        }

                        #if canImport(UIKit)
                        if DocumentScannerView.isSupported {
                            Button {
                                haptics.subtleTap()
                                showDocumentScanner = true
                            } label: {
                                Label("Scan Document…", systemImage: "doc.viewfinder")
                            }
                        }
                        #endif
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
                            presentFileImporter(.importText)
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

// MARK: - Unified File Importer Kind, Photo Transferable & Attachment Share Sheet

private enum ActiveFileImporterKind: Equatable, Sendable {
    case importText
    case linkSyncFolder
    case linkSyncFile
    case attachFiles

    var allowedContentTypes: [UTType] {
        switch self {
        case .importText:
            [.plainText, .text, .scratchbufMarkdown, .scratchbufOrg, .sourceCode, .json, .commaSeparatedText]
        case .linkSyncFolder:
            [.folder]
        case .linkSyncFile:
            [.plainText, .text, .scratchbufMarkdown, .scratchbufOrg]
        case .attachFiles:
            [.item]
        }
    }

    var allowsMultipleSelection: Bool {
        self == .attachFiles
    }
}

private struct StagedPhotoTransferable: Transferable, Sendable {
    let stagedURL: URL
    let fileExtension: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try Self.copyReceivedFile(received.file)
        }
        FileRepresentation(importedContentType: .image) { received in
            try Self.copyReceivedFile(received.file)
        }
        FileRepresentation(importedContentType: .item) { received in
            try Self.copyReceivedFile(received.file)
        }
    }

    private static func copyReceivedFile(_ sourceURL: URL) throws -> StagedPhotoTransferable {
        let fm = FileManager.default
        let vals = try? sourceURL.resourceValues(forKeys: [.fileSizeKey])
        if let size = vals?.fileSize, size > ScratchbufDocumentIO.maxAttachmentBytes {
            throw ScratchbufIOError.attachmentExceedsSizeLimit(bytes: Int64(size))
        }
        let ext = sourceURL.pathExtension
        let tempFilename = ext.isEmpty
            ? "scratchbuf-photo-\(UUID().uuidString)"
            : "scratchbuf-photo-\(UUID().uuidString).\(ext)"
        let destinationURL = fm.temporaryDirectory.appendingPathComponent(tempFilename)
        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        try fm.copyItem(at: sourceURL, to: destinationURL)
        return StagedPhotoTransferable(stagedURL: destinationURL, fileExtension: ext)
    }
}

private struct StagedIncomingAttachment: Sendable {
    let stagedURL: URL
    let suggestedName: String
    let fileExtension: String
}

private func stageSecurityScopedFileForAttachment(_ sourceURL: URL) async throws -> StagedIncomingAttachment {
    try await Task.detached(priority: .utility) {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        let fm = FileManager.default
        try? fm.startDownloadingUbiquitousItem(at: sourceURL)

        let originalName = sourceURL.lastPathComponent
        let ext = sourceURL.pathExtension
        let tempFilename = ext.isEmpty
            ? "scratchbuf-incoming-\(UUID().uuidString)"
            : "scratchbuf-incoming-\(UUID().uuidString).\(ext)"
        let stagedURL = fm.temporaryDirectory.appendingPathComponent(tempFilename)

        var coordError: NSError?
        var copyResult: Result<Void, Error> = .success(())
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordError) { readURL in
            do {
                let vals = try? readURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if vals?.isDirectory == true {
                    copyResult = .failure(ScratchbufIOError.invalidAttachmentFilename(readURL.lastPathComponent))
                    return
                }
                if let size = vals?.fileSize, size > ScratchbufDocumentIO.maxAttachmentBytes {
                    copyResult = .failure(ScratchbufIOError.attachmentExceedsSizeLimit(bytes: Int64(size)))
                    return
                }
                if fm.fileExists(atPath: stagedURL.path) {
                    try? fm.removeItem(at: stagedURL)
                }
                try fm.copyItem(at: readURL, to: stagedURL)
            } catch {
                copyResult = .failure(error)
            }
        }
        if let coordError {
            try? fm.removeItem(at: stagedURL)
            throw coordError
        }
        do {
            try copyResult.get()
        } catch {
            try? fm.removeItem(at: stagedURL)
            throw error
        }
        return StagedIncomingAttachment(
            stagedURL: stagedURL,
            suggestedName: originalName,
            fileExtension: ext
        )
    }.value
}

#if canImport(UIKit)
private struct AttachmentActivityShareView: UIViewControllerRepresentable {
    let url: URL
    let onComplete: @MainActor @Sendable () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: [url],
            applicationActivities: nil
        )
        let completion = onComplete
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in
                completion()
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
