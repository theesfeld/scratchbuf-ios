// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Observation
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

/// Single-source-of-truth `@Observable` store for the immortal `*scratch*` buffer.
@Observable
@MainActor
public final class ScratchbufStore {
    public var bufferText: String
    public var analysis: ScratchbufAnalysisDTO = .empty
    public var archiveStore: ScratchbufArchiveStoreDocument
    public var foldState: ScratchbufFoldStateDocument
    public var syncState: ScratchbufSyncStateDocument
    public var toast: ScratchbufToastMessage?

    /// Triggers for editor-level actions (native Find navigator & Jump to Bottom).
    public var findTriggerID: Int = 0
    public var jumpToBottomTriggerID: Int = 0

    /// Pending initial link dialog when both local `*scratch*` and chosen file are non-empty.
    public var pendingLinkURL: URL?
    public var pendingLinkRemoteText: String?
    public var pendingLinkFilename: String?
    public var pendingLinkBookmarkBase64: String?
    public var pendingLinkRemoteModDate: Date?

    /// Pending import dialog when local `*scratch*` is non-empty.
    public var pendingImportText: String?
    public var pendingImportFilename: String?

    /// Non-observed live cursor & scroll state so 120Hz scrolling never invalidates SwiftUI.
    @ObservationIgnored public var liveCursorUTF16: Int = 0
    @ObservationIgnored public var liveCursorUtf16Length: Int = 0
    @ObservationIgnored public var liveScrollOffsetY: Double = 0

    /// Compatibility aliases for existing editor call sites (non-observed).
    public var liveCursorUtf16Location: Int {
        get { liveCursorUTF16 }
        set { liveCursorUTF16 = newValue }
    }

    public var liveScrollContentOffsetY: Double {
        get { liveScrollOffsetY }
        set { liveScrollOffsetY = newValue }
    }

    /// Explicit caret jump & scroll request (Undo Clear, Restore Archive, Paste & Append, Share/Siri drain, Jump to Bottom).
    @ObservationIgnored public var requestedCursorLocation: Int?
    @ObservationIgnored public var shouldScrollToRequestedCursor: Bool = false

    public let bridge: ScratchbufBridge
    public let documentIO: ScratchbufDocumentIO

    public private(set) var bufferRevision: Int64 = 1
    @ObservationIgnored private var lastReconciledRevision: Int64 = -1
    @ObservationIgnored private var lastBufferModifiedAt: String?
    @ObservationIgnored private var lastDrainedAppendIDs: [String] = []
    @ObservationIgnored private var undoClearBufferBackup: String?
    @ObservationIgnored private var undoClearCursorBackup: Int = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var pushTask: Task<Void, Never>?

    public init(
        bridge: ScratchbufBridge = ScratchbufBridge(),
        documentIO: ScratchbufDocumentIO = ScratchbufDocumentIO()
    ) {
        self.bridge = bridge
        self.documentIO = documentIO
        let loadedText = documentIO.loadBuffer()
        self.bufferText = loadedText
        self.lastBufferModifiedAt = documentIO.loadBufferModificationDate().map { ScratchbufCodec.rfc3339UTC($0) }
        self.archiveStore = documentIO.loadArchives()
        let loadedFold = documentIO.loadFoldState()
        self.foldState = loadedFold
        self.liveCursorUTF16 = loadedFold.cursorUtf16Location
        self.liveCursorUtf16Length = loadedFold.cursorUtf16Length
        self.liveScrollOffsetY = loadedFold.scrollContentOffsetY
        self.syncState = documentIO.loadSyncState()
        if let snap = ScratchbufKeychainStore.loadSnapshot() {
            self.lastDrainedAppendIDs = snap.lastDrainedAppendIDs
        }
    }

    // MARK: - Navigation & Export Helpers

    public func requestFind() {
        findTriggerID &+= 1
    }

    public func requestJumpToBottom() {
        let endCaret = (bufferText as NSString).length
        liveCursorUTF16 = endCaret
        liveCursorUtf16Length = 0
        requestedCursorLocation = endCaret
        shouldScrollToRequestedCursor = true
        jumpToBottomTriggerID &+= 1
    }

    public func exportDefaultFormat(for preferences: ScratchbufPreferences) -> ScratchbufExportFormat {
        ScratchbufExportFormat.defaultFormat(for: preferences.formatMode)
    }

    public func exportDefaultFileExtension(for preferences: ScratchbufPreferences) -> String {
        exportDefaultFormat(for: preferences).fileExtension
    }

    // MARK: - Analysis & Persistence

    public func reanalyze(preferences: ScratchbufPreferences) {
        let opts = ScratchbufAnalyzeOptionsDTO(
            markdownEnabled: preferences.markdownEnabled,
            orgModeEnabled: preferences.orgModeEnabled,
            ghostMathEnabled: preferences.ghostMathEnabled
        )
        analysis = bridge.analyze(text: bufferText, options: opts)
        reconcileFoldStateIfNeeded()
    }

    public func updateBufferText(_ newText: String, preferences: ScratchbufPreferences) {
        guard newText != bufferText else { return }
        if newText.utf8.count > ScratchbufBranding.maxBufferBytes {
            showToast("Buffer reached the 1 MB limit.", isError: true)
            return
        }
        bufferText = newText
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        scheduleDebouncedSave(preferences: preferences)
    }

    public func flushPersistence(preferences: ScratchbufPreferences, reloadWidgets: Bool = false) {
        saveTask?.cancel()
        do {
            try documentIO.saveBuffer(bufferText)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
        persistFoldState(preferences: preferences)
        publishKeychainSnapshot(preferences: preferences, reloadWidgets: reloadWidgets)
        pushToLinkedFileIfActive(preferences: preferences)
    }

    private func scheduleDebouncedSave(preferences: ScratchbufPreferences) {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.flushPersistence(preferences: preferences, reloadWidgets: false)
        }
    }

    // MARK: - Inline '=' Ghost Commit

    /// Commit a ghost answer cleanly into `bufferText`, replacing any stray trailing spaces after `=`.
    /// Returns the new UTF-16 caret location right after the stamped answer (plus newline if `appendNewline`).
    @discardableResult
    public func commitGhost(
        _ ghost: ScratchbufMathGhostDTO,
        appendNewline: Bool,
        preferences: ScratchbufPreferences
    ) -> Int? {
        let ns = bufferText as NSString
        guard ghost.utf16Offset >= 0,
              ghost.utf16Offset + ghost.utf16ReplaceLen <= ns.length else {
            return nil
        }
        let stamped = " \(ghost.formattedResult)\(appendNewline ? "\n" : "")"
        let range = NSRange(location: ghost.utf16Offset, length: ghost.utf16ReplaceLen)
        let updated = ns.replacingCharacters(in: range, with: stamped)
        updateBufferText(updated, preferences: preferences)
        return ghost.utf16Offset + (stamped as NSString).length
    }

    // MARK: - Checkbox & Org TODO Toggle

    @discardableResult
    public func toggleCheckbox(_ token: ScratchbufCheckboxDTO, preferences: ScratchbufPreferences) -> Bool {
        let ns = bufferText as NSString
        guard token.utf16Start >= 0, token.utf16Start + token.utf16Len <= ns.length else { return false }
        let range = NSRange(location: token.utf16Start, length: token.utf16Len)
        let current = ns.substring(with: range)
        let replacement: String
        if token.source == .orgTodo {
            replacement = current == "DONE" ? ("TO" + "DO") : "DONE"
        } else {
            replacement = token.checked ? "[ ]" : "[x]"
        }
        let updated = ns.replacingCharacters(in: range, with: replacement)
        updateBufferText(updated, preferences: preferences)
        return true
    }

    // MARK: - Org-Mode Fold State Management

    public func foldVisibility(for heading: ScratchbufOrgHeadingDTO) -> OrgFoldVisibility {
        if let entry = foldState.foldedHeadings.first(where: {
            $0.lineIndex == heading.line && $0.headingFingerprint == heading.headingFingerprint
        }) {
            return entry.foldVisibility
        }
        return .expanded
    }

    public func cycleOrgFold(for heading: ScratchbufOrgHeadingDTO, preferences: ScratchbufPreferences) {
        guard preferences.orgModeEnabled, heading.subtreeUtf16Len > 0 else { return }
        let current = foldVisibility(for: heading)
        let next: OrgFoldVisibility
        switch current {
        case .expanded:
            next = .folded
        case .folded:
            next = heading.childCount > 0 ? .children : .expanded
        case .children:
            next = .expanded
        }
        setFoldVisibility(next, for: heading, preferences: preferences)
    }

    public func setFoldVisibility(
        _ visibility: OrgFoldVisibility,
        for heading: ScratchbufOrgHeadingDTO,
        preferences: ScratchbufPreferences
    ) {
        foldState.foldedHeadings.removeAll {
            $0.lineIndex == heading.line && $0.headingFingerprint == heading.headingFingerprint
        }
        if visibility != .expanded {
            foldState.foldedHeadings.append(
                FoldedHeadingEntry(
                    lineIndex: heading.line,
                    headingLevel: heading.level,
                    headingFingerprint: heading.headingFingerprint,
                    foldVisibility: visibility,
                    updatedAt: ScratchbufCodec.rfc3339UTC()
                )
            )
        }
        persistFoldState(preferences: preferences)
    }

    /// Emacs Shift-TAB: Collapse All ↔ Expand All (folds top-most heading level present).
    public func toggleCollapseExpandAll(preferences: ScratchbufPreferences) {
        guard preferences.orgModeEnabled, !analysis.orgHeadings.isEmpty else { return }
        let foldable = analysis.orgHeadings.filter { $0.subtreeUtf16Len > 0 }
        guard !foldable.isEmpty else { return }
        let minLevel = foldable.map(\.level).min() ?? 1
        let anyExpanded = foldable.contains { foldVisibility(for: $0) == .expanded }
        foldState.foldedHeadings.removeAll()
        if anyExpanded {
            let now = ScratchbufCodec.rfc3339UTC()
            for heading in foldable where heading.level == minLevel {
                foldState.foldedHeadings.append(
                    FoldedHeadingEntry(
                        lineIndex: heading.line,
                        headingLevel: heading.level,
                        headingFingerprint: heading.headingFingerprint,
                        foldVisibility: .folded,
                        updatedAt: now
                    )
                )
            }
        }
        persistFoldState(preferences: preferences)
    }

    /// Compute the sorted set of hidden 0-based line indices when Org-Mode is enabled.
    public func hiddenOrgLines(preferences: ScratchbufPreferences) -> Set<Int> {
        guard preferences.orgModeEnabled else { return [] }
        var hidden = Set<Int>()
        for heading in analysis.orgHeadings {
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

    /// Rebinds folded headings by fingerprint/level without hashing the full buffer on every keystroke.
    private func reconcileFoldStateIfNeeded() {
        guard !foldState.foldedHeadings.isEmpty, lastReconciledRevision != bufferRevision else { return }
        lastReconciledRevision = bufferRevision
        let now = ScratchbufCodec.rfc3339UTC()
        var rebound: [FoldedHeadingEntry] = []
        var claimedLines = Set<Int>()
        for entry in foldState.foldedHeadings {
            if let match = analysis.orgHeadings.first(where: {
                !claimedLines.contains($0.line)
                    && $0.headingFingerprint == entry.headingFingerprint
                    && $0.level == entry.headingLevel
            }) {
                claimedLines.insert(match.line)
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
        foldState.foldedHeadings = rebound
    }

    public func updateLiveCursorAndScroll(location: Int, length: Int, scrollY: Double) {
        let maxLen = (bufferText as NSString).length
        liveCursorUTF16 = min(max(0, location), maxLen)
        liveCursorUtf16Length = min(max(0, length), maxLen - liveCursorUTF16)
        liveScrollOffsetY = scrollY.isFinite ? max(0, scrollY) : 0
    }

    public func commitLiveScrollAndCursorToFoldState() {
        let maxLen = (bufferText as NSString).length
        foldState.cursorUtf16Location = min(max(0, liveCursorUTF16), maxLen)
        foldState.cursorUtf16Length = min(max(0, liveCursorUtf16Length), maxLen - foldState.cursorUtf16Location)
        foldState.scrollContentOffsetY = liveScrollOffsetY.isFinite ? max(0, liveScrollOffsetY) : 0
    }

    private func persistFoldState(preferences: ScratchbufPreferences) {
        commitLiveScrollAndCursorToFoldState()
        foldState.updatedAt = ScratchbufCodec.rfc3339UTC()
        foldState.bufferSHA256 = ScratchbufCodec.sha256Hex(bufferText)
        foldState.bufferByteCount = bufferText.utf8.count
        foldState.bufferUtf16Len = (bufferText as NSString).length
        foldState.orgModeEnabledAtSave = preferences.orgModeEnabled
        documentIO.saveFoldState(foldState)
    }

    // MARK: - Archive Snapshots & Safe Clear

    @discardableResult
    public func saveArchiveSnapshot(
        content: String,
        reason: ArchiveReason,
        preferences: ScratchbufPreferences
    ) -> ScratchbufArchiveSnapshot? {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let sha = ScratchbufCodec.sha256Hex(content)
        if let latest = archiveStore.snapshots.first,
           latest.contentSHA256 == sha && latest.reason == reason {
            return latest
        }
        let snap = ScratchbufArchiveSnapshot(content: content, reason: reason)
        archiveStore.snapshots.insert(snap, at: 0)
        while archiveStore.snapshots.count > ScratchbufBranding.maxArchives {
            archiveStore.snapshots.removeLast()
            archiveStore.prunedCount += 1
        }
        archiveStore.updatedAt = ScratchbufCodec.rfc3339UTC()
        documentIO.saveArchives(archiveStore)
        return snap
    }

    public func clearBufferWithAutoArchive(preferences: ScratchbufPreferences) {
        guard !bufferText.isEmpty else { return }
        undoClearBufferBackup = bufferText
        undoClearCursorBackup = liveCursorUTF16
        _ = saveArchiveSnapshot(content: bufferText, reason: .clearBuffer, preferences: preferences)
        foldState.foldedHeadings.removeAll()
        liveCursorUTF16 = 0
        liveCursorUtf16Length = 0
        requestedCursorLocation = 0
        shouldScrollToRequestedCursor = true
        bufferText = ""
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        flushPersistence(preferences: preferences, reloadWidgets: true)
        showToast("Buffer cleared & archived", canUndo: true)
    }

    public func undoLastClear(preferences: ScratchbufPreferences) {
        guard let backup = undoClearBufferBackup else { return }
        undoClearBufferBackup = nil
        bufferText = backup
        let restoredCaret = min(undoClearCursorBackup, (backup as NSString).length)
        liveCursorUTF16 = restoredCaret
        liveCursorUtf16Length = 0
        requestedCursorLocation = restoredCaret
        shouldScrollToRequestedCursor = true
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        flushPersistence(preferences: preferences, reloadWidgets: true)
        showToast("Restored scratch buffer")
    }

    public func restoreArchive(_ snapshot: ScratchbufArchiveSnapshot, preferences: ScratchbufPreferences) {
        if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveArchiveSnapshot(
                content: bufferText,
                reason: .restoreBackup,
                preferences: preferences
            )
        }
        foldState.foldedHeadings.removeAll()
        bufferText = snapshot.content
        let endCaret = (bufferText as NSString).length
        liveCursorUTF16 = endCaret
        liveCursorUtf16Length = 0
        requestedCursorLocation = endCaret
        shouldScrollToRequestedCursor = true
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        flushPersistence(preferences: preferences, reloadWidgets: true)
        showToast("Restored snapshot")
    }

    public func deleteArchive(id: String) {
        archiveStore.snapshots.removeAll { $0.id == id }
        archiveStore.updatedAt = ScratchbufCodec.rfc3339UTC()
        documentIO.saveArchives(archiveStore)
    }

    public func clearAllArchives() {
        archiveStore.snapshots.removeAll()
        archiveStore.updatedAt = ScratchbufCodec.rfc3339UTC()
        documentIO.saveArchives(archiveStore)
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
            let combined = bufferText + sep + text
            updateBufferText(combined, preferences: preferences)
            let endCaret = (bufferText as NSString).length
            liveCursorUTF16 = endCaret
            liveCursorUtf16Length = 0
            requestedCursorLocation = endCaret
            shouldScrollToRequestedCursor = true
            flushPersistence(preferences: preferences, reloadWidgets: false)
            showToast("Appended \(filename)")
        case .replaceWithAutoArchive:
            if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = saveArchiveSnapshot(
                    content: bufferText,
                    reason: .importReplace,
                    preferences: preferences
                )
            }
            foldState.foldedHeadings.removeAll()
            updateBufferText(text, preferences: preferences)
            liveCursorUTF16 = 0
            liveCursorUtf16Length = 0
            requestedCursorLocation = 0
            shouldScrollToRequestedCursor = true
            flushPersistence(preferences: preferences, reloadWidgets: false)
            showToast("Loaded \(filename)")
        }
    }

    public func appendPastedText(_ raw: String, preferences: ScratchbufPreferences) {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("Clipboard has no text to paste")
            return
        }
        let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "" : "\n")
        updateBufferText(bufferText + sep + cleaned, preferences: preferences)
        requestJumpToBottom()
        flushPersistence(preferences: preferences, reloadWidgets: false)
        showToast("Appended clipboard")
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

    // MARK: - Keychain IPC Drain & Snapshot Publish

    @discardableResult
    public func drainKeychainAppendQueue(preferences: ScratchbufPreferences) -> Int {
        let envelope = ScratchbufKeychainStore.loadPendingAppends()
        guard !envelope.items.isEmpty else { return 0 }

        var drainedIDsOrdered: [String] = []
        var appendedChunks: [String] = []
        let alreadyDrained = Set(lastDrainedAppendIDs)

        for item in envelope.items {
            drainedIDsOrdered.append(item.id)
            if alreadyDrained.contains(item.id) { continue }
            let chunk = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty {
                appendedChunks.append(chunk)
            }
        }

        if !appendedChunks.isEmpty {
            let joined = appendedChunks.joined(separator: "\n\n")
            let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "\n" : "\n\n")
            let candidate = bufferText + sep + joined
            if candidate.utf8.count <= ScratchbufBranding.maxBufferBytes {
                bufferText = candidate
                bufferRevision += 1
                lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
                let endCaret = (bufferText as NSString).length
                liveCursorUTF16 = endCaret
                liveCursorUtf16Length = 0
                requestedCursorLocation = endCaret
                shouldScrollToRequestedCursor = true
            } else {
                showToast("Appended items exceeded the 1 MB buffer limit.", isError: true)
                return 0
            }
        }

        lastDrainedAppendIDs.append(contentsOf: drainedIDsOrdered)
        if lastDrainedAppendIDs.count > ScratchbufBranding.maxPendingAppends {
            lastDrainedAppendIDs.removeFirst(lastDrainedAppendIDs.count - ScratchbufBranding.maxPendingAppends)
        }
        reanalyze(preferences: preferences)
        // Persist scratch.txt + shared_snapshot FIRST before deleting drained Keychain items (zero crash-loss window)
        flushPersistence(preferences: preferences, reloadWidgets: !appendedChunks.isEmpty)
        ScratchbufKeychainStore.removeDrainedAppends(ids: Set(drainedIDsOrdered))
        if !appendedChunks.isEmpty {
            showToast("Appended \(appendedChunks.count) item\(appendedChunks.count == 1 ? "" : "s") to *scratch*")
        }
        return appendedChunks.count
    }

    public func publishKeychainSnapshot(
        preferences: ScratchbufPreferences,
        reloadWidgets: Bool = false
    ) {
        let nonEmptyLines = bufferText.isEmpty
            ? []
            : bufferText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let snapshot = SharedBufferSnapshot(
            tailLines: Array(nonEmptyLines.suffix(24)),
            totalLineCount: analysis.stats.lines,
            themeID: preferences.themeID,
            oledBlack: preferences.oledBlack,
            isEmpty: bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            lastDrainedAppendIDs: lastDrainedAppendIDs
        )
        ScratchbufKeychainStore.saveSnapshot(snapshot)
        if reloadWidgets {
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
    }

    // MARK: - Optional Two-Way Files / iCloud Drive Sync (100% Off-MainActor NSFileCoordinator)

    public func beginLinkSyncFile(_ url: URL, preferences: ScratchbufPreferences) {
        let io = documentIO
        pushTask?.cancel()
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            do {
                let (bookmarkBase64, read) = try await io.makeBookmarkAndReadAsync(for: url)
                guard !Task.isCancelled, let self else { return }
                let localNonEmpty = !self.bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let remoteNonEmpty = !read.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                self.pendingLinkBookmarkBase64 = bookmarkBase64
                self.pendingLinkRemoteModDate = read.modifiedAt
                if localNonEmpty && remoteNonEmpty && read.text != self.bufferText {
                    self.pendingLinkURL = url
                    self.pendingLinkRemoteText = read.text
                    self.pendingLinkFilename = read.filename
                } else if remoteNonEmpty && !localNonEmpty {
                    try await self.completeLinkSyncFileAsync(
                        url: url,
                        remoteText: read.text,
                        choice: .loadLinkedFile,
                        preferences: preferences
                    )
                } else {
                    try await self.completeLinkSyncFileAsync(
                        url: url,
                        remoteText: read.text,
                        choice: .keepLocalAndPush,
                        preferences: preferences
                    )
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func completeLinkSyncFile(
        url: URL,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) {
        pushTask?.cancel()
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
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
        let io = documentIO
        let cachedBookmark = pendingLinkBookmarkBase64
        let cachedRemoteMod = pendingLinkRemoteModDate
        pendingLinkURL = nil
        pendingLinkRemoteText = nil
        pendingLinkFilename = nil
        pendingLinkBookmarkBase64 = nil
        pendingLinkRemoteModDate = nil

        let bookmarkBase64: String
        if let cachedBookmark {
            bookmarkBase64 = cachedBookmark
        } else {
            bookmarkBase64 = try await io.makeBookmarkAsync(for: url)
        }
        guard !Task.isCancelled else { return }

        if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveArchiveSnapshot(
                content: bufferText,
                reason: .syncInitialLink,
                preferences: preferences
            )
        }

        let finalText: String
        let remoteMod: Date?
        switch choice {
        case .keepLocalAndPush:
            finalText = bufferText
            remoteMod = try await io.writeExternalPlainTextAsync(finalText, to: url)
        case .loadLinkedFile:
            finalText = remoteText
            remoteMod = cachedRemoteMod
        case .mergeBoth:
            let sep = bufferText.hasSuffix("\n") ? "\n" : "\n\n"
            finalText = bufferText + sep + remoteText
            remoteMod = try await io.writeExternalPlainTextAsync(finalText, to: url)
        }
        guard !Task.isCancelled else { return }

        let now = ScratchbufCodec.rfc3339UTC()
        preferences.icloudSyncEnabled = true
        let sha = ScratchbufCodec.sha256Hex(finalText)

        syncState = ScratchbufSyncStateDocument()
        syncState.status = .active
        syncState.updatedAt = now
        syncState.bookmarkDataBase64 = bookmarkBase64
        syncState.linkedFilename = url.lastPathComponent
        syncState.lastSyncedSHA256 = sha
        syncState.lastSyncedAt = now
        syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(remoteMod ?? Date())
        syncState.lastErrorMessage = nil
        io.saveSyncState(syncState)

        bufferText = finalText
        bufferRevision += 1
        lastBufferModifiedAt = now
        reanalyze(preferences: preferences)
        do {
            try io.saveBuffer(bufferText)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
        publishKeychainSnapshot(preferences: preferences, reloadWidgets: true)
        showToast("Linked \(url.lastPathComponent)")
    }

    public func syncWithLinkedFile(preferences: ScratchbufPreferences) {
        guard preferences.icloudSyncEnabled,
              syncState.status == .active || syncState.status == .conflictResolved,
              let bookmark = syncState.bookmarkDataBase64 else {
            return
        }
        let io = documentIO
        let baseSHA = syncState.lastSyncedSHA256
        let expectedLocalText = bufferText
        let expectedLocalModified = lastBufferModifiedAt

        pushTask?.cancel()
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            do {
                let outcome = try await io.resolveBookmarkAndReadAsync(base64: bookmark)
                guard !Task.isCancelled, let self, preferences.icloudSyncEnabled else { return }
                let now = ScratchbufCodec.rfc3339UTC()
                if let refreshed = outcome.resolved.refreshedBookmark {
                    self.syncState.bookmarkDataBase64 = refreshed
                }

                let currentLocal = self.bufferText
                let localSHA = ScratchbufCodec.sha256Hex(currentLocal)
                let remoteSHA = ScratchbufCodec.sha256Hex(outcome.read.text)

                if localSHA == remoteSHA {
                    self.syncState.lastSyncedSHA256 = localSHA
                    self.syncState.lastSyncedAt = now
                    self.syncState.updatedAt = now
                    if let mod = outcome.read.modifiedAt {
                        self.syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
                    }
                    self.syncState.lastErrorMessage = nil
                    io.saveSyncState(self.syncState)
                    return
                }

                let localChanged = localSHA != baseSHA
                let remoteChanged = remoteSHA != baseSHA

                if localChanged && !remoteChanged {
                    let writtenMod = try await io.writeExternalPlainTextAsync(currentLocal, to: outcome.resolved.url)
                    guard !Task.isCancelled else { return }
                    self.syncState.lastSyncedSHA256 = localSHA
                    if let mod = writtenMod {
                        self.syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
                    }
                } else if remoteChanged && !localChanged && currentLocal == expectedLocalText {
                    self.bufferText = outcome.read.text
                    self.bufferRevision += 1
                    self.lastBufferModifiedAt = outcome.read.modifiedAt.map { ScratchbufCodec.rfc3339UTC($0) } ?? now
                    do {
                        try io.saveBuffer(self.bufferText)
                    } catch {
                        self.showToast(error.localizedDescription, isError: true)
                    }
                    self.reanalyze(preferences: preferences)
                    self.publishKeychainSnapshot(preferences: preferences, reloadWidgets: true)
                    self.syncState.lastSyncedSHA256 = remoteSHA
                    if let mod = outcome.read.modifiedAt {
                        self.syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
                    }
                } else {
                    try await self.resolveSyncConflict(
                        localText: currentLocal,
                        localSHA: localSHA,
                        localModifiedAt: expectedLocalModified,
                        remoteText: outcome.read.text,
                        remoteSHA: remoteSHA,
                        remoteFilename: outcome.read.filename,
                        remoteModifiedAt: outcome.read.modifiedAt,
                        remoteURL: outcome.resolved.url,
                        preferences: preferences
                    )
                    guard !Task.isCancelled else { return }
                }

                self.syncState.lastSyncedAt = now
                self.syncState.updatedAt = now
                self.syncState.lastErrorMessage = nil
                io.saveSyncState(self.syncState)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.recordSyncError(error)
            }
        }
    }

    /// Serialized, conflict-safe push: coalesces prior push tasks, checks remote SHA-256 under a
    /// single `NSFileCoordinator` lock before overwriting, archives conflicts if remote diverged,
    /// and surfaces errors via `syncState.status = .error` + error toast.
    private func pushToLinkedFileIfActive(preferences: ScratchbufPreferences) {
        guard preferences.icloudSyncEnabled,
              syncState.status == .active || syncState.status == .conflictResolved,
              let bookmark = syncState.bookmarkDataBase64 else {
            return
        }
        let textToPush = bufferText
        let localSHA = ScratchbufCodec.sha256Hex(textToPush)
        let baseSHA = syncState.lastSyncedSHA256
        guard localSHA != baseSHA else { return }

        let io = documentIO
        let expectedLocalModified = lastBufferModifiedAt

        pushTask?.cancel()
        pushTask = Task { @MainActor [weak self] in
            do {
                let outcome = try await io.pushIfRemoteUnchangedAsync(
                    text: textToPush,
                    localSHA256: localSHA,
                    expectedBaseSHA256: baseSHA,
                    bookmarkBase64: bookmark
                )
                guard !Task.isCancelled, let self, preferences.icloudSyncEnabled else { return }
                let now = ScratchbufCodec.rfc3339UTC()

                switch outcome {
                case .written(let refreshed, let remoteMod):
                    if let fresh = refreshed {
                        self.syncState.bookmarkDataBase64 = fresh
                    }
                    self.syncState.lastSyncedSHA256 = localSHA
                    self.syncState.lastSyncedAt = now
                    self.syncState.updatedAt = now
                    self.syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(remoteMod ?? Date())
                    self.syncState.lastErrorMessage = nil
                    io.saveSyncState(self.syncState)

                case .remoteChanged(let refreshed, let remoteURL, let remoteText, let filename, let remoteMod):
                    if let fresh = refreshed {
                        self.syncState.bookmarkDataBase64 = fresh
                    }
                    let currentLocal = self.bufferText
                    let currentLocalSHA = ScratchbufCodec.sha256Hex(currentLocal)
                    let remoteSHA = ScratchbufCodec.sha256Hex(remoteText)
                    try await self.resolveSyncConflict(
                        localText: currentLocal,
                        localSHA: currentLocalSHA,
                        localModifiedAt: expectedLocalModified,
                        remoteText: remoteText,
                        remoteSHA: remoteSHA,
                        remoteFilename: filename,
                        remoteModifiedAt: remoteMod,
                        remoteURL: remoteURL,
                        preferences: preferences
                    )
                    guard !Task.isCancelled else { return }
                    self.syncState.lastSyncedAt = now
                    self.syncState.updatedAt = now
                    self.syncState.lastErrorMessage = nil
                    io.saveSyncState(self.syncState)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.recordSyncError(error)
            }
        }
    }

    private func resolveSyncConflict(
        localText: String,
        localSHA: String,
        localModifiedAt: String?,
        remoteText: String,
        remoteSHA: String,
        remoteFilename: String,
        remoteModifiedAt: Date?,
        remoteURL: URL,
        preferences: ScratchbufPreferences
    ) async throws {
        let io = documentIO
        let now = ScratchbufCodec.rfc3339UTC()
        let localDate = localModifiedAt.flatMap { ScratchbufCodec.parseRFC3339($0) } ?? Date.distantPast
        let remoteDate = remoteModifiedAt ?? Date.distantPast

        if remoteDate > localDate {
            _ = saveArchiveSnapshot(
                content: localText,
                reason: .syncConflictLocal,
                preferences: preferences
            )
            bufferText = remoteText
            bufferRevision += 1
            lastBufferModifiedAt = remoteModifiedAt.map { ScratchbufCodec.rfc3339UTC($0) } ?? now
            do {
                try io.saveBuffer(bufferText)
            } catch {
                showToast(error.localizedDescription, isError: true)
            }
            reanalyze(preferences: preferences)
            publishKeychainSnapshot(preferences: preferences, reloadWidgets: true)
            syncState.lastSyncedSHA256 = remoteSHA
            if let mod = remoteModifiedAt {
                syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
            }
        } else {
            _ = saveArchiveSnapshot(
                content: remoteText,
                reason: .syncConflictRemote,
                preferences: preferences
            )
            let writtenMod = try await io.writeExternalPlainTextAsync(localText, to: remoteURL)
            guard !Task.isCancelled else { return }
            syncState.lastSyncedSHA256 = localSHA
            if let mod = writtenMod {
                syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
            }
        }
        syncState.status = .conflictResolved
        showToast("Synced \(remoteFilename) · earlier copy saved in Archives")
    }

    private func recordSyncError(_ error: Error) {
        let now = ScratchbufCodec.rfc3339UTC()
        syncState.status = .error
        syncState.lastErrorMessage = error.localizedDescription
        syncState.updatedAt = now
        documentIO.saveSyncState(syncState)
        showToast("Sync paused: \(error.localizedDescription)", isError: true)
    }

    public func unlinkSyncFile() {
        syncTask?.cancel()
        pushTask?.cancel()
        syncState = ScratchbufSyncStateDocument()
        documentIO.saveSyncState(syncState)
        showToast("File sync unlinked")
    }

    // MARK: - Deep Link Handling (`scratchbuf://open`, `scratchbuf://append`)

    public func handleDeepLink(_ url: URL, preferences: ScratchbufPreferences) {
        if url.isFileURL {
            beginImport(from: url, preferences: preferences)
            return
        }
        guard url.scheme?.lowercased() == ScratchbufBranding.urlScheme else { return }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if url.host?.lowercased() == "append",
           let text = components?.queryItems?.first(where: { $0.name == "text" })?.value,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "" : "\n")
            updateBufferText(bufferText + sep + text, preferences: preferences)
            let endCaret = (bufferText as NSString).length
            liveCursorUTF16 = endCaret
            liveCursorUtf16Length = 0
            requestedCursorLocation = endCaret
            shouldScrollToRequestedCursor = true
            flushPersistence(preferences: preferences, reloadWidgets: true)
            showToast("Appended to *scratch*")
        }
        #if DEBUG
        if url.host?.lowercased() == "load" {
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
                    _ = saveArchiveSnapshot(
                        content: bufferText,
                        reason: .importReplace,
                        preferences: preferences
                    )
                }
                foldState.foldedHeadings.removeAll()
                updateBufferText(decoded, preferences: preferences)
                if let foldLineStr = items.first(where: { $0.name == "fold" })?.value,
                   let foldLine = Int(foldLineStr),
                   let heading = analysis.orgHeadings.first(where: { $0.line == foldLine && $0.subtreeUtf16Len > 0 }) {
                    setFoldVisibility(.folded, for: heading, preferences: preferences)
                }
                let endCaret = (bufferText as NSString).length
                liveCursorUTF16 = endCaret
                liveCursorUtf16Length = 0
                requestedCursorLocation = endCaret
                shouldScrollToRequestedCursor = true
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
        let delay: Duration = canUndo ? (voActive ? .seconds(10) : .seconds(6)) : .seconds(3.5)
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
