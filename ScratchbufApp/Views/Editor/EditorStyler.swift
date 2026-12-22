// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit

/// Thread-safe, lock-guarded `NSDataDetector` pool for off-main-thread link/phone/address detection.
private final class LockedDataDetectors: @unchecked Sendable {
    static let shared = LockedDataDetectors()

    private let lock = NSLock()
    private let phoneAndAddressDetector: NSDataDetector?
    private let plainTextDetector: NSDataDetector?

    private init() {
        self.phoneAndAddressDetector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue
                | NSTextCheckingResult.CheckingType.address.rawValue
        )
        self.plainTextDetector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue
                | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
                | NSTextCheckingResult.CheckingType.address.rawValue
        )
    }

    func matches(in text: String, range: NSRange, isPlainMode: Bool) -> [NSTextCheckingResult] {
        lock.lock()
        defer { lock.unlock() }
        guard let detector = isPlainMode ? plainTextDetector : phoneAndAddressDetector else {
            return []
        }
        return detector.matches(in: text, options: [], range: range)
    }
}

/// Incremental TextKit 2 attributed styling engine with heading font-trait merging,
/// strict URL scheme allowlist security, and 300ms debounced off-main-thread `NSDataDetector`.
@MainActor
public final class EditorStyler {
    nonisolated public static let attachmentURLScheme = "scratchbuf-attachment"
    nonisolated public static let allowedURLSchemes: Set<String> = [
        "http",
        "https",
        "mailto",
        "tel",
        attachmentURLScheme,
    ]

    private struct StyleConfigKey: Equatable {
        let palette: ScratchbufPalette
        let fontChoice: ScratchbufFontChoice
        let fontSize: Double
        let formatMode: ScratchbufFormatMode
        let ghostMathEnabled: Bool
        let dataDetectionEnabled: Bool
        let contentSizeCategory: UIContentSizeCategory
        let foldRevision: Int64
        let projectionIsIdentity: Bool
        let hiddenLineCount: Int
    }

    private struct ResolvedFonts {
        let base: UIFont
        let bold: UIFont
        let italic: UIFont
        let boldItalic: UIFont
        let code: UIFont

        let h1: UIFont
        let h1Bold: UIFont
        let h1Italic: UIFont
        let h1BoldItalic: UIFont
        let h1Code: UIFont

        let h2: UIFont
        let h2Bold: UIFont
        let h2Italic: UIFont
        let h2BoldItalic: UIFont
        let h2Code: UIFont

        let h3: UIFont
        let h3Bold: UIFont
        let h3Italic: UIFont
        let h3BoldItalic: UIFont
        let h3Code: UIFont

        let todo: UIFont
        let priority: UIFont
        let tag: UIFont
        let timestamp: UIFont
        let progress: UIFont

        init(fontChoice: ScratchbufFontChoice, baseSize: CGFloat) {
            let h1Size = baseSize * 1.24
            let h2Size = baseSize * 1.13
            let h3Size = baseSize * 1.05

            self.base = fontChoice.uiFont(size: baseSize)
            self.bold = fontChoice.uiFont(size: baseSize, weight: .bold)
            self.italic = fontChoice.uiFont(size: baseSize, italic: true)
            self.boldItalic = fontChoice.uiFont(size: baseSize, weight: .bold, italic: true)
            self.code = fontChoice.codeUIFont(size: baseSize * 0.94)

            self.h1 = fontChoice.uiFont(size: h1Size, weight: .bold)
            self.h1Bold = fontChoice.uiFont(size: h1Size, weight: .bold)
            self.h1Italic = fontChoice.uiFont(size: h1Size, weight: .bold, italic: true)
            self.h1BoldItalic = fontChoice.uiFont(size: h1Size, weight: .bold, italic: true)
            self.h1Code = fontChoice.codeUIFont(size: h1Size * 0.94, weight: .bold)

            self.h2 = fontChoice.uiFont(size: h2Size, weight: .semibold)
            self.h2Bold = fontChoice.uiFont(size: h2Size, weight: .bold)
            self.h2Italic = fontChoice.uiFont(size: h2Size, weight: .semibold, italic: true)
            self.h2BoldItalic = fontChoice.uiFont(size: h2Size, weight: .bold, italic: true)
            self.h2Code = fontChoice.codeUIFont(size: h2Size * 0.94, weight: .semibold)

            self.h3 = fontChoice.uiFont(size: h3Size, weight: .semibold)
            self.h3Bold = fontChoice.uiFont(size: h3Size, weight: .bold)
            self.h3Italic = fontChoice.uiFont(size: h3Size, weight: .semibold, italic: true)
            self.h3BoldItalic = fontChoice.uiFont(size: h3Size, weight: .bold, italic: true)
            self.h3Code = fontChoice.codeUIFont(size: h3Size * 0.94, weight: .semibold)

            self.todo = fontChoice.uiFont(size: baseSize * 0.92, weight: .bold)
            self.priority = fontChoice.uiFont(size: baseSize * 0.95, weight: .bold)
            self.tag = fontChoice.codeUIFont(size: baseSize * 0.88)
            self.timestamp = fontChoice.codeUIFont(size: baseSize * 0.92)
            self.progress = fontChoice.codeUIFont(size: baseSize * 0.90)
        }
    }

    private enum FontMergeKind {
        case bold
        case italic
        case inlineCode
    }

    private struct DetectedLinkItem: Sendable {
        let range: NSRange
        let url: URL
    }

    private struct DetectorCacheKey: Equatable, Sendable {
        let revision: Int64
        let foldRevision: Int64
        let formatMode: ScratchbufFormatMode
        let ghostMathEnabled: Bool
        let projectionIsIdentity: Bool
        let hiddenLines: Set<Int>
    }

    private struct DetectorCache {
        let key: DetectorCacheKey
        let scannedRange: NSRange
        let items: [DetectedLinkItem]
    }

    private struct FontCacheKey: Equatable {
        let fontChoice: ScratchbufFontChoice
        let fontSize: Double
        let contentSizeCategory: UIContentSizeCategory
    }

    private struct TypingAttrsCacheKey: Equatable {
        let fontKey: FontCacheKey
        let palette: ScratchbufPalette
    }

    private static let chunkUTF16Size = 4_096
    private static let fullPassThreshold = 16_384
    private static let maxIncrementalWindow = 24_576
    private static let maxDetectorWindow = 16_384

    private var lastConfigKey: StyleConfigKey?
    private var cachedFontKey: FontCacheKey?
    private var cachedFonts: ResolvedFonts?
    private var cachedTypingAttrsKey: TypingAttrsCacheKey?
    private var cachedTypingAttrs: [NSAttributedString.Key: Any]?
    private var styledChunks = Set<Int>()
    private var currentBufferRevision: Int64 = -1
    private var currentDetectorKey: DetectorCacheKey?
    private var detectorCache: DetectorCache?
    private var detectorTask: Task<Void, Never>?

    public init() {}

    public func cancelPendingWork() {
        detectorTask?.cancel()
        detectorTask = nil
    }

    public func invalidateStyleCache() {
        lastConfigKey = nil
        cachedFontKey = nil
        cachedFonts = nil
        cachedTypingAttrsKey = nil
        cachedTypingAttrs = nil
        styledChunks.removeAll()
        currentDetectorKey = nil
        detectorCache = nil
    }

    private func resolvedFonts(
        fontChoice: ScratchbufFontChoice,
        fontSize: Double,
        contentSizeCategory: UIContentSizeCategory
    ) -> ResolvedFonts {
        let key = FontCacheKey(
            fontChoice: fontChoice,
            fontSize: fontSize,
            contentSizeCategory: contentSizeCategory
        )
        if key == cachedFontKey, let fonts = cachedFonts {
            return fonts
        }
        let fonts = ResolvedFonts(fontChoice: fontChoice, baseSize: CGFloat(fontSize))
        cachedFontKey = key
        cachedFonts = fonts
        cachedTypingAttrsKey = nil
        cachedTypingAttrs = nil
        return fonts
    }

    private func resolvedTypingAttributes(
        fontChoice: ScratchbufFontChoice,
        fontSize: Double,
        contentSizeCategory: UIContentSizeCategory,
        palette: ScratchbufPalette
    ) -> (fonts: ResolvedFonts, typingAttrs: [NSAttributedString.Key: Any]) {
        let fontKey = FontCacheKey(
            fontChoice: fontChoice,
            fontSize: fontSize,
            contentSizeCategory: contentSizeCategory
        )
        let fonts = resolvedFonts(
            fontChoice: fontChoice,
            fontSize: fontSize,
            contentSizeCategory: contentSizeCategory
        )
        let attrsKey = TypingAttrsCacheKey(fontKey: fontKey, palette: palette)
        if attrsKey == cachedTypingAttrsKey, let attrs = cachedTypingAttrs {
            return (fonts, attrs)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = ScratchbufPalette.lineSpacingPoints(forFontSize: CGFloat(fontSize))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: fonts.base,
            .foregroundColor: palette.uiFgPrimary,
            .paragraphStyle: paragraph,
        ]
        cachedTypingAttrsKey = attrsKey
        cachedTypingAttrs = attrs
        return (fonts, attrs)
    }

    public func cachedBaseFont(
        fontChoice: ScratchbufFontChoice,
        fontSize: Double,
        contentSizeCategory: UIContentSizeCategory
    ) -> UIFont {
        resolvedFonts(
            fontChoice: fontChoice,
            fontSize: fontSize,
            contentSizeCategory: contentSizeCategory
        ).base
    }

    // MARK: - Strict Security URL Validation & Attachment Link Helpers

    nonisolated public static func extractValidatedAttachmentFilename(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var candidate = trimmed
        if candidate.hasPrefix("file:") {
            candidate = String(candidate.dropFirst(5))
        }
        if candidate.hasPrefix("./") {
            candidate = String(candidate.dropFirst(2))
        }
        guard candidate.hasPrefix("attachments/") else { return nil }
        let filename = String(candidate.dropFirst("attachments/".count))
        guard ScratchbufDocumentIO.isValidAttachmentFilename(filename) else { return nil }
        return filename
    }

    nonisolated public static func attachmentFilename(from url: URL) -> String? {
        guard url.scheme?.lowercased() == attachmentURLScheme else { return nil }
        let filename = url.lastPathComponent
        guard ScratchbufDocumentIO.isValidAttachmentFilename(filename) else { return nil }
        return filename
    }

    /// Normalizes a link target while enforcing a strict URL scheme allowlist
    /// (`http`, `https`, `mailto`, `tel`, `scratchbuf-attachment`).
    /// Rejects `javascript:`, `data:`, `shortcuts://`, `scratchbuf://`, `file:`, etc.
    nonisolated public static func normalizedURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let filename = extractValidatedAttachmentFilename(from: trimmed) {
            return URL(string: "\(attachmentURLScheme):///attachments/\(filename)")
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("file:") {
            return nil
        }

        if let direct = URL(string: trimmed), let scheme = direct.scheme?.lowercased() {
            return validatedAllowlistedURL(direct, scheme: scheme)
        }

        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let encodedURL = URL(string: encoded),
           let scheme = encodedURL.scheme?.lowercased() {
            return validatedAllowlistedURL(encodedURL, scheme: scheme)
        }

        if lower.hasPrefix("www.") {
            let candidate = "https://\(trimmed)"
            if let url = URL(string: candidate) {
                return validatedAllowlistedURL(url, scheme: "https")
            }
            if let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
               let url = URL(string: encoded) {
                return validatedAllowlistedURL(url, scheme: "https")
            }
        }

        return nil
    }

    nonisolated private static func validatedAllowlistedURL(_ url: URL, scheme: String) -> URL? {
        guard allowedURLSchemes.contains(scheme) else { return nil }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return nil }
        }
        return url
    }

    // MARK: - Binary-Search Sorted Range Helpers

    nonisolated public static func sortAndMergeRanges(_ ranges: [NSRange]) -> [NSRange] {
        guard ranges.count > 1 else { return ranges }
        let sorted = ranges.sorted { a, b in
            if a.location != b.location { return a.location < b.location }
            return a.length < b.length
        }
        var merged: [NSRange] = []
        merged.reserveCapacity(sorted.count)
        for r in sorted where r.length > 0 {
            if let last = merged.last, r.location <= last.location + last.length {
                let newEnd = max(last.location + last.length, r.location + r.length)
                merged[merged.count - 1] = NSRange(location: last.location, length: newEnd - last.location)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    nonisolated public static func intersectsSortedRanges(_ target: NSRange, in sortedRanges: [NSRange]) -> Bool {
        guard target.length > 0, !sortedRanges.isEmpty else { return false }
        let targetEnd = target.location + target.length
        var lo = 0
        var hi = sortedRanges.count - 1
        var idx = sortedRanges.count
        while lo <= hi {
            let mid = lo + ((hi - lo) >> 1)
            if sortedRanges[mid].location + sortedRanges[mid].length > target.location {
                idx = mid
                hi = mid - 1
            } else {
                lo = mid + 1
            }
        }
        guard idx < sortedRanges.count else { return false }
        return sortedRanges[idx].location < targetEnd
    }

    // MARK: - Phone-Number Math-Line Guard (Unit-Testable)

    nonisolated public static func looksLikeISODate(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        let bytes = Array(trimmed.utf8)
        guard bytes.count == 10 else { return false }
        let isDigit: (UInt8) -> Bool = { $0 >= 48 && $0 <= 57 }
        return isDigit(bytes[0]) && isDigit(bytes[1]) && isDigit(bytes[2]) && isDigit(bytes[3])
            && bytes[4] == 45
            && isDigit(bytes[5]) && isDigit(bytes[6])
            && bytes[7] == 45
            && isDigit(bytes[8]) && isDigit(bytes[9])
    }

    /// Suppresses phone-number detection on real math lines (`555-123-4567=`, `555-123-4567= -4135`)
    /// while preserving labeled phone numbers such as `Support = 555-123-4567`.
    nonisolated public static func shouldSuppressPhoneMatch(
        lineText: String,
        matchRangeInLine: NSRange,
        hasActiveMathGhostOnLine: Bool
    ) -> Bool {
        if hasActiveMathGhostOnLine { return true }
        let trimmedLine = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLine.hasSuffix("=") { return true }

        let lineNS = lineText as NSString
        let afterLoc = matchRangeInLine.location + matchRangeInLine.length
        if afterLoc >= 0 && afterLoc <= lineNS.length {
            let suffix = lineNS.substring(from: afterLoc).trimmingCharacters(in: .whitespaces)
            if let first = suffix.first, first == "=" || first == "+" || first == "*" || first == "/" || first == "^" {
                return true
            }
        }

        if matchRangeInLine.location > 0 && matchRangeInLine.location <= lineNS.length {
            let prefix = lineNS.substring(to: matchRangeInLine.location)
            if let eqRange = prefix.range(of: "=", options: .backwards) {
                let betweenEqAndMatch = prefix[eqRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if betweenEqAndMatch.contains(where: { $0 == "+" || $0 == "*" || $0 == "/" || $0 == "^" || $0 == "(" }) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Viewport UTF-16 Range Helper

    public static func visibleUTF16Range(in tv: ScratchUITextView, padding: Int = 256) -> NSRange {
        let totalLen = tv.textStorage.length
        guard totalLen > 0, tv.bounds.width > 0, tv.bounds.height > 0 else {
            return NSRange(location: 0, length: 0)
        }
        if let tlm = tv.textLayoutManager,
           let contentManager = tlm.textContentManager,
           let vpRange = tlm.textViewportLayoutController.viewportRange {
            let docStart = contentManager.documentRange.location
            let startOff = contentManager.offset(from: docStart, to: vpRange.location)
            let endOff = contentManager.offset(from: docStart, to: vpRange.endLocation)
            if startOff >= 0 && endOff >= startOff {
                let s = max(0, startOff - padding)
                let e = min(totalLen, endOff + padding)
                return NSRange(location: s, length: max(0, e - s))
            }
        }
        let topPt = CGPoint(x: tv.textContainerInset.left, y: max(0, tv.bounds.minY - 120))
        let botPt = CGPoint(
            x: max(tv.textContainerInset.left, tv.bounds.maxX - tv.textContainerInset.right),
            y: tv.bounds.maxY + 120
        )
        let startPos = tv.closestPosition(to: topPt) ?? tv.beginningOfDocument
        let endPos = tv.closestPosition(to: botPt) ?? tv.endOfDocument
        let s = max(0, tv.offset(from: tv.beginningOfDocument, to: startPos))
        let e = min(totalLen, max(s, tv.offset(from: tv.beginningOfDocument, to: endPos)))
        return NSRange(location: s, length: e - s)
    }

    // MARK: - Incremental & Full Attributed Styling Pass

    public func applyStyling(
        to tv: ScratchUITextView,
        analysis: ScratchbufAnalysisDTO,
        projection: VisibleProjection,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        bufferRevision: Int64,
        foldRevision: Int64 = 0,
        dirtyVisibleRange: NSRange? = nil,
        forceFullPass: Bool = false
    ) {
        let detectorKey = DetectorCacheKey(
            revision: bufferRevision,
            foldRevision: foldRevision,
            formatMode: preferences.formatMode,
            ghostMathEnabled: preferences.ghostMathEnabled,
            projectionIsIdentity: projection.isIdentity,
            hiddenLines: projection.hiddenLines
        )
        currentBufferRevision = bufferRevision
        currentDetectorKey = detectorKey
        if detectorCache?.key != detectorKey {
            detectorCache = nil
        }
        let storage = tv.textStorage
        let totalLen = storage.length
        let contentSizeCategory = tv.traitCollection.preferredContentSizeCategory
        let (fonts, typingAttrs) = resolvedTypingAttributes(
            fontChoice: preferences.fontChoice,
            fontSize: preferences.fontSize,
            contentSizeCategory: contentSizeCategory,
            palette: palette
        )
        tv.typingAttributes = typingAttrs

        guard totalLen > 0 else {
            styledChunks.removeAll()
            detectorCache = nil
            cancelPendingWork()
            return
        }

        if !preferences.dataDetectionEnabled {
            cancelPendingWork()
            detectorCache = nil
        }

        let configKey = StyleConfigKey(
            palette: palette,
            fontChoice: preferences.fontChoice,
            fontSize: preferences.fontSize,
            formatMode: preferences.formatMode,
            ghostMathEnabled: preferences.ghostMathEnabled,
            dataDetectionEnabled: preferences.dataDetectionEnabled,
            contentSizeCategory: contentSizeCategory,
            foldRevision: foldRevision,
            projectionIsIdentity: projection.isIdentity,
            hiddenLineCount: projection.hiddenLines.count
        )

        let configChanged = (configKey != lastConfigKey)
        lastConfigKey = configKey

        if configChanged || forceFullPass || totalLen <= Self.fullPassThreshold || dirtyVisibleRange == nil {
            styledChunks.removeAll()
            let fullRange = NSRange(location: 0, length: totalLen)
            let spanTargetRange: NSRange
            if totalLen <= Self.fullPassThreshold * 2 {
                spanTargetRange = fullRange
            } else {
                let vp = Self.visibleUTF16Range(in: tv, padding: 4_096)
                spanTargetRange = vp.length > 0 ? vp : NSRange(location: 0, length: min(totalLen, 16_384))
            }

            storage.beginEditing()
            storage.setAttributes(typingAttrs, range: fullRange)
            applySpans(
                in: spanTargetRange,
                to: storage,
                analysis: analysis,
                projection: projection,
                palette: palette,
                fonts: fonts
            )
            if preferences.dataDetectionEnabled {
                reapplyCachedDetectorLinksIfValid(to: storage, in: spanTargetRange, key: detectorKey, palette: palette)
            }
            storage.endEditing()

            markChunksStyled(for: spanTargetRange, totalLen: totalLen)
        } else {
            // Incremental keystroke styling: ONLY reset & restyle dirty line/viewport window!
            let storageNS = storage.string as NSString
            let clampedDirty = clampRange(dirtyVisibleRange!, limit: totalLen)
            let startLine = EditorTextTransforms.strictLFLineRange(in: storageNS, at: clampedDirty.location)
            let endAnchor = clampedDirty.length > 0 ? max(clampedDirty.location, clampedDirty.location + clampedDirty.length - 1) : clampedDirty.location
            let endLine = EditorTextTransforms.strictLFLineRange(in: storageNS, at: endAnchor)
            let dirtyLines = NSRange(
                location: startLine.location,
                length: max(0, (endLine.location + endLine.length) - startLine.location)
            )

            let vp = Self.visibleUTF16Range(in: tv, padding: 1_024)
            var targetRange = vp.length > 0 ? NSUnionRange(dirtyLines, vp) : dirtyLines
            targetRange = clampRange(targetRange, limit: totalLen)
            if targetRange.length > Self.maxIncrementalWindow {
                let centeredStart = max(0, clampedDirty.location - Self.maxIncrementalWindow / 2)
                let boundedLen = min(Self.maxIncrementalWindow, totalLen - centeredStart)
                targetRange = NSRange(location: centeredStart, length: boundedLen)
            }

            storage.beginEditing()
            storage.setAttributes(typingAttrs, range: targetRange)
            applySpans(
                in: targetRange,
                to: storage,
                analysis: analysis,
                projection: projection,
                palette: palette,
                fonts: fonts
            )
            if preferences.dataDetectionEnabled {
                reapplyCachedDetectorLinksIfValid(to: storage, in: targetRange, key: detectorKey, palette: palette)
            }
            storage.endEditing()

            // Invalidate off-screen chunks from the edited line onward so scrolling refreshes any shifted/fenced content.
            let dirtyStartChunk = dirtyLines.location / Self.chunkUTF16Size
            styledChunks = styledChunks.filter { $0 < dirtyStartChunk }
            markChunksStyled(for: targetRange, totalLen: totalLen)
        }
    }

    /// Lazily styles unstyled chunks revealed during scrolling of large (>16 KB) documents.
    public func ensureStyledForViewport(
        in tv: ScratchUITextView,
        analysis: ScratchbufAnalysisDTO,
        projection: VisibleProjection,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        bufferRevision: Int64,
        foldRevision: Int64 = 0
    ) {
        let storage = tv.textStorage
        let totalLen = storage.length
        guard totalLen > Self.fullPassThreshold, tv.markedTextRange == nil else { return }

        let vp = Self.visibleUTF16Range(in: tv, padding: 1_024)
        guard vp.length > 0 else { return }
        let startChunk = vp.location / Self.chunkUTF16Size
        let endChunk = max(startChunk, (vp.location + vp.length - 1) / Self.chunkUTF16Size)

        var needsStyling = false
        for chunk in startChunk...endChunk where !styledChunks.contains(chunk) {
            needsStyling = true
            break
        }
        guard needsStyling else { return }

        let (fonts, typingAttrs) = resolvedTypingAttributes(
            fontChoice: preferences.fontChoice,
            fontSize: preferences.fontSize,
            contentSizeCategory: tv.traitCollection.preferredContentSizeCategory,
            palette: palette
        )

        let chunkStartOffset = startChunk * Self.chunkUTF16Size
        let chunkEndOffset = min(totalLen, (endChunk + 1) * Self.chunkUTF16Size)
        let targetRange = NSRange(location: chunkStartOffset, length: max(0, chunkEndOffset - chunkStartOffset))
        guard targetRange.length > 0 else { return }

        storage.beginEditing()
        storage.setAttributes(typingAttrs, range: targetRange)
        applySpans(
            in: targetRange,
            to: storage,
            analysis: analysis,
            projection: projection,
            palette: palette,
            fonts: fonts
        )
        if preferences.dataDetectionEnabled {
            let detectorKey = DetectorCacheKey(
                revision: bufferRevision,
                foldRevision: foldRevision,
                formatMode: preferences.formatMode,
                ghostMathEnabled: preferences.ghostMathEnabled,
                projectionIsIdentity: projection.isIdentity,
                hiddenLines: projection.hiddenLines
            )
            reapplyCachedDetectorLinksIfValid(to: storage, in: targetRange, key: detectorKey, palette: palette)
        }
        storage.endEditing()

        markChunksStyled(for: targetRange, totalLen: totalLen)
    }

    // MARK: - Bounded Span Indexing & Protected Range Computation

    private nonisolated static func lowerBoundSpanIndex(
        in spans: [ScratchbufHighlightSpanDTO],
        forVisibleTargetStart targetStart: Int,
        textNS: NSString,
        projection: VisibleProjection
    ) -> Int {
        guard targetStart > 0, !spans.isEmpty else { return 0 }
        let clampedStart = min(targetStart, textNS.length)
        let lineFloorVisStart: Int
        if clampedStart > 0 && textNS.character(at: clampedStart - 1) == 0x000A {
            lineFloorVisStart = clampedStart
        } else {
            lineFloorVisStart = EditorTextTransforms.strictLFLineRange(in: textNS, at: clampedStart).location
        }
        let rawFloorStart = projection.visibleToRawOffset(lineFloorVisStart, isEndBound: false)
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = lo + ((hi - lo) >> 1)
            if spans[mid].utf16Start < rawFloorStart {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private nonisolated static func isProtectedLinkSpan(_ kind: ScratchbufSpanKind) -> Bool {
        switch kind {
        case .mdCodeInline, .orgCode, .mdCodeBlock, .orgBlock,
             .mdLink, .orgLink, .mdDimSyntax, .orgDimSyntax, .orgTimestamp:
            return true
        default:
            return false
        }
    }

    private nonisolated static func protectedRanges(
        in scanRange: NSRange,
        spans: [ScratchbufHighlightSpanDTO],
        projection: VisibleProjection,
        textNS: NSString
    ) -> [NSRange] {
        guard scanRange.length > 0, !spans.isEmpty else { return [] }
        let targetStart = scanRange.location
        let targetEnd = scanRange.location + scanRange.length
        let totalLen = textNS.length
        let startIdx = lowerBoundSpanIndex(
            in: spans,
            forVisibleTargetStart: targetStart,
            textNS: textNS,
            projection: projection
        )
        let rawTargetEnd = projection.visibleToRawOffset(targetEnd, isEndBound: true)

        var protected: [NSRange] = []
        for idx in startIdx..<spans.count {
            let span = spans[idx]
            if span.utf16Start >= rawTargetEnd { break }
            guard isProtectedLinkSpan(span.kind) else { continue }
            guard let visStart = projection.rawToVisible(span.utf16Start, isEndBound: false),
                  let visEnd = projection.rawToVisible(span.utf16Start + span.utf16Len, isEndBound: true) else {
                continue
            }
            if visStart >= targetEnd { break }
            if visEnd <= targetStart { continue }
            let clippedStart = max(visStart, targetStart)
            let clippedEnd = min(visEnd, targetEnd, totalLen)
            let clippedLen = clippedEnd - clippedStart
            if clippedStart >= 0 && clippedLen > 0 {
                protected.append(NSRange(location: clippedStart, length: clippedLen))
            }
        }
        return sortAndMergeRanges(protected)
    }

    // MARK: - Span Application & Heading Font-Trait Merging

    private func applySpans(
        in targetRange: NSRange,
        to storage: NSTextStorage,
        analysis: ScratchbufAnalysisDTO,
        projection: VisibleProjection,
        palette: ScratchbufPalette,
        fonts: ResolvedFonts
    ) {
        let spans = analysis.spans
        guard targetRange.length > 0, !spans.isEmpty else { return }

        let storageNS = storage.string as NSString
        let storageLen = storage.length
        let targetStart = targetRange.location
        let targetEnd = targetRange.location + targetRange.length
        let ruleColor = palette.isHighContrast ? palette.uiFgSyntaxDim : palette.uiAccent.withAlphaComponent(0.55)
        let timestampColor = palette.isHighContrast ? palette.uiAccent : palette.uiAccent.withAlphaComponent(0.88)

        let startIdx = Self.lowerBoundSpanIndex(
            in: spans,
            forVisibleTargetStart: targetStart,
            textNS: storageNS,
            projection: projection
        )
        let rawTargetEnd = projection.visibleToRawOffset(targetEnd, isEndBound: true)

        for idx in startIdx..<spans.count {
            let span = spans[idx]
            if span.utf16Start >= rawTargetEnd { break }
            guard let visStart = projection.rawToVisible(span.utf16Start, isEndBound: false),
                  let visEnd = projection.rawToVisible(span.utf16Start + span.utf16Len, isEndBound: true) else {
                continue
            }
            if visStart >= targetEnd { break }
            if visEnd <= targetStart { continue }
            let clippedStart = max(visStart, targetStart)
            let clippedEnd = min(visEnd, targetEnd, storageLen)
            let clippedLen = clippedEnd - clippedStart
            guard clippedStart >= 0, clippedLen > 0 else { continue }
            let r = NSRange(location: clippedStart, length: clippedLen)

            switch span.kind {
            case .mdHeading1, .orgHeading1:
                storage.addAttributes([
                    .font: fonts.h1,
                    .foregroundColor: palette.uiAccent,
                ], range: r)
            case .mdHeading2, .orgHeading2:
                storage.addAttributes([
                    .font: fonts.h2,
                    .foregroundColor: palette.uiAccent,
                ], range: r)
            case .mdHeading3, .orgHeading3:
                storage.addAttributes([
                    .font: fonts.h3,
                    .foregroundColor: palette.uiFgPrimary,
                ], range: r)
            case .mdBold, .orgBold:
                applyMergedFontTrait(.bold, to: storage, range: r, fonts: fonts)
            case .mdItalic, .orgItalic:
                applyMergedFontTrait(.italic, to: storage, range: r, fonts: fonts)
            case .mdStrike, .orgStrike:
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: palette.uiFgSecondary,
                ], range: r)
            case .mdCodeInline, .orgCode:
                applyMergedFontTrait(.inlineCode, to: storage, range: r, fonts: fonts)
                storage.addAttributes([
                    .foregroundColor: palette.uiCodeInk,
                    .backgroundColor: palette.uiBgCodePill,
                ], range: r)
            case .mdCodeBlock, .orgBlock:
                storage.addAttributes([
                    .font: fonts.code,
                    .foregroundColor: palette.uiCodeInk,
                    .backgroundColor: palette.uiBgCodePill,
                ], range: r)
            case .mdQuote:
                storage.addAttribute(.foregroundColor, value: palette.uiFgSecondary, range: r)
            case .mdLink, .orgLink:
                let rawTarget = span.targetURL ?? storageNS.substring(with: r)
                var linkAttrs: [NSAttributedString.Key: Any] = [
                    .foregroundColor: palette.uiLink,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ]
                if let url = Self.normalizedURL(from: rawTarget) {
                    linkAttrs[.link] = url
                }
                storage.addAttributes(linkAttrs, range: r)
            case .mdRule:
                storage.addAttribute(.foregroundColor, value: ruleColor, range: r)
            case .mdBullet:
                storage.addAttribute(.foregroundColor, value: palette.uiFgSyntaxDim, range: r)
            case .mdCheckboxOpen:
                storage.addAttributes([
                    .font: fonts.bold,
                    .foregroundColor: palette.uiAccent,
                ], range: r)
            case .mdCheckboxDone:
                storage.addAttributes([
                    .font: fonts.bold,
                    .foregroundColor: palette.uiCheckboxDone,
                ], range: r)
            case .mdDimSyntax, .orgDimSyntax:
                storage.addAttribute(.foregroundColor, value: palette.uiFgSyntaxDim, range: r)
            case .orgTodo:
                storage.addAttributes([
                    .font: fonts.todo,
                    .foregroundColor: palette.uiOrgTodoFG,
                    .backgroundColor: palette.uiOrgTodoBG,
                ], range: r)
            case .orgDone:
                storage.addAttributes([
                    .font: fonts.todo,
                    .foregroundColor: palette.uiOrgDoneFG,
                    .backgroundColor: palette.uiOrgDoneBG,
                ], range: r)
            case .orgPriority:
                storage.addAttributes([
                    .font: fonts.priority,
                    .foregroundColor: palette.uiAccent,
                ], range: r)
            case .orgTag:
                storage.addAttributes([
                    .font: fonts.tag,
                    .foregroundColor: palette.uiFgSecondary,
                ], range: r)
            case .orgTimestamp:
                storage.addAttributes([
                    .font: fonts.timestamp,
                    .foregroundColor: timestampColor,
                ], range: r)
            case .orgProgress:
                storage.addAttributes([
                    .font: fonts.progress,
                    .foregroundColor: palette.uiCheckboxDone,
                ], range: r)
            case .mathAssignment:
                storage.addAttribute(.foregroundColor, value: palette.uiGhostFG, range: r)
            case .unknown:
                break
            }
        }
    }

    /// Merges bold/italic/inlineCode traits onto existing heading or body fonts without shrinking heading point sizes.
    private func applyMergedFontTrait(
        _ trait: FontMergeKind,
        to storage: NSTextStorage,
        range: NSRange,
        fonts: ResolvedFonts
    ) {
        storage.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
            guard let existing = value as? UIFont else {
                let fallback: UIFont = switch trait {
                case .bold: fonts.bold
                case .italic: fonts.italic
                case .inlineCode: fonts.code
                }
                storage.addAttribute(.font, value: fallback, range: subrange)
                return
            }

            let traits = existing.fontDescriptor.symbolicTraits
            let isAlreadyBold = traits.contains(.traitBold)
            let isAlreadyItalic = traits.contains(.traitItalic)
            let pt = existing.pointSize

            let resolved: UIFont
            if abs(pt - fonts.h1.pointSize) < 0.35 {
                switch trait {
                case .bold: resolved = isAlreadyItalic ? fonts.h1BoldItalic : fonts.h1Bold
                case .italic: resolved = fonts.h1Italic
                case .inlineCode: resolved = fonts.h1Code
                }
            } else if abs(pt - fonts.h2.pointSize) < 0.35 {
                switch trait {
                case .bold: resolved = isAlreadyItalic ? fonts.h2BoldItalic : fonts.h2Bold
                case .italic: resolved = isAlreadyBold ? fonts.h2BoldItalic : fonts.h2Italic
                case .inlineCode: resolved = fonts.h2Code
                }
            } else if abs(pt - fonts.h3.pointSize) < 0.35 {
                switch trait {
                case .bold: resolved = isAlreadyItalic ? fonts.h3BoldItalic : fonts.h3Bold
                case .italic: resolved = isAlreadyBold ? fonts.h3BoldItalic : fonts.h3Italic
                case .inlineCode: resolved = fonts.h3Code
                }
            } else {
                switch trait {
                case .bold: resolved = isAlreadyItalic ? fonts.boldItalic : fonts.bold
                case .italic: resolved = isAlreadyBold ? fonts.boldItalic : fonts.italic
                case .inlineCode: resolved = fonts.code
                }
            }
            storage.addAttribute(.font, value: resolved, range: subrange)
        }
    }

    // MARK: - Async Debounced NSDataDetector (Off-Main-Thread, 300ms Debounce)

    public func scheduleDataDetector(
        in tv: ScratchUITextView,
        analysis: ScratchbufAnalysisDTO,
        projection: VisibleProjection,
        preferences: ScratchbufPreferences,
        palette: ScratchbufPalette,
        bufferRevision: Int64,
        foldRevision: Int64 = 0,
        delayMs: Int = 300
    ) {
        detectorTask?.cancel()
        detectorTask = nil
        let detectorKey = DetectorCacheKey(
            revision: bufferRevision,
            foldRevision: foldRevision,
            formatMode: preferences.formatMode,
            ghostMathEnabled: preferences.ghostMathEnabled,
            projectionIsIdentity: projection.isIdentity,
            hiddenLines: projection.hiddenLines
        )
        currentBufferRevision = bufferRevision
        currentDetectorKey = detectorKey
        guard preferences.dataDetectionEnabled, tv.textStorage.length > 0 else {
            detectorCache = nil
            return
        }
        if detectorCache?.key != detectorKey {
            detectorCache = nil
        }

        let isPlainMode = !preferences.markdownEnabled && !preferences.orgModeEnabled
        let linkColor = palette.uiLink
        let capturedGhosts = analysis.ghosts
        let capturedSpans = analysis.spans
        let lookupProjection = VisibleProjection(
            visibleText: "",
            segments: projection.isIdentity ? [] : projection.segments,
            hiddenLines: [],
            isIdentity: projection.isIdentity,
            hasTrailingHiddenLines: projection.hasTrailingHiddenLines,
            lastVisibleNewlineLength: projection.lastVisibleNewlineLength
        )

        detectorTask = Task { @MainActor [weak self, weak tv, weak preferences] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled,
                  let currentSelf = self,
                  let currentTV = tv,
                  preferences?.dataDetectionEnabled == true,
                  currentTV.markedTextRange == nil else {
                return
            }
            guard currentSelf.currentBufferRevision == bufferRevision,
                  currentSelf.currentDetectorKey == detectorKey else { return }

            let totalLen = currentTV.textStorage.length
            guard totalLen > 0 else { return }

            let scanRange = currentSelf.detectorWindowRange(in: currentTV, storageLength: totalLen)
            guard scanRange.length > 0 else { return }

            if let cached = currentSelf.detectorCache,
               cached.key == detectorKey,
               cached.scannedRange.location <= scanRange.location,
               cached.scannedRange.location + cached.scannedRange.length >= scanRange.location + scanRange.length {
                return
            }

            let snapshotText = currentTV.textStorage.string

            let detectedItems: [DetectedLinkItem] = await Task.detached(priority: .utility) {
                Self.detectLinksOffMainThread(
                    text: snapshotText,
                    scanRange: scanRange,
                    isPlainMode: isPlainMode,
                    spans: capturedSpans,
                    ghosts: capturedGhosts,
                    projection: lookupProjection
                )
            }.value

            guard !Task.isCancelled,
                  let self,
                  let tv,
                  preferences?.dataDetectionEnabled == true,
                  tv.markedTextRange == nil,
                  self.currentBufferRevision == bufferRevision,
                  self.currentDetectorKey == detectorKey,
                  tv.textStorage.length == totalLen else {
                return
            }

            self.detectorCache = DetectorCache(
                key: detectorKey,
                scannedRange: scanRange,
                items: detectedItems
            )

            guard !detectedItems.isEmpty else { return }
            let storage = tv.textStorage
            storage.beginEditing()
            for item in detectedItems {
                guard item.range.location >= 0,
                      item.range.location + item.range.length <= storage.length else { continue }
                if storage.attribute(.link, at: item.range.location, effectiveRange: nil) != nil { continue }
                storage.addAttributes([
                    .link: item.url,
                    .foregroundColor: linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ], range: item.range)
            }
            storage.endEditing()
        }
    }

    private nonisolated static func detectLinksOffMainThread(
        text: String,
        scanRange: NSRange,
        isPlainMode: Bool,
        spans: [ScratchbufHighlightSpanDTO],
        ghosts: [ScratchbufMathGhostDTO],
        projection: VisibleProjection
    ) -> [DetectedLinkItem] {
        let matches = LockedDataDetectors.shared.matches(in: text, range: scanRange, isPlainMode: isPlainMode)
        guard !matches.isEmpty else { return [] }

        let ns = text as NSString
        let totalLen = ns.length
        let sortedProtectedRanges = protectedRanges(
            in: scanRange,
            spans: spans,
            projection: projection,
            textNS: ns
        )
        var ghostVisibleLines: Set<Int>?
        var results: [DetectedLinkItem] = []
        results.reserveCapacity(matches.count)

        for match in matches {
            let r = match.range
            guard r.length > 0, r.location + r.length <= totalLen else { continue }
            if Self.intersectsSortedRanges(r, in: sortedProtectedRanges) { continue }

            var resolvedURL: URL?
            switch match.resultType {
            case .link:
                if let rawURL = match.url?.absoluteString {
                    resolvedURL = Self.normalizedURL(from: rawURL)
                }
            case .phoneNumber:
                let matchedText = ns.substring(with: r)
                if Self.looksLikeISODate(matchedText) { continue }
                let lineRange = EditorTextTransforms.strictLFLineRange(in: ns, at: r.location)
                let contentRange = EditorTextTransforms.strictLFLineContentRange(in: ns, lineRange: lineRange)
                let lineStr = ns.substring(with: contentRange)
                let relRange = NSRange(location: r.location - contentRange.location, length: r.length)
                let resolvedGhostLines: Set<Int>
                if let existing = ghostVisibleLines {
                    resolvedGhostLines = existing
                } else {
                    var built = Set<Int>()
                    if !ghosts.isEmpty {
                        built.reserveCapacity(ghosts.count)
                        for ghost in ghosts {
                            if let visLine = projection.rawLineToVisibleLine(ghost.line) {
                                built.insert(visLine)
                            }
                        }
                    }
                    ghostVisibleLines = built
                    resolvedGhostLines = built
                }
                let lineIdx = resolvedGhostLines.isEmpty ? -1 : EditorTextTransforms.strictLFLineIndex(in: ns, at: r.location)
                if Self.shouldSuppressPhoneMatch(
                    lineText: lineStr,
                    matchRangeInLine: relRange,
                    hasActiveMathGhostOnLine: resolvedGhostLines.contains(lineIdx)
                ) {
                    continue
                }
                let digitsAndPlus = (match.phoneNumber ?? matchedText).filter { $0.isNumber || $0 == "+" }
                let digitCount = digitsAndPlus.filter(\.isNumber).count
                guard digitCount >= 7 else { continue }
                resolvedURL = URL(string: "tel:\(digitsAndPlus)")
            case .address:
                let matchedText = ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !matchedText.isEmpty else { continue }
                var comps = URLComponents(string: "https://maps.apple.com/")
                comps?.queryItems = [URLQueryItem(name: "q", value: matchedText)]
                resolvedURL = comps?.url
            default:
                continue
            }

            if let url = resolvedURL {
                results.append(DetectedLinkItem(range: r, url: url))
            }
        }
        return results
    }

    private func reapplyCachedDetectorLinksIfValid(
        to storage: NSTextStorage,
        in targetRange: NSRange,
        key: DetectorCacheKey,
        palette: ScratchbufPalette
    ) {
        guard let cached = detectorCache, cached.key == key else { return }
        let targetStart = targetRange.location
        let targetEnd = targetRange.location + targetRange.length
        for item in cached.items {
            let itemEnd = item.range.location + item.range.length
            guard item.range.location >= targetStart && itemEnd <= targetEnd && itemEnd <= storage.length else { continue }
            if storage.attribute(.link, at: item.range.location, effectiveRange: nil) != nil { continue }
            storage.addAttributes([
                .link: item.url,
                .foregroundColor: palette.uiLink,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ], range: item.range)
        }
    }

    private func detectorWindowRange(in tv: ScratchUITextView, storageLength: Int) -> NSRange {
        guard storageLength > 0 else { return NSRange(location: 0, length: 0) }
        if storageLength <= Self.maxDetectorWindow {
            return NSRange(location: 0, length: storageLength)
        }
        let visRange = Self.visibleUTF16Range(in: tv, padding: 2_048)
        if visRange.length == 0 {
            return NSRange(location: 0, length: min(storageLength, 8_192))
        }
        let clampedLen = min(visRange.length, Self.maxDetectorWindow)
        let clampedLoc = min(max(0, visRange.location), max(0, storageLength - clampedLen))
        return NSRange(location: clampedLoc, length: clampedLen)
    }

    private func clampRange(_ range: NSRange, limit: Int) -> NSRange {
        let loc = min(max(0, range.location), limit)
        let len = min(max(0, range.length), max(0, limit - loc))
        return NSRange(location: loc, length: len)
    }

    private func markChunksStyled(for range: NSRange, totalLen: Int) {
        guard range.length > 0, totalLen > 0 else { return }
        let rangeStart = range.location
        let rangeEnd = min(range.location + range.length, totalLen)
        guard rangeEnd > rangeStart else { return }
        let startChunk = rangeStart / Self.chunkUTF16Size
        let endChunk = max(startChunk, (rangeEnd - 1) / Self.chunkUTF16Size)
        for chunk in startChunk...endChunk {
            let chunkStart = chunk * Self.chunkUTF16Size
            let chunkEnd = min((chunk + 1) * Self.chunkUTF16Size, totalLen)
            if rangeStart <= chunkStart && rangeEnd >= chunkEnd {
                styledChunks.insert(chunk)
            }
        }
    }

    // MARK: - Link Tap & Context Menu Builders

    public static func primaryAction(
        for textItem: UITextItem,
        defaultAction: UIAction,
        onPreviewAttachment: @escaping @MainActor (String) -> Void
    ) -> UIAction? {
        if case .link(let url) = textItem.content {
            if let filename = attachmentFilename(from: url) {
                return UIAction(title: "Preview") { _ in onPreviewAttachment(filename) }
            }
            return UIAction(title: "Open") { _ in UIApplication.shared.open(url) }
        }
        return defaultAction
    }

    public static func menuConfiguration(
        for textItem: UITextItem,
        defaultMenu: UIMenu,
        onPreviewAttachment: @escaping @MainActor (String) -> Void,
        onShareAttachment: @escaping @MainActor (String) -> Void,
        onDeleteAttachment: @escaping @MainActor (String) -> Void,
        onCopyValue: @escaping @MainActor (_ value: String, _ toast: String) -> Void
    ) -> UITextItem.MenuConfiguration? {
        guard case .link(let url) = textItem.content else {
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
        if let filename = attachmentFilename(from: url) {
            return UITextItem.MenuConfiguration(menu: UIMenu(title: filename, children: [
                UIAction(title: "Preview", image: UIImage(systemName: "eye")) { _ in onPreviewAttachment(filename) },
                UIAction(title: "Share / Save…", image: UIImage(systemName: "square.and.arrow.up")) { _ in onShareAttachment(filename) },
                UIAction(title: "Copy Link", image: UIImage(systemName: "doc.on.doc")) { _ in onCopyValue("attachments/\(filename)", "Copied link") },
                UIAction(title: "Delete File…", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in onDeleteAttachment(filename) },
            ]))
        }
        let isPhone = url.scheme?.lowercased() == "tel"
        let isMaps = url.host?.lowercased().contains("maps.apple.com") == true
        let copyValue: String
        if isPhone {
            copyValue = url.absoluteString.replacingOccurrences(of: "tel:", with: "")
        } else if isMaps,
                  let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value {
            copyValue = q
        } else {
            copyValue = url.absoluteString
        }
        let openTitle = isPhone ? "Call" : (isMaps ? "Open in Maps" : "Open Link")
        let openIcon = isPhone ? "phone" : (isMaps ? "map" : "safari")
        let copyTitle = isPhone ? "Copy Number" : (isMaps ? "Copy Address" : "Copy Link")
        return UITextItem.MenuConfiguration(menu: UIMenu(title: copyValue, children: [
            UIAction(title: openTitle, image: UIImage(systemName: openIcon)) { _ in UIApplication.shared.open(url) },
            UIAction(title: copyTitle, image: UIImage(systemName: "doc.on.doc")) { _ in onCopyValue(copyValue, "Copied") },
        ]))
    }
}
#endif
