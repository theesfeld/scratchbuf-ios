// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

// MARK: - Lossless Visible Projection (Org-Mode Folding Bidirectional UTF-16 Map)

public struct VisibleProjection: Sendable {
    public struct LineSegment: Sendable {
        public let rawLine: Int
        public let rawStart: Int
        public let rawLength: Int
        public let visibleStart: Int
        public let visibleLength: Int
    }

    public let visibleText: String
    public let segments: [LineSegment]
    public let hiddenLines: Set<Int>
    public let isIdentity: Bool

    public static func build(rawText: String, hiddenLines: Set<Int>) -> VisibleProjection {
        if hiddenLines.isEmpty {
            return VisibleProjection(
                visibleText: rawText,
                segments: [],
                hiddenLines: [],
                isIdentity: true
            )
        }

        let ns = rawText as NSString
        let totalLen = ns.length
        var segments: [LineSegment] = []
        var visibleOut = String()
        visibleOut.reserveCapacity(rawText.count)

        var rawPos = 0
        var visPos = 0
        var lineIdx = 0

        while rawPos < totalLen {
            let lineRange = ns.lineRange(for: NSRange(location: rawPos, length: 0))
            let segLen = lineRange.length
            if !hiddenLines.contains(lineIdx) {
                let piece = ns.substring(with: lineRange)
                visibleOut.append(piece)
                segments.append(
                    LineSegment(
                        rawLine: lineIdx,
                        rawStart: lineRange.location,
                        rawLength: segLen,
                        visibleStart: visPos,
                        visibleLength: segLen
                    )
                )
                visPos += segLen
            }
            rawPos = lineRange.location + lineRange.length
            lineIdx += 1
        }

        return VisibleProjection(
            visibleText: visibleOut,
            segments: segments,
            hiddenLines: hiddenLines,
            isIdentity: false
        )
    }

    /// Maps a raw UTF-16 offset into visible text coordinates.
    /// Uses strict `<` for start/point lookups so hidden lines immediately following a visible segment never alias onto visible lines.
    public func rawToVisible(_ rawOffset: Int, isEndBound: Bool = false) -> Int? {
        if isIdentity { return rawOffset }
        for seg in segments {
            let segEnd = seg.rawStart + seg.rawLength
            if isEndBound {
                if rawOffset >= seg.rawStart && rawOffset <= segEnd {
                    return seg.visibleStart + (rawOffset - seg.rawStart)
                }
            } else {
                if rawOffset >= seg.rawStart && rawOffset < segEnd {
                    return seg.visibleStart + (rawOffset - seg.rawStart)
                }
            }
        }
        if let last = segments.last, rawOffset == last.rawStart + last.rawLength {
            return last.visibleStart + last.visibleLength
        }
        return nil
    }

    public func visibleToRawRange(_ visRange: NSRange) -> NSRange {
        if isIdentity { return visRange }
        let start = visibleToRawOffset(visRange.location)
        let end = visibleToRawOffset(visRange.location + visRange.length)
        return NSRange(location: start, length: max(0, end - start))
    }

    public func visibleToRawOffset(_ visOffset: Int) -> Int {
        if isIdentity { return visOffset }
        for seg in segments {
            let visEnd = seg.visibleStart + seg.visibleLength
            if visOffset >= seg.visibleStart && visOffset < visEnd {
                return seg.rawStart + (visOffset - seg.visibleStart)
            }
        }
        if let last = segments.last {
            return last.rawStart + last.rawLength
        }
        return 0
    }

    /// True if a raw edit range crosses into any hidden Org-mode subtree lines.
    public func crossesHiddenLines(rawRange: NSRange, rawText: String) -> Bool {
        if isIdentity || hiddenLines.isEmpty { return false }
        let ns = rawText as NSString
        guard rawRange.location >= 0, rawRange.location <= ns.length else { return false }
        var pos = 0
        var lineIdx = 0
        let total = ns.length
        while pos < total {
            let lr = ns.lineRange(for: NSRange(location: pos, length: 0))
            if hiddenLines.contains(lineIdx) {
                let editEnd = rawRange.location + rawRange.length
                if rawRange.length > 0 && !(editEnd <= lr.location || rawRange.location >= lr.location + lr.length) {
                    return true
                }
            }
            pos = lr.location + lr.length
            lineIdx += 1
        }
        return false
    }
}

// MARK: - Expanded-Hitbox Overlay Buttons (44x44pt HIG Compliance)

private final class GhostPillButton: UIButton {
    var ghostDTO: ScratchbufMathGhostDTO?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let vPad = max(0, (44 - bounds.height) / 2)
        let extraRight = max(12, 44 - bounds.width - 2)
        let expanded = CGRect(
            x: bounds.minX - 2,
            y: bounds.minY - vPad,
            width: bounds.width + 2 + extraRight,
            height: bounds.height + vPad * 2
        )
        return expanded.contains(point)
    }
}

private final class ExpandedHitButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let hPad = max(0, (44 - bounds.width) / 2)
        let vPad = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -hPad, dy: -vPad).contains(point)
    }
}

// MARK: - TextKit 2 ScratchUITextView (Zero Layout Loops, Native UIPasteControl Plain-Text Paste)

public final class ScratchUITextView: UITextView {
    public var orgModeEnabled: Bool = false {
        didSet {
            if oldValue != orgModeEnabled {
                lastLayoutWidth = -1
                setNeedsLayout()
            }
        }
    }
    public var onPlainTextPasteRequest: (@MainActor (String) -> Void)?
    public var onEmptyClipboardPaste: (@MainActor () -> Void)?
    public var onHardwareShortcut: (@MainActor (String) -> Void)?
    public var onLayoutWidthChanged: (@MainActor () -> Void)?

    private var lastLayoutWidth: CGFloat = -1
    private var lastPlaceholderFontSize: CGFloat = 0
    private let placeholderLabel = UILabel()

    /// Dynamic Type–scaled clearance under the floating single-layer Liquid Glass `*scratch* ▾` top pill.
    private var scaledTopChromeInset: CGFloat {
        min(104, ceil(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 44)) + 18)
    }

    public init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        isFindInteractionEnabled = true
        autocorrectionType = .default
        smartQuotesType = .no
        smartDashesType = .no
        dataDetectorTypes = [.link, .phoneNumber]
        let pasteCfg = UIPasteConfiguration(forAccepting: NSString.self)
        pasteCfg.addTypeIdentifiers(forAccepting: NSURL.self)
        pasteConfiguration = pasteCfg

        accessibilityLabel = "*scratch* buffer"
        accessibilityHint = "Start typing, paste text, or enter math ending with equals"

        placeholderLabel.text = "Start typing… paste anything or try 5+5="
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: ScratchUITextView, _) in
            self.lastLayoutWidth = -1
            self.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func updatePlaceholder(isEmpty: Bool, font: UIFont, color: UIColor) {
        placeholderLabel.isHidden = !isEmpty
        placeholderLabel.font = font
        placeholderLabel.textColor = color
        if abs(font.pointSize - lastPlaceholderFontSize) > 0.25 {
            lastPlaceholderFontSize = font.pointSize
            layoutPlaceholder()
        }
    }

    private func layoutPlaceholder() {
        let availW = max(80, bounds.width - textContainerInset.left - textContainerInset.right - (textContainer.lineFragmentPadding * 2))
        let fitted = placeholderLabel.sizeThatFits(CGSize(width: availW, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(
            x: textContainerInset.left + textContainer.lineFragmentPadding,
            y: textContainerInset.top,
            width: availW,
            height: max(24, ceil(fitted.height))
        )
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // Compute centered 760pt iPad editorial column strictly inside UIKit layoutSubviews (zero SwiftUI @State loop)
        if abs(bounds.width - lastLayoutWidth) > 0.5 && bounds.width > 0 {
            lastLayoutWidth = bounds.width
            let maxColumn: CGFloat = 760
            let isWide = bounds.width > 808
            let baseHInset: CGFloat = isWide ? floor((bounds.width - maxColumn) / 2.0) : 16
            let leftInset: CGFloat = orgModeEnabled ? max(baseHInset, 44) : baseHInset
            let topInset = scaledTopChromeInset
            textContainerInset = UIEdgeInsets(
                top: topInset,
                left: leftInset,
                bottom: 140,
                right: baseHInset
            )
            verticalScrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
            layoutPlaceholder()
            onLayoutWidthChanged?()
        }
    }

    /// Invoked directly by `UIPasteControl` with zero iOS "Allow Paste" banner.
    public override func paste(itemProviders: [NSItemProvider]) {
        guard !itemProviders.isEmpty else {
            onEmptyClipboardPaste?()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var extracted: String?
            for provider in itemProviders {
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let str = await Self.loadString(from: provider, typeID: UTType.plainText.identifier),
                   !str.isEmpty {
                    extracted = str
                    break
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let str = await Self.loadString(from: provider, typeID: UTType.url.identifier),
                   !str.isEmpty {
                    extracted = str
                    break
                }
            }
            guard let raw = extracted, !raw.isEmpty else {
                self.onEmptyClipboardPaste?()
                return
            }
            let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            self.onPlainTextPasteRequest?(cleaned)
        }
    }

    private static func loadString(from provider: NSItemProvider, typeID: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeID, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let url = item as? URL {
                    continuation.resume(returning: url.absoluteString)
                } else if let attr = item as? NSAttributedString {
                    continuation.resume(returning: attr.string)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Always strips rich HTML formatting on Cmd+V or system menu Paste.
    public override func paste(_ sender: Any?) {
        let raw = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString
        guard let raw, !raw.isEmpty else {
            onEmptyClipboardPaste?()
            return
        }
        let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let handler = onPlainTextPasteRequest {
            handler(cleaned)
        } else if let range = selectedTextRange {
            replace(range, withText: cleaned)
        }
    }

    public override var keyCommands: [UIKeyCommand]? {
        var cmds: [UIKeyCommand] = [
            UIKeyCommand(title: "Settings", action: #selector(cmdSettings), input: ",", modifierFlags: .command),
            UIKeyCommand(title: "Paste & Append to Bottom", action: #selector(cmdPasteAppend), input: "v", modifierFlags: [.command, .shift, .alternate]),
            UIKeyCommand(title: "Export Buffer", action: #selector(cmdExport), input: "e", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Pin / Unpin Current Line", action: #selector(cmdPin), input: "p", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Archive Snapshots", action: #selector(cmdArchives), input: "a", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Clear Buffer", action: #selector(cmdClear), input: UIKeyCommand.inputDelete, modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Insert Literal Newline", action: #selector(cmdLiteralNewline), input: "\r", modifierFlags: .shift),
            UIKeyCommand(title: "Cancel Ghost / Selection", action: #selector(cmdCancel), input: "g", modifierFlags: .control),
            UIKeyCommand(title: "Dismiss Ghost / Hide Keyboard", action: #selector(cmdEscape), input: UIKeyCommand.inputEscape, modifierFlags: []),
        ]
        if orgModeEnabled {
            cmds.append(UIKeyCommand(title: "Collapse / Expand All", action: #selector(cmdCollapseAll), input: "\t", modifierFlags: .shift))
            cmds.append(UIKeyCommand(title: "Toggle Checkbox", action: #selector(cmdToggleCheckbox), input: ".", modifierFlags: .command))
            cmds.append(UIKeyCommand(title: "Cycle Org Task State", action: #selector(cmdCycleTodo), input: "t", modifierFlags: [.command, .shift]))
        }
        return cmds
    }

    @objc private func cmdSettings() { onHardwareShortcut?("settings") }
    @objc private func cmdPasteAppend() { onHardwareShortcut?("paste_append") }
    @objc private func cmdExport() { onHardwareShortcut?("export") }
    @objc private func cmdPin() { onHardwareShortcut?("pin") }
    @objc private func cmdArchives() { onHardwareShortcut?("archives") }
    @objc private func cmdClear() { onHardwareShortcut?("clear") }
    @objc private func cmdLiteralNewline() { onHardwareShortcut?("literal_newline") }
    @objc private func cmdCancel() { onHardwareShortcut?("cancel") }
    @objc private func cmdEscape() { onHardwareShortcut?("escape") }
    @objc private func cmdCollapseAll() { onHardwareShortcut?("collapse_all") }
    @objc private func cmdToggleCheckbox() { onHardwareShortcut?("toggle_checkbox") }
    @objc private func cmdCycleTodo() { onHardwareShortcut?("cycle_todo") }
}

// MARK: - SwiftUI Bridge (`ScratchEditorView`)

public struct ScratchEditorView: UIViewRepresentable {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let haptics: HapticsEngine
    let onHardwareShortcut: @MainActor (String) -> Void

    public func makeCoordinator() -> Coordinator {
        Coordinator(store: store, preferences: preferences, haptics: haptics, onHardwareShortcut: onHardwareShortcut)
    }

    public func makeUIView(context: Context) -> ScratchUITextView {
        let tv = ScratchUITextView()
        tv.delegate = context.coordinator
        tv.orgModeEnabled = preferences.orgModeEnabled
        tv.onPlainTextPasteRequest = { [weak coordinator = context.coordinator, weak tv] text in
            guard let tv else { return }
            coordinator?.insertText(text, into: tv)
        }
        tv.onEmptyClipboardPaste = { [weak store] in
            store?.showToast("Clipboard has no text to paste")
        }
        tv.onHardwareShortcut = { [weak coordinator = context.coordinator, weak tv] action in
            guard let tv else { return }
            coordinator?.handleHardwareShortcut(action, textView: tv)
        }
        tv.onLayoutWidthChanged = { [weak coordinator = context.coordinator, weak tv] in
            guard let tv else { return }
            coordinator?.refreshOverlays(in: tv)
        }

        let bar = KeyboardAccessoryBar(
            callbacks: KeyboardAccessoryBar.Callbacks(
                onInsertEquals: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.insertText("=", into: tv)
                },
                onInsertTab: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.insertText("  ", into: tv)
                },
                onInsertOrgHeading: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.promoteOrInsertOrgHeading(in: tv)
                },
                onInsertCheckbox: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.insertOrToggleCheckbox(in: tv)
                },
                onCycleFold: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.cycleOrgFoldAtCaret(in: tv)
                },
                onUndo: { [weak tv] in tv?.undoManager?.undo() },
                onRedo: { [weak tv] in tv?.undoManager?.redo() },
                onDismissKeyboard: { [weak tv] in tv?.resignFirstResponder() }
            ),
            pasteTarget: tv
        )
        tv.inputAccessoryView = bar
        context.coordinator.accessoryBar = bar
        context.coordinator.textView = tv

        let tapGR = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleCanvasTap(_:)))
        tapGR.cancelsTouchesInView = false
        tapGR.delegate = context.coordinator
        tv.addGestureRecognizer(tapGR)

        context.coordinator.applyAll(to: tv, palette: palette, forceTextSync: true)

        // Instant zero-ceremony cursor-ready launch (Swift 6 safe @MainActor Task)
        let initialStore = store
        let coord = context.coordinator
        Task { @MainActor [weak tv, weak coord] in
            guard let tv, let coord, !tv.isFirstResponder else { return }
            let rawLoc = initialStore.liveCursorUtf16Location
            let visLoc = coord.mapRawToVisibleCaret(rawLoc, fallbackLength: (tv.text as NSString).length)
            let savedLen = min(initialStore.liveCursorUtf16Length, max(0, (tv.text as NSString).length - visLoc))
            tv.selectedRange = NSRange(location: visLoc, length: savedLen)
            if initialStore.liveScrollContentOffsetY > 0 {
                tv.contentOffset = CGPoint(x: 0, y: initialStore.liveScrollContentOffsetY)
            }
            tv.becomeFirstResponder()
            coord.refreshOverlays(in: tv)
        }
        return tv
    }

    public func updateUIView(_ uiView: ScratchUITextView, context: Context) {
        context.coordinator.store = store
        context.coordinator.preferences = preferences
        context.coordinator.palette = palette
        context.coordinator.applyAll(to: uiView, palette: palette, forceTextSync: false)
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var store: ScratchbufStore
        var preferences: ScratchbufPreferences
        var palette: ScratchbufPalette = ScratchbufPalette.resolve(theme: .auto, colorScheme: .dark)
        let haptics: HapticsEngine
        let onHardwareShortcut: @MainActor (String) -> Void

        weak var textView: ScratchUITextView?
        weak var accessoryBar: KeyboardAccessoryBar?

        private var projection: VisibleProjection = VisibleProjection(visibleText: "", segments: [], hiddenLines: [], isIdentity: true)
        private var isApplyingProgrammaticUpdate = false
        private var ghostButtons: [GhostPillButton] = []
        private var orgGutterButtons: [ExpandedHitButton] = []
        private var orgSummaryLabels: [ExpandedHitButton] = []
        private var previousGhostLines: Set<Int> = []
        private var lastOverlayOffsetY: CGFloat = -.greatestFiniteMagnitude
        private var suppressedGhostLine: Int?
        private var lastRenderedSignature: String = ""

        init(
            store: ScratchbufStore,
            preferences: ScratchbufPreferences,
            haptics: HapticsEngine,
            onHardwareShortcut: @escaping @MainActor (String) -> Void
        ) {
            self.store = store
            self.preferences = preferences
            self.haptics = haptics
            self.onHardwareShortcut = onHardwareShortcut
        }

        func mapRawToVisibleCaret(_ rawOffset: Int, fallbackLength: Int) -> Int {
            min(projection.rawToVisible(rawOffset, isEndBound: true) ?? fallbackLength, fallbackLength)
        }

        func applyAll(to tv: ScratchUITextView, palette: ScratchbufPalette, forceTextSync: Bool) {
            self.palette = palette
            tv.orgModeEnabled = preferences.orgModeEnabled
            tv.tintColor = palette.uiAccent
            tv.keyboardAppearance = palette.isDark ? .dark : .light
            tv.linkTextAttributes = [
                .foregroundColor: palette.uiLink,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]

            let hidden = store.hiddenOrgLines(preferences: preferences)
            let nextProjection = VisibleProjection.build(rawText: store.bufferText, hiddenLines: hidden)
            let textChanged = tv.text != nextProjection.visibleText
            self.projection = nextProjection

            let contentSizeCat = tv.traitCollection.preferredContentSizeCategory.rawValue
            let styleSig = "\(store.bufferRevision)|\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)|\(preferences.fontChoice.rawValue)|\(preferences.fontSize)|\(preferences.lineSpacing.rawValue)|\(preferences.markdownEnabled)|\(preferences.orgModeEnabled)|\(preferences.ghostMathEnabled)|\(preferences.ghostColor.rawValue)|\(preferences.glassFinish.rawValue)|\(contentSizeCat)|\(store.analysis.spans.count)|\(store.analysis.ghosts.count)|\(store.foldState.foldedHeadings.count)|\(suppressedGhostLine ?? -1)"

            let baseFont = preferences.fontChoice.uiFont(size: CGFloat(preferences.fontSize))
            tv.updatePlaceholder(isEmpty: store.bufferText.isEmpty, font: baseFont, color: palette.uiFgSyntaxDim)

            accessoryBar?.applyStyle(
                palette: palette,
                finish: preferences.glassFinish,
                orgModeEnabled: preferences.orgModeEnabled,
                ghostMathEnabled: preferences.ghostMathEnabled,
                canUndo: tv.undoManager?.canUndo ?? false,
                canRedo: tv.undoManager?.canRedo ?? false
            )

            // Handle explicit caret jump (Undo Clear, Restore Archive, Paste & Append)
            let requestedRawCaret = store.requestedCursorLocation
            if requestedRawCaret != nil {
                store.requestedCursorLocation = nil
            }

            guard forceTextSync || textChanged || styleSig != lastRenderedSignature else {
                if let targetRaw = requestedRawCaret {
                    let visLoc = mapRawToVisibleCaret(targetRaw, fallbackLength: (tv.text as NSString).length)
                    let target = NSRange(location: visLoc, length: 0)
                    if tv.selectedRange != target {
                        tv.selectedRange = target
                    }
                }
                refreshOverlays(in: tv)
                return
            }

            // Skip attributed rewrite during active IME marked text composition (before updating lastRenderedSignature!)
            guard tv.markedTextRange == nil else { return }
            lastRenderedSignature = styleSig

            isApplyingProgrammaticUpdate = true
            let prevSel = tv.selectedRange
            if textChanged {
                tv.text = nextProjection.visibleText
            }
            applyAttributedStyling(to: tv)
            let maxLen = (tv.text as NSString).length
            let targetRange: NSRange
            if let targetRaw = requestedRawCaret {
                let visLoc = mapRawToVisibleCaret(targetRaw, fallbackLength: maxLen)
                targetRange = NSRange(location: visLoc, length: 0)
            } else {
                let clampedLoc = min(prevSel.location, maxLen)
                let clampedLen = min(prevSel.length, max(0, maxLen - clampedLoc))
                targetRange = NSRange(location: clampedLoc, length: clampedLen)
            }
            if tv.selectedRange != targetRange {
                tv.selectedRange = targetRange
            }
            isApplyingProgrammaticUpdate = false

            refreshOverlays(in: tv)
        }

        private func applyAttributedStyling(to tv: ScratchUITextView) {
            let storage = tv.textStorage
            let fullRange = NSRange(location: 0, length: storage.length)
            let baseSize = CGFloat(preferences.fontSize)
            let baseFont = preferences.fontChoice.uiFont(size: baseSize)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = preferences.lineSpacing.extraPoints

            let typingAttrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: palette.uiFgPrimary,
                .paragraphStyle: paragraph,
            ]
            tv.typingAttributes = typingAttrs
            guard fullRange.length > 0 else { return }

            storage.beginEditing()
            storage.setAttributes(typingAttrs, range: fullRange)

            if preferences.markdownEnabled || preferences.orgModeEnabled {
                for span in store.analysis.spans {
                    guard let visStart = projection.rawToVisible(span.utf16Start, isEndBound: false) else { continue }
                    guard let visEnd = projection.rawToVisible(span.utf16Start + span.utf16Len, isEndBound: true) else { continue }
                    let visLen = visEnd - visStart
                    guard visStart >= 0, visLen > 0, visStart + visLen <= storage.length else { continue }
                    let r = NSRange(location: visStart, length: visLen)

                    switch span.kind {
                    case .mdHeading1, .orgHeading1:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 1.24, weight: .bold),
                            .foregroundColor: palette.uiAccent,
                        ], range: r)
                    case .mdHeading2, .orgHeading2:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 1.13, weight: .semibold),
                            .foregroundColor: palette.uiAccent,
                        ], range: r)
                    case .mdHeading3, .mdHeading4, .mdHeading5, .mdHeading6,
                         .orgHeading3, .orgHeading4, .orgHeading5, .orgHeading6:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 1.05, weight: .semibold),
                            .foregroundColor: palette.uiFgPrimary,
                        ], range: r)
                    case .mdBold:
                        storage.addAttribute(.font, value: preferences.fontChoice.uiFont(size: baseSize, weight: .bold), range: r)
                    case .mdItalic:
                        storage.addAttribute(.font, value: preferences.fontChoice.uiFont(size: baseSize, italic: true), range: r)
                    case .mdCodeInline, .mdCodeBlock:
                        storage.addAttributes([
                            .font: preferences.fontChoice.codeUIFont(size: baseSize * 0.94),
                            .foregroundColor: palette.uiCodeInk,
                            .backgroundColor: palette.uiBgCodePill,
                        ], range: r)
                    case .mdBlockquote:
                        storage.addAttribute(.foregroundColor, value: palette.uiFgSecondary, range: r)
                    case .mdLink:
                        storage.addAttributes([
                            .foregroundColor: palette.uiLink,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: r)
                    case .mdSyntaxDim, .orgSyntaxDim:
                        storage.addAttribute(.foregroundColor, value: palette.uiFgSyntaxDim, range: r)
                    case .mdCheckboxUnchecked, .orgCheckboxUnchecked:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize, weight: .bold),
                            .foregroundColor: palette.uiAccent,
                        ], range: r)
                    case .mdCheckboxChecked, .orgCheckboxChecked:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize, weight: .bold),
                            .foregroundColor: palette.uiCheckboxDone,
                        ], range: r)
                    case .orgTodo:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 0.92, weight: .bold),
                            .foregroundColor: palette.uiOrgTodoFG,
                            .backgroundColor: palette.uiOrgTodoBG,
                        ], range: r)
                    case .orgDone:
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 0.92, weight: .bold),
                            .foregroundColor: palette.uiOrgDoneFG,
                            .backgroundColor: palette.uiOrgDoneBG,
                        ], range: r)
                    case .unknown:
                        break
                    }
                }
            }
            storage.endEditing()
        }

        // MARK: - Inline Ghost Math Pills & Org Fold Gutter Overlays (Viewport-Culled)

        func refreshOverlays(in tv: ScratchUITextView) {
            ghostButtons.forEach { $0.removeFromSuperview() }
            ghostButtons.removeAll(keepingCapacity: true)
            orgGutterButtons.forEach { $0.removeFromSuperview() }
            orgGutterButtons.removeAll(keepingCapacity: true)
            orgSummaryLabels.forEach { $0.removeFromSuperview() }
            orgSummaryLabels.removeAll(keepingCapacity: true)

            guard tv.bounds.width > 0 else { return }
            lastOverlayOffsetY = tv.contentOffset.y

            let visibleBounds = tv.bounds.insetBy(dx: 0, dy: -220)
            let caretVis = tv.selectedRange.location
            let isWide = tv.bounds.width > 808
            let maxRight = isWide ? (tv.bounds.width - 12) : (tv.bounds.width - tv.textContainerInset.right - 4)
            let minLeft = tv.textContainerInset.left
            var currentGhostLines = Set<Int>()
            let allowMotion = !UIAccessibility.isReduceMotionEnabled

            // 1. Render Amber/Yellow Inline '=' Ghost Math Pills
            if preferences.ghostMathEnabled {
                let rawGhostFont = UIFont.monospacedDigitSystemFont(ofSize: CGFloat(preferences.fontSize) * 0.92, weight: .semibold)
                let ghostFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: rawGhostFont)

                for ghost in store.analysis.ghosts {
                    if suppressedGhostLine == ghost.line { continue }
                    currentGhostLines.insert(ghost.line)
                    guard let visOffset = projection.rawToVisible(ghost.utf16Offset, isEndBound: true),
                          let pos = tv.position(from: tv.beginningOfDocument, offset: visOffset) else {
                        continue
                    }
                    let caretRect = tv.caretRect(for: pos)
                    guard caretRect.origin.x.isFinite && caretRect.origin.y.isFinite else { continue }
                    guard caretRect.maxY >= visibleBounds.minY && caretRect.minY <= visibleBounds.maxY else { continue }

                    let caretAfterEq = (caretVis >= visOffset && caretVis <= visOffset + ghost.utf16ReplaceLen)
                    let labelText = caretAfterEq ? "\(ghost.displayBadgeText) ↵" : ghost.displayBadgeText

                    let pill = GhostPillButton(type: .system)
                    pill.ghostDTO = ghost
                    var cfg = UIButton.Configuration.plain()
                    cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 7, bottom: 2, trailing: 7)
                    cfg.background.cornerRadius = 6
                    cfg.background.backgroundColor = palette.uiGhostBG
                    cfg.background.strokeColor = palette.uiGhostBorder
                    cfg.background.strokeWidth = 0.75
                    cfg.baseForegroundColor = palette.uiGhostFG
                    var attrTitle = AttributedString(labelText)
                    attrTitle.uiKit.font = ghostFont
                    cfg.attributedTitle = attrTitle
                    pill.configuration = cfg
                    pill.accessibilityLabel = "Math result \(ghost.displayBadgeText), tap to stamp into text"

                    let fitted = pill.sizeThatFits(CGSize(width: max(60, maxRight - minLeft), height: 40))
                    let pillW = min(fitted.width, max(60, maxRight - minLeft))
                    let pillH = max(24, fitted.height)
                    let inlineX = caretRect.maxX + 6

                    let frame: CGRect
                    if inlineX + pillW <= maxRight {
                        frame = CGRect(x: floor(inlineX), y: floor(caretRect.midY - pillH / 2), width: ceil(pillW), height: ceil(pillH))
                    } else {
                        let belowX = max(minLeft, maxRight - pillW)
                        let belowY = caretRect.maxY + 2
                        var solidCfg = pill.configuration ?? cfg
                        solidCfg.background.backgroundColor = palette.uiBgElevated
                        pill.configuration = solidCfg
                        frame = CGRect(x: floor(belowX), y: floor(belowY), width: ceil(pillW), height: ceil(pillH))
                    }
                    pill.frame = frame
                    pill.addAction(UIAction { [weak self, weak tv] _ in
                        guard let self, let tv else { return }
                        self.commitGhost(ghost, appendNewline: false, in: tv)
                    }, for: .touchUpInside)

                    if allowMotion && !previousGhostLines.contains(ghost.line) {
                        pill.alpha = 0
                        tv.addSubview(pill)
                        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                            pill.alpha = 1
                        }
                    } else {
                        tv.addSubview(pill)
                    }
                    ghostButtons.append(pill)
                }
            }
            previousGhostLines = currentGhostLines

            // 2. Render Org-Mode Fold Gutter Buttons & Folded Summary Badges (Strictly When Org-Mode ON)
            if preferences.orgModeEnabled {
                let gutterCenterX = max(22, tv.textContainerInset.left - 22)
                let summaryFont = UIFontMetrics(forTextStyle: .caption2).scaledFont(
                    for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                    maximumPointSize: 16
                )

                for heading in store.analysis.orgHeadings where heading.subtreeUtf16Len > 0 {
                    guard let visLineStart = projection.rawToVisible(heading.lineUtf16Start, isEndBound: false),
                          let startPos = tv.position(from: tv.beginningOfDocument, offset: visLineStart) else {
                        continue
                    }
                    let lineRect = tv.caretRect(for: startPos)
                    guard lineRect.origin.y.isFinite else { continue }
                    guard lineRect.maxY >= visibleBounds.minY && lineRect.minY <= visibleBounds.maxY else { continue }

                    let vis = store.foldVisibility(for: heading)
                    let symName = switch vis {
                    case .folded: "chevron.right"
                    case .children: "chevron.down.circle"
                    case .expanded: "chevron.down"
                    }

                    let gutterBtn = ExpandedHitButton(type: .system)
                    gutterBtn.setImage(
                        UIImage(systemName: symName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                        for: .normal
                    )
                    gutterBtn.tintColor = vis == .folded ? palette.uiAccent : palette.uiFgSyntaxDim
                    gutterBtn.frame = CGRect(x: floor(gutterCenterX - 22), y: floor(lineRect.midY - 22), width: 44, height: 44)
                    gutterBtn.accessibilityLabel = "Org heading fold control, currently \(vis.rawValue)"
                    gutterBtn.accessibilityHint = "Cycles folded, children, and expanded"
                    gutterBtn.addAction(UIAction { [weak self] _ in
                        guard let self else { return }
                        self.haptics.foldCycle()
                        self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                        let nextVis = self.store.foldVisibility(for: heading)
                        UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
                    }, for: .touchUpInside)
                    tv.addSubview(gutterBtn)
                    orgGutterButtons.append(gutterBtn)

                    if vis != .expanded,
                       let summary = heading.foldedSummary,
                       let visEnd = projection.rawToVisible(heading.lineUtf16Start + heading.lineUtf16Len, isEndBound: true),
                       let endPos = tv.position(from: tv.beginningOfDocument, offset: visEnd) {
                        let endRect = tv.caretRect(for: endPos)
                        let badge = ExpandedHitButton(type: .system)
                        var cfg = UIButton.Configuration.plain()
                        cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
                        cfg.background.cornerRadius = 5
                        cfg.background.backgroundColor = palette.uiBgElevated
                        cfg.background.strokeColor = UIColor(palette.borderSubtle)
                        cfg.background.strokeWidth = 0.5
                        cfg.baseForegroundColor = palette.uiFgSecondary
                        var attr = AttributedString("(\(summary)) …")
                        attr.uiKit.font = summaryFont
                        cfg.attributedTitle = attr
                        badge.configuration = cfg
                        badge.accessibilityLabel = "Expand \(summary)"

                        let availW = max(72, maxRight - minLeft)
                        let sz = badge.sizeThatFits(CGSize(width: min(190, availW), height: 34))
                        let inlineX = endRect.maxX + 8
                        if inlineX + sz.width <= maxRight {
                            badge.frame = CGRect(x: floor(inlineX), y: floor(endRect.midY - sz.height / 2), width: ceil(sz.width), height: ceil(sz.height))
                        } else {
                            let bx = max(minLeft, maxRight - sz.width)
                            badge.frame = CGRect(x: floor(bx), y: floor(endRect.maxY + 2), width: ceil(sz.width), height: ceil(sz.height))
                        }
                        badge.addAction(UIAction { [weak self] _ in
                            guard let self else { return }
                            self.haptics.foldCycle()
                            self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                            let nextVis = self.store.foldVisibility(for: heading)
                            UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
                        }, for: .touchUpInside)
                        tv.addSubview(badge)
                        orgSummaryLabels.append(badge)
                    }
                }
            }

            updateAccessibilityCustomActions(in: tv)
        }

        private func updateAccessibilityCustomActions(in tv: ScratchUITextView) {
            var actions: [UIAccessibilityCustomAction] = []
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)

            if preferences.ghostMathEnabled {
                for ghost in store.analysis.ghosts.prefix(6) where suppressedGhostLine != ghost.line {
                    let name: String
                    if ghost.isApproximate && ghost.kind == .currencyConversion {
                        name = "Insert approximate result: \(ghost.formattedResult) (offline rate \(ScratchbufBranding.offlineFXDate))"
                    } else if ghost.isApproximate {
                        name = "Insert approximate result: \(ghost.formattedResult)"
                    } else {
                        name = "Insert math result: \(ghost.formattedResult)"
                    }
                    actions.append(UIAccessibilityCustomAction(name: name) { [weak self, weak tv] _ in
                        guard let self, let tv else { return false }
                        self.commitGhost(ghost, appendNewline: false, in: tv)
                        return true
                    })
                }
            }

            if preferences.orgModeEnabled,
               let heading = store.analysis.orgHeadings.last(where: { $0.lineUtf16Start <= rawCaret && $0.subtreeUtf16Len > 0 }) {
                let vis = store.foldVisibility(for: heading)
                actions.append(UIAccessibilityCustomAction(name: "Cycle Org heading fold (currently \(vis.rawValue))") { [weak self] _ in
                    guard let self else { return false }
                    self.haptics.foldCycle()
                    self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                    let nextVis = self.store.foldVisibility(for: heading)
                    UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
                    return true
                })
            }

            let ns = store.bufferText as NSString
            let lineRange = ns.lineRange(for: NSRange(location: min(rawCaret, ns.length), length: 0))
            if let box = store.analysis.checkboxes.first(where: {
                $0.utf16Start >= lineRange.location && $0.utf16Start < lineRange.location + lineRange.length
            }) {
                let label = box.source == .orgTodo ? "Cycle Org task state on current line" : "Toggle checkbox on current line"
                actions.append(UIAccessibilityCustomAction(name: label) { [weak self, weak tv] _ in
                    guard let self, let tv else { return false }
                    self.haptics.subtleTap()
                    self.toggleCheckboxPreservingUndo(box, in: tv)
                    return true
                })
            }

            tv.accessibilityCustomActions = actions.isEmpty ? nil : actions
        }

        // MARK: - UITextViewDelegate (Return Commit & Destructive Auto-Unfold Safety)

        public func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard !isApplyingProgrammaticUpdate else { return true }

            // 1. Return immediately after '=' commits the inline ghost answer cleanly (unless dismissed via Ctrl+G)
            if text == "\n", range.length == 0, preferences.ghostMathEnabled {
                let rawLoc = projection.visibleToRawOffset(range.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    suppressedGhostLine != $0.line
                        && rawLoc >= $0.utf16Offset
                        && rawLoc <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    if let scratchTV = textView as? ScratchUITextView {
                        suppressedGhostLine = nil
                        commitGhost(ghost, appendNewline: true, in: scratchTV)
                        return false
                    }
                }
            }
            suppressedGhostLine = nil

            // 1b. Tab on an Org heading line cycles fold cleanly (Emacs behavior)
            if text == "\t", range.length == 0, preferences.orgModeEnabled {
                let rawLoc = projection.visibleToRawOffset(range.location)
                if let heading = store.analysis.orgHeadings.first(where: {
                    $0.subtreeUtf16Len > 0
                        && rawLoc >= $0.lineUtf16Start
                        && rawLoc <= $0.lineUtf16Start + $0.lineUtf16Len
                }) {
                    haptics.foldCycle()
                    store.cycleOrgFold(for: heading, preferences: preferences)
                    let nextVis = store.foldVisibility(for: heading)
                    UIAccessibility.post(notification: .announcement, argument: "Heading \(nextVis.rawValue)")
                    return false
                }
            }

            // 2. Destructive-Edit Auto-Unfold Safety: unfold ONLY folded headings whose star gutter or hidden subtree overlaps a deletion!
            if preferences.orgModeEnabled && !projection.isIdentity && range.length > 0 {
                let rawRange = projection.visibleToRawRange(range)
                let editStart = rawRange.location
                let editEnd = rawRange.location + rawRange.length
                let touchedFolded = store.analysis.orgHeadings.filter { heading in
                    guard store.foldVisibility(for: heading) != .expanded else { return false }
                    let gutterStart = heading.gutterUtf16Start
                    let gutterEnd = heading.gutterUtf16Start + heading.gutterUtf16Len
                    let touchesGutter = editStart < gutterEnd && editEnd > gutterStart
                    let hiddenStart = heading.lineUtf16Start + heading.lineUtf16Len
                    let hiddenEnd = heading.subtreeUtf16Start + heading.subtreeUtf16Len
                    let touchesSubtree = editStart < hiddenEnd && editEnd > hiddenStart
                    return touchesGutter || touchesSubtree
                }
                if !touchedFolded.isEmpty {
                    haptics.warning()
                    for heading in touchedFolded {
                        store.setFoldVisibility(.expanded, for: heading, preferences: preferences)
                    }
                    if let scratchTV = textView as? ScratchUITextView {
                        applyAll(to: scratchTV, palette: palette, forceTextSync: true)
                    }
                    store.showToast("Unfolded hidden lines — delete again to edit")
                    return false
                }
            }

            // 3. When Org projection is folded, map edits directly onto raw buffer cleanly
            if !projection.isIdentity {
                let rawRange = projection.visibleToRawRange(range)
                if let scratchTV = textView as? ScratchUITextView {
                    applyRawMutation(rawRange: rawRange, replacement: text, in: scratchTV)
                }
                return false
            }

            return true
        }

        public func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, projection.isIdentity else { return }
            store.updateBufferText(textView.text, preferences: preferences)
            if let scratchTV = textView as? ScratchUITextView {
                applyAll(to: scratchTV, palette: palette, forceTextSync: false)
            }
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate else { return }
            let rawRange = projection.visibleToRawRange(textView.selectedRange)
            store.updateLiveCursorAndScroll(
                location: rawRange.location,
                length: rawRange.length,
                scrollY: Double(textView.contentOffset.y)
            )
            if let scratchTV = textView as? ScratchUITextView {
                refreshOverlays(in: scratchTV)
            }
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            // Non-observed update: zero 120Hz SwiftUI invalidation!
            store.updateLiveCursorAndScroll(
                location: store.liveCursorUtf16Location,
                length: store.liveCursorUtf16Length,
                scrollY: Double(scrollView.contentOffset.y)
            )
            // Keep viewport-culled ghost pills & Org chevrons alive during long continuous scrolls
            if abs(scrollView.contentOffset.y - lastOverlayOffsetY) > 110,
               let tv = scrollView as? ScratchUITextView {
                refreshOverlays(in: tv)
            }
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                store.commitLiveScrollAndCursorToFoldState()
                if let tv = scrollView as? ScratchUITextView {
                    refreshOverlays(in: tv)
                }
            }
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            store.commitLiveScrollAndCursorToFoldState()
            if let tv = scrollView as? ScratchUITextView {
                refreshOverlays(in: tv)
            }
        }

        public func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            store.commitLiveScrollAndCursorToFoldState()
            if let tv = scrollView as? ScratchUITextView {
                refreshOverlays(in: tv)
            }
        }

        // MARK: - Interactive Checkbox Tap Handling (Full-Token Rect Hit-Testing)

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handleCanvasTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = textView else { return }
            guard preferences.markdownEnabled || preferences.orgModeEnabled else { return }
            let pt = recognizer.location(in: tv)
            guard let closest = tv.closestPosition(to: pt) else { return }
            let visOffset = tv.offset(from: tv.beginningOfDocument, to: closest)
            let rawOffset = projection.visibleToRawOffset(visOffset)

            if let box = store.analysis.checkboxes.first(where: {
                rawOffset >= $0.utf16Start - 1 && rawOffset <= $0.utf16Start + $0.utf16Len + 1
            }) {
                if let visBoxStart = projection.rawToVisible(box.utf16Start, isEndBound: false),
                   let visBoxEnd = projection.rawToVisible(box.utf16Start + box.utf16Len, isEndBound: true),
                   let startPos = tv.position(from: tv.beginningOfDocument, offset: visBoxStart),
                   let endPos = tv.position(from: tv.beginningOfDocument, offset: visBoxEnd),
                   let tokenRange = tv.textRange(from: startPos, to: endPos) {
                    let tokenRect = tv.firstRect(for: tokenRange)
                    let dx = -max(10, (44 - tokenRect.width) / 2)
                    let dy = -max(10, (44 - tokenRect.height) / 2)
                    if tokenRect.insetBy(dx: dx, dy: dy).contains(pt) {
                        haptics.subtleTap()
                        toggleCheckboxPreservingUndo(box, in: tv)
                    }
                }
            }
        }

        // MARK: - Undo-Safe Actions & Folded-Safe Mutations

        private func applyRawMutation(rawRange: NSRange, replacement: String, in tv: ScratchUITextView) {
            let previousText = store.bufferText
            let previousCaret = rawRange.location
            let ns = previousText as NSString
            guard rawRange.location >= 0, rawRange.location + rawRange.length <= ns.length else { return }
            let updated = ns.replacingCharacters(in: rawRange, with: replacement)
            let nextRawCaret = rawRange.location + (replacement as NSString).length
            applyFoldedUndoableBuffer(
                newText: updated,
                newCaret: nextRawCaret,
                oldText: previousText,
                oldCaret: previousCaret,
                in: tv
            )
        }

        private func applyFoldedUndoableBuffer(
            newText: String,
            newCaret: Int,
            oldText: String,
            oldCaret: Int,
            in tv: ScratchUITextView
        ) {
            store.requestedCursorLocation = newCaret
            store.updateBufferText(newText, preferences: preferences)
            applyAll(to: tv, palette: palette, forceTextSync: true)

            tv.undoManager?.registerUndo(withTarget: self) { [weak tv] coordinator in
                guard let tv else { return }
                coordinator.applyFoldedUndoableBuffer(
                    newText: oldText,
                    newCaret: oldCaret,
                    oldText: newText,
                    oldCaret: newCaret,
                    in: tv
                )
            }
        }

        private func toggleCheckboxPreservingUndo(_ box: ScratchbufCheckboxDTO, in tv: ScratchUITextView) {
            let ns = store.bufferText as NSString
            guard box.utf16Start >= 0, box.utf16Start + box.utf16Len <= ns.length else { return }
            let current = ns.substring(with: NSRange(location: box.utf16Start, length: box.utf16Len))
            let replacement: String
            if box.source == .orgTodo {
                replacement = current == "DONE" ? ("TO" + "DO") : "DONE"
            } else {
                replacement = box.checked ? "[ ]" : "[x]"
            }

            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: box.utf16Start),
               let endPos = tv.position(from: tv.beginningOfDocument, offset: box.utf16Start + box.utf16Len),
               let textRange = tv.textRange(from: startPos, to: endPos) {
                tv.replace(textRange, withText: replacement)
            } else {
                applyRawMutation(rawRange: NSRange(location: box.utf16Start, length: box.utf16Len), replacement: replacement, in: tv)
            }
        }

        func commitGhost(_ ghost: ScratchbufMathGhostDTO, appendNewline: Bool, in tv: ScratchUITextView) {
            haptics.commitSuccess()
            let stamped = " \(ghost.formattedResult)\(appendNewline ? "\n" : "")"
            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: ghost.utf16Offset),
               let endPos = tv.position(from: tv.beginningOfDocument, offset: ghost.utf16Offset + ghost.utf16ReplaceLen),
               let textRange = tv.textRange(from: startPos, to: endPos) {
                // Native UITextView replace preserves Cmd+Z / Undo history!
                tv.replace(textRange, withText: stamped)
                let newCaret = min(ghost.utf16Offset + (stamped as NSString).length, (tv.text as NSString).length)
                tv.selectedRange = NSRange(location: newCaret, length: 0)
            } else {
                applyRawMutation(
                    rawRange: NSRange(location: ghost.utf16Offset, length: ghost.utf16ReplaceLen),
                    replacement: stamped,
                    in: tv
                )
            }
        }

        func insertText(_ snippet: String, into tv: ScratchUITextView) {
            haptics.subtleTap()
            if projection.isIdentity {
                if let range = tv.selectedTextRange {
                    tv.replace(range, withText: snippet)
                }
            } else {
                let rawRange = projection.visibleToRawRange(tv.selectedRange)
                applyRawMutation(rawRange: rawRange, replacement: snippet, in: tv)
            }
        }

        /// Smart Org `*` pill: promotes `* Heading` -> `** Heading` (up to 6 levels), or inserts `* ` on plain lines.
        func promoteOrInsertOrgHeading(in tv: ScratchUITextView) {
            haptics.subtleTap()
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            let lineRange = ns.lineRange(for: NSRange(location: min(rawCaret, ns.length), length: 0))
            let lineStr = ns.substring(with: lineRange)

            var starCount = 0
            for ch in lineStr {
                if ch == "*" { starCount += 1 } else { break }
            }
            let insertion: String
            if starCount > 0 && starCount < 6 && lineStr.dropFirst(starCount).first == " " {
                insertion = "*"
            } else if starCount >= 6 {
                return
            } else {
                insertion = "* "
            }

            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: lineRange.location),
               let textRange = tv.textRange(from: startPos, to: startPos) {
                tv.replace(textRange, withText: insertion)
            } else {
                applyRawMutation(rawRange: NSRange(location: lineRange.location, length: 0), replacement: insertion, in: tv)
            }
        }

        /// Smart checkbox pill: toggles `[ ]` <-> `[x]` if current line has one, otherwise inserts `- [ ] `.
        func insertOrToggleCheckbox(in tv: ScratchUITextView) {
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            let lineRange = ns.lineRange(for: NSRange(location: min(rawCaret, ns.length), length: 0))

            if let existing = store.analysis.checkboxes.first(where: {
                $0.utf16Start >= lineRange.location && $0.utf16Start < lineRange.location + lineRange.length
            }) {
                haptics.subtleTap()
                toggleCheckboxPreservingUndo(existing, in: tv)
                return
            }

            haptics.subtleTap()
            if projection.isIdentity,
               let startPos = tv.position(from: tv.beginningOfDocument, offset: lineRange.location),
               let textRange = tv.textRange(from: startPos, to: startPos) {
                tv.replace(textRange, withText: "- [ ] ")
            } else {
                applyRawMutation(rawRange: NSRange(location: lineRange.location, length: 0), replacement: "- [ ] ", in: tv)
            }
        }

        func cycleOrgFoldAtCaret(in tv: ScratchUITextView) {
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            if let heading = store.analysis.orgHeadings.last(where: { $0.lineUtf16Start <= rawCaret }) {
                haptics.foldCycle()
                store.cycleOrgFold(for: heading, preferences: preferences)
            }
        }

        func handleHardwareShortcut(_ action: String, textView: ScratchUITextView) {
            switch action {
            case "literal_newline":
                insertText("\n", into: textView)
            case "cancel":
                let rawCaret = projection.visibleToRawOffset(textView.selectedRange.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    rawCaret >= $0.utf16Offset - 32 && rawCaret <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    suppressedGhostLine = ghost.line
                    refreshOverlays(in: textView)
                } else {
                    textView.selectedRange = NSRange(location: textView.selectedRange.location, length: 0)
                }
            case "escape":
                let rawCaret = projection.visibleToRawOffset(textView.selectedRange.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    suppressedGhostLine != $0.line
                        && rawCaret >= $0.utf16Offset - 32
                        && rawCaret <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    suppressedGhostLine = ghost.line
                    refreshOverlays(in: textView)
                } else {
                    textView.resignFirstResponder()
                }
            case "collapse_all":
                if preferences.orgModeEnabled {
                    haptics.foldCycle()
                    store.toggleCollapseExpandAll(preferences: preferences)
                }
            case "toggle_checkbox":
                if preferences.orgModeEnabled {
                    insertOrToggleCheckbox(in: textView)
                }
            case "cycle_todo":
                if preferences.orgModeEnabled {
                    cycleOrgTodoOnCurrentLine(in: textView)
                }
            default:
                onHardwareShortcut(action)
            }
        }

        private func cycleOrgTodoOnCurrentLine(in tv: ScratchUITextView) {
            let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
            let ns = store.bufferText as NSString
            let lineRange = ns.lineRange(for: NSRange(location: min(rawCaret, ns.length), length: 0))
            if let existing = store.analysis.checkboxes.first(where: {
                $0.source == .orgTodo && $0.utf16Start >= lineRange.location && $0.utf16Start < lineRange.location + lineRange.length
            }) {
                haptics.subtleTap()
                toggleCheckboxPreservingUndo(existing, in: tv)
                return
            }
            if let heading = store.analysis.orgHeadings.first(where: {
                $0.lineUtf16Start == lineRange.location
            }) {
                haptics.subtleTap()
                let insertPos = heading.titleUtf16Start
                let prefix = ("TO" + "DO") + " "
                if projection.isIdentity,
                   let pos = tv.position(from: tv.beginningOfDocument, offset: insertPos),
                   let range = tv.textRange(from: pos, to: pos) {
                    tv.replace(range, withText: prefix)
                } else {
                    applyRawMutation(rawRange: NSRange(location: insertPos, length: 0), replacement: prefix, in: tv)
                }
            }
        }
    }
}
#endif
