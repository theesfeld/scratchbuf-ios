// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit

/// Thin SwiftUI bridge (`UIViewRepresentable` + `Coordinator` shell) coordinating TextKit 2 editing,
/// compact delta undo, centralized auto-unfold safety, and delegated Editor modules.
public struct ScratchEditorView: UIViewRepresentable {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let haptics: HapticsEngine
    let onHardwareShortcut: @MainActor (String) -> Void

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        haptics: HapticsEngine,
        onHardwareShortcut: @escaping @MainActor (String) -> Void
    ) {
        self.store = store
        self.preferences = preferences
        self.palette = palette
        self.haptics = haptics
        self.onHardwareShortcut = onHardwareShortcut
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(store: store, preferences: preferences, haptics: haptics, onHardwareShortcut: onHardwareShortcut)
    }

    public func makeUIView(context: Context) -> ScratchUITextView {
        let tv = ScratchUITextView()
        let coord = context.coordinator
        tv.delegate = coord
        tv.textDropDelegate = coord
        tv.markdownEnabled = preferences.markdownEnabled
        tv.orgModeEnabled = preferences.orgModeEnabled
        tv.headingFoldingEnabled = preferences.headingFoldingEnabled
        tv.onPlainTextPasteRequest = { [weak coord, weak tv] text in if let tv { coord?.insertText(text, into: tv) } }
        tv.onTransferItemsPasteRequest = { [weak coord, weak tv] items in
            guard let tv else { items.forEach { $0.cleanupStagedFileIfNeeded() }; return }
            coord?.handleIncomingTransferItems(items, dropVisibleOffset: nil, in: tv)
        }
        tv.onAttachmentError = { [weak store] msg in store?.showToast(msg, isError: true) }
        tv.onEmptyClipboardPaste = { [weak store] in store?.showToast("Clipboard has nothing to paste") }
        tv.onHardwareShortcut = { [weak coord, weak tv] action in if let tv { coord?.handleHardwareShortcut(action, textView: tv) } }
        tv.onLayoutWidthChanged = { [weak coord, weak tv] in if let tv { coord?.refreshOverlays(in: tv, force: true) } }
        tv.onContentSizeCategoryChanged = { [weak coord, weak tv] in if let tv { coord?.handleContentSizeCategoryChanged(in: tv) } }
        tv.onFirstValidLayout = { [weak coord, weak tv] in if let tv { coord?.handleFirstValidLayout(in: tv) } }

        let bar = KeyboardAccessoryBar(
            callbacks: KeyboardAccessoryBar.Callbacks(
                onInsertEquals: { [weak coord, weak tv] in if let tv { coord?.insertText("=", into: tv) } },
                onInsertTab: { [weak coord, weak tv] in if let tv { coord?.indentSelectedLines(in: tv) } },
                onOutdent: { [weak coord, weak tv] in if let tv { coord?.outdentSelectedLines(in: tv) } },
                onInsertOrgHeading: { [weak coord, weak tv] in if let tv { coord?.promoteOrInsertOrgHeading(in: tv) } },
                onCycleOrgTodo: { [weak coord, weak tv] in if let tv { coord?.cycleOrgTodoOnCurrentLine(in: tv) } },
                onInsertCheckbox: { [weak coord, weak tv] in if let tv { coord?.insertOrToggleCheckbox(in: tv) } },
                onCycleFold: { [weak coord, weak tv] in if let tv { coord?.cycleHeadingFoldAtCaret(in: tv) } },
                onUndo: { [weak tv] in tv?.undoManager?.undo() },
                onRedo: { [weak tv] in tv?.undoManager?.redo() },
                onDismissKeyboard: { [weak tv] in tv?.resignFirstResponder() }
            ),
            pasteTarget: tv
        )
        coord.ownedAccessoryBar = bar
        tv.inputAccessoryView = preferences.keyboardToolbarEnabled ? bar : nil
        coord.textView = tv

        let tapGR = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleCheckboxTap(_:)))
        tapGR.cancelsTouchesInView = true
        tapGR.delegate = coord
        tv.addGestureRecognizer(tapGR)

        coord.applyAll(to: tv, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
        return tv
    }

    public func updateUIView(_ uiView: ScratchUITextView, context: Context) {
        context.coordinator.store = store
        context.coordinator.preferences = preferences
        context.coordinator.palette = palette
        context.coordinator.applyAll(to: uiView, palette: palette, forceTextSync: false, allowExternalUndoRegistration: true)
    }

    public static func dismantleUIView(_ uiView: ScratchUITextView, coordinator: Coordinator) {
        coordinator.teardown(textView: uiView)
    }

    // MARK: - Coordinator Shell

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        struct PendingLaunchScrollRequest {
            let rawCaret: Int?
            let toBottom: Bool
            let focusKeyboard: Bool
        }

        var store: ScratchbufStore
        var preferences: ScratchbufPreferences
        var palette: ScratchbufPalette = ScratchbufPalette.resolve(theme: .auto, colorScheme: .dark)
        let haptics: HapticsEngine
        let onHardwareShortcut: @MainActor (String) -> Void
        weak var textView: ScratchUITextView?
        var ownedAccessoryBar: KeyboardAccessoryBar?

        let styler = EditorStyler()
        lazy var overlayManager: EditorOverlayManager = EditorOverlayManager(
            callbacks: EditorOverlayManager.Callbacks(
                onCommitGhost: { [weak self] ghost, rev in if let self, let tv = self.textView { self.commitGhost(ghost, expectedRevision: rev, appendNewline: false, in: tv) } },
                onCopyGhostResult: { [weak self] ghost in
                    self?.haptics.subtleTap()
                    UIPasteboard.general.string = ghost.formattedResult
                    self?.store.showToast("Copied \(ghost.formattedResult)")
                },
                onDismissGhost: { [weak self] ghost in
                    guard let self, let tv = self.textView else { return }
                    self.haptics.subtleTap()
                    self.overlayManager.dismissGhost(ghost, rawText: self.store.bufferText)
                    self.refreshOverlays(in: tv, force: true)
                },
                onCycleHeadingFold: { [weak self] heading in
                    guard let self, self.preferences.headingFoldingEnabled, self.preferences.formatMode != .none else { return }
                    self.haptics.foldCycle()
                    self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                    UIAccessibility.post(notification: .announcement, argument: "Heading \(self.store.foldVisibility(for: heading).rawValue)")
                },
                onToggleCheckbox: { [weak self] box in
                    guard let self, let tv = self.textView else { return }
                    self.haptics.subtleTap()
                    self.toggleCheckboxPreservingUndo(box, in: tv, restoreSelection: nil)
                },
                onCycleOrgTodo: { [weak self] in if let self, let tv = self.textView { self.cycleOrgTodoOnCurrentLine(in: tv) } },
                onPreviewAttachment: { [weak self] filename in
                    guard let self else { return }
                    self.haptics.subtleTap()
                    self.store.openAttachmentPreview(filename: filename, preferences: self.preferences)
                },
                onAccessibilityStatusChanged: { [weak self] in
                    guard let self, let tv = self.textView else { return }
                    self.overlayManager.updateAccessibilityCustomActions(in: tv, store: self.store, preferences: self.preferences, projection: self.projection)
                }
            )
        )

        var projection = VisibleProjection(visibleText: "", segments: [], hiddenLines: [], isIdentity: true)
        var isApplyingProgrammaticUpdate = false
        var isWritingToolsActive = false
        var lastAppliedRevision: Int64 = -1
        var lastAppliedStyleFingerprint = ""
        var lastSyncedRawText: String
        var lastSyncedRawCaret: Int
        weak var activeCoalesceBox: CompactUndoDeltaBox?
        var pendingDirtyVisibleRange: NSRange?
        var pendingTappedCheckbox: ScratchbufCheckboxDTO?

        var lastHandledFindTriggerID = 0
        var lastHandledJumpToBottomTriggerID = 0
        var lastHandledQuickCaptureTriggerID = 0
        var lastHandledInsertSnippetID = -1
        var hasCompletedInitialLayoutRestore = false
        var didScrollToRequestedCursorOnLaunch = false
        var pendingFindPresentationOnLaunch = false
        var pendingLaunchScrollRequest: PendingLaunchScrollRequest?

        init(store: ScratchbufStore, preferences: ScratchbufPreferences, haptics: HapticsEngine, onHardwareShortcut: @escaping @MainActor (String) -> Void) {
            self.store = store
            self.preferences = preferences
            self.haptics = haptics
            self.onHardwareShortcut = onHardwareShortcut
            self.lastSyncedRawText = store.bufferText
            self.lastSyncedRawCaret = store.liveCursorUTF16
        }

        func teardown(textView tv: ScratchUITextView) {
            styler.cancelPendingWork()
            overlayManager.teardown()
            tv.undoManager?.removeAllActions(withTarget: self)
            tv.delegate = nil
            tv.textDropDelegate = nil
            tv.inputAccessoryView = nil
            ownedAccessoryBar?.pasteTarget = nil
            ownedAccessoryBar = nil
            tv.onPlainTextPasteRequest = nil
            tv.onTransferItemsPasteRequest = nil
            tv.onAttachmentError = nil
            tv.onEmptyClipboardPaste = nil
            tv.onHardwareShortcut = nil
            tv.onLayoutWidthChanged = nil
            tv.onContentSizeCategoryChanged = nil
            tv.onFirstValidLayout = nil
            activeCoalesceBox = nil
        }

        // MARK: - Main Sync Entry Point

        func handleContentSizeCategoryChanged(in tv: ScratchUITextView) {
            styler.invalidateStyleCache()
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false, forceFullStyle: true)
        }

        func applyAll(
            to tv: ScratchUITextView,
            palette: ScratchbufPalette,
            forceTextSync: Bool,
            allowExternalUndoRegistration: Bool = true,
            forceFullStyle: Bool = false
        ) {
            self.palette = palette
            tv.markdownEnabled = preferences.markdownEnabled
            tv.orgModeEnabled = preferences.orgModeEnabled
            tv.headingFoldingEnabled = preferences.headingFoldingEnabled
            tv.hasFoldGutter = preferences.headingFoldingEnabled && (preferences.orgModeEnabled || (preferences.markdownEnabled && store.analysis.headings.contains { $0.subtreeUtf16Len > 0 }))
            tv.tintColor = palette.uiAccent
            tv.keyboardAppearance = palette.isDark ? .dark : .light
            tv.linkTextAttributes = [.foregroundColor: palette.uiLink, .underlineStyle: NSUnderlineStyle.single.rawValue]
            let targetAutocorrect: UITextAutocorrectionType = preferences.autocorrectEnabled ? .default : .no
            if tv.autocorrectionType != targetAutocorrect { tv.autocorrectionType = targetAutocorrect }
            let targetSpellCheck: UITextSpellCheckingType = preferences.autocorrectEnabled ? .default : .no
            if tv.spellCheckingType != targetSpellCheck { tv.spellCheckingType = targetSpellCheck }
            let desiredAccessoryView: UIView? = preferences.keyboardToolbarEnabled ? ownedAccessoryBar : nil
            if tv.inputAccessoryView !== desiredAccessoryView {
                tv.inputAccessoryView = desiredAccessoryView
                tv.reloadInputViews()
            }

            let currentFindTrigger = store.findTriggerID
            let currentJumpTrigger = store.jumpToBottomTriggerID
            let currentQuickCaptureTrigger = store.quickCaptureTriggerID
            let pendingInsertSnippet = store.pendingInsertSnippet
            let currentRevision = store.bufferRevision
            let currentRawText = store.bufferText
            let hidden = store.hiddenOrgLines(preferences: preferences)

            guard !isWritingToolsActive else { return }
            overlayManager.pruneChangedDismissedGhosts(rawText: currentRawText)
            let baseFontSize = CGFloat(preferences.fontSize)
            let baseFont = preferences.fontChoice.uiFont(size: baseFontSize)
            let lineSpacing = ScratchbufPalette.lineSpacingPoints(forFontSize: baseFontSize)
            tv.updatePlaceholder(isEmpty: currentRawText.isEmpty)
            tv.updatePlaceholder(text: preferences.emptyBufferPlaceholderText(syncActive: store.isSyncCurrentlyActive), font: baseFont, color: palette.uiFgSyntaxDim, lineSpacing: lineSpacing)

            // Defer cursor/jump/rewrite triggers while IME markedTextRange is active (never drop them!)
            guard tv.markedTextRange == nil else {
                refreshAccessoryBar(in: tv)
                return
            }

            if currentFindTrigger != lastHandledFindTriggerID { lastHandledFindTriggerID = currentFindTrigger; triggerFindNavigator(in: tv) }
            let didTriggerQuickCapture = currentQuickCaptureTrigger != lastHandledQuickCaptureTriggerID
            if didTriggerQuickCapture { lastHandledQuickCaptureTriggerID = currentQuickCaptureTrigger }
            let didTriggerJumpToBottom = (currentJumpTrigger != lastHandledJumpToBottomTriggerID) || didTriggerQuickCapture
            if currentJumpTrigger != lastHandledJumpToBottomTriggerID { lastHandledJumpToBottomTriggerID = currentJumpTrigger }

            let requestedRawCaret = store.requestedCursorLocation
            let shouldScrollToCaret = store.shouldScrollToRequestedCursor || didTriggerJumpToBottom
            if requestedRawCaret != nil { store.requestedCursorLocation = nil }
            if store.shouldScrollToRequestedCursor { store.shouldScrollToRequestedCursor = false }

            let foldedSig = store.foldState.foldedHeadings.map { "\($0.lineIndex):\($0.foldVisibility.rawValue)" }.joined(separator: ",")
            let styleFingerprint = "\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)|\(preferences.fontChoice.rawValue)|\(preferences.fontSize)|\(preferences.formatMode.rawValue)|\(preferences.ghostMathEnabled)|\(preferences.smartTypingEnabled)|\(preferences.dataDetectionEnabled)|\(preferences.headingFoldingEnabled)|\(preferences.autocorrectEnabled)|\(preferences.keyboardToolbarEnabled)|\(preferences.calendarHandoffEnabled)|\(store.isSyncCurrentlyActive)|\(tv.traitCollection.preferredContentSizeCategory.rawValue)|\(store.analysis.spans.count)|\(store.analysis.ghosts.count)|\(foldedSig)|\(overlayManager.dismissedGhostCount)"

            let needsRebuild = forceTextSync || forceFullStyle || currentRevision != lastAppliedRevision || styleFingerprint != lastAppliedStyleFingerprint
            if !needsRebuild {
                handleCursorNavigationOnly(in: tv, didJumpBottom: didTriggerJumpToBottom, focusKeyboard: didTriggerQuickCapture, requestedRawCaret: requestedRawCaret, shouldScroll: shouldScrollToCaret)
                refreshAccessoryBar(in: tv)
                schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
                return
            }

            let nextProjection = VisibleProjection.build(rawText: currentRawText, hiddenLines: hidden)
            let textChanged = tv.text != nextProjection.visibleText
            self.projection = nextProjection
            let previousRaw = lastSyncedRawText
            let previousCaret = lastSyncedRawCaret
            let isExternalRawMutation = allowExternalUndoRegistration && !forceTextSync && currentRawText != previousRaw

            lastAppliedRevision = currentRevision
            lastAppliedStyleFingerprint = styleFingerprint
            lastSyncedRawText = currentRawText
            let dirtyRange = pendingDirtyVisibleRange
            pendingDirtyVisibleRange = nil

            isApplyingProgrammaticUpdate = true
            let prevSel = tv.selectedRange
            if textChanged {
                if isExternalRawMutation {
                    registerExternalCompactUndo(fromRaw: previousRaw, fromCaret: previousCaret, toRaw: currentRawText, toCaret: requestedRawCaret ?? store.liveCursorUTF16, in: tv)
                }
                if let diff = EditorTextTransforms.minimalUTF16Diff(from: tv.text ?? "", to: nextProjection.visibleText),
                   !forceTextSync, diff.range.location + diff.range.length <= tv.textStorage.length {
                    tv.textStorage.replaceCharacters(in: diff.range, with: diff.replacement)
                } else {
                    tv.text = nextProjection.visibleText
                }
            }

            styler.applyStyling(
                to: tv, analysis: store.analysis, projection: nextProjection, preferences: preferences,
                palette: palette, bufferRevision: currentRevision, dirtyVisibleRange: textChanged ? nil : dirtyRange,
                forceFullPass: forceFullStyle || forceTextSync || textChanged
            )

            let maxLen = (tv.text as NSString).length
            let targetRange: NSRange = didTriggerJumpToBottom
                ? NSRange(location: maxLen, length: 0)
                : (requestedRawCaret.map { NSRange(location: mapRawToVisibleCaret($0, fallbackLength: maxLen), length: 0) }
                   ?? NSRange(location: min(prevSel.location, maxLen), length: min(prevSel.length, max(0, maxLen - min(prevSel.location, maxLen)))))
            if tv.selectedRange != targetRange { tv.selectedRange = targetRange }
            lastSyncedRawCaret = projection.visibleToRawOffset(targetRange.location)
            isApplyingProgrammaticUpdate = false

            if didTriggerQuickCapture && !tv.isFirstResponder { tv.becomeFirstResponder() }
            if shouldScrollToCaret && (requestedRawCaret != nil || didTriggerJumpToBottom) {
                didScrollToRequestedCursorOnLaunch = true
                if let targetRaw = requestedRawCaret, !didTriggerJumpToBottom, scheduleUnfoldIfRawOffsetHidden(targetRaw, shouldScroll: true, in: tv) {
                    // Deferred unfold re-invokes applyAll
                } else if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                    pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: didTriggerJumpToBottom ? nil : requestedRawCaret, toBottom: didTriggerJumpToBottom || targetRange.location >= maxLen, focusKeyboard: didTriggerQuickCapture)
                } else {
                    pendingLaunchScrollRequest = nil
                    EditorOverlayManager.scrollToRangeCleanly(targetRange, in: tv, toBottom: didTriggerJumpToBottom || targetRange.location >= maxLen)
                }
            }

            refreshAccessoryBar(in: tv)
            refreshOverlays(in: tv, force: true)
            if preferences.dataDetectionEnabled {
                styler.scheduleDataDetector(in: tv, analysis: store.analysis, projection: nextProjection, preferences: preferences, palette: palette, bufferRevision: currentRevision, delayMs: 300)
            } else {
                styler.cancelPendingWork()
            }
            schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
        }

        func refreshAccessoryBar(in tv: ScratchUITextView) {
            guard preferences.keyboardToolbarEnabled else { return }
            ownedAccessoryBar?.applyStyle(palette: palette, markdownEnabled: preferences.markdownEnabled, orgModeEnabled: preferences.orgModeEnabled, ghostMathEnabled: preferences.ghostMathEnabled, canUndo: tv.undoManager?.canUndo ?? false, canRedo: tv.undoManager?.canRedo ?? false)
        }

        func refreshOverlays(in tv: ScratchUITextView, force: Bool = false) {
            overlayManager.refreshOverlays(in: tv, store: store, preferences: preferences, palette: palette, projection: projection, styleFingerprint: lastAppliedStyleFingerprint, force: force)
        }

        // MARK: - Single Folded Auto-Unfold Gate & Compact Range-Delta Undo

        func unfoldIfMutationTouchesFolded(_ rawRange: NSRange, in tv: ScratchUITextView) -> Bool {
            let touched = projection.touchedFoldedHeadings(forRawRange: rawRange, headings: store.analysis.headings) { store.foldVisibility(for: $0) != .expanded }
            guard !touched.isEmpty else { return false }
            haptics.warning()
            for heading in touched { store.setFoldVisibility(.expanded, for: heading, preferences: preferences) }
            applyAll(to: tv, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
            store.showToast("Unfolded hidden lines — repeat action to edit")
            return true
        }

        func exceedsBufferLimit(replacing rawRange: NSRange, with replacement: String) -> Bool {
            let ns = store.bufferText as NSString
            guard rawRange.location >= 0, rawRange.location + rawRange.length <= ns.length else { return false }
            return (store.bufferText.utf8.count - ns.substring(with: rawRange).utf8.count + replacement.utf8.count) > ScratchbufBranding.maxBufferBytes
        }

        func registerExternalCompactUndo(fromRaw: String, fromCaret: Int, toRaw: String, toCaret: Int, in tv: ScratchUITextView) {
            activeCoalesceBox = nil
            guard let diff = EditorTextTransforms.minimalUTF16Diff(from: fromRaw, to: toRaw), let undoManager = tv.undoManager else { return }
            let box = CompactUndoDeltaBox(location: diff.range.location, oldSubstring: (fromRaw as NSString).substring(with: diff.range), newSubstring: diff.replacement, oldCaret: fromCaret, newCaret: toCaret)
            undoManager.registerUndo(withTarget: self) { [weak tv] coord in
                MainActor.assumeIsolated {
                    if let tv { coord.applyReverseDelta(box, in: tv) }
                }
            }
        }

        func applyCompactRawMutation(rawRange: NSRange, replacement: String, targetRawSelection: NSRange? = nil, allowCoalesce: Bool = false, in tv: ScratchUITextView) {
            if unfoldIfMutationTouchesFolded(rawRange, in: tv) { return }
            if exceedsBufferLimit(replacing: rawRange, with: replacement) { store.showToast("Buffer reached the 1 MB limit.", isError: true); return }
            let ns = store.bufferText as NSString
            guard rawRange.location >= 0, rawRange.location + rawRange.length <= ns.length else { return }
            let oldSub = ns.substring(with: rawRange)
            let oldCaret = lastSyncedRawCaret
            let updated = ns.replacingCharacters(in: rawRange, with: replacement)
            let replLen = (replacement as NSString).length
            let nextSel = targetRawSelection ?? NSRange(location: rawRange.location + replLen, length: 0)

            guard store.updateBufferText(updated, preferences: preferences) else { return }
            lastSyncedRawText = updated
            lastSyncedRawCaret = nextSel.location

            let now = Date().timeIntervalSinceReferenceDate
            if let undoManager = tv.undoManager, !(undoManager.isUndoing || undoManager.isRedoing) {
                if allowCoalesce, let box = activeCoalesceBox, box.tryCoalesceInsert(rawRange: rawRange, replacement: replacement, nextCaret: nextSel.location, now: now) {
                    // Coalesced into active burst delta
                } else {
                    let box = CompactUndoDeltaBox(location: rawRange.location, oldSubstring: oldSub, newSubstring: replacement, oldCaret: oldCaret, newCaret: nextSel.location, timestamp: now)
                    activeCoalesceBox = (allowCoalesce && rawRange.length == 0 && replacement.count == 1 && !(replacement.first?.isWhitespace ?? true)) ? box : nil
                    undoManager.registerUndo(withTarget: self) { [weak tv] coord in
                        MainActor.assumeIsolated {
                            if let tv { coord.applyReverseDelta(box, in: tv) }
                        }
                    }
                }
            } else {
                activeCoalesceBox = nil
            }

            pendingDirtyVisibleRange = NSRange(location: mapRawToVisibleCaret(rawRange.location, fallbackLength: (tv.text as NSString).length), length: replLen)
            store.requestedCursorLocation = nextSel.length == 0 ? nextSel.location : nil
            store.shouldScrollToRequestedCursor = false
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false)
            if nextSel.length > 0 {
                let maxLen = (tv.text as NSString).length
                let visStart = mapRawToVisibleCaret(nextSel.location, fallbackLength: maxLen)
                let visEnd = mapRawToVisibleCaret(nextSel.location + nextSel.length, fallbackLength: maxLen)
                setProgrammaticSelection(NSRange(location: visStart, length: max(0, visEnd - visStart)), in: tv)
            }
        }

        func applyReverseDelta(_ box: CompactUndoDeltaBox, in tv: ScratchUITextView) {
            activeCoalesceBox = nil
            guard let (restored, redoBox) = box.applyReverse(to: store.bufferText), store.updateBufferText(restored, preferences: preferences) else { return }
            lastSyncedRawText = restored
            lastSyncedRawCaret = box.oldCaret
            tv.undoManager?.registerUndo(withTarget: self) { [weak tv] coord in
                MainActor.assumeIsolated {
                    if let tv { coord.applyReverseDelta(redoBox, in: tv) }
                }
            }
            store.requestedCursorLocation = box.oldCaret
            store.shouldScrollToRequestedCursor = true
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false)
        }

        func replaceRawRangeUndoably(_ rawRange: NSRange, with replacement: String, targetRawCaret: Int? = nil, targetRawSelection: NSRange? = nil, in tv: ScratchUITextView) {
            if unfoldIfMutationTouchesFolded(rawRange, in: tv) { return }
            if exceedsBufferLimit(replacing: rawRange, with: replacement) { store.showToast("Buffer reached the 1 MB limit.", isError: true); return }
            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: rawRange.location),
               let endPos = tv.position(from: tv.beginningOfDocument, offset: rawRange.location + rawRange.length),
               let textRange = tv.textRange(from: startPos, to: endPos) {
                activeCoalesceBox = nil
                pendingDirtyVisibleRange = NSRange(location: rawRange.location, length: (replacement as NSString).length)
                tv.replace(textRange, withText: replacement)
                let maxLen = (tv.text as NSString).length
                if let sel = targetRawSelection {
                    let loc = min(max(0, sel.location), maxLen)
                    tv.selectedRange = NSRange(location: loc, length: min(max(0, sel.length), maxLen - loc))
                } else if let caret = targetRawCaret {
                    tv.selectedRange = NSRange(location: min(max(0, caret), maxLen), length: 0)
                }
                refreshAccessoryBar(in: tv)
            } else {
                let targetSel = targetRawSelection ?? NSRange(location: targetRawCaret ?? (rawRange.location + (replacement as NSString).length), length: 0)
                applyCompactRawMutation(rawRange: rawRange, replacement: replacement, targetRawSelection: targetSel, in: tv)
            }
        }

        // MARK: - UITextViewDelegate & F5.1 Non-Intrusive Checkbox Tap

        public func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            EditorStyler.primaryAction(for: textItem, defaultAction: defaultAction) { [weak self] filename in
                guard let self else { return }
                self.haptics.subtleTap()
                self.store.openAttachmentPreview(filename: filename, preferences: self.preferences)
            }
        }

        public func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            EditorStyler.menuConfiguration(
                for: textItem, defaultMenu: defaultMenu,
                onPreviewAttachment: { [weak self] f in guard let self else { return }; self.haptics.subtleTap(); self.store.openAttachmentPreview(filename: f, preferences: self.preferences) },
                onShareAttachment: { [weak self] f in guard let self else { return }; self.haptics.subtleTap(); self.store.prepareAttachmentShare(filename: f, preferences: self.preferences) },
                onDeleteAttachment: { [weak self] f in self?.haptics.subtleTap(); self?.store.requestDeleteAttachment(filename: f) },
                onCopyValue: { [weak self] val, toast in self?.haptics.subtleTap(); UIPasteboard.general.string = val; self?.store.showToast(toast) }
            )
        }

        public func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard preferences.calendarHandoffEnabled else { return UIMenu(children: suggestedActions) }
            let ns = (textView.text ?? "") as NSString
            guard ns.length > 0, range.location != NSNotFound else { return UIMenu(children: suggestedActions) }
            let clampedLoc = min(max(0, range.location), ns.length)
            let clampedLen = min(max(0, range.length), ns.length - clampedLoc)
            let extractRange: NSRange = clampedLen > 0
                ? NSRange(location: clampedLoc, length: clampedLen)
                : EditorTextTransforms.strictLFLineContentRange(in: ns, lineRange: EditorTextTransforms.strictLFLineRange(in: ns, at: clampedLoc))
            guard extractRange.length > 0 else { return UIMenu(children: suggestedActions) }
            let extracted = ns.substring(with: extractRange).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !extracted.isEmpty else { return UIMenu(children: suggestedActions) }
            let calendarAction = UIAction(title: "Add to Calendar…", image: UIImage(systemName: "calendar.badge.plus")) { [weak self] _ in
                guard let self else { return }
                self.haptics.subtleTap()
                self.store.requestCalendarHandoff(for: extracted)
            }
            return UIMenu(children: suggestedActions + [calendarAction])
        }

        public func textViewWritingToolsWillBegin(_ textView: UITextView) {
            guard let scratchTV = textView as? ScratchUITextView else { return }
            if !store.foldState.foldedHeadings.isEmpty || !projection.isIdentity {
                let rawSel = projection.visibleToRawRange(clampedVisibleSelection(in: scratchTV))
                store.setAllFoldVisibilities(.expanded, preferences: preferences)
                if scratchTV.markedTextRange != nil { scratchTV.unmarkText() }
                isWritingToolsActive = false
                applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                let fullLen = (scratchTV.text as NSString).length
                let loc = min(max(0, rawSel.location), fullLen)
                setProgrammaticSelection(NSRange(location: loc, length: min(max(0, rawSel.length), fullLen - loc)), in: scratchTV)
            }
            isWritingToolsActive = true
        }

        public func textViewWritingToolsDidEnd(_ textView: UITextView) {
            isWritingToolsActive = false
            guard let scratchTV = textView as? ScratchUITextView else { return }
            let updatedText = scratchTV.text ?? ""
            if store.updateBufferText(updatedText, preferences: preferences) { lastSyncedRawText = updatedText }
            applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
            let rawSel = projection.visibleToRawRange(clampedVisibleSelection(in: scratchTV))
            lastSyncedRawCaret = rawSel.location
            store.updateLiveCursorAndScroll(location: rawSel.location, length: rawSel.length, scrollY: Double(scratchTV.contentOffset.y))
        }

        public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, let scratchTV = textView as? ScratchUITextView else { return true }
            let rawRange = projection.visibleToRawRange(range)
            if scratchTV.markedTextRange != nil {
                return !(range.length > 0 && unfoldIfMutationTouchesFolded(rawRange, in: scratchTV))
            }
            if text == "\n", range.length == 0 {
                if preferences.ghostMathEnabled,
                   let ghost = store.analysis.ghosts.first(where: { !overlayManager.isGhostDismissed($0, rawText: store.bufferText) && rawRange.location >= $0.utf16Offset && rawRange.location <= $0.utf16Offset + $0.utf16ReplaceLen }) {
                    commitGhost(ghost, expectedRevision: store.bufferRevision, appendNewline: true, in: scratchTV); return false
                }
                if preferences.smartTypingEnabled,
                   let edit = EditorTextTransforms.autoContinueReturn(in: store.bufferText, atRawOffset: rawRange.location, markdownEnabled: preferences.markdownEnabled, orgModeEnabled: preferences.orgModeEnabled) {
                    replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: scratchTV); return false
                }
            }
            if text == "\t" { indentSelectedLines(in: scratchTV); return false }
            if preferences.smartTypingEnabled, range.length > 0, text.count == 1, let edit = EditorTextTransforms.smartPairWrap(in: store.bufferText, rawSelection: rawRange, typedText: text) {
                replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: scratchTV); return false
            }
            if preferences.smartTypingEnabled, text.isEmpty, range.length == 1, scratchTV.selectedRange.length == 0,
               let edit = EditorTextTransforms.smartBackspace(in: store.bufferText, caretRawOffset: rawRange.location + rawRange.length, markdownEnabled: preferences.markdownEnabled, orgModeEnabled: preferences.orgModeEnabled) {
                replaceRawRangeUndoably(edit.rawRange, with: edit.replacement, targetRawSelection: edit.targetRawSelection, in: scratchTV); return false
            }
            if unfoldIfMutationTouchesFolded(rawRange, in: scratchTV) { return false }
            if exceedsBufferLimit(replacing: rawRange, with: text) { store.showToast("Buffer reached the 1 MB limit.", isError: true); return false }
            if !projection.isIdentity {
                applyCompactRawMutation(rawRange: rawRange, replacement: text, allowCoalesce: true, in: scratchTV)
                return false
            }
            pendingDirtyVisibleRange = NSRange(location: range.location, length: max(1, (text as NSString).length))
            return true
        }

        public func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, let scratchTV = textView as? ScratchUITextView, scratchTV.markedTextRange == nil else { return }
            let newVisibleText = scratchTV.text ?? ""
            if projection.isIdentity {
                if store.updateBufferText(newVisibleText, preferences: preferences) {
                    lastSyncedRawText = newVisibleText
                    applyAll(to: scratchTV, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false)
                } else {
                    applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                }
            } else if let diff = EditorTextTransforms.minimalUTF16Diff(from: projection.visibleText, to: newVisibleText) {
                let rawRange = projection.visibleToRawRange(diff.range)
                if unfoldIfMutationTouchesFolded(rawRange, in: scratchTV) { return }
                applyCompactRawMutation(rawRange: rawRange, replacement: diff.replacement, allowCoalesce: false, in: scratchTV)
            }
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, let scratchTV = textView as? ScratchUITextView else { return }
            let rawRange = projection.visibleToRawRange(scratchTV.selectedRange)
            lastSyncedRawCaret = rawRange.location
            store.updateLiveCursorAndScroll(location: rawRange.location, length: rawRange.length, scrollY: Double(scratchTV.contentOffset.y))
            if overlayManager.currentGhostCaretLine(in: scratchTV, store: store, preferences: preferences, projection: projection) != overlayManager.lastOverlayGhostCaretLine {
                refreshOverlays(in: scratchTV, force: true)
            } else if EditorTextTransforms.strictLFLineIndex(in: store.bufferText as NSString, at: rawRange.location) != overlayManager.lastAccessibilityCaretLine {
                overlayManager.updateAccessibilityCustomActions(in: scratchTV, store: store, preferences: preferences, projection: projection)
            }
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            store.liveScrollOffsetY = scrollView.contentOffset.y.isFinite ? max(0, Double(scrollView.contentOffset.y)) : 0
            if abs(scrollView.contentOffset.y - overlayManager.lastOverlayOffsetY) > 90, let tv = scrollView as? ScratchUITextView {
                styler.ensureStyledForViewport(in: tv, analysis: store.analysis, projection: projection, preferences: preferences, palette: palette, bufferRevision: store.bufferRevision)
                refreshOverlays(in: tv, force: true)
            }
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { finishScrollPass(in: scrollView) } }
        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishScrollPass(in: scrollView) }
        public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { finishScrollPass(in: scrollView) }

        private func finishScrollPass(in scrollView: UIScrollView) {
            store.commitLiveScrollAndCursorToFoldState()
            guard let tv = scrollView as? ScratchUITextView else { return }
            styler.ensureStyledForViewport(in: tv, analysis: store.analysis, projection: projection, preferences: preferences, palette: palette, bufferRevision: store.bufferRevision)
            refreshOverlays(in: tv, force: true)
            if preferences.dataDetectionEnabled {
                styler.scheduleDataDetector(in: tv, analysis: store.analysis, projection: projection, preferences: preferences, palette: palette, bufferRevision: store.bufferRevision, delayMs: 300)
            } else {
                styler.cancelPendingWork()
            }
        }

        public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let tv = textView, preferences.markdownEnabled || preferences.orgModeEnabled else { return false }
            var current = touch.view
            while let v = current {
                if v is UIControl { return false }
                if v === tv { break }
                current = v.superview
            }
            pendingTappedCheckbox = overlayManager.findCheckbox(at: touch.location(in: tv), in: tv, store: store, projection: projection)
            return pendingTappedCheckbox != nil
        }

        public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        @objc func handleCheckboxTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = textView else { return }
            let box = pendingTappedCheckbox ?? overlayManager.findCheckbox(at: recognizer.location(in: tv), in: tv, store: store, projection: projection)
            pendingTappedCheckbox = nil
            guard let box else { return }
            haptics.subtleTap()
            toggleCheckboxPreservingUndo(box, in: tv, restoreSelection: tv.selectedRange)
        }
    }
}
#endif
