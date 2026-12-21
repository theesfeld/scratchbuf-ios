// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import CoreSpotlight
import Foundation
import Testing
@testable import ScratchbufApp

@Suite("ScratchbufStore Persistence, Archives, Org Folding & IPC")
@MainActor
struct ScratchbufStoreTests {
    private func makeIsolatedStore() -> (store: ScratchbufStore, prefs: ScratchbufPreferences, dir: URL, defaults: UserDefaults) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suiteName = "com.theesfeld.scratchbuf.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let prefs = ScratchbufPreferences(defaults: defaults)
        let qlDir = dir.appendingPathComponent("ql-preview", isDirectory: true)
        let io = ScratchbufDocumentIO(baseDirectory: dir, quickLookStagingDirectory: qlDir)
        let store = ScratchbufStore(documentIO: io)
        return (store, prefs, dir, defaults)
    }

    @Test("Auto-archives buffer on clear and restores cleanly on undo")
    func clearAutoArchivesAndUndoes() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        store.updateBufferText("Important note\n5+5=", preferences: prefs)
        store.clearBufferWithAutoArchive(preferences: prefs)

        #expect(store.bufferText.isEmpty)
        #expect(store.archiveStore.snapshots.count == 1)
        #expect(store.archiveStore.snapshots[0].reason == .clearBuffer)
        #expect(store.archiveStore.snapshots[0].content == "Important note\n5+5=")

        store.undoLastClear(preferences: prefs)
        #expect(store.bufferText == "Important note\n5+5=")
    }

    @Test("Enforces 50-snapshot FIFO cap with prunedCount accounting")
    func archiveEnforcesFIFOCap() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        for i in 1...55 {
            _ = store.saveArchiveSnapshot(
                content: "Snapshot #\(i)",
                reason: .clearBuffer,
                preferences: prefs
            )
        }
        #expect(store.archiveStore.snapshots.count == ScratchbufBranding.maxArchives)
        #expect(store.archiveStore.prunedCount == 5)
        #expect(store.archiveStore.snapshots.first?.content == "Snapshot #55")
    }

    @Test("Commits inline ghost math with exact UTF-16 offset across emoji")
    func commitsGhostMathCleanly() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        store.updateBufferText("☕️ 12 * 4=", preferences: prefs)
        #expect(store.analysis.ghosts.count == 1)
        let ghost = store.analysis.ghosts[0]
        let newCaret = store.commitGhost(ghost, appendNewline: true, preferences: prefs)

        #expect(store.bufferText == "☕️ 12 * 4= 48\n")
        #expect(newCaret == (store.bufferText as NSString).length)
    }

    @Test("Toggles Markdown checkboxes and Org task keywords in place")
    func togglesCheckboxes() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        store.updateBufferText("- [ ] Buy milk", preferences: prefs)
        #expect(store.analysis.checkboxes.count == 1)
        let ok = store.toggleCheckbox(store.analysis.checkboxes[0], preferences: prefs)
        #expect(ok)
        #expect(store.bufferText == "- [x] Buy milk")
    }

    @Test("Cycles Org fold visibility and hides expected subtree lines")
    func cyclesOrgFoldVisibility() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        prefs.orgModeEnabled = true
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
    }

    @Test("VisibleProjection never aliases hidden Org lines onto adjacent visible lines")
    func visibleProjectionRespectsStrictBoundaries() {
        let raw = "* A\nHidden 1\nHidden 2\n* B\n"
        let proj = VisibleProjection.build(rawText: raw, hiddenLines: Set([1, 2]))
        #expect(proj.visibleText == "* A\n* B\n")
        // Start of hidden line 1 (offset 4) must NOT map to a visible point
        #expect(proj.rawToVisible(4, isEndBound: false) == nil)
        // Start of visible "* B\n" in visibleText is offset 4; must map to raw start of "* B\n" (22), NOT hidden line 1 (4)!
        let rawOffsetForB = (raw as NSString).range(of: "* B").location
        #expect(proj.visibleToRawOffset(4) == rawOffsetForB)
    }

    @Test("Defaults to local-only persistence with iCloud/Files sync OFF, Markdown ON, Org-Mode OFF")
    func verifiesLockedProductDefaults() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(prefs.formatMode == .markdown)
        #expect(prefs.markdownEnabled == true)
        #expect(prefs.orgModeEnabled == false)
        #expect(prefs.ghostMathEnabled == true)
        #expect(prefs.icloudSyncEnabled == false)

        // Switching to Org-Mode automatically disables Markdown (strictly mutually exclusive)
        prefs.formatMode = .orgMode
        #expect(prefs.orgModeEnabled == true)
        #expect(prefs.markdownEnabled == false)

        // Switching to None disables both
        prefs.formatMode = .none
        #expect(prefs.orgModeEnabled == false)
        #expect(prefs.markdownEnabled == false)
        prefs.formatMode = .markdown

        store.updateBufferText("Local persistent note", preferences: prefs)
        store.flushPersistence(preferences: prefs)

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
    func resolvesExportDefaultFileExtension() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        prefs.formatMode = .markdown
        #expect(store.exportDefaultFileExtension(for: prefs) == ".md")
        #expect(store.exportDefaultFormat(for: prefs) == .md)

        prefs.formatMode = .orgMode
        #expect(store.exportDefaultFileExtension(for: prefs) == ".org")
        #expect(store.exportDefaultFormat(for: prefs) == .org)

        prefs.formatMode = .none
        #expect(store.exportDefaultFileExtension(for: prefs) == ".txt")
        #expect(store.exportDefaultFormat(for: prefs) == .txt)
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

    #if DEBUG
    @Test("Auto-archives existing buffer when handling DEBUG scratchbuf://load deep link")
    func debugLoadDeepLinkAutoArchivesPreviousBuffer() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        store.updateBufferText("Existing note before load", preferences: prefs)
        let url = URL(string: "scratchbuf://load?theme=nord&org=0&b64=NSs1PQ")!
        store.handleDeepLink(url, preferences: prefs)

        #expect(store.bufferText == "5+5=")
        #expect(prefs.themeID == .nord)
        #expect(store.archiveStore.snapshots.count == 1)
        #expect(store.archiveStore.snapshots[0].reason == .importReplace)
        #expect(store.archiveStore.snapshots[0].content == "Existing note before load")
    }
    #endif

    @Test("Drains Keychain pending appends once without duplication")
    func drainsPendingAppendsOnce() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let unique = "shared-\(UUID().uuidString)"
        let item = PendingAppendItem(text: unique, source: .shareExtension)
        let saved = ScratchbufKeychainStore.enqueueAppend(item)
        #expect(saved)

        let firstDrain = store.drainKeychainAppendQueue(preferences: prefs)
        #expect(firstDrain >= 1)
        #expect(store.bufferText.contains(unique))

        let secondDrain = store.drainKeychainAppendQueue(preferences: prefs)
        #expect(secondDrain == 0)
    }

    // MARK: - Attachments & Folder Sync Tests

    @Test("Rejects path-traversal, invalid characters, hidden files, and oversized attachment filenames")
    func rejectsInvalidAttachmentFilenames() async {
        let (store, _, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(ScratchbufDocumentIO.isValidAttachmentFilename("2026-12-21-1430-photo.heic") == true)
        #expect(ScratchbufDocumentIO.isValidAttachmentFilename("2026-12-21-invoice_final-2.pdf") == true)
        #expect(ScratchbufDocumentIO.isValidAttachmentFilename(String(repeating: "a", count: 128)) == true)

        let invalidNames = [
            "",
            ".",
            "..",
            ".DS_Store",
            ".hidden.png",
            "../secret.txt",
            "sub/photo.png",
            "sub\\photo.png",
            "foo..bar.png",
            "photo with space.png",
            "photo%2Fslash.png",
            "null\0byte.png",
            "emoji-📸.png",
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

    @Test("Sanitizes unnamed photo and named file attachment filenames and display labels")
    func sanitizesAttachmentFilenamesAndLabels() {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 21
        comps.hour = 14
        comps.minute = 30
        let fixedDate = Calendar.current.date(from: comps) ?? Date()

        let photo = ScratchbufDocumentIO.sanitizeAttachmentFilename(
            suggestedName: nil,
            fileExtension: "HEIC",
            date: fixedDate
        )
        #expect(photo.filename == "2026-12-21-1430-photo.heic")
        #expect(photo.displayLabel == "photo 14:30")
        #expect(ScratchbufDocumentIO.isValidAttachmentFilename(photo.filename))

        let named = ScratchbufDocumentIO.sanitizeAttachmentFilename(
            suggestedName: "Q4 [Draft] (Final)\n.pdf",
            fileExtension: "pdf",
            date: fixedDate
        )
        #expect(named.filename == "2026-12-21-Q4-Draft-Final.pdf")
        #expect(!named.displayLabel.contains("["))
        #expect(!named.displayLabel.contains("]"))
        #expect(!named.displayLabel.contains("("))
        #expect(!named.displayLabel.contains(")"))
        #expect(!named.displayLabel.contains("\n"))
        #expect(ScratchbufDocumentIO.isValidAttachmentFilename(named.filename))
    }

    @Test("Formats attachment links cleanly for Markdown, Org-Mode, and Plain Text modes")
    func formatsAttachmentLinksPerMode() {
        let (store, _, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let filename = "2026-12-21-1430-photo.heic"
        let label = "photo 14:30"

        #expect(
            store.formattedAttachmentLink(filename: filename, displayLabel: label, formatMode: .markdown)
                == "[photo 14:30](attachments/2026-12-21-1430-photo.heic)"
        )
        #expect(
            store.formattedAttachmentLink(filename: filename, displayLabel: label, formatMode: .orgMode)
                == "[[file:attachments/2026-12-21-1430-photo.heic][photo 14:30]]"
        )
        #expect(
            store.formattedAttachmentLink(filename: filename, displayLabel: label, formatMode: .none)
                == "attachments/2026-12-21-1430-photo.heic"
        )
    }

    @Test("Saves local attachment, resolves collisions, stages QuickLook cache, cleans up cache, and deletes file + link")
    func localAttachmentSaveStageCacheCleanupAndDelete() async throws {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data("PDF-BYTES-12345".utf8)
        let first = try await store.documentIO.saveAttachmentDataAsync(
            data: payload,
            suggestedName: "invoice.pdf",
            preferredExtension: "pdf",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        #expect(first.filename.hasSuffix("-invoice.pdf"))
        #expect(first.displayLabel == "invoice.pdf")
        #expect(first.byteCount == Int64(payload.count))

        // Collision on identical name produces `-2` suffix without overwriting the first file
        let second = try await store.documentIO.saveAttachmentDataAsync(
            data: Data("SECOND-PDF".utf8),
            suggestedName: "invoice.pdf",
            preferredExtension: "pdf",
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        #expect(second.filename != first.filename)
        #expect(second.filename.hasSuffix("-invoice-2.pdf"))

        // Stage for QuickLook into `<Caches>/ql-preview/<filename>`
        let stagedURL = try await store.documentIO.stageAttachmentForPreviewAsync(
            filename: first.filename,
            folderBookmarkBase64: nil,
            isFolderSync: false
        )
        #expect(stagedURL.lastPathComponent == first.filename)
        #expect(FileManager.default.fileExists(atPath: stagedURL.path))
        #expect((try Data(contentsOf: stagedURL)) == payload)

        // Dismiss preview clears QuickLook staging cache while keeping canonical file intact
        store.previewAttachmentURL = stagedURL
        store.dismissAttachmentPreview()
        #expect(store.previewAttachmentURL == nil)
        #expect(!FileManager.default.fileExists(atPath: stagedURL.path))
        let canonicalURL = store.documentIO.attachmentsDirectory.appendingPathComponent(first.filename)
        #expect(FileManager.default.fileExists(atPath: canonicalURL.path))

        // Confirm delete removes both the canonical file and the link in bufferText
        let link = store.formattedAttachmentLink(
            filename: first.filename,
            displayLabel: first.displayLabel,
            formatMode: .markdown
        )
        store.updateBufferText("Header\n\(link)\nFooter", preferences: prefs)
        store.requestDeleteAttachment(filename: first.filename)
        #expect(store.pendingDeleteAttachmentFilename == first.filename)
        await store.confirmDeleteAttachmentAsync(preferences: prefs)

        #expect(store.pendingDeleteAttachmentFilename == nil)
        #expect(!FileManager.default.fileExists(atPath: canonicalURL.path))
        #expect(store.bufferText == "Header\nFooter")
    }

    @Test("Archive-safe orphan scanning protects attachments referenced in ArchiveSnapshots")
    func archiveSafeOrphanScanningProtectsArchivedAttachments() async throws {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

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

        // Put archived attachment in buffer, then clear buffer so it lives ONLY in ArchiveSnapshot
        let archivedLink = store.formattedAttachmentLink(
            filename: archivedSaved.filename,
            displayLabel: archivedSaved.displayLabel,
            formatMode: .orgMode
        )
        store.updateBufferText("Old note \(archivedLink)", preferences: prefs)
        store.clearBufferWithAutoArchive(preferences: prefs)

        // Put active attachment in current buffer; leave unusedSaved unreferenced everywhere
        let activeLink = store.formattedAttachmentLink(
            filename: activeSaved.filename,
            displayLabel: activeSaved.displayLabel,
            formatMode: .markdown
        )
        store.updateBufferText("Current \(activeLink)", preferences: prefs)

        await store.refreshOrphanAttachmentsAsync()
        let orphanNames = Set(store.orphanAttachments.map(\.filename))
        #expect(orphanNames == Set([unusedSaved.filename]))
        #expect(!orphanNames.contains(activeSaved.filename))
        #expect(!orphanNames.contains(archivedSaved.filename))

        // Clean unused deletes ONLY unusedSaved; active & archived files stay untouched on disk
        let deleted = await store.cleanUnusedAttachmentsAsync()
        #expect(deleted == 1)
        #expect(store.orphanAttachments.isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.documentIO.attachmentsDirectory.appendingPathComponent(activeSaved.filename).path))
        #expect(FileManager.default.fileExists(atPath: store.documentIO.attachmentsDirectory.appendingPathComponent(archivedSaved.filename).path))
        #expect(!FileManager.default.fileExists(atPath: store.documentIO.attachmentsDirectory.appendingPathComponent(unusedSaved.filename).path))
    }

    @Test("Migrates local attachments to linked sync folder without overwriting remote files and preserves on unlink")
    func migratesLocalAttachmentsToSyncFolderAndPreservesOnUnlink() async throws {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let syncFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-sync-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: syncFolder) }

        // Save two local attachments before linking folder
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

        // Pre-populate remote folder with a file sharing `colliding.filename` (must NOT be overwritten!)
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

        // Probe folder & link it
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

        // `localOnly` was migrated; `colliding` kept its remote bytes untouched
        let migratedURL = remoteAttachments.appendingPathComponent(localOnly.filename)
        #expect(FileManager.default.fileExists(atPath: migratedURL.path))
        #expect((try Data(contentsOf: migratedURL)) == Data("LOCAL-BYTES".utf8))
        #expect((try Data(contentsOf: remoteCollidingURL)) == Data("REMOTE-AUTHORITATIVE".utf8))

        // Add a folder-only attachment while linked, remove it from local, and verify preserveFolderAttachmentsLocallyAsync restores it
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

    // MARK: - CoreSpotlight & Interactive Widget Checkbox Tests

    @Test("Builds CoreSpotlight chunks for Markdown/Org headings & paragraphs with exact UTF-16 offsets and maxChunks cap")
    func buildsSpotlightChunksWithExactUTF16OffsetsAndMaxCap() {
        #expect(ScratchbufSpotlightIndex.buildChunks(from: "   \n\t\n").isEmpty)

        let text = """
        🚀 Intro paragraph line 1
        Intro line 2
        Intro line 3
        Intro line 4
        Intro line 5
        Intro line 6

        Second paragraph after six lines
        # Launch Plan
        Ship checklist items
        ## Risks & Mitigations
        Keep local-only default
        * Org Sprint
        ** Subtask Details
        Done criteria
        """
        let ns = text as NSString
        let chunks = ScratchbufSpotlightIndex.buildChunks(from: text)
        #expect(chunks.count == 6)

        #expect(chunks[0].utf16Offset == 0)
        #expect(chunks[0].title.hasPrefix("*scratch* · 🚀 Intro"))

        #expect(chunks[1].utf16Offset == ns.range(of: "Second paragraph").location)
        #expect(chunks[1].title == "*scratch* · Second paragraph after six lines")

        #expect(chunks[2].utf16Offset == ns.range(of: "# Launch Plan").location)
        #expect(chunks[2].title == "Launch Plan")
        #expect(chunks[2].snippet.contains("Ship checklist items"))

        #expect(chunks[3].utf16Offset == ns.range(of: "## Risks & Mitigations").location)
        #expect(chunks[3].title == "Risks & Mitigations")

        #expect(chunks[4].utf16Offset == ns.range(of: "* Org Sprint").location)
        #expect(chunks[4].title == "Org Sprint")

        #expect(chunks[5].utf16Offset == ns.range(of: "** Subtask Details").location)
        #expect(chunks[5].title == "Subtask Details")
        #expect(chunks[5].snippet.contains("Done criteria"))

        // Enforces both default cap (20) and explicit maxChunks cap
        let manyHeadings = (1...25).map { "# Heading \($0)\nBody \($0)" }.joined(separator: "\n")
        #expect(ScratchbufSpotlightIndex.buildChunks(from: manyHeadings).count == 20)
        #expect(ScratchbufSpotlightIndex.buildChunks(from: manyHeadings, maxChunks: 5).count == 5)

        // openSpotlightActivity parses and clamps UTF-16 offset safely
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.updateBufferText("Hello\n# Section\nBody", preferences: prefs)
        let targetOffset = (store.bufferText as NSString).range(of: "# Section").location

        let validActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        validActivity.userInfo = [CSSearchableItemActivityIdentifier: "\(ScratchbufSpotlightIndex.itemIDPrefix)\(targetOffset)"]
        store.openSpotlightActivity(validActivity)
        #expect(store.requestedCursorLocation == targetOffset)
        #expect(store.shouldScrollToRequestedCursor == true)

        let outOfBoundsActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        outOfBoundsActivity.userInfo = [CSSearchableItemActivityIdentifier: "\(ScratchbufSpotlightIndex.itemIDPrefix)99999"]
        store.openSpotlightActivity(outOfBoundsActivity)
        #expect(store.requestedCursorLocation == (store.bufferText as NSString).length)
        #expect(store.shouldScrollToRequestedCursor == true)
    }

    @Test("Applies pending widget checkbox toggles with FIFO double-toggle advancement and stale-hash rejection")
    func appliesPendingCheckboxTogglesWithDoubleToggleAndStaleHashRejection() {
        let original = """
        # Groceries
        - [ ] Buy milk
          - [x] Buy bread
        * [ ] Pick up coffee
        """
        let lines = original.components(separatedBy: "\n")

        // 1. Single matching toggle
        let toggleMilkCheck = PendingCheckboxToggle(
            lineIndex: 1,
            lineHash: ScratchbufCodec.fnv1a64Hex(lines[1]),
            targetChecked: true
        )
        let single = ScratchbufStore.applyPendingCheckboxToggles([toggleMilkCheck], to: original)
        #expect(single.appliedCount == 1)
        #expect(single.updatedText.components(separatedBy: "\n")[1] == "- [x] Buy milk")

        // 2. Rapid double-toggle (FIFO hash advances from unchecked -> checked -> unchecked)
        let toggleMilkUncheck = PendingCheckboxToggle(
            lineIndex: 1,
            lineHash: ScratchbufCodec.fnv1a64Hex("- [x] Buy milk"),
            targetChecked: false
        )
        let doubleToggle = ScratchbufStore.applyPendingCheckboxToggles(
            [toggleMilkCheck, toggleMilkUncheck],
            to: original
        )
        #expect(doubleToggle.appliedCount == 2)
        #expect(doubleToggle.updatedText == original)

        // 3. Stale hash rejection when the user edited the line before returning to the app
        let edited = original.replacingOccurrences(of: "- [ ] Buy milk", with: "- [ ] Buy oat milk")
        let staleResult = ScratchbufStore.applyPendingCheckboxToggles([toggleMilkCheck], to: edited)
        #expect(staleResult.appliedCount == 0)
        #expect(staleResult.updatedText == edited)

        // 4. Out-of-bounds line index and non-checkbox lines are safely ignored
        let outOfBounds = PendingCheckboxToggle(
            lineIndex: 99,
            lineHash: ScratchbufCodec.fnv1a64Hex("- [ ] Phantom"),
            targetChecked: true
        )
        let nonCheckbox = PendingCheckboxToggle(
            lineIndex: 0,
            lineHash: ScratchbufCodec.fnv1a64Hex(lines[0]),
            targetChecked: true
        )
        let ignored = ScratchbufStore.applyPendingCheckboxToggles([outOfBounds, nonCheckbox], to: original)
        #expect(ignored.appliedCount == 0)
        #expect(ignored.updatedText == original)
    }

    @Test("Composes widget preview items with optimistic checkbox toggles matching app drain identically")
    func composesWidgetPreviewItemsMatchingAppDrain() {
        let buffer = """
        # Tasks

        - [ ] First task
        - [x] Second task

          - [ ] Indented task
        Plain note line
        """
        let rawLines = buffer.components(separatedBy: "\n")
        let indexedNonEmpty = rawLines.enumerated().compactMap { idx, line -> (Int, String)? in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return (idx, line)
        }
        let tailItems = indexedNonEmpty.map { idx, line in
            SharedPreviewLine(lineIndex: idx, rawLine: line)
        }
        let snapshot = SharedBufferSnapshot(
            tailLines: indexedNonEmpty.map(\.1),
            tailLineItems: tailItems,
            totalLineCount: rawLines.count,
            themeID: .tokyoNight,
            oledBlack: false,
            isEmpty: false
        )

        // Mix of single flip (line 2), rapid double-toggle (line 3), indented flip (line 5), and stale toggle
        let toggles: [PendingCheckboxToggle] = [
            PendingCheckboxToggle(
                lineIndex: 2,
                lineHash: ScratchbufCodec.fnv1a64Hex(rawLines[2]),
                targetChecked: true
            ),
            PendingCheckboxToggle(
                lineIndex: 3,
                lineHash: ScratchbufCodec.fnv1a64Hex(rawLines[3]),
                targetChecked: false
            ),
            PendingCheckboxToggle(
                lineIndex: 3,
                lineHash: ScratchbufCodec.fnv1a64Hex("- [ ] Second task"),
                targetChecked: true
            ),
            PendingCheckboxToggle(
                lineIndex: 5,
                lineHash: ScratchbufCodec.fnv1a64Hex(rawLines[5]),
                targetChecked: true
            ),
            PendingCheckboxToggle(
                lineIndex: 2,
                lineHash: "deadbeef00000000",
                targetChecked: false
            ),
        ]

        let widgetComposed = ScratchbufKeychainStore.composePreviewItems(
            snapshot: snapshot,
            pendingAppends: [],
            pendingToggles: toggles,
            maxLines: 24
        )
        let appDrained = ScratchbufStore.applyPendingCheckboxToggles(toggles, to: buffer)
        let drainedLines = appDrained.updatedText.components(separatedBy: "\n")

        #expect(appDrained.appliedCount == 4)
        #expect(widgetComposed.items.count == tailItems.count)

        for item in widgetComposed.items {
            let expectedLine = drainedLines[item.lineIndex]
            #expect(item.text == expectedLine)
            #expect(item.lineHash == ScratchbufCodec.fnv1a64Hex(expectedLine))
            #expect(item.checkboxState == ScratchbufCodec.parseCheckboxLine(expectedLine)?.checked)
        }
    }

    @Test("Routes menu bar command triggers and Org Collapse/Expand All cleanly")
    func routesMenuBarCommandTriggersAndOrgCollapseExpandAll() {
        let (store, prefs, dir, _) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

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
        #expect(store.hasFoldableOrgHeadings == true)

        store.collapseAllOrgHeadings(preferences: prefs)
        #expect(store.foldState.foldedHeadings.count == 2)
        #expect(store.hiddenOrgLines(preferences: prefs) == Set([1, 3]))

        store.expandAllOrgHeadings(preferences: prefs)
        #expect(store.foldState.foldedHeadings.isEmpty)
        #expect(store.hiddenOrgLines(preferences: prefs).isEmpty)
    }
}
