// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Observation
import os
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

public enum ScratchbufImportMode: Sendable {
    case append
    case replaceWithAutoArchive
}

public enum ScratchbufInitialSyncChoice: Sendable {
    case keepLocalAndPush
    case loadLinkedFile
    case mergeBoth
}

public struct ScratchbufToastMessage: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let isError: Bool
    public let canUndo: Bool

    public init(text: String, isError: Bool = false, canUndo: Bool = false) {
        self.id = UUID()
        self.text = text
        self.isError = isError
        self.canUndo = canUndo
    }
}

#if canImport(UIKit)
/// Swift-6-safe wrapper around `UIApplication.beginBackgroundTask` guaranteeing single `endBackgroundTask` completion.
private final class BackgroundTaskToken: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int>(initialState: UIBackgroundTaskIdentifier.invalid.rawValue)

    @MainActor
    init(name: String) {
        let token = self
        let id = UIApplication.shared.beginBackgroundTask(withName: name) {
            token.end()
        }
        lock.withLock { $0 = id.rawValue }
    }

    func end() {
        let rawID = lock.withLock { current -> Int in
            let old = current
            current = UIBackgroundTaskIdentifier.invalid.rawValue
            return old
        }
        guard rawID != UIBackgroundTaskIdentifier.invalid.rawValue else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: rawID))
        }
    }
}
#endif

/// Thread-safe state tracking the last IPC snapshot fingerprint, full-buffer mirror revision,
/// pending `.never`-policy widget reload flag, and last persisted `scratch.txt` revision
/// published off `@MainActor` on `documentIO.localActor`.
private final class IPCPublishState: Sendable {
    private struct State: Sendable {
        var lastPublishedSnapshotFingerprint: String?
        var lastPublishedMirrorRevision: Int64 = -1
        var widgetReloadPending: Bool = false
        var lastSavedBufferRevision: Int64
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialSavedBufferRevision: Int64 = 0) {
        self.lock = OSAllocatedUnfairLock(initialState: State(lastSavedBufferRevision: initialSavedBufferRevision))
    }

    func snapshotFingerprint() -> String? {
        lock.withLock { $0.lastPublishedSnapshotFingerprint }
    }

    func setSnapshotFingerprint(_ fingerprint: String) {
        lock.withLock { $0.lastPublishedSnapshotFingerprint = fingerprint }
    }

    func recordSnapshotWritten(fingerprint: String) {
        lock.withLock {
            $0.lastPublishedSnapshotFingerprint = fingerprint
            $0.widgetReloadPending = true
        }
    }

    func consumeWidgetReloadIfNeeded(didWriteSnapshot: Bool, reloadWidgets: Bool) -> Bool {
        guard reloadWidgets else { return false }
        return lock.withLock { state in
            let shouldReload = didWriteSnapshot || state.widgetReloadPending
            if shouldReload {
                state.widgetReloadPending = false
            }
            return shouldReload
        }
    }

    func clearWidgetReloadPending() {
        lock.withLock { $0.widgetReloadPending = false }
    }

    func mirrorRevision() -> Int64 {
        lock.withLock { $0.lastPublishedMirrorRevision }
    }

    func setMirrorRevision(_ revision: Int64) {
        lock.withLock { $0.lastPublishedMirrorRevision = revision }
    }

    func savedBufferRevision() -> Int64 {
        lock.withLock { $0.lastSavedBufferRevision }
    }

    func setSavedBufferRevision(_ revision: Int64) {
        lock.withLock { $0.lastSavedBufferRevision = revision }
    }
}

private struct LocalPersistResult: Sendable {
    let writeError: (any Error)?
    let shouldReloadWidgets: Bool
}

private struct ResolvedStagedAttachment: Sendable {
    let item: PendingAttachmentItem
    let stagedURL: URL?
}

/// Snapshot of pending App Group IPC queues collected off `@MainActor`.
private struct PendingIPCBatch: Sendable {
    let initialDrainedAppendIDs: [String]?
    let toggles: [PendingCheckboxToggle]
    let archiveAndClear: PendingArchiveAndClearCommand?
    let appends: [PendingAppendItem]
    let attachments: [PendingAttachmentItem]
    let quickCaptureRequested: Bool

    var hasAnyWork: Bool {
        !toggles.isEmpty
            || archiveAndClear != nil
            || !appends.isEmpty
            || !attachments.isEmpty
            || quickCaptureRequested
    }
}

/// Single-source-of-truth `@Observable` store for the immortal `*scratch*` buffer.
@Observable
@MainActor
public final class ScratchbufStore {
    public var bufferText: String
    public var analysis: ScratchbufAnalysisDTO = .empty
    public var archiveStore: ScratchbufArchiveStoreDocument
    @ObservationIgnored public var foldState: ScratchbufFoldStateDocument {
        didSet {
            guard !suppressFoldDidSet else { return }
            syncFoldCacheAndRevisionIfNeeded(previous: oldValue.foldedHeadings)
        }
    }
    /// Monotonically incremented ONLY when `foldState.foldedHeadings` structurally changes.
    /// Cursor/scroll/timestamp autosaves never bump `foldRevision` or invalidate SwiftUI views.
    public private(set) var foldRevision: Int64 = 0
    public var syncState: ScratchbufSyncStateDocument
    public var lastSyncedAt: Date?
    public var toast: ScratchbufToastMessage?
    public private(set) var startupQuarantineWarnings: [ScratchbufQuarantinedFileWarning] = []

    /// Cheap `@Observable` edge properties so `ScratchbufRootView.body` never observes raw `bufferText` per keystroke.
    public private(set) var hasBufferText: Bool
    public private(set) var hasFoldableHeadings: Bool = false
    public private(set) var hasFoldedHeadings: Bool = false
    public private(set) var isAnyHeadingExpanded: Bool = false
    public private(set) var bufferStatsSummary: String = "0 lines · 0 words"
    public private(set) var hasHeadingsForJump: Bool = false
    public private(set) var completedTaskCount: Int = 0

    /// Compatibility alias for `hasFoldableHeadings`.
    public var hasFoldableOrgHeadings: Bool { hasFoldableHeadings }

    /// Triggers for editor-level and menu/shortcut actions observed by `ScratchbufRootView`.
    public var findTriggerID: Int = 0
    public var jumpToBottomTriggerID: Int = 0
    public var settingsTriggerID: Int = 0
    public var archivesTriggerID: Int = 0
    public var exportTriggerID: Int = 0
    public var quickCaptureTriggerID: Int = 0
    public var occurFilterTriggerID: Int = 0
    public var arrangeLinesTriggerID: Int = 0
    public var liveTextScanTriggerID: Int = 0

    /// Pending initial link dialog when both local `*scratch*` and chosen file/folder are non-empty.
    public var pendingLinkURL: URL?
    public var pendingLinkRemoteText: String?
    public var pendingLinkFilename: String?
    public var pendingLinkBookmarkBase64: String?
    public var pendingLinkRemoteModDate: Date?
    public var pendingLinkTargetKind: ScratchbufSyncTargetKind = .file
    public var pendingLinkFolderBufferFilename: String?

    /// Pending import dialog when local `*scratch*` is non-empty.
    public var pendingImportText: String?
    public var pendingImportFilename: String?

    /// Pending one-way Calendar handoff text triggered from the editor selection menu.
    public var pendingCalendarDraftText: String?

    /// Attachment QuickLook preview, Share sheet, delete confirmation, orphan cleanup, and caret insert snippet.
    public var previewAttachmentURL: URL?
    public var shareAttachmentURL: URL?
    public var pendingDeleteAttachmentFilename: String?
    public var orphanAttachments: [ScratchbufOrphanAttachment] = []
    public var pendingInsertSnippet: (id: Int, text: String)?

    /// Non-observed live cursor & scroll state so 120Hz scrolling never invalidates SwiftUI.
    @ObservationIgnored public var liveCursorUTF16: Int = 0
    @ObservationIgnored public var liveCursorUtf16Length: Int = 0
    @ObservationIgnored public var liveScrollOffsetY: Double = 0

    /// Explicit caret jump & scroll request (Undo Clear, Restore Archive, Paste & Append, Share/Siri drain, Jump to Bottom).
    @ObservationIgnored public var requestedCursorLocation: Int?
    @ObservationIgnored public var shouldScrollToRequestedCursor: Bool = false

    public let bridge: ScratchbufBridge
    public let documentIO: ScratchbufDocumentIO

    public private(set) var bufferRevision: Int64 = 1

    @ObservationIgnored private var lastReconciledRevision: Int64 = -1
    @ObservationIgnored private var lastAnalyzedRevision: Int64 = -1
    @ObservationIgnored private var lastAnalyzedOrgMode: Bool = false
    @ObservationIgnored private var foldedHeadingByLine: [Int: FoldedHeadingEntry] = [:]
    @ObservationIgnored private var suppressFoldDidSet: Bool = false
    @ObservationIgnored private var cachedContentSHARevision: Int64 = -1
    @ObservationIgnored private var cachedContentSHA256: String = ""
    @ObservationIgnored private var lastBufferModifiedAt: String?
    @ObservationIgnored private var lastDrainedAppendIDs: [String] = []
    @ObservationIgnored private var lastDrainedArchiveAndClearIDs: Set<String> = []
    @ObservationIgnored private var hasLoadedInitialDrainedAppendIDs: Bool = false
    @ObservationIgnored private let ipcPublishState: IPCPublishState
    @ObservationIgnored internal private(set) var widgetTimelineReloadCount: Int = 0
    @ObservationIgnored private var ipcDrainTask: Task<Int, Never>?
    @ObservationIgnored private var ipcDrainNeedsRerun: Bool = false
    @ObservationIgnored private var ipcDrainRerunPreferences: ScratchbufPreferences?

    @ObservationIgnored private var undoClearBufferBackup: String?
    @ObservationIgnored private var undoClearCursorBackup: Int = 0
    @ObservationIgnored private var undoClearFoldedHeadingsBackup: [FoldedHeadingEntry] = []

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var latestLocalPersistTask: Task<Void, Never>?
    @ObservationIgnored private var pendingArchiveBodies: [String: String] = [:]
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var linkSetupTask: Task<Void, Never>?
    @ObservationIgnored private var attachmentTask: Task<Void, Never>?
    @ObservationIgnored private var quickLookCleanupTask: Task<Void, Never>?
    @ObservationIgnored private var activeAttachmentStageID: UInt64 = 0
    @ObservationIgnored private var isStagingAttachment: Bool = false
    @ObservationIgnored private var orphanScanTask: Task<Void, Never>?
    @ObservationIgnored private var unlinkPreserveTask: Task<Void, Never>?
    @ObservationIgnored private var attachmentDrainTask: Task<Void, Never>?
    @ObservationIgnored private var attachmentDrainNeedsRerun: Bool = false
    @ObservationIgnored private var attachmentDrainRerunPreferences: ScratchbufPreferences?
    @ObservationIgnored private var nextInsertSnippetID: Int = 0

    // Single serial coalescing sync loop (replaces racy concurrent syncTask/pushTask).
    @ObservationIgnored private var syncLoopTask: Task<Void, Never>?
    @ObservationIgnored private var syncNeedsPullOrSync: Bool = false
    @ObservationIgnored private var syncNeedsFollowUpPush: Bool = false
    @ObservationIgnored private var syncLoopPreferences: ScratchbufPreferences?
    @ObservationIgnored private var syncEpoch: UInt64 = 0
    @ObservationIgnored private var lastLocalPushCompletedAt: Date = .distantPast

    // Live NSFilePresenter observer for real-time iCloud/Files auto-pull (F6.1).
    @ObservationIgnored private var linkedFilePresenter: ScratchbufLinkedFilePresenter?
    @ObservationIgnored private var presenterKey: String?
    @ObservationIgnored private var presenterPreferences: ScratchbufPreferences?
    @ObservationIgnored private var presenterSetupTask: Task<Void, Never>?
    @ObservationIgnored private var presenterDebounceTask: Task<Void, Never>?

    // Darwin IPC observers for immediate cross-process drain while app is foregrounded.
    @ObservationIgnored private var ipcChangedObserver: ScratchbufDarwinNotificationObserver?
    @ObservationIgnored private var quickCaptureObserver: ScratchbufDarwinNotificationObserver?
    @ObservationIgnored private var ipcObserverPreferences: ScratchbufPreferences?

    /// Optional callback notified whenever local user edits modify `bufferText` (used by Peer Sync).
    @ObservationIgnored public var onLocalBufferEdit: (@MainActor (String) -> Void)?

    private static let maxDeepLinkAppendBytes = 8_192
    private static let orgProgressCookieRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?<!\\[)\\[(?:\\d*/\\d*|\\d*%)\\](?!\\])",
        options: []
    )

    public init(
        bridge: ScratchbufBridge = ScratchbufBridge(),
        documentIO: ScratchbufDocumentIO = ScratchbufDocumentIO()
    ) {
        self.bridge = bridge
        self.documentIO = documentIO

        let bufferLoad = documentIO.loadBuffer()
        let loadedText = bufferLoad.text
        self.bufferText = loadedText
        self.hasBufferText = !loadedText.isEmpty
        let bufferModDate = documentIO.loadBufferModificationDate()
        self.lastBufferModifiedAt = bufferModDate.map { ScratchbufCodec.rfc3339UTC($0) }
        let initialSavedRevision: Int64 = (bufferLoad.warning == nil && bufferModDate != nil) ? 1 : 0
        self.ipcPublishState = IPCPublishState(initialSavedBufferRevision: initialSavedRevision)

        let archivesLoad = documentIO.loadArchivesIndex()
        self.archiveStore = archivesLoad.document

        let loadedFold = documentIO.loadFoldState()
        self.foldState = loadedFold
        self.hasFoldedHeadings = !loadedFold.foldedHeadings.isEmpty
        self.liveCursorUTF16 = loadedFold.cursorUtf16Location
        self.liveCursorUtf16Length = loadedFold.cursorUtf16Length
        self.liveScrollOffsetY = loadedFold.scrollContentOffsetY

        let loadedSync = documentIO.loadSyncState()
        self.syncState = loadedSync
        self.lastSyncedAt = loadedSync.lastSyncedAt.flatMap { ScratchbufCodec.parseRFC3339($0) }

        var warnings: [ScratchbufQuarantinedFileWarning] = []
        if let w = bufferLoad.warning { warnings.append(w) }
        if let w = archivesLoad.warning { warnings.append(w) }
        self.startupQuarantineWarnings = warnings

        self.rebuildFoldedHeadingLookup()

        if let firstWarning = warnings.first {
            showToast(
                "Recovered from corrupt \(firstWarning.originalFilename) (backed up as \(firstWarning.quarantinedFilename))",
                isError: true
            )
        }

        if documentIO.isDefaultStorage {
            scheduleQuickLookStagingCacheCleanupIfIdle()
            documentIO.sweepStaleTemporaryFilesOnLaunch(includeQuickLookCache: false)
        }
    }

    // MARK: - Navigation, Quick Capture, Export & Clipboard Helpers

    public func requestFind() {
        findTriggerID &+= 1
    }

    public func requestJumpToBottom() {
        jumpCaret(to: (bufferText as NSString).length, scroll: true)
        jumpToBottomTriggerID &+= 1
    }

    public func requestOpenSettings() {
        settingsTriggerID &+= 1
    }

    public func requestOpenArchives() {
        archivesTriggerID &+= 1
    }

    public func requestExport() {
        guard hasBufferText else { return }
        exportTriggerID &+= 1
    }

    public func triggerQuickCapture() {
        requestJumpToBottom()
        quickCaptureTriggerID &+= 1
    }

    public func requestOccurFilter() {
        guard hasBufferText else { return }
        occurFilterTriggerID &+= 1
    }

    public func requestArrangeLines() {
        guard hasBufferText else { return }
        arrangeLinesTriggerID &+= 1
    }

    public func requestLiveTextScan() {
        liveTextScanTriggerID &+= 1
    }

    public func requestCalendarHandoff(for rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingCalendarDraftText = trimmed
    }

    public func copyAllToPasteboard() {
        guard !bufferText.isEmpty else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = bufferText
        #endif
        showToast("Copied *scratch*")
    }

    public func copyAsRichText(_ text: String? = nil, preferences: ScratchbufPreferences) {
        let source = text ?? bufferText
        guard !source.isEmpty else { return }
        let rich = ScratchbufRichTextBuilder.buildRichText(
            from: source,
            formatMode: preferences.formatMode,
            analysis: text == nil ? analysis : .empty,
            baseFontSize: CGFloat(preferences.fontSize)
        )
        #if canImport(UIKit)
        var item: [String: Any] = [
            UTType.utf8PlainText.identifier: rich.plainText,
        ]
        if let rtfData = rich.rtfData {
            item[UTType.rtf.identifier] = rtfData
        }
        if let htmlData = rich.htmlData {
            item[UTType.html.identifier] = htmlData
        }
        UIPasteboard.general.setItems([item], options: [:])
        #endif
        showToast("Copied as Rich Text")
    }

    public static func formattedTimestamp(for date: Date = Date()) -> String {
        let gregorian = Calendar(identifier: .gregorian)
        let comps = gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        let hh = comps.hour ?? 0
        let mm = comps.minute ?? 0
        return String(format: "[%04d-%02d-%02d %02d:%02d]", y, m, d, hh, mm)
    }

    public func insertTimestamp(preferences: ScratchbufPreferences, date: Date = Date()) {
        _ = preferences
        queuePendingInsertSnippet(Self.formattedTimestamp(for: date))
    }

    public func setSpotlightIndexingEnabled(_ enabled: Bool, preferences: ScratchbufPreferences) {
        preferences.spotlightIndexingEnabled = enabled
        if enabled && !preferences.biometricLockEnabled {
            ScratchbufSpotlightIndex.reindex(
                bufferText: bufferText,
                enabled: true,
                immediate: false
            )
        } else {
            ScratchbufSpotlightIndex.clearIndex()
        }
    }

    public func setBiometricLockEnabled(_ enabled: Bool, preferences: ScratchbufPreferences) {
        preferences.biometricLockEnabled = enabled
        if enabled {
            ScratchbufSpotlightIndex.clearIndex()
        } else if preferences.spotlightIndexingEnabled {
            ScratchbufSpotlightIndex.reindex(
                bufferText: bufferText,
                enabled: true,
                immediate: false
            )
        }
        publishKeychainSnapshot(preferences: preferences, reloadWidgets: true)
    }

    public func openSpotlightActivity(_ userActivity: NSUserActivity) {
        guard let offset = ScratchbufSpotlightIndex.utf16Offset(from: userActivity) else {
            return
        }
        jumpCaret(to: offset, scroll: true)
        // Notify `ScratchEditorView` via `foldRevision` without bumping `bufferRevision`,
        // which would dirty local persistence and trigger false sync conflicts.
        foldRevision &+= 1
    }

    public func exportDefaultFormat(for preferences: ScratchbufPreferences) -> ScratchbufExportFormat {
        ScratchbufExportFormat.defaultFormat(for: preferences.formatMode)
    }

    public func exportDefaultFileExtension(for preferences: ScratchbufPreferences) -> String {
        exportDefaultFormat(for: preferences).fileExtension
    }

    // MARK: - Analysis & Zero-Stall Background Persistence

    public func reanalyze(preferences: ScratchbufPreferences) {
        let opts = ScratchbufAnalyzeOptionsDTO(
            markdownEnabled: preferences.markdownEnabled,
            orgModeEnabled: preferences.orgModeEnabled,
            ghostMathEnabled: preferences.ghostMathEnabled
        )
        analysis = bridge.analyze(text: bufferText, options: opts)
        lastAnalyzedRevision = bufferRevision
        lastAnalyzedOrgMode = preferences.orgModeEnabled
        reconcileFoldStateIfNeeded()
        refreshDerivedEdgeProperties(preferences: preferences)
    }

    /// Updates `bufferText` if within the 1 MB UTF-8 cap. Returns `false` if rejected.
    @discardableResult
    public func updateBufferText(_ newText: String, preferences: ScratchbufPreferences) -> Bool {
        if newText.utf8.count > ScratchbufBranding.maxBufferBytes {
            showToast("Buffer reached the 1 MB limit.", isError: true)
            return false
        }
        guard newText != bufferText else { return true }
        bufferText = newText
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        scheduleDebouncedSave(preferences: preferences)
        onLocalBufferEdit?(newText)
        return true
    }

    /// Flushes buffer, fold state, IPC snapshot, full-buffer mirror, Spotlight, and active sync off `@MainActor`.
    public func flushPersistence(preferences: ScratchbufPreferences, reloadWidgets: Bool = false) {
        saveTask?.cancel()
        enqueueBackgroundLocalPersist(
            preferences: preferences,
            reloadWidgets: reloadWidgets,
            pushRemote: true,
            immediateSpotlight: reloadWidgets
        )
    }

    /// Async variant awaiting completion of local disk & App Group IPC persistence.
    public func flushPersistenceAsync(preferences: ScratchbufPreferences, reloadWidgets: Bool = false) async {
        flushPersistence(preferences: preferences, reloadWidgets: reloadWidgets)
        await waitForPendingLocalWrites()
    }

    /// Awaits the most recently scheduled local persistence task on `documentIO.localActor`.
    public func waitForPendingLocalWrites() async {
        await latestLocalPersistTask?.value
    }

    private func scheduleDebouncedSave(preferences: ScratchbufPreferences) {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.flushPersistence(preferences: preferences, reloadWidgets: false)
        }
    }

    private func enqueueBackgroundLocalPersist(
        preferences: ScratchbufPreferences,
        reloadWidgets: Bool,
        pushRemote: Bool,
        immediateSpotlight: Bool
    ) {
        saveTask?.cancel()
        saveTask = nil

        let textSnapshot = bufferText
        let revision = bufferRevision
        let foldSnapshot = makeFoldStateSnapshotForPersistence()
        let lineCount = analysis.stats.lines
        let themeID = preferences.themeID
        let oledBlack = preferences.oledBlack
        let isPrivacyLocked = preferences.biometricLockEnabled
        let drainedIDs = lastDrainedAppendIDs
        let spotlightEnabled = preferences.spotlightIndexingEnabled && !isPrivacyLocked
        let io = documentIO
        let publishState = ipcPublishState

        #if canImport(UIKit)
        let bgToken: BackgroundTaskToken? = reloadWidgets
            ? BackgroundTaskToken(name: "scratchbuf.flushPersistence")
            : nil
        #endif

        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task { @MainActor [weak self] in
            #if canImport(UIKit)
            defer { bgToken?.end() }
            #endif
            _ = await previousPersist?.value
            let persistResult: LocalPersistResult = await io.localActor.perform {
                var capturedError: (any Error)?
                if publishState.savedBufferRevision() != revision {
                    do {
                        try io.saveBuffer(textSnapshot)
                        publishState.setSavedBufferRevision(revision)
                    } catch {
                        capturedError = error
                    }
                }
                io.saveFoldState(foldSnapshot)
                let shouldReloadWidgets = Self.publishIPCMirrorAndSnapshot(
                    text: textSnapshot,
                    bufferRevision: revision,
                    totalLineCount: lineCount,
                    themeID: themeID,
                    oledBlack: oledBlack,
                    isPrivacyLocked: isPrivacyLocked,
                    lastDrainedAppendIDs: drainedIDs,
                    reloadWidgets: reloadWidgets,
                    publishState: publishState
                )
                return LocalPersistResult(writeError: capturedError, shouldReloadWidgets: shouldReloadWidgets)
            }
            if let writeError = persistResult.writeError, let self {
                self.showToast(writeError.localizedDescription, isError: true)
            }
            if persistResult.shouldReloadWidgets {
                self?.widgetTimelineReloadCount += 1
                #if canImport(WidgetKit)
                if ScratchbufIPCStore.testOverrideContainerURL == nil {
                    WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
                }
                #endif
            }
        }

        if isPrivacyLocked {
            ScratchbufSpotlightIndex.clearIndex()
        } else {
            ScratchbufSpotlightIndex.reindex(
                bufferText: textSnapshot,
                enabled: spotlightEnabled,
                immediate: immediateSpotlight
            )
        }

        if pushRemote {
            pushToLinkedFileIfActive(preferences: preferences)
        }
    }

    // MARK: - Unified Heading Folding (Org `*` & Markdown `#`) & Progress Cookies (F7.3)

    private struct HeadingReconcileKey: Hashable {
        let fingerprint: String
        let level: Int
    }

    private static func foldedHeadingsStructurallyEqual(
        _ lhs: [FoldedHeadingEntry],
        _ rhs: [FoldedHeadingEntry]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in lhs.indices {
            let a = lhs[index]
            let b = rhs[index]
            if a.lineIndex != b.lineIndex
                || a.headingLevel != b.headingLevel
                || a.headingFingerprint != b.headingFingerprint
                || a.foldVisibility != b.foldVisibility {
                return false
            }
        }
        return true
    }

    private func rebuildFoldedHeadingLookup() {
        foldedHeadingByLine.removeAll(keepingCapacity: true)
        if foldedHeadingByLine.capacity < foldState.foldedHeadings.count {
            foldedHeadingByLine.reserveCapacity(foldState.foldedHeadings.count)
        }
        for entry in foldState.foldedHeadings where foldedHeadingByLine[entry.lineIndex] == nil {
            foldedHeadingByLine[entry.lineIndex] = entry
        }
    }

    private func syncFoldCacheAndRevisionIfNeeded(previous: [FoldedHeadingEntry]) {
        let current = foldState.foldedHeadings
        guard !Self.foldedHeadingsStructurallyEqual(previous, current) else { return }
        rebuildFoldedHeadingLookup()
        let hasFolded = !current.isEmpty
        if hasFoldedHeadings != hasFolded {
            hasFoldedHeadings = hasFolded
        }
        foldRevision &+= 1
    }

    public func clearFoldedHeadings() {
        guard !foldState.foldedHeadings.isEmpty else { return }
        foldState.foldedHeadings.removeAll()
    }

    public func isFoldingEnabled(preferences: ScratchbufPreferences) -> Bool {
        preferences.formatMode != .none && preferences.headingFoldingEnabled
    }

    public func setHeadingFoldingEnabled(_ enabled: Bool, preferences: ScratchbufPreferences) {
        if preferences.headingFoldingEnabled != enabled {
            preferences.headingFoldingEnabled = enabled
        }
        if !enabled {
            let hadFolds = !foldState.foldedHeadings.isEmpty
            clearFoldedHeadings()
            if hadFolds {
                persistFoldStateOffMainActor()
            }
        }
        refreshDerivedEdgeProperties(preferences: preferences)
    }

    public func foldVisibility(for heading: ScratchbufOrgHeadingDTO) -> OrgFoldVisibility {
        guard let entry = foldedHeadingByLine[heading.line],
              entry.headingFingerprint == heading.headingFingerprint else {
            return .expanded
        }
        return entry.foldVisibility
    }

    public func cycleFold(for heading: ScratchbufOrgHeadingDTO, preferences: ScratchbufPreferences) {
        guard isFoldingEnabled(preferences: preferences), heading.subtreeUtf16Len > 0 else { return }
        let current = foldVisibility(for: heading)
        let next: OrgFoldVisibility = switch current {
        case .expanded: .folded
        case .folded: heading.childCount > 0 ? .children : .expanded
        case .children: .expanded
        }
        setFoldVisibility(next, for: heading, preferences: preferences)
    }

    public func cycleOrgFold(for heading: ScratchbufOrgHeadingDTO, preferences: ScratchbufPreferences) {
        cycleFold(for: heading, preferences: preferences)
    }

    public func toggleFold(forHeadingFingerprint fingerprint: String, preferences: ScratchbufPreferences) {
        guard isFoldingEnabled(preferences: preferences),
              let heading = analysis.headings.first(where: {
                  $0.headingFingerprint == fingerprint && $0.subtreeUtf16Len > 0
              }) else {
            return
        }
        cycleFold(for: heading, preferences: preferences)
    }

    public func setFoldVisibility(
        _ visibility: OrgFoldVisibility,
        for heading: ScratchbufOrgHeadingDTO,
        preferences: ScratchbufPreferences
    ) {
        var updated = foldState.foldedHeadings
        updated.removeAll {
            $0.lineIndex == heading.line && $0.headingFingerprint == heading.headingFingerprint
        }
        if visibility != .expanded {
            updated.append(
                FoldedHeadingEntry(
                    lineIndex: heading.line,
                    headingLevel: heading.level,
                    headingFingerprint: heading.headingFingerprint,
                    foldVisibility: visibility,
                    updatedAt: ScratchbufCodec.rfc3339UTC()
                )
            )
        }
        foldState.foldedHeadings = updated
        refreshDerivedEdgeProperties(preferences: preferences)
        persistFoldStateOffMainActor()
    }

    /// Sets fold visibility globally across all top-level foldable headings (Org `*` or Markdown `#`).
    public func setAllFoldVisibilities(_ visibility: OrgFoldVisibility, preferences: ScratchbufPreferences) {
        guard isFoldingEnabled(preferences: preferences) else { return }
        if visibility == .expanded {
            guard !foldState.foldedHeadings.isEmpty else { return }
            clearFoldedHeadings()
            refreshDerivedEdgeProperties(preferences: preferences)
            persistFoldStateOffMainActor()
            return
        }
        var minLevel = Int.max
        for heading in analysis.headings where heading.subtreeUtf16Len > 0 {
            if heading.level < minLevel {
                minLevel = heading.level
            }
        }
        guard minLevel != Int.max else { return }
        let now = ScratchbufCodec.rfc3339UTC()
        var updated: [FoldedHeadingEntry] = []
        for heading in analysis.headings where heading.subtreeUtf16Len > 0 && heading.level == minLevel {
            let effectiveVis: OrgFoldVisibility = (visibility == .children && heading.childCount == 0)
                ? .folded
                : visibility
            updated.append(
                FoldedHeadingEntry(
                    lineIndex: heading.line,
                    headingLevel: heading.level,
                    headingFingerprint: heading.headingFingerprint,
                    foldVisibility: effectiveVis,
                    updatedAt: now
                )
            )
        }
        foldState.foldedHeadings = updated
        refreshDerivedEdgeProperties(preferences: preferences)
        persistFoldStateOffMainActor()
    }

    /// Emacs Shift-TAB: Collapse All ↔ Expand All across Org and Markdown headings.
    public func toggleCollapseExpandAll(preferences: ScratchbufPreferences) {
        guard isFoldingEnabled(preferences: preferences), hasFoldableHeadings else { return }
        if isAnyHeadingExpanded {
            setAllFoldVisibilities(.folded, preferences: preferences)
        } else {
            setAllFoldVisibilities(.expanded, preferences: preferences)
        }
    }

    public func collapseAllOrgHeadings(preferences: ScratchbufPreferences) {
        setAllFoldVisibilities(.folded, preferences: preferences)
    }

    public func expandAllOrgHeadings(preferences: ScratchbufPreferences) {
        setAllFoldVisibilities(.expanded, preferences: preferences)
    }

    /// Compute the set of hidden 0-based line indices for both Org `*` and Markdown `#` headings.
    public func hiddenHeadingLines(preferences: ScratchbufPreferences) -> Set<Int> {
        guard isFoldingEnabled(preferences: preferences),
              !foldState.foldedHeadings.isEmpty else {
            return []
        }
        var hidden = Set<Int>()
        for heading in analysis.headings {
            let vis = foldVisibility(for: heading)
            guard vis != .expanded, heading.subtreeEndLine > heading.line else { continue }
            if vis == .folded {
                for line in (heading.line + 1)...heading.subtreeEndLine {
                    hidden.insert(line)
                }
            } else if vis == .children {
                let childSet = Set(heading.directChildrenLines)
                for line in (heading.line + 1)...heading.subtreeEndLine where !childSet.contains(line) {
                    hidden.insert(line)
                }
            }
        }
        return hidden
    }

    /// Compatibility alias pointing to unified `hiddenHeadingLines(preferences:)`.
    public func hiddenOrgLines(preferences: ScratchbufPreferences) -> Set<Int> {
        hiddenHeadingLines(preferences: preferences)
    }

    /// Re-analyzes `rawText` and updates every Org heading's `[done/total]` or `[pct%]` progress cookie
    /// whose subtree `totalBoxes > 0` to match the live checkbox rollup from Rust (F7.3).
    public func syncedOrgProgressCookiesText(
        afterTogglingCheckboxIn rawText: String,
        preferences: ScratchbufPreferences
    ) -> String {
        guard !rawText.isEmpty, preferences.orgModeEnabled else { return rawText }
        guard let cookieRegex = Self.orgProgressCookieRegex else { return rawText }

        // Fast-path when cached analysis already reflects `bufferText` right before an equal-length
        // checkbox toggle: skip the full-buffer Rust `bridge.analyze()` pass when no Org heading
        // has checkboxes (`totalBoxes > 0`) or a progress cookie on its heading line.
        if lastAnalyzedRevision == bufferRevision,
           lastAnalyzedOrgMode,
           !bufferText.isEmpty,
           rawText.utf8.count == bufferText.utf8.count {
            let nsCandidate = rawText as NSString
            var hasEligibleHeadingCookie = false
            for heading in analysis.headings where heading.kind == .org && heading.totalBoxes > 0 {
                guard heading.lineUtf16Start >= 0,
                      heading.lineUtf16Len > 0,
                      heading.lineUtf16Start + heading.lineUtf16Len <= nsCandidate.length else {
                    continue
                }
                let lineRange = NSRange(location: heading.lineUtf16Start, length: heading.lineUtf16Len)
                if cookieRegex.firstMatch(in: rawText, options: [], range: lineRange) != nil {
                    hasEligibleHeadingCookie = true
                    break
                }
            }
            if !hasEligibleHeadingCookie {
                return rawText
            }
        }

        let opts = ScratchbufAnalyzeOptionsDTO(
            markdownEnabled: preferences.markdownEnabled,
            orgModeEnabled: preferences.orgModeEnabled,
            ghostMathEnabled: false
        )
        let fresh = bridge.analyze(text: rawText, options: opts)
        guard fresh.error == nil else { return rawText }

        let ns = rawText as NSString
        var replacements: [(range: NSRange, value: String)] = []

        for heading in fresh.headings where heading.kind == .org && heading.totalBoxes > 0 {
            guard heading.lineUtf16Start >= 0,
                  heading.lineUtf16Len > 0,
                  heading.lineUtf16Start + heading.lineUtf16Len <= ns.length else {
                continue
            }
            let lineRange = NSRange(location: heading.lineUtf16Start, length: heading.lineUtf16Len)
            let matches = cookieRegex.matches(in: rawText, options: [], range: lineRange)
            for match in matches {
                let token = ns.substring(with: match.range)
                let updated: String
                if token.contains("%") {
                    let pct = (Int(heading.doneBoxes) * 100) / Int(heading.totalBoxes)
                    updated = "[\(pct)%]"
                } else {
                    updated = "[\(heading.doneBoxes)/\(heading.totalBoxes)]"
                }
                if updated != token {
                    replacements.append((match.range, updated))
                }
            }
        }

        guard !replacements.isEmpty else { return rawText }
        let mutable = NSMutableString(string: rawText)
        for item in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            mutable.replaceCharacters(in: item.range, with: item.value)
        }
        return String(mutable)
    }

    private func reconcileFoldStateIfNeeded() {
        guard !foldState.foldedHeadings.isEmpty, lastReconciledRevision != bufferRevision else { return }
        lastReconciledRevision = bufferRevision

        // Group headings by (fingerprint, level) in document order -> O(H + F).
        var headingsByKey: [HeadingReconcileKey: [ScratchbufOrgHeadingDTO]] = [:]
        headingsByKey.reserveCapacity(analysis.headings.count)
        for heading in analysis.headings {
            let key = HeadingReconcileKey(fingerprint: heading.headingFingerprint, level: heading.level)
            headingsByKey[key, default: []].append(heading)
        }

        var nextIndexByKey: [HeadingReconcileKey: Int] = [:]
        nextIndexByKey.reserveCapacity(headingsByKey.count)

        let existing = foldState.foldedHeadings
        var rebound: [FoldedHeadingEntry] = []
        rebound.reserveCapacity(existing.count)
        var structurallyChanged = false
        var timestamp: String?

        for (idx, entry) in existing.enumerated() {
            let key = HeadingReconcileKey(fingerprint: entry.headingFingerprint, level: entry.headingLevel)
            guard let candidates = headingsByKey[key] else {
                structurallyChanged = true
                continue
            }
            let cursor = nextIndexByKey[key] ?? 0
            guard cursor < candidates.count else {
                structurallyChanged = true
                continue
            }
            let match = candidates[cursor]
            nextIndexByKey[key] = cursor + 1

            if match.line == entry.lineIndex && !structurallyChanged && idx == rebound.count {
                rebound.append(entry)
            } else {
                structurallyChanged = true
                let now = timestamp ?? ScratchbufCodec.rfc3339UTC()
                timestamp = now
                rebound.append(
                    FoldedHeadingEntry(
                        lineIndex: match.line,
                        headingLevel: match.level,
                        headingFingerprint: match.headingFingerprint,
                        foldVisibility: entry.foldVisibility,
                        updatedAt: now
                    )
                )
            }
        }

        if structurallyChanged || rebound.count != existing.count {
            foldState.foldedHeadings = rebound
        }
    }

    public func updateLiveCursorAndScroll(location: Int, length: Int, scrollY: Double) {
        let maxLen = (bufferText as NSString).length
        liveCursorUTF16 = min(max(0, location), maxLen)
        liveCursorUtf16Length = min(max(0, length), maxLen - liveCursorUTF16)
        liveScrollOffsetY = scrollY.isFinite ? max(0, scrollY) : 0
    }

    public func commitLiveScrollAndCursorToFoldState() {
        let maxLen = (bufferText as NSString).length
        let loc = min(max(0, liveCursorUTF16), maxLen)
        let len = min(max(0, liveCursorUtf16Length), maxLen - loc)
        let scrollY = liveScrollOffsetY.isFinite ? max(0, liveScrollOffsetY) : 0
        suppressFoldDidSet = true
        defer { suppressFoldDidSet = false }
        foldState.cursorUtf16Location = loc
        foldState.cursorUtf16Length = len
        foldState.scrollContentOffsetY = scrollY
    }

    private func makeFoldStateSnapshotForPersistence() -> ScratchbufFoldStateDocument {
        let maxLen = (bufferText as NSString).length
        let loc = min(max(0, liveCursorUTF16), maxLen)
        let len = min(max(0, liveCursorUtf16Length), maxLen - loc)
        let scrollY = liveScrollOffsetY.isFinite ? max(0, liveScrollOffsetY) : 0
        return ScratchbufFoldStateDocument(
            schemaVersion: foldState.schemaVersion,
            updatedAt: ScratchbufCodec.rfc3339UTC(),
            cursorUtf16Location: loc,
            cursorUtf16Length: len,
            scrollContentOffsetY: scrollY,
            foldedHeadings: foldState.foldedHeadings
        )
    }

    private func persistFoldStateOffMainActor() {
        let snapshot = makeFoldStateSnapshotForPersistence()
        let io = documentIO
        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task {
            _ = await previousPersist?.value
            await io.saveFoldStateAsync(snapshot)
        }
    }

    private func persistSyncStateOffMainActor() {
        let snapshot = syncState
        let io = documentIO
        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task {
            _ = await previousPersist?.value
            await io.saveSyncStateAsync(snapshot)
        }
    }

    private func refreshDerivedEdgeProperties(preferences: ScratchbufPreferences) {
        let newHasText = !bufferText.isEmpty
        if hasBufferText != newHasText {
            hasBufferText = newHasText
        }

        let foldingActive = isFoldingEnabled(preferences: preferences)
        var newHasFoldable = false
        var newAnyExpanded = false
        if foldingActive {
            for heading in analysis.headings where heading.subtreeUtf16Len > 0 {
                newHasFoldable = true
                if foldVisibility(for: heading) == .expanded {
                    newAnyExpanded = true
                    break
                }
            }
        }
        if hasFoldableHeadings != newHasFoldable {
            hasFoldableHeadings = newHasFoldable
        }
        if isAnyHeadingExpanded != newAnyExpanded {
            isAnyHeadingExpanded = newAnyExpanded
        }

        let stats = analysis.stats
        let lineNoun = stats.lines == 1 ? "line" : "lines"
        let wordNoun = stats.words == 1 ? "word" : "words"
        let newSummary = "\(stats.lines) \(lineNoun) · \(stats.words) \(wordNoun)"
        if bufferStatsSummary != newSummary {
            bufferStatsSummary = newSummary
        }

        let newHasHeadings = (preferences.formatMode != .none) && !analysis.headings.isEmpty
        if hasHeadingsForJump != newHasHeadings {
            hasHeadingsForJump = newHasHeadings
        }

        let newCompletedCount = preferences.arrangeAndSweepTasksEnabled
            ? ScratchbufBufferTools.countCompletedTasks(
                in: bufferText,
                formatMode: preferences.formatMode
            )
            : 0
        if completedTaskCount != newCompletedCount {
            completedTaskCount = newCompletedCount
        }
    }

    // MARK: - Split Archive Snapshots & Safe Clear

    @discardableResult
    public func saveArchiveSnapshot(
        content: String,
        reason: ArchiveReason,
        preferences: ScratchbufPreferences? = nil
    ) -> ScratchbufArchiveSnapshot? {
        _ = preferences
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let sha = (content == bufferText) ? currentContentSHA256() : ScratchbufCodec.sha256Hex(content)
        if let latest = archiveStore.snapshots.first,
           latest.contentSHA256 == sha && latest.reason == reason {
            return latest
        }

        let snap = ScratchbufArchiveSnapshot(content: content, reason: reason, contentSHA256: sha)
        archiveStore.snapshots.insert(snap, at: 0)
        var prunedIDs: [String] = []
        while archiveStore.snapshots.count > ScratchbufBranding.maxArchives {
            let removed = archiveStore.snapshots.removeLast()
            prunedIDs.append(removed.id)
        }
        archiveStore.updatedAt = ScratchbufCodec.rfc3339UTC()

        let indexSnapshot = archiveStore
        let idsToPrune = prunedIDs
        let io = documentIO
        pendingArchiveBodies[snap.id] = content
        for prunedID in idsToPrune {
            pendingArchiveBodies.removeValue(forKey: prunedID)
        }
        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task { @MainActor [weak self] in
            await previousPersist?.value
            await io.saveArchiveAsync(snapshot: snap, content: content, index: indexSnapshot, prunedIDs: idsToPrune)
            if self?.pendingArchiveBodies[snap.id] == content {
                self?.pendingArchiveBodies.removeValue(forKey: snap.id)
            }
        }
        return snap
    }

    public func saveManualSnapshot() {
        guard !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("Buffer is empty")
            return
        }
        _ = saveArchiveSnapshot(content: bufferText, reason: .manual)
        showToast("Saved snapshot to Archives")
    }

    public func loadArchiveText(id: String) -> String {
        if let pending = pendingArchiveBodies[id] {
            return pending
        }
        return documentIO.loadArchiveContent(id: id) ?? ""
    }

    public func loadArchiveText(id: UUID) -> String {
        loadArchiveText(id: id.uuidString.lowercased())
    }

    public func clearBufferWithAutoArchive(preferences: ScratchbufPreferences) {
        guard !bufferText.isEmpty else { return }
        undoClearBufferBackup = bufferText
        undoClearCursorBackup = liveCursorUTF16
        undoClearFoldedHeadingsBackup = foldState.foldedHeadings
        _ = saveArchiveSnapshot(content: bufferText, reason: .clearBuffer, preferences: preferences)
        replaceBufferFromExternalSource(
            "",
            caretLocation: 0,
            clearFolds: true,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: true
        )
        ScratchbufSpotlightIndex.clearIndex()
        showToast("Buffer cleared & archived", canUndo: true)
    }

    public func undoLastClear(preferences: ScratchbufPreferences) {
        guard let backup = undoClearBufferBackup else { return }
        let savedFolds = undoClearFoldedHeadingsBackup
        let savedCaret = undoClearCursorBackup
        undoClearBufferBackup = nil
        undoClearFoldedHeadingsBackup = []

        foldState.foldedHeadings = savedFolds
        replaceBufferFromExternalSource(
            backup,
            caretLocation: savedCaret,
            clearFolds: false,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: true
        )
        showToast("Restored scratch buffer")
    }

    public func archiveAndRemoveSection(
        _ heading: ScratchbufOrgHeadingDTO,
        preferences: ScratchbufPreferences
    ) {
        let range = ScratchbufBufferTools.sectionRange(
            in: bufferText,
            for: heading,
            allHeadings: analysis.headings
        )
        guard range.length > 0 else { return }

        let ns = bufferText as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return }
        let sectionText = ns.substring(with: range)
        guard !sectionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        _ = saveArchiveSnapshot(content: sectionText, reason: .manual, preferences: preferences)
        undoClearBufferBackup = bufferText
        undoClearCursorBackup = liveCursorUTF16
        undoClearFoldedHeadingsBackup = foldState.foldedHeadings

        var updated = ns.replacingCharacters(in: range, with: "")
        while updated.hasSuffix("\n\n") {
            updated.removeLast()
        }
        let targetCaret = min(range.location, (updated as NSString).length)
        replaceBufferFromExternalSource(
            updated,
            caretLocation: targetCaret,
            clearFolds: false,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: true
        )
        showToast("Archived section", canUndo: true)
    }

    public func sweepCompletedTasksWithUndo(preferences: ScratchbufPreferences) {
        let result = ScratchbufBufferTools.sweepCompletedTasks(
            in: bufferText,
            formatMode: preferences.formatMode
        )
        guard result.removedCount > 0 else { return }

        let sweptContent = result.sweptLines.joined(separator: "\n")
        _ = saveArchiveSnapshot(content: sweptContent, reason: .manual, preferences: preferences)
        undoClearBufferBackup = bufferText
        undoClearCursorBackup = liveCursorUTF16
        undoClearFoldedHeadingsBackup = foldState.foldedHeadings

        replaceBufferFromExternalSource(
            result.updated,
            caretLocation: nil,
            clearFolds: false,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: true
        )
        showToast(
            "Cleared \(result.removedCount) completed task\(result.removedCount == 1 ? "" : "s")",
            canUndo: true
        )
    }

    public func applyArrangedBlock(
        range: NSRange,
        newLines: [String],
        preferences: ScratchbufPreferences
    ) {
        let ns = bufferText as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return }
        let replacement = newLines.joined(separator: "\n")
        let updated = ns.replacingCharacters(in: range, with: replacement)
        guard updated != bufferText else { return }

        undoClearBufferBackup = bufferText
        undoClearCursorBackup = liveCursorUTF16
        undoClearFoldedHeadingsBackup = foldState.foldedHeadings

        replaceBufferFromExternalSource(
            updated,
            caretLocation: range.location,
            clearFolds: false,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: true
        )
        showToast("Reordered lines", canUndo: true)
    }

    public func restoreArchive(_ snapshot: ScratchbufArchiveSnapshot, preferences: ScratchbufPreferences) {
        restoreArchive(id: snapshot.id, preferences: preferences)
    }

    public func restoreArchive(id: UUID, preferences: ScratchbufPreferences) {
        restoreArchive(id: id.uuidString.lowercased(), preferences: preferences)
    }

    public func restoreArchive(id: String, preferences: ScratchbufPreferences) {
        guard let content = pendingArchiveBodies[id] ?? documentIO.loadArchiveContent(id: id) else {
            showToast("Snapshot file could not be loaded.", isError: true)
            return
        }
        if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveArchiveSnapshot(content: bufferText, reason: .restoreBackup, preferences: preferences)
        }
        replaceBufferFromExternalSource(
            content,
            caretLocation: (content as NSString).length,
            clearFolds: true,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: true
        )
        showToast("Restored snapshot")
    }

    public func appendArchiveSnapshot(id: UUID, preferences: ScratchbufPreferences) {
        appendArchiveSnapshot(id: id.uuidString.lowercased(), preferences: preferences)
    }

    public func appendArchiveSnapshot(id: String, preferences: ScratchbufPreferences) {
        guard let content = pendingArchiveBodies[id] ?? documentIO.loadArchiveContent(id: id) else {
            showToast("Snapshot file could not be loaded.", isError: true)
            return
        }
        let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "\n" : "\n\n")
        guard updateBufferText(bufferText + sep + content, preferences: preferences) else { return }
        jumpCaret(to: (bufferText as NSString).length, scroll: true)
        flushPersistence(preferences: preferences, reloadWidgets: false)
        showToast("Appended snapshot")
    }

    public func deleteArchive(id: String) {
        deleteArchives(ids: [id])
    }

    public func deleteArchive(id: UUID) {
        deleteArchives(ids: [id.uuidString.lowercased()])
    }

    public func deleteArchives(ids: Set<UUID>) {
        deleteArchives(ids: Set(ids.map { $0.uuidString.lowercased() }))
    }

    public func deleteArchives(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        archiveStore.snapshots.removeAll { ids.contains($0.id) }
        for id in ids {
            pendingArchiveBodies.removeValue(forKey: id)
        }
        archiveStore.updatedAt = ScratchbufCodec.rfc3339UTC()
        let indexSnapshot = archiveStore
        let io = documentIO
        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task {
            await previousPersist?.value
            await io.deleteArchivesAsync(ids: ids, index: indexSnapshot)
        }
    }

    public func clearAllArchives() {
        archiveStore.snapshots.removeAll()
        pendingArchiveBodies.removeAll()
        archiveStore.updatedAt = ScratchbufCodec.rfc3339UTC()
        let io = documentIO
        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task {
            await previousPersist?.value
            await io.deleteAllArchivesAsync()
        }
    }

    // MARK: - Universal Plain-Text Import & Clean Paste Append

    public func beginImport(from url: URL, preferences: ScratchbufPreferences) {
        let io = documentIO
        importTask?.cancel()
        importTask = Task { @MainActor [weak self] in
            do {
                let result = try await io.readExternalPlainTextAsync(from: url)
                guard !Task.isCancelled, let self else { return }
                if self.bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.applyImportedText(
                        result.text,
                        filename: result.filename,
                        mode: .replaceWithAutoArchive,
                        preferences: preferences
                    )
                } else {
                    self.pendingImportText = result.text
                    self.pendingImportFilename = result.filename
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func applyImportedText(
        _ text: String,
        filename: String,
        mode: ScratchbufImportMode,
        preferences: ScratchbufPreferences
    ) {
        pendingImportText = nil
        pendingImportFilename = nil
        switch mode {
        case .append:
            let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "\n" : "\n\n")
            guard updateBufferText(bufferText + sep + text, preferences: preferences) else { return }
            jumpCaret(to: (bufferText as NSString).length, scroll: true)
            flushPersistence(preferences: preferences, reloadWidgets: false)
            showToast("Appended \(filename)")
        case .replaceWithAutoArchive:
            guard text.utf8.count <= ScratchbufBranding.maxBufferBytes else {
                showToast("Buffer reached the 1 MB limit.", isError: true)
                return
            }
            if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = saveArchiveSnapshot(content: bufferText, reason: .importReplace, preferences: preferences)
            }
            clearFoldedHeadings()
            guard updateBufferText(text, preferences: preferences) else { return }
            jumpCaret(to: 0, scroll: true)
            flushPersistence(preferences: preferences, reloadWidgets: false)
            showToast("Loaded \(filename)")
        }
    }

    @discardableResult
    public func ensureDailyDateDividerIfNeeded(
        preferences: ScratchbufPreferences,
        date: Date = Date()
    ) -> Bool {
        guard preferences.dailyDateDividerEnabled,
              !ScratchbufBufferTools.bufferContainsDailyDivider(bufferText, for: date) else {
            return false
        }
        let heading = ScratchbufBufferTools.dailyDateHeading(for: date, formatMode: preferences.formatMode)
        let updated: String
        if bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated = "\(heading)\n"
        } else if preferences.prependCapturesEnabled {
            updated = "\(heading)\n\(bufferText)"
        } else {
            let sep = bufferText.hasSuffix("\n") ? "\n" : "\n\n"
            updated = bufferText + sep + heading + "\n"
        }
        return updateBufferText(updated, preferences: preferences)
    }

    @discardableResult
    public func appendToBuffer(
        _ raw: String,
        preferences: ScratchbufPreferences,
        date: Date = Date()
    ) -> Bool {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        var incoming = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if preferences.cleanTrackingLinksEnabled {
            incoming = ScratchbufURLCleaner.cleanTrackingLinks(in: incoming).cleaned
        }
        let updated = ScratchbufBufferTools.insertCapturedText(
            incoming,
            into: bufferText,
            prepend: preferences.prependCapturesEnabled,
            dailyDivider: preferences.dailyDateDividerEnabled,
            formatMode: preferences.formatMode,
            date: date
        )
        guard updateBufferText(updated, preferences: preferences) else { return false }
        if preferences.prependCapturesEnabled {
            jumpCaret(to: 0, scroll: true)
        } else {
            requestJumpToBottom()
        }
        flushPersistence(preferences: preferences, reloadWidgets: false)
        return true
    }

    public func appendPastedText(_ raw: String, preferences: ScratchbufPreferences) {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("Clipboard has no text to paste")
            return
        }
        var cleaned = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var strippedCount = 0
        if preferences.cleanTrackingLinksEnabled {
            let cleanResult = ScratchbufURLCleaner.cleanTrackingLinks(in: cleaned)
            cleaned = cleanResult.cleaned
            strippedCount = cleanResult.strippedCount
        }
        let updated = ScratchbufBufferTools.insertCapturedText(
            cleaned,
            into: bufferText,
            prepend: preferences.prependCapturesEnabled,
            dailyDivider: preferences.dailyDateDividerEnabled,
            formatMode: preferences.formatMode
        )
        guard updateBufferText(updated, preferences: preferences) else { return }
        if preferences.prependCapturesEnabled {
            jumpCaret(to: 0, scroll: true)
        } else {
            requestJumpToBottom()
        }
        flushPersistence(preferences: preferences, reloadWidgets: false)
        let actionVerb = preferences.prependCapturesEnabled ? "Prepended" : "Appended"
        if strippedCount > 0 {
            showToast("\(actionVerb) clipboard · cleaned \(strippedCount) link\(strippedCount == 1 ? "" : "s")")
        } else {
            showToast("\(actionVerb) clipboard")
        }
    }

    public func pasteAndAppendFromClipboard(preferences: ScratchbufPreferences) {
        #if canImport(UIKit)
        guard let raw = UIPasteboard.general.string else {
            showToast("Clipboard has no text to paste")
            return
        }
        appendPastedText(raw, preferences: preferences)
        #endif
    }

    // MARK: - App Group IPC + Darwin Live Drain (F1/F2/F6)

    /// Activates Darwin notification observers (IPC changed + Quick Capture) and live linked-file presenter.
    public func activateIPCListeners(preferences: ScratchbufPreferences) {
        ipcObserverPreferences = preferences
        if ipcChangedObserver == nil {
            ipcChangedObserver = ScratchbufDarwinNotificationObserver(
                name: ScratchbufBranding.ipcChangedDarwinNotification
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleDarwinIPCChanged()
                }
            }
        }
        if quickCaptureObserver == nil {
            quickCaptureObserver = ScratchbufDarwinNotificationObserver(
                name: ScratchbufBranding.quickCaptureDarwinNotification
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleDarwinQuickCapture()
                }
            }
        }
        updateLinkedFilePresenter(preferences: preferences)
    }

    private func handleDarwinIPCChanged() {
        guard let prefs = ipcObserverPreferences else { return }
        scheduleIPCDrain(preferences: prefs)
    }

    private func handleDarwinQuickCapture() {
        guard let prefs = ipcObserverPreferences else { return }
        scheduleIPCDrain(preferences: prefs)
    }

    private func scheduleIPCDrain(preferences: ScratchbufPreferences) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.drainPendingIPCQueuesAsync(preferences: preferences)
        }
    }

    private func mergeInitialDrainedAppendIDs(_ loadedIDs: [String]) {
        guard !loadedIDs.isEmpty else { return }
        var seen = Set<String>()
        var merged: [String] = []
        merged.reserveCapacity(loadedIDs.count + lastDrainedAppendIDs.count)
        for id in loadedIDs where seen.insert(id).inserted {
            merged.append(id)
        }
        for id in lastDrainedAppendIDs where seen.insert(id).inserted {
            merged.append(id)
        }
        if merged.count > ScratchbufBranding.maxPendingAppends {
            merged.removeFirst(merged.count - ScratchbufBranding.maxPendingAppends)
        }
        lastDrainedAppendIDs = merged
    }

    /// Pure FIFO checkbox toggle applier matching `ScratchbufIPCStore.composePreviewItems`.
    /// Uses `ScratchbufCodec.checkboxLineHash(for:)` so >256B and CRLF lines stay in exact sync.
    public static func applyPendingCheckboxToggles(
        _ toggles: [PendingCheckboxToggle],
        to text: String
    ) -> (updatedText: String, appliedCount: Int) {
        guard !toggles.isEmpty, !text.isEmpty else {
            return (text, 0)
        }
        var lines = text.components(separatedBy: "\n")
        var appliedCount = 0

        for toggle in toggles {
            guard lines.indices.contains(toggle.lineIndex) else { continue }
            let currentLine = lines[toggle.lineIndex]
            guard ScratchbufCodec.checkboxLineHash(for: currentLine) == toggle.lineHash else { continue }
            guard let parsed = ScratchbufCodec.parseCheckboxLine(currentLine),
                  parsed.checked != toggle.targetChecked else {
                continue
            }
            lines[toggle.lineIndex] = parsed.toggledLine
            appliedCount += 1
        }

        guard appliedCount > 0 else {
            return (text, 0)
        }
        return (lines.joined(separator: "\n"), appliedCount)
    }

    @discardableResult
    private func applyDrainedCheckboxToggles(
        _ toggles: [PendingCheckboxToggle],
        preferences: ScratchbufPreferences
    ) -> Int {
        guard !toggles.isEmpty else { return 0 }

        let drainedIDs = Set(toggles.map(\.id))
        let result = Self.applyPendingCheckboxToggles(toggles, to: bufferText)
        let io = documentIO

        if result.appliedCount > 0 && result.updatedText != bufferText {
            let finalText = syncedOrgProgressCookiesText(
                afterTogglingCheckboxIn: result.updatedText,
                preferences: preferences
            )
            bufferText = finalText
            bufferRevision += 1
            lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
            reanalyze(preferences: preferences)
            onLocalBufferEdit?(finalText)
            // Persist locally BEFORE removing drained IPC toggles off `@MainActor` (zero crash-loss window).
            enqueueBackgroundLocalPersist(
                preferences: preferences,
                reloadWidgets: false,
                pushRemote: true,
                immediateSpotlight: false
            )
            let persistTask = latestLocalPersistTask
            let publishState = ipcPublishState
            latestLocalPersistTask = Task { @MainActor [weak self] in
                _ = await persistTask?.value
                await io.localActor.perform {
                    _ = ScratchbufIPCStore.removeDrainedCheckboxToggles(ids: drainedIDs)
                    publishState.clearWidgetReloadPending()
                }
                self?.widgetTimelineReloadCount += 1
                #if canImport(WidgetKit)
                if ScratchbufIPCStore.testOverrideContainerURL == nil {
                    WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
                }
                #endif
            }
        } else {
            let persistTask = latestLocalPersistTask
            latestLocalPersistTask = Task { @MainActor in
                _ = await persistTask?.value
                await io.localActor.perform {
                    _ = ScratchbufIPCStore.removeDrainedCheckboxToggles(ids: drainedIDs)
                }
            }
            if result.appliedCount > 0 {
                publishKeychainSnapshot(preferences: preferences, reloadWidgets: true)
            }
        }
        return result.appliedCount
    }

    @discardableResult
    private func applyDrainedAppends(
        _ items: [PendingAppendItem],
        preferences: ScratchbufPreferences
    ) -> Int {
        applyDrainedAppendsInternal(
            items,
            preferences: preferences,
            deferPersistenceAndCleanup: false
        ).appliedCount
    }

    private func applyDrainedAppendsInternal(
        _ items: [PendingAppendItem],
        preferences: ScratchbufPreferences,
        deferPersistenceAndCleanup: Bool
    ) -> (appliedCount: Int, drainedIDs: Set<String>) {
        guard !items.isEmpty else { return (0, []) }

        var drainedIDsOrdered: [String] = []
        var appendedChunks: [String] = []
        let alreadyDrained = Set(lastDrainedAppendIDs)

        for item in items {
            drainedIDsOrdered.append(item.id)
            if alreadyDrained.contains(item.id) { continue }
            var normalized = item.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if preferences.cleanTrackingLinksEnabled && !normalized.isEmpty {
                normalized = ScratchbufURLCleaner.cleanTrackingLinks(in: normalized).cleaned
            }
            if !normalized.isEmpty {
                appendedChunks.append(normalized)
            }
        }

        if !appendedChunks.isEmpty {
            let joined = appendedChunks.joined(separator: "\n\n")
            let updatedText: String
            if preferences.prependCapturesEnabled || preferences.dailyDateDividerEnabled {
                updatedText = ScratchbufBufferTools.insertCapturedText(
                    joined,
                    into: bufferText,
                    prepend: preferences.prependCapturesEnabled,
                    dailyDivider: preferences.dailyDateDividerEnabled,
                    formatMode: preferences.formatMode
                )
            } else {
                let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "\n" : "\n\n")
                updatedText = bufferText + sep + joined
            }
            guard updateBufferText(updatedText, preferences: preferences) else {
                return (0, [])
            }
            if !deferPersistenceAndCleanup {
                let targetOffset = preferences.prependCapturesEnabled ? 0 : (bufferText as NSString).length
                jumpCaret(to: targetOffset, scroll: true)
            }
        }

        lastDrainedAppendIDs.append(contentsOf: drainedIDsOrdered)
        if lastDrainedAppendIDs.count > ScratchbufBranding.maxPendingAppends {
            lastDrainedAppendIDs.removeFirst(lastDrainedAppendIDs.count - ScratchbufBranding.maxPendingAppends)
        }

        let drainedIDSet = Set(drainedIDsOrdered)
        if !deferPersistenceAndCleanup {
            let io = documentIO
            enqueueBackgroundLocalPersist(
                preferences: preferences,
                reloadWidgets: !appendedChunks.isEmpty,
                pushRemote: true,
                immediateSpotlight: false
            )
            let persistTask = latestLocalPersistTask
            latestLocalPersistTask = Task { @MainActor in
                _ = await persistTask?.value
                await io.localActor.perform {
                    _ = ScratchbufIPCStore.removeDrainedAppends(ids: drainedIDSet)
                }
            }

            if !appendedChunks.isEmpty {
                let verb = preferences.prependCapturesEnabled ? "Prepended" : "Appended"
                showToast("\(verb) \(appendedChunks.count) item\(appendedChunks.count == 1 ? "" : "s") to *scratch*")
            }
        }

        return (appendedChunks.count, drainedIDSet)
    }

    @discardableResult
    private func drainArchiveAndClearAndAppends(
        archiveAndClear: PendingArchiveAndClearCommand?,
        appends: [PendingAppendItem],
        preferences: ScratchbufPreferences
    ) -> Int {
        guard let clearCmd = archiveAndClear else {
            return applyDrainedAppends(appends, preferences: preferences)
        }

        if lastDrainedArchiveAndClearIDs.contains(clearCmd.id) {
            let postClearAppends = appends.filter {
                ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt)
            }
            return applyDrainedAppends(postClearAppends, preferences: preferences)
        }

        let preClearAppends = appends.filter {
            !ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt)
        }
        let postClearAppends = appends.filter {
            ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt)
        }

        // 1. Apply pre-clear appends first so they are safely captured inside the archive snapshot.
        let preClearResult = applyDrainedAppendsInternal(
            preClearAppends,
            preferences: preferences,
            deferPersistenceAndCleanup: true
        )

        // 2. Archive and clear the pre-clear buffer (persisting archive + empty buffer).
        lastDrainedArchiveAndClearIDs.insert(clearCmd.id)
        if !bufferText.isEmpty {
            clearBufferWithAutoArchive(preferences: preferences)
        } else {
            publishKeychainSnapshot(preferences: preferences, reloadWidgets: postClearAppends.isEmpty)
        }

        // 3. Consume `archive_and_clear.json` and drained pre-clear append files ONLY after
        //    the archive snapshot and cleared buffer have persisted off `@MainActor`.
        let persistTask = latestLocalPersistTask
        let io = documentIO
        let clearID = clearCmd.id
        let preClearIDs = preClearResult.drainedIDs
        latestLocalPersistTask = Task { @MainActor in
            _ = await persistTask?.value
            await io.localActor.perform {
                if !preClearIDs.isEmpty {
                    _ = ScratchbufIPCStore.removeDrainedAppends(ids: preClearIDs)
                }
                ScratchbufIPCStore.removePendingArchiveAndClear(matchingID: clearID)
            }
        }

        // 4. Apply post-clear appends onto the freshly cleared buffer.
        let postClearAppliedCount = applyDrainedAppends(postClearAppends, preferences: preferences)
        return preClearResult.appliedCount + postClearAppliedCount
    }

    @discardableResult
    public func drainPendingCheckboxToggles(preferences: ScratchbufPreferences) -> Int {
        let toggles = ScratchbufIPCStore.readPendingCheckboxToggles()
        return applyDrainedCheckboxToggles(toggles, preferences: preferences)
    }

    /// Off-`@MainActor` unified IPC queue drain used on launch, foreground resume, and Darwin wakeups.
    /// Reads all App Group `NSFileCoordinator` queues on `documentIO.localActor`, hopping to `@MainActor`
    /// only when pending items exist, and deletes drained items off `@MainActor`.
    @discardableResult
    public func drainPendingIPCQueuesAsync(preferences: ScratchbufPreferences) async -> Int {
        activateIPCListeners(preferences: preferences)
        if let existing = ipcDrainTask {
            ipcDrainNeedsRerun = true
            ipcDrainRerunPreferences = preferences
            return await existing.value
        }

        let task = Task { @MainActor [weak self] () -> Int in
            guard let self else { return 0 }
            defer {
                self.ipcDrainTask = nil
                self.ipcDrainRerunPreferences = nil
            }
            var totalDrained = 0
            var currentPrefs = preferences
            repeat {
                self.ipcDrainNeedsRerun = false
                totalDrained += await self.performSingleAsyncIPCDrain(preferences: currentPrefs)
                if self.ipcDrainNeedsRerun, let nextPrefs = self.ipcDrainRerunPreferences {
                    currentPrefs = nextPrefs
                }
            } while self.ipcDrainNeedsRerun && !Task.isCancelled
            return totalDrained
        }
        ipcDrainTask = task
        return await task.value
    }

    private func performSingleAsyncIPCDrain(preferences: ScratchbufPreferences) async -> Int {
        let io = documentIO
        let needsInitialDrainedIDs = !hasLoadedInitialDrainedAppendIDs

        let batch: PendingIPCBatch = await io.localActor.perform {
            let initialDrained = needsInitialDrainedIDs
                ? ScratchbufIPCStore.loadSnapshot()?.lastDrainedAppendIDs
                : nil
            let toggles = ScratchbufIPCStore.readPendingCheckboxToggles()
            let archiveAndClear = ScratchbufIPCStore.loadPendingArchiveAndClear()
            let appends = ScratchbufIPCStore.loadPendingAppends().items
            let attachments = ScratchbufIPCStore.loadPendingAttachments()
            let quickCapture = ScratchbufIPCStore.consumeQuickCaptureRequested()
            return PendingIPCBatch(
                initialDrainedAppendIDs: initialDrained,
                toggles: toggles,
                archiveAndClear: archiveAndClear,
                appends: appends,
                attachments: attachments,
                quickCaptureRequested: quickCapture
            )
        }

        if needsInitialDrainedIDs {
            hasLoadedInitialDrainedAppendIDs = true
            if let ids = batch.initialDrainedAppendIDs {
                mergeInitialDrainedAppendIDs(ids)
            }
        }

        guard batch.hasAnyWork else { return 0 }

        // 1. Drain widget checkbox toggles FIRST while line indices match snapshot time.
        if !batch.toggles.isEmpty {
            if let clearCmd = batch.archiveAndClear {
                let preClearToggles = batch.toggles.filter {
                    !ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt)
                }
                if !preClearToggles.isEmpty {
                    _ = applyDrainedCheckboxToggles(preClearToggles, preferences: preferences)
                }
                let postClearToggleIDs = Set(
                    batch.toggles
                        .filter { ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt) }
                        .map(\.id)
                )
                if !postClearToggleIDs.isEmpty {
                    let persistTask = latestLocalPersistTask
                    latestLocalPersistTask = Task { @MainActor in
                        _ = await persistTask?.value
                        await io.localActor.perform {
                            _ = ScratchbufIPCStore.removeDrainedCheckboxToggles(ids: postClearToggleIDs)
                        }
                    }
                }
            } else {
                _ = applyDrainedCheckboxToggles(batch.toggles, preferences: preferences)
            }
        }

        // 2 & 3. Partition appends around any pending Archive & Clear command (pre-clear -> archive+clear -> post-clear).
        let drainedCount = drainArchiveAndClearAndAppends(
            archiveAndClear: batch.archiveAndClear,
            appends: batch.appends,
            preferences: preferences
        )

        // 4. Drain any staged Share Extension attachments without re-reading the IPC directory.
        if !batch.attachments.isEmpty {
            schedulePendingAttachmentDrain(preferences: preferences, preloaded: batch.attachments)
        }

        // 5. Consume any pending Quick-Capture launch flag (Action Button / Control Widget / OpenScratchIntent).
        if batch.quickCaptureRequested {
            triggerQuickCapture()
        }

        return drainedCount
    }

    /// Synchronous IPC queue drain retained for unit tests:
    /// checkbox toggles -> archive & clear command -> text appends -> staged attachments -> quick capture flag.
    @discardableResult
    public func drainPendingIPCQueues(preferences: ScratchbufPreferences) -> Int {
        activateIPCListeners(preferences: preferences)

        if !hasLoadedInitialDrainedAppendIDs {
            hasLoadedInitialDrainedAppendIDs = true
            if let snap = ScratchbufIPCStore.loadSnapshot() {
                mergeInitialDrainedAppendIDs(snap.lastDrainedAppendIDs)
            }
        }

        let pendingArchiveAndClear = ScratchbufIPCStore.loadPendingArchiveAndClear()

        // 1. Drain widget checkbox toggles FIRST while line indices match snapshot time.
        let allToggles = ScratchbufIPCStore.readPendingCheckboxToggles()
        if !allToggles.isEmpty {
            if let clearCmd = pendingArchiveAndClear {
                let preClearToggles = allToggles.filter {
                    !ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt)
                }
                if !preClearToggles.isEmpty {
                    _ = applyDrainedCheckboxToggles(preClearToggles, preferences: preferences)
                }
                let postClearToggleIDs = Set(
                    allToggles
                        .filter { ScratchbufIPCStore.isTimestamp($0.createdAt, after: clearCmd.createdAt) }
                        .map(\.id)
                )
                if !postClearToggleIDs.isEmpty {
                    let io = documentIO
                    let persistTask = latestLocalPersistTask
                    latestLocalPersistTask = Task { @MainActor in
                        _ = await persistTask?.value
                        await io.localActor.perform {
                            _ = ScratchbufIPCStore.removeDrainedCheckboxToggles(ids: postClearToggleIDs)
                        }
                    }
                }
            } else {
                _ = applyDrainedCheckboxToggles(allToggles, preferences: preferences)
            }
        }

        // 2 & 3. Partition appends around any pending Archive & Clear command (pre-clear -> archive+clear -> post-clear).
        let envelope = ScratchbufIPCStore.loadPendingAppends()
        let drainedCount = drainArchiveAndClearAndAppends(
            archiveAndClear: pendingArchiveAndClear,
            appends: envelope.items,
            preferences: preferences
        )

        // 4. Drain any staged Share Extension attachments asynchronously without re-reading the queue.
        let pendingAttachments = ScratchbufIPCStore.loadPendingAttachments()
        if !pendingAttachments.isEmpty {
            schedulePendingAttachmentDrain(preferences: preferences, preloaded: pendingAttachments)
        }

        // 5. Consume any pending Quick-Capture launch flag (Action Button / Control Widget / OpenScratchIntent).
        if ScratchbufIPCStore.consumeQuickCaptureRequested() {
            triggerQuickCapture()
        }

        return drainedCount
    }

    /// Compatibility entry point forwarding to `drainPendingIPCQueues(preferences:)`.
    @discardableResult
    public func drainKeychainAppendQueue(preferences: ScratchbufPreferences) -> Int {
        drainPendingIPCQueues(preferences: preferences)
    }

    private func schedulePendingAttachmentDrain(
        preferences: ScratchbufPreferences,
        preloaded: [PendingAttachmentItem]? = nil
    ) {
        if attachmentDrainTask != nil {
            attachmentDrainNeedsRerun = true
            attachmentDrainRerunPreferences = preferences
            return
        }
        attachmentDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.attachmentDrainTask = nil
                self.attachmentDrainRerunPreferences = nil
            }
            var currentPrefs = preferences
            var nextPreloaded = preloaded
            repeat {
                self.attachmentDrainNeedsRerun = false
                _ = await self.drainPendingAttachmentsAsync(
                    preferences: currentPrefs,
                    preloaded: nextPreloaded
                )
                nextPreloaded = nil
                if self.attachmentDrainNeedsRerun, let rerunPrefs = self.attachmentDrainRerunPreferences {
                    currentPrefs = rerunPrefs
                }
            } while self.attachmentDrainNeedsRerun && !Task.isCancelled
        }
    }

    @discardableResult
    public func drainPendingAttachmentsAsync(preferences: ScratchbufPreferences) async -> Int {
        await drainPendingAttachmentsAsync(preferences: preferences, preloaded: nil)
    }

    @discardableResult
    private func drainPendingAttachmentsAsync(
        preferences: ScratchbufPreferences,
        preloaded: [PendingAttachmentItem]?
    ) async -> Int {
        let io = documentIO
        let pending: [PendingAttachmentItem]
        if let preloaded {
            pending = preloaded
        } else {
            pending = await io.localActor.perform {
                ScratchbufIPCStore.loadPendingAttachments()
            }
        }
        guard !pending.isEmpty else { return 0 }

        let resolvedItems: [ResolvedStagedAttachment] = await io.localActor.perform {
            pending.map { item in
                if let url = ScratchbufIPCStore.stagedAttachmentFileURL(for: item),
                   FileManager.default.fileExists(atPath: url.path) {
                    return ResolvedStagedAttachment(item: item, stagedURL: url)
                }
                return ResolvedStagedAttachment(item: item, stagedURL: nil)
            }
        }

        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let isFolder = folderBookmark != nil
        let refreshHandler = makeBookmarkRefreshHandler()

        var insertedLinks: [String] = []
        var succeededIDs = Set<String>()
        var staleIDs = Set<String>()

        for entry in resolvedItems {
            guard let stagedURL = entry.stagedURL else {
                staleIDs.insert(entry.item.id)
                continue
            }
            let item = entry.item
            do {
                let saved = try await io.saveAttachmentAsync(
                    sourceFileURL: stagedURL,
                    suggestedName: item.originalFilename.isEmpty ? nil : item.originalFilename,
                    preferredExtension: nil,
                    folderBookmarkBase64: folderBookmark,
                    isFolderSync: isFolder,
                    onBookmarkRefreshed: refreshHandler
                )
                let label = item.displayLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? saved.displayLabel
                    : item.displayLabel
                let link = formattedAttachmentLink(
                    filename: saved.filename,
                    displayLabel: label,
                    formatMode: preferences.formatMode
                )
                insertedLinks.append(link)
                succeededIDs.insert(item.id)
            } catch {
                showToast(error.localizedDescription, isError: true)
            }
        }

        if !staleIDs.isEmpty {
            let idsToRemove = staleIDs
            await io.localActor.perform {
                _ = ScratchbufIPCStore.removeDrainedAttachments(ids: idsToRemove, deleteStagedFiles: true)
            }
        }

        guard !insertedLinks.isEmpty else { return 0 }
        let joined = insertedLinks.joined(separator: "\n")
        let updatedText = ScratchbufBufferTools.insertCapturedText(
            joined,
            into: bufferText,
            prepend: preferences.prependCapturesEnabled,
            dailyDivider: preferences.dailyDateDividerEnabled,
            formatMode: preferences.formatMode
        )
        guard updateBufferText(updatedText, preferences: preferences) else {
            return 0
        }
        let targetOffset = preferences.prependCapturesEnabled ? 0 : (bufferText as NSString).length
        jumpCaret(to: targetOffset, scroll: true)
        await flushPersistenceAsync(preferences: preferences, reloadWidgets: true)
        let idsToDelete = succeededIDs
        await io.localActor.perform {
            _ = ScratchbufIPCStore.removeDrainedAttachments(ids: idsToDelete, deleteStagedFiles: true)
        }
        showToast("Attached \(insertedLinks.count) item\(insertedLinks.count == 1 ? "" : "s") to *scratch*")
        return insertedLinks.count
    }

    public func publishKeychainSnapshot(
        preferences: ScratchbufPreferences,
        reloadWidgets: Bool = false
    ) {
        let textSnapshot = bufferText
        let revision = bufferRevision
        let lineCount = analysis.stats.lines
        let themeID = preferences.themeID
        let oledBlack = preferences.oledBlack
        let isPrivacyLocked = preferences.biometricLockEnabled
        let drainedIDs = lastDrainedAppendIDs
        let io = documentIO
        let publishState = ipcPublishState

        let previousPersist = latestLocalPersistTask
        latestLocalPersistTask = Task { @MainActor [weak self] in
            _ = await previousPersist?.value
            let shouldReloadWidgets: Bool = await io.localActor.perform {
                Self.publishIPCMirrorAndSnapshot(
                    text: textSnapshot,
                    bufferRevision: revision,
                    totalLineCount: lineCount,
                    themeID: themeID,
                    oledBlack: oledBlack,
                    isPrivacyLocked: isPrivacyLocked,
                    lastDrainedAppendIDs: drainedIDs,
                    reloadWidgets: reloadWidgets,
                    publishState: publishState
                )
            }
            if shouldReloadWidgets {
                self?.widgetTimelineReloadCount += 1
                #if canImport(WidgetKit)
                if ScratchbufIPCStore.testOverrideContainerURL == nil {
                    WidgetCenter.shared.reloadTimelines(ofKind: ScratchbufBranding.previewWidgetKind)
                }
                #endif
            }
        }
    }

    /// Reverse `O(tail)` scan from `endIndex` backwards for up to `maxLines` non-empty lines,
    /// avoiding `bufferText.components(separatedBy: "\n")` full-buffer String allocation on 1 MB buffers.
    nonisolated public static func extractTailPreviewItems(
        from text: String,
        maxLines: Int = 24
    ) -> (tailLines: [String], tailItems: [SharedPreviewLine]) {
        guard !text.isEmpty, maxLines > 0 else { return ([], []) }

        let utf8 = text.utf8
        var collectedReversed: [(text: String, newlinesAfterLine: Int)] = []
        collectedReversed.reserveCapacity(maxLines)

        var lineEnd = utf8.endIndex
        var cursor = utf8.endIndex
        var newlinesFromEnd = 0

        while cursor > utf8.startIndex {
            let prev = utf8.index(before: cursor)
            if utf8[prev] == 0x0A { // '\n'
                let slice = String(decoding: utf8[cursor..<lineEnd], as: UTF8.self)
                if !slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    collectedReversed.append((slice, newlinesFromEnd))
                    if collectedReversed.count >= maxLines {
                        // Count remaining '\n' bytes before `prev` (including `prev`) with zero allocations.
                        newlinesFromEnd += 1
                        var scan = prev
                        while scan > utf8.startIndex {
                            scan = utf8.index(before: scan)
                            if utf8[scan] == 0x0A {
                                newlinesFromEnd += 1
                            }
                        }
                        break
                    }
                }
                newlinesFromEnd += 1
                lineEnd = prev
                cursor = prev
            } else {
                cursor = prev
            }
        }

        // Handle first line (index 0) if we reached `startIndex` before hitting `maxLines`.
        if collectedReversed.count < maxLines {
            let firstSlice = String(decoding: utf8[utf8.startIndex..<lineEnd], as: UTF8.self)
            if !firstSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                collectedReversed.append((firstSlice, newlinesFromEnd))
            }
        }

        let totalNewlines = newlinesFromEnd
        var tailLines: [String] = []
        var tailItems: [SharedPreviewLine] = []
        tailLines.reserveCapacity(collectedReversed.count)
        tailItems.reserveCapacity(collectedReversed.count)

        for entry in collectedReversed.reversed() {
            let lineIndex = max(0, totalNewlines - entry.newlinesAfterLine)
            tailLines.append(entry.text)
            tailItems.append(SharedPreviewLine(lineIndex: lineIndex, rawLine: entry.text))
        }

        return (tailLines, tailItems)
    }

    nonisolated private static func computeSnapshotFingerprint(
        totalLineCount: Int,
        themeID: ScratchbufThemeID,
        oledBlack: Bool,
        isEmpty: Bool,
        isPrivacyLocked: Bool,
        tailItems: [SharedPreviewLine],
        lastDrainedAppendIDs: [String]
    ) -> String {
        var fpInput = "\(totalLineCount)|\(themeID.rawValue)|\(oledBlack)|\(isEmpty)|\(isPrivacyLocked)|"
        for item in tailItems {
            fpInput.append("\(item.lineIndex):\(item.lineHash),")
        }
        fpInput.append("|")
        for id in lastDrainedAppendIDs.suffix(ScratchbufBranding.maxPendingAppends) {
            fpInput.append(id)
            fpInput.append(",")
        }
        return ScratchbufCodec.fnv1a64Hex(fpInput)
    }

    nonisolated private static func publishIPCMirrorAndSnapshot(
        text: String,
        bufferRevision: Int64,
        totalLineCount: Int,
        themeID: ScratchbufThemeID,
        oledBlack: Bool,
        isPrivacyLocked: Bool = false,
        lastDrainedAppendIDs: [String],
        reloadWidgets: Bool,
        publishState: IPCPublishState
    ) -> Bool {
        // 1. Clear `full_buffer.txt` mirror (and Keychain fallback) when privacy-locked;
        //    otherwise gate writes by `bufferRevision`, skipping redundant cold-launch rewrites.
        if isPrivacyLocked {
            ScratchbufIPCStore.clearFullBufferMirror()
            publishState.setMirrorRevision(-1)
        } else {
            let lastMirrorRev = publishState.mirrorRevision()
            if lastMirrorRev != bufferRevision {
                let matchesOnDisk = (lastMirrorRev == -1) && (ScratchbufIPCStore.loadFullBufferMirror() == text)
                if matchesOnDisk || ScratchbufIPCStore.saveFullBufferMirror(text) {
                    publishState.setMirrorRevision(bufferRevision)
                }
            }
        }

        // 2. Build tail preview & snapshot off `@MainActor`, redacting preview lines when privacy-locked.
        let (tailLines, tailItems): ([String], [SharedPreviewLine]) = isPrivacyLocked
            ? ([], [])
            : extractTailPreviewItems(from: text, maxLines: 24)
        let isEmpty = isPrivacyLocked ? text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : tailItems.isEmpty
        let fingerprint = computeSnapshotFingerprint(
            totalLineCount: totalLineCount,
            themeID: themeID,
            oledBlack: oledBlack,
            isEmpty: isEmpty,
            isPrivacyLocked: isPrivacyLocked,
            tailItems: tailItems,
            lastDrainedAppendIDs: lastDrainedAppendIDs
        )

        var didWriteSnapshot = false
        let previousFingerprint = publishState.snapshotFingerprint()
        if previousFingerprint != fingerprint {
            var matchesOnDisk = false
            if previousFingerprint == nil,
               let existing = ScratchbufIPCStore.loadSnapshot(),
               let existingItems = existing.tailLineItems {
                let existingFP = computeSnapshotFingerprint(
                    totalLineCount: existing.totalLineCount,
                    themeID: existing.themeID,
                    oledBlack: existing.oledBlack,
                    isEmpty: existing.isEmpty,
                    isPrivacyLocked: existing.isPrivacyLocked,
                    tailItems: existingItems,
                    lastDrainedAppendIDs: existing.lastDrainedAppendIDs
                )
                if existingFP == fingerprint {
                    publishState.setSnapshotFingerprint(fingerprint)
                    matchesOnDisk = true
                }
            }

            if !matchesOnDisk {
                let snapshot = SharedBufferSnapshot(
                    tailLines: tailLines,
                    tailLineItems: tailItems,
                    totalLineCount: totalLineCount,
                    themeID: themeID,
                    oledBlack: oledBlack,
                    isEmpty: isEmpty,
                    lastDrainedAppendIDs: lastDrainedAppendIDs,
                    isPrivacyLocked: isPrivacyLocked
                )
                if ScratchbufIPCStore.saveSnapshot(snapshot) {
                    publishState.recordSnapshotWritten(fingerprint: fingerprint)
                    didWriteSnapshot = true
                }
            }
        }

        return publishState.consumeWidgetReloadIfNeeded(
            didWriteSnapshot: didWriteSnapshot,
            reloadWidgets: reloadWidgets
        )
    }

    // MARK: - Plain-Text Attachments (Local-First + Optional Folder Sync)

    public var isSyncCurrentlyActive: Bool {
        syncState.bookmarkDataBase64 != nil
            && (syncState.status == .active || syncState.status == .conflictResolved)
    }

    public var isFolderSyncActive: Bool {
        syncState.isFolderSync
            && (syncState.status == .active || syncState.status == .conflictResolved)
            && syncState.bookmarkDataBase64 != nil
    }

    public var orphanAttachmentsTotalBytes: Int64 {
        orphanAttachments.reduce(0) { $0 + $1.byteCount }
    }

    private func activeSyncFolderBookmark(preferences: ScratchbufPreferences? = nil) -> String? {
        if let preferences, !preferences.icloudSyncEnabled {
            return nil
        }
        guard isFolderSyncActive else { return nil }
        return syncState.bookmarkDataBase64
    }

    public func formattedAttachmentLink(
        filename: String,
        displayLabel: String,
        formatMode: ScratchbufFormatMode
    ) -> String {
        let safeLabel = displayLabel
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = safeLabel.isEmpty ? filename : safeLabel
        switch formatMode {
        case .markdown:
            return "[\(label)](attachments/\(filename))"
        case .orgMode:
            return "[[file:attachments/\(filename)][\(label)]]"
        case .none:
            return "attachments/\(filename)"
        }
    }

    public func queuePendingInsertSnippet(_ text: String) {
        guard !text.isEmpty else { return }
        nextInsertSnippetID &+= 1
        pendingInsertSnippet = (id: nextInsertSnippetID, text: text)
    }

    public func consumePendingInsertSnippet(id: Int) {
        if pendingInsertSnippet?.id == id {
            pendingInsertSnippet = nil
        }
    }

    /// Uses live buffer plus cached `referencedAttachments` from `archives_index.json` (zero disk reads of archive bodies!).
    public func allReferencedAttachmentFilenames() -> Set<String> {
        var found = ScratchbufDocumentIO.extractReferencedAttachmentFilenames(from: [bufferText])
        for snapshot in archiveStore.snapshots {
            found.formUnion(snapshot.referencedAttachments)
        }
        return found
    }

    /// Removes Markdown, Org-Mode, and bare links referencing `attachments/<filename>` cleanly
    /// using a strict left-boundary anchor so URLs like `https://example.com/attachments/photo.png`
    /// are never corrupted and `file:` prefixes are never left dangling.
    public static func removingAttachmentLinks(for filename: String, from text: String) -> String {
        guard ScratchbufDocumentIO.isValidAttachmentFilename(filename), !text.isEmpty else {
            return text
        }
        let escaped = NSRegularExpression.escapedPattern(for: filename)
        let pattern =
            "(?:!?\\[[^\\]\\n]*\\]\\((?:file:)?(?:\\./)?attachments/\(escaped)\\))"
            + "|(?:\\[\\[(?:file:)?(?:\\./)?attachments/\(escaped)\\]\\[[^\\]\\n]*\\]\\])"
            + "|(?:\\[\\[(?:file:)?(?:\\./)?attachments/\(escaped)\\]\\])"
            + "|(?:(?:^|(?<=[\\s(\\[<\"']))(?:file:)?(?:\\./)?attachments/\(escaped)(?![A-Za-z0-9._/-]))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }

        let lines = text.components(separatedBy: "\n")
        var keptLines: [String] = []
        keptLines.reserveCapacity(lines.count)

        for line in lines {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            if regex.firstMatch(in: line, options: [], range: fullRange) == nil {
                keptLines.append(line)
                continue
            }
            let stripped = regex.stringByReplacingMatches(
                in: line,
                options: [],
                range: fullRange,
                withTemplate: ""
            )
            if stripped.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }
            let leadingIndent = String(stripped.prefix(while: { $0 == " " || $0 == "\t" }))
            var body = String(stripped.dropFirst(leadingIndent.count))
            while body.contains("  ") {
                body = body.replacingOccurrences(of: "  ", with: " ")
            }
            while body.last == " " || body.last == "\t" {
                body.removeLast()
            }
            keptLines.append(leadingIndent + body)
        }

        return keptLines.joined(separator: "\n")
    }

    @discardableResult
    public func attachFromStagedFile(
        url: URL,
        suggestedName: String? = nil,
        preferredExtension: String? = nil,
        preferences: ScratchbufPreferences,
        insertViaPendingSnippet: Bool = false
    ) async -> String? {
        let io = documentIO
        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let refreshHandler = makeBookmarkRefreshHandler()
        return await performAttachmentSave(
            preferences: preferences,
            insertViaPendingSnippet: insertViaPendingSnippet
        ) {
            try await io.saveAttachmentAsync(
                sourceFileURL: url,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                folderBookmarkBase64: folderBookmark,
                isFolderSync: folderBookmark != nil,
                onBookmarkRefreshed: refreshHandler
            )
        }
    }

    @discardableResult
    public func attachFromData(
        _ data: Data,
        suggestedName: String? = nil,
        preferredExtension: String,
        preferences: ScratchbufPreferences,
        insertViaPendingSnippet: Bool = false
    ) async -> String? {
        let io = documentIO
        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let refreshHandler = makeBookmarkRefreshHandler()
        return await performAttachmentSave(
            preferences: preferences,
            insertViaPendingSnippet: insertViaPendingSnippet
        ) {
            try await io.saveAttachmentDataAsync(
                data: data,
                suggestedName: suggestedName,
                preferredExtension: preferredExtension,
                folderBookmarkBase64: folderBookmark,
                isFolderSync: folderBookmark != nil,
                onBookmarkRefreshed: refreshHandler
            )
        }
    }

    private func performAttachmentSave(
        preferences: ScratchbufPreferences,
        insertViaPendingSnippet: Bool,
        saveOperation: () async throws -> SavedAttachmentResult
    ) async -> String? {
        do {
            let saved = try await saveOperation()
            if let fresh = saved.refreshedBookmark {
                persistRefreshedBookmarkIfNeeded(fresh)
            }
            let link = formattedAttachmentLink(
                filename: saved.filename,
                displayLabel: saved.displayLabel,
                formatMode: preferences.formatMode
            )
            if insertViaPendingSnippet {
                queuePendingInsertSnippet(link)
            }
            showToast("Attached \(saved.displayLabel)")
            return link
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    private enum AttachmentStageTarget {
        case preview
        case share
    }

    public func openAttachmentPreview(filename: String, preferences: ScratchbufPreferences? = nil) {
        stageAttachment(filename: filename, preferences: preferences, target: .preview)
    }

    public func prepareAttachmentShare(filename: String, preferences: ScratchbufPreferences? = nil) {
        stageAttachment(filename: filename, preferences: preferences, target: .share)
    }

    private func stageAttachment(
        filename: String,
        preferences: ScratchbufPreferences?,
        target: AttachmentStageTarget
    ) {
        guard ScratchbufDocumentIO.isValidAttachmentFilename(filename) else {
            showToast("Invalid attachment filename.", isError: true)
            return
        }
        let io = documentIO
        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let refreshHandler = makeBookmarkRefreshHandler()

        quickLookCleanupTask?.cancel()
        quickLookCleanupTask = nil
        attachmentTask?.cancel()
        activeAttachmentStageID &+= 1
        let stageID = activeAttachmentStageID
        isStagingAttachment = true
        attachmentTask = Task { @MainActor [weak self] in
            let downloadingMessage = "Downloading \(filename)…"
            let slowToastTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.showToast(downloadingMessage)
            }
            defer {
                slowToastTask.cancel()
                if let self, self.activeAttachmentStageID == stageID {
                    self.isStagingAttachment = false
                }
            }

            do {
                let stagedURL = try await io.stageAttachmentForPreviewAsync(
                    filename: filename,
                    folderBookmarkBase64: folderBookmark,
                    isFolderSync: folderBookmark != nil,
                    onBookmarkRefreshed: refreshHandler
                )
                slowToastTask.cancel()
                guard !Task.isCancelled, let self else { return }
                if self.toast?.text == downloadingMessage {
                    self.dismissToast()
                }
                switch target {
                case .preview:
                    self.previewAttachmentURL = stagedURL
                case .share:
                    self.shareAttachmentURL = stagedURL
                }
            } catch {
                slowToastTask.cancel()
                guard !Task.isCancelled, let self else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func dismissAttachmentPreview() {
        previewAttachmentURL = nil
        scheduleQuickLookStagingCacheCleanupIfIdle()
    }

    public func dismissAttachmentShare() {
        shareAttachmentURL = nil
        scheduleQuickLookStagingCacheCleanupIfIdle()
    }

    private func scheduleQuickLookStagingCacheCleanupIfIdle() {
        guard previewAttachmentURL == nil, shareAttachmentURL == nil, !isStagingAttachment else { return }
        quickLookCleanupTask?.cancel()
        quickLookCleanupTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled,
                  let self,
                  self.previewAttachmentURL == nil,
                  self.shareAttachmentURL == nil,
                  !self.isStagingAttachment else { return }
            await self.documentIO.clearQuickLookStagingCacheAsync()
        }
    }

    public func requestDeleteAttachment(filename: String) {
        guard ScratchbufDocumentIO.isValidAttachmentFilename(filename) else { return }
        pendingDeleteAttachmentFilename = filename
    }

    public func cancelDeleteAttachment() {
        pendingDeleteAttachmentFilename = nil
    }

    public func confirmDeleteAttachment(preferences: ScratchbufPreferences) {
        guard pendingDeleteAttachmentFilename != nil else { return }
        activeAttachmentStageID &+= 1
        isStagingAttachment = false
        attachmentTask?.cancel()
        attachmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.confirmDeleteAttachmentAsync(preferences: preferences)
        }
    }

    /// Archive-safe, disk-first attachment deletion:
    /// - If referenced by any archive snapshot, removes only the live buffer link and keeps the file on disk.
    /// - Otherwise deletes the disk file FIRST and mutates `bufferText` only on success.
    public func confirmDeleteAttachmentAsync(preferences: ScratchbufPreferences) async {
        guard let filename = pendingDeleteAttachmentFilename else { return }
        pendingDeleteAttachmentFilename = nil

        let referencedInArchives = archiveStore.snapshots.contains {
            $0.referencedAttachments.contains(filename)
        }

        if referencedInArchives {
            let updatedText = Self.removingAttachmentLinks(for: filename, from: bufferText)
            if updatedText != bufferText {
                _ = updateBufferText(updatedText, preferences: preferences)
                flushPersistence(preferences: preferences, reloadWidgets: false)
            }
            showToast("Removed link to \(filename) · kept on disk for Archives")
            return
        }

        let io = documentIO
        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let refreshHandler = makeBookmarkRefreshHandler()

        do {
            try await io.deleteAttachmentAsync(
                filename: filename,
                folderBookmarkBase64: folderBookmark,
                isFolderSync: folderBookmark != nil,
                onBookmarkRefreshed: refreshHandler
            )
            guard !Task.isCancelled else { return }

            let updatedText = Self.removingAttachmentLinks(for: filename, from: bufferText)
            if updatedText != bufferText {
                _ = updateBufferText(updatedText, preferences: preferences)
                flushPersistence(preferences: preferences, reloadWidgets: false)
            }
            orphanAttachments.removeAll { $0.filename == filename }
            showToast("Deleted \(filename)")
        } catch {
            guard !Task.isCancelled else { return }
            showToast(error.localizedDescription, isError: true)
        }
    }

    public func refreshOrphanAttachments(preferences: ScratchbufPreferences? = nil) {
        orphanScanTask?.cancel()
        orphanScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshOrphanAttachmentsAsync(preferences: preferences)
        }
    }

    public func refreshOrphanAttachmentsAsync(preferences: ScratchbufPreferences? = nil) async {
        let referenced = allReferencedAttachmentFilenames()
        let io = documentIO
        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let found = await io.scanOrphanAttachmentsAsync(
            referenced: referenced,
            folderBookmarkBase64: folderBookmark,
            isFolderSync: folderBookmark != nil,
            onBookmarkRefreshed: makeBookmarkRefreshHandler()
        )
        guard !Task.isCancelled else { return }
        orphanAttachments = found
    }

    public func cleanUnusedAttachments(preferences: ScratchbufPreferences? = nil) {
        orphanScanTask?.cancel()
        orphanScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.cleanUnusedAttachmentsAsync(preferences: preferences)
        }
    }

    @discardableResult
    public func cleanUnusedAttachmentsAsync(preferences: ScratchbufPreferences? = nil) async -> Int {
        let referenced = allReferencedAttachmentFilenames()
        let io = documentIO
        let folderBookmark = activeSyncFolderBookmark(preferences: preferences)
        let refreshHandler = makeBookmarkRefreshHandler()
        let freshOrphans = await io.scanOrphanAttachmentsAsync(
            referenced: referenced,
            folderBookmarkBase64: folderBookmark,
            isFolderSync: folderBookmark != nil,
            onBookmarkRefreshed: refreshHandler
        )
        guard !Task.isCancelled else { return 0 }
        guard !freshOrphans.isEmpty else {
            orphanAttachments = []
            return 0
        }
        let deleted = await io.deleteOrphanAttachmentsAsync(
            freshOrphans,
            folderBookmarkBase64: folderBookmark,
            isFolderSync: folderBookmark != nil,
            onBookmarkRefreshed: refreshHandler
        )
        guard !Task.isCancelled else { return deleted }
        orphanAttachments = []
        if deleted > 0 {
            showToast("Cleaned \(deleted) unused attachment\(deleted == 1 ? "" : "s")")
        }
        return deleted
    }

    // MARK: - Two-Way Files / iCloud Drive Sync (Serial Coalescing Loop + NSFilePresenter)

    public func beginLinkSyncFile(_ url: URL, preferences: ScratchbufPreferences) {
        let io = documentIO
        linkSetupTask?.cancel()
        linkSetupTask = Task { @MainActor [weak self] in
            do {
                let (bookmarkBase64, read) = try await io.makeBookmarkAndReadAsync(for: url)
                guard !Task.isCancelled, let self else { return }
                try await self.handleLinkProbeResult(
                    kind: .file,
                    url: url,
                    bookmarkBase64: bookmarkBase64,
                    displayFilename: read.filename,
                    folderBufferFilename: nil,
                    remoteText: read.text,
                    remoteModDate: read.modifiedAt,
                    preferences: preferences
                )
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func beginLinkSyncFolder(url: URL, preferences: ScratchbufPreferences) {
        let io = documentIO
        let preferredFormat = preferences.formatMode
        linkSetupTask?.cancel()
        linkSetupTask = Task { @MainActor [weak self] in
            do {
                let probe = try await io.makeFolderBookmarkAndProbeAsync(
                    folderURL: url,
                    preferredFormat: preferredFormat
                )
                guard !Task.isCancelled, let self else { return }
                try await self.handleLinkProbeResult(
                    kind: .folder,
                    url: url,
                    bookmarkBase64: probe.bookmarkBase64,
                    displayFilename: "\(probe.folderName)/\(probe.bufferFilename)",
                    folderBufferFilename: probe.bufferFilename,
                    remoteText: probe.existingText ?? "",
                    remoteModDate: probe.modifiedAt,
                    preferences: preferences
                )
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func handleLinkProbeResult(
        kind: ScratchbufSyncTargetKind,
        url: URL,
        bookmarkBase64: String,
        displayFilename: String,
        folderBufferFilename: String?,
        remoteText: String,
        remoteModDate: Date?,
        preferences: ScratchbufPreferences
    ) async throws {
        let localNonEmpty = !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let remoteNonEmpty = !remoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        pendingLinkBookmarkBase64 = bookmarkBase64
        pendingLinkRemoteModDate = remoteModDate
        pendingLinkTargetKind = kind
        pendingLinkFolderBufferFilename = folderBufferFilename

        if localNonEmpty && remoteNonEmpty && remoteText != bufferText {
            pendingLinkURL = url
            pendingLinkRemoteText = remoteText
            pendingLinkFilename = displayFilename
        } else {
            let choice: ScratchbufInitialSyncChoice = (remoteNonEmpty && !localNonEmpty)
                ? .loadLinkedFile
                : .keepLocalAndPush
            try await completeLinkSyncTargetAsync(
                kind: kind,
                url: url,
                folderBufferFilename: folderBufferFilename,
                remoteText: remoteText,
                choice: choice,
                preferences: preferences
            )
        }
    }

    public func completePendingLink(
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) {
        guard let url = pendingLinkURL, let remote = pendingLinkRemoteText else { return }
        if pendingLinkTargetKind == .folder {
            let filename = pendingLinkFolderBufferFilename
                ?? ScratchbufExportFormat.defaultFormat(for: preferences.formatMode).defaultFilename
            completeLinkSyncFolder(
                url: url,
                filename: filename,
                remoteText: remote,
                choice: choice,
                preferences: preferences
            )
        } else {
            completeLinkSyncFile(
                url: url,
                remoteText: remote,
                choice: choice,
                preferences: preferences
            )
        }
    }

    public func cancelPendingLink() {
        pendingLinkURL = nil
        pendingLinkRemoteText = nil
        pendingLinkFilename = nil
        pendingLinkBookmarkBase64 = nil
        pendingLinkRemoteModDate = nil
        pendingLinkTargetKind = .file
        pendingLinkFolderBufferFilename = nil
    }

    public func completeLinkSyncFile(
        url: URL,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) {
        linkSetupTask?.cancel()
        linkSetupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.completeLinkSyncFileAsync(
                    url: url,
                    remoteText: remoteText,
                    choice: choice,
                    preferences: preferences
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func completeLinkSyncFileAsync(
        url: URL,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) async throws {
        try await completeLinkSyncTargetAsync(
            kind: .file,
            url: url,
            folderBufferFilename: nil,
            remoteText: remoteText,
            choice: choice,
            preferences: preferences
        )
    }

    public func completeLinkSyncFolder(
        url: URL,
        filename: String,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) {
        linkSetupTask?.cancel()
        linkSetupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.completeLinkSyncFolderAsync(
                    url: url,
                    filename: filename,
                    remoteText: remoteText,
                    choice: choice,
                    preferences: preferences
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func completeLinkSyncFolderAsync(
        url: URL,
        filename: String,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) async throws {
        try await completeLinkSyncTargetAsync(
            kind: .folder,
            url: url,
            folderBufferFilename: filename,
            remoteText: remoteText,
            choice: choice,
            preferences: preferences
        )
    }

    private func completeLinkSyncTargetAsync(
        kind: ScratchbufSyncTargetKind,
        url: URL,
        folderBufferFilename: String?,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) async throws {
        let io = documentIO
        let cachedBookmark = pendingLinkBookmarkBase64
        let cachedRemoteMod = pendingLinkRemoteModDate
        cancelPendingLink()

        syncEpoch &+= 1
        syncNeedsPullOrSync = false
        syncNeedsFollowUpPush = false

        let bookmarkBase64: String
        if let cachedBookmark {
            bookmarkBase64 = cachedBookmark
        } else {
            bookmarkBase64 = try await io.makeBookmarkAsync(for: url)
        }
        guard !Task.isCancelled else { return }

        if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveArchiveSnapshot(content: bufferText, reason: .syncInitialLink, preferences: preferences)
        }

        let safeFolderFilename: String? = kind == .folder
            ? (folderBufferFilename.flatMap { ScratchbufDocumentIO.isValidAttachmentFilename($0) ? $0 : nil }
                ?? ScratchbufExportFormat.defaultFormat(for: preferences.formatMode).defaultFilename)
            : nil
        let targetFileURL = safeFolderFilename.map { url.appendingPathComponent($0) } ?? url
        let securityScopeURL: URL? = (kind == .folder) ? url : nil

        let finalText: String
        let remoteMod: Date?
        switch choice {
        case .keepLocalAndPush:
            finalText = bufferText
            remoteMod = try await io.writeExternalPlainTextAsync(finalText, to: targetFileURL, securityScopeURL: securityScopeURL)
            lastLocalPushCompletedAt = Date()
        case .loadLinkedFile:
            finalText = remoteText
            remoteMod = cachedRemoteMod
        case .mergeBoth:
            let sep = bufferText.hasSuffix("\n") ? "\n" : "\n\n"
            finalText = bufferText + sep + remoteText
            remoteMod = try await io.writeExternalPlainTextAsync(finalText, to: targetFileURL, securityScopeURL: securityScopeURL)
            lastLocalPushCompletedAt = Date()
        }
        guard !Task.isCancelled else { return }

        let nowDate = Date()
        let now = ScratchbufCodec.rfc3339UTC(nowDate)
        preferences.icloudSyncEnabled = true
        let sha = ScratchbufCodec.sha256Hex(finalText)

        syncState = ScratchbufSyncStateDocument()
        syncState.status = .active
        syncState.updatedAt = now
        syncState.bookmarkDataBase64 = bookmarkBase64
        syncState.linkedFilename = url.lastPathComponent
        syncState.targetKind = kind
        syncState.folderBufferFilename = safeFolderFilename
        syncState.lastSyncedSHA256 = sha
        syncState.lastSyncedAt = now
        syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(remoteMod ?? nowDate)
        syncState.lastErrorMessage = nil
        lastSyncedAt = nowDate
        persistSyncStateOffMainActor()

        replaceBufferFromExternalSource(
            finalText,
            caretLocation: nil,
            clearFolds: choice == .loadLinkedFile,
            modifiedAt: now,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: false,
            notifyPeerSync: true
        )
        updateLinkedFilePresenter(preferences: preferences)

        if kind == .folder {
            let migratedCount = await io.migrateLocalAttachmentsToFolderAsync(
                folderBookmarkBase64: bookmarkBase64,
                onBookmarkRefreshed: makeBookmarkRefreshHandler()
            )
            guard !Task.isCancelled else { return }
            if migratedCount > 0 {
                showToast("Linked \(url.lastPathComponent) · synced \(migratedCount) attachment\(migratedCount == 1 ? "" : "s")")
            } else {
                showToast("Linked folder \(url.lastPathComponent)")
            }
        } else {
            showToast("Linked \(url.lastPathComponent)")
        }
    }

    /// Triggers a two-way sync (allowing retries even when `status == .error`).
    public func syncWithLinkedFile(preferences: ScratchbufPreferences) {
        guard unlinkPreserveTask == nil,
              preferences.icloudSyncEnabled,
              syncState.status != .unlinked,
              syncState.bookmarkDataBase64 != nil else {
            return
        }
        updateLinkedFilePresenter(preferences: preferences)
        syncNeedsPullOrSync = true
        syncLoopPreferences = preferences
        ensureSyncLoopRunning()
    }

    private func pushToLinkedFileIfActive(preferences: ScratchbufPreferences) {
        guard unlinkPreserveTask == nil,
              preferences.icloudSyncEnabled,
              syncState.status == .active || syncState.status == .conflictResolved || syncState.status == .error,
              syncState.bookmarkDataBase64 != nil else {
            return
        }
        guard currentContentSHA256() != syncState.lastSyncedSHA256 else { return }
        syncNeedsFollowUpPush = true
        syncLoopPreferences = preferences
        ensureSyncLoopRunning()
    }

    /// Runs a single serialized sync/push loop; never cancels an in-flight write's `lastSyncedSHA256` commit.
    private func ensureSyncLoopRunning() {
        guard syncLoopTask == nil else { return }
        syncLoopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.syncLoopTask = nil }
            await self.drainSerialSyncLoop()
        }
    }

    private func drainSerialSyncLoop() async {
        #if canImport(UIKit)
        let bgToken = BackgroundTaskToken(name: "scratchbuf.linkedFileSync")
        defer { bgToken.end() }
        #endif
        while syncNeedsPullOrSync || syncNeedsFollowUpPush {
            guard let preferences = syncLoopPreferences,
                  preferences.icloudSyncEnabled,
                  let bookmark = syncState.bookmarkDataBase64,
                  syncState.status != .unlinked else {
                syncNeedsPullOrSync = false
                syncNeedsFollowUpPush = false
                break
            }
            let epoch = syncEpoch
            if syncNeedsPullOrSync {
                syncNeedsPullOrSync = false
                await performCoordinatedSyncStep(bookmark: bookmark, epoch: epoch, preferences: preferences)
            } else if syncNeedsFollowUpPush {
                syncNeedsFollowUpPush = false
                guard syncState.status != .bookmarkStale else { break }
                await performCoordinatedPushStep(bookmark: bookmark, epoch: epoch, preferences: preferences)
            }
        }
    }

    private func performCoordinatedSyncStep(
        bookmark: String,
        epoch: UInt64,
        preferences: ScratchbufPreferences
    ) async {
        let io = documentIO
        let baseSHA = syncState.lastSyncedSHA256
        let targetKind = syncState.effectiveTargetKind
        let folderBufferFilename = syncState.folderBufferFilename
        let startRevision = bufferRevision

        do {
            let outcome = try await io.resolveBookmarkAndReadAsync(
                base64: bookmark,
                targetKind: targetKind,
                folderBufferFilename: folderBufferFilename
            )
            guard epoch == syncEpoch, preferences.icloudSyncEnabled else { return }

            let nowDate = Date()
            let now = ScratchbufCodec.rfc3339UTC(nowDate)
            if let refreshed = outcome.resolved.refreshedBookmark {
                syncState.bookmarkDataBase64 = refreshed
            }

            let scopeURL = outcome.resolved.url
            let targetFileURL: URL = targetKind == .folder
                ? scopeURL.appendingPathComponent(outcome.read.filename)
                : scopeURL

            let currentLocal = bufferText
            let localSHA = currentContentSHA256()
            let remoteSHA = ScratchbufCodec.sha256Hex(outcome.read.text)

            if localSHA == remoteSHA {
                commitSyncSuccess(
                    syncedSHA: localSHA,
                    remoteModDate: outcome.read.modifiedAt,
                    nowDate: nowDate,
                    nowISO: now,
                    status: .active,
                    preferences: preferences
                )
                return
            }

            let localChanged = (localSHA != baseSHA)
            let remoteChanged = (remoteSHA != baseSHA)

            if localChanged && !remoteChanged {
                let writtenMod = try await io.writeExternalPlainTextAsync(
                    currentLocal,
                    to: targetFileURL,
                    securityScopeURL: scopeURL
                )
                lastLocalPushCompletedAt = Date()
                guard epoch == syncEpoch else { return }
                commitSyncSuccess(
                    syncedSHA: localSHA,
                    remoteModDate: writtenMod,
                    nowDate: Date(),
                    nowISO: ScratchbufCodec.rfc3339UTC(),
                    status: .active,
                    preferences: preferences
                )
                if bufferRevision != startRevision {
                    syncNeedsFollowUpPush = true
                }
            } else if remoteChanged && !localChanged && bufferRevision == startRevision {
                replaceBufferFromExternalSource(
                    outcome.read.text,
                    caretLocation: nil,
                    clearFolds: true,
                    modifiedAt: outcome.read.modifiedAt.map { ScratchbufCodec.rfc3339UTC($0) } ?? now,
                    preferences: preferences,
                    reloadWidgets: true,
                    pushLinkedFile: false,
                    notifyPeerSync: true
                )
                commitSyncSuccess(
                    syncedSHA: remoteSHA,
                    remoteModDate: outcome.read.modifiedAt,
                    nowDate: nowDate,
                    nowISO: now,
                    status: .active,
                    preferences: preferences
                )
            } else {
                try await resolveSyncConflict(
                    startRevision: startRevision,
                    remoteText: outcome.read.text,
                    remoteSHA: remoteSHA,
                    remoteFilename: outcome.read.filename,
                    remoteModifiedAt: outcome.read.modifiedAt,
                    remoteURL: targetFileURL,
                    securityScopeURL: scopeURL,
                    epoch: epoch,
                    preferences: preferences
                )
            }
        } catch {
            guard epoch == syncEpoch else { return }
            recordSyncError(error)
        }
    }

    private func performCoordinatedPushStep(
        bookmark: String,
        epoch: UInt64,
        preferences: ScratchbufPreferences
    ) async {
        let textToPush = bufferText
        let localSHA = currentContentSHA256()
        let baseSHA = syncState.lastSyncedSHA256
        guard localSHA != baseSHA else { return }

        let startRevision = bufferRevision
        let io = documentIO
        let targetKind = syncState.effectiveTargetKind
        let folderBufferFilename = syncState.folderBufferFilename

        do {
            let outcome = try await io.pushIfRemoteUnchangedAsync(
                text: textToPush,
                localSHA256: localSHA,
                expectedBaseSHA256: baseSHA,
                bookmarkBase64: bookmark,
                targetKind: targetKind,
                folderBufferFilename: folderBufferFilename
            )
            guard epoch == syncEpoch, preferences.icloudSyncEnabled else { return }

            switch outcome {
            case .written(let refreshed, let remoteMod):
                lastLocalPushCompletedAt = Date()
                if let fresh = refreshed {
                    syncState.bookmarkDataBase64 = fresh
                }
                let nowDate = Date()
                commitSyncSuccess(
                    syncedSHA: localSHA,
                    remoteModDate: remoteMod ?? nowDate,
                    nowDate: nowDate,
                    nowISO: ScratchbufCodec.rfc3339UTC(nowDate),
                    status: .active,
                    preferences: preferences
                )
                // If user typed while push was in-flight, push again cleanly using the freshly committed base SHA!
                if bufferRevision != startRevision {
                    syncNeedsFollowUpPush = true
                }

            case .remoteChanged(let refreshed, let remoteURL, let securityScopeURL, let remoteText, let filename, let remoteMod):
                if let fresh = refreshed {
                    syncState.bookmarkDataBase64 = fresh
                }
                let remoteSHA = ScratchbufCodec.sha256Hex(remoteText)
                try await resolveSyncConflict(
                    startRevision: startRevision,
                    remoteText: remoteText,
                    remoteSHA: remoteSHA,
                    remoteFilename: filename,
                    remoteModifiedAt: remoteMod,
                    remoteURL: remoteURL,
                    securityScopeURL: securityScopeURL,
                    epoch: epoch,
                    preferences: preferences
                )
            }
        } catch {
            guard epoch == syncEpoch else { return }
            recordSyncError(error)
        }
    }

    private func resolveSyncConflict(
        startRevision: Int64,
        remoteText: String,
        remoteSHA: String,
        remoteFilename: String,
        remoteModifiedAt: Date?,
        remoteURL: URL,
        securityScopeURL: URL,
        epoch: UInt64,
        preferences: ScratchbufPreferences
    ) async throws {
        // Re-read LIVE local text, revision, and modification timestamp — NEVER clobber active typing during await!
        let liveLocalText = bufferText
        let liveLocalSHA = currentContentSHA256()
        let liveLocalDate = lastBufferModifiedAt.flatMap { ScratchbufCodec.parseRFC3339($0) } ?? Date.distantPast
        let remoteDate = remoteModifiedAt ?? Date.distantPast
        let typedDuringAwait = (bufferRevision != startRevision)
        let nowDate = Date()
        let now = ScratchbufCodec.rfc3339UTC(nowDate)

        if remoteDate > liveLocalDate && !typedDuringAwait {
            _ = saveArchiveSnapshot(content: liveLocalText, reason: .syncConflictLocal, preferences: preferences)
            replaceBufferFromExternalSource(
                remoteText,
                caretLocation: nil,
                clearFolds: true,
                modifiedAt: remoteModifiedAt.map { ScratchbufCodec.rfc3339UTC($0) } ?? now,
                preferences: preferences,
                reloadWidgets: true,
                pushLinkedFile: false,
                notifyPeerSync: true
            )
            commitSyncSuccess(
                syncedSHA: remoteSHA,
                remoteModDate: remoteModifiedAt,
                nowDate: nowDate,
                nowISO: now,
                status: .conflictResolved,
                preferences: preferences
            )
        } else {
            _ = saveArchiveSnapshot(content: remoteText, reason: .syncConflictRemote, preferences: preferences)
            let writtenMod = try await documentIO.writeExternalPlainTextAsync(
                liveLocalText,
                to: remoteURL,
                securityScopeURL: securityScopeURL
            )
            lastLocalPushCompletedAt = Date()
            guard epoch == syncEpoch else { return }
            commitSyncSuccess(
                syncedSHA: liveLocalSHA,
                remoteModDate: writtenMod,
                nowDate: Date(),
                nowISO: ScratchbufCodec.rfc3339UTC(),
                status: .conflictResolved,
                preferences: preferences
            )
            if bufferRevision != startRevision && currentContentSHA256() != liveLocalSHA {
                syncNeedsFollowUpPush = true
            }
        }
        showToast("Synced \(remoteFilename) · earlier copy saved in Archives")
    }

    private func commitSyncSuccess(
        syncedSHA: String,
        remoteModDate: Date?,
        nowDate: Date,
        nowISO: String,
        status: SyncStatus,
        preferences: ScratchbufPreferences
    ) {
        let previousStatus = syncState.status
        syncState.status = status
        syncState.lastSyncedSHA256 = syncedSHA
        syncState.lastSyncedAt = nowISO
        syncState.updatedAt = nowISO
        if let mod = remoteModDate {
            syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
        }
        syncState.lastErrorMessage = nil
        lastSyncedAt = nowDate
        persistSyncStateOffMainActor()
        if (status == .active || status == .conflictResolved)
            && ((previousStatus != .active && previousStatus != .conflictResolved)
                || (linkedFilePresenter == nil && presenterSetupTask == nil)) {
            updateLinkedFilePresenter(preferences: preferences)
        }
    }

    private func recordSyncError(_ error: Error) {
        let now = ScratchbufCodec.rfc3339UTC()
        if let ioError = error as? ScratchbufIOError,
           ioError == .bookmarkUnresolvable || ioError == .folderNotAccessible {
            syncState.status = .bookmarkStale
        } else {
            syncState.status = .error
        }
        syncState.lastErrorMessage = error.localizedDescription
        syncState.updatedAt = now
        persistSyncStateOffMainActor()
        showToast("Sync paused: \(error.localizedDescription)", isError: true)
    }

    // MARK: - Live NSFilePresenter Wiring (F6.1)

    internal var isLinkedFilePresenterRegisteredOrStarting: Bool {
        linkedFilePresenter != nil || presenterSetupTask != nil
    }

    public func updateLinkedFilePresenter(preferences: ScratchbufPreferences) {
        presenterPreferences = preferences
        guard preferences.icloudSyncEnabled,
              syncState.status == .active || syncState.status == .conflictResolved,
              let bookmark = syncState.bookmarkDataBase64 else {
            stopLinkedFilePresenter()
            return
        }

        let targetKind = syncState.effectiveTargetKind
        let folderFilename = syncState.folderBufferFilename ?? ""
        let key = "\(targetKind.rawValue)|\(folderFilename)|\(bookmark)"
        if presenterKey == key, (linkedFilePresenter != nil || presenterSetupTask != nil) {
            return
        }

        stopLinkedFilePresenter()
        presenterKey = key
        let io = documentIO

        presenterSetupTask = Task { @MainActor [weak self] in
            defer {
                if self?.presenterKey == key {
                    self?.presenterSetupTask = nil
                }
            }
            guard let resolved = try? await io.resolveBookmarkAsync(base64: bookmark) else { return }
            guard !Task.isCancelled, let self, self.presenterKey == key else { return }

            if let fresh = resolved.refreshedBookmark {
                self.persistRefreshedBookmarkIfNeeded(fresh)
            }

            let scopeURL = resolved.url
            let targetURL: URL = targetKind == .folder
                ? scopeURL.appendingPathComponent(
                    ScratchbufDocumentIO.isValidAttachmentFilename(folderFilename) ? folderFilename : "scratch.md"
                )
                : scopeURL

            let presenter = ScratchbufLinkedFilePresenter(
                presentedItemURL: targetURL,
                securityScopeURL: scopeURL
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.schedulePresenterExternalPull()
                }
            }
            presenter.start()
            self.linkedFilePresenter = presenter
        }
    }

    public func stopLinkedFilePresenter() {
        presenterSetupTask?.cancel()
        presenterSetupTask = nil
        presenterDebounceTask?.cancel()
        presenterDebounceTask = nil
        linkedFilePresenter?.stop()
        linkedFilePresenter = nil
        presenterKey = nil
    }

    private func schedulePresenterExternalPull() {
        presenterDebounceTask?.cancel()
        presenterDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.handleExternalLinkedFileChange()
        }
    }

    private func handleExternalLinkedFileChange() {
        guard let prefs = presenterPreferences, prefs.icloudSyncEnabled else { return }
        // Ignore our own recent push echo or any active sync loop.
        guard syncLoopTask == nil else { return }
        guard Date().timeIntervalSince(lastLocalPushCompletedAt) > 1.5 else { return }
        // Auto-pull immediately only when the local buffer has no unsaved edits.
        guard currentContentSHA256() == syncState.lastSyncedSHA256 else { return }
        syncWithLinkedFile(preferences: prefs)
    }

    // MARK: - Unlink Sync File / Folder (Preserve Attachments Before Clearing State)

    public func unlinkSyncFile(preferences: ScratchbufPreferences? = nil) {
        linkSetupTask?.cancel()
        stopLinkedFilePresenter()
        syncEpoch &+= 1
        syncNeedsPullOrSync = false
        syncNeedsFollowUpPush = false

        let wasFolderSync = syncState.isFolderSync
        let oldBookmark = syncState.bookmarkDataBase64
        let referenced = wasFolderSync ? allReferencedAttachmentFilenames() : []

        if wasFolderSync, let bookmark = oldBookmark, !referenced.isEmpty {
            #if canImport(UIKit)
            let bgToken = BackgroundTaskToken(name: "scratchbuf.unlinkPreserveAttachments")
            #endif
            let unlinkEpoch = syncEpoch
            unlinkPreserveTask?.cancel()
            unlinkPreserveTask = Task { @MainActor [weak self] in
                defer {
                    if self?.syncEpoch == unlinkEpoch {
                        self?.unlinkPreserveTask = nil
                    }
                    #if canImport(UIKit)
                    bgToken.end()
                    #endif
                }
                guard let self else { return }
                await self.preserveAttachmentsAndFinishUnlink(
                    referenced: referenced,
                    bookmark: bookmark,
                    preferences: preferences
                )
            }
            return
        }

        finalizeUnlinkState(wasFolderSync: wasFolderSync, preferences: preferences)
    }

    public func unlinkSyncFileAsync(preferences: ScratchbufPreferences? = nil) async {
        unlinkSyncFile(preferences: preferences)
        await unlinkPreserveTask?.value
    }

    private func preserveAttachmentsAndFinishUnlink(
        referenced: Set<String>,
        bookmark: String,
        preferences: ScratchbufPreferences?
    ) async {
        let result = await documentIO.preserveFolderAttachmentsLocallyDetailedAsync(
            filenames: referenced,
            folderBookmarkBase64: bookmark,
            onBookmarkRefreshed: nil
        )
        guard !Task.isCancelled else { return }

        if result.failedCount > 0 && !result.bookmarkUnresolvable {
            if let preferences {
                updateLinkedFilePresenter(preferences: preferences)
            }
            showToast(
                "Could not copy \(result.failedCount) attachment\(result.failedCount == 1 ? "" : "s") locally — sync kept linked so files stay accessible.",
                isError: true
            )
            return
        }

        finalizeUnlinkState(wasFolderSync: true, preferences: preferences)
        if result.bookmarkUnresolvable {
            showToast("Folder sync unlinked (sync folder was unreachable for attachment copy).", isError: true)
        }
    }

    private func finalizeUnlinkState(wasFolderSync: Bool, preferences: ScratchbufPreferences?) {
        preferences?.icloudSyncEnabled = false
        syncState = ScratchbufSyncStateDocument()
        lastSyncedAt = nil
        persistSyncStateOffMainActor()
        showToast(wasFolderSync ? "Folder sync unlinked" : "File sync unlinked")
    }

    // MARK: - Deep Link Handling (`scratchbuf://open`, `append`, `bottom`, `find`)

    public func handleDeepLink(_ url: URL, preferences: ScratchbufPreferences) {
        if url.isFileURL {
            beginImport(from: url, preferences: preferences)
            return
        }
        guard url.scheme?.lowercased() == ScratchbufBranding.urlScheme else { return }
        let host = url.host?.lowercased() ?? ""
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        switch host {
        case "bottom":
            requestJumpToBottom()
            return
        case "find":
            requestFind()
            return
        case "capture":
            triggerQuickCapture()
            return
        case "append":
            if let raw = components?.queryItems?.first(where: { $0.name == "text" })?.value {
                let normalized = raw
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                var capped = ScratchbufCodec.truncateUTF8(normalized, maxBytes: Self.maxDeepLinkAppendBytes)
                guard !capped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                if preferences.cleanTrackingLinksEnabled {
                    capped = ScratchbufURLCleaner.cleanTrackingLinks(in: capped).cleaned
                }
                let updated = ScratchbufBufferTools.insertCapturedText(
                    capped,
                    into: bufferText,
                    prepend: preferences.prependCapturesEnabled,
                    dailyDivider: preferences.dailyDateDividerEnabled,
                    formatMode: preferences.formatMode
                )
                guard updateBufferText(updated, preferences: preferences) else { return }
                let targetOffset = preferences.prependCapturesEnabled ? 0 : (bufferText as NSString).length
                jumpCaret(to: targetOffset, scroll: true)
                flushPersistence(preferences: preferences, reloadWidgets: true)
                showToast(preferences.prependCapturesEnabled ? "Prepended to *scratch*" : "Appended to *scratch*")
            }
            return
        default:
            break
        }

        #if DEBUG
        if host == "load" {
            let items = components?.queryItems ?? []
            if let themeRaw = items.first(where: { $0.name == "theme" })?.value {
                preferences.themeID = ScratchbufThemeID.fromPersistedRawValue(themeRaw)
            }
            if let fmtRaw = items.first(where: { $0.name == "format" })?.value,
               let fmt = ScratchbufFormatMode(rawValue: fmtRaw) {
                preferences.formatMode = fmt
            } else if let orgRaw = items.first(where: { $0.name == "org" })?.value {
                preferences.formatMode = (orgRaw == "1" || orgRaw.lowercased() == "true") ? .orgMode : .markdown
            }
            if let b64 = items.first(where: { $0.name == "b64" })?.value,
               let decoded = Self.decodeBase64URL(b64) {
                if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    _ = saveArchiveSnapshot(content: bufferText, reason: .importReplace, preferences: preferences)
                }
                clearFoldedHeadings()
                guard updateBufferText(decoded, preferences: preferences) else { return }
                if let foldLineStr = items.first(where: { $0.name == "fold" })?.value,
                   let foldLine = Int(foldLineStr),
                   let heading = analysis.headings.first(where: { $0.line == foldLine && $0.subtreeUtf16Len > 0 }) {
                    setFoldVisibility(.folded, for: heading, preferences: preferences)
                }
                jumpCaret(to: (bufferText as NSString).length, scroll: true)
                flushPersistence(preferences: preferences, reloadWidgets: true)
            }
        }
        #endif
    }

    #if DEBUG
    private static func decodeBase64URL(_ value: String) -> String? {
        var b64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    #endif

    // MARK: - Internal Helpers

    private func currentContentSHA256() -> String {
        if cachedContentSHARevision == bufferRevision {
            return cachedContentSHA256
        }
        let sha = ScratchbufCodec.sha256Hex(bufferText)
        cachedContentSHARevision = bufferRevision
        cachedContentSHA256 = sha
        return sha
    }

    public func jumpCaret(to utf16Location: Int, scroll: Bool) {
        let clamped = min(max(0, utf16Location), (bufferText as NSString).length)
        liveCursorUTF16 = clamped
        liveCursorUtf16Length = 0
        requestedCursorLocation = clamped
        shouldScrollToRequestedCursor = scroll
    }

    /// Applies a merged buffer received via Peer Sync without re-triggering the outbound Peer Sync loop.
    public func applyPeerSyncedBufferText(_ newText: String, preferences: ScratchbufPreferences) {
        guard newText.utf8.count <= ScratchbufBranding.maxBufferBytes,
              newText != bufferText else {
            return
        }
        replaceBufferFromExternalSource(
            newText,
            caretLocation: nil,
            clearFolds: false,
            preferences: preferences,
            reloadWidgets: true,
            pushLinkedFile: true,
            notifyPeerSync: false
        )
    }

    private func replaceBufferFromExternalSource(
        _ newText: String,
        caretLocation: Int?,
        clearFolds: Bool,
        modifiedAt: String? = nil,
        preferences: ScratchbufPreferences,
        reloadWidgets: Bool,
        pushLinkedFile: Bool,
        notifyPeerSync: Bool
    ) {
        if clearFolds {
            clearFoldedHeadings()
        }
        bufferText = newText
        bufferRevision += 1
        lastBufferModifiedAt = modifiedAt ?? ScratchbufCodec.rfc3339UTC()
        if let caret = caretLocation {
            jumpCaret(to: caret, scroll: true)
        } else {
            let maxLen = (bufferText as NSString).length
            liveCursorUTF16 = min(liveCursorUTF16, maxLen)
            liveCursorUtf16Length = 0
        }
        reanalyze(preferences: preferences)
        enqueueBackgroundLocalPersist(
            preferences: preferences,
            reloadWidgets: reloadWidgets,
            pushRemote: pushLinkedFile,
            immediateSpotlight: false
        )
        if notifyPeerSync {
            onLocalBufferEdit?(newText)
        }
    }

    private func makeBookmarkRefreshHandler() -> @Sendable (String) -> Void {
        { [weak self] refreshed in
            Task { @MainActor [weak self] in
                self?.persistRefreshedBookmarkIfNeeded(refreshed)
            }
        }
    }

    private func persistRefreshedBookmarkIfNeeded(_ refreshed: String) {
        guard syncState.status != .unlinked, syncState.bookmarkDataBase64 != refreshed else { return }
        syncState.bookmarkDataBase64 = refreshed
        syncState.updatedAt = ScratchbufCodec.rfc3339UTC()
        persistSyncStateOffMainActor()
    }

    // MARK: - Toast Helper

    public func showToast(_ text: String, isError: Bool = false, canUndo: Bool = false) {
        toastTask?.cancel()
        toast = ScratchbufToastMessage(text: text, isError: isError, canUndo: canUndo)
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: text)
        let voActive = UIAccessibility.isVoiceOverRunning
        #else
        let voActive = false
        #endif
        let isVoiceOverError = isError && !canUndo && voActive
        let delay: Duration = isVoiceOverError
            ? .seconds(9)
            : (canUndo ? (voActive ? .seconds(10) : .seconds(6)) : .seconds(3.5))
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    public func dismissToast() {
        toastTask?.cancel()
        toast = nil
    }
}
