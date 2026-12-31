// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit

@MainActor
@Observable
private final class LiveTextCapabilityMonitor {
    static let shared = LiveTextCapabilityMonitor()

    private(set) var isSupported: Bool
    private var hasProbedWindowed = false

    private init() {
        self.isSupported = UITextView().canPerformAction(
            #selector(UIResponder.captureTextFromCamera(_:)),
            withSender: nil
        )
    }

    func refresh(using textView: UITextView, force: Bool = false) {
        guard textView.window != nil else { return }
        guard force || !hasProbedWindowed else { return }
        hasProbedWindowed = true
        let supported = textView.canPerformAction(
            #selector(UIResponder.captureTextFromCamera(_:)),
            withSender: nil
        )
        if isSupported != supported {
            isSupported = supported
        }
    }
}

/// Thin SwiftUI bridge (`UIViewRepresentable` + `Coordinator` shell) coordinating TextKit 2 editing,
/// compact delta undo, centralized auto-unfold safety, and delegated Editor modules.
public struct ScratchEditorView: UIViewRepresentable {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let haptics: HapticsEngine
    var isPrivacyLocked: Bool
    let onHardwareShortcut: @MainActor (String) -> Void

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        haptics: HapticsEngine,
        isPrivacyLocked: Bool = false,
        onHardwareShortcut: @escaping @MainActor (String) -> Void
    ) {
        self.store = store
        self.preferences = preferences
        self.palette = palette
        self.haptics = haptics
        self.isPrivacyLocked = isPrivacyLocked
        self.onHardwareShortcut = onHardwareShortcut
    }

    @MainActor
    public static var isLiveTextCameraScanSupported: Bool {
        LiveTextCapabilityMonitor.shared.isSupported
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            store: store,
            preferences: preferences,
            haptics: haptics,
            isPrivacyLocked: isPrivacyLocked,
            onHardwareShortcut: onHardwareShortcut
        )
    }

    public func makeUIView(context: Context) -> ScratchUITextView {
        let tv = ScratchUITextView()
        let coord = context.coordinator
        tv.delegate = coord
        tv.textDropDelegate = coord
        tv.markdownEnabled = preferences.markdownEnabled
        tv.orgModeEnabled = preferences.orgModeEnabled
        tv.headingFoldingEnabled = preferences.headingFoldingEnabled
        tv.arrangeAndSweepTasksEnabled = preferences.arrangeAndSweepTasksEnabled
        tv.cleanTrackingLinksEnabled = preferences.cleanTrackingLinksEnabled
        tv.prependCapturesEnabled = preferences.prependCapturesEnabled
        tv.onPlainTextPasteRequest = { [weak coord, weak tv] text in
            if let tv { coord?.lastPasteDidApply = coord?.insertText(text, into: tv) ?? false }
        }
        tv.onCleanedTrackingLinks = { [weak coord, weak store] count in
            guard coord?.lastPasteDidApply ?? true else { return }
            let noun = count == 1 ? "link" : "links"
            store?.showToast("Cleaned \(count) tracking \(noun)")
        }
        tv.onTransferItemsPasteRequest = { [weak coord, weak tv] items in
            guard let tv else { items.forEach { $0.cleanupStagedFileIfNeeded() }; return }
            coord?.handleIncomingTransferItems(items, dropVisibleOffset: nil, in: tv)
        }
        tv.onAttachmentError = { [weak store] msg in store?.showToast(msg, isError: true) }
        tv.onEmptyClipboardPaste = { [weak store] in store?.showToast("Clipboard has nothing to paste") }
        tv.onHardwareShortcut = { [weak coord, weak tv] action in if let tv { coord?.handleHardwareShortcut(action, textView: tv) } }
        tv.onLayoutWidthChanged = { [weak coord, weak tv] in if let tv { coord?.refreshOverlays(in: tv, force: true) } }
        tv.onContentSizeCategoryChanged = { [weak coord, weak tv] in if let tv { coord?.handleContentSizeCategoryChanged(in: tv) } }
        tv.onFirstValidLayout = { [weak coord, weak tv] in
            guard let tv else { return }
            Task { @MainActor in
                LiveTextCapabilityMonitor.shared.refresh(using: tv, force: true)
            }
            coord?.handleFirstValidLayout(in: tv)
        }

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
        if uiView.window != nil {
            Task { @MainActor in
                LiveTextCapabilityMonitor.shared.refresh(using: uiView)
            }
        }
        let coord = context.coordinator
        coord.store = store
        coord.preferences = preferences
        coord.palette = palette
        coord.onHardwareShortcut = onHardwareShortcut
        coord.updatePrivacyLockState(isPrivacyLocked, in: uiView)
        coord.applyAll(to: uiView, palette: palette, forceTextSync: false, allowExternalUndoRegistration: true)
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

        struct ApplyStyleConfig: Equatable {
            let themeID: ScratchbufThemeID
            let isDark: Bool
            let isHighContrast: Bool
            let oledBlack: Bool
            let fontChoice: ScratchbufFontChoice
            let fontSize: Double
            let formatMode: ScratchbufFormatMode
            let ghostMathEnabled: Bool
            let smartTypingEnabled: Bool
            let dataDetectionEnabled: Bool
            let headingFoldingEnabled: Bool
            let autocorrectEnabled: Bool
            let keyboardToolbarEnabled: Bool
            let calendarHandoffEnabled: Bool
            let occurFilterEnabled: Bool
            let arrangeAndSweepTasksEnabled: Bool
            let copyRichTextEnabled: Bool
            let cleanTrackingLinksEnabled: Bool
            let dailyDateDividerEnabled: Bool
            let prependCapturesEnabled: Bool
            let biometricLockEnabled: Bool
            let keepScreenAwakeEnabled: Bool
            let isSyncActive: Bool
            let contentSizeCategory: UIContentSizeCategory
            let spanCount: Int
            let ghostCount: Int
            let dismissedGhostCount: Int
        }

        var store: ScratchbufStore
        var preferences: ScratchbufPreferences
        var palette: ScratchbufPalette = ScratchbufPalette.resolve(theme: .auto, colorScheme: .dark)
        let haptics: HapticsEngine
        var isPrivacyLocked: Bool
        var onHardwareShortcut: @MainActor (String) -> Void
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
        var lastAppliedFoldRevision: Int64 = -1
        var lastAppliedStyleConfig: ApplyStyleConfig?
        var styleGeneration: Int = 0
        var lastAppliedStyleFingerprint = ""
        var lastSyncedRawText: String
        var lastSyncedRawCaret: Int
        weak var activeCoalesceBox: CompactUndoDeltaBox?
        var pendingDirtyVisibleRange: NSRange?
        var pendingTappedCheckbox: ScratchbufCheckboxDTO?

        var lastHandledFindTriggerID = 0
        var lastHandledJumpToBottomTriggerID = 0
        var lastHandledQuickCaptureTriggerID = 0
        var lastHandledLiveTextScanTriggerID = 0
        var lastHandledInsertSnippetID = -1
        var lastPasteDidApply = true
        var didRewriteBufferDuringReplace = false
        var lastCheckedDayKey = ""
        var lastCheckedDayStart: TimeInterval = 0
        var lastCheckedDayEnd: TimeInterval = 0
        var hasCompletedInitialLayoutRestore = false
        var didPerformInitialAutoFocus = false
        var deferredInitialAutoFocus = false
        var pendingQuickCaptureFocusAfterUnlock = false
        var didScrollToRequestedCursorOnLaunch = false
        var pendingFindPresentationOnLaunch = false
        var pendingLaunchScrollRequest: PendingLaunchScrollRequest?

        init(
            store: ScratchbufStore,
            preferences: ScratchbufPreferences,
            haptics: HapticsEngine,
            isPrivacyLocked: Bool = false,
            onHardwareShortcut: @escaping @MainActor (String) -> Void
        ) {
            self.store = store
            self.preferences = preferences
            self.haptics = haptics
            self.isPrivacyLocked = isPrivacyLocked
            self.onHardwareShortcut = onHardwareShortcut
            self.lastSyncedRawText = store.bufferText
            self.lastSyncedRawCaret = store.liveCursorUTF16
        }

        func updatePrivacyLockState(_ locked: Bool, in tv: ScratchUITextView) {
            let previous = isPrivacyLocked
            isPrivacyLocked = locked
            if locked {
                if tv.isFirstResponder {
                    tv.resignFirstResponder()
                }
            } else if previous {
                let shouldFocusInitial = deferredInitialAutoFocus && !didPerformInitialAutoFocus && hasCompletedInitialLayoutRestore
                let shouldFocusQuickCapture = pendingQuickCaptureFocusAfterUnlock
                if (shouldFocusInitial || shouldFocusQuickCapture), tv.window != nil {
                    deferredInitialAutoFocus = false
                    pendingQuickCaptureFocusAfterUnlock = false
                    didPerformInitialAutoFocus = true
                    if !tv.isFirstResponder {
                        tv.becomeFirstResponder()
                    }
                }
            }
        }

        func requestInitialAutoFocus(in tv: ScratchUITextView) {
            if isPrivacyLocked {
                if !didPerformInitialAutoFocus {
                    deferredInitialAutoFocus = true
                }
                return
            }
            didPerformInitialAutoFocus = true
            deferredInitialAutoFocus = false
            pendingQuickCaptureFocusAfterUnlock = false
            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
        }

        func requestQuickCaptureFocus(in tv: ScratchUITextView) {
            if isPrivacyLocked {
                pendingQuickCaptureFocusAfterUnlock = true
                return
            }
            didPerformInitialAutoFocus = true
            deferredInitialAutoFocus = false
            pendingQuickCaptureFocusAfterUnlock = false
            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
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
            tv.onCleanedTrackingLinks = nil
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
            overlayManager.invalidateFontCache()
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false, forceFullStyle: true)
        }

        func applyAll(
            to tv: ScratchUITextView,
            palette: ScratchbufPalette,
            forceTextSync: Bool,
            allowExternalUndoRegistration: Bool = true,
            forceFullStyle: Bool = false,
            fromTextViewDidChangeIdentity: Bool = false
        ) {
            self.palette = palette
            guard !isWritingToolsActive else { return }

            let currentFindTrigger = store.findTriggerID
            let currentJumpTrigger = store.jumpToBottomTriggerID
            let currentQuickCaptureTrigger = store.quickCaptureTriggerID
            let currentLiveTextScanTrigger = store.liveTextScanTriggerID
            let pendingInsertSnippet = store.pendingInsertSnippet
            let currentRevision = store.bufferRevision
            let currentFoldRevision = store.foldRevision
            let requestedRawCaret = store.requestedCursorLocation
            let requestedScroll = store.shouldScrollToRequestedCursor
            let contentSizeCategory = tv.traitCollection.preferredContentSizeCategory
            let isSyncActive = store.isSyncCurrentlyActive

            let styleConfig = ApplyStyleConfig(
                themeID: preferences.themeID,
                isDark: palette.isDark,
                isHighContrast: palette.isHighContrast,
                oledBlack: preferences.oledBlack,
                fontChoice: preferences.fontChoice,
                fontSize: preferences.fontSize,
                formatMode: preferences.formatMode,
                ghostMathEnabled: preferences.ghostMathEnabled,
                smartTypingEnabled: preferences.smartTypingEnabled,
                dataDetectionEnabled: preferences.dataDetectionEnabled,
                headingFoldingEnabled: preferences.headingFoldingEnabled,
                autocorrectEnabled: preferences.autocorrectEnabled,
                keyboardToolbarEnabled: preferences.keyboardToolbarEnabled,
                calendarHandoffEnabled: preferences.calendarHandoffEnabled,
                occurFilterEnabled: preferences.occurFilterEnabled,
                arrangeAndSweepTasksEnabled: preferences.arrangeAndSweepTasksEnabled,
                copyRichTextEnabled: preferences.copyRichTextEnabled,
                cleanTrackingLinksEnabled: preferences.cleanTrackingLinksEnabled,
                dailyDateDividerEnabled: preferences.dailyDateDividerEnabled,
                prependCapturesEnabled: preferences.prependCapturesEnabled,
                biometricLockEnabled: preferences.biometricLockEnabled,
                keepScreenAwakeEnabled: preferences.keepScreenAwakeEnabled,
                isSyncActive: isSyncActive,
                contentSizeCategory: contentSizeCategory,
                spanCount: store.analysis.spans.count,
                ghostCount: store.analysis.ghosts.count,
                dismissedGhostCount: overlayManager.dismissedGhostCount
            )

            let hasTriggers = (currentFindTrigger != lastHandledFindTriggerID)
                || (currentJumpTrigger != lastHandledJumpToBottomTriggerID)
                || (currentQuickCaptureTrigger != lastHandledQuickCaptureTriggerID)
                || (currentLiveTextScanTrigger != lastHandledLiveTextScanTriggerID)
                || (requestedRawCaret != nil)
                || requestedScroll
                || (pendingInsertSnippet != nil && pendingInsertSnippet?.id != lastHandledInsertSnippetID)

            let styleChanged = (styleConfig != lastAppliedStyleConfig)
            let foldChanged = (currentFoldRevision != lastAppliedFoldRevision)
            let revisionChanged = (currentRevision != lastAppliedRevision)
            let needsRebuild = forceTextSync || forceFullStyle || revisionChanged || foldChanged || styleChanged

            // Fast-path exit eliminates redundant 2nd applyAll from SwiftUI updateUIView on every keystroke.
            if !needsRebuild && !hasTriggers {
                return
            }

            if styleChanged || forceTextSync || forceFullStyle {
                tv.markdownEnabled = preferences.markdownEnabled
                tv.orgModeEnabled = preferences.orgModeEnabled
                tv.headingFoldingEnabled = preferences.headingFoldingEnabled
                tv.arrangeAndSweepTasksEnabled = preferences.arrangeAndSweepTasksEnabled
                tv.cleanTrackingLinksEnabled = preferences.cleanTrackingLinksEnabled
                tv.prependCapturesEnabled = preferences.prependCapturesEnabled
                tv.tintColor = palette.uiAccent
                tv.linkTextAttributes = [.foregroundColor: palette.uiLink, .underlineStyle: NSUnderlineStyle.single.rawValue]

                var inputViewsChanged = false
                let targetKeyboardAppearance: UIKeyboardAppearance = palette.isDark ? .dark : .light
                if tv.keyboardAppearance != targetKeyboardAppearance {
                    tv.keyboardAppearance = targetKeyboardAppearance
                    inputViewsChanged = true
                }
                let targetAutocorrect: UITextAutocorrectionType = preferences.autocorrectEnabled ? .default : .no
                if tv.autocorrectionType != targetAutocorrect {
                    tv.autocorrectionType = targetAutocorrect
                    inputViewsChanged = true
                }
                let targetSpellCheck: UITextSpellCheckingType = preferences.autocorrectEnabled ? .default : .no
                if tv.spellCheckingType != targetSpellCheck {
                    tv.spellCheckingType = targetSpellCheck
                    inputViewsChanged = true
                }
                let targetInlinePrediction: UITextInlinePredictionType = preferences.autocorrectEnabled ? .default : .no
                if tv.inlinePredictionType != targetInlinePrediction {
                    tv.inlinePredictionType = targetInlinePrediction
                    inputViewsChanged = true
                }
                let desiredAccessoryView: UIView? = preferences.keyboardToolbarEnabled ? ownedAccessoryBar : nil
                if tv.inputAccessoryView !== desiredAccessoryView {
                    tv.inputAccessoryView = desiredAccessoryView
                    inputViewsChanged = true
                }
                if inputViewsChanged && tv.isFirstResponder {
                    tv.reloadInputViews()
                }
            }

            // Keep placeholder hidden during active Voice Dictation / CJK IME preedit on an empty buffer.
            tv.updatePlaceholder(isEmpty: tv.textStorage.length == 0)

            // Defer cursor/jump/rewrite triggers while IME markedTextRange is active (never drop them!)
            guard tv.markedTextRange == nil else {
                refreshAccessoryBar(in: tv)
                return
            }

            if currentFindTrigger != lastHandledFindTriggerID { lastHandledFindTriggerID = currentFindTrigger; triggerFindNavigator(in: tv) }
            if currentLiveTextScanTrigger != lastHandledLiveTextScanTriggerID {
                lastHandledLiveTextScanTriggerID = currentLiveTextScanTrigger
                triggerLiveTextCameraScan(in: tv)
            }
            let didTriggerQuickCapture = currentQuickCaptureTrigger != lastHandledQuickCaptureTriggerID
            if didTriggerQuickCapture { lastHandledQuickCaptureTriggerID = currentQuickCaptureTrigger }
            let didTriggerJumpToBottom = (currentJumpTrigger != lastHandledJumpToBottomTriggerID) || didTriggerQuickCapture
            if currentJumpTrigger != lastHandledJumpToBottomTriggerID { lastHandledJumpToBottomTriggerID = currentJumpTrigger }

            let shouldScrollToCaret = requestedScroll || didTriggerJumpToBottom
            if requestedRawCaret != nil { store.requestedCursorLocation = nil }
            if requestedScroll { store.shouldScrollToRequestedCursor = false }

            if !needsRebuild {
                handleCursorNavigationOnly(in: tv, didJumpBottom: didTriggerJumpToBottom, focusKeyboard: didTriggerQuickCapture, requestedRawCaret: requestedRawCaret, shouldScroll: shouldScrollToCaret)
                schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
                return
            }

            let currentRawText = store.bufferText
            tv.hasFoldGutter = preferences.headingFoldingEnabled && (preferences.orgModeEnabled || (preferences.markdownEnabled && store.hasFoldableHeadings))
            overlayManager.pruneChangedDismissedGhosts(rawText: currentRawText)
            tv.updatePlaceholder(isEmpty: currentRawText.isEmpty)
            if currentRawText.isEmpty {
                let baseFontSize = CGFloat(preferences.fontSize)
                let baseFont = styler.cachedBaseFont(
                    fontChoice: preferences.fontChoice,
                    fontSize: preferences.fontSize,
                    contentSizeCategory: contentSizeCategory
                )
                let lineSpacing = ScratchbufPalette.lineSpacingPoints(forFontSize: baseFontSize)
                tv.updatePlaceholder(
                    text: preferences.emptyBufferPlaceholderText(syncActive: isSyncActive),
                    font: baseFont,
                    color: palette.uiFgSyntaxDim,
                    lineSpacing: lineSpacing
                )
            }

            let hidden = store.hiddenOrgLines(preferences: preferences)
            let nextProjection = VisibleProjection.build(rawText: currentRawText, hiddenLines: hidden)
            let foldTopologyChanged = foldChanged
                || (nextProjection.isIdentity != projection.isIdentity)
                || (nextProjection.hiddenLines != projection.hiddenLines)

            let currentTVText: String
            let textChanged: Bool
            if fromTextViewDidChangeIdentity && nextProjection.isIdentity && !forceTextSync {
                currentTVText = ""
                textChanged = false
            } else {
                currentTVText = tv.textStorage.string
                textChanged = (currentTVText != nextProjection.visibleText)
            }

            self.projection = nextProjection
            let previousRaw = lastSyncedRawText
            let previousCaret = lastSyncedRawCaret
            let isExternalRawMutation = allowExternalUndoRegistration && !forceTextSync && currentRawText != previousRaw

            lastAppliedRevision = currentRevision
            lastAppliedFoldRevision = currentFoldRevision
            let postPruneDismissedCount = overlayManager.dismissedGhostCount
            lastAppliedStyleConfig = ApplyStyleConfig(
                themeID: styleConfig.themeID,
                isDark: styleConfig.isDark,
                isHighContrast: styleConfig.isHighContrast,
                oledBlack: styleConfig.oledBlack,
                fontChoice: styleConfig.fontChoice,
                fontSize: styleConfig.fontSize,
                formatMode: styleConfig.formatMode,
                ghostMathEnabled: styleConfig.ghostMathEnabled,
                smartTypingEnabled: styleConfig.smartTypingEnabled,
                dataDetectionEnabled: styleConfig.dataDetectionEnabled,
                headingFoldingEnabled: styleConfig.headingFoldingEnabled,
                autocorrectEnabled: styleConfig.autocorrectEnabled,
                keyboardToolbarEnabled: styleConfig.keyboardToolbarEnabled,
                calendarHandoffEnabled: styleConfig.calendarHandoffEnabled,
                occurFilterEnabled: styleConfig.occurFilterEnabled,
                arrangeAndSweepTasksEnabled: styleConfig.arrangeAndSweepTasksEnabled,
                copyRichTextEnabled: styleConfig.copyRichTextEnabled,
                cleanTrackingLinksEnabled: styleConfig.cleanTrackingLinksEnabled,
                dailyDateDividerEnabled: styleConfig.dailyDateDividerEnabled,
                prependCapturesEnabled: styleConfig.prependCapturesEnabled,
                biometricLockEnabled: styleConfig.biometricLockEnabled,
                keepScreenAwakeEnabled: styleConfig.keepScreenAwakeEnabled,
                isSyncActive: styleConfig.isSyncActive,
                contentSizeCategory: styleConfig.contentSizeCategory,
                spanCount: styleConfig.spanCount,
                ghostCount: styleConfig.ghostCount,
                dismissedGhostCount: postPruneDismissedCount
            )
            if styleChanged || foldChanged || forceTextSync || forceFullStyle || postPruneDismissedCount != styleConfig.dismissedGhostCount {
                styleGeneration += 1
                lastAppliedStyleFingerprint = String(styleGeneration)
            }
            lastSyncedRawText = currentRawText
            var effectiveDirtyRange = pendingDirtyVisibleRange
            pendingDirtyVisibleRange = nil

            isApplyingProgrammaticUpdate = true
            let prevSel = tv.selectedRange
            var didReplaceFullText = false
            if textChanged {
                if isExternalRawMutation {
                    registerExternalCompactUndo(fromRaw: previousRaw, fromCaret: previousCaret, toRaw: currentRawText, toCaret: requestedRawCaret ?? store.liveCursorUTF16, in: tv)
                }
                if !forceTextSync,
                   let diff = EditorTextTransforms.minimalUTF16Diff(from: currentTVText, to: nextProjection.visibleText),
                   diff.range.location + diff.range.length <= tv.textStorage.length {
                    tv.textStorage.replaceCharacters(in: diff.range, with: diff.replacement)
                    let replLen = (diff.replacement as NSString).length
                    if !foldTopologyChanged && !(isExternalRawMutation && (diff.range.length > 16_384 || replLen > 16_384)) {
                        effectiveDirtyRange = NSRange(location: diff.range.location, length: replLen)
                    } else {
                        didReplaceFullText = true
                    }
                } else {
                    tv.text = nextProjection.visibleText
                    didReplaceFullText = true
                }
            } else if effectiveDirtyRange == nil && !forceFullStyle && !forceTextSync {
                // IME commits arrive via textViewDidChange without setting pendingDirtyVisibleRange.
                effectiveDirtyRange = tv.selectedRange
            }

            let needsFullStylePass = forceFullStyle || forceTextSync || didReplaceFullText || foldTopologyChanged
            styler.applyStyling(
                to: tv,
                analysis: store.analysis,
                projection: nextProjection,
                preferences: preferences,
                palette: palette,
                bufferRevision: currentRevision,
                foldRevision: currentFoldRevision,
                dirtyVisibleRange: needsFullStylePass ? nil : effectiveDirtyRange,
                forceFullPass: needsFullStylePass
            )

            let maxLen = tv.textStorage.length
            let targetRange: NSRange = didTriggerJumpToBottom
                ? NSRange(location: maxLen, length: 0)
                : (requestedRawCaret.map { NSRange(location: mapRawToVisibleCaret($0, fallbackLength: maxLen), length: 0) }
                   ?? NSRange(location: min(prevSel.location, maxLen), length: min(prevSel.length, max(0, maxLen - min(prevSel.location, maxLen)))))
            if tv.selectedRange != targetRange { tv.selectedRange = targetRange }
            lastSyncedRawCaret = projection.visibleToRawOffset(targetRange.location)
            isApplyingProgrammaticUpdate = false

            if didTriggerQuickCapture {
                requestQuickCaptureFocus(in: tv)
            }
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
                styler.scheduleDataDetector(in: tv, analysis: store.analysis, projection: nextProjection, preferences: preferences, palette: palette, bufferRevision: currentRevision, foldRevision: currentFoldRevision, delayMs: 300)
            } else {
                styler.cancelPendingWork()
            }
            schedulePendingInsertSnippetIfNeeded(pendingInsertSnippet, in: tv)
        }

        func refreshAccessoryBar(in tv: ScratchUITextView) {
            guard preferences.keyboardToolbarEnabled else { return }
            ownedAccessoryBar?.applyStyle(
                palette: palette,
                markdownEnabled: preferences.markdownEnabled,
                orgModeEnabled: preferences.orgModeEnabled,
                headingFoldingEnabled: preferences.headingFoldingEnabled,
                ghostMathEnabled: preferences.ghostMathEnabled,
                canUndo: tv.undoManager?.canUndo ?? false,
                canRedo: tv.undoManager?.canRedo ?? false
            )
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

        func unfoldIfMutationTouchesFolded(_ rawRanges: [NSRange], in tv: ScratchUITextView) -> Bool {
            guard !projection.isIdentity else { return false }
            var seenLines = Set<Int>()
            var touched: [ScratchbufOrgHeadingDTO] = []
            for rawRange in rawRanges {
                for heading in projection.touchedFoldedHeadings(forRawRange: rawRange, headings: store.analysis.headings, isFolded: { store.foldVisibility(for: $0) != .expanded }) {
                    if seenLines.insert(heading.line).inserted {
                        touched.append(heading)
                    }
                }
            }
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

        func exceedsBufferLimit(replacing rawRanges: [NSRange], with replacement: String) -> Bool {
            let ns = store.bufferText as NSString
            var removedBytes = 0
            for rawRange in rawRanges {
                guard rawRange.location >= 0, rawRange.location + rawRange.length <= ns.length else { continue }
                removedBytes += ns.substring(with: rawRange).utf8.count
            }
            let addedBytes = replacement.utf8.count * rawRanges.count
            return (store.bufferText.utf8.count - removedBytes + addedBytes) > ScratchbufBranding.maxBufferBytes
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

            pendingDirtyVisibleRange = NSRange(location: mapRawToVisibleCaret(rawRange.location, fallbackLength: tv.textStorage.length), length: replLen)
            store.requestedCursorLocation = nextSel.length == 0 ? nextSel.location : nil
            store.shouldScrollToRequestedCursor = false
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false)
            if nextSel.length > 0 {
                let maxLen = tv.textStorage.length
                let visStart = mapRawToVisibleCaret(nextSel.location, fallbackLength: maxLen, isEndBound: false)
                let visEnd = mapRawToVisibleCaret(nextSel.location + nextSel.length, fallbackLength: maxLen, isEndBound: true)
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

        @discardableResult
        func replaceRawRangeUndoably(_ rawRange: NSRange, with replacement: String, targetRawCaret: Int? = nil, targetRawSelection: NSRange? = nil, in tv: ScratchUITextView) -> Bool {
            didRewriteBufferDuringReplace = false
            if unfoldIfMutationTouchesFolded(rawRange, in: tv) { return false }
            if exceedsBufferLimit(replacing: rawRange, with: replacement) { store.showToast("Buffer reached the 1 MB limit.", isError: true); return false }
            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: rawRange.location),
               let endPos = tv.position(from: tv.beginningOfDocument, offset: rawRange.location + rawRange.length),
               let textRange = tv.textRange(from: startPos, to: endPos) {
                activeCoalesceBox = nil
                pendingDirtyVisibleRange = NSRange(location: rawRange.location, length: (replacement as NSString).length)
                tv.replace(textRange, withText: replacement)
                if !didRewriteBufferDuringReplace {
                    let maxLen = tv.textStorage.length
                    if let sel = targetRawSelection {
                        let loc = min(max(0, sel.location), maxLen)
                        tv.selectedRange = NSRange(location: loc, length: min(max(0, sel.length), maxLen - loc))
                    } else if let caret = targetRawCaret {
                        tv.selectedRange = NSRange(location: min(max(0, caret), maxLen), length: 0)
                    }
                }
                refreshAccessoryBar(in: tv)
            } else {
                let targetSel = targetRawSelection ?? NSRange(location: targetRawCaret ?? (rawRange.location + (replacement as NSString).length), length: 0)
                applyCompactRawMutation(rawRange: rawRange, replacement: replacement, targetRawSelection: targetSel, in: tv)
            }
            return true
        }

        func triggerLiveTextCameraScan(in tv: ScratchUITextView) {
            guard !isPrivacyLocked else { return }
            guard tv.window != nil else {
                Task { @MainActor [weak self, weak tv] in
                    guard let self, let tv, !self.isPrivacyLocked, tv.window != nil else { return }
                    self.triggerLiveTextCameraScan(in: tv)
                }
                return
            }
            if !tv.isFirstResponder {
                tv.becomeFirstResponder()
            }
            if tv.canPerformAction(#selector(UIResponder.captureTextFromCamera(_:)), withSender: nil) {
                haptics.subtleTap()
                tv.captureTextFromCamera(nil)
            } else {
                store.showToast("Camera Text Scan is unavailable on this device")
            }
        }

        private func isDailyDividerAlreadyCheckedToday(now: Date = Date()) -> Bool {
            let nowRef = now.timeIntervalSinceReferenceDate
            return !lastCheckedDayKey.isEmpty && nowRef >= lastCheckedDayStart && nowRef < lastCheckedDayEnd
        }

        private func shouldCheckDailyDividerToday(now: Date = Date()) -> Bool {
            guard preferences.dailyDateDividerEnabled else { return false }
            if isDailyDividerAlreadyCheckedToday(now: now) {
                return false
            }
            let calendar = Calendar.current
            let startOfDay = calendar.startOfDay(for: now)
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay.addingTimeInterval(86_400)
            let comps = calendar.dateComponents([.year, .month, .day], from: now)
            let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            lastCheckedDayStart = startOfDay.timeIntervalSinceReferenceDate
            lastCheckedDayEnd = endOfDay.timeIntervalSinceReferenceDate
            guard dayKey != lastCheckedDayKey else { return false }
            lastCheckedDayKey = dayKey
            return true
        }

        private func tryInsertDailyDateDividerBeforeEOFEdit(newVisibleText: String, in tv: ScratchUITextView) -> Bool {
            guard preferences.dailyDateDividerEnabled,
                  !isDailyDividerAlreadyCheckedToday(),
                  projection.isIdentity,
                  !(tv.undoManager?.isUndoing ?? false),
                  !(tv.undoManager?.isRedoing ?? false),
                  !newVisibleText.isEmpty else {
                return false
            }
            let previousRaw = store.bufferText
            let prevLen = (previousRaw as NSString).length
            guard let diff = EditorTextTransforms.minimalUTF16Diff(from: previousRaw, to: newVisibleText),
                  diff.range.length == 0,
                  !diff.replacement.isEmpty,
                  diff.range.location == prevLen else {
                return false
            }
            let wasWhitespaceOnly = previousRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard wasWhitespaceOnly || !preferences.prependCapturesEnabled else { return false }

            let now = Date()
            guard shouldCheckDailyDividerToday(now: now) else { return false }
            guard !ScratchbufBufferTools.bufferContainsDailyDivider(previousRaw, for: now) else { return false }

            let heading = ScratchbufBufferTools.dailyDateHeading(for: now, formatMode: preferences.formatMode)
            let sep = wasWhitespaceOnly ? "" : (previousRaw.hasSuffix("\n") ? "\n" : "\n\n")
            let projectedBytes = (wasWhitespaceOnly ? 0 : previousRaw.utf8.count)
                + sep.utf8.count
                + heading.utf8.count
                + 1
                + diff.replacement.utf8.count
            guard projectedBytes <= ScratchbufBranding.maxBufferBytes else { return false }

            let dividedText = (wasWhitespaceOnly ? "" : (previousRaw + sep)) + heading + "\n" + diff.replacement
            guard dividedText.utf8.count <= ScratchbufBranding.maxBufferBytes else { return false }
            guard store.updateBufferText(dividedText, preferences: preferences) else { return false }

            didRewriteBufferDuringReplace = true
            let endOffset = (dividedText as NSString).length
            lastSyncedRawText = newVisibleText
            lastSyncedRawCaret = (newVisibleText as NSString).length
            store.requestedCursorLocation = endOffset
            store.shouldScrollToRequestedCursor = true
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: true)
            return true
        }

        private func maybeInsertDailyDateDividerOnFirstEdit(in tv: ScratchUITextView) {
            guard preferences.dailyDateDividerEnabled else { return }
            guard !(tv.undoManager?.isUndoing ?? false), !(tv.undoManager?.isRedoing ?? false) else { return }
            guard !store.bufferText.isEmpty else { return }
            guard shouldCheckDailyDividerToday() else { return }

            let beforeText = store.bufferText
            let beforeRawSel = projection.visibleToRawRange(clampedVisibleSelection(in: tv))
            guard store.ensureDailyDateDividerIfNeeded(preferences: preferences) else { return }

            didRewriteBufferDuringReplace = true
            let afterText = store.bufferText
            var targetRawLoc = beforeRawSel.location
            if let diff = EditorTextTransforms.minimalUTF16Diff(from: beforeText, to: afterText) {
                let delta = (diff.replacement as NSString).length - diff.range.length
                if diff.range.location < beforeRawSel.location
                    || (diff.range.location == 0 && beforeRawSel.location == 0 && preferences.prependCapturesEnabled) {
                    targetRawLoc = max(0, beforeRawSel.location + delta)
                }
            }
            let afterLen = (afterText as NSString).length
            targetRawLoc = min(max(0, targetRawLoc), afterLen)
            store.requestedCursorLocation = targetRawLoc
            store.shouldScrollToRequestedCursor = false
            applyAll(to: tv, palette: palette, forceTextSync: false, allowExternalUndoRegistration: true)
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

        public func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
            let validRanges = ranges.map(\.rangeValue).filter { $0.location != NSNotFound }
            guard let firstRange = validRanges.first else { return UIMenu(children: suggestedActions) }
            let unionRange = validRanges.dropFirst().reduce(firstRange) { NSUnionRange($0, $1) }
            return buildCustomEditMenu(for: unionRange, textView: textView, suggestedActions: suggestedActions)
        }

        private func buildCustomEditMenu(for range: NSRange, textView: UITextView, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let storageLen = textView.textStorage.length
            guard storageLen > 0, range.location != NSNotFound else { return UIMenu(children: suggestedActions) }
            let visibleText = textView.textStorage.string
            let ns = visibleText as NSString
            let clampedLoc = min(max(0, range.location), storageLen)
            let clampedLen = min(max(0, range.length), storageLen - clampedLoc)
            let clampedRange = NSRange(location: clampedLoc, length: clampedLen)
            let scratchTV = textView as? ScratchUITextView
            var customElements: [UIMenuElement] = []

            if clampedRange.length > 0 {
                let selectedText = ns.substring(with: clampedRange)

                if preferences.textTransformsEnabled, let tv = scratchTV {
                    func makeTransformAction(_ title: String, systemImage: String, transform: ScratchbufSelectionTransform) -> UIAction {
                        UIAction(title: title, image: UIImage(systemName: systemImage)) { [weak self, weak tv] _ in
                            guard let self, let tv else { return }
                            self.applySelectionTransform(transform, visibleRange: clampedRange, in: tv)
                        }
                    }

                    let caseMenu = UIMenu(
                        title: "Case",
                        image: UIImage(systemName: "textformat.size"),
                        children: [
                            makeTransformAction("UPPERCASE", systemImage: "textformat.size.larger", transform: .uppercase),
                            makeTransformAction("lowercase", systemImage: "textformat.size.smaller", transform: .lowercase),
                            makeTransformAction("Title Case", systemImage: "textformat.abc", transform: .titleCase),
                        ]
                    )

                    let prefixMenu = UIMenu(
                        title: "Toggle Prefix",
                        image: UIImage(systemName: "list.bullet"),
                        children: [
                            makeTransformAction("Bullet (- )", systemImage: "list.bullet", transform: .toggleBulletPrefix),
                            makeTransformAction("Checkbox (- [ ] )", systemImage: "checklist", transform: .toggleCheckboxPrefix),
                            makeTransformAction("Quote (> )", systemImage: "text.quote", transform: .toggleQuotePrefix),
                        ]
                    )

                    var transformChildren: [UIMenuElement] = [
                        makeTransformAction("Sort A → Z", systemImage: "arrow.up.arrow.down", transform: .sortAscending),
                        makeTransformAction("Sort Z → A", systemImage: "arrow.up.arrow.down", transform: .sortDescending),
                        makeTransformAction("Deduplicate Lines", systemImage: "line.3.horizontal.decrease", transform: .deduplicateLines),
                        makeTransformAction("Unwrap / Join Lines", systemImage: "text.justify.left", transform: .unwrapJoinLines),
                        makeTransformAction("Remove Blank Lines", systemImage: "text.badge.minus", transform: .removeBlankLines),
                        caseMenu,
                        prefixMenu,
                    ]

                    if ScratchbufSelectionTransform.isValidJSON(selectedText) {
                        transformChildren.append(makeTransformAction("Pretty-Print JSON", systemImage: "curlybraces", transform: .prettyPrintJSON))
                        transformChildren.append(makeTransformAction("Minify JSON", systemImage: "curlybraces.square", transform: .minifyJSON))
                    }

                    customElements.append(UIMenu(
                        title: "Transform",
                        image: UIImage(systemName: "textformat"),
                        children: transformChildren
                    ))
                }

                if preferences.copyRichTextEnabled {
                    let copyRichAction = UIAction(
                        title: "Copy as Rich Text",
                        image: UIImage(systemName: "doc.richtext")
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.haptics.subtleTap()
                        self.store.copyAsRichText(selectedText, preferences: self.preferences)
                    }
                    customElements.append(copyRichAction)
                }
            } else if preferences.blockSectionActionsEnabled {
                let rawText = store.bufferText
                let rawNS = rawText as NSString
                let rawLoc = projection.visibleToRawOffset(clampedRange.location, isEndBound: false)
                if let rawBlockRange = ScratchbufBufferTools.blockRange(in: rawText, around: rawLoc),
                   rawBlockRange.length > 0,
                   rawBlockRange.location + rawBlockRange.length <= rawNS.length {
                    let blockText = rawNS.substring(with: rawBlockRange)
                    let copyBlockAction = UIAction(
                        title: "Copy Block",
                        image: UIImage(systemName: "doc.on.doc")
                    ) { [weak self] _ in
                        guard let self else { return }
                        UIPasteboard.general.string = blockText
                        self.haptics.subtleTap()
                        self.store.showToast("Copied block")
                    }
                    customElements.append(copyBlockAction)

                    if let tv = scratchTV {
                        let copyAndClearBlockAction = UIAction(
                            title: "Copy & Clear Block",
                            image: UIImage(systemName: "scissors"),
                            attributes: .destructive
                        ) { [weak self, weak tv] _ in
                            guard let self, let tv else { return }
                            self.copyAndClearBlock(rawBlockRange: rawBlockRange, in: tv)
                        }
                        customElements.append(copyAndClearBlockAction)
                    }
                }
            }

            if preferences.calendarHandoffEnabled {
                let extractRange: NSRange = clampedRange.length > 0
                    ? clampedRange
                    : EditorTextTransforms.strictLFLineContentRange(in: ns, lineRange: EditorTextTransforms.strictLFLineRange(in: ns, at: clampedRange.location))
                if extractRange.length > 0 {
                    let extracted = ns.substring(with: extractRange).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !extracted.isEmpty {
                        let calendarAction = UIAction(title: "Add to Calendar…", image: UIImage(systemName: "calendar.badge.plus")) { [weak self] _ in
                            guard let self else { return }
                            self.haptics.subtleTap()
                            self.store.requestCalendarHandoff(for: extracted)
                        }
                        customElements.append(calendarAction)
                    }
                }
            }

            guard !customElements.isEmpty else { return UIMenu(children: suggestedActions) }
            return UIMenu(children: suggestedActions + customElements)
        }

        public func textViewWritingToolsWillBegin(_ textView: UITextView) {
            guard let scratchTV = textView as? ScratchUITextView else { return }
            if !store.foldState.foldedHeadings.isEmpty || !projection.isIdentity {
                let rawSel = projection.visibleToRawRange(clampedVisibleSelection(in: scratchTV))
                store.setAllFoldVisibilities(.expanded, preferences: preferences)
                if scratchTV.markedTextRange != nil { scratchTV.unmarkText() }
                isWritingToolsActive = false
                applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                let fullLen = scratchTV.textStorage.length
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

        public func textView(_ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String) -> Bool {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, let scratchTV = textView as? ScratchUITextView else { return true }
            let visibleRanges = ranges.map(\.rangeValue).filter { $0.location != NSNotFound }
            guard let primaryRange = visibleRanges.first else { return true }

            if visibleRanges.count > 1 {
                let rawRanges = visibleRanges.map { projection.visibleToRawRange($0) }
                if scratchTV.markedTextRange != nil {
                    let nonEmptyRaw = zip(visibleRanges, rawRanges).compactMap { $0.0.length > 0 ? $0.1 : nil }
                    return !(!nonEmptyRaw.isEmpty && unfoldIfMutationTouchesFolded(nonEmptyRaw, in: scratchTV))
                }
                if unfoldIfMutationTouchesFolded(rawRanges, in: scratchTV) { return false }
                if exceedsBufferLimit(replacing: rawRanges, with: text) {
                    store.showToast("Buffer reached the 1 MB limit.", isError: true)
                    return false
                }
                if !projection.isIdentity {
                    for rawR in rawRanges.sorted(by: { $0.location > $1.location }) {
                        applyCompactRawMutation(rawRange: rawR, replacement: text, allowCoalesce: false, in: scratchTV)
                    }
                    return false
                }
                let unionVis = visibleRanges.dropFirst().reduce(primaryRange) { NSUnionRange($0, $1) }
                let addedLen = (text as NSString).length * visibleRanges.count
                pendingDirtyVisibleRange = NSRange(location: unionVis.location, length: max(1, unionVis.length + addedLen))
                return true
            }

            let range = primaryRange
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
                if !text.isEmpty {
                    maybeInsertDailyDateDividerOnFirstEdit(in: scratchTV)
                }
                return false
            }
            pendingDirtyVisibleRange = NSRange(location: range.location, length: max(1, (text as NSString).length))
            return true
        }

        /// Reconciles a deferred local IME/dictation edit delta against a concurrently updated `store.bufferText`
        /// (e.g., Peer Sync or iCloud pull that arrived while `markedTextRange != nil`) without clobbering either edit.
        internal static func mergeDeferredUserDelta(
            rawRange userRange: NSRange,
            replacement userReplacement: String,
            into currentStoreText: String,
            fromBase baseRawText: String
        ) -> (mergedText: String, targetCaret: Int) {
            let currentNS = currentStoreText as NSString
            let userEnd = userRange.location + userRange.length
            let userReplLen = (userReplacement as NSString).length

            let targetLoc: Int
            let targetLen: Int
            if let extDiff = EditorTextTransforms.minimalUTF16Diff(from: baseRawText, to: currentStoreText) {
                let extLoc = extDiff.range.location
                let extLen = extDiff.range.length
                let extEnd = extLoc + extLen
                let extReplLen = (extDiff.replacement as NSString).length

                if extEnd <= userRange.location {
                    // External edit strictly preceded user edit; shift user range by external length delta.
                    targetLoc = max(0, min(currentNS.length, userRange.location + (extReplLen - extLen)))
                    targetLen = min(userRange.length, max(0, currentNS.length - targetLoc))
                } else if extLoc >= userEnd {
                    // External edit strictly followed user edit; user coordinates remain valid.
                    targetLoc = max(0, min(currentNS.length, userRange.location))
                    targetLen = min(userRange.length, max(0, currentNS.length - targetLoc))
                } else {
                    // Overlapping edits: preserve external edit and insert user's committed text right after it.
                    targetLoc = max(0, min(currentNS.length, extLoc + extReplLen))
                    targetLen = 0
                }
            } else {
                targetLoc = max(0, min(currentNS.length, userRange.location))
                targetLen = min(userRange.length, max(0, currentNS.length - targetLoc))
            }

            let clampedRange = NSRange(location: targetLoc, length: targetLen)
            let mergedText = currentNS.replacingCharacters(in: clampedRange, with: userReplacement)
            return (mergedText, targetLoc + userReplLen)
        }

        public func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, let scratchTV = textView as? ScratchUITextView else { return }
            scratchTV.updatePlaceholder(isEmpty: scratchTV.textStorage.length == 0)
            guard scratchTV.markedTextRange == nil else { return }
            let newVisibleText = scratchTV.text ?? ""

            // Guard against stale text clobbering a Peer Sync / iCloud update that arrived while
            // `markedTextRange != nil` (CJK IME or Voice Dictation) deferred `applyAll`.
            if lastAppliedRevision != store.bufferRevision {
                let baseVisible = projection.isIdentity ? lastSyncedRawText : projection.visibleText
                if let visDiff = EditorTextTransforms.minimalUTF16Diff(from: baseVisible, to: newVisibleText) {
                    let rawRange = projection.isIdentity ? visDiff.range : projection.visibleToRawRange(visDiff.range)
                    let merged = Self.mergeDeferredUserDelta(
                        rawRange: rawRange,
                        replacement: visDiff.replacement,
                        into: store.bufferText,
                        fromBase: lastSyncedRawText
                    )
                    if store.updateBufferText(merged.mergedText, preferences: preferences) {
                        lastSyncedRawText = merged.mergedText
                        store.requestedCursorLocation = merged.targetCaret
                        store.shouldScrollToRequestedCursor = false
                        applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                        maybeInsertDailyDateDividerOnFirstEdit(in: scratchTV)
                    } else {
                        applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                    }
                } else {
                    // IME composition cancelled with no local edit — apply the deferred external text cleanly.
                    applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                }
                return
            }

            var didCommitEdit = false
            if projection.isIdentity {
                if tryInsertDailyDateDividerBeforeEOFEdit(newVisibleText: newVisibleText, in: scratchTV) {
                    return
                }
                if store.updateBufferText(newVisibleText, preferences: preferences) {
                    lastSyncedRawText = newVisibleText
                    didCommitEdit = true
                    applyAll(to: scratchTV, palette: palette, forceTextSync: false, allowExternalUndoRegistration: false, fromTextViewDidChangeIdentity: true)
                } else {
                    applyAll(to: scratchTV, palette: palette, forceTextSync: true, allowExternalUndoRegistration: false)
                }
            } else if let diff = EditorTextTransforms.minimalUTF16Diff(from: projection.visibleText, to: newVisibleText) {
                let rawRange = projection.visibleToRawRange(diff.range)
                if unfoldIfMutationTouchesFolded(rawRange, in: scratchTV) { return }
                applyCompactRawMutation(rawRange: rawRange, replacement: diff.replacement, allowCoalesce: false, in: scratchTV)
                didCommitEdit = true
            }
            if didCommitEdit {
                maybeInsertDailyDateDividerOnFirstEdit(in: scratchTV)
            }
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isWritingToolsActive, let scratchTV = textView as? ScratchUITextView else { return }
            let rawRange = projection.visibleToRawRange(scratchTV.selectedRange)
            lastSyncedRawCaret = rawRange.location
            store.updateLiveCursorAndScroll(location: rawRange.location, length: rawRange.length, scrollY: Double(scratchTV.contentOffset.y))
            if overlayManager.currentGhostCaretLine(in: scratchTV, store: store, preferences: preferences, projection: projection) != overlayManager.lastOverlayGhostCaretLine {
                refreshOverlays(in: scratchTV, force: true)
            } else if (UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning),
                      EditorTextTransforms.strictLFLineIndex(in: store.bufferText as NSString, at: rawRange.location) != overlayManager.lastAccessibilityCaretLine {
                overlayManager.updateAccessibilityCustomActions(in: scratchTV, store: store, preferences: preferences, projection: projection)
            }
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            store.liveScrollOffsetY = scrollView.contentOffset.y.isFinite ? max(0, Double(scrollView.contentOffset.y)) : 0
            if abs(scrollView.contentOffset.y - overlayManager.lastOverlayOffsetY) > 90, let tv = scrollView as? ScratchUITextView {
                styler.ensureStyledForViewport(in: tv, analysis: store.analysis, projection: projection, preferences: preferences, palette: palette, bufferRevision: store.bufferRevision, foldRevision: store.foldRevision)
                refreshOverlays(in: tv, force: true)
            }
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { finishScrollPass(in: scrollView) } }
        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishScrollPass(in: scrollView) }
        public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { finishScrollPass(in: scrollView) }

        private func finishScrollPass(in scrollView: UIScrollView) {
            store.commitLiveScrollAndCursorToFoldState()
            guard let tv = scrollView as? ScratchUITextView else { return }
            styler.ensureStyledForViewport(in: tv, analysis: store.analysis, projection: projection, preferences: preferences, palette: palette, bufferRevision: store.bufferRevision, foldRevision: store.foldRevision)
            refreshOverlays(in: tv, force: true)
            if preferences.dataDetectionEnabled {
                styler.scheduleDataDetector(in: tv, analysis: store.analysis, projection: projection, preferences: preferences, palette: palette, bufferRevision: store.bufferRevision, foldRevision: store.foldRevision, delayMs: 300)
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
