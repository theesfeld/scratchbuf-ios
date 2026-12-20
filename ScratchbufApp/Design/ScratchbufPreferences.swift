// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Observation
import SwiftUI

/// User preferences persisted in `UserDefaults`.
///
/// Key defaults explicitly locked by product spec:
/// - `formatMode == .markdown` (mutually exclusive: `.none`, `.markdown`, or `.orgMode` — never both!)
/// - `ghostMathEnabled == true` (default ON, Amber Yellow)
/// - `icloudSyncEnabled == false` (default OFF — local-only persistent buffer by default)
@Observable
@MainActor
public final class ScratchbufPreferences {
    private let defaults: UserDefaults

    public var formatMode: ScratchbufFormatMode {
        didSet {
            defaults.set(formatMode.rawValue, forKey: Keys.formatMode)
            defaults.set(formatMode == .markdown, forKey: Keys.markdownEnabled)
            defaults.set(formatMode == .orgMode, forKey: Keys.orgModeEnabled)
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
    public var ghostColor: ScratchbufGhostColor {
        didSet { defaults.set(ghostColor.rawValue, forKey: Keys.ghostColor) }
    }
    public var thousandsSep: ScratchbufThousandsSep {
        didSet { defaults.set(thousandsSep.rawValue, forKey: Keys.thousandsSep) }
    }
    public var themeID: ScratchbufThemeID {
        didSet { defaults.set(themeID.rawValue, forKey: Keys.themeID) }
    }
    public var oledBlack: Bool {
        didSet { defaults.set(oledBlack, forKey: Keys.oledBlack) }
    }
    public var glassFinish: ScratchbufGlassFinish {
        didSet { defaults.set(glassFinish.rawValue, forKey: Keys.glassFinish) }
    }
    public var fontChoice: ScratchbufFontChoice {
        didSet { defaults.set(fontChoice.rawValue, forKey: Keys.fontChoice) }
    }
    public var fontSize: Double {
        didSet { defaults.set(fontSize, forKey: Keys.fontSize) }
    }
    public var lineSpacing: ScratchbufLineSpacing {
        didSet { defaults.set(lineSpacing.rawValue, forKey: Keys.lineSpacing) }
    }
    public var matchIconToTheme: Bool {
        didSet { defaults.set(matchIconToTheme, forKey: Keys.matchIconToTheme) }
    }
    public var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }
    public var keyAcoustics: ScratchbufKeyAcoustics {
        didSet { defaults.set(keyAcoustics.rawValue, forKey: Keys.keyAcoustics) }
    }
    public var icloudSyncEnabled: Bool {
        didSet { defaults.set(icloudSyncEnabled, forKey: Keys.icloudSyncEnabled) }
    }

    private enum Keys {
        static let formatMode = "scratchbuf.formatMode"
        static let markdownEnabled = "scratchbuf.markdownEnabled"
        static let orgModeEnabled = "scratchbuf.orgModeEnabled"
        static let ghostMathEnabled = "scratchbuf.ghostMathEnabled"
        static let ghostColor = "scratchbuf.ghostColor"
        static let thousandsSep = "scratchbuf.thousandsSep"
        static let themeID = "scratchbuf.themeID"
        static let oledBlack = "scratchbuf.oledBlack"
        static let glassFinish = "scratchbuf.glassFinish"
        static let fontChoice = "scratchbuf.fontChoice"
        static let fontSize = "scratchbuf.fontSize"
        static let lineSpacing = "scratchbuf.lineSpacing"
        static let matchIconToTheme = "scratchbuf.matchIconToTheme"
        static let hapticsEnabled = "scratchbuf.hapticsEnabled"
        static let keyAcoustics = "scratchbuf.keyAcoustics"
        static let icloudSyncEnabled = "scratchbuf.icloudSyncEnabled"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let savedMode = defaults.string(forKey: Keys.formatMode).flatMap(ScratchbufFormatMode.init(rawValue:)) {
            self.formatMode = savedMode
        } else {
            let legacyOrg = defaults.object(forKey: Keys.orgModeEnabled) as? Bool ?? false
            let legacyMd = defaults.object(forKey: Keys.markdownEnabled) as? Bool ?? true
            if legacyOrg {
                self.formatMode = .orgMode
            } else if legacyMd {
                self.formatMode = .markdown
            } else {
                self.formatMode = .none
            }
        }
        self.ghostMathEnabled = defaults.object(forKey: Keys.ghostMathEnabled) as? Bool ?? true
        self.ghostColor = (defaults.string(forKey: Keys.ghostColor)).flatMap(ScratchbufGhostColor.init(rawValue:)) ?? .amber
        self.thousandsSep = (defaults.string(forKey: Keys.thousandsSep)).flatMap(ScratchbufThousandsSep.init(rawValue:)) ?? .none
        self.themeID = (defaults.string(forKey: Keys.themeID)).flatMap(ScratchbufThemeID.init(rawValue:)) ?? .auto
        self.oledBlack = defaults.object(forKey: Keys.oledBlack) as? Bool ?? false
        self.glassFinish = (defaults.string(forKey: Keys.glassFinish)).flatMap(ScratchbufGlassFinish.init(rawValue:)) ?? .frosted
        self.fontChoice = (defaults.string(forKey: Keys.fontChoice)).flatMap(ScratchbufFontChoice.init(rawValue:)) ?? .intelOneMono
        let savedSize = defaults.double(forKey: Keys.fontSize)
        self.fontSize = (13.0...24.0).contains(savedSize) ? savedSize : 16.0
        self.lineSpacing = (defaults.string(forKey: Keys.lineSpacing)).flatMap(ScratchbufLineSpacing.init(rawValue:)) ?? .standard
        self.matchIconToTheme = defaults.object(forKey: Keys.matchIconToTheme) as? Bool ?? false
        self.hapticsEnabled = defaults.object(forKey: Keys.hapticsEnabled) as? Bool ?? true
        self.keyAcoustics = (defaults.string(forKey: Keys.keyAcoustics)).flatMap(ScratchbufKeyAcoustics.init(rawValue:)) ?? .off
        self.icloudSyncEnabled = defaults.object(forKey: Keys.icloudSyncEnabled) as? Bool ?? false
    }

    public func resolvedPalette(
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> ScratchbufPalette {
        ScratchbufPalette.resolve(
            theme: themeID,
            colorScheme: colorScheme,
            contrast: contrast,
            oledBlack: oledBlack,
            ghostColor: ghostColor
        )
    }

    public var preferredColorScheme: ColorScheme? {
        switch themeID {
        case .auto: nil
        case .daylight, .solarizedLight: .light
        case .tokyoNight, .catppuccin, .gruvbox, .nord, .dracula, .solarizedDark: .dark
        }
    }
}
