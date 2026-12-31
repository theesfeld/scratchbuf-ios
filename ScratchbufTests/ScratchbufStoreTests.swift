// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
import CoreTransferable
import Foundation
import os
import Testing
import UniformTypeIdentifiers
@testable import ScratchbufApp

@Suite("ScratchbufStore Persistence, Archives, Folding, Sync & IPC", .serialized)
@MainActor
struct ScratchbufStoreTests {
    private func makeIsolatedStore() -> (store: ScratchbufStore, prefs: ScratchbufPreferences, dir: URL, ipcDir: URL, defaults: UserDefaults) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-test-\(UUID().uuidString)", isDirectory: true)
        let ipcDir = dir.appendingPathComponent("ipc-container", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: ipcDir, withIntermediateDirectories: true)
        ScratchbufIPCStore.testOverrideContainerURL = ipcDir

        let suiteName = "com.theesfeld.scratchbuf.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let prefs = ScratchbufPreferences(defaults: defaults)
        let qlDir = dir.appendingPathComponent("ql-preview", isDirectory: true)
        let io = ScratchbufDocumentIO(baseDirectory: dir, quickLookStagingDirectory: qlDir)
        let store = ScratchbufStore(documentIO: io)
        return (store, prefs, dir, ipcDir, defaults)
    }

    // MARK: - Archives, Clear/Undo & Split Lazy Storage

    @Test("Auto-archives buffer on clear to split lazy storage and restores cleanly on undo")
    func clearAutoArchivesAndUndoes() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        store.updateBufferText("Important note\n5+5=", preferences: prefs)
        store.clearBufferWithAutoArchive(preferences: prefs)
        await store.waitForPendingLocalWrites()

        #expect(store.bufferText.isEmpty)
        #expect(store.archiveStore.snapshots.count == 1)
        let snap = store.archiveStore.snapshots[0]
        #expect(snap.reason == .clearBuffer)
        #expect(store.loadArchiveText(id: snap.id) == "Important note\n5+5=")

        store.undoLastClear(preferences: prefs)
        await store.waitForPendingLocalWrites()
        #expect(store.bufferText == "Important note\n5+5=")
    }

    @Test("Enforces 50-snapshot FIFO cap and deletes pruned split archive body files")
    func archiveEnforcesFIFOCap() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        var firstID: String?
        for i in 1...55 {
            let snap = store.saveArchiveSnapshot(
                content: "Snapshot #\(i)",
                reason: .clearBuffer,
                preferences: prefs
            )
            if i == 1 { firstID = snap?.id }
        }
        await store.waitForPendingLocalWrites()

        #expect(store.archiveStore.snapshots.count == ScratchbufBranding.maxArchives)
        let newest = store.archiveStore.snapshots.first
        #expect(newest != nil)
        if let newest {
            #expect(store.loadArchiveText(id: newest.id) == "Snapshot #55")
        }
        if let firstID {
            #expect(store.documentIO.loadArchiveContent(id: firstID) == nil)
        }
    }

    @Test("Supports manual snapshots, archive append, batch deleteArchives(ids:), and corrupt file quarantine")
    func splitArchivesManualAppendBatchDeleteAndQuarantine() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        store.updateBufferText("Checkpoint Alpha", preferences: prefs)
        store.saveManualSnapshot()
        await store.waitForPendingLocalWrites()

        #expect(store.archiveStore.snapshots.count == 1)
        let alphaID = store.archiveStore.snapshots[0].id
        #expect(store.archiveStore.snapshots[0].reason == .manual)
        #expect(store.loadArchiveText(id: alphaID) == "Checkpoint Alpha")

        store.updateBufferText("Checkpoint Beta", preferences: prefs)
        store.saveManualSnapshot()
        await store.waitForPendingLocalWrites()
        #expect(store.archiveStore.snapshots.count == 2)
        let betaID = store.archiveStore.snapshots[0].id

        // Append Alpha snapshot into current buffer without replacing
        store.appendArchiveSnapshot(id: alphaID, preferences: prefs)
        await store.waitForPendingLocalWrites()
        #expect(store.bufferText == "Checkpoint Beta\n\nCheckpoint Alpha")

        // Batch delete both snapshots removes index entries and body files on disk
        store.deleteArchives(ids: Set([alphaID, betaID]))
        await store.waitForPendingLocalWrites()
        #expect(store.archiveStore.snapshots.isEmpty)
        #expect(store.documentIO.loadArchiveContent(id: alphaID) == nil)
        #expect(store.documentIO.loadArchiveContent(id: betaID) == nil)

        // Corrupt scratch.txt (invalid UTF-8) + corrupt archives_index.json are quarantined cleanly
        let corruptDir = dir.appendingPathComponent("corrupt-recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x80, 0x81]).write(to: corruptDir.appendingPathComponent("scratch.txt"))
        try Data("{corrupt-json".utf8).write(to: corruptDir.appendingPathComponent("archives_index.json"))

        let recoveredStore = ScratchbufStore(documentIO: ScratchbufDocumentIO(baseDirectory: corruptDir))
        #expect(recoveredStore.bufferText.isEmpty)
        #expect(recoveredStore.archiveStore.snapshots.isEmpty)
        #expect(recoveredStore.startupQuarantineWarnings.count == 2)
        #expect(recoveredStore.toast?.isError == true)

        let files = try FileManager.default.contentsOfDirectory(atPath: corruptDir.path)
        #expect(files.contains(where: { $0.hasPrefix("scratch.txt.corrupt-") }))
        #expect(files.contains(where: { $0.hasPrefix("archives_index.json.corrupt-") }))
    }

    // MARK: - 1 MiB Cap Rejection

    @Test("Rejects >1 MiB inputs across updateBufferText, applyImportedText, appendPastedText, and handleDeepLink")
    func enforcesOneMiBCapAcrossAllEntryPoints() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let baseline = "Safe initial note"
        #expect(store.updateBufferText(baseline, preferences: prefs) == true)

        let overLimit = String(repeating: "x", count: ScratchbufBranding.maxBufferBytes + 1)

        // 1. updateBufferText
        #expect(store.updateBufferText(overLimit, preferences: prefs) == false)
        #expect(store.bufferText == baseline)
        #expect(store.toast?.isError == true)

        // 2. applyImportedText (.replaceWithAutoArchive and .append)
        store.dismissToast()
        store.applyImportedText(overLimit, filename: "huge.txt", mode: .replaceWithAutoArchive, preferences: prefs)
        #expect(store.bufferText == baseline)
        #expect(store.archiveStore.snapshots.isEmpty)
        #expect(store.toast?.isError == true)

        store.dismissToast()
        store.applyImportedText(overLimit, filename: "huge.txt", mode: .append, preferences: prefs)
        #expect(store.bufferText == baseline)
        #expect(store.toast?.isError == true)

        // 3. appendPastedText
        store.dismissToast()
        store.appendPastedText(overLimit, preferences: prefs)
        #expect(store.bufferText == baseline)
        #expect(store.toast?.isError == true)

        // 4. handleDeepLink (fill buffer to exact 1 MiB, then scratchbuf://append must fail cleanly)
        let exactLimit = String(repeating: "a", count: ScratchbufBranding.maxBufferBytes)
        #expect(store.updateBufferText(exactLimit, preferences: prefs) == true)
        store.dismissToast()

        let appendURL = URL(string: "scratchbuf://append?text=overflow")!
        store.handleDeepLink(appendURL, preferences: prefs)
        #expect(store.bufferText.utf8.count == ScratchbufBranding.maxBufferBytes)
        #expect(store.toast?.isError == true)

        await store.waitForPendingLocalWrites()
    }

    // MARK: - Unified Org & Markdown Folding + Org Progress Cookies

    @Test("Cycles Org and Markdown fold visibility and hides expected subtree lines")
    func cyclesUnifiedFoldVisibility() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .orgMode
        store.updateBufferText("* Project\n** Step 1\nDetail line\n* Next\n", preferences: prefs)
        #expect(store.analysis.orgHeadings.count == 3)

        let root = store.analysis.orgHeadings[0]
        store.cycleOrgFold(for: root, preferences: prefs)
        #expect(store.foldVisibility(for: root) == .folded)
        #expect(store.hiddenOrgLines(preferences: prefs) == Set([1, 2]))

        store.cycleOrgFold(for: root, preferences: prefs)
        #expect(store.foldVisibility(for: root) == .children)
        #expect(store.hiddenOrgLines(preferences: prefs) == Set([2]))

        store.cycleOrgFold(for: root, preferences: prefs)
        #expect(store.foldVisibility(for: root) == .expanded)
        #expect(store.hiddenOrgLines(preferences: prefs).isEmpty)

        // Markdown unified heading folding
        prefs.formatMode = .markdown
        store.updateBufferText("# Guide\n## Sub\nBody\n# End\n", preferences: prefs)
        #expect(store.analysis.headings.count == 3)
        #expect(store.hasFoldableHeadings == true)

        let mdRoot = store.analysis.headings[0]
        store.cycleFold(for: mdRoot, preferences: prefs)
        #expect(store.foldVisibility(for: mdRoot) == .folded)
        #expect(store.hiddenHeadingLines(preferences: prefs) == Set([1, 2]))

        await store.waitForPendingLocalWrites()
    }

    @Test("Auto-syncs Org [done/total] and [pct%] progress cookies after checkbox toggle")
    func syncsOrgProgressCookiesAfterCheckboxToggle() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .orgMode
        let toggledFraction = """
        * Sprint [0/2]
        - [X] Task 1
        - [ ] Task 2
        """
        let syncedFraction = store.syncedOrgProgressCookiesText(
            afterTogglingCheckboxIn: toggledFraction,
            preferences: prefs
        )
        #expect(syncedFraction.hasPrefix("* Sprint [1/2]\n"))

        let toggledPercent = """
        * Launch [0%]
        - [X] Build
        - [ ] Ship
        """
        let syncedPercent = store.syncedOrgProgressCookiesText(
            afterTogglingCheckboxIn: toggledPercent,
            preferences: prefs
        )
        #expect(syncedPercent.hasPrefix("* Launch [50%]\n"))

        await store.waitForPendingLocalWrites()
    }

    // MARK: - Product Defaults, Async Reload, Preferences Clamping & Migrations

    @Test("Defaults to local-only persistence, clamps fontSize in-memory, and reloads after async flush")
    func verifiesLockedDefaultsFontClampingAndAsyncReload() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        #expect(prefs.formatMode == .markdown)
        #expect(prefs.markdownEnabled == true)
        #expect(prefs.orgModeEnabled == false)
        #expect(prefs.ghostMathEnabled == true)
        #expect(prefs.icloudSyncEnabled == false)
        #expect(prefs.spotlightIndexingEnabled == true)

        // In-memory fontSize clamping to 12...28 (and non-finite -> default 16.0)
        prefs.fontSize = 4.0
        #expect(prefs.fontSize == 12.0)
        prefs.fontSize = 99.0
        #expect(prefs.fontSize == 28.0)
        prefs.fontSize = .nan
        #expect(prefs.fontSize == ScratchbufPreferences.defaultFontSize)

        // Switching formatting modes is strictly mutually exclusive
        prefs.formatMode = .orgMode
        #expect(prefs.orgModeEnabled == true)
        #expect(prefs.markdownEnabled == false)
        prefs.formatMode = .none
        #expect(prefs.orgModeEnabled == false)
        #expect(prefs.markdownEnabled == false)
        prefs.formatMode = .markdown

        store.updateBufferText("Local persistent note", preferences: prefs)
        await store.flushPersistenceAsync(preferences: prefs)

        let reloaded = ScratchbufStore(documentIO: ScratchbufDocumentIO(baseDirectory: dir))
        #expect(reloaded.bufferText == "Local persistent note")
    }

    @Test("Migrates legacy theme and font preference identifiers cleanly")
    func migratesLegacyThemeAndFontPreferences() {
        #expect(ScratchbufThemeID.fromPersistedRawValue("catppuccin") == .tokyoNight)
        #expect(ScratchbufThemeID.fromPersistedRawValue("dracula") == .tokyoNight)
        #expect(ScratchbufThemeID.fromPersistedRawValue("solarized_dark") == .tokyoNight)
        #expect(ScratchbufThemeID.fromPersistedRawValue("solarized_light") == .daylight)
        #expect(ScratchbufThemeID.fromPersistedRawValue("high_contrast") == .auto)
        #expect(ScratchbufFontChoice.fromPersistedRawValue("new_york") == .sfPro)

        let suiteName = "com.theesfeld.scratchbuf.tests.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.set("catppuccin", forKey: "scratchbuf.themeID")
        defaults.set("new_york", forKey: "scratchbuf.fontChoice")

        let migrated = ScratchbufPreferences(defaults: defaults)
        #expect(migrated.themeID == .tokyoNight)
        #expect(migrated.fontChoice == .sfPro)
    }

    @Test("Resolves default export file extension per formatting mode (.md / .org / .txt)")
    func resolvesExportDefaultFileExtension() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .markdown
        #expect(store.exportDefaultFileExtension(for: prefs) == ".md")
        #expect(store.exportDefaultFormat(for: prefs) == .md)

        prefs.formatMode = .orgMode
        #expect(store.exportDefaultFileExtension(for: prefs) == ".org")
        #expect(store.exportDefaultFormat(for: prefs) == .org)

        prefs.formatMode = .none
        #expect(store.exportDefaultFileExtension(for: prefs) == ".txt")
        #expect(store.exportDefaultFormat(for: prefs) == .txt)

        await store.waitForPendingLocalWrites()
    }

    #if DEBUG
    @Test("Auto-archives existing buffer when handling DEBUG scratchbuf://load deep link")
    func debugLoadDeepLinkAutoArchivesPreviousBuffer() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        store.updateBufferText("Existing note before load", preferences: prefs)
        let url = URL(string: "scratchbuf://load?theme=nord&org=0&b64=NSs1PQ")!
        store.handleDeepLink(url, preferences: prefs)
        await store.waitForPendingLocalWrites()

        #expect(store.bufferText == "5+5=")
        #expect(prefs.themeID == .nord)
        #expect(store.archiveStore.snapshots.count == 1)
        let snap = store.archiveStore.snapshots[0]
        #expect(snap.reason == .importReplace)
        #expect(store.loadArchiveText(id: snap.id) == "Existing note before load")
    }
    #endif

    // MARK: - Isolated App Group IPC (Text Appends, Pending Attachments F2 & Widget Checkboxes)

    @Test("Drains IPC pending appends once without duplication using isolated testOverrideContainerURL")
    func drainsPendingAppendsOnce() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let unique = "shared-\(UUID().uuidString)"
        let item = PendingAppendItem(text: unique, source: .shareExtension)
        let saved = ScratchbufIPCStore.enqueueAppend(item)
        #expect(saved)

        let firstDrain = store.drainPendingIPCQueues(preferences: prefs)
        #expect(firstDrain == 1)
        #expect(store.bufferText.contains(unique))

        let secondDrain = store.drainPendingIPCQueues(preferences: prefs)
        #expect(secondDrain == 0)

        await store.waitForPendingLocalWrites()
        await Task.yield()
    }

    @Test("F2: Drains staged Share Extension pending attachments into attachments/ and inserts mode-aware link")
    func drainsPendingAttachmentsFromIsolatedIPC() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        guard let stagedDir = ScratchbufIPCStore.stagedAttachmentsDirectoryURL() else {
            Issue.record("Expected stagedAttachmentsDirectoryURL with testOverrideContainerURL set")
            return
        }
        let stagedName = "staged-receipt.png"
        let stagedURL = stagedDir.appendingPathComponent(stagedName)
        let imageBytes = Data("PNG-FAKE-PAYLOAD".utf8)
        try imageBytes.write(to: stagedURL)

        let pending = PendingAttachmentItem(
            stagedFilename: stagedName,
            originalFilename: "receipt.png",
            displayLabel: "receipt.png",
            byteCount: Int64(imageBytes.count),
            isImage: true
        )
        #expect(ScratchbufIPCStore.enqueuePendingAttachment(pending) == true)

        prefs.formatMode = .markdown
        let drained = await store.drainPendingAttachmentsAsync(preferences: prefs)
        #expect(drained == 1)
        #expect(store.bufferText.contains("[receipt.png](attachments/"))
        #expect(ScratchbufIPCStore.loadPendingAttachments().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: stagedURL.path))

        let savedRefs = ScratchbufDocumentIO.extractReferencedAttachmentFilenames(from: [store.bufferText])
        #expect(savedRefs.count == 1)
        if let savedName = savedRefs.first {
            let canonical = store.documentIO.attachmentsDirectory.appendingPathComponent(savedName)
            #expect(FileManager.default.fileExists(atPath: canonical.path))
            #expect((try Data(contentsOf: canonical)) == imageBytes)
        }

        await store.waitForPendingLocalWrites()
    }

    @Test("Clamps SharedBufferSnapshot to the latest 24 tail lines")
    func capturesTailPreviewLinesInSharedSnapshot() {
        let lines = (1...30).map { "Line \($0)" }
        let snapshot = SharedBufferSnapshot(
            tailLines: lines,
            totalLineCount: lines.count,
            themeID: .gruvbox,
            oledBlack: true
        )
        #expect(snapshot.tailLines.count == 24)
        #expect(snapshot.tailLines.first == "Line 7")
        #expect(snapshot.tailLines.last == "Line 30")
        #expect(snapshot.totalLineCount == 30)
        #expect(snapshot.themeID == .gruvbox)
        #expect(snapshot.oledBlack == true)
        #expect(snapshot.isEmpty == false)
    }

    @Test("Widget composePreviewItems and app applyPendingCheckboxToggles match identically on >256B and CRLF double-toggles")
    func widgetAndAppCheckboxDoubleToggleParityOnLongAndCRLFLines() {
        let longSuffix = String(repeating: "very-long-detail-", count: 20) // > 340 UTF-8 bytes
        let buffer = "# Tasks\r\n- [ ] \(longSuffix)\r\n- [x] Short CRLF task\r\n  - [ ] Indented task"
        let rawLines = buffer.components(separatedBy: "\n")

        let (tailLines, tailItems) = ScratchbufStore.extractTailPreviewItems(from: buffer, maxLines: 24)
        let snapshot = SharedBufferSnapshot(
            tailLines: tailLines,
            tailLineItems: tailItems,
            totalLineCount: rawLines.count,
            themeID: .tokyoNight,
            oledBlack: false,
            isEmpty: false
        )

        // Double-toggle the >256B CRLF checkbox (unchecked -> checked -> unchecked)
        // plus single-toggle the short CRLF checkbox (checked -> unchecked) and stale hash rejection
        let longCheckedLine = "- [x] \(longSuffix)\r"
        let toggles: [PendingCheckboxToggle] = [
            PendingCheckboxToggle(
                lineIndex: 1,
                lineHash: ScratchbufCodec.checkboxLineHash(for: rawLines[1]),
                targetChecked: true
            ),
            PendingCheckboxToggle(
                lineIndex: 1,
                lineHash: ScratchbufCodec.checkboxLineHash(for: longCheckedLine),
                targetChecked: false
            ),
            PendingCheckboxToggle(
                lineIndex: 2,
                lineHash: ScratchbufCodec.checkboxLineHash(for: rawLines[2]),
                targetChecked: false
            ),
            PendingCheckboxToggle(
                lineIndex: 3,
                lineHash: "deadbeef00000000",
                targetChecked: true
            ),
        ]

        let widgetComposed = ScratchbufIPCStore.composePreviewItems(
            snapshot: snapshot,
            pendingAppends: [],
            pendingToggles: toggles,
            maxLines: 24
        )
        let appDrained = ScratchbufStore.applyPendingCheckboxToggles(toggles, to: buffer)
        let drainedLines = appDrained.updatedText.components(separatedBy: "\n")

        #expect(appDrained.appliedCount == 3)
        #expect(drainedLines[1] == rawLines[1]) // double-toggled back to unchecked with CRLF preserved
        #expect(drainedLines[2] == "- [ ] Short CRLF task\r")
        #expect(widgetComposed.items.count == tailItems.count)

        for item in widgetComposed.items {
            let expectedLine = drainedLines[item.lineIndex]
            #expect(item.lineHash == ScratchbufCodec.checkboxLineHash(for: expectedLine))
            #expect(item.checkboxState == ScratchbufCodec.parseCheckboxLine(expectedLine)?.checked)
        }
    }

    // MARK: - Attachments Security, Links, Symlinks, Gregorian Dates & Archive Protection

    @Test("Rejects path-traversal, invalid characters, hidden files, and oversized attachment filenames")
    func rejectsInvalidAttachmentFilenames() async {
        let (store, _, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        #expect(ScratchbufDocumentIO.isValidAttachmentFilename("2026-12-21-1430-photo.heic") == true)
        #expect(ScratchbufDocumentIO.isValidAttachmentFilename("2026-12-21-invoice_final-2.pdf") == true)
        #expect(ScratchbufDocumentIO.isValidAttachmentFilename(String(repeating: "a", count: 128)) == true)

        let invalidNames = [
            "", ".", "..", ".DS_Store", ".hidden.png", "../secret.txt",
            "sub/photo.png", "sub\\photo.png", "foo..bar.png", "photo with space.png",
            "photo%2Fslash.png", "null\0byte.png", "emoji-📸.png",
            String(repeating: "a", count: 129),
        ]
        for bad in invalidNames {
            #expect(ScratchbufDocumentIO.isValidAttachmentFilename(bad) == false)
            do {
                _ = try await store.documentIO.stageAttachmentForPreviewAsync(
                    filename: bad,
                    folderBookmarkBase64: nil,
                    isFolderSync: false
                )
                Issue.record("Expected invalidAttachmentFilename for '\(bad)'")
            } catch let err as ScratchbufIOError {
                #expect(err == .invalidAttachmentFilename(bad))
            } catch {
                Issue.record("Unexpected error for '\(bad)': \(error)")
            }
        }
    }

    @Test("Rejects symlinks in isContained and formats Gregorian calendar filenames and timestamps")
    func rejectsSymlinksAndUsesGregorianCalendar() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-symlink-test-\(UUID().uuidString)", isDirectory: true)
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: outsideDir)
        }

        let realFile = dir.appendingPathComponent("safe.png")
        try Data("ok".utf8).write(to: realFile)
        #expect(ScratchbufDocumentIO.isContained(realFile, inside: dir) == true)

        let outsideSecret = outsideDir.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideSecret)

        let escapeLink = dir.appendingPathComponent("escape.png")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideSecret)
        #expect(ScratchbufDocumentIO.isContained(escapeLink, inside: dir) == false)

        let internalLink = dir.appendingPathComponent("alias.png")
        try FileManager.default.createSymbolicLink(at: internalLink, withDestinationURL: realFile)
        #expect(ScratchbufDocumentIO.isContained(internalLink, inside: dir) == false)

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone.current
        comps.year = 2026
        comps.month = 12
        comps.day = 21
        comps.hour = 14
        comps.minute = 30
        let fixedDate = comps.date ?? Date()

        let photo = ScratchbufDocumentIO.sanitizeAttachmentFilename(
            suggestedName: nil,
            fileExtension: "HEIC",
            date: fixedDate
        )
        #expect(photo.filename == "2026-12-21-1430-photo.heic")
        #expect(photo.displayLabel == "photo 14:30")
        #expect(ScratchbufStore.formattedTimestamp(for: fixedDate) == "[2026-12-21 14:30]")

        let named = ScratchbufDocumentIO.sanitizeAttachmentFilename(
            suggestedName: "Q4 [Draft] (Final)\n.pdf",
            fileExtension: "pdf",
            date: fixedDate
        )
        #expect(named.filename == "2026-12-21-Q4-Draft-Final.pdf")
        #expect(!named.displayLabel.contains("[") && !named.displayLabel.contains("("))
    }

    @Test("removingAttachmentLinks preserves full URLs and leaves no dangling file: prefix")
    func removingAttachmentLinksPreservesExternalURLsAndCleansAllForms() {
        let input = """
        Keep https://example.com/attachments/photo.png intact
        Inline file:attachments/photo.png here
        Image ![](attachments/photo.png)
        Link [shot](attachments/photo.png)
        Org [[file:attachments/photo.png][shot]]
        Bare attachments/photo.png done
        """
        let cleaned = ScratchbufStore.removingAttachmentLinks(for: "photo.png", from: input)
        let lines = cleaned.components(separatedBy: "\n")

        #expect(lines.contains("Keep https://example.com/attachments/photo.png intact"))
        #expect(lines.contains("Inline here"))
        #expect(lines.contains("Image"))
        #expect(lines.contains("Link"))
        #expect(lines.contains("Org"))
        #expect(lines.contains("Bare done"))
        #expect(!cleaned.contains("file:"))
    }

    @Test("Archive-protected confirmDeleteAttachmentAsync keeps disk file when referenced in an archive")
    func archiveProtectedDeleteKeepsFileOnDiskAndDeletesWhenUnarchived() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let saved = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("ARCHIVE-PROTECTED".utf8),
            suggestedName: "receipt.pdf",
            preferredExtension: "pdf",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        let canonicalURL = store.documentIO.attachmentsDirectory.appendingPathComponent(saved.filename)
        let link = store.formattedAttachmentLink(
            filename: saved.filename,
            displayLabel: saved.displayLabel,
            formatMode: .markdown
        )

        // Archive a snapshot referencing the file, then restore the link in live buffer
        store.updateBufferText("Header\n\(link)\nFooter", preferences: prefs)
        store.saveManualSnapshot()
        await store.waitForPendingLocalWrites()

        // Confirm delete removes link from live buffer but KEEPS file on disk for Archives
        store.requestDeleteAttachment(filename: saved.filename)
        await store.confirmDeleteAttachmentAsync(preferences: prefs)
        #expect(store.bufferText == "Header\nFooter")
        #expect(FileManager.default.fileExists(atPath: canonicalURL.path))

        // Once archive is deleted, confirming delete removes the disk file too
        store.clearAllArchives()
        await store.waitForPendingLocalWrites()
        store.updateBufferText("Again\n\(link)", preferences: prefs)
        store.requestDeleteAttachment(filename: saved.filename)
        await store.confirmDeleteAttachmentAsync(preferences: prefs)
        #expect(store.bufferText == "Again")
        #expect(!FileManager.default.fileExists(atPath: canonicalURL.path))
    }

    @Test("Archive-safe orphan scanning protects attachments referenced in split ArchiveSnapshots")
    func archiveSafeOrphanScanningProtectsArchivedAttachments() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let activeSaved = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("active".utf8),
            suggestedName: "active.png",
            preferredExtension: "png",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        let archivedSaved = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("archived".utf8),
            suggestedName: "archived.pdf",
            preferredExtension: "pdf",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        let unusedSaved = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("unused".utf8),
            suggestedName: "unused.jpg",
            preferredExtension: "jpg",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )

        let archivedLink = store.formattedAttachmentLink(
            filename: archivedSaved.filename,
            displayLabel: archivedSaved.displayLabel,
            formatMode: .orgMode
        )
        store.updateBufferText("Old note \(archivedLink)", preferences: prefs)
        store.clearBufferWithAutoArchive(preferences: prefs)
        await store.waitForPendingLocalWrites()

        let activeLink = store.formattedAttachmentLink(
            filename: activeSaved.filename,
            displayLabel: activeSaved.displayLabel,
            formatMode: .markdown
        )
        store.updateBufferText("Current \(activeLink)", preferences: prefs)

        await store.refreshOrphanAttachmentsAsync()
        let orphanNames = Set(store.orphanAttachments.map(\.filename))
        #expect(orphanNames == Set([unusedSaved.filename]))
        #expect(store.orphanAttachmentsTotalBytes == Int64("unused".utf8.count))

        let deleted = await store.cleanUnusedAttachmentsAsync()
        #expect(deleted == 1)
        #expect(store.orphanAttachments.isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.documentIO.attachmentsDirectory.appendingPathComponent(activeSaved.filename).path))
        #expect(FileManager.default.fileExists(atPath: store.documentIO.attachmentsDirectory.appendingPathComponent(archivedSaved.filename).path))
        #expect(!FileManager.default.fileExists(atPath: store.documentIO.attachmentsDirectory.appendingPathComponent(unusedSaved.filename).path))
    }

    // MARK: - Sync Error Recovery, Concurrent Conflict Protection & Folder Sync Migration

    @Test("Recovers from SyncStatus.error on retry and protects concurrent local edits during sync conflict")
    func syncRecoversFromErrorAndProtectsConcurrentLocalEdits() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            store.stopLinkedFilePresenter()
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let syncFile = dir.appendingPathComponent("linked-scratch.md")
        try Data("Initial synced text".utf8).write(to: syncFile)

        store.updateBufferText("Initial synced text", preferences: prefs)
        try await store.completeLinkSyncFileAsync(
            url: syncFile,
            remoteText: "Initial synced text",
            choice: .keepLocalAndPush,
            preferences: prefs
        )
        #expect(store.syncState.status == .active)

        // 1. Simulate transient .error state — retry must recover cleanly to .active (no permanent latch!)
        store.syncState.status = .error
        store.syncState.lastErrorMessage = "Transient I/O error"
        try Data("Remote recovery update".utf8).write(to: syncFile)
        store.syncWithLinkedFile(preferences: prefs)

        for _ in 0..<80 {
            if store.syncState.status == .active && store.bufferText == "Remote recovery update" {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.syncState.status == .active)
        #expect(store.syncState.lastErrorMessage == nil)
        #expect(store.bufferText == "Remote recovery update")
        #expect(store.isLinkedFilePresenterRegisteredOrStarting == true)

        // 2. Concurrent local edit protection during conflict:
        //    Write a remote change with a FUTURE mtime, start sync, and edit locally while sync is in-flight.
        try Data("Remote future conflicting edit".utf8).write(to: syncFile)
        let futureDate = Date().addingTimeInterval(120)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: syncFile.path)

        store.syncWithLinkedFile(preferences: prefs)
        await Task.yield()
        store.updateBufferText("Live local typing must win", preferences: prefs)

        for _ in 0..<80 {
            if store.syncState.status == .conflictResolved {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        await store.waitForPendingLocalWrites()

        #expect(store.bufferText == "Live local typing must win")
        let remoteAfterConflict = try String(contentsOf: syncFile, encoding: .utf8)
        #expect(remoteAfterConflict == "Live local typing must win")
        #expect(store.archiveStore.snapshots.contains(where: { $0.reason == .syncConflictRemote }))

        await store.unlinkSyncFileAsync(preferences: prefs)
        #expect(store.syncState.status == .unlinked)
    }

    @Test("Migrates local attachments to linked sync folder without overwriting remote files and preserves on unlink")
    func migratesLocalAttachmentsToSyncFolderAndPreservesOnUnlink() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            store.stopLinkedFilePresenter()
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let syncFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-sync-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: syncFolder) }

        let localOnly = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("LOCAL-BYTES".utf8),
            suggestedName: "notes.pdf",
            preferredExtension: "pdf",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        let colliding = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("LOCAL-VERSION".utf8),
            suggestedName: "shared.png",
            preferredExtension: "png",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )

        let remoteAttachments = syncFolder.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteAttachments, withIntermediateDirectories: true)
        let remoteCollidingURL = remoteAttachments.appendingPathComponent(colliding.filename)
        try Data("REMOTE-AUTHORITATIVE".utf8).write(to: remoteCollidingURL)

        let link = store.formattedAttachmentLink(
            filename: localOnly.filename,
            displayLabel: localOnly.displayLabel,
            formatMode: .markdown
        )
        store.updateBufferText("Synced note \(link)", preferences: prefs)

        let probe = try await store.documentIO.makeFolderBookmarkAndProbeAsync(
            folderURL: syncFolder,
            preferredFormat: .markdown
        )
        #expect(probe.bufferFilename == "scratch.md")
        #expect(probe.existingText == nil)

        try await store.completeLinkSyncFolderAsync(
            url: syncFolder,
            filename: probe.bufferFilename,
            remoteText: "",
            choice: .keepLocalAndPush,
            preferences: prefs
        )

        #expect(store.syncState.effectiveTargetKind == .folder)
        #expect(store.syncState.folderBufferFilename == "scratch.md")
        #expect(FileManager.default.fileExists(atPath: syncFolder.appendingPathComponent("scratch.md").path))

        let migratedURL = remoteAttachments.appendingPathComponent(localOnly.filename)
        #expect((try Data(contentsOf: migratedURL)) == Data("LOCAL-BYTES".utf8))
        #expect((try Data(contentsOf: remoteCollidingURL)) == Data("REMOTE-AUTHORITATIVE".utf8))

        let folderOnly = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("FOLDER-ONLY-DATA".utf8),
            suggestedName: "diagram.png",
            preferredExtension: "png",
            folderBookmarkBase64: store.syncState.bookmarkDataBase64,
            isFolderSync: true
        )
        let localDiagramURL = store.documentIO.attachmentsDirectory.appendingPathComponent(folderOnly.filename)
        #expect(!FileManager.default.fileExists(atPath: localDiagramURL.path))

        let preserved = await store.documentIO.preserveFolderAttachmentsLocallyAsync(
            filenames: Set([folderOnly.filename]),
            folderBookmarkBase64: store.syncState.bookmarkDataBase64 ?? ""
        )
        #expect(preserved == 1)
        #expect((try Data(contentsOf: localDiagramURL)) == Data("FOLDER-ONLY-DATA".utf8))

        await store.unlinkSyncFileAsync(preferences: prefs)
    }

    @Test("Decodes legacy v1 ScratchbufSyncStateDocument without target_kind as .file")
    func decodesLegacySyncStateDocumentBackwardCompatibly() throws {
        let legacyJSON = """
        {
          "schema_version": 1,
          "status": "active",
          "updated_at": "2026-12-20T00:00:00.000Z",
          "bookmark_data_base64": "YWJj",
          "linked_filename": "scratch.md"
        }
        """
        let doc = try JSONDecoder().decode(ScratchbufSyncStateDocument.self, from: Data(legacyJSON.utf8))
        #expect(doc.targetKind == nil)
        #expect(doc.folderBufferFilename == nil)
        #expect(doc.effectiveTargetKind == .file)
        #expect(doc.isFolderSync == false)
    }

    // MARK: - CoreSpotlight Recency-First Chunking & Opt-Out

    @Test("Builds recency-first CoreSpotlight chunks keeping newest bottom notes and supports opt-out")
    func buildsRecencyFirstSpotlightChunksAndSupportsOptOut() async {
        #expect(ScratchbufSpotlightIndex.buildChunks(from: "   \n\t\n").isEmpty)

        // Recency-first: when > maxChunks sections exist, retains the bottom-most (newest) sections in order
        let manyHeadings = (1...25).map { "# Heading \($0)\nBody \($0)" }.joined(separator: "\n")
        let defaultChunks = ScratchbufSpotlightIndex.buildChunks(from: manyHeadings)
        #expect(defaultChunks.count == 20)
        #expect(defaultChunks.first?.title == "Heading 6")
        #expect(defaultChunks.last?.title == "Heading 25")

        let cappedFive = ScratchbufSpotlightIndex.buildChunks(from: manyHeadings, maxChunks: 5)
        #expect(cappedFive.count == 5)
        #expect(cappedFive.map(\.title) == ["Heading 21", "Heading 22", "Heading 23", "Heading 24", "Heading 25"])
        #expect(
            ScratchbufSpotlightIndex.chunkFingerprint(cappedFive)
                == ScratchbufSpotlightIndex.chunkFingerprint(cappedFive)
        )

        // Opt-out toggle persists and clears index cleanly + openSpotlightActivity clamps UTF-16 offset
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        store.updateBufferText("Hello\n# Section\nBody", preferences: prefs)
        store.setSpotlightIndexingEnabled(false, preferences: prefs)
        #expect(prefs.spotlightIndexingEnabled == false)
        store.setSpotlightIndexingEnabled(true, preferences: prefs)
        #expect(prefs.spotlightIndexingEnabled == true)

        let targetOffset = (store.bufferText as NSString).range(of: "# Section").location
        let revBeforeSpotlight = store.bufferRevision
        let foldRevBeforeSpotlight = store.foldRevision
        let validActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        validActivity.userInfo = [CSSearchableItemActivityIdentifier: "\(ScratchbufSpotlightIndex.itemIDPrefix)\(targetOffset)"]
        store.openSpotlightActivity(validActivity)
        #expect(store.requestedCursorLocation == targetOffset)
        #expect(store.shouldScrollToRequestedCursor == true)
        #expect(store.bufferRevision == revBeforeSpotlight)
        #expect(store.foldRevision == foldRevBeforeSpotlight + 1)

        let outOfBoundsActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        outOfBoundsActivity.userInfo = [CSSearchableItemActivityIdentifier: "\(ScratchbufSpotlightIndex.itemIDPrefix)99999"]
        store.openSpotlightActivity(outOfBoundsActivity)
        #expect(store.requestedCursorLocation == (store.bufferText as NSString).length)
        #expect(store.bufferRevision == revBeforeSpotlight)

        await store.waitForPendingLocalWrites()
    }

    // MARK: - Menu Bar Triggers & Global Collapse/Expand All

    @Test("Routes menu bar command triggers and unified Collapse/Expand All cleanly")
    func routesMenuBarCommandTriggersAndCollapseExpandAll() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        #expect(store.settingsTriggerID == 0)
        #expect(store.archivesTriggerID == 0)
        #expect(store.exportTriggerID == 0)

        store.requestOpenSettings()
        store.requestOpenArchives()
        store.requestExport() // empty buffer -> no-op
        #expect(store.settingsTriggerID == 1)
        #expect(store.archivesTriggerID == 1)
        #expect(store.exportTriggerID == 0)

        prefs.formatMode = .orgMode
        store.updateBufferText("* Project\nBody line\n* Second\nMore detail\n", preferences: prefs)
        store.requestExport()
        #expect(store.exportTriggerID == 1)
        #expect(store.hasFoldableHeadings == true)
        #expect(store.isAnyHeadingExpanded == true)

        store.collapseAllOrgHeadings(preferences: prefs)
        #expect(store.foldState.foldedHeadings.count == 2)
        #expect(store.isAnyHeadingExpanded == false)
        #expect(store.hiddenOrgLines(preferences: prefs) == Set([1, 3]))

        store.expandAllOrgHeadings(preferences: prefs)
        #expect(store.foldState.foldedHeadings.isEmpty)
        #expect(store.isAnyHeadingExpanded == true)
        #expect(store.hiddenOrgLines(preferences: prefs).isEmpty)

        await store.waitForPendingLocalWrites()
    }

    // MARK: - Heading Folding Toggle & Opt-In Calendar Handoff

    @Test("Disabling headingFoldingEnabled expands folded headings and clears foldable state; requestCalendarHandoff trims text")
    func disablesHeadingFoldingCleanlyAndTrimsCalendarHandoff() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .markdown
        store.updateBufferText("# Guide\n## Sub\nBody\n# End\n", preferences: prefs)
        #expect(store.hasFoldableHeadings == true)
        let rootHeading = store.analysis.headings[0]
        store.cycleFold(for: rootHeading, preferences: prefs)
        #expect(store.foldState.foldedHeadings.count == 1)
        #expect(store.hiddenHeadingLines(preferences: prefs) == Set([1, 2]))

        // Turning heading folding OFF must expand all folded headings and clear foldable/hidden state
        store.setHeadingFoldingEnabled(false, preferences: prefs)
        #expect(prefs.headingFoldingEnabled == false)
        #expect(store.foldState.foldedHeadings.isEmpty)
        #expect(store.hasFoldableHeadings == false)
        #expect(store.hiddenHeadingLines(preferences: prefs).isEmpty)

        // Re-enabling restores foldable state with headings expanded
        store.setHeadingFoldingEnabled(true, preferences: prefs)
        #expect(prefs.headingFoldingEnabled == true)
        #expect(store.hasFoldableHeadings == true)
        #expect(store.hiddenHeadingLines(preferences: prefs).isEmpty)

        // Calendar handoff ignores whitespace-only input and trims valid notes
        #expect(store.pendingCalendarDraftText == nil)
        store.requestCalendarHandoff(for: "   \n\t  ")
        #expect(store.pendingCalendarDraftText == nil)

        store.requestCalendarHandoff(for: "  Dentist tomorrow 2pm \n")
        #expect(store.pendingCalendarDraftText == "Dentist tomorrow 2pm")

        await store.waitForPendingLocalWrites()
    }

    // MARK: - v1.2.1 Fold Revision Stability, Async IPC Drain & Transferable Export

    @Test("foldRevision increments only on structural fold changes and never on cursor/scroll autosaves")
    func foldRevisionIgnoresCursorScrollAutosavesAndNonStructuralReconcile() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .markdown
        store.updateBufferText("# Section A\nBody A\n# Section B\nBody B\n", preferences: prefs)
        #expect(store.foldRevision == 0)
        #expect(store.hasFoldedHeadings == false)

        // Structural fold mutation bumps foldRevision & flips hasFoldedHeadings
        let sectionA = store.analysis.headings[0]
        store.cycleFold(for: sectionA, preferences: prefs)
        let revAfterFold = store.foldRevision
        #expect(revAfterFold == 1)
        #expect(store.hasFoldedHeadings == true)

        // Cursor/scroll updates & full autosave flush MUST NOT bump foldRevision
        store.updateLiveCursorAndScroll(location: 5, length: 0, scrollY: 142.5)
        store.commitLiveScrollAndCursorToFoldState()
        await store.flushPersistenceAsync(preferences: prefs)
        #expect(store.foldRevision == revAfterFold)

        // Editing text below the folded heading (no line shift) MUST NOT bump foldRevision
        store.updateBufferText("# Section A\nBody A\n# Section B\nBody B edited\n", preferences: prefs)
        #expect(store.foldRevision == revAfterFold)
        #expect(store.foldVisibility(for: store.analysis.headings[0]) == .folded)

        // Inserting a line ABOVE the folded heading shifts its lineIndex -> MUST bump foldRevision & rebind O(1) lookup
        store.updateBufferText("Preamble\n# Section A\nBody A\n# Section B\nBody B edited\n", preferences: prefs)
        #expect(store.foldRevision == revAfterFold + 1)
        #expect(store.analysis.headings[0].line == 1)
        #expect(store.foldVisibility(for: store.analysis.headings[0]) == .folded)

        // Expanding all clears folds and bumps foldRevision
        store.setAllFoldVisibilities(.expanded, preferences: prefs)
        #expect(store.hasFoldedHeadings == false)
        #expect(store.foldRevision == revAfterFold + 2)

        await store.waitForPendingLocalWrites()
    }

    @Test("ScratchbufExportDocument .exportingCondition matches .txt, .md, and .org cleanly")
    func exportDocumentTransfersUTF8AcrossSupportedContentTypes() async throws {
        let sample = "# Heading\n- [ ] Ship v1.2.2 — €42\n"
        let expected = Data(sample.utf8)

        let mdDoc = ScratchbufExportDocument(text: sample, format: .md)
        #expect(mdDoc.content == sample)
        #expect(mdDoc.text == sample)
        #expect(mdDoc.format == .md)
        #expect(try await mdDoc.exported(as: .scratchbufMarkdown) == expected)
        do {
            let data = try await mdDoc.exported(as: .scratchbufOrg)
            #expect(data.isEmpty, "Expected .md export document to reject .scratchbufOrg")
        } catch {
            // Expected: exportingCondition or format guard rejects .scratchbufOrg for format == .md
        }

        let orgDoc = ScratchbufExportDocument(text: sample, format: .org)
        #expect(orgDoc.format == .org)
        #expect(try await orgDoc.exported(as: .scratchbufOrg) == expected)
        do {
            let data = try await orgDoc.exported(as: .scratchbufMarkdown)
            #expect(data.isEmpty, "Expected .org export document to reject .scratchbufMarkdown")
        } catch {
            // Expected: exportingCondition or format guard rejects .scratchbufMarkdown for format == .org
        }

        let txtDoc = ScratchbufExportDocument(content: sample)
        #expect(txtDoc.format == .txt)
        #expect(try await txtDoc.exported(as: .plainText) == expected)
        do {
            let data = try await txtDoc.exported(as: .scratchbufMarkdown)
            #expect(data.isEmpty, "Expected .txt export document to reject .scratchbufMarkdown")
        } catch {
            // Expected: exportingCondition or format guard rejects .scratchbufMarkdown for format == .txt
        }
        do {
            let data = try await txtDoc.exported(as: .scratchbufOrg)
            #expect(data.isEmpty, "Expected .txt export document to reject .scratchbufOrg")
        } catch {
            // Expected: exportingCondition or format guard rejects .scratchbufOrg for format == .txt
        }
    }

    @Test("drainPendingIPCQueuesAsync drains appends and Quick Capture off MainActor without duplication")
    func drainsIPCQueuesAsyncWithoutDuplication() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let token = "async-ipc-\(UUID().uuidString)"
        #expect(ScratchbufIPCStore.enqueueAppend(PendingAppendItem(text: token, source: .siriIntent)) == true)
        ScratchbufIPCStore.markQuickCaptureRequested()

        let drained = await store.drainPendingIPCQueuesAsync(preferences: prefs)
        #expect(drained == 1)
        #expect(store.bufferText.contains(token))
        #expect(store.quickCaptureTriggerID == 1)

        await store.waitForPendingLocalWrites()
        let secondDrain = await store.drainPendingIPCQueuesAsync(preferences: prefs)
        #expect(secondDrain == 0)
        #expect(store.quickCaptureTriggerID == 1)
    }

    // MARK: - v1.2.2 Pending Widget Reload & Redundant Disk Write Skipping

    @Test("widgetReloadPending triggers reload on background after debounced save/theme change and skips idle reloads")
    func widgetReloadPendingTriggersOnBackgroundAndSkipsIdleReloads() async throws {
        let (store, prefs, dir, _, defaults) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        // Seed initial persisted buffer & IPC snapshot, then simulate a fresh cold launch.
        store.updateBufferText("Initial persisted note", preferences: prefs)
        await store.flushPersistenceAsync(preferences: prefs, reloadWidgets: true)
        #expect(store.widgetTimelineReloadCount == 1)

        let bufferURL = dir.appendingPathComponent("scratch.txt")
        let seededDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: seededDate], ofItemAtPath: bufferURL.path)

        let coldStore = ScratchbufStore(documentIO: ScratchbufDocumentIO(baseDirectory: dir))
        coldStore.reanalyze(preferences: prefs)

        // 1. Idle open -> background must NOT reload widgets and must NOT rewrite unchanged scratch.txt.
        await coldStore.flushPersistenceAsync(preferences: prefs, reloadWidgets: true)
        #expect(coldStore.widgetTimelineReloadCount == 0)
        let modAfterIdle = try FileManager.default.attributesOfItem(atPath: bufferURL.path)[.modificationDate] as? Date
        #expect(modAfterIdle == seededDate)

        // 2. Edit + 250ms debounced save (reloadWidgets: false) writes snapshot & marks reload pending without reloading yet.
        coldStore.updateBufferText("Edited note before background", preferences: prefs)
        await coldStore.flushPersistenceAsync(preferences: prefs, reloadWidgets: false)
        #expect(coldStore.widgetTimelineReloadCount == 0)

        let modAfterEdit = try FileManager.default.attributesOfItem(atPath: bufferURL.path)[.modificationDate] as? Date
        #expect(modAfterEdit != seededDate)
        let postEditDate = Date(timeIntervalSince1970: 1_700_000_500)
        try FileManager.default.setAttributes([.modificationDate: postEditDate], ofItemAtPath: bufferURL.path)

        // 3. Backgrounding (reloadWidgets: true) MUST consume widgetReloadPending & reload once without rewriting scratch.txt.
        await coldStore.flushPersistenceAsync(preferences: prefs, reloadWidgets: true)
        #expect(coldStore.widgetTimelineReloadCount == 1)
        let modAfterBg = try FileManager.default.attributesOfItem(atPath: bufferURL.path)[.modificationDate] as? Date
        #expect(modAfterBg == postEditDate)

        // 4. Subsequent idle backgrounding must NOT reload again.
        await coldStore.flushPersistenceAsync(preferences: prefs, reloadWidgets: true)
        #expect(coldStore.widgetTimelineReloadCount == 1)

        // 5. Theme change (reloadWidgets: false) re-arms widgetReloadPending so next backgrounding reloads once.
        let themedPrefs = ScratchbufPreferences(defaults: defaults)
        themedPrefs.themeID = .nord
        coldStore.publishKeychainSnapshot(preferences: themedPrefs, reloadWidgets: false)
        await coldStore.waitForPendingLocalWrites()
        #expect(coldStore.widgetTimelineReloadCount == 1)

        await coldStore.flushPersistenceAsync(preferences: themedPrefs, reloadWidgets: true)
        #expect(coldStore.widgetTimelineReloadCount == 2)
    }

    // MARK: - Track A Hardening Regressions (Archive & Clear Ordering, Spotlight, Staged Cleanup)

    @Test("ArchiveAndClearScratchIntent reflects clear while closed and partitions T1/T2/T3 appends in order")
    func archiveAndClearOrdersPreAndPostClearAppendsAndComposedReads() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.themeID = .nord
        store.updateBufferText("Initial buffer note", preferences: prefs)
        await store.flushPersistenceAsync(preferences: prefs, reloadWidgets: true)

        let t1Append = PendingAppendItem(
            text: "Buy milk",
            source: .siriIntent,
            createdAt: "2026-12-21T10:00:01.000Z"
        )
        let t2Clear = PendingArchiveAndClearCommand(
            createdAt: "2026-12-21T10:00:02.000Z"
        )
        let t3Append = PendingAppendItem(
            text: "Post-clear task",
            source: .siriIntent,
            createdAt: "2026-12-21T10:00:03.000Z"
        )

        #expect(ScratchbufIPCStore.enqueueAppend(t1Append) == true)
        #expect(ScratchbufIPCStore.enqueueArchiveAndClear(t2Clear) == true)

        // While app is closed after T2 clear (before T3), composed reads must reflect an empty buffer.
        #expect(ScratchbufIPCStore.composedFullBufferText() == "")
        let clearedPreview = ScratchbufIPCStore.composedPreviewItems()
        #expect(clearedPreview.items.isEmpty)
        #expect(clearedPreview.isEmpty == true)
        #expect(clearedPreview.themeID == .nord)

        // Enqueue T3 append after T2 clear: closed-app reads must show ONLY T3 (never pre-clear text or T1).
        #expect(ScratchbufIPCStore.enqueueAppend(t3Append) == true)
        #expect(ScratchbufIPCStore.composedFullBufferText() == "Post-clear task")
        let postClearPreview = ScratchbufIPCStore.composedPreviewItems()
        #expect(postClearPreview.items.map(\.text) == ["Post-clear task"])
        #expect(postClearPreview.isEmpty == false)

        // Async drain must archive ("Initial buffer note\n\nBuy milk"), clear, keep "Post-clear task",
        // and delete archive_and_clear.json + pending appends after persistence completes.
        let drained = await store.drainPendingIPCQueuesAsync(preferences: prefs)
        await store.waitForPendingLocalWrites()

        #expect(drained == 2)
        #expect(store.bufferText == "Post-clear task")
        #expect(store.archiveStore.snapshots.count == 1)
        let archived = store.archiveStore.snapshots[0]
        #expect(archived.reason == .clearBuffer)
        #expect(store.loadArchiveText(id: archived.id) == "Initial buffer note\n\nBuy milk")
        #expect(ScratchbufIPCStore.loadPendingArchiveAndClear() == nil)
        #expect(ScratchbufIPCStore.loadPendingAppends().items.isEmpty)
        #expect(ScratchbufIPCStore.composedFullBufferText() == "Post-clear task")

        // Verify synchronous drainPendingIPCQueues obeys the exact same T1/T2/T3 ordering and idempotency.
        let t4Append = PendingAppendItem(
            text: "Sync pre-clear",
            source: .shareExtension,
            createdAt: "2026-12-21T11:00:01.000Z"
        )
        let t5Clear = PendingArchiveAndClearCommand(
            createdAt: "2026-12-21T11:00:02.000Z"
        )
        let t6Append = PendingAppendItem(
            text: "Sync post-clear",
            source: .shareExtension,
            createdAt: "2026-12-21T11:00:03.000Z"
        )
        #expect(ScratchbufIPCStore.enqueueAppend(t4Append) == true)
        #expect(ScratchbufIPCStore.enqueueArchiveAndClear(t5Clear) == true)
        #expect(ScratchbufIPCStore.enqueueAppend(t6Append) == true)

        let syncDrainedFirst = store.drainPendingIPCQueues(preferences: prefs)
        let syncDrainedSecond = store.drainPendingIPCQueues(preferences: prefs)
        await store.waitForPendingLocalWrites()

        #expect(syncDrainedFirst == 2)
        #expect(syncDrainedSecond == 0)
        #expect(store.bufferText == "Sync post-clear")
        #expect(store.archiveStore.snapshots.count == 2)
        #expect(store.loadArchiveText(id: store.archiveStore.snapshots[0].id) == "Post-clear task\n\nSync pre-clear")
        #expect(ScratchbufIPCStore.loadPendingArchiveAndClear() == nil)
    }

    @Test("SpotlightIndexCoordinator clears lastIndexedFingerprint on mid-delete supersede and indexing errors")
    func spotlightCoordinatorReindexesOnEditUndoDuringDeleteAndRetriesAfterError() async {
        struct MockState: Sendable {
            var deleteCalls = 0
            var indexedBatches: [[ScratchbufSpotlightIndex.SectionChunk]] = []
            var failNextIndex = false
            var injectedUndo = false
        }

        struct MockSpotlightError: Error {}

        let state = OSAllocatedUnfairLock<MockState>(initialState: MockState())
        let coordinatorBox = OSAllocatedUnfairLock<SpotlightIndexCoordinator?>(initialState: nil)

        let coordinator = SpotlightIndexCoordinator(
            debounceDuration: .milliseconds(10),
            isIndexingAvailable: { true },
            deleteDomain: { _ in
                let shouldInjectUndo: Bool = state.withLock { s in
                    s.deleteCalls += 1
                    if s.deleteCalls == 2 && !s.injectedUndo {
                        s.injectedUndo = true
                        return true
                    }
                    return false
                }
                if shouldInjectUndo, let coord = coordinatorBox.withLock({ $0 }) {
                    // Simulate edit -> undo back to "alpha" while delete for "alpha\nbeta" is in-flight.
                    await coord.scheduleReindex(bufferText: "alpha", immediate: true)
                }
            },
            indexChunks: { chunks in
                let shouldFail: Bool = state.withLock { s in
                    if s.failNextIndex {
                        s.failNextIndex = false
                        return true
                    }
                    s.indexedBatches.append(chunks)
                    return false
                }
                if shouldFail {
                    throw MockSpotlightError()
                }
            }
        )
        coordinatorBox.withLock { $0 = coordinator }
        defer { coordinatorBox.withLock { $0 = nil } }

        // 1. Initial index of "alpha".
        let alphaFP = ScratchbufSpotlightIndex.chunkFingerprint(ScratchbufSpotlightIndex.buildChunks(from: "alpha"))
        await coordinator.scheduleReindex(bufferText: "alpha", immediate: true)
        await coordinator.waitForCurrentDrain()
        #expect(await coordinator.lastIndexedFingerprint == alphaFP)
        #expect(state.withLock { $0.indexedBatches.count } == 1)

        // 2. Edit to "alpha\nbeta" triggers delete #2, during which undo schedules "alpha".
        //    Because lastIndexedFingerprint was cleared on delete, "alpha" MUST be re-indexed (not skipped!).
        await coordinator.scheduleReindex(bufferText: "alpha\nbeta", immediate: true)
        await coordinator.waitForCurrentDrain()
        #expect(await coordinator.lastIndexedFingerprint == alphaFP)
        let batchesAfterUndo = state.withLock { $0.indexedBatches }
        #expect(batchesAfterUndo.count == 2)
        #expect(batchesAfterUndo.last?.first?.snippet == "alpha")

        // 3. Indexing error must leave lastIndexedFingerprint == nil so retrying the same text succeeds.
        state.withLock { $0.failNextIndex = true }
        await coordinator.scheduleReindex(bufferText: "gamma", immediate: true)
        await coordinator.waitForCurrentDrain()
        #expect(await coordinator.lastIndexedFingerprint == nil)

        let gammaFP = ScratchbufSpotlightIndex.chunkFingerprint(ScratchbufSpotlightIndex.buildChunks(from: "gamma"))
        await coordinator.scheduleReindex(bufferText: "gamma", immediate: true)
        await coordinator.waitForCurrentDrain()
        #expect(await coordinator.lastIndexedFingerprint == gammaFP)
        #expect(state.withLock { $0.indexedBatches.last?.first?.snippet } == "gamma")
    }

    @Test("Staged attachment overflow pruning and launch sweep remove orphaned files without touching live items")
    func stagedAttachmentPruningAndOrphanSweepCleanDiskCleanly() async throws {
        let (_, _, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        guard let stagedDir = ScratchbufIPCStore.stagedAttachmentsDirectoryURL() else {
            Issue.record("Expected stagedAttachmentsDirectoryURL")
            return
        }

        // 1. Enqueue maxPendingAttachments + 2 items so the oldest 2 are pruned along with their staged binaries.
        var stagedURLs: [URL] = []
        let total = ScratchbufBranding.maxPendingAttachments + 2
        for idx in 0..<total {
            let stagedName = String(format: "staged-%02d.bin", idx)
            let url = stagedDir.appendingPathComponent(stagedName)
            try Data("payload-\(idx)".utf8).write(to: url)
            stagedURLs.append(url)
            let ts = String(format: "2026-12-21T12:00:%02d.000Z", idx)
            let item = PendingAttachmentItem(
                id: String(format: "att-%02d", idx),
                stagedFilename: stagedName,
                originalFilename: "file-\(idx).bin",
                displayLabel: "file-\(idx).bin",
                byteCount: 10,
                createdAt: ts,
                isImage: false
            )
            #expect(ScratchbufIPCStore.enqueuePendingAttachment(item) == true)
        }

        #expect(ScratchbufIPCStore.loadPendingAttachments().count == ScratchbufBranding.maxPendingAttachments)
        #expect(!FileManager.default.fileExists(atPath: stagedURLs[0].path))
        #expect(!FileManager.default.fileExists(atPath: stagedURLs[1].path))
        #expect(FileManager.default.fileExists(atPath: stagedURLs[2].path))

        // 2. Sweep removes stale (> 5 min) unreferenced orphan, preserves fresh (< 5 min) orphan & live items.
        let now = Date()
        let staleOrphanURL = stagedDir.appendingPathComponent("orphan-stale.bin")
        try Data("stale".utf8).write(to: staleOrphanURL)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-600)],
            ofItemAtPath: staleOrphanURL.path
        )

        let freshOrphanURL = stagedDir.appendingPathComponent("orphan-fresh.bin")
        try Data("fresh".utf8).write(to: freshOrphanURL)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-30)],
            ofItemAtPath: freshOrphanURL.path
        )

        // Backdate a live pending attachment binary to > 10 minutes ago — sweep must NOT delete it!
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-900)],
            ofItemAtPath: stagedURLs[2].path
        )

        let removed = ScratchbufIPCStore.sweepOrphanedStagedAttachments(minAge: 300, now: now)
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: staleOrphanURL.path))
        #expect(FileManager.default.fileExists(atPath: freshOrphanURL.path))
        #expect(FileManager.default.fileExists(atPath: stagedURLs[2].path))
    }

    @Test("Biometric Lock clears full_buffer.txt mirror, redacts composedFullBufferText, and restores mirror on unlock")
    func biometricLockRedactsComposedBufferAndClearsFullBufferMirror() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        // 1. Unlocked state writes full_buffer.txt and exposes composedFullBufferText()
        store.updateBufferText("Top secret notes\n- [x] Done task", preferences: prefs)
        await store.flushPersistenceAsync(preferences: prefs, reloadWidgets: false)
        #expect(ScratchbufIPCStore.isPrivacyLocked == false)
        #expect(ScratchbufIPCStore.loadFullBufferMirror() == "Top secret notes\n- [x] Done task")
        #expect(ScratchbufIPCStore.composedFullBufferText().contains("Top secret notes"))

        // Also confirm completedTaskCount is gated on arrangeAndSweepTasksEnabled
        #expect(prefs.arrangeAndSweepTasksEnabled == false)
        #expect(store.completedTaskCount == 0)
        prefs.arrangeAndSweepTasksEnabled = true
        store.reanalyze(preferences: prefs)
        #expect(store.completedTaskCount == 1)

        // 2. Enabling Biometric Lock clears full_buffer.txt & redacts composedFullBufferText() even with pending appends
        store.setBiometricLockEnabled(true, preferences: prefs)
        await store.waitForPendingLocalWrites()
        #expect(ScratchbufIPCStore.isPrivacyLocked == true)
        #expect(ScratchbufIPCStore.loadFullBufferMirror() == nil)
        #expect(ScratchbufIPCStore.composedFullBufferText().isEmpty)

        #expect(ScratchbufIPCStore.enqueueAppend(PendingAppendItem(text: "Blind Siri note", source: .siriIntent)) == true)
        #expect(ScratchbufIPCStore.composedFullBufferText().isEmpty)

        // 3. Subsequent edits while locked must keep full_buffer.txt cleared
        store.updateBufferText("Top secret notes v2\n- [x] Done task", preferences: prefs)
        await store.flushPersistenceAsync(preferences: prefs, reloadWidgets: false)
        #expect(ScratchbufIPCStore.loadFullBufferMirror() == nil)
        #expect(ScratchbufIPCStore.composedFullBufferText().isEmpty)

        // 4. Disabling Biometric Lock immediately rewrites full_buffer.txt even at the same bufferRevision
        store.setBiometricLockEnabled(false, preferences: prefs)
        await store.waitForPendingLocalWrites()
        #expect(ScratchbufIPCStore.isPrivacyLocked == false)
        #expect(ScratchbufIPCStore.loadFullBufferMirror() == "Top secret notes v2\n- [x] Done task")
        #expect(ScratchbufIPCStore.composedFullBufferText().contains("Top secret notes v2"))
    }

    @Test("drainPendingAttachmentsAsync honors prependCapturesEnabled and dailyDateDividerEnabled")
    func drainPendingAttachmentsHonorsPrependAndDailyDivider() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.prependCapturesEnabled = true
        prefs.dailyDateDividerEnabled = true
        prefs.formatMode = .markdown
        store.updateBufferText("Older entry below", preferences: prefs)
        await store.waitForPendingLocalWrites()

        guard let stagedDir = ScratchbufIPCStore.stagedAttachmentsDirectoryURL() else {
            Issue.record("Expected stagedAttachmentsDirectoryURL")
            return
        }
        let stagedName = "staged-photo-\(UUID().uuidString).txt"
        let stagedURL = stagedDir.appendingPathComponent(stagedName)
        try Data("sample attachment payload".utf8).write(to: stagedURL)

        let item = PendingAttachmentItem(
            id: UUID().uuidString,
            stagedFilename: stagedName,
            originalFilename: "receipt.txt",
            displayLabel: "receipt.txt",
            byteCount: 25,
            createdAt: ScratchbufCodec.rfc3339UTC(),
            isImage: false
        )
        #expect(ScratchbufIPCStore.enqueuePendingAttachment(item) == true)

        let drained = await store.drainPendingAttachmentsAsync(preferences: prefs)
        #expect(drained == 1)

        let expectedHeading = ScratchbufBufferTools.dailyDateHeading(for: Date(), formatMode: .markdown)
        #expect(store.bufferText.hasPrefix(expectedHeading))
        let linkPos = (store.bufferText as NSString).range(of: "receipt.txt").location
        let olderPos = (store.bufferText as NSString).range(of: "Older entry below").location
        #expect(linkPos != NSNotFound)
        #expect(olderPos != NSNotFound)
        #expect(linkPos < olderPos)
        #expect(store.requestedCursorLocation == 0)
        #expect(store.liveCursorUTF16 == 0)
    }

    // MARK: - Audit 2 Regressions (hasHeadingsForJump, Peer Sync <-> iCloud/Widget Sync, Deferred IME Merge)

    @Test("hasHeadingsForJump tracks heading presence across format modes without spurious false flips")
    func hasHeadingsForJumpTracksPresenceAcrossModes() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .markdown
        store.updateBufferText("Plain text only", preferences: prefs)
        #expect(store.hasHeadingsForJump == false)

        store.updateBufferText("# Title\nBody line", preferences: prefs)
        #expect(store.hasHeadingsForJump == true)

        // Inserting newlines above the heading preserves hasHeadingsForJump == true
        store.updateBufferText("\n\n# Title\nBody line", preferences: prefs)
        #expect(store.hasHeadingsForJump == true)

        // Switching formatMode to .none disables headings for jump
        prefs.formatMode = .none
        store.reanalyze(preferences: prefs)
        #expect(store.hasHeadingsForJump == false)

        // Org mode headings
        prefs.formatMode = .orgMode
        store.updateBufferText("* Org Heading\nContent", preferences: prefs)
        #expect(store.hasHeadingsForJump == true)

        await store.waitForPendingLocalWrites()
    }

    @Test("applyPeerSyncedBufferText pushes to linked file without echoing onLocalBufferEdit, and linked-file pull notifies onLocalBufferEdit")
    func peerSyncAndLinkedFileBidirectionalPropagationWithoutEcho() async throws {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            store.stopLinkedFilePresenter()
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let syncFile = dir.appendingPathComponent("linked-peer-sync.md")
        try Data("Initial baseline".utf8).write(to: syncFile)

        store.updateBufferText("Initial baseline", preferences: prefs)
        try await store.completeLinkSyncFileAsync(
            url: syncFile,
            remoteText: "Initial baseline",
            choice: .keepLocalAndPush,
            preferences: prefs
        )
        #expect(store.syncState.status == .active)

        let notifiedEdits = OSAllocatedUnfairLock<[String]>(initialState: [])
        store.onLocalBufferEdit = { text in
            notifiedEdits.withLock { $0.append(text) }
        }

        // 1. Peer Sync update MUST NOT echo back to onLocalBufferEdit,
        //    and MUST push to the linked file while updating lastSyncedSHA256.
        store.applyPeerSyncedBufferText("Updated via Peer Sync", preferences: prefs)
        #expect(store.bufferText == "Updated via Peer Sync")
        #expect(notifiedEdits.withLock { $0.isEmpty })

        let expectedPeerSHA = ScratchbufCodec.sha256Hex("Updated via Peer Sync")
        for _ in 0..<80 {
            if store.syncState.lastSyncedSHA256 == expectedPeerSHA {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.syncState.lastSyncedSHA256 == expectedPeerSHA)
        #expect((try String(contentsOf: syncFile, encoding: .utf8)) == "Updated via Peer Sync")

        // 2. External linked-file (iCloud/Files) pull MUST notify onLocalBufferEdit so Peer Sync bumps localVV.
        try Data("Updated from iCloud Mac".utf8).write(to: syncFile)
        store.syncWithLinkedFile(preferences: prefs)
        for _ in 0..<80 {
            if store.bufferText == "Updated from iCloud Mac" {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.bufferText == "Updated from iCloud Mac")
        #expect(notifiedEdits.withLock { $0 } == ["Updated from iCloud Mac"])

        await store.waitForPendingLocalWrites()
        await store.unlinkSyncFileAsync(preferences: prefs)
    }

    @Test("applyDrainedCheckboxToggles fires onLocalBufferEdit so widget toggles propagate to Peer Sync")
    func drainedWidgetCheckboxToggleNotifiesPeerSync() async {
        let (store, prefs, dir, _, _) = makeIsolatedStore()
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        prefs.formatMode = .markdown
        let initial = "# Today\n- [ ] Buy coffee"
        store.updateBufferText(initial, preferences: prefs)
        await store.waitForPendingLocalWrites()

        let notifiedEdits = OSAllocatedUnfairLock<[String]>(initialState: [])
        store.onLocalBufferEdit = { text in
            notifiedEdits.withLock { $0.append(text) }
        }

        let toggle = PendingCheckboxToggle(
            lineIndex: 1,
            lineHash: ScratchbufCodec.checkboxLineHash(for: "- [ ] Buy coffee"),
            targetChecked: true
        )
        #expect(ScratchbufIPCStore.enqueueCheckboxToggle(toggle) == true)

        let drained = store.drainPendingCheckboxToggles(preferences: prefs)
        #expect(drained == 1)
        #expect(store.bufferText == "# Today\n- [x] Buy coffee")
        #expect(notifiedEdits.withLock { $0 } == ["# Today\n- [x] Buy coffee"])

        await store.waitForPendingLocalWrites()
    }

    #if canImport(UIKit)
    @Test("mergeDeferredUserDelta preserves concurrent Peer Sync edits when IME/dictation commits")
    func mergeDeferredUserDeltaPreservesConcurrentExternalEdits() {
        // 1. Peer Sync prepended a header while user was dictating at the end
        let base = "Line 1\nLine 2"
        let current = "Peer Header\nLine 1\nLine 2"
        let appended = ScratchEditorView.Coordinator.mergeDeferredUserDelta(
            rawRange: NSRange(location: (base as NSString).length, length: 0),
            replacement: "\n你好",
            into: current,
            fromBase: base
        )
        #expect(appended.mergedText == "Peer Header\nLine 1\nLine 2\n你好")
        #expect(appended.targetCaret == (appended.mergedText as NSString).length)

        // 2. Peer Sync modified a later line while user committed an earlier line
        let currentAfter = "Line 1\nLine 2 (peer)"
        let earlier = ScratchEditorView.Coordinator.mergeDeferredUserDelta(
            rawRange: NSRange(location: 6, length: 0),
            replacement: " local",
            into: currentAfter,
            fromBase: base
        )
        #expect(earlier.mergedText == "Line 1 local\nLine 2 (peer)")
        #expect(earlier.targetCaret == 12)

        // 3. Overlapping edits preserve both peer text and user's committed IME text
        let overlap = ScratchEditorView.Coordinator.mergeDeferredUserDelta(
            rawRange: NSRange(location: 0, length: 3),
            replacement: "def",
            into: "xyz",
            fromBase: "abc"
        )
        #expect(overlap.mergedText == "xyzdef")
        #expect(overlap.targetCaret == 6)
    }
    #endif
}
