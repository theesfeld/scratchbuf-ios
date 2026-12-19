// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Native Vector Copyleft Symbol (Zero Tofu Box Guarantee)

/// Horizontally mirrored `c.circle` SF Symbol rendering a razor-sharp Copyleft icon
/// at every Dynamic Type scale without relying on missing Unicode `U+1F12F` glyphs.
public struct CopyleftSymbol: View {
    public init() {}

    public var body: some View {
        Image(systemName: "c.circle")
            .scaleEffect(x: -1, y: 1)
            .flipsForRightToLeftLayoutDirection(false)
            .accessibilityHidden(true)
    }
}

public struct CopyleftNoticeRow: View {
    let font: Font
    let color: Color

    public init(font: Font = .footnote.weight(.medium), color: Color = .secondary) {
        self.font = font
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 4) {
            CopyleftSymbol()
            Text(ScratchbufBranding.copyleftNoticeText)
        }
        .font(font)
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Copyleft 2027 william at theesfeld dot net")
    }
}

// MARK: - Typography, Ghost Color & Liquid Glass Finish Enums

public enum ScratchbufFontChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case intelOneMono = "intel_one_mono"
    case sfMono = "sf_mono"
    case sfPro = "sf_pro"
    case newYork = "new_york"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .intelOneMono: "Intel One Mono"
        case .sfMono: "SF Mono"
        case .sfPro: "SF Pro"
        case .newYork: "New York"
        }
    }

    #if canImport(UIKit)
    public func uiFont(size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont {
        let base: UIFont
        switch self {
        case .intelOneMono:
            let name: String
            if italic {
                name = "IntelOneMono-Italic"
            } else if weight >= .bold {
                name = "IntelOneMono-Bold"
            } else if weight >= .medium {
                name = "IntelOneMono-Medium"
            } else {
                name = "IntelOneMono-Regular"
            }
            base = UIFont(name: name, size: size) ?? UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .sfMono:
            let mono = UIFont.monospacedSystemFont(ofSize: size, weight: weight)
            if italic, let desc = mono.fontDescriptor.withSymbolicTraits(.traitItalic) {
                base = UIFont(descriptor: desc, size: size)
            } else {
                base = mono
            }
        case .sfPro:
            let sys = UIFont.systemFont(ofSize: size + 0.5, weight: weight)
            if italic, let desc = sys.fontDescriptor.withSymbolicTraits(.traitItalic) {
                base = UIFont(descriptor: desc, size: size + 0.5)
            } else {
                base = sys
            }
        case .newYork:
            let sys = UIFont.systemFont(ofSize: size + 0.5, weight: weight)
            if let serifDesc = sys.fontDescriptor.withDesign(.serif) {
                let finalDesc = italic ? (serifDesc.withSymbolicTraits(.traitItalic) ?? serifDesc) : serifDesc
                base = UIFont(descriptor: finalDesc, size: size + 0.5)
            } else {
                base = sys
            }
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }

    public func codeUIFont(size: CGFloat) -> UIFont {
        let mono = UIFont(name: "IntelOneMono-Regular", size: size)
            ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: mono)
    }
    #endif
}

public enum ScratchbufGhostColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case amber
    case emerald
    case cyan
    case accent

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .amber: "Amber Yellow"
        case .emerald: "Emerald"
        case .cyan: "Cyan"
        case .accent: "Theme Accent"
        }
    }
}

public enum ScratchbufGlassFinish: String, CaseIterable, Identifiable, Codable, Sendable {
    case clear
    case frosted
    case matte

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clear: "Clear"
        case .frosted: "Frosted"
        case .matte: "Matte"
        }
    }
}

public enum ScratchbufLineSpacing: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact
    case standard
    case relaxed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .relaxed: "Relaxed"
        }
    }

    public var extraPoints: CGFloat {
        switch self {
        case .compact: 3.0
        case .standard: 6.0
        case .relaxed: 10.0
        }
    }
}

public enum ScratchbufThousandsSep: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case comma
    case thinSpace = "thin_space"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "Off"
        case .comma: "1,000"
        case .thinSpace: "1\u{2009}000"
        }
    }
}

public enum ScratchbufKeyAcoustics: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case glass
    case mechanical

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .glass: "Glass"
        case .mechanical: "Mech"
        }
    }
}

// MARK: - Semantic Color Palette (WCAG 2.1 AA/AAA Verified)

public struct ScratchbufPalette: Sendable {
    public let isDark: Bool
    public let isHighContrast: Bool
    public let bgCanvas: Color
    public let bgElevated: Color
    public let bgCodePill: Color
    public let borderSubtle: Color
    public let fgPrimary: Color
    public let fgSecondary: Color
    public let fgSyntaxDim: Color
    public let accent: Color
    public let link: Color
    public let codeInk: Color
    public let checkboxDone: Color
    public let orgTodoFG: Color
    public let orgTodoBG: Color
    public let orgDoneFG: Color
    public let orgDoneBG: Color
    public let ghostFG: Color
    public let ghostBG: Color
    public let ghostBorder: Color
    public let danger: Color

    #if canImport(UIKit)
    public var uiBgCanvas: UIColor { UIColor(bgCanvas) }
    public var uiBgElevated: UIColor { UIColor(bgElevated) }
    public var uiBgCodePill: UIColor { UIColor(bgCodePill) }
    public var uiFgPrimary: UIColor { UIColor(fgPrimary) }
    public var uiFgSecondary: UIColor { UIColor(fgSecondary) }
    public var uiFgSyntaxDim: UIColor { UIColor(fgSyntaxDim) }
    public var uiAccent: UIColor { UIColor(accent) }
    public var uiLink: UIColor { UIColor(link) }
    public var uiCodeInk: UIColor { UIColor(codeInk) }
    public var uiCheckboxDone: UIColor { UIColor(checkboxDone) }
    public var uiOrgTodoFG: UIColor { UIColor(orgTodoFG) }
    public var uiOrgTodoBG: UIColor { UIColor(orgTodoBG) }
    public var uiOrgDoneFG: UIColor { UIColor(orgDoneFG) }
    public var uiOrgDoneBG: UIColor { UIColor(orgDoneBG) }
    public var uiGhostFG: UIColor { UIColor(ghostFG) }
    public var uiGhostBG: UIColor { UIColor(ghostBG) }
    public var uiGhostBorder: UIColor { UIColor(ghostBorder) }
    #endif

    public static func resolve(
        theme: ScratchbufThemeID,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        oledBlack: Bool = false,
        ghostColor: ScratchbufGhostColor = .amber
    ) -> ScratchbufPalette {
        let effective: ScratchbufThemeID = switch theme {
        case .auto: colorScheme == .dark ? .tokyoNight : .daylight
        default: theme
        }
        let isHC = contrast == .increased

        let spec = ThemeRawSpec.spec(for: effective)
        let dark = spec.isDark

        let canvas = (dark && oledBlack) ? Color(hex: 0x000000) : Color(hex: spec.bgCanvas)
        let elevated = (dark && oledBlack) ? Color(hex: 0x121319) : Color(hex: spec.bgElevated)
        let codePill = (dark && oledBlack) ? Color(hex: 0x1A1C26) : Color(hex: spec.bgCodePill)
        let border = (dark && oledBlack)
            ? Color.white.opacity(isHC ? 0.32 : 0.14)
            : Color(hex: spec.border).opacity(isHC ? 0.95 : 0.65)
        let accent = Color(hex: spec.accent)

        // Polarity-adapted WCAG AA/AAA ghost colors (never low-contrast bright yellow on light paper)
        let (gFG, gBG, gBorder): (Color, Color, Color) = switch ghostColor {
        case .amber:
            if dark {
                (Color(hex: 0xFBBF24), Color(hex: 0xFBBF24).opacity(0.14), Color(hex: 0xFBBF24).opacity(0.38))
            } else {
                let ink = Color(hex: isHC ? 0x783C00 : 0x9A4D00)
                (ink, Color(hex: 0xF59E0B).opacity(0.14), Color(hex: 0xB45309).opacity(0.34))
            }
        case .emerald:
            if dark {
                (Color(hex: 0x34D399), Color(hex: 0x34D399).opacity(0.14), Color(hex: 0x34D399).opacity(0.36))
            } else {
                let ink = Color(hex: isHC ? 0x03543A : 0x04704E)
                (ink, Color(hex: 0x10B981).opacity(0.13), Color(hex: 0x047857).opacity(0.34))
            }
        case .cyan:
            if dark {
                (Color(hex: 0x38BDF8), Color(hex: 0x38BDF8).opacity(0.14), Color(hex: 0x38BDF8).opacity(0.36))
            } else {
                let ink = Color(hex: isHC ? 0x024E6B : 0x03668C)
                (ink, Color(hex: 0x0EA5E9).opacity(0.13), Color(hex: 0x0369A1).opacity(0.34))
            }
        case .accent:
            (accent, accent.opacity(dark ? 0.16 : 0.12), accent.opacity(0.38))
        }

        return ScratchbufPalette(
            isDark: dark,
            isHighContrast: isHC,
            bgCanvas: canvas,
            bgElevated: elevated,
            bgCodePill: codePill,
            borderSubtle: border,
            fgPrimary: Color(hex: spec.fgPrimary),
            fgSecondary: Color(hex: spec.fgSecondary),
            fgSyntaxDim: Color(hex: isHC ? spec.fgSecondary : spec.fgSyntaxDim),
            accent: accent,
            link: Color(hex: dark ? 0x7AA2F7 : 0x1D56B8),
            codeInk: Color(hex: dark ? 0xBB9AF7 : 0x6D28D9),
            checkboxDone: Color(hex: dark ? 0x34D399 : 0x047857),
            orgTodoFG: Color(hex: dark ? 0xFB7185 : 0xB91C1C),
            orgTodoBG: Color(hex: dark ? 0xFB7185 : 0xDC2626).opacity(dark ? 0.16 : 0.11),
            orgDoneFG: Color(hex: dark ? 0x34D399 : 0x04704E),
            orgDoneBG: Color(hex: dark ? 0x34D399 : 0x10B981).opacity(dark ? 0.15 : 0.12),
            ghostFG: gFG,
            ghostBG: gBG,
            ghostBorder: gBorder,
            danger: Color(hex: dark ? 0xF87171 : 0xB91C1C)
        )
    }

    public static func swatchColors(for theme: ScratchbufThemeID) -> (bg: Color, fg: Color, accent: Color, ghost: Color) {
        let resolved = theme == .auto ? .tokyoNight : theme
        let spec = ThemeRawSpec.spec(for: resolved)
        return (
            bg: Color(hex: spec.bgCanvas),
            fg: Color(hex: spec.fgPrimary),
            accent: Color(hex: spec.accent),
            ghost: Color(hex: spec.isDark ? 0xFBBF24 : 0x9A4D00)
        )
    }
}

private struct ThemeRawSpec {
    let isDark: Bool
    let bgCanvas: UInt32
    let bgElevated: UInt32
    let bgCodePill: UInt32
    let border: UInt32
    let fgPrimary: UInt32
    let fgSecondary: UInt32
    let fgSyntaxDim: UInt32
    let accent: UInt32

    static func spec(for theme: ScratchbufThemeID) -> ThemeRawSpec {
        switch theme {
        case .auto, .tokyoNight:
            ThemeRawSpec(isDark: true, bgCanvas: 0x16161E, bgElevated: 0x1F202E, bgCodePill: 0x24283B, border: 0x3B4261, fgPrimary: 0xE4E8F5, fgSecondary: 0x9CA3BA, fgSyntaxDim: 0x7A829E, accent: 0x7AA2F7)
        case .daylight:
            ThemeRawSpec(isDark: false, bgCanvas: 0xFAF9F5, bgElevated: 0xF1EFE8, bgCodePill: 0xEAE6DC, border: 0xD6D3CB, fgPrimary: 0x1C1D22, fgSecondary: 0x565A69, fgSyntaxDim: 0x666B7A, accent: 0x2563EB)
        case .catppuccin:
            ThemeRawSpec(isDark: true, bgCanvas: 0x1E1E2E, bgElevated: 0x28283D, bgCodePill: 0x313244, border: 0x45475A, fgPrimary: 0xCDD6F4, fgSecondary: 0xA6ADC8, fgSyntaxDim: 0x7F849C, accent: 0x89B4FA)
        case .gruvbox:
            ThemeRawSpec(isDark: true, bgCanvas: 0x282828, bgElevated: 0x32302F, bgCodePill: 0x3C3836, border: 0x504945, fgPrimary: 0xEBDBB2, fgSecondary: 0xBDAE93, fgSyntaxDim: 0x928374, accent: 0x83A598)
        case .nord:
            ThemeRawSpec(isDark: true, bgCanvas: 0x2E3440, bgElevated: 0x353C4A, bgCodePill: 0x3B4252, border: 0x4C566A, fgPrimary: 0xECEFF4, fgSecondary: 0xD8DEE9, fgSyntaxDim: 0x8896AE, accent: 0x88C0D0)
        case .dracula:
            ThemeRawSpec(isDark: true, bgCanvas: 0x282A36, bgElevated: 0x313444, bgCodePill: 0x383B4D, border: 0x44475A, fgPrimary: 0xF8F8F2, fgSecondary: 0xBFBFD6, fgSyntaxDim: 0x818FC0, accent: 0xBD93F9)
        case .solarizedDark:
            ThemeRawSpec(isDark: true, bgCanvas: 0x002B36, bgElevated: 0x073642, bgCodePill: 0x0B414F, border: 0x194B57, fgPrimary: 0xEAE6D9, fgSecondary: 0x93A1A1, fgSyntaxDim: 0x6E858C, accent: 0x268BD2)
        case .solarizedLight:
            ThemeRawSpec(isDark: false, bgCanvas: 0xFDF6E3, bgElevated: 0xEEE8D5, bgCodePill: 0xE5DEC9, border: 0xD3CCB5, fgPrimary: 0x073642, fgSecondary: 0x586E75, fgSyntaxDim: 0x657B83, accent: 0x1B6CA8)
        }
    }
}

extension Color {
    public init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Single-Layer Non-Nested iOS 26 Liquid Glass Pill Helper

public struct ScratchbufChromePillModifier: ViewModifier {
    let palette: ScratchbufPalette
    let finish: ScratchbufGlassFinish
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public func body(content: Content) -> some View {
        if finish == .matte || reduceTransparency || palette.isHighContrast {
            content
                .background(
                    Capsule()
                        .fill(palette.bgElevated)
                        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.75))
                )
        } else {
            let glass: Glass = finish == .clear ? .clear.interactive() : .regular.interactive()
            content
                .glassEffect(glass, in: .capsule)
        }
    }
}

extension View {
    public func scratchbufChromePill(
        palette: ScratchbufPalette,
        finish: ScratchbufGlassFinish
    ) -> some View {
        modifier(ScratchbufChromePillModifier(palette: palette, finish: finish))
    }
}
