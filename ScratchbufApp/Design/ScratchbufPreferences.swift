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
