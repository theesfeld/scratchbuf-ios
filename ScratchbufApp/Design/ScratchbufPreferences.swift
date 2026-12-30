// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Observation
import SwiftUI

/// User preferences persisted in `UserDefaults`.
///
/// Key defaults explicitly locked by product spec:
/// - `formatMode == .markdown` (mutually exclusive: `.none`, `.markdown`, or `.orgMode` — never both!)
/// - `ghostMathEnabled == true` (default ON, polarity-adapted Amber)
/// - `icloudSyncEnabled == false` (default OFF — local-only persistent buffer by default)
/// - `spotlightIndexingEnabled == true` (default ON — opt-out in Settings)
@Observable
@MainActor
public final class ScratchbufPreferences {
    public static let fontSizeRange: ClosedRange<Double> = 12.0...28.0
    public static let defaultFontSize: Double = 16.0

    private let defaults: UserDefaults

    public var formatMode: ScratchbufFormatMode {
        didSet {
            defaults.set(formatMode.rawValue, forKey: Keys.formatMode)
        }
    }

    public var markdownEnabled: Bool {
        get { formatMode == .markdown }
        set { formatMode = newValue ? .markdown : (formatMode == .markdown ? .none : formatMode) }
    }

    public var orgModeEnabled: Bool {
        get { formatMode == .orgMode }
        set { formatMode = newValue ? .orgMode : (formatMode == .orgMode ? .none : formatMode) }
    }

    public var ghostMathEnabled: Bool {
        didSet { defaults.set(ghostMathEnabled, forKey: Keys.ghostMathEnabled) }
    }
    public var themeID: ScratchbufThemeID {
        didSet { defaults.set(themeID.rawValue, forKey: Keys.themeID) }
    }
    public var oledBlack: Bool {
        didSet { defaults.set(oledBlack, forKey: Keys.oledBlack) }
    }
    public var fontChoice: ScratchbufFontChoice {
        didSet { defaults.set(fontChoice.rawValue, forKey: Keys.fontChoice) }
    }
    public var fontSize: Double {
        didSet {
            let clamped = fontSize.isFinite
                ? min(max(fontSize, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
                : Self.defaultFontSize
            if fontSize != clamped {
                fontSize = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.fontSize)
        }
    }
    public var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }
    public var icloudSyncEnabled: Bool {
        didSet { defaults.set(icloudSyncEnabled, forKey: Keys.icloudSyncEnabled) }
    }
    public var spotlightIndexingEnabled: Bool {
        didSet { defaults.set(spotlightIndexingEnabled, forKey: Keys.spotlightIndexingEnabled) }
    }
    public var smartTypingEnabled: Bool {
        didSet { defaults.set(smartTypingEnabled, forKey: Keys.smartTypingEnabled) }
    }
    public var dataDetectionEnabled: Bool {
        didSet { defaults.set(dataDetectionEnabled, forKey: Keys.dataDetectionEnabled) }
    }
    public var headingFoldingEnabled: Bool {
        didSet { defaults.set(headingFoldingEnabled, forKey: Keys.headingFoldingEnabled) }
    }
    public var autocorrectEnabled: Bool {
        didSet { defaults.set(autocorrectEnabled, forKey: Keys.autocorrectEnabled) }
    }
    public var keyboardToolbarEnabled: Bool {
        didSet { defaults.set(keyboardToolbarEnabled, forKey: Keys.keyboardToolbarEnabled) }
    }
    public var calendarHandoffEnabled: Bool {
        didSet { defaults.set(calendarHandoffEnabled, forKey: Keys.calendarHandoffEnabled) }
    }
    public var textTransformsEnabled: Bool {
        didSet { defaults.set(textTransformsEnabled, forKey: Keys.textTransformsEnabled) }
    }
    public var blockSectionActionsEnabled: Bool {
        didSet { defaults.set(blockSectionActionsEnabled, forKey: Keys.blockSectionActionsEnabled) }
    }
    public var occurFilterEnabled: Bool {
        didSet { defaults.set(occurFilterEnabled, forKey: Keys.occurFilterEnabled) }
    }
    public var arrangeAndSweepTasksEnabled: Bool {
        didSet { defaults.set(arrangeAndSweepTasksEnabled, forKey: Keys.arrangeAndSweepTasksEnabled) }
    }
    public var copyRichTextEnabled: Bool {
        didSet { defaults.set(copyRichTextEnabled, forKey: Keys.copyRichTextEnabled) }
    }
    public var cleanTrackingLinksEnabled: Bool {
        didSet { defaults.set(cleanTrackingLinksEnabled, forKey: Keys.cleanTrackingLinksEnabled) }
    }
    public var dailyDateDividerEnabled: Bool {
        didSet { defaults.set(dailyDateDividerEnabled, forKey: Keys.dailyDateDividerEnabled) }
    }
    public var prependCapturesEnabled: Bool {
        didSet { defaults.set(prependCapturesEnabled, forKey: Keys.prependCapturesEnabled) }
    }
    public var cameraTextScanEnabled: Bool {
        didSet { defaults.set(cameraTextScanEnabled, forKey: Keys.cameraTextScanEnabled) }
    }
    public var biometricLockEnabled: Bool {
        didSet { defaults.set(biometricLockEnabled, forKey: Keys.biometricLockEnabled) }
    }
    public var keepScreenAwakeEnabled: Bool {
        didSet { defaults.set(keepScreenAwakeEnabled, forKey: Keys.keepScreenAwakeEnabled) }
    }
    public var peerSyncEnabled: Bool {
        didSet { defaults.set(peerSyncEnabled, forKey: Keys.peerSyncEnabled) }
    }
    public var peerSyncMdnsEnabled: Bool {
        didSet { defaults.set(peerSyncMdnsEnabled, forKey: Keys.peerSyncMdnsEnabled) }
    }
    public var peerSyncBluetoothEnabled: Bool {
        didSet { defaults.set(peerSyncBluetoothEnabled, forKey: Keys.peerSyncBluetoothEnabled) }
    }
    public var peerSyncDeviceName: String {
        didSet { defaults.set(peerSyncDeviceName, forKey: Keys.peerSyncDeviceName) }
    }

    private enum Keys {
        static let formatMode = "scratchbuf.formatMode"
        static let legacyMarkdownEnabled = "scratchbuf.markdownEnabled"
        static let legacyOrgModeEnabled = "scratchbuf.orgModeEnabled"
        static let ghostMathEnabled = "scratchbuf.ghostMathEnabled"
        static let themeID = "scratchbuf.themeID"
        static let oledBlack = "scratchbuf.oledBlack"
        static let fontChoice = "scratchbuf.fontChoice"
        static let fontSize = "scratchbuf.fontSize"
        static let hapticsEnabled = "scratchbuf.hapticsEnabled"
        static let icloudSyncEnabled = "scratchbuf.icloudSyncEnabled"
        static let spotlightIndexingEnabled = "scratchbuf.spotlight_indexing_enabled"
        static let smartTypingEnabled = "scratchbuf.smartTypingEnabled"
        static let dataDetectionEnabled = "scratchbuf.dataDetectionEnabled"
        static let headingFoldingEnabled = "scratchbuf.headingFoldingEnabled"
        static let autocorrectEnabled = "scratchbuf.autocorrectEnabled"
        static let keyboardToolbarEnabled = "scratchbuf.keyboardToolbarEnabled"
        static let calendarHandoffEnabled = "scratchbuf.calendarHandoffEnabled"
        static let textTransformsEnabled = "scratchbuf.textTransformsEnabled"
        static let blockSectionActionsEnabled = "scratchbuf.blockSectionActionsEnabled"
        static let occurFilterEnabled = "scratchbuf.occurFilterEnabled"
        static let arrangeAndSweepTasksEnabled = "scratchbuf.arrangeAndSweepTasksEnabled"
        static let copyRichTextEnabled = "scratchbuf.copyRichTextEnabled"
        static let cleanTrackingLinksEnabled = "scratchbuf.cleanTrackingLinksEnabled"
        static let dailyDateDividerEnabled = "scratchbuf.dailyDateDividerEnabled"
        static let prependCapturesEnabled = "scratchbuf.prependCapturesEnabled"
        static let cameraTextScanEnabled = "scratchbuf.cameraTextScanEnabled"
        static let biometricLockEnabled = "scratchbuf.biometricLockEnabled"
        static let keepScreenAwakeEnabled = "scratchbuf.keepScreenAwakeEnabled"
        static let peerSyncEnabled = "scratchbuf.peerSyncEnabled"
        static let peerSyncMdnsEnabled = "scratchbuf.peerSyncMdnsEnabled"
        static let peerSyncBluetoothEnabled = "scratchbuf.peerSyncBluetoothEnabled"
        static let peerSyncDeviceName = "scratchbuf.peerSyncDeviceName"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let savedMode = defaults.string(forKey: Keys.formatMode).flatMap(ScratchbufFormatMode.init(rawValue:)) {
            self.formatMode = savedMode
        } else {
            // Read-only one-time migration from pre-v1.1 boolean keys.
            let legacyOrg = defaults.object(forKey: Keys.legacyOrgModeEnabled) as? Bool ?? false
            let legacyMd = defaults.object(forKey: Keys.legacyMarkdownEnabled) as? Bool ?? true
            if legacyOrg {
                self.formatMode = .orgMode
            } else if legacyMd {
                self.formatMode = .markdown
            } else {
                self.formatMode = .none
            }
        }
        self.ghostMathEnabled = defaults.object(forKey: Keys.ghostMathEnabled) as? Bool ?? true
        self.themeID = ScratchbufThemeID.fromPersistedRawValue(defaults.string(forKey: Keys.themeID))
        self.oledBlack = defaults.object(forKey: Keys.oledBlack) as? Bool ?? false
        self.fontChoice = ScratchbufFontChoice.fromPersistedRawValue(defaults.string(forKey: Keys.fontChoice))
        let savedSize = defaults.double(forKey: Keys.fontSize)
        self.fontSize = (savedSize.isFinite && Self.fontSizeRange.contains(savedSize))
            ? savedSize
            : Self.defaultFontSize
        self.hapticsEnabled = defaults.object(forKey: Keys.hapticsEnabled) as? Bool ?? true
        self.icloudSyncEnabled = defaults.object(forKey: Keys.icloudSyncEnabled) as? Bool ?? false
        self.spotlightIndexingEnabled = defaults.object(forKey: Keys.spotlightIndexingEnabled) as? Bool ?? true
        self.smartTypingEnabled = defaults.object(forKey: Keys.smartTypingEnabled) as? Bool ?? true
        self.dataDetectionEnabled = defaults.object(forKey: Keys.dataDetectionEnabled) as? Bool ?? true
        self.headingFoldingEnabled = defaults.object(forKey: Keys.headingFoldingEnabled) as? Bool ?? true
        self.autocorrectEnabled = defaults.object(forKey: Keys.autocorrectEnabled) as? Bool ?? true
        self.keyboardToolbarEnabled = defaults.object(forKey: Keys.keyboardToolbarEnabled) as? Bool ?? true
        self.calendarHandoffEnabled = defaults.object(forKey: Keys.calendarHandoffEnabled) as? Bool ?? false
        self.textTransformsEnabled = defaults.object(forKey: Keys.textTransformsEnabled) as? Bool ?? true
        self.blockSectionActionsEnabled = defaults.object(forKey: Keys.blockSectionActionsEnabled) as? Bool ?? true
        self.occurFilterEnabled = defaults.object(forKey: Keys.occurFilterEnabled) as? Bool ?? false
        self.arrangeAndSweepTasksEnabled = defaults.object(forKey: Keys.arrangeAndSweepTasksEnabled) as? Bool ?? false
        self.copyRichTextEnabled = defaults.object(forKey: Keys.copyRichTextEnabled) as? Bool ?? false
        self.cleanTrackingLinksEnabled = defaults.object(forKey: Keys.cleanTrackingLinksEnabled) as? Bool ?? false
        self.dailyDateDividerEnabled = defaults.object(forKey: Keys.dailyDateDividerEnabled) as? Bool ?? false
        self.prependCapturesEnabled = defaults.object(forKey: Keys.prependCapturesEnabled) as? Bool ?? false
        self.cameraTextScanEnabled = defaults.object(forKey: Keys.cameraTextScanEnabled) as? Bool ?? true
        self.biometricLockEnabled = defaults.object(forKey: Keys.biometricLockEnabled) as? Bool ?? false
        self.keepScreenAwakeEnabled = defaults.object(forKey: Keys.keepScreenAwakeEnabled) as? Bool ?? false
        self.peerSyncEnabled = defaults.object(forKey: Keys.peerSyncEnabled) as? Bool ?? false
        self.peerSyncMdnsEnabled = defaults.object(forKey: Keys.peerSyncMdnsEnabled) as? Bool ?? true
        self.peerSyncBluetoothEnabled = defaults.object(forKey: Keys.peerSyncBluetoothEnabled) as? Bool ?? false
        self.peerSyncDeviceName = defaults.string(forKey: Keys.peerSyncDeviceName) ?? ""
    }

    public var isRawPlainTextMode: Bool {
        formatMode == .none
            && !ghostMathEnabled
            && !smartTypingEnabled
            && !dataDetectionEnabled
            && !autocorrectEnabled
            && !keyboardToolbarEnabled
            && !textTransformsEnabled
            && !blockSectionActionsEnabled
            && !occurFilterEnabled
            && !arrangeAndSweepTasksEnabled
            && !copyRichTextEnabled
            && !cleanTrackingLinksEnabled
            && !dailyDateDividerEnabled
            && !prependCapturesEnabled
    }

    public var editorBehaviorSummary: String {
        if isRawPlainTextMode {
            return "Raw Text"
        }
        if smartTypingEnabled
            && dataDetectionEnabled
            && headingFoldingEnabled
            && autocorrectEnabled
            && keyboardToolbarEnabled
            && textTransformsEnabled
            && blockSectionActionsEnabled
            && !occurFilterEnabled
            && !arrangeAndSweepTasksEnabled
            && !copyRichTextEnabled
            && !cleanTrackingLinksEnabled
            && !dailyDateDividerEnabled
            && !prependCapturesEnabled {
            return "Standard"
        }
        return "Custom"
    }

    public func applyRawPlainTextPreset() {
        formatMode = .none
        ghostMathEnabled = false
        smartTypingEnabled = false
        dataDetectionEnabled = false
        headingFoldingEnabled = false
        autocorrectEnabled = false
        keyboardToolbarEnabled = false
        textTransformsEnabled = false
        blockSectionActionsEnabled = false
        occurFilterEnabled = false
        arrangeAndSweepTasksEnabled = false
        copyRichTextEnabled = false
        cleanTrackingLinksEnabled = false
        dailyDateDividerEnabled = false
        prependCapturesEnabled = false
    }

    public func restoreWritingDefaults() {
        formatMode = .markdown
        ghostMathEnabled = true
        smartTypingEnabled = true
        dataDetectionEnabled = true
        headingFoldingEnabled = true
        autocorrectEnabled = true
        keyboardToolbarEnabled = true
        textTransformsEnabled = true
        blockSectionActionsEnabled = true
        occurFilterEnabled = false
        arrangeAndSweepTasksEnabled = false
        copyRichTextEnabled = false
        cleanTrackingLinksEnabled = false
        dailyDateDividerEnabled = false
        prependCapturesEnabled = false
    }

    public func emptyBufferPlaceholderText(syncActive: Bool) -> String {
        var caps: [String] = []
        switch formatMode {
        case .markdown:
            caps.append("Markdown")
        case .orgMode:
            caps.append("Org-Mode")
        case .none:
            caps.append("Plain Text")
        }
        if ghostMathEnabled {
            caps.append("Inline '=' Math")
        }
        if formatMode != .none && headingFoldingEnabled {
            caps.append("Folding")
        }
        if smartTypingEnabled {
            caps.append("Smart Typing")
        }
        if dataDetectionEnabled {
            caps.append("Links")
        }
        if autocorrectEnabled {
            caps.append("Autocorrect")
        }
        if keyboardToolbarEnabled {
            caps.append("Toolbar")
        }
        if occurFilterEnabled {
            caps.append("Occur")
        }
        if arrangeAndSweepTasksEnabled {
            caps.append("Arrange")
        }
        if copyRichTextEnabled {
            caps.append("Rich Copy")
        }
        if cleanTrackingLinksEnabled {
            caps.append("Clean Links")
        }
        if dailyDateDividerEnabled {
            caps.append("Daily Divider")
        }
        if prependCapturesEnabled {
            caps.append("Prepend")
        }
        if syncActive {
            caps.append("Sync")
        }
        if calendarHandoffEnabled {
            caps.append("Calendar")
        }
        if biometricLockEnabled {
            caps.append("Locked")
        }
        if keepScreenAwakeEnabled {
            caps.append("Awake")
        }
        return ";; This is an iOS scratch buffer.\n;; Active: \(caps.joined(separator: " · "))"
    }

    public func resolvedPalette(
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> ScratchbufPalette {
        ScratchbufPalette.resolve(
            theme: themeID,
            colorScheme: colorScheme,
            contrast: contrast,
            oledBlack: oledBlack
        )
    }

    public var preferredColorScheme: ColorScheme? {
        switch themeID {
        case .auto: nil
        case .daylight: .light
        case .tokyoNight, .gruvbox, .nord: .dark
        }
    }
}
