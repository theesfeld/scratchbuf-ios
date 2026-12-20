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
    public var pinnedLine: String?
    public var pinnedLineIndex: Int?
    public private(set) var pinnedAt: String?
    public var toast: ScratchbufToastMessage?

    /// Pending initial link dialog when both local `*scratch*` and chosen file are non-empty.
    public var pendingLinkURL: URL?
    public var pendingLinkRemoteText: String?
    public var pendingLinkFilename: String?
    public var pendingLinkBookmarkBase64: String?
    public var pendingLinkIsUbiquitous: Bool = false
    public var pendingLinkRemoteModDate: Date?

    /// Pending import dialog when local `*scratch*` is non-empty.
    public var pendingImportText: String?
    public var pendingImportFilename: String?

    /// Non-observed live cursor & scroll state so 120Hz scrolling never invalidates SwiftUI.
    @ObservationIgnored public var liveCursorUtf16Location: Int = 0
    @ObservationIgnored public var liveCursorUtf16Length: Int = 0
    @ObservationIgnored public var liveScrollContentOffsetY: Double = 0

    /// Explicit caret jump request (e.g. Undo Clear, Restore Archive, Paste & Append).
    @ObservationIgnored public var requestedCursorLocation: Int?

    public let bridge: ScratchbufBridge
    public let documentIO: ScratchbufDocumentIO
    public let liveActivity: LiveActivityManager

    public private(set) var bufferRevision: Int64 = 1
    private var lastBufferModifiedAt: String?
    private var lastDrainedAppendIDs: [String] = []
    private var undoClearBufferBackup: String?
    private var undoClearCursorBackup: Int = 0
    private var saveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?

    public init(
        bridge: ScratchbufBridge = ScratchbufBridge(),
        documentIO: ScratchbufDocumentIO = ScratchbufDocumentIO(),
        liveActivity: LiveActivityManager = LiveActivityManager()
    ) {
        self.bridge = bridge
        self.documentIO = documentIO
        self.liveActivity = liveActivity
        let loadedText = documentIO.loadBuffer()
        self.bufferText = loadedText
        self.lastBufferModifiedAt = documentIO.loadBufferModificationDate().map { ScratchbufCodec.rfc3339UTC($0) }
        self.archiveStore = documentIO.loadArchives()
        let loadedFold = documentIO.loadFoldState()
        self.foldState = loadedFold
        self.liveCursorUtf16Location = loadedFold.cursorUtf16Location
        self.liveCursorUtf16Length = loadedFold.cursorUtf16Length
        self.liveScrollContentOffsetY = loadedFold.scrollContentOffsetY
        self.syncState = documentIO.loadSyncState()
        if let snap = ScratchbufKeychainStore.loadSnapshot() {
            self.pinnedLine = snap.pinnedLine
            self.pinnedLineIndex = snap.pinnedLineIndex
            self.pinnedAt = snap.pinnedAt
            self.lastDrainedAppendIDs = snap.lastDrainedAppendIDs
        }
    }

    // MARK: - Analysis & Persistence

    public func reanalyze(preferences: ScratchbufPreferences) {
        let opts = ScratchbufAnalyzeOptionsDTO(
            markdownEnabled: preferences.markdownEnabled,
            orgModeEnabled: preferences.orgModeEnabled,
            ghostMathEnabled: preferences.ghostMathEnabled,
            thousandsSep: preferences.thousandsSep
        )
        analysis = bridge.analyze(text: bufferText, options: opts)
        reconcileFoldStateIfNeeded()
    }

    public func updateBufferText(_ newText: String, preferences: ScratchbufPreferences) {
        guard newText != bufferText else { return }
        if Data(newText.utf8).count > ScratchbufBranding.maxBufferBytes {
            showToast("Buffer reached the 1 MB limit.", isError: true)
            return
        }
        bufferText = newText
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        scheduleDebouncedSave(preferences: preferences)
    }

    public func flushPersistence(preferences: ScratchbufPreferences) {
        saveTask?.cancel()
        do {
            try documentIO.saveBuffer(bufferText)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
        persistFoldState(preferences: preferences)
        publishKeychainSnapshot(preferences: preferences)
        pushToLinkedFileIfActive(preferences: preferences)
    }

    private func scheduleDebouncedSave(preferences: ScratchbufPreferences) {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.flushPersistence(preferences: preferences)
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
            replacement = current == "DONE" ? "TO" + "DO" : "DONE"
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

    private func reconcileFoldStateIfNeeded() {
        let currentSHA = ScratchbufCodec.sha256Hex(bufferText)
        guard foldState.bufferSHA256 != currentSHA, !foldState.foldedHeadings.isEmpty else { return }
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
        foldState.bufferSHA256 = currentSHA
    }

    public func updateLiveCursorAndScroll(location: Int, length: Int, scrollY: Double) {
        let maxLen = (bufferText as NSString).length
        liveCursorUtf16Location = min(max(0, location), maxLen)
        liveCursorUtf16Length = min(max(0, length), maxLen - liveCursorUtf16Location)
        liveScrollContentOffsetY = scrollY.isFinite ? max(0, scrollY) : 0
    }

    public func commitLiveScrollAndCursorToFoldState() {
        let maxLen = (bufferText as NSString).length
        foldState.cursorUtf16Location = min(max(0, liveCursorUtf16Location), maxLen)
        foldState.cursorUtf16Length = min(max(0, liveCursorUtf16Length), maxLen - foldState.cursorUtf16Location)
        foldState.scrollContentOffsetY = liveScrollContentOffsetY.isFinite ? max(0, liveScrollContentOffsetY) : 0
    }

    private func persistFoldState(preferences: ScratchbufPreferences) {
        commitLiveScrollAndCursorToFoldState()
        foldState.updatedAt = ScratchbufCodec.rfc3339UTC()
        foldState.bufferSHA256 = ScratchbufCodec.sha256Hex(bufferText)
        foldState.bufferByteCount = Data(bufferText.utf8).count
        foldState.bufferUtf16Len = (bufferText as NSString).length
        foldState.orgModeEnabledAtSave = preferences.orgModeEnabled
        documentIO.saveFoldState(foldState)
    }

    // MARK: - Archive Snapshots & Safe Clear

    @discardableResult
    public func saveArchiveSnapshot(
        content: String,
        reason: ArchiveReason,
        bufferModifiedAt: String? = nil,
        useLocalModifiedAt: Bool = true,
        sourceOrigin: String = "local_buffer",
        sourceFilename: String? = nil,
        parentSnapshotID: String? = nil,
        preferences: ScratchbufPreferences
    ) -> ScratchbufArchiveSnapshot? {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let sha = ScratchbufCodec.sha256Hex(content)
        if let latest = archiveStore.snapshots.first,
           latest.contentSHA256 == sha && latest.reason == reason {
            return latest
        }
        let resolvedModAt = bufferModifiedAt ?? (useLocalModifiedAt ? lastBufferModifiedAt : nil)
        let snap = ScratchbufArchiveSnapshot(
            content: content,
            reason: reason,
            bufferModifiedAt: resolvedModAt,
            sourceOrigin: sourceOrigin,
            sourceFilename: sourceFilename,
            parentSnapshotID: parentSnapshotID,
            markdownEnabled: preferences.markdownEnabled,
            orgModeEnabled: preferences.orgModeEnabled
        )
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
        undoClearCursorBackup = liveCursorUtf16Location
        _ = saveArchiveSnapshot(content: bufferText, reason: .clearBuffer, preferences: preferences)
        foldState.foldedHeadings.removeAll()
        liveCursorUtf16Location = 0
        liveCursorUtf16Length = 0
        requestedCursorLocation = 0
        bufferText = ""
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        flushPersistence(preferences: preferences)
        showToast("Buffer cleared & archived", canUndo: true)
    }

    public func undoLastClear(preferences: ScratchbufPreferences) {
        guard let backup = undoClearBufferBackup else { return }
        undoClearBufferBackup = nil
        bufferText = backup
        let restoredCaret = min(undoClearCursorBackup, (backup as NSString).length)
        liveCursorUtf16Location = restoredCaret
        liveCursorUtf16Length = 0
        requestedCursorLocation = restoredCaret
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        flushPersistence(preferences: preferences)
        showToast("Restored scratch buffer")
    }

    public func restoreArchive(_ snapshot: ScratchbufArchiveSnapshot, preferences: ScratchbufPreferences) {
        if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveArchiveSnapshot(
                content: bufferText,
                reason: .restoreBackup,
                parentSnapshotID: snapshot.id,
                preferences: preferences
            )
        }
        foldState.foldedHeadings.removeAll()
        bufferText = snapshot.content
        let endCaret = (bufferText as NSString).length
        liveCursorUtf16Location = endCaret
        liveCursorUtf16Length = 0
        requestedCursorLocation = endCaret
        bufferRevision += 1
        lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
        reanalyze(preferences: preferences)
        flushPersistence(preferences: preferences)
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
        do {
            let (text, filename, _) = try documentIO.readExternalPlainText(from: url)
            if bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                applyImportedText(text, filename: filename, mode: .replaceWithAutoArchive, preferences: preferences)
            } else {
                pendingImportText = text
                pendingImportFilename = filename
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            flushPersistence(preferences: preferences)
            showToast("Appended \(filename)")
        case .replaceWithAutoArchive:
            if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = saveArchiveSnapshot(
                    content: bufferText,
                    reason: .importReplace,
                    sourceOrigin: "local_buffer",
                    sourceFilename: filename,
                    preferences: preferences
                )
            }
            foldState.foldedHeadings.removeAll()
            updateBufferText(text, preferences: preferences)
            flushPersistence(preferences: preferences)
            showToast("Loaded \(filename)")
        }
    }

    public func pasteAndAppendFromClipboard(preferences: ScratchbufPreferences) {
        #if canImport(UIKit)
        guard let raw = UIPasteboard.general.string,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("Clipboard has no text to paste")
            return
        }
        let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "" : "\n")
        updateBufferText(bufferText + sep + cleaned, preferences: preferences)
        let endCaret = (bufferText as NSString).length
        liveCursorUtf16Location = endCaret
        liveCursorUtf16Length = 0
        requestedCursorLocation = endCaret
        flushPersistence(preferences: preferences)
        showToast("Appended clipboard")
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
            var chunk = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = item.sourceURL, !chunk.contains(url) {
                chunk = chunk.isEmpty ? url : "\(chunk)\n\(url)"
            }
            if !chunk.isEmpty {
                appendedChunks.append(chunk)
            }
        }

        if !appendedChunks.isEmpty {
            let joined = appendedChunks.joined(separator: "\n\n")
            let sep = bufferText.isEmpty ? "" : (bufferText.hasSuffix("\n") ? "\n" : "\n\n")
            let candidate = bufferText + sep + joined
            if Data(candidate.utf8).count <= ScratchbufBranding.maxBufferBytes {
                bufferText = candidate
                bufferRevision += 1
                lastBufferModifiedAt = ScratchbufCodec.rfc3339UTC()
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
        flushPersistence(preferences: preferences)
        ScratchbufKeychainStore.removeDrainedAppends(ids: Set(drainedIDsOrdered))
        if !appendedChunks.isEmpty {
            showToast("Appended \(appendedChunks.count) item\(appendedChunks.count == 1 ? "" : "s") to *scratch*")
        }
        return appendedChunks.count
    }

    public func publishKeychainSnapshot(preferences: ScratchbufPreferences) {
        let lines = bufferText.isEmpty
            ? []
            : bufferText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let snapshot = ScratchbufKeychainSnapshot(
            bufferSHA256: ScratchbufCodec.sha256Hex(bufferText),
            bufferRevision: bufferRevision,
            topLines: Array(lines.prefix(24)),
            pinnedLine: pinnedLine,
            pinnedLineIndex: pinnedLineIndex,
            pinnedAt: pinnedAt,
            themeID: preferences.themeID,
            oledBlack: preferences.oledBlack,
            totalLines: analysis.stats.lines,
            totalWords: analysis.stats.words,
            totalChars: analysis.stats.chars,
            isTruncated: analysis.truncated,
            markdownEnabled: preferences.markdownEnabled,
            orgModeEnabled: preferences.orgModeEnabled,
            lastDrainedAppendIDs: lastDrainedAppendIDs
        )
        ScratchbufKeychainStore.saveSnapshot(snapshot)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    // MARK: - Dynamic Island Quick-Pin

    public func pinCurrentLineToDynamicIsland(preferences: ScratchbufPreferences) {
        let lineInfo = lineAtUTF16Offset(liveCursorUtf16Location)
        let trimmed = lineInfo.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("Place your cursor on a non-empty line to pin it")
            return
        }
        pinnedLine = trimmed
        pinnedLineIndex = lineInfo.lineNumber
        pinnedAt = ScratchbufCodec.rfc3339UTC()
        publishKeychainSnapshot(preferences: preferences)
        let started = liveActivity.pin(
            text: trimmed,
            lineNumber: lineInfo.lineNumber + 1,
            themeID: preferences.themeID,
            oledBlack: preferences.oledBlack
        )
        showToast(started ? "Pinned line to Dynamic Island" : "Pinned line (Live Activities disabled in iOS Settings)")
    }

    public func unpinDynamicIsland(preferences: ScratchbufPreferences) {
        pinnedLine = nil
        pinnedLineIndex = nil
        pinnedAt = nil
        liveActivity.dismiss()
        publishKeychainSnapshot(preferences: preferences)
        showToast("Unpinned from Dynamic Island")
    }

    private func lineAtUTF16Offset(_ offset: Int) -> (lineNumber: Int, text: String) {
        let lines = bufferText.components(separatedBy: "\n")
        var cursor = 0
        for (idx, line) in lines.enumerated() {
            let len = (line as NSString).length
            if offset <= cursor + len || idx == lines.count - 1 {
                return (idx, line.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
            }
            cursor += len + 1
        }
        return (0, "")
    }

    // MARK: - Optional Two-Way Files / iCloud Drive Sync

    public func beginLinkSyncFile(_ url: URL, preferences: ScratchbufPreferences) {
        do {
            let (bookmarkBase64, isUbiq) = try documentIO.makeBookmark(for: url)
            let (remoteText, filename, remoteMod) = try documentIO.readExternalPlainText(from: url)
            let localNonEmpty = !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let remoteNonEmpty = !remoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            pendingLinkBookmarkBase64 = bookmarkBase64
            pendingLinkIsUbiquitous = isUbiq
            pendingLinkRemoteModDate = remoteMod
            if localNonEmpty && remoteNonEmpty && remoteText != bufferText {
                pendingLinkURL = url
                pendingLinkRemoteText = remoteText
                pendingLinkFilename = filename
            } else if remoteNonEmpty && !localNonEmpty {
                try completeLinkSyncFile(url: url, remoteText: remoteText, choice: .loadLinkedFile, preferences: preferences)
            } else {
                try completeLinkSyncFile(url: url, remoteText: remoteText, choice: .keepLocalAndPush, preferences: preferences)
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    public func completeLinkSyncFile(
        url: URL,
        remoteText: String,
        choice: ScratchbufInitialSyncChoice,
        preferences: ScratchbufPreferences
    ) throws {
        let cachedBookmark = pendingLinkBookmarkBase64
        let cachedIsUbiq = pendingLinkIsUbiquitous
        let cachedRemoteMod = pendingLinkRemoteModDate
        pendingLinkURL = nil
        pendingLinkRemoteText = nil
        pendingLinkFilename = nil
        pendingLinkBookmarkBase64 = nil
        pendingLinkIsUbiquitous = false
        pendingLinkRemoteModDate = nil

        let bookmarkBase64: String
        let isUbiq: Bool
        if let cachedBookmark {
            bookmarkBase64 = cachedBookmark
            isUbiq = cachedIsUbiq
        } else {
            let created = try documentIO.makeBookmark(for: url)
            bookmarkBase64 = created.base64
            isUbiq = created.isUbiquitous
        }
        let now = ScratchbufCodec.rfc3339UTC()

        if !bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = saveArchiveSnapshot(
                content: bufferText,
                reason: .syncInitialLink,
                sourceOrigin: "local_buffer",
                sourceFilename: url.lastPathComponent,
                preferences: preferences
            )
        }

        let finalText: String
        let direction: String
        switch choice {
        case .keepLocalAndPush:
            finalText = bufferText
            direction = "initial_push"
            try documentIO.writeExternalPlainText(finalText, to: url)
        case .loadLinkedFile:
            finalText = remoteText
            direction = "initial_pull"
        case .mergeBoth:
            let sep = bufferText.hasSuffix("\n") ? "\n" : "\n\n"
            finalText = bufferText + sep + remoteText
            direction = "initial_merge"
            try documentIO.writeExternalPlainText(finalText, to: url)
        }

        preferences.icloudSyncEnabled = true
        let sha = ScratchbufCodec.sha256Hex(finalText)
        let ext = url.pathExtension.lowercased()
        let inferredUTI: String = switch ext {
        case "org": "com.theesfeld.scratchbuf.org"
        case "md", "markdown": "net.daringfireball.markdown"
        default: "public.plain-text"
        }

        syncState = ScratchbufSyncStateDocument()
        syncState.status = .active
        syncState.updatedAt = now
        syncState.bookmarkDataBase64 = bookmarkBase64
        syncState.bookmarkCreatedAt = now
        syncState.linkedFilename = url.lastPathComponent
        syncState.linkedUTI = inferredUTI
        syncState.linkedIsUbiquitous = isUbiq
        syncState.lastSyncedSHA256 = sha
        syncState.lastLocalSHA256 = sha
        syncState.lastRemoteSHA256 = sha
        syncState.lastSyncedAt = now
        syncState.lastSyncDirection = direction
        syncState.lastLocalModifiedAt = now
        syncState.lastRemoteModifiedAt = (choice == .loadLinkedFile ? cachedRemoteMod : Date()).map { ScratchbufCodec.rfc3339UTC($0) }
        syncState.syncRevision = 1
        documentIO.saveSyncState(syncState)

        bufferText = finalText
        bufferRevision += 1
        lastBufferModifiedAt = now
        reanalyze(preferences: preferences)
        try? documentIO.saveBuffer(bufferText)
        publishKeychainSnapshot(preferences: preferences)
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

        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            do {
                let outcome = try await Task.detached(priority: .utility) { () -> (url: URL, refreshed: String?, remoteText: String, filename: String, remoteMod: Date?) in
                    let resolved = try io.resolveBookmark(base64: bookmark)
                    let (remoteText, filename, remoteMod) = try io.readExternalPlainText(from: resolved.url)
                    return (resolved.url, resolved.refreshedBookmark, remoteText, filename, remoteMod)
                }.value

                guard !Task.isCancelled, let self, preferences.icloudSyncEnabled else { return }
                let now = ScratchbufCodec.rfc3339UTC()
                if let refreshed = outcome.refreshed {
                    self.syncState.bookmarkDataBase64 = refreshed
                    self.syncState.bookmarkRefreshedAt = now
                }

                let currentLocal = self.bufferText
                let localSHA = ScratchbufCodec.sha256Hex(currentLocal)
                let remoteSHA = ScratchbufCodec.sha256Hex(outcome.remoteText)

                if localSHA == remoteSHA {
                    self.syncState.lastSyncedSHA256 = localSHA
                    self.syncState.lastLocalSHA256 = localSHA
                    self.syncState.lastRemoteSHA256 = remoteSHA
                    self.syncState.lastSyncedAt = now
                    self.syncState.updatedAt = now
                    self.syncState.lastLocalModifiedAt = self.lastBufferModifiedAt
                    if let mod = outcome.remoteMod {
                        self.syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
                    }
                    self.syncState.lastSyncDirection = "noop"
                    self.syncState.lastErrorMessage = nil
                    self.syncState.lastErrorAt = nil
                    io.saveSyncState(self.syncState)
                    return
                }

                let localChanged = localSHA != baseSHA
                let remoteChanged = remoteSHA != baseSHA

                if localChanged && !remoteChanged {
                    try await Task.detached(priority: .utility) {
                        try io.writeExternalPlainText(currentLocal, to: outcome.url)
                    }.value
                    self.syncState.lastSyncedSHA256 = localSHA
                    self.syncState.lastLocalSHA256 = localSHA
                    self.syncState.lastRemoteSHA256 = localSHA
                    self.syncState.lastSyncDirection = "push_local_to_remote"
                    self.syncState.lastLocalModifiedAt = self.lastBufferModifiedAt
                } else if remoteChanged && !localChanged && currentLocal == expectedLocalText {
                    self.bufferText = outcome.remoteText
                    self.bufferRevision += 1
                    self.lastBufferModifiedAt = outcome.remoteMod.map { ScratchbufCodec.rfc3339UTC($0) } ?? now
                    try? io.saveBuffer(self.bufferText)
                    self.reanalyze(preferences: preferences)
                    self.publishKeychainSnapshot(preferences: preferences)
                    self.syncState.lastSyncedSHA256 = remoteSHA
                    self.syncState.lastLocalSHA256 = remoteSHA
                    self.syncState.lastRemoteSHA256 = remoteSHA
                    self.syncState.lastSyncDirection = "pull_remote_to_local"
                    self.syncState.lastLocalModifiedAt = self.lastBufferModifiedAt
                } else {
                    let localDate = expectedLocalModified.flatMap { ScratchbufCodec.parseRFC3339($0) } ?? Date.distantPast
                    let remoteDate = outcome.remoteMod ?? Date.distantPast
                    if remoteDate > localDate {
                        let backup = self.saveArchiveSnapshot(
                            content: currentLocal,
                            reason: .syncConflictLocal,
                            bufferModifiedAt: expectedLocalModified,
                            useLocalModifiedAt: false,
                            sourceOrigin: "local_buffer",
                            sourceFilename: outcome.filename,
                            preferences: preferences
                        )
                        self.bufferText = outcome.remoteText
                        self.bufferRevision += 1
                        self.lastBufferModifiedAt = outcome.remoteMod.map { ScratchbufCodec.rfc3339UTC($0) } ?? now
                        try? io.saveBuffer(self.bufferText)
                        self.reanalyze(preferences: preferences)
                        self.publishKeychainSnapshot(preferences: preferences)
                        self.syncState.lastSyncedSHA256 = remoteSHA
                        self.syncState.lastLocalSHA256 = remoteSHA
                        self.syncState.lastRemoteSHA256 = remoteSHA
                        self.syncState.lastSyncDirection = "conflict_kept_remote"
                        self.syncState.lastConflictArchiveID = backup?.id
                        self.syncState.lastLocalModifiedAt = self.lastBufferModifiedAt
                    } else {
                        let backup = self.saveArchiveSnapshot(
                            content: outcome.remoteText,
                            reason: .syncConflictRemote,
                            bufferModifiedAt: outcome.remoteMod.map { ScratchbufCodec.rfc3339UTC($0) },
                            useLocalModifiedAt: false,
                            sourceOrigin: "linked_file",
                            sourceFilename: outcome.filename,
                            preferences: preferences
                        )
                        try await Task.detached(priority: .utility) {
                            try io.writeExternalPlainText(currentLocal, to: outcome.url)
                        }.value
                        self.syncState.lastSyncedSHA256 = localSHA
                        self.syncState.lastLocalSHA256 = localSHA
                        self.syncState.lastRemoteSHA256 = localSHA
                        self.syncState.lastSyncDirection = "conflict_kept_local"
                        self.syncState.lastConflictArchiveID = backup?.id
                        self.syncState.lastLocalModifiedAt = self.lastBufferModifiedAt
                    }
                    self.syncState.status = .conflictResolved
                    self.showToast("Synced \(outcome.filename) · earlier copy saved in Archives")
                }

                self.syncState.lastSyncedAt = now
                self.syncState.updatedAt = now
                if let mod = outcome.remoteMod {
                    self.syncState.lastRemoteModifiedAt = ScratchbufCodec.rfc3339UTC(mod)
                }
                self.syncState.syncRevision += 1
                self.syncState.lastErrorMessage = nil
                self.syncState.lastErrorAt = nil
                io.saveSyncState(self.syncState)
            } catch {
                guard !Task.isCancelled, let self else { return }
                let now = ScratchbufCodec.rfc3339UTC()
                self.syncState.status = .error
                self.syncState.lastErrorMessage = error.localizedDescription
                self.syncState.lastErrorAt = now
                self.syncState.updatedAt = now
                io.saveSyncState(self.syncState)
                self.showToast("Sync paused: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func pushToLinkedFileIfActive(preferences: ScratchbufPreferences) {
        guard preferences.icloudSyncEnabled,
              syncState.status == .active || syncState.status == .conflictResolved,
              let bookmark = syncState.bookmarkDataBase64 else {
            return
        }
        let textToPush = bufferText
        let localSHA = ScratchbufCodec.sha256Hex(textToPush)
        guard localSHA != syncState.lastSyncedSHA256 else { return }
        let io = documentIO
        Task { @MainActor [weak self] in
            let refreshed = await Task.detached(priority: .utility) { () -> (ok: Bool, refreshed: String?) in
                guard let resolved = try? io.resolveBookmark(base64: bookmark) else {
                    return (false, nil)
                }
                guard (try? io.writeExternalPlainText(textToPush, to: resolved.url)) != nil else {
                    return (false, resolved.refreshedBookmark)
                }
                return (true, resolved.refreshedBookmark)
            }.value
            guard let self, refreshed.ok else { return }
            let now = ScratchbufCodec.rfc3339UTC()
            if let fresh = refreshed.refreshed {
                self.syncState.bookmarkDataBase64 = fresh
                self.syncState.bookmarkRefreshedAt = now
            }
            self.syncState.lastSyncedSHA256 = localSHA
            self.syncState.lastLocalSHA256 = localSHA
            self.syncState.lastRemoteSHA256 = localSHA
            self.syncState.lastSyncedAt = now
            self.syncState.updatedAt = now
            self.syncState.lastLocalModifiedAt = self.lastBufferModifiedAt
            self.syncState.lastRemoteModifiedAt = now
            self.syncState.lastSyncDirection = "push_local_to_remote"
            self.syncState.syncRevision += 1
            self.syncState.lastErrorMessage = nil
            self.syncState.lastErrorAt = nil
            io.saveSyncState(self.syncState)
        }
    }

    public func unlinkSyncFile() {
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
            flushPersistence(preferences: preferences)
            showToast("Appended to *scratch*")
        } else if url.host?.lowercased() == "load" {
            let items = components?.queryItems ?? []
            if let themeRaw = items.first(where: { $0.name == "theme" })?.value,
               let theme = ScratchbufThemeID(rawValue: themeRaw) {
                preferences.themeID = theme
            }
            if let fmtRaw = items.first(where: { $0.name == "format" })?.value,
               let fmt = ScratchbufFormatMode(rawValue: fmtRaw) {
                preferences.formatMode = fmt
            } else if let orgRaw = items.first(where: { $0.name == "org" })?.value {
                preferences.formatMode = (orgRaw == "1" || orgRaw.lowercased() == "true") ? .orgMode : .markdown
            }
            if let b64 = items.first(where: { $0.name == "b64" })?.value,
               let decoded = Self.decodeBase64URL(b64) {
                foldState.foldedHeadings.removeAll()
                updateBufferText(decoded, preferences: preferences)
                if let foldLineStr = items.first(where: { $0.name == "fold" })?.value,
                   let foldLine = Int(foldLineStr),
                   let heading = analysis.orgHeadings.first(where: { $0.line == foldLine && $0.subtreeUtf16Len > 0 }) {
                    setFoldVisibility(.folded, for: heading, preferences: preferences)
                }
                let endCaret = (bufferText as NSString).length
                liveCursorUtf16Location = endCaret
                liveCursorUtf16Length = 0
                requestedCursorLocation = endCaret
                flushPersistence(preferences: preferences)
            }
        }
    }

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
