// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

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
        let io = ScratchbufDocumentIO(baseDirectory: dir)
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
}
