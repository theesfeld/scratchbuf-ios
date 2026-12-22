// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit

// MARK: - Pooled Expanded-Hitbox Overlay Buttons

private final class GhostPillButton: UIButton {
    var ghostDTO: ScratchbufMathGhostDTO?
    var ghostRevision: Int64 = 0
    var lastStyleSignature: String = ""
    var isPlacedBelowLine: Bool = false

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Bounded hit-area expansion: keeps comfortable tap target without bleeding onto adjacent lines or trailing text.
        let leftPad: CGFloat = 2
        let rightPad = min(14, max(4, 44 - bounds.width))
        let vPad = min(6, max(0, (40 - bounds.height) / 2))
        let expanded = CGRect(
            x: bounds.minX - leftPad,
            y: bounds.minY - vPad,
            width: bounds.width + leftPad + rightPad,
            height: bounds.height + vPad * 2
        )
        return expanded.contains(point)
    }
}

private final class ExpandedHitButton: UIButton {
    var headingDTO: ScratchbufOrgHeadingDTO?
    var lastStyleSignature: String = ""

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let hPad = max(0, (44 - bounds.width) / 2)
        let vPad = min(8, max(0, (44 - bounds.height) / 2))
        return bounds.insetBy(dx: -hPad, dy: -vPad).contains(point)
    }
}

// MARK: - Editor Overlay Manager (Ghost Pills, Unified Fold Chevrons & VoiceOver Short-Circuit)

@MainActor
final class EditorOverlayManager: NSObject {
    struct GhostKey: Hashable {
        let line: Int
        let anchorUtf16: Int
    }

    private struct OverlayState: Equatable {
        let bufferRevision: Int64
        let styleFingerprint: String
        let visibleRange: NSRange
    }

    struct Callbacks {
        var onCommitGhost: @MainActor (ScratchbufMathGhostDTO, Int64?) -> Void
        var onCopyGhostResult: @MainActor (ScratchbufMathGhostDTO) -> Void
        var onDismissGhost: @MainActor (ScratchbufMathGhostDTO) -> Void
        var onCycleHeadingFold: @MainActor (ScratchbufOrgHeadingDTO) -> Void
        var onToggleCheckbox: @MainActor (ScratchbufCheckboxDTO) -> Void
        var onCycleOrgTodo: @MainActor () -> Void
        var onPreviewAttachment: @MainActor (String) -> Void
        var onAccessibilityStatusChanged: @MainActor () -> Void
    }

    private let callbacks: Callbacks
    private let maxPoolSize = 48

    private var activeGhostButtons: [GhostKey: GhostPillButton] = [:]
    private var ghostPool: [GhostPillButton] = []
    private var activeGutterButtons: [Int: ExpandedHitButton] = [:]
    private var gutterPool: [ExpandedHitButton] = []
    private var activeSummaryButtons: [Int: ExpandedHitButton] = [:]
    private var summaryPool: [ExpandedHitButton] = []

    private struct GhostFontCacheKey: Equatable {
        let fontSize: Double
        let contentSizeCategory: UIContentSizeCategory
    }

    private var previousGhostLines: Set<Int> = []
    private(set) var lastOverlayOffsetY: CGFloat = -.greatestFiniteMagnitude
    private var lastOverlayState: OverlayState?
    private(set) var lastOverlayGhostCaretLine: Int?
    private(set) var lastAccessibilityCaretLine: Int = -1
    private var cachedGhostFontKey: GhostFontCacheKey?
    private var cachedGhostFont: UIFont?
    private var cachedSummaryFontCategory: UIContentSizeCategory?
    private var cachedSummaryFont: UIFont?

    // Dismissed ghosts tracked by (line, anchorUtf16) -> raw line text at dismissal time
    private var dismissedGhosts: [GhostKey: String] = [:]

    var dismissedGhostCount: Int { dismissedGhosts.count }

    init(callbacks: Callbacks) {
        self.callbacks = callbacks
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityStatusDidChange),
            name: UIAccessibility.voiceOverStatusDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityStatusDidChange),
            name: UIAccessibility.switchControlStatusDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func teardown() {
        NotificationCenter.default.removeObserver(self)
        for (_, btn) in activeGhostButtons { btn.removeFromSuperview() }
        for btn in ghostPool { btn.removeFromSuperview() }
        for (_, btn) in activeGutterButtons { btn.removeFromSuperview() }
        for btn in gutterPool { btn.removeFromSuperview() }
        for (_, btn) in activeSummaryButtons { btn.removeFromSuperview() }
        for btn in summaryPool { btn.removeFromSuperview() }
        activeGhostButtons.removeAll()
        ghostPool.removeAll()
        activeGutterButtons.removeAll()
        gutterPool.removeAll()
        activeSummaryButtons.removeAll()
        summaryPool.removeAll()
    }

    @objc private func handleAccessibilityStatusDidChange() {
        callbacks.onAccessibilityStatusChanged()
    }

    func invalidateFontCache() {
        cachedGhostFontKey = nil
        cachedGhostFont = nil
        cachedSummaryFontCategory = nil
        cachedSummaryFont = nil
    }

    private func resolvedGhostFont(fontSize: Double, contentSizeCategory: UIContentSizeCategory) -> UIFont {
        let key = GhostFontCacheKey(fontSize: fontSize, contentSizeCategory: contentSizeCategory)
        if key == cachedGhostFontKey, let font = cachedGhostFont {
            return font
        }
        let rawGhostFont = UIFont.monospacedDigitSystemFont(ofSize: CGFloat(fontSize) * 0.92, weight: .semibold)
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: rawGhostFont)
        cachedGhostFontKey = key
        cachedGhostFont = font
        return font
    }

    private func resolvedSummaryFont(contentSizeCategory: UIContentSizeCategory) -> UIFont {
        if contentSizeCategory == cachedSummaryFontCategory, let font = cachedSummaryFont {
            return font
        }
        let font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            maximumPointSize: 16
        )
        cachedSummaryFontCategory = contentSizeCategory
        cachedSummaryFont = font
        return font
    }

    // MARK: - Dismissed Ghost Tracking

    private static func lineTextAtAnchor(in ns: NSString, anchorUtf16: Int) -> String? {
        guard anchorUtf16 >= 0, anchorUtf16 <= ns.length else { return nil }
        let lineRange = EditorTextTransforms.strictLFLineRange(in: ns, at: anchorUtf16)
        let contentRange = EditorTextTransforms.strictLFLineContentRange(in: ns, lineRange: lineRange)
        return ns.substring(with: contentRange)
    }

    func pruneChangedDismissedGhosts(rawText: String) {
        guard !dismissedGhosts.isEmpty else { return }
        let ns = rawText as NSString
        var toRemove: [GhostKey] = []
        for (key, savedLineText) in dismissedGhosts {
            if Self.lineTextAtAnchor(in: ns, anchorUtf16: key.anchorUtf16) != savedLineText {
                toRemove.append(key)
            }
        }
        for key in toRemove {
            dismissedGhosts.removeValue(forKey: key)
        }
    }

    func isGhostDismissed(_ ghost: ScratchbufMathGhostDTO, rawText: String) -> Bool {
        guard !dismissedGhosts.isEmpty else { return false }
        let key = GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset)
        guard let savedLine = dismissedGhosts[key] else { return false }
        return Self.lineTextAtAnchor(in: rawText as NSString, anchorUtf16: key.anchorUtf16) == savedLine
    }

    func dismissGhost(_ ghost: ScratchbufMathGhostDTO, rawText: String) {
        let key = GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset)
        dismissedGhosts[key] = Self.lineTextAtAnchor(in: rawText as NSString, anchorUtf16: key.anchorUtf16) ?? ""
    }

    func clearDismissedGhost(_ ghost: ScratchbufMathGhostDTO) {
        dismissedGhosts.removeValue(forKey: GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset))
    }

    func currentGhostCaretLine(
        in tv: ScratchUITextView,
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        projection: VisibleProjection
    ) -> Int? {
        guard preferences.ghostMathEnabled, !store.analysis.ghosts.isEmpty else { return nil }
        let caretVis = tv.selectedRange.location
        let rawCaret = projection.visibleToRawOffset(caretVis)
        let rawText = store.bufferText
        for ghost in store.analysis.ghosts where !isGhostDismissed(ghost, rawText: rawText) {
            if rawCaret >= ghost.utf16Offset && rawCaret <= ghost.utf16Offset + ghost.utf16ReplaceLen {
                return ghost.line
            }
        }
        return nil
    }

    // MARK: - Pooled Viewport-Culled Overlay Rendering

    func refreshOverlays(
        in tv: ScratchUITextView,
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        projection: VisibleProjection,
        styleFingerprint: String,
        force: Bool = false
    ) {
        guard tv.bounds.width > 0 else { return }

        let visRange = EditorStyler.visibleUTF16Range(in: tv, padding: 256)
        let ghostCaretLine = currentGhostCaretLine(in: tv, store: store, preferences: preferences, projection: projection)
        let candidateState = OverlayState(
            bufferRevision: store.bufferRevision,
            styleFingerprint: styleFingerprint,
            visibleRange: visRange
        )

        if !force
            && lastOverlayState == candidateState
            && lastOverlayGhostCaretLine == ghostCaretLine
            && abs(tv.contentOffset.y - lastOverlayOffsetY) < 40 {
            return
        }

        lastOverlayState = candidateState
        lastOverlayGhostCaretLine = ghostCaretLine
        lastOverlayOffsetY = tv.contentOffset.y

        let visRangeStart = visRange.location
        let visRangeEnd = visRange.location + visRange.length
        let visibleBounds = tv.bounds.insetBy(dx: 0, dy: -220)
        let caretVis = tv.selectedRange.location
        let rawText = store.bufferText
        let currentRevision = store.bufferRevision

        // Respect safe-area & unobscured bounds (landscape Dynamic Island + iPadOS 27 trailing sheets).
        let layoutFrame = tv.safeAreaLayoutGuide.layoutFrame
        let unobscuredLeft = layoutFrame.width > 0 ? layoutFrame.minX : tv.safeAreaInsets.left
        let unobscuredRight = layoutFrame.width > 0
            ? min(tv.bounds.width, layoutFrame.maxX)
            : (tv.bounds.width - tv.safeAreaInsets.right)
        let usableWidth = max(0, unobscuredRight - unobscuredLeft)
        let isWide = usableWidth > 808
        let minLeft = max(tv.textContainerInset.left, unobscuredLeft + 8)
        let maxRight = isWide
            ? (unobscuredRight - 12)
            : min(unobscuredRight - 8, tv.bounds.width - tv.textContainerInset.right - 4)
        let allowMotion = !UIAccessibility.isReduceMotionEnabled
        let contentSizeCategory = tv.traitCollection.preferredContentSizeCategory

        // 1. Render Amber Inline '=' Ghost Math Pills (Viewport UTF-16 Culled)
        var nextActiveGhosts: [GhostKey: GhostPillButton] = [:]
        var currentGhostLines = Set<Int>()

        if preferences.ghostMathEnabled && !store.analysis.ghosts.isEmpty {
            let ghostFont = resolvedGhostFont(fontSize: preferences.fontSize, contentSizeCategory: contentSizeCategory)
            let paletteKey = "\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)|\(preferences.fontSize)|\(contentSizeCategory.rawValue)"

            for ghost in store.analysis.ghosts {
                if isGhostDismissed(ghost, rawText: rawText) { continue }
                currentGhostLines.insert(ghost.line)
                guard let visOffset = projection.rawToVisible(ghost.utf16Offset, isEndBound: true) else { continue }
                guard visOffset >= visRangeStart && visOffset <= visRangeEnd else { continue }
                guard let pos = tv.position(from: tv.beginningOfDocument, offset: visOffset) else { continue }

                let caretRect = tv.caretRect(for: pos)
                guard caretRect.origin.x.isFinite && caretRect.origin.y.isFinite else { continue }
                guard caretRect.maxY >= visibleBounds.minY && caretRect.minY <= visibleBounds.maxY else { continue }

                let caretAfterEq = (caretVis >= visOffset && caretVis <= visOffset + ghost.utf16ReplaceLen)
                let labelText = caretAfterEq ? "\(ghost.displayBadgeText) ↵" : ghost.displayBadgeText
                let key = GhostKey(line: ghost.line, anchorUtf16: ghost.utf16Offset)
                let (pill, wasActive) = acquireGhostButton(for: key, in: tv)

                let baseSig = "\(labelText)|\(paletteKey)"
                if pill.lastStyleSignature != baseSig || pill.ghostDTO != ghost {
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
                    pill.accessibilityLabel = "Math result \(ghost.displayBadgeText), tap to stamp into text, long press for options"
                    pill.menu = makeGhostContextMenu(for: ghost, pill: pill)
                    pill.ghostDTO = ghost
                    pill.lastStyleSignature = baseSig
                    pill.isPlacedBelowLine = false
                }
                pill.ghostRevision = currentRevision

                let availW = max(60, maxRight - minLeft)
                let fitted = pill.sizeThatFits(CGSize(width: availW, height: 40))
                let pillW = min(fitted.width, availW)
                let pillH = max(24, fitted.height)

                let placement = resolveGhostFrame(
                    caretRect: caretRect,
                    pillW: pillW,
                    pillH: pillH,
                    visOffset: visOffset,
                    in: tv,
                    minLeft: minLeft,
                    maxRight: maxRight
                )

                if placement.usesElevatedBackground != pill.isPlacedBelowLine, var updatedCfg = pill.configuration {
                    updatedCfg.background.backgroundColor = placement.usesElevatedBackground ? palette.uiBgElevated : palette.uiGhostBG
                    pill.configuration = updatedCfg
                    pill.isPlacedBelowLine = placement.usesElevatedBackground
                }

                if pill.frame != placement.frame {
                    pill.frame = placement.frame
                }

                if allowMotion && !wasActive && !previousGhostLines.contains(ghost.line) {
                    pill.alpha = 0
                    UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                        pill.alpha = 1
                    }
                } else if pill.alpha < 1 {
                    pill.alpha = 1
                }

                nextActiveGhosts[key] = pill
            }
        }
        recycleGhostButtons(activeGhostButtons)
        activeGhostButtons = nextActiveGhosts
        previousGhostLines = currentGhostLines

        // 2. Render Unified Fold Gutter Chevrons & Summary Pills for BOTH Org (`*`) and Markdown (`#`) headings
        var nextActiveGutters: [Int: ExpandedHitButton] = [:]
        var nextActiveSummaries: [Int: ExpandedHitButton] = [:]

        let foldingEnabled = preferences.headingFoldingEnabled && preferences.formatMode != .none
        if foldingEnabled && !store.analysis.headings.isEmpty {
            let gutterCenterX = max(unobscuredLeft + 22, tv.textContainerInset.left - 22)
            let summaryFont = resolvedSummaryFont(contentSizeCategory: contentSizeCategory)
            let chevronPointSize = min(18, UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 11))
            let chevronSymbolCfg = UIImage.SymbolConfiguration(pointSize: chevronPointSize, weight: .semibold)
            let themeKey = "\(preferences.themeID.rawValue)|\(palette.isDark)|\(palette.isHighContrast)|\(preferences.oledBlack)|\(contentSizeCategory.rawValue)"

            for heading in store.analysis.headings where heading.subtreeUtf16Len > 0 {
                guard let visLineStart = projection.rawToVisible(heading.lineUtf16Start, isEndBound: false) else { continue }
                guard visLineStart >= visRangeStart && visLineStart <= visRangeEnd else { continue }
                guard let startPos = tv.position(from: tv.beginningOfDocument, offset: visLineStart) else { continue }

                let lineRect = tv.caretRect(for: startPos)
                guard lineRect.origin.y.isFinite else { continue }
                guard lineRect.maxY >= visibleBounds.minY && lineRect.minY <= visibleBounds.maxY else { continue }

                let vis = store.foldVisibility(for: heading)
                let symName = switch vis {
                case .folded: "chevron.right"
                case .children: "chevron.down.circle"
                case .expanded: "chevron.down"
                }

                let gutterBtn = acquireFoldButton(for: heading.line, active: &activeGutterButtons, pool: &gutterPool, in: tv)
                gutterBtn.headingDTO = heading
                let gutterSig = "\(symName)|\(vis.rawValue)|\(themeKey)"
                if gutterBtn.lastStyleSignature != gutterSig {
                    gutterBtn.setImage(
                        UIImage(systemName: symName, withConfiguration: chevronSymbolCfg),
                        for: .normal
                    )
                    gutterBtn.tintColor = vis == .folded ? palette.uiAccent : palette.uiFgSyntaxDim
                    gutterBtn.accessibilityLabel = "Heading fold control, currently \(vis.rawValue)"
                    gutterBtn.accessibilityHint = "Cycles folded, children, and expanded"
                    gutterBtn.lastStyleSignature = gutterSig
                }
                let gutterFrame = CGRect(x: floor(gutterCenterX - 22), y: floor(lineRect.midY - 22), width: 44, height: 44)
                if gutterBtn.frame != gutterFrame {
                    gutterBtn.frame = gutterFrame
                }
                nextActiveGutters[heading.line] = gutterBtn

                if vis != .expanded,
                   let summary = heading.foldedSummary,
                   let visEnd = projection.rawToVisible(heading.lineUtf16Start + heading.lineUtf16Len, isEndBound: true),
                   let endPos = tv.position(from: tv.beginningOfDocument, offset: visEnd) {
                    let endRect = tv.caretRect(for: endPos)
                    let badge = acquireFoldButton(for: heading.line, active: &activeSummaryButtons, pool: &summaryPool, in: tv)
                    badge.headingDTO = heading
                    let badgeSig = "\(summary)|\(themeKey)"
                    if badge.lastStyleSignature != badgeSig {
                        var cfg = UIButton.Configuration.plain()
                        cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
                        cfg.background.cornerRadius = 5
                        cfg.background.backgroundColor = palette.uiBgElevated
                        cfg.background.strokeColor = palette.uiBorderSubtle
                        cfg.background.strokeWidth = 0.5
                        cfg.baseForegroundColor = palette.uiFgSecondary
                        var attr = AttributedString("(\(summary)) …")
                        attr.uiKit.font = summaryFont
                        cfg.attributedTitle = attr
                        badge.configuration = cfg
                        badge.accessibilityLabel = "Expand \(summary)"
                        badge.lastStyleSignature = badgeSig
                    }

                    let availW = max(72, maxRight - minLeft)
                    let sz = badge.sizeThatFits(CGSize(width: min(190, availW), height: 34))
                    let inlineX = endRect.maxX + 8
                    let badgeFrame: CGRect
                    if inlineX + sz.width <= maxRight {
                        badgeFrame = CGRect(x: floor(inlineX), y: floor(endRect.midY - sz.height / 2), width: ceil(sz.width), height: ceil(sz.height))
                    } else {
                        let bx = max(minLeft, maxRight - sz.width)
                        badgeFrame = CGRect(x: floor(bx), y: floor(endRect.maxY + 2), width: ceil(sz.width), height: ceil(sz.height))
                    }
                    if badge.frame != badgeFrame {
                        badge.frame = badgeFrame
                    }
                    nextActiveSummaries[heading.line] = badge
                }
            }
        }
        recycleFoldButtons(activeGutterButtons, pool: &gutterPool)
        recycleFoldButtons(activeSummaryButtons, pool: &summaryPool)
        activeGutterButtons = nextActiveGutters
        activeSummaryButtons = nextActiveSummaries

        updateAccessibilityCustomActions(in: tv, store: store, preferences: preferences, projection: projection, visibleRange: visRange)
    }

    /// Returns the trailing X coordinate (in `tv` coordinates) of the FIRST visual line fragment
    /// covering `contentRange`, preventing multi-wrap lines with short final tails from looking clear.
    private static func firstVisualLineMaxX(for contentRange: NSRange, in tv: ScratchUITextView) -> CGFloat? {
        guard contentRange.length > 0 else { return nil }
        if let startPos = tv.position(from: tv.beginningOfDocument, offset: contentRange.location),
           let endPos = tv.position(from: tv.beginningOfDocument, offset: contentRange.location + contentRange.length),
           let textRange = tv.textRange(from: startPos, to: endPos) {
            let firstRect = tv.firstRect(for: textRange)
            if !firstRect.isNull && !firstRect.isInfinite && firstRect.maxX.isFinite && firstRect.width > 0 {
                return firstRect.maxX
            }
        }
        if let tlm = tv.textLayoutManager,
           let cm = tlm.textContentManager,
           let startLoc = cm.location(cm.documentRange.location, offsetBy: contentRange.location) {
            let endLoc = cm.location(startLoc, offsetBy: contentRange.length)
            if let textRange = NSTextRange(location: startLoc, end: endLoc) {
                tlm.ensureLayout(for: textRange)
            }
            if let frag = tlm.textLayoutFragment(for: startLoc),
               let firstLine = frag.textLineFragments.first {
                let maxX = tv.textContainerInset.left + frag.layoutFragmentFrame.minX + firstLine.typographicBounds.maxX
                if maxX.isFinite {
                    return maxX
                }
            }
        }
        if let endPos = tv.position(from: tv.beginningOfDocument, offset: contentRange.location + contentRange.length) {
            let endRect = tv.caretRect(for: endPos)
            if endRect.maxX.isFinite {
                return endRect.maxX
            }
        }
        return nil
    }

    /// Computes non-occluding Ghost Pill placement: inline when space allows, otherwise checks next-line
    /// first visual fragment and previous-line trailing margins so below/above fallback never covers wrapped text.
    private func resolveGhostFrame(
        caretRect: CGRect,
        pillW: CGFloat,
        pillH: CGFloat,
        visOffset: Int,
        in tv: ScratchUITextView,
        minLeft: CGFloat,
        maxRight: CGFloat
    ) -> (frame: CGRect, usesElevatedBackground: Bool) {
        let inlineX = caretRect.maxX + 6
        if inlineX + pillW <= maxRight {
            let frame = CGRect(x: floor(inlineX), y: floor(caretRect.midY - pillH / 2), width: ceil(pillW), height: ceil(pillH))
            return (frame, false)
        }

        let visNS = tv.textStorage.string as NSString
        let alignedX = max(minLeft, maxRight - pillW)
        let currentLineRange = EditorTextTransforms.strictLFLineRange(in: visNS, at: visOffset)
        let currentContent = EditorTextTransforms.strictLFLineContentRange(in: visNS, lineRange: currentLineRange)
        let nextLineStart = currentLineRange.location + currentLineRange.length

        // Safe below-line placement if no wrapped tail of the current line sits below `caretRect`,
        // and we are at EOF, next line is blank, or the FIRST visual line fragment of `nextLineRange` ends left of `alignedX`.
        var belowOccludesNextLine = false
        let currentContentEnd = currentContent.location + currentContent.length
        if visOffset < currentContentEnd,
           let currentEndPos = tv.position(from: tv.beginningOfDocument, offset: currentContentEnd) {
            let currentEndRect = tv.caretRect(for: currentEndPos)
            if currentEndRect.origin.y.isFinite
                && (currentEndRect.midY - caretRect.midY) > max(2, caretRect.height * 0.5) {
                belowOccludesNextLine = true
            }
        }
        if !belowOccludesNextLine, nextLineStart < visNS.length {
            let nextLineRange = EditorTextTransforms.strictLFLineRange(in: visNS, at: nextLineStart)
            let nextContent = EditorTextTransforms.strictLFLineContentRange(in: visNS, lineRange: nextLineRange)
            if let firstFragMaxX = Self.firstVisualLineMaxX(for: nextContent, in: tv),
               firstFragMaxX + 6 > alignedX {
                belowOccludesNextLine = true
            }
        }

        if !belowOccludesNextLine {
            let frame = CGRect(x: floor(alignedX), y: floor(caretRect.maxY + 2), width: ceil(pillW), height: ceil(pillH))
            return (frame, true)
        }

        // Fallback above-right ONLY when `caretRect` sits on visual line 1 of the current logical line
        // (never occlude visual line 1 of a wrapped math expression!) and the space above `alignedX` is clear.
        var isCaretOnFirstVisualLine = false
        if let lineStartPos = tv.position(from: tv.beginningOfDocument, offset: currentLineRange.location) {
            let lineStartRect = tv.caretRect(for: lineStartPos)
            if lineStartRect.origin.y.isFinite && lineStartRect.height.isFinite {
                let lineTolerance = max(2, min(caretRect.height, lineStartRect.height) * 0.5)
                isCaretOnFirstVisualLine = abs(caretRect.midY - lineStartRect.midY) <= lineTolerance
            }
        }

        let aboveY = caretRect.minY - pillH - 2
        if isCaretOnFirstVisualLine && aboveY >= tv.textContainerInset.top {
            var aboveOccludesPrevLine = false
            if currentLineRange.location > 0 {
                let prevLineRange = EditorTextTransforms.strictLFLineRange(in: visNS, at: currentLineRange.location - 1)
                let prevContent = EditorTextTransforms.strictLFLineContentRange(in: visNS, lineRange: prevLineRange)
                if prevContent.length > 0,
                   let prevEndPos = tv.position(from: tv.beginningOfDocument, offset: prevContent.location + prevContent.length) {
                    let prevEndRect = tv.caretRect(for: prevEndPos)
                    if prevEndRect.maxX.isFinite && prevEndRect.maxX + 6 > alignedX {
                        aboveOccludesPrevLine = true
                    }
                }
            }
            if !aboveOccludesPrevLine {
                let frame = CGRect(x: floor(alignedX), y: floor(aboveY), width: ceil(pillW), height: ceil(pillH))
                return (frame, true)
            }
        }

        // Last resort: float compactly at the trailing edge of the current line instead of covering the next line.
        let frame = CGRect(x: floor(alignedX), y: floor(caretRect.midY - pillH / 2), width: ceil(pillW), height: ceil(pillH))
        return (frame, true)
    }

    // MARK: - VoiceOver / Switch Control Custom Actions (Short-Circuited When Inactive)

    func updateAccessibilityCustomActions(
        in tv: ScratchUITextView,
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        projection: VisibleProjection,
        visibleRange: NSRange? = nil
    ) {
        guard UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning else {
            if tv.accessibilityCustomActions != nil {
                tv.accessibilityCustomActions = nil
            }
            return
        }

        var actions: [UIAccessibilityCustomAction] = []
        let rawCaret = projection.visibleToRawOffset(tv.selectedRange.location)
        let rawText = store.bufferText
        let ns = rawText as NSString
        lastAccessibilityCaretLine = EditorTextTransforms.strictLFLineIndex(in: ns, at: rawCaret)

        // Prioritize visible viewport ghosts first (capped at 6 total)
        if preferences.ghostMathEnabled && !store.analysis.ghosts.isEmpty {
            let visRange = visibleRange ?? EditorStyler.visibleUTF16Range(in: tv, padding: 256)
            let visStart = visRange.location
            let visEnd = visRange.location + visRange.length
            var prioritized: [ScratchbufMathGhostDTO] = []
            var offscreen: [ScratchbufMathGhostDTO] = []
            for ghost in store.analysis.ghosts where !isGhostDismissed(ghost, rawText: rawText) {
                if let visOff = projection.rawToVisible(ghost.utf16Offset, isEndBound: true),
                   visOff >= visStart && visOff <= visEnd {
                    prioritized.append(ghost)
                    if prioritized.count >= 6 { break }
                } else if offscreen.count < 6 {
                    offscreen.append(ghost)
                }
            }
            let selectedGhosts = (prioritized + offscreen).prefix(6)
            let revision = store.bufferRevision
            for ghost in selectedGhosts {
                let name = ghost.isApproximate
                    ? "Insert approximate result: \(ghost.formattedResult)"
                    : "Insert math result: \(ghost.formattedResult)"
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self else { return false }
                    self.callbacks.onCommitGhost(ghost, revision)
                    return true
                })
            }
        }

        // Unified heading fold action (Org `*` & Markdown `#`)
        if preferences.headingFoldingEnabled && preferences.formatMode != .none,
           let heading = store.analysis.headings.last(where: { $0.lineUtf16Start <= rawCaret && $0.subtreeUtf16Len > 0 }) {
            let vis = store.foldVisibility(for: heading)
            actions.append(UIAccessibilityCustomAction(name: "Cycle heading fold (currently \(vis.rawValue))") { [weak self] _ in
                guard let self else { return false }
                self.callbacks.onCycleHeadingFold(heading)
                return true
            })
        }

        let lineRange = EditorTextTransforms.strictLFLineRange(in: ns, at: min(rawCaret, ns.length))
        if let box = store.analysis.checkboxes.first(where: {
            $0.utf16Start >= lineRange.location && $0.utf16Start < lineRange.location + lineRange.length
        }) {
            let label = box.source == .orgTodo ? "Cycle Org task state on current line" : "Toggle checkbox on current line"
            actions.append(UIAccessibilityCustomAction(name: label) { [weak self] _ in
                guard let self else { return false }
                if box.source == .orgTodo {
                    self.callbacks.onCycleOrgTodo()
                } else {
                    self.callbacks.onToggleCheckbox(box)
                }
                return true
            })
        }

        // Derive attachment preview actions directly from `store.analysis.spans` (current line first, capped at 6; zero regex full-buffer scan!)
        var seenAttachments = Set<String>()
        var orderedAttachments: [String] = []
        let lineEnd = lineRange.location + lineRange.length

        for pass in 0..<2 {
            if orderedAttachments.count >= 6 { break }
            for span in store.analysis.spans where span.kind == .mdLink || span.kind == .orgLink {
                if orderedAttachments.count >= 6 { break }
                let isOnCurrentLine = span.utf16Start >= lineRange.location && span.utf16Start < lineEnd
                if (pass == 0 && !isOnCurrentLine) || (pass == 1 && isOnCurrentLine) {
                    continue
                }
                let rawTarget: String
                if let target = span.targetURL {
                    rawTarget = target
                } else if span.utf16Start >= 0, span.utf16Start + span.utf16Len <= ns.length {
                    rawTarget = ns.substring(with: NSRange(location: span.utf16Start, length: span.utf16Len))
                } else {
                    continue
                }
                if let filename = EditorStyler.extractValidatedAttachmentFilename(from: rawTarget),
                   seenAttachments.insert(filename).inserted {
                    orderedAttachments.append(filename)
                }
            }
        }

        for filename in orderedAttachments {
            actions.append(UIAccessibilityCustomAction(name: "Preview attachment \(filename)") { [weak self] _ in
                guard let self else { return false }
                self.callbacks.onPreviewAttachment(filename)
                return true
            })
        }

        tv.accessibilityCustomActions = actions.isEmpty ? nil : actions
    }

    // MARK: - Pooling & Actions

    private func acquireGhostButton(for key: GhostKey, in tv: ScratchUITextView) -> (button: GhostPillButton, wasActive: Bool) {
        if let existing = activeGhostButtons.removeValue(forKey: key) {
            existing.isHidden = false
            return (existing, true)
        }
        if let pooled = ghostPool.popLast() {
            pooled.isHidden = false
            pooled.alpha = 1
            if pooled.superview !== tv {
                tv.addSubview(pooled)
            }
            return (pooled, false)
        }
        let btn = GhostPillButton(type: .system)
        btn.showsMenuAsPrimaryAction = false
        btn.addTarget(self, action: #selector(handleGhostPillTap(_:)), for: .touchUpInside)
        tv.addSubview(btn)
        return (btn, false)
    }

    private func recycleGhostButtons(_ leftover: [GhostKey: GhostPillButton]) {
        for (_, btn) in leftover {
            btn.isHidden = true
            btn.ghostDTO = nil
            btn.menu = nil
            if ghostPool.count < maxPoolSize {
                ghostPool.append(btn)
            } else {
                btn.removeFromSuperview()
            }
        }
    }

    private func acquireFoldButton(
        for line: Int,
        active: inout [Int: ExpandedHitButton],
        pool: inout [ExpandedHitButton],
        in tv: ScratchUITextView
    ) -> ExpandedHitButton {
        if let existing = active.removeValue(forKey: line) {
            existing.isHidden = false
            return existing
        }
        if let pooled = pool.popLast() {
            pooled.isHidden = false
            if pooled.superview !== tv {
                tv.addSubview(pooled)
            }
            return pooled
        }
        let btn = ExpandedHitButton(type: .system)
        btn.addTarget(self, action: #selector(handleFoldButtonTap(_:)), for: .touchUpInside)
        tv.addSubview(btn)
        return btn
    }

    private func recycleFoldButtons(_ leftover: [Int: ExpandedHitButton], pool: inout [ExpandedHitButton]) {
        for (_, btn) in leftover {
            btn.isHidden = true
            btn.headingDTO = nil
            if pool.count < maxPoolSize {
                pool.append(btn)
            } else {
                btn.removeFromSuperview()
            }
        }
    }

    private func makeGhostContextMenu(
        for ghost: ScratchbufMathGhostDTO,
        pill: GhostPillButton
    ) -> UIMenu {
        let commitAction = UIAction(
            title: "Commit Result",
            image: UIImage(systemName: "checkmark.circle")
        ) { [weak self, weak pill] _ in
            guard let pill else { return }
            self?.callbacks.onCommitGhost(ghost, pill.ghostRevision)
        }
        let copyAction = UIAction(
            title: "Copy Result",
            image: UIImage(systemName: "doc.on.doc")
        ) { [weak self] _ in
            self?.callbacks.onCopyGhostResult(ghost)
        }
        let dismissAction = UIAction(
            title: "Dismiss",
            image: UIImage(systemName: "xmark.circle"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.callbacks.onDismissGhost(ghost)
        }
        return UIMenu(title: ghost.displayBadgeText, children: [commitAction, copyAction, dismissAction])
    }

    @objc private func handleGhostPillTap(_ sender: UIButton) {
        guard let pill = sender as? GhostPillButton,
              let ghost = pill.ghostDTO else { return }
        callbacks.onCommitGhost(ghost, pill.ghostRevision)
    }

    @objc private func handleFoldButtonTap(_ sender: UIButton) {
        guard let btn = sender as? ExpandedHitButton,
              let heading = btn.headingDTO else { return }
        callbacks.onCycleHeadingFold(heading)
    }

    // MARK: - Checkbox Hit-Testing & Clean Viewport Scroll

    /// Expanded hit-test for `- [ ]` / `[x]` / `TODO` / `DONE` tokens (includes leading `-` via `utf16Start - 2`).
    func findCheckbox(
        at pt: CGPoint,
        in tv: ScratchUITextView,
        store: ScratchbufStore,
        projection: VisibleProjection
    ) -> ScratchbufCheckboxDTO? {
        guard let closest = tv.closestPosition(to: pt) else { return nil }
        let rawOffset = projection.visibleToRawOffset(tv.offset(from: tv.beginningOfDocument, to: closest))
        for box in store.analysis.checkboxes where rawOffset >= box.utf16Start - 2 && rawOffset <= box.utf16Start + box.utf16Len + 1 {
            let rawHitStart = max(0, box.utf16Start - 2)
            if let visStart = projection.rawToVisible(rawHitStart, isEndBound: false) ?? projection.rawToVisible(box.utf16Start, isEndBound: false),
               let visEnd = projection.rawToVisible(box.utf16Start + box.utf16Len, isEndBound: true),
               let startPos = tv.position(from: tv.beginningOfDocument, offset: visStart),
               let endPos = tv.position(from: tv.beginningOfDocument, offset: visEnd),
               let range = tv.textRange(from: startPos, to: endPos) {
                let rect = tv.firstRect(for: range)
                let dx = -max(8, (44 - rect.width) / 2)
                let dy = -max(8, (44 - rect.height) / 2)
                if rect.insetBy(dx: dx, dy: dy).contains(pt) {
                    return box
                }
            }
        }
        return nil
    }

    static func scrollToRangeCleanly(_ range: NSRange, in tv: ScratchUITextView, toBottom: Bool, animated: Bool = true) {
        guard tv.bounds.height > 0 else { return }
        tv.scrollRangeToVisible(range)
        if toBottom {
            Task { @MainActor [weak tv] in
                guard let tv, tv.bounds.height > 0 else { return }
                tv.scrollRangeToVisible(range)
                let maxY = tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom
                if maxY > tv.contentOffset.y {
                    tv.setContentOffset(CGPoint(x: 0, y: max(0, maxY)), animated: animated)
                }
            }
        } else {
            let clampedLoc = min(max(0, range.location), tv.textStorage.length)
            if let pos = tv.position(from: tv.beginningOfDocument, offset: clampedLoc) {
                let caretRect = tv.caretRect(for: pos)
                let topChromeThreshold = tv.contentOffset.y + tv.textContainerInset.top + tv.safeAreaInsets.top
                if caretRect.origin.y.isFinite && caretRect.minY < topChromeThreshold {
                    let targetY = max(-tv.adjustedContentInset.top, caretRect.minY - tv.textContainerInset.top - tv.safeAreaInsets.top)
                    tv.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
                }
            }
        }
    }
}

// MARK: - Coordinator Launch Viewport Restoration, Cursor Navigation & Find Deferral

extension ScratchEditorView.Coordinator {
    func mapRawToVisibleCaret(_ rawOffset: Int, fallbackLength: Int, isEndBound: Bool = false) -> Int {
        min(projection.rawToVisible(rawOffset, isEndBound: isEndBound) ?? fallbackLength, fallbackLength)
    }

    func setProgrammaticSelection(_ range: NSRange, in tv: ScratchUITextView) {
        isApplyingProgrammaticUpdate = true
        if tv.selectedRange != range { tv.selectedRange = range }
        isApplyingProgrammaticUpdate = false
        lastSyncedRawCaret = projection.visibleToRawOffset(range.location)
        store.updateLiveCursorAndScroll(location: lastSyncedRawCaret, length: range.length, scrollY: Double(tv.contentOffset.y))
    }

    func clampedVisibleSelection(in tv: ScratchUITextView) -> NSRange {
        let maxLen = tv.textStorage.length
        guard tv.selectedRange.location != NSNotFound else { return NSRange(location: maxLen, length: 0) }
        let loc = min(max(0, tv.selectedRange.location), maxLen)
        return NSRange(location: loc, length: min(max(0, tv.selectedRange.length), maxLen - loc))
    }

    func resolvedInsertionVisibleRange(dropVisibleOffset: Int?, in tv: ScratchUITextView) -> NSRange {
        let maxLen = tv.textStorage.length
        if let dropVisibleOffset { return NSRange(location: min(max(0, dropVisibleOffset), maxLen), length: 0) }
        if (tv.isFirstResponder || tv.selectedTextRange != nil), tv.selectedRange.location != NSNotFound, tv.selectedRange.location <= maxLen {
            return clampedVisibleSelection(in: tv)
        }
        return NSRange(location: maxLen, length: 0)
    }

    func handleFirstValidLayout(in tv: ScratchUITextView) {
        guard !hasCompletedInitialLayoutRestore else { return }
        hasCompletedInitialLayoutRestore = true
        let maxLen = tv.textStorage.length

        if let launchScroll = pendingLaunchScrollRequest {
            pendingLaunchScrollRequest = nil
            didScrollToRequestedCursorOnLaunch = true
            if let rawCaret = launchScroll.rawCaret, scheduleUnfoldIfRawOffsetHidden(rawCaret, shouldScroll: true, in: tv) {
                if launchScroll.focusKeyboard { requestQuickCaptureFocus(in: tv) }
                if pendingFindPresentationOnLaunch { pendingFindPresentationOnLaunch = false; presentDeferredFindNavigator(in: tv) }
                return
            }
            let visLoc = launchScroll.toBottom ? maxLen : mapRawToVisibleCaret(launchScroll.rawCaret ?? maxLen, fallbackLength: maxLen)
            let targetRange = NSRange(location: visLoc, length: 0)
            setProgrammaticSelection(targetRange, in: tv)
            requestInitialAutoFocus(in: tv)
            Task { @MainActor [weak self, weak tv] in
                guard let self, let tv, tv.bounds.height > 0 else { return }
                tv.layoutIfNeeded()
                EditorOverlayManager.scrollToRangeCleanly(targetRange, in: tv, toBottom: launchScroll.toBottom || visLoc >= maxLen, animated: false)
                self.refreshOverlays(in: tv, force: true)
            }
        } else {
            let visLoc = mapRawToVisibleCaret(store.liveCursorUTF16, fallbackLength: maxLen)
            if !didScrollToRequestedCursorOnLaunch {
                setProgrammaticSelection(NSRange(location: visLoc, length: min(store.liveCursorUtf16Length, max(0, maxLen - visLoc))), in: tv)
            }
            requestInitialAutoFocus(in: tv)
            let savedScrollY = CGFloat(store.liveScrollOffsetY)
            if savedScrollY > 0 && !didScrollToRequestedCursorOnLaunch {
                Task { @MainActor [weak self, weak tv] in
                    guard let self, let tv, !self.didScrollToRequestedCursorOnLaunch else { return }
                    let maxY = max(0, tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom)
                    let clampedY = maxY > 0 ? min(savedScrollY, maxY) : savedScrollY
                    if clampedY > 0 { tv.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false) }
                    self.refreshOverlays(in: tv, force: true)
                }
            } else {
                refreshOverlays(in: tv, force: true)
            }
        }
        if pendingFindPresentationOnLaunch { pendingFindPresentationOnLaunch = false; presentDeferredFindNavigator(in: tv) }
    }

    func handleCursorNavigationOnly(in tv: ScratchUITextView, didJumpBottom: Bool, focusKeyboard: Bool, requestedRawCaret: Int?, shouldScroll: Bool) {
        guard didJumpBottom || requestedRawCaret != nil else { return }
        let maxLen = tv.textStorage.length
        if didJumpBottom {
            let endRange = NSRange(location: maxLen, length: 0)
            setProgrammaticSelection(endRange, in: tv)
            didScrollToRequestedCursorOnLaunch = true
            if focusKeyboard { requestQuickCaptureFocus(in: tv) }
            if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: nil, toBottom: true, focusKeyboard: focusKeyboard)
            } else {
                EditorOverlayManager.scrollToRangeCleanly(endRange, in: tv, toBottom: true)
                refreshOverlays(in: tv, force: true)
            }
        } else if let targetRaw = requestedRawCaret {
            if shouldScroll { didScrollToRequestedCursorOnLaunch = true }
            if scheduleUnfoldIfRawOffsetHidden(targetRaw, shouldScroll: shouldScroll, in: tv) { return }
            let visLoc = mapRawToVisibleCaret(targetRaw, fallbackLength: maxLen)
            let target = NSRange(location: visLoc, length: 0)
            setProgrammaticSelection(target, in: tv)
            if shouldScroll {
                if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 {
                    pendingLaunchScrollRequest = PendingLaunchScrollRequest(rawCaret: targetRaw, toBottom: visLoc >= maxLen, focusKeyboard: false)
                } else {
                    EditorOverlayManager.scrollToRangeCleanly(target, in: tv, toBottom: visLoc >= maxLen)
                }
            }
            refreshOverlays(in: tv, force: false)
        }
    }

    func schedulePendingInsertSnippetIfNeeded(_ snippet: (id: Int, text: String)?, in tv: ScratchUITextView) {
        guard let snippet, snippet.id != lastHandledInsertSnippetID else { return }
        lastHandledInsertSnippetID = snippet.id
        Task { @MainActor [weak self, weak tv] in
            guard let self, let tv, !snippet.text.isEmpty else { return }
            self.haptics.subtleTap()
            let rawRange = self.projection.visibleToRawRange(self.resolvedInsertionVisibleRange(dropVisibleOffset: nil, in: tv))
            let targetRawCaret = rawRange.location + (snippet.text as NSString).length
            if self.replaceRawRangeUndoably(rawRange, with: snippet.text, targetRawCaret: targetRawCaret, in: tv) {
                let updatedMax = tv.textStorage.length
                let scrollRange: NSRange
                if self.didRewriteBufferDuringReplace {
                    let liveSel = self.clampedVisibleSelection(in: tv)
                    scrollRange = NSRange(location: liveSel.location, length: 0)
                } else {
                    let visLoc = self.mapRawToVisibleCaret(targetRawCaret, fallbackLength: updatedMax)
                    scrollRange = NSRange(location: visLoc, length: 0)
                }
                EditorOverlayManager.scrollToRangeCleanly(scrollRange, in: tv, toBottom: scrollRange.location >= updatedMax)
            }
            self.store.consumePendingInsertSnippet(id: snippet.id)
        }
    }

    func scheduleUnfoldIfRawOffsetHidden(_ rawOffset: Int, shouldScroll: Bool, in tv: ScratchUITextView) -> Bool {
        let enclosing = projection.enclosingFoldedHeadings(forRawOffset: rawOffset, headings: store.analysis.headings) { store.foldVisibility(for: $0) != .expanded }
        guard !enclosing.isEmpty else { return false }
        Task { @MainActor [weak self, weak tv] in
            guard let self, let tv else { return }
            for heading in enclosing { self.store.setFoldVisibility(.expanded, for: heading, preferences: self.preferences) }
            self.store.requestedCursorLocation = rawOffset
            self.store.shouldScrollToRequestedCursor = shouldScroll
            self.applyAll(to: tv, palette: self.palette, forceTextSync: true, allowExternalUndoRegistration: false)
        }
        return true
    }

    func triggerFindNavigator(in tv: ScratchUITextView) {
        guard !isPrivacyLocked else { return }
        if !hasCompletedInitialLayoutRestore || tv.bounds.height <= 0 { pendingFindPresentationOnLaunch = true; return }
        if tv.window == nil { presentDeferredFindNavigator(in: tv); return }
        tv.isFindInteractionEnabled = true
        if !tv.isFirstResponder { tv.becomeFirstResponder() }
        tv.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func presentDeferredFindNavigator(in tv: ScratchUITextView) {
        Task { @MainActor [weak self, weak tv] in
            guard let self, let tv, !self.isPrivacyLocked, tv.window != nil else { return }
            tv.isFindInteractionEnabled = true
            if !tv.isFirstResponder { tv.becomeFirstResponder() }
            tv.findInteraction?.presentFindNavigator(showingReplace: false)
        }
    }
}
#endif
