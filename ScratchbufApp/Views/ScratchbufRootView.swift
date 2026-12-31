// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
#if canImport(EventKitUI)
import EventKitUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Minimal, zero-tab root view for `*scratch*` on iPhone & iPadOS 26+.
///
/// Performance contract: `body` never reads `store.bufferText` or `store.analysis`
/// directly — all chrome state flows through cheap edge properties on `ScratchbufStore`
/// isolated inside `TopChromeBar` and `ToastBannerView`.
public struct ScratchbufRootView: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let haptics: HapticsEngine
    var importTriggerID: Int = 0
    var isPrivacyLocked: Bool = false

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var activeSheet: ActiveRootSheet?
    @State private var queuedSheet: ActiveRootSheet?
    @State private var showFileImporter = false
    @State private var activeFileImporter: ActiveFileImporterKind = .importText
    @State private var pendingFileImporterKind: ActiveFileImporterKind?
    @State private var shouldReopenSettingsOnLinkCancel = false
    @State private var showPhotosPicker = false
    @State private var pendingPhotosPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileExporter = false
    @State private var pendingFileExporter = false
    @State private var exportFormat: ScratchbufExportFormat = .md
    @State private var exportDocument: ScratchbufExportDocument?
    @State private var presentedQuickLookURL: URL?
    @State private var pendingQuickLookURL: URL?
    @State private var stagingStatusMessage: String?
    @State private var showImportConfirmation = false

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        peerSyncManager: ScratchbufPeerSyncManager,
        haptics: HapticsEngine,
        importTriggerID: Int = 0,
        isPrivacyLocked: Bool = false
    ) {
        self.store = store
        self.preferences = preferences
        self.peerSyncManager = peerSyncManager
        self.haptics = haptics
        self.importTriggerID = importTriggerID
        self.isPrivacyLocked = isPrivacyLocked
    }

    private var palette: ScratchbufPalette {
        preferences.resolvedPalette(
            colorScheme: systemColorScheme,
            contrast: systemContrast
        )
    }

    public var body: some View {
        let base = ZStack(alignment: .top) {
            palette.bgCanvas
                .ignoresSafeArea()

            #if canImport(UIKit)
            ScratchEditorView(
                store: store,
                preferences: preferences,
                palette: palette,
                haptics: haptics,
                isPrivacyLocked: isPrivacyLocked,
                onHardwareShortcut: handleHardwareShortcut(_:)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif

            // Floating single-layer Liquid Glass chrome bar (isolated subviews prevent editor invalidation)
            VStack(spacing: 8) {
                TopChromeBar(
                    store: store,
                    preferences: preferences,
                    haptics: haptics,
                    palette: palette,
                    onOpenOccurFilter: { presentOrQueueSheet(.occurFilter) },
                    onOpenHeadingJumper: { presentOrQueueSheet(.headingJumper) },
                    onOpenArrangeLines: { presentOrQueueSheet(.arrangeLines) },
                    onOpenPhotosPicker: { requestPhotosPicker() },
                    onOpenAttachFiles: { requestFileImporter(.attachFiles, fromSettings: false) },
                    onOpenDocumentScanner: { presentOrQueueSheet(.documentScanner) },
                    onShareBuffer: { presentLazyBufferShare() },
                    onExportFile: { presentDefaultExport() },
                    onImportFile: { requestFileImporter(.importText, fromSettings: false) },
                    onOpenArchives: { presentOrQueueSheet(.archives) },
                    onOpenSettings: { presentOrQueueSheet(.settings) }
                )

                if let busyMessage = stagingStatusMessage {
                    StagingStatusPill(message: busyMessage, palette: palette)
                        .transition(.opacity)
                }

                if let conflictMsg = peerSyncManager.conflictBannerMessage {
                    PeerSyncConflictBannerPill(
                        message: conflictMsg,
                        palette: palette,
                        onOpenArchives: { presentOrQueueSheet(.archives) },
                        onDismiss: { peerSyncManager.dismissConflictBanner() }
                    )
                    .transition(.opacity)
                }

                if let pairedBanner = peerSyncManager.recentlyPairedBanner {
                    PeerSyncRecentlyPairedPill(
                        banner: pairedBanner,
                        palette: palette,
                        onView: {
                            peerSyncManager.dismissRecentlyPairedBanner()
                            presentOrQueueSheet(.settings)
                        },
                        onUnpair: {
                            haptics.warning()
                            peerSyncManager.unpairPeer(peerID: pairedBanner.peerID)
                            peerSyncManager.dismissRecentlyPairedBanner()
                            store.showToast("Unpaired \(pairedBanner.peerName)")
                        },
                        onDismiss: {
                            peerSyncManager.dismissRecentlyPairedBanner()
                        }
                    )
                    .transition(.opacity)
                }

                ToastBannerView(
                    store: store,
                    preferences: preferences,
                    haptics: haptics,
                    palette: palette,
                    reduceMotion: reduceMotion
                )
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.86), value: stagingStatusMessage)
        }
        .preferredColorScheme(preferences.preferredColorScheme)
        .tint(palette.accent)

        return withDialogs(
            withModalPresenters(
                withAttachmentObservers(
                    withTriggerObservers(
                        withPreferenceObservers(base)
                    )
                )
            )
        )
    }

    private func withPreferenceObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: dynamicTypeSize) { _, _ in
                // Forces clean SwiftUI layout propagation when Dynamic Type changes live.
            }
            .onChange(of: preferences.formatMode) { _, _ in
                store.clearFoldedHeadings()
                store.reanalyze(preferences: preferences)
                store.publishKeychainSnapshot(preferences: preferences)
            }
            .onChange(of: preferences.ghostMathEnabled) { _, _ in
                store.reanalyze(preferences: preferences)
            }
            .onChange(of: preferences.arrangeAndSweepTasksEnabled) { _, _ in
                store.reanalyze(preferences: preferences)
            }
            .onChange(of: preferences.headingFoldingEnabled) { _, newValue in
                store.setHeadingFoldingEnabled(newValue, preferences: preferences)
            }
            .onChange(of: preferences.themeID) { _, _ in
                store.publishKeychainSnapshot(preferences: preferences)
            }
            .onChange(of: preferences.oledBlack) { _, _ in
                store.publishKeychainSnapshot(preferences: preferences)
            }
    }

    private func withTriggerObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: store.settingsTriggerID) { _, _ in
                presentOrQueueSheet(.settings)
            }
            .onChange(of: store.archivesTriggerID) { _, _ in
                presentOrQueueSheet(.archives)
            }
            .onChange(of: store.occurFilterTriggerID) { _, _ in
                presentOrQueueSheet(.occurFilter)
            }
            .onChange(of: store.arrangeLinesTriggerID) { _, _ in
                presentOrQueueSheet(.arrangeLines)
            }
            .onChange(of: store.exportTriggerID) { _, _ in
                presentDefaultExport()
            }
            .onChange(of: importTriggerID) { _, _ in
                requestFileImporter(.importText, fromSettings: false)
            }
            .onChange(of: isPrivacyLocked) { _, locked in
                if locked {
                    dismissAllPresentedModalsForPrivacyLock()
                }
            }
    }

    private func withAttachmentObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: store.quickCaptureTriggerID) { _, _ in
                queuedSheet = nil
                pendingFileImporterKind = nil
                pendingPhotosPicker = false
                pendingFileExporter = false
                exportDocument = nil
                pendingQuickLookURL = nil
                activeSheet = nil
                presentedQuickLookURL = nil
            }
            .onChange(of: store.pendingImportText) { _, newText in
                // Dismiss any competing modal sheet first; `handleActiveSheetDismissed` presents
                // the confirmation dialog cleanly after UIKit finishes dismissing the sheet.
                guard !isPrivacyLocked else {
                    showImportConfirmation = false
                    return
                }
                guard newText != nil else {
                    showImportConfirmation = false
                    return
                }
                if activeSheet == nil {
                    showImportConfirmation = true
                } else {
                    queuedSheet = nil
                    activeSheet = nil
                }
            }
            .onChange(of: store.previewAttachmentURL) { _, newURL in
                guard !isPrivacyLocked else {
                    pendingQuickLookURL = nil
                    presentedQuickLookURL = nil
                    return
                }
                guard let url = newURL else {
                    pendingQuickLookURL = nil
                    if presentedQuickLookURL != nil {
                        presentedQuickLookURL = nil
                    }
                    return
                }
                if activeSheet == nil {
                    presentedQuickLookURL = url
                } else {
                    pendingQuickLookURL = url
                    activeSheet = nil
                }
            }
            .onChange(of: store.shareAttachmentURL) { _, newURL in
                guard let url = newURL else { return }
                presentOrQueueSheet(.shareAttachment(url))
            }
            .onChange(of: store.pendingCalendarDraftText) { _, newText in
                guard let rawText = newText else { return }
                store.pendingCalendarDraftText = nil
                let draft = ScratchbufCalendarDraft.parse(from: rawText)
                presentOrQueueSheet(.calendarHandoff(draft))
            }
    }

    private func withModalPresenters<Content: View>(_ content: Content) -> some View {
        content
            .sheet(item: $activeSheet, onDismiss: handleActiveSheetDismissed) { sheet in
                sheetContent(for: sheet)
            }
            .quickLookPreview($presentedQuickLookURL)
            .onChange(of: presentedQuickLookURL) { _, newVal in
                if newVal == nil && pendingQuickLookURL == nil {
                    store.dismissAttachmentPreview()
                }
            }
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
            } onCancellation: {
                let reopenOnCancel = shouldReopenSettingsOnLinkCancel
                shouldReopenSettingsOnLinkCancel = false
                handleLinkPickerCancellationIfNeeded(kind: activeFileImporter, reopenSettings: reopenOnCancel)
            }
            .fileExporter(
                isPresented: $showFileExporter,
                item: exportDocument,
                contentTypes: [exportFormat.contentType],
                defaultFilename: exportFormat.defaultFilename
            ) { result in
                exportDocument = nil
                switch result {
                case .success:
                    store.showToast("Exported \(exportFormat.defaultFilename)")
                case .failure(let error):
                    let nsError = error as NSError
                    if !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                        store.showToast(error.localizedDescription, isError: true)
                    }
                }
            } onCancellation: {
                exportDocument = nil
            }
    }

    private func withDialogs<Content: View>(_ content: Content) -> some View {
        content
            .alert(
                "Delete Attachment?",
                isPresented: Binding(
                    get: { !isPrivacyLocked && store.pendingDeleteAttachmentFilename != nil },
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
                    get: { !isPrivacyLocked && showImportConfirmation && store.pendingImportText != nil },
                    set: { isPresented in
                        showImportConfirmation = isPresented
                        if !isPresented {
                            store.pendingImportText = nil
                            store.pendingImportFilename = nil
                        }
                    }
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
                    get: { !isPrivacyLocked && store.pendingLinkURL != nil },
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

    // MARK: - Sheet Coordination (Zero Competing Presentation Drops)

    @ViewBuilder
    private func sheetContent(for sheet: ActiveRootSheet) -> some View {
        switch sheet {
        case .settings:
            SettingsSheet(
                store: store,
                preferences: preferences,
                peerSyncManager: peerSyncManager,
                haptics: haptics,
                palette: palette,
                onLinkSyncFolder: {
                    requestFileImporter(.linkSyncFolder, fromSettings: true)
                },
                onLinkSyncFile: {
                    requestFileImporter(.linkSyncFile, fromSettings: true)
                }
            )
            .presentationDetents([.large])
            .presentationBackground(palette.bgCanvas)
            .scratchbufTrailingSheet(horizontalSizeClass: horizontalSizeClass)

        case .archives:
            ArchivesSheet(store: store, preferences: preferences, haptics: haptics, palette: palette)
                .presentationDetents([.large])
                .presentationBackground(palette.bgCanvas)
                .scratchbufTrailingSheet(horizontalSizeClass: horizontalSizeClass)

        case .headingJumper:
            HeadingJumperSheet(
                store: store,
                preferences: preferences,
                haptics: haptics,
                palette: palette
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.bgCanvas)
            .scratchbufTrailingSheet(horizontalSizeClass: horizontalSizeClass)

        case .occurFilter:
            OccurFilterSheet(
                store: store,
                preferences: preferences,
                haptics: haptics,
                palette: palette
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.bgCanvas)
            .scratchbufTrailingSheet(horizontalSizeClass: horizontalSizeClass)

        case .arrangeLines:
            ArrangeLinesSheet(
                store: store,
                preferences: preferences,
                haptics: haptics,
                palette: palette
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(palette.bgCanvas)
            .scratchbufTrailingSheet(horizontalSizeClass: horizontalSizeClass)

        case .documentScanner:
            #if canImport(UIKit)
            DocumentScannerView(
                onScanCompleted: { [store = self.store, preferences = self.preferences] pdfURL in
                    Task { @MainActor in
                        defer {
                            try? FileManager.default.removeItem(at: pdfURL)
                            stagingStatusMessage = nil
                        }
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
                    activeSheet = nil
                },
                onError: { [store = self.store] message in
                    stagingStatusMessage = nil
                    if activeSheet == .documentScanner {
                        activeSheet = nil
                    }
                    store.showToast(message, isError: true)
                },
                onScanStarted: { pageCount in
                    activeSheet = nil
                    let noun = pageCount == 1 ? "page" : "pages"
                    stagingStatusMessage = "Creating PDF from \(pageCount) scanned \(noun)…"
                }
            )
            .ignoresSafeArea()
            #endif

        case .shareBuffer(let text):
            #if canImport(UIKit)
            ActivityShareView(items: [text]) {
                activeSheet = nil
            }
            .ignoresSafeArea()
            #endif

        case .shareAttachment(let shareURL):
            #if canImport(UIKit)
            ActivityShareView(items: [shareURL]) { [store = self.store] in
                activeSheet = nil
                store.dismissAttachmentShare()
            }
            .ignoresSafeArea()
            #endif

        case .calendarHandoff(let draft):
            #if canImport(EventKit) && canImport(EventKitUI) && canImport(UIKit)
            CalendarEventEditSheet(draft: draft) { [store = self.store, haptics = self.haptics] action in
                activeSheet = nil
                if action == .saved {
                    haptics.commitSuccess()
                    store.showToast("Added to Calendar")
                }
            }
            .ignoresSafeArea()
            #endif
        }
    }

    private func dismissAllPresentedModalsForPrivacyLock() {
        queuedSheet = nil
        pendingFileImporterKind = nil
        shouldReopenSettingsOnLinkCancel = false
        pendingPhotosPicker = false
        pendingFileExporter = false
        exportDocument = nil
        pendingQuickLookURL = nil
        activeSheet = nil
        presentedQuickLookURL = nil
        showFileImporter = false
        showPhotosPicker = false
        showFileExporter = false
        showImportConfirmation = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        #endif
    }

    private func presentOrQueueSheet(_ sheet: ActiveRootSheet) {
        guard !isPrivacyLocked else { return }
        if activeSheet == nil {
            activeSheet = sheet
        } else if activeSheet != sheet {
            queuedSheet = sheet
            activeSheet = nil
        }
    }

    private func handleActiveSheetDismissed() {
        guard !isPrivacyLocked else {
            if store.shareAttachmentURL != nil {
                store.dismissAttachmentShare()
            }
            return
        }
        if let quickLookURL = pendingQuickLookURL {
            pendingQuickLookURL = nil
            presentedQuickLookURL = quickLookURL
            return
        }
        if pendingFileExporter {
            pendingFileExporter = false
            if exportDocument != nil {
                showFileExporter = true
                return
            }
        }
        if pendingPhotosPicker {
            pendingPhotosPicker = false
            showPhotosPicker = true
            return
        }
        if let pendingImporter = pendingFileImporterKind {
            pendingFileImporterKind = nil
            activeFileImporter = pendingImporter
            showFileImporter = true
            return
        }
        if let next = queuedSheet {
            queuedSheet = nil
            activeSheet = next
            return
        }
        if store.pendingImportText != nil {
            showImportConfirmation = true
        }
        if store.shareAttachmentURL != nil {
            store.dismissAttachmentShare()
        }
    }

    private func requestFileImporter(_ kind: ActiveFileImporterKind, fromSettings: Bool) {
        guard !isPrivacyLocked else { return }
        shouldReopenSettingsOnLinkCancel = fromSettings && (kind == .linkSyncFolder || kind == .linkSyncFile)
        if activeSheet != nil {
            queuedSheet = nil
            pendingPhotosPicker = false
            pendingFileExporter = false
            exportDocument = nil
            pendingFileImporterKind = kind
            activeSheet = nil
        } else {
            activeFileImporter = kind
            showFileImporter = true
        }
    }

    private func requestPhotosPicker() {
        guard !isPrivacyLocked else { return }
        if activeSheet != nil {
            queuedSheet = nil
            pendingFileImporterKind = nil
            pendingFileExporter = false
            exportDocument = nil
            pendingPhotosPicker = true
            activeSheet = nil
        } else {
            showPhotosPicker = true
        }
    }

    private func presentLazyBufferShare() {
        guard !isPrivacyLocked else { return }
        let text = store.bufferText
        guard !text.isEmpty else { return }
        presentOrQueueSheet(.shareBuffer(text))
    }

    private func presentDefaultExport() {
        guard !isPrivacyLocked else { return }
        let text = store.bufferText
        guard !text.isEmpty else { return }
        exportFormat = store.exportDefaultFormat(for: preferences)
        exportDocument = ScratchbufExportDocument(content: text, format: exportFormat)
        if activeSheet != nil {
            queuedSheet = nil
            pendingFileImporterKind = nil
            pendingPhotosPicker = false
            pendingFileExporter = true
            activeSheet = nil
        } else {
            showFileExporter = true
        }
    }

    // MARK: - File Importer & Photo / Attachment Staging

    private func handleFileImporterResult(_ result: Result<[URL], Error>, kind: ActiveFileImporterKind) {
        let reopenOnCancel = shouldReopenSettingsOnLinkCancel
        shouldReopenSettingsOnLinkCancel = false

        switch result {
        case .failure(let error):
            let nsError = error as NSError
            let isCancelled = (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError)
            if isCancelled {
                handleLinkPickerCancellationIfNeeded(kind: kind, reopenSettings: reopenOnCancel)
            } else {
                store.showToast(error.localizedDescription, isError: true)
            }
        case .success(let urls):
            guard !urls.isEmpty else {
                handleLinkPickerCancellationIfNeeded(kind: kind, reopenSettings: reopenOnCancel)
                return
            }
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

    private func handleLinkPickerCancellationIfNeeded(kind: ActiveFileImporterKind, reopenSettings: Bool) {
        guard kind == .linkSyncFolder || kind == .linkSyncFile else { return }
        if store.syncState.bookmarkDataBase64 == nil {
            preferences.icloudSyncEnabled = false
        }
        if reopenSettings {
            presentOrQueueSheet(.settings)
        }
    }

    private func importPickedPhotos(_ items: [PhotosPickerItem]) async {
        stagingStatusMessage = items.count == 1 ? "Attaching media…" : "Attaching \(items.count) items…"
        defer { stagingStatusMessage = nil }

        var insertedLinks: [String] = []
        var imageCount = 0
        var videoCount = 0
        var failedCount = 0
        var lastErrorMessage: String?

        for item in items {
            let fallbackExt = item.supportedContentTypes
                .first(where: { $0.preferredFilenameExtension != nil })?
                .preferredFilenameExtension
            let itemLooksLikeVideo = item.supportedContentTypes.contains {
                $0.conforms(to: .movie) || $0.conforms(to: .video)
            }
            do {
                guard let staged = try await item.loadTransferable(type: StagedPhotoTransferable.self) else {
                    failedCount += 1
                    lastErrorMessage = "Could not load selected media."
                    continue
                }
                defer { try? FileManager.default.removeItem(at: staged.stagedURL) }
                let ext = staged.fileExtension.isEmpty ? fallbackExt : staged.fileExtension
                let isVideo = itemLooksLikeVideo || Self.isVideoExtension(ext)
                if let link = await store.attachFromStagedFile(
                    url: staged.stagedURL,
                    suggestedName: nil,
                    preferredExtension: ext,
                    preferences: preferences,
                    insertViaPendingSnippet: items.count == 1
                ) {
                    insertedLinks.append(link)
                    if isVideo {
                        videoCount += 1
                    } else {
                        imageCount += 1
                    }
                } else {
                    failedCount += 1
                }
            } catch {
                failedCount += 1
                lastErrorMessage = error.localizedDescription
            }
        }

        if items.count == 1 {
            if insertedLinks.isEmpty, let msg = lastErrorMessage {
                store.showToast(msg, isError: true)
            }
            return
        }

        if !insertedLinks.isEmpty {
            store.queuePendingInsertSnippet(insertedLinks.joined(separator: "\n"))
            let mediaNoun: String
            if videoCount > 0 && imageCount == 0 {
                mediaNoun = insertedLinks.count == 1 ? "video" : "videos"
            } else if imageCount > 0 && videoCount == 0 {
                mediaNoun = insertedLinks.count == 1 ? "photo" : "photos"
            } else {
                mediaNoun = insertedLinks.count == 1 ? "item" : "media items"
            }
            if failedCount > 0 {
                store.showToast("Attached \(insertedLinks.count) \(mediaNoun) (\(failedCount) failed)", isError: false)
            } else {
                store.showToast("Attached \(insertedLinks.count) \(mediaNoun)")
            }
        } else {
            store.showToast(lastErrorMessage ?? "Could not attach selected items.", isError: true)
        }
    }

    private func importPickedAttachmentFiles(_ urls: [URL]) async {
        stagingStatusMessage = urls.count == 1 ? "Attaching file…" : "Attaching \(urls.count) files…"
        defer { stagingStatusMessage = nil }

        var insertedLinks: [String] = []
        var failedCount = 0
        var lastErrorMessage: String?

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
                } else {
                    failedCount += 1
                }
            } catch {
                failedCount += 1
                lastErrorMessage = error.localizedDescription
            }
        }

        if urls.count == 1 {
            if insertedLinks.isEmpty, let msg = lastErrorMessage {
                store.showToast(msg, isError: true)
            }
            return
        }

        if !insertedLinks.isEmpty {
            store.queuePendingInsertSnippet(insertedLinks.joined(separator: "\n"))
            let fileNoun = insertedLinks.count == 1 ? "file" : "files"
            if failedCount > 0 {
                store.showToast("Attached \(insertedLinks.count) \(fileNoun) (\(failedCount) failed)", isError: false)
            } else {
                store.showToast("Attached \(insertedLinks.count) \(fileNoun)")
            }
        } else {
            store.showToast(lastErrorMessage ?? "Could not attach selected files.", isError: true)
        }
    }

    private static func isVideoExtension(_ ext: String?) -> Bool {
        guard let ext = ext?.lowercased(), !ext.isEmpty else { return false }
        return ["mov", "mp4", "m4v", "avi", "mkv", "webm", "3gp"].contains(ext)
    }

    @MainActor
    private func handleHardwareShortcut(_ action: String) {
        guard !isPrivacyLocked else { return }
        switch action {
        case "paste_append":
            haptics.subtleTap()
            store.pasteAndAppendFromClipboard(preferences: preferences)
        default:
            break
        }
    }
}

// MARK: - Isolated Top Chrome Bar (Zero Editor Re-Renders on Menu/Stats Changes)

@MainActor
private enum MenuSyncFormatter {
    static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func syncedSuffix(for date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 {
            return " · Synced just now"
        }
        return " · Synced \(relative.localizedString(for: date, relativeTo: now))"
    }
}

private struct TopChromeBar: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    let onOpenOccurFilter: @MainActor () -> Void
    let onOpenHeadingJumper: @MainActor () -> Void
    let onOpenArrangeLines: @MainActor () -> Void
    let onOpenPhotosPicker: @MainActor () -> Void
    let onOpenAttachFiles: @MainActor () -> Void
    let onOpenDocumentScanner: @MainActor () -> Void
    let onShareBuffer: @MainActor () -> Void
    let onExportFile: @MainActor () -> Void
    let onImportFile: @MainActor () -> Void
    let onOpenArchives: @MainActor () -> Void
    let onOpenSettings: @MainActor () -> Void

    private var isSyncActive: Bool {
        preferences.icloudSyncEnabled
            && (store.syncState.status == .active || store.syncState.status == .conflictResolved)
    }

    private var hasSyncError: Bool {
        preferences.icloudSyncEnabled
            && (store.syncState.status == .error || store.syncState.status == .bookmarkStale)
    }

    private var syncAccessibilityValue: String {
        if isSyncActive {
            return "Synced"
        }
        if hasSyncError {
            return "Sync error"
        }
        return "Local only"
    }

    private var menuStatsHeader: String {
        if isSyncActive, let syncedAt = store.lastSyncedAt {
            return store.bufferStatsSummary + MenuSyncFormatter.syncedSuffix(for: syncedAt)
        }
        return store.bufferStatsSummary
    }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Menu {
                    // Section 1: Navigation & Search
                    Section {
                        Button {
                            haptics.subtleTap()
                            store.requestFind()
                        } label: {
                            Label("Find in Buffer…", systemImage: "magnifyingglass")
                        }
                        .disabled(!store.hasBufferText)

                        if preferences.occurFilterEnabled {
                            Button {
                                haptics.subtleTap()
                                onOpenOccurFilter()
                            } label: {
                                Label("Filter Lines…", systemImage: "line.3.horizontal.decrease.circle")
                            }
                            .disabled(!store.hasBufferText)
                        }

                        if store.hasHeadingsForJump {
                            Button {
                                haptics.subtleTap()
                                onOpenHeadingJumper()
                            } label: {
                                Label("Jump to Heading…", systemImage: "list.bullet.indent")
                            }
                        }

                        Button {
                            haptics.subtleTap()
                            store.requestJumpToBottom()
                        } label: {
                            Label("Jump to Bottom", systemImage: "arrow.down.to.line")
                        }
                        .disabled(!store.hasBufferText)
                    } header: {
                        Text(verbatim: menuStatsHeader)
                    }

                    // Section 2: Insert
                    Section("Insert") {
                        Button {
                            haptics.subtleTap()
                            store.insertTimestamp(preferences: preferences)
                        } label: {
                            Label("Insert Timestamp", systemImage: "clock")
                        }

                        Button {
                            haptics.subtleTap()
                            store.pasteAndAppendFromClipboard(preferences: preferences)
                        } label: {
                            Label(
                                preferences.prependCapturesEnabled ? "Paste & Prepend" : "Paste & Append",
                                systemImage: "doc.on.clipboard"
                            )
                        }

                        Menu {
                            Button {
                                haptics.subtleTap()
                                onOpenPhotosPicker()
                            } label: {
                                Label("Attach Photo…", systemImage: "photo")
                            }

                            Button {
                                haptics.subtleTap()
                                onOpenAttachFiles()
                            } label: {
                                Label("Attach File…", systemImage: "doc")
                            }

                            #if canImport(UIKit)
                            if DocumentScannerView.isSupported {
                                Button {
                                    haptics.subtleTap()
                                    onOpenDocumentScanner()
                                } label: {
                                    Label("Scan Document…", systemImage: "doc.viewfinder")
                                }
                            }

                            if preferences.cameraTextScanEnabled && ScratchEditorView.isLiveTextCameraScanSupported {
                                Button {
                                    haptics.subtleTap()
                                    store.requestLiveTextScan()
                                } label: {
                                    Label("Scan Text…", systemImage: "text.viewfinder")
                                }
                            }
                            #endif
                        } label: {
                            Label("Attach", systemImage: "paperclip")
                        }
                    }

                    // Section 3: Share & Files
                    Section("Share & Files") {
                        Button {
                            haptics.subtleTap()
                            store.copyAllToPasteboard()
                        } label: {
                            Label("Copy All", systemImage: "doc.on.doc")
                        }
                        .disabled(!store.hasBufferText)

                        if preferences.copyRichTextEnabled {
                            Button {
                                haptics.subtleTap()
                                store.copyAsRichText(nil, preferences: preferences)
                            } label: {
                                Label("Copy as Rich Text", systemImage: "doc.richtext")
                            }
                            .disabled(!store.hasBufferText)
                        }

                        Button {
                            haptics.subtleTap()
                            onShareBuffer()
                        } label: {
                            Label("Share…", systemImage: "square.and.arrow.up")
                        }
                        .disabled(!store.hasBufferText)

                        Menu {
                            Button {
                                haptics.subtleTap()
                                onExportFile()
                            } label: {
                                Label("Export File…", systemImage: "doc.badge.arrow.up")
                            }
                            .disabled(!store.hasBufferText)

                            Button {
                                haptics.subtleTap()
                                onImportFile()
                            } label: {
                                Label("Import File…", systemImage: "square.and.arrow.down")
                            }
                        } label: {
                            Label("Import & Export", systemImage: "arrow.up.arrow.down.square")
                        }

                        if isSyncActive {
                            Button {
                                haptics.subtleTap()
                                store.syncWithLinkedFile(preferences: preferences)
                            } label: {
                                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                    }

                    // Section 4: Buffer
                    Section("Buffer") {
                        if preferences.arrangeAndSweepTasksEnabled {
                            Button {
                                haptics.subtleTap()
                                onOpenArrangeLines()
                            } label: {
                                Label("Arrange Lines…", systemImage: "arrow.up.arrow.down")
                            }
                            .disabled(!store.hasBufferText)
                        }

                        if preferences.arrangeAndSweepTasksEnabled && store.completedTaskCount > 0 {
                            Button {
                                haptics.warning()
                                store.sweepCompletedTasksWithUndo(preferences: preferences)
                            } label: {
                                Label("Clear Completed Tasks (\(store.completedTaskCount))", systemImage: "checklist.checked")
                            }
                        }

                        Button {
                            onOpenArchives()
                        } label: {
                            Label("Archive Snapshots (\(store.archiveStore.snapshots.count))", systemImage: "archivebox")
                        }

                        Button(role: .destructive) {
                            haptics.warning()
                            store.clearBufferWithAutoArchive(preferences: preferences)
                        } label: {
                            Label("Clear Buffer", systemImage: "trash")
                        }
                        .disabled(!store.hasBufferText)
                    }

                    // Section 5: Settings (separated from destructive Clear Buffer)
                    Section {
                        Button {
                            onOpenSettings()
                        } label: {
                            Label("Settings", systemImage: "slider.horizontal.3")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: ScratchbufBranding.appDisplayName)
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(palette.fgPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.fgSecondary)
                        if isSyncActive {
                            Circle()
                                .fill(palette.checkboxDone)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        } else if hasSyncError {
                            Circle()
                                .fill(palette.danger)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                }
                .scratchbufGlassSurface(palette: palette)
                .accessibilityLabel("Scratch buffer menu")
                .accessibilityValue(syncAccessibilityValue)

                Spacer(minLength: 0)

                if store.hasFoldableHeadings {
                    Button {
                        haptics.foldCycle()
                        store.toggleCollapseExpandAll(preferences: preferences)
                    } label: {
                        Image(systemName: store.isAnyHeadingExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.fgPrimary)
                            .padding(10)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .scratchbufGlassSurface(palette: palette)
                    .accessibilityLabel(store.isAnyHeadingExpanded ? "Collapse all headings" : "Expand all headings")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

// MARK: - Isolated Toast & Busy Status Overlays

private struct StagingStatusPill: View {
    let message: String
    let palette: ScratchbufPalette

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
            Text(verbatim: message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.fgPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .scratchbufGlassSurface(palette: palette, interactive: false)
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }
}

private struct PeerSyncConflictBannerPill: View {
    let message: String
    let palette: ScratchbufPalette
    let onOpenArchives: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.doc.fill")
                .font(.footnote)
                .foregroundStyle(palette.accent)
            Text(verbatim: message)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.fgPrimary)
                .lineLimit(2)
            Button(action: onOpenArchives) {
                Text("View Saved Copy")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.fgSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss sync notice")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .scratchbufGlassSurface(palette: palette, cornerRadius: 18, interactive: false)
        .padding(.horizontal, 20)
    }
}

private struct PeerSyncRecentlyPairedPill: View {
    let banner: RecentlyPairedBanner
    let palette: ScratchbufPalette
    let onView: @MainActor () -> Void
    let onUnpair: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(palette.checkboxDone)
            Text(verbatim: "Paired & synced with \(banner.peerName)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.fgPrimary)
                .lineLimit(2)
            Button(action: onView) {
                Text("View")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onUnpair) {
                Text("Unpair")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.danger)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.fgSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss paired notification")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .scratchbufGlassSurface(palette: palette, cornerRadius: 18, interactive: false)
        .padding(.horizontal, 20)
    }
}

private struct ToastBannerView: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette
    let reduceMotion: Bool

    var body: some View {
        Group {
            if let toast = store.toast {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Text(verbatim: toast.text)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(toast.isError ? palette.danger : palette.fgPrimary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 16)
                            .padding(.vertical, 10)
                            .padding(.trailing, 4)

                        if toast.canUndo {
                            Button {
                                haptics.subtleTap()
                                store.dismissToast()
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
                        } else {
                            Button {
                                store.dismissToast()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.fgSecondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 6)
                            .accessibilityLabel("Dismiss notification")
                        }
                    }
                    .scratchbufGlassSurface(palette: palette, cornerRadius: 20, interactive: false)
                    .padding(.horizontal, 20)
                    .accessibilityAction(named: "Dismiss") {
                        store.dismissToast()
                    }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.86), value: store.toast?.id)
    }
}

// MARK: - F4 Lightweight Heading Jumper Sheet

private struct HeadingJumperSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""

    private struct HeadingRowItem: Identifiable {
        let heading: ScratchbufOrgHeadingDTO
        let title: String
        var id: String { heading.id }
    }

    private var rows: [HeadingRowItem] {
        guard preferences.formatMode != .none else { return [] }
        let nsText = store.bufferText as NSString
        let totalLen = nsText.length
        let allRows = store.analysis.headings.map { heading -> HeadingRowItem in
            let start = min(max(0, heading.titleUtf16Start), totalLen)
            let lineEnd = min(max(start, heading.lineUtf16Start + heading.lineUtf16Len), totalLen)
            var extracted = nsText
                .substring(with: NSRange(location: start, length: max(0, lineEnd - start)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if extracted.isEmpty {
                let rawStart = min(max(0, heading.lineUtf16Start), totalLen)
                extracted = nsText
                    .substring(with: NSRange(location: rawStart, length: max(0, lineEnd - rawStart)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return HeadingRowItem(
                heading: heading,
                title: extracted.isEmpty ? "Line \(heading.line + 1)" : extracted
            )
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return allRows }
        return allRows.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if rows.isEmpty {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView("No Headings", systemImage: "list.bullet.indent")
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                } else {
                    List(rows) { row in
                        let isFolded = store.foldVisibility(for: row.heading) != .expanded
                        Button {
                            jump(to: row.heading)
                        } label: {
                            Group {
                                if dynamicTypeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(verbatim: headingBadge(for: row.heading))
                                                .font(.system(.caption2, design: .monospaced, weight: .bold))
                                                .foregroundStyle(palette.fgSyntaxDim)

                                            if row.heading.totalBoxes > 0 {
                                                Text(verbatim: "[\(row.heading.doneBoxes)/\(row.heading.totalBoxes)]")
                                                    .font(.system(.caption2, design: .monospaced))
                                                    .foregroundStyle(palette.checkboxDone)
                                            }

                                            if isFolded {
                                                Image(systemName: "chevron.right.circle")
                                                    .font(.caption)
                                                    .foregroundStyle(palette.fgSecondary)
                                            }

                                            Spacer(minLength: 4)

                                            Text(verbatim: "L\(row.heading.line + 1)")
                                                .font(.caption2)
                                                .monospacedDigit()
                                                .foregroundStyle(palette.fgSecondary)
                                        }

                                        Text(verbatim: row.title)
                                            .font(.system(.subheadline, design: .monospaced, weight: row.heading.level == 1 ? .semibold : .regular))
                                            .foregroundStyle(palette.fgPrimary)
                                            .lineLimit(3)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.leading, CGFloat(min(max(0, row.heading.level - 1), 3) * 8))
                                } else {
                                    HStack(spacing: 8) {
                                        Text(verbatim: headingBadge(for: row.heading))
                                            .font(.system(.caption2, design: .monospaced, weight: .bold))
                                            .foregroundStyle(palette.fgSyntaxDim)
                                            .frame(minWidth: 22, alignment: .leading)

                                        Text(verbatim: row.title)
                                            .font(.system(.subheadline, design: .monospaced, weight: row.heading.level == 1 ? .semibold : .regular))
                                            .foregroundStyle(palette.fgPrimary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        Spacer(minLength: 8)

                                        if row.heading.totalBoxes > 0 {
                                            Text(verbatim: "[\(row.heading.doneBoxes)/\(row.heading.totalBoxes)]")
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(palette.checkboxDone)
                                        }

                                        if isFolded {
                                            Image(systemName: "chevron.right.circle")
                                                .font(.caption)
                                                .foregroundStyle(palette.fgSecondary)
                                        }

                                        Text(verbatim: "L\(row.heading.line + 1)")
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(palette.fgSecondary)
                                    }
                                    .padding(.leading, CGFloat(min(max(0, row.heading.level - 1), 5) * 14))
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(rowAccessibilityLabel(for: row, isFolded: isFolded))
                        .listRowBackground(palette.bgElevated)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if preferences.blockSectionActionsEnabled {
                                Button {
                                    haptics.warning()
                                    store.archiveAndRemoveSection(row.heading, preferences: preferences)
                                    dismiss()
                                } label: {
                                    Label("Archive", systemImage: "archivebox")
                                }
                                .tint(palette.isDark ? Color(red: 29.0 / 255.0, green: 78.0 / 255.0, blue: 216.0 / 255.0) : palette.accent)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgCanvas)
            .navigationTitle("Jump to Heading")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Filter headings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func rowAccessibilityLabel(for row: HeadingRowItem, isFolded: Bool) -> String {
        var parts = [
            "Heading level \(row.heading.level)",
            row.title,
            "line \(row.heading.line + 1)"
        ]
        if row.heading.totalBoxes > 0 {
            parts.append("\(row.heading.doneBoxes) of \(row.heading.totalBoxes) tasks complete")
        }
        if isFolded {
            parts.append("collapsed")
        }
        return parts.joined(separator: ", ")
    }

    private func headingBadge(for heading: ScratchbufOrgHeadingDTO) -> String {
        let marker = heading.isMarkdown ? "#" : "*"
        return String(repeating: marker, count: min(max(1, heading.level), 4))
    }

    private func jump(to target: ScratchbufOrgHeadingDTO) {
        haptics.subtleTap()
        // Expand any enclosing collapsed headings before positioning the caret.
        for candidate in store.analysis.headings where candidate.line < target.line && candidate.subtreeEndLine >= target.line {
            if store.foldVisibility(for: candidate) != .expanded {
                store.setFoldVisibility(.expanded, for: candidate, preferences: preferences)
            }
        }
        store.requestedCursorLocation = target.lineUtf16Start
        store.shouldScrollToRequestedCursor = true
        dismiss()
    }
}

// MARK: - Sheet Enum, File Importer Kind, Photo Transferable & Lazy Activity Share Sheet

private enum ActiveRootSheet: Identifiable, Equatable, Sendable {
    case settings
    case archives
    case headingJumper
    case occurFilter
    case arrangeLines
    case documentScanner
    case shareBuffer(String)
    case shareAttachment(URL)
    case calendarHandoff(ScratchbufCalendarDraft)

    var id: String {
        switch self {
        case .settings: "settings"
        case .archives: "archives"
        case .headingJumper: "headingJumper"
        case .occurFilter: "occurFilter"
        case .arrangeLines: "arrangeLines"
        case .documentScanner: "documentScanner"
        case .shareBuffer: "shareBuffer"
        case .shareAttachment(let url): "shareAttachment:\(url.absoluteString)"
        case .calendarHandoff(let draft): "calendarHandoff:\(draft.title):\(draft.startDate.timeIntervalSince1970)"
        }
    }
}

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
private struct ActivityShareView: UIViewControllerRepresentable {
    let items: [Any]
    let onComplete: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: items,
            applicationActivities: nil
        )
        let coordinator = context.coordinator
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in
                coordinator.onComplete()
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        context.coordinator.onComplete = onComplete
    }

    @MainActor
    final class Coordinator {
        var onComplete: @MainActor () -> Void

        init(onComplete: @escaping @MainActor () -> Void) {
            self.onComplete = onComplete
        }
    }
}
#endif
