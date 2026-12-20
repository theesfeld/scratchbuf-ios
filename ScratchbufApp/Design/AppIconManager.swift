// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public enum AppIconManager {
    private static var pendingIconName: String??

    public static func iconName(for theme: ScratchbufThemeID) -> String? {
        switch theme {
        case .auto: nil
        case .tokyoNight: "AppIconTokyoNight"
        case .daylight: "AppIconDaylight"
        case .catppuccin: "AppIconCatppuccin"
        case .gruvbox: "AppIconGruvbox"
        case .nord: "AppIconNord"
        case .dracula: "AppIconDracula"
        case .solarizedDark: "AppIconSolarizedDark"
        case .solarizedLight: "AppIconSolarizedLight"
        }
    }

    public static func syncIfNeeded(theme: ScratchbufThemeID, matchIconToTheme: Bool) {
        #if canImport(UIKit)
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let target: String? = matchIconToTheme ? iconName(for: theme) : nil
        if UIApplication.shared.alternateIconName == target { return }
        if let pending = pendingIconName, pending == target { return }
        pendingIconName = target
        UIApplication.shared.setAlternateIconName(target) { _ in
            Task { @MainActor in
                if pendingIconName == target {
                    pendingIconName = nil
                }
            }
        }
        #endif
    }
}
