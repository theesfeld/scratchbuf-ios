// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit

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

    public func rawToVisible(_ rawOffset: Int) -> Int? {
        if isIdentity { return rawOffset }
        for seg in segments {
            if rawOffset >= seg.rawStart && rawOffset <= seg.rawStart + seg.rawLength {
                return seg.visibleStart + (rawOffset - seg.rawStart)
            }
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
            if visOffset >= seg.visibleStart && visOffset <= seg.visibleStart + seg.visibleLength {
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
        // Check if any hidden line starts inside or immediately adjacent to a deletion range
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

// MARK: - Expanded-Hitbox Ghost Pill Button

private final class GhostPillButton: UIButton {
    var ghostDTO: ScratchbufMathGhostDTO?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Expand vertically to >= 44pt and rightwards by 12pt; clamp left edge to -2pt so tapping '=' places cursor.
        let vPad = max(0, (44 - bounds.height) / 2)
        let expanded = CGRect(
            x: bounds.minX - 2,
            y: bounds.minY - vPad,
            width: bounds.width + 14,
            height: bounds.height + vPad * 2
        )
        return expanded.contains(point)
    }
}

// MARK: - TextKit 2 ScratchUITextView (Zero Layout Feedback Loops, Clean Plain-Text Paste)

public final class ScratchUITextView: UITextView {
    public var stripRichHTMLOnPaste: Bool = true
    public var orgModeEnabled: Bool = false {
        didSet {
            if oldValue != orgModeEnabled {
                lastLayoutWidth = -1
                setNeedsLayout()
            }
        }
    }
    public var onPlainTextPasteApplied: (() -> Void)?
    public var onEmptyClipboardPaste: (() -> Void)?
    public var onHardwareShortcut: ((String) -> Void)?

    private var lastLayoutWidth: CGFloat = -1
    private let placeholderLabel = UILabel()

    public init() {
        super.init(frame: .zero, textContainer: nil)
        // UITextView(usingTextLayoutManager: true) is the iOS 16–26 TextKit 2 default
        backgroundColor = .clear
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        isFindInteractionEnabled = true
        autocorrectionType = .default
        smartQuotesType = .no
        smartDashesType = .no
        dataDetectorTypes = [.link, .phoneNumber]

        placeholderLabel.text = "Start typing… paste anything or try 5+5="
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func updatePlaceholder(isEmpty: Bool, font: UIFont, color: UIColor) {
        placeholderLabel.isHidden = !isEmpty
        placeholderLabel.font = font
        placeholderLabel.textColor = color
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // Compute centered 760pt iPad editorial column strictly inside UIKit layoutSubviews (zero SwiftUI @State loop)
        if abs(bounds.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = bounds.width
            let maxColumn: CGFloat = 760
            let baseHInset: CGFloat = bounds.width > 808
                ? floor((bounds.width - maxColumn) / 2.0)
                : 16
            let orgGutter: CGFloat = orgModeEnabled ? 28 : 0
            textContainerInset = UIEdgeInsets(
                top: 8,
                left: baseHInset + orgGutter,
                bottom: 140,
                right: baseHInset
            )
            placeholderLabel.frame = CGRect(
                x: textContainerInset.left + textContainer.lineFragmentPadding,
                y: textContainerInset.top,
                width: max(80, bounds.width - textContainerInset.left - textContainerInset.right - 10),
                height: 44
            )
        }
    }

    public override func paste(_ sender: Any?) {
        guard stripRichHTMLOnPaste else {
            super.paste(sender)
            return
        }
        guard let raw = UIPasteboard.general.string, !raw.isEmpty else {
            onEmptyClipboardPaste?()
            return
        }
        let cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if let range = selectedTextRange {
            replace(range, withText: cleaned)
            onPlainTextPasteApplied?()
        } else {
            super.paste(sender)
        }
    }

    public override var keyCommands: [UIKeyCommand]? {
        var cmds: [UIKeyCommand] = [
            UIKeyCommand(title: "Settings", action: #selector(cmdSettings), input: ",", modifierFlags: .command),
            UIKeyCommand(title: "Archive Snapshots", action: #selector(cmdArchives), input: "a", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Clear Buffer", action: #selector(cmdClear), input: "\u{8}", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Cancel Ghost / Selection", action: #selector(cmdCancel), input: "g", modifierFlags: .control),
        ]
        if orgModeEnabled {
            cmds.append(UIKeyCommand(title: "Collapse / Expand All", action: #selector(cmdCollapseAll), input: "\t", modifierFlags: .shift))
        }
        return cmds
    }

    @objc private func cmdSettings() { onHardwareShortcut?("settings") }
    @objc private func cmdArchives() { onHardwareShortcut?("archives") }
    @objc private func cmdClear() { onHardwareShortcut?("clear") }
    @objc private func cmdCancel() { onHardwareShortcut?("cancel") }
    @objc private func cmdCollapseAll() { onHardwareShortcut?("collapse_all") }
}

// MARK: - SwiftUI Bridge (`ScratchEditorView`)

public struct ScratchEditorView: UIViewRepresentable {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let haptics: HapticsEngine
    let onHardwareShortcut: (String) -> Void

    public func makeCoordinator() -> Coordinator {
        Coordinator(store: store, preferences: preferences, haptics: haptics, onHardwareShortcut: onHardwareShortcut)
    }

    public func makeUIView(context: Context) -> ScratchUITextView {
        let tv = ScratchUITextView()
        tv.delegate = context.coordinator
        tv.stripRichHTMLOnPaste = preferences.stripRichHTMLOnPaste
        tv.orgModeEnabled = preferences.orgModeEnabled
        tv.onPlainTextPasteApplied = { [weak coordinator = context.coordinator] in
            coordinator?.haptics.subtleTap()
        }
        tv.onEmptyClipboardPaste = { [weak store] in
            store?.showToast("Clipboard has no text to paste")
        }
        tv.onHardwareShortcut = { action in
            context.coordinator.handleHardwareShortcut(action, textView: tv)
        }

        let bar = KeyboardAccessoryBar(
            callbacks: KeyboardAccessoryBar.Callbacks(
                onPaste: { [weak tv] in tv?.paste(nil) },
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
                    coordinator?.insertLinePrefix("* ", into: tv)
                },
                onInsertCheckbox: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.insertLinePrefix("- [ ] ", into: tv)
                },
                onCycleFold: { [weak coordinator = context.coordinator, weak tv] in
                    guard let tv else { return }
                    coordinator?.cycleOrgFoldAtCaret(in: tv)
                },
                onUndo: { [weak tv] in tv?.undoManager?.undo() },
                onRedo: { [weak tv] in tv?.undoManager?.redo() },
                onDismissKeyboard: { [weak tv] in tv?.resignFirstResponder() }
            )
        )
        tv.inputAccessoryView = bar
        context.coordinator.accessoryBar = bar
        context.coordinator.textView = tv

        // Single-tap recognizer for interactive checkboxes without blocking normal text selection
        let tapGR = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleCanvasTap(_:)))
        tapGR.cancelsTouchesInView = false
        tapGR.delegate = context.coordinator
        tv.addGestureRecognizer(tapGR)

        context.coordinator.applyAll(to: tv, palette: palette, forceTextSync: true)

        // Instant zero-ceremony cursor-ready launch
        DispatchQueue.main.async {
            guard !tv.isFirstResponder else { return }
            let savedLoc = min(store.foldState.cursorUtf16Location, (tv.text as NSString).length)
            let savedLen = min(store.foldState.cursorUtf16Length, max(0, (tv.text as NSString).length - savedLoc))
            tv.selectedRange = NSRange(location: savedLoc, length: savedLen)
            if store.foldState.scrollContentOffsetY > 0 {
                tv.contentOffset = CGPoint(x: 0, y: store.foldState.scrollContentOffsetY)
            }
            tv.becomeFirstResponder()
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
        let onHardwareShortcut: (String) -> Void

        weak var textView: ScratchUITextView?
        weak var accessoryBar: KeyboardAccessoryBar?

        private var projection: VisibleProjection = VisibleProjection(visibleText: "", segments: [], hiddenLines: [], isIdentity: true)
        private var isApplyingProgrammaticUpdate = false
        private var ghostButtons: [GhostPillButton] = []
        private var orgGutterButtons: [UIButton] = []
        private var orgSummaryLabels: [UIButton] = []
        private var suppressedGhostLine: Int?
        private var lastRenderedSignature: String = ""

        init(
            store: ScratchbufStore,
            preferences: ScratchbufPreferences,
            haptics: HapticsEngine,
            onHardwareShortcut: @escaping (String) -> Void
        ) {
            self.store = store
            self.preferences = preferences
            self.haptics = haptics
            self.onHardwareShortcut = onHardwareShortcut
        }

        func applyAll(to tv: ScratchUITextView, palette: ScratchbufPalette, forceTextSync: Bool) {
            self.palette = palette
            tv.stripRichHTMLOnPaste = preferences.stripRichHTMLOnPaste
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

            let styleSig = "\(preferences.themeID.rawValue)|\(preferences.oledBlack)|\(preferences.fontChoice.rawValue)|\(preferences.fontSize)|\(preferences.lineSpacing.rawValue)|\(preferences.markdownEnabled)|\(preferences.orgModeEnabled)|\(preferences.ghostMathEnabled)|\(preferences.ghostColor.rawValue)|\(preferences.glassFinish.rawValue)|\(store.analysis.stats.utf16Len)|\(store.analysis.ghosts.count)|\(store.foldState.foldedHeadings.count)|\(suppressedGhostLine ?? -1)"

            let baseFont = preferences.fontChoice.uiFont(size: CGFloat(preferences.fontSize))
            tv.updatePlaceholder(isEmpty: store.bufferText.isEmpty, font: baseFont, color: palette.uiFgSyntaxDim)

            accessoryBar?.applyStyle(
                palette: palette,
                finish: preferences.glassFinish,
                orgModeEnabled: preferences.orgModeEnabled,
                canUndo: tv.undoManager?.canUndo ?? false,
                canRedo: tv.undoManager?.canRedo ?? false
            )

            guard forceTextSync || textChanged || styleSig != lastRenderedSignature else {
                refreshOverlays(in: tv)
                return
            }
            lastRenderedSignature = styleSig

            // Skip attributed rewrite during active IME marked text composition
            guard tv.markedTextRange == nil else { return }

            isApplyingProgrammaticUpdate = true
            let prevSel = tv.selectedRange
            if textChanged {
                tv.text = nextProjection.visibleText
            }
            applyAttributedStyling(to: tv)
            let maxLen = (tv.text as NSString).length
            let clampedLoc = min(prevSel.location, maxLen)
            let clampedLen = min(prevSel.length, max(0, maxLen - clampedLoc))
            tv.selectedRange = NSRange(location: clampedLoc, length: clampedLen)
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
                    guard let visStart = projection.rawToVisible(span.utf16Start) else { continue }
                    let visEnd = projection.rawToVisible(span.utf16Start + span.utf16Len) ?? (visStart + span.utf16Len)
                    let visLen = visEnd - visStart
                    guard visStart >= 0, visLen > 0, visStart + visLen <= storage.length else { continue }
                    let r = NSRange(location: visStart, length: visLen)

                    switch span.kind {
                    case "md_heading_1", "org_heading_1":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 1.24, weight: .bold),
                            .foregroundColor: palette.uiAccent,
                        ], range: r)
                    case "md_heading_2", "org_heading_2":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 1.13, weight: .semibold),
                            .foregroundColor: palette.uiAccent,
                        ], range: r)
                    case "md_heading_3", "md_heading_4", "md_heading_5", "md_heading_6",
                         "org_heading_3", "org_heading_4", "org_heading_5", "org_heading_6":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 1.05, weight: .semibold),
                            .foregroundColor: palette.uiFgPrimary,
                        ], range: r)
                    case "md_bold":
                        storage.addAttribute(.font, value: preferences.fontChoice.uiFont(size: baseSize, weight: .bold), range: r)
                    case "md_italic":
                        storage.addAttribute(.font, value: preferences.fontChoice.uiFont(size: baseSize, italic: true), range: r)
                    case "md_code_inline", "md_code_block":
                        storage.addAttributes([
                            .font: preferences.fontChoice.codeUIFont(size: baseSize * 0.94),
                            .foregroundColor: palette.uiCodeInk,
                            .backgroundColor: palette.uiBgCodePill,
                        ], range: r)
                    case "md_blockquote":
                        storage.addAttribute(.foregroundColor, value: palette.uiFgSecondary, range: r)
                    case "md_link":
                        storage.addAttributes([
                            .foregroundColor: palette.uiLink,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: r)
                    case "md_syntax_dim", "org_syntax_dim":
                        storage.addAttribute(.foregroundColor, value: palette.uiFgSyntaxDim, range: r)
                    case "md_checkbox_unchecked", "org_checkbox_unchecked":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize, weight: .bold),
                            .foregroundColor: palette.uiAccent,
                        ], range: r)
                    case "md_checkbox_checked", "org_checkbox_checked":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize, weight: .bold),
                            .foregroundColor: palette.uiCheckboxDone,
                        ], range: r)
                    case "org_todo":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 0.92, weight: .bold),
                            .foregroundColor: palette.uiOrgTodoFG,
                            .backgroundColor: palette.uiOrgTodoBG,
                        ], range: r)
                    case "org_done":
                        storage.addAttributes([
                            .font: preferences.fontChoice.uiFont(size: baseSize * 0.92, weight: .bold),
                            .foregroundColor: palette.uiOrgDoneFG,
                            .backgroundColor: palette.uiOrgDoneBG,
                        ], range: r)
                    default:
                        break
                    }
                }
            }
            storage.endEditing()
        }

        // MARK: - Inline Ghost Math Pills & Org Fold Gutter Overlays

        private func refreshOverlays(in tv: ScratchUITextView) {
            ghostButtons.forEach { $0.removeFromSuperview() }
            ghostButtons.removeAll(keepingCapacity: true)
            orgGutterButtons.forEach { $0.removeFromSuperview() }
            orgGutterButtons.removeAll(keepingCapacity: true)
            orgSummaryLabels.forEach { $0.removeFromSuperview() }
            orgSummaryLabels.removeAll(keepingCapacity: true)

            let caretVis = tv.selectedRange.location
            let maxRight = tv.bounds.width - tv.textContainerInset.right - 4
            let minLeft = tv.textContainerInset.left

            // 1. Render Amber/Yellow Inline '=' Ghost Math Pills
            if preferences.ghostMathEnabled {
                let ghostFont = UIFont.monospacedDigitSystemFont(ofSize: CGFloat(preferences.fontSize) * 0.92, weight: .semibold)
                for ghost in store.analysis.ghosts {
                    if suppressedGhostLine == ghost.line { continue }
                    guard let visOffset = projection.rawToVisible(ghost.utf16Offset),
                          let pos = tv.position(from: tv.beginningOfDocument, offset: visOffset) else {
                        continue
                    }
                    let caretRect = tv.caretRect(for: pos)
                    guard caretRect.origin.x.isFinite && caretRect.origin.y.isFinite else { continue }

                    let caretAfterEq = (caretVis >= visOffset && caretVis <= visOffset + ghost.utf16ReplaceLen)
                    let labelText = caretAfterEq ? "\(ghost.displayBadgeText) ↵" : ghost.displayBadgeText

                    let pill = GhostPillButton(type: .system)
                    pill.ghostDTO = ghost
                    var cfg = UIButton.Configuration.plain()
                    cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 7, bottom: 2, trailing: 7)
                    var attrTitle = AttributedString(labelText)
                    attrTitle.font = Font(ghostFont)
                    cfg.attributedTitle = attrTitle
                    pill.configuration = cfg
                    pill.tintColor = palette.uiGhostFG
                    pill.backgroundColor = palette.uiGhostBG
                    pill.layer.cornerRadius = 6
                    pill.layer.cornerCurve = .continuous
                    pill.layer.borderWidth = 0.75
                    pill.layer.borderColor = palette.uiGhostBorder.cgColor
                    pill.accessibilityLabel = "Math result \(ghost.displayBadgeText), tap to stamp into text"

                    let fitted = pill.sizeThatFits(CGSize(width: max(60, maxRight - minLeft), height: 32))
                    let pillW = min(fitted.width, max(60, maxRight - minLeft))
                    let pillH = max(22, fitted.height)
                    var pillX = caretRect.maxX + 6
                    if pillX + pillW > maxRight {
                        // Overflow guard: clamp inside trailing inset with opaque backing so zero right-edge clipping
                        pillX = max(minLeft, maxRight - pillW)
                        pill.backgroundColor = palette.uiBgCanvas.withAlphaComponent(0.94)
                    }
                    pill.frame = CGRect(x: floor(pillX), y: floor(caretRect.midY - pillH / 2), width: ceil(pillW), height: ceil(pillH))
                    pill.addAction(UIAction { [weak self, weak tv] _ in
                        guard let self, let tv else { return }
                        self.commitGhost(ghost, appendNewline: false, in: tv)
                    }, for: .touchUpInside)

                    tv.addSubview(pill)
                    ghostButtons.append(pill)
                }
            }

            // 2. Render Org-Mode Fold Gutter Buttons & Folded Summary Badges (Strictly When Org-Mode ON)
            if preferences.orgModeEnabled {
                let gutterCenterX = max(14, tv.textContainerInset.left - 16)
                for heading in store.analysis.orgHeadings where heading.subtreeUtf16Len > 0 {
                    guard let visLineStart = projection.rawToVisible(heading.lineUtf16Start),
                          let startPos = tv.position(from: tv.beginningOfDocument, offset: visLineStart) else {
                        continue
                    }
                    let lineRect = tv.caretRect(for: startPos)
                    guard lineRect.origin.y.isFinite else { continue }

                    let vis = store.foldVisibility(for: heading)
                    let symName = switch vis {
                    case .folded: "chevron.right"
                    case .children: "chevron.down.circle"
                    case .expanded: "chevron.down"
                    }

                    let gutterBtn = UIButton(type: .system)
                    gutterBtn.setImage(
                        UIImage(systemName: symName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                        for: .normal
                    )
                    gutterBtn.tintColor = vis == .folded ? palette.uiAccent : palette.uiFgSyntaxDim
                    gutterBtn.frame = CGRect(x: floor(gutterCenterX - 22), y: floor(lineRect.midY - 22), width: 44, height: 44)
                    gutterBtn.accessibilityLabel = "Org heading fold control, currently \(vis.rawValue)"
                    gutterBtn.addAction(UIAction { [weak self] _ in
                        guard let self else { return }
                        self.haptics.foldCycle()
                        self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                    }, for: .touchUpInside)
                    tv.addSubview(gutterBtn)
                    orgGutterButtons.append(gutterBtn)

                    // Folded summary pill right after heading end
                    if vis != .expanded,
                       let summary = heading.foldedSummary,
                       let visEnd = projection.rawToVisible(heading.lineUtf16Start + heading.lineUtf16Len),
                       let endPos = tv.position(from: tv.beginningOfDocument, offset: visEnd) {
                        let endRect = tv.caretRect(for: endPos)
                        let badge = UIButton(type: .system)
                        var cfg = UIButton.Configuration.plain()
                        cfg.contentInsets = NSDirectionalEdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6)
                        var attr = AttributedString("(\(summary)) …")
                        attr.font = .caption2.monospacedDigit()
                        cfg.attributedTitle = attr
                        badge.configuration = cfg
                        badge.tintColor = palette.uiFgSecondary
                        badge.backgroundColor = palette.uiBgElevated
                        badge.layer.cornerRadius = 5
                        badge.layer.borderWidth = 0.5
                        badge.layer.borderColor = UIColor(palette.borderSubtle).cgColor
                        let sz = badge.sizeThatFits(CGSize(width: 180, height: 24))
                        let bx = min(endRect.maxX + 8, max(minLeft, maxRight - sz.width))
                        badge.frame = CGRect(x: floor(bx), y: floor(endRect.midY - sz.height / 2), width: ceil(sz.width), height: ceil(sz.height))
                        badge.addAction(UIAction { [weak self] _ in
                            guard let self else { return }
                            self.haptics.foldCycle()
                            self.store.cycleOrgFold(for: heading, preferences: self.preferences)
                        }, for: .touchUpInside)
                        tv.addSubview(badge)
                        orgSummaryLabels.append(badge)
                    }
                }
            }
        }

        // MARK: - UITextViewDelegate (Return Commit & Destructive Auto-Unfold Safety)

        public func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard !isApplyingProgrammaticUpdate else { return true }
            suppressedGhostLine = nil

            // 1. Return immediately after '=' commits the inline ghost answer cleanly
            if text == "\n", range.length == 0, preferences.ghostMathEnabled {
                let rawLoc = projection.visibleToRawOffset(range.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    rawLoc >= $0.utf16Offset && rawLoc <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    if let scratchTV = textView as? ScratchUITextView {
                        commitGhost(ghost, appendNewline: true, in: scratchTV)
                        return false
                    }
                }
            }

            // 2. Destructive-Edit Auto-Unfold Safety: if deleting/cutting across a folded Org subtree, unfold first!
            if preferences.orgModeEnabled && !projection.isIdentity {
                let rawRange = projection.visibleToRawRange(range)
                let touchesFoldedHeading = store.analysis.orgHeadings.first { heading in
                    guard store.foldVisibility(for: heading) != .expanded else { return false }
                    let headingEnd = heading.lineUtf16Start + heading.lineUtf16Len + 1
                    return (rawRange.length > 0 && rawRange.location <= headingEnd && (rawRange.location + rawRange.length) >= heading.lineUtf16Start)
                        || projection.crossesHiddenLines(rawRange: rawRange, rawText: store.bufferText)
                }
                if let foldedHeading = touchesFoldedHeading {
                    haptics.warning()
                    store.setFoldVisibility(.expanded, for: foldedHeading, preferences: preferences)
                    store.showToast("Unfolded hidden lines — delete again to edit")
                    return false
                }
            }

            // 3. When Org projection is folded, map edits directly onto raw buffer cleanly
            if !projection.isIdentity {
                let rawRange = projection.visibleToRawRange(range)
                let ns = store.bufferText as NSString
                guard rawRange.location >= 0, rawRange.location + rawRange.length <= ns.length else { return false }
                let updated = ns.replacingCharacters(in: rawRange, with: text)
                let nextRawCaret = rawRange.location + (text as NSString).length
                store.updateBufferText(updated, preferences: preferences)
                if let scratchTV = textView as? ScratchUITextView {
                    applyAll(to: scratchTV, palette: palette, forceTextSync: true)
                    let visCaret = projection.rawToVisible(nextRawCaret) ?? (scratchTV.text as NSString).length
                    scratchTV.selectedRange = NSRange(location: visCaret, length: 0)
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
            store.updateCursorAndScroll(
                location: rawRange.location,
                length: rawRange.length,
                scrollY: Double(textView.contentOffset.y)
            )
            if let scratchTV = textView as? ScratchUITextView {
                refreshOverlays(in: scratchTV)
            }
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            store.updateCursorAndScroll(
                location: store.foldState.cursorUtf16Location,
                length: store.foldState.cursorUtf16Length,
                scrollY: Double(scrollView.contentOffset.y)
            )
        }

        // MARK: - Interactive Checkbox Tap Handling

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
                // Verify tap was actually near the checkbox glyph rect (prevents hijacking nearby words)
                if let visBoxStart = projection.rawToVisible(box.utf16Start),
                   let pos = tv.position(from: tv.beginningOfDocument, offset: visBoxStart) {
                    let rect = tv.caretRect(for: pos).insetBy(dx: -22, dy: -22)
                    if rect.contains(pt) {
                        haptics.subtleTap()
                        _ = store.toggleCheckbox(box, preferences: preferences)
                        applyAll(to: tv, palette: palette, forceTextSync: true)
                    }
                }
            }
        }

        // MARK: - Actions & Keyboard Helpers

        func commitGhost(_ ghost: ScratchbufMathGhostDTO, appendNewline: Bool, in tv: ScratchUITextView) {
            haptics.commitSuccess()
            if let newRawCaret = store.commitGhost(ghost, appendNewline: appendNewline, preferences: preferences) {
                applyAll(to: tv, palette: palette, forceTextSync: true)
                let visCaret = projection.rawToVisible(newRawCaret) ?? (tv.text as NSString).length
                tv.selectedRange = NSRange(location: visCaret, length: 0)
            }
        }

        func insertText(_ snippet: String, into tv: ScratchUITextView) {
            haptics.subtleTap()
            if let range = tv.selectedTextRange {
                tv.replace(range, withText: snippet)
            }
        }

        func insertLinePrefix(_ prefix: String, into tv: ScratchUITextView) {
            haptics.subtleTap()
            let ns = tv.text as NSString
            let sel = tv.selectedRange
            let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            let startPos = tv.position(from: tv.beginningOfDocument, offset: lineRange.location)
            if let startPos, let textRange = tv.textRange(from: startPos, to: startPos) {
                tv.replace(textRange, withText: prefix)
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
            case "cancel":
                let rawCaret = projection.visibleToRawOffset(textView.selectedRange.location)
                if let ghost = store.analysis.ghosts.first(where: {
                    rawCaret >= $0.utf16Offset - 32 && rawCaret <= $0.utf16Offset + $0.utf16ReplaceLen
                }) {
                    suppressedGhostLine = ghost.line
                    refreshOverlays(in: textView)
                } else if textView.selectedRange.length > 0 {
                    textView.selectedRange = NSRange(location: textView.selectedRange.location, length: 0)
                }
            case "collapse_all":
                haptics.foldCycle()
                store.toggleCollapseExpandAll(preferences: preferences)
            default:
                onHardwareShortcut(action)
            }
        }
    }
}
#endif
