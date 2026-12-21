// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Copyright Attribution Row

public struct CopyrightNoticeRow: View {
    let font: Font
    let color: Color

    public init(font: Font = .footnote.weight(.medium), color: Color = .secondary) {
        self.font = font
        self.color = color
    }

    public var body: some View {
        Text(ScratchbufBranding.copyrightNotice)
            .font(font)
            .foregroundStyle(color)
            .accessibilityLabel("Copyright 2026 TJ Theesfeld, william at theesfeld dot net")
    }
}

// MARK: - Formatting Mode & Typography Enums

/// Mutually exclusive formatting modes: Plain Text (`none`), `markdown` (default), or `orgMode`.
public enum ScratchbufFormatMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case markdown
    case orgMode = "org_mode"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "None"
        case .markdown: "Markdown"
        case .orgMode: "Org-Mode"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "markdown"
        self = ScratchbufFormatMode(rawValue: raw) ?? .markdown
    }
}

public enum ScratchbufFontChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case intelOneMono = "intel_one_mono"
    case sfMono = "sf_mono"
    case sfPro = "sf_pro"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .intelOneMono: "Intel One Mono"
        case .sfMono: "SF Mono"
        case .sfPro: "SF Pro"
        }
    }

    /// Maps current and legacy persisted font identifiers (e.g. legacy `new_york` -> `.sfPro`).
    public static func fromPersistedRawValue(_ raw: String?) -> ScratchbufFontChoice {
        guard let raw else { return .intelOneMono }
        if let direct = ScratchbufFontChoice(rawValue: raw) {
            return direct
        }
        switch raw {
        case "new_york", "newYork":
            return .sfPro
        default:
            return .intelOneMono
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = Self.fromPersistedRawValue(raw)
    }

    #if canImport(UIKit)
    public func uiFont(size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont {
        let base: UIFont
        switch self {
        case .intelOneMono:
            if italic && weight.rawValue >= UIFont.Weight.semibold.rawValue {
                if let italicFont = UIFont(name: "IntelOneMono-Italic", size: size),
                   let desc = italicFont.fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) {
                    base = UIFont(descriptor: desc, size: size)
                } else {
                    base = UIFont(name: "IntelOneMono-Italic", size: size)
                        ?? UIFont(name: "IntelOneMono-Bold", size: size)
                        ?? UIFont.monospacedSystemFont(ofSize: size, weight: weight)
                }
            } else {
                let name: String
                if italic {
                    name = "IntelOneMono-Italic"
                } else if weight.rawValue >= UIFont.Weight.bold.rawValue {
                    name = "IntelOneMono-Bold"
                } else if weight.rawValue >= UIFont.Weight.medium.rawValue {
                    name = "IntelOneMono-Medium"
                } else {
                    name = "IntelOneMono-Regular"
                }
                base = UIFont(name: name, size: size) ?? UIFont.monospacedSystemFont(ofSize: size, weight: weight)
            }
        case .sfMono:
            let mono = UIFont.monospacedSystemFont(ofSize: size, weight: weight)
            if italic {
                var traits: UIFontDescriptor.SymbolicTraits = [.traitItalic]
                if weight.rawValue >= UIFont.Weight.semibold.rawValue {
                    traits.insert(.traitBold)
                }
                if let desc = mono.fontDescriptor.withSymbolicTraits(traits)
                    ?? mono.fontDescriptor.withSymbolicTraits(.traitItalic) {
                    base = UIFont(descriptor: desc, size: size)
                } else {
                    base = mono
                }
            } else {
                base = mono
            }
        case .sfPro:
            let adjustedSize = size + 0.5
            let sys = UIFont.systemFont(ofSize: adjustedSize, weight: weight)
            if italic {
                var traits: UIFontDescriptor.SymbolicTraits = [.traitItalic]
                if weight.rawValue >= UIFont.Weight.semibold.rawValue {
                    traits.insert(.traitBold)
                }
                if let desc = sys.fontDescriptor.withSymbolicTraits(traits)
                    ?? sys.fontDescriptor.withSymbolicTraits(.traitItalic) {
                    base = UIFont(descriptor: desc, size: adjustedSize)
                } else {
                    base = sys
                }
            } else {
                base = sys
            }
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base)
    }

    public func codeUIFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let mono: UIFont
        switch self {
        case .sfMono:
            mono = UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .intelOneMono, .sfPro:
            let name = weight.rawValue >= UIFont.Weight.bold.rawValue
                ? "IntelOneMono-Bold"
                : (weight.rawValue >= UIFont.Weight.medium.rawValue ? "IntelOneMono-Medium" : "IntelOneMono-Regular")
            mono = UIFont(name: name, size: size)
                ?? UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: mono)
    }
    #endif
}

// MARK: - Theme Swatch Metadata & Auto Diagonal Split Helper

/// Resolved swatch metadata for theme selector cards, including light/dark split colors for `.auto`.
public struct ScratchbufThemeSwatchInfo: Sendable, Equatable {
    public let theme: ScratchbufThemeID
    public let isAutoSplit: Bool
    public let bg: Color
    public let fg: Color
    public let accent: Color
    public let ghost: Color
    public let lightBG: Color
    public let darkBG: Color
    public let lightFG: Color
    public let darkFG: Color
    public let lightAccent: Color
    public let darkAccent: Color
    public let lightGhost: Color
    public let darkGhost: Color

    public init(
        theme: ScratchbufThemeID,
        isAutoSplit: Bool,
        bg: Color,
        fg: Color,
        accent: Color,
        ghost: Color,
        lightBG: Color,
        darkBG: Color,
        lightFG: Color,
        darkFG: Color,
        lightAccent: Color,
        darkAccent: Color,
        lightGhost: Color,
        darkGhost: Color
    ) {
        self.theme = theme
        self.isAutoSplit = isAutoSplit
        self.bg = bg
        self.fg = fg
        self.accent = accent
        self.ghost = ghost
        self.lightBG = lightBG
        self.darkBG = darkBG
        self.lightFG = lightFG
        self.darkFG = darkFG
        self.lightAccent = lightAccent
        self.darkAccent = darkAccent
        self.lightGhost = lightGhost
        self.darkGhost = darkGhost
    }
}

/// Provides canonical swatch colors and light/dark diagonal split metadata for `.auto`.
public enum ScratchbufThemeSwatchHelper: Sendable {
    public static func swatchInfo(for theme: ScratchbufThemeID) -> ScratchbufThemeSwatchInfo {
        let light = ScratchbufWidgetPalette.resolve(theme: .daylight, oledBlack: false, isDarkSystem: false, isHighContrast: false)
        let dark = ScratchbufWidgetPalette.resolve(theme: .tokyoNight, oledBlack: false, isDarkSystem: true, isHighContrast: false)

        if theme == .auto {
            return ScratchbufThemeSwatchInfo(
                theme: .auto,
                isAutoSplit: true,
                bg: dark.bg,
                fg: dark.fg,
                accent: dark.accent,
                ghost: dark.ghost,
                lightBG: light.bg,
                darkBG: dark.bg,
                lightFG: light.fg,
                darkFG: dark.fg,
                lightAccent: light.accent,
                darkAccent: dark.accent,
                lightGhost: light.ghost,
                darkGhost: dark.ghost
            )
        }

        let shared = ScratchbufWidgetPalette.resolve(theme: theme, oledBlack: false, isDarkSystem: true, isHighContrast: false)
        return ScratchbufThemeSwatchInfo(
            theme: theme,
            isAutoSplit: false,
            bg: shared.bg,
            fg: shared.fg,
            accent: shared.accent,
            ghost: shared.ghost,
            lightBG: shared.bg,
            darkBG: shared.bg,
            lightFG: shared.fg,
            darkFG: shared.fg,
            lightAccent: shared.accent,
            darkAccent: shared.accent,
            lightGhost: shared.ghost,
            darkGhost: shared.ghost
        )
    }
}

/// Diagonal half-triangle shape used to render the `.auto` Light/Dark split swatch card.
public struct ScratchbufDiagonalSplitTriangle: Shape {
    public let trailingHalf: Bool

    public init(trailingHalf: Bool = true) {
        self.trailingHalf = trailingHalf
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        if trailingHalf {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}

/// Ready-to-use diagonal split background for `.auto` theme swatches (Daylight Paper top-left / Tokyo Night bottom-right).
public struct ScratchbufAutoSwatchSplitBackground: View {
    public let cornerRadius: CGFloat
    public let info: ScratchbufThemeSwatchInfo

    public init(cornerRadius: CGFloat = 12, info: ScratchbufThemeSwatchInfo = ScratchbufThemeSwatchHelper.swatchInfo(for: .auto)) {
        self.cornerRadius = cornerRadius
        self.info = info
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            info.lightBG
            ScratchbufDiagonalSplitTriangle(trailingHalf: true)
                .fill(info.darkBG)
        }
        .clipShape(shape)
    }
}

// MARK: - Semantic Color Palette (WCAG 2.1 AA/AAA Verified, 5 Curated Palettes)

public struct ScratchbufPalette: Sendable, Equatable {
    /// Legacy default line spacing constant (prefer `lineSpacingPoints(forFontSize:)` for scaled typography).
    public static let defaultLineSpacingPoints: CGFloat = 5.5

    /// Proportional editor line spacing scaled cleanly with font size (half-point snapped).
    public static func lineSpacingPoints(forFontSize fontSize: CGFloat) -> CGFloat {
        max(3.5, round(fontSize * 0.32 * 2.0) / 2.0)
    }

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
    // Cached resolved UIColors (zero per-span SwiftUI.Color -> UIColor bridging in hot styling loops)
    public let uiBgCanvas: UIColor
    public let uiBgElevated: UIColor
    public let uiBgCodePill: UIColor
    public let uiBorderSubtle: UIColor
    public let uiFgPrimary: UIColor
    public let uiFgSecondary: UIColor
    public let uiFgSyntaxDim: UIColor
    public let uiAccent: UIColor
    public let uiLink: UIColor
    public let uiCodeInk: UIColor
    public let uiCheckboxDone: UIColor
    public let uiOrgTodoFG: UIColor
    public let uiOrgTodoBG: UIColor
    public let uiOrgDoneFG: UIColor
    public let uiOrgDoneBG: UIColor
    public let uiGhostFG: UIColor
    public let uiGhostBG: UIColor
    public let uiGhostBorder: UIColor
    public let uiDanger: UIColor
    #endif

    public init(
        isDark: Bool,
        isHighContrast: Bool,
        bgCanvas: Color,
        bgElevated: Color,
        bgCodePill: Color,
        borderSubtle: Color,
        fgPrimary: Color,
        fgSecondary: Color,
        fgSyntaxDim: Color,
        accent: Color,
        link: Color,
        codeInk: Color,
        checkboxDone: Color,
        orgTodoFG: Color,
        orgTodoBG: Color,
        orgDoneFG: Color,
        orgDoneBG: Color,
        ghostFG: Color,
        ghostBG: Color,
        ghostBorder: Color,
        danger: Color
    ) {
        self.isDark = isDark
        self.isHighContrast = isHighContrast
        self.bgCanvas = bgCanvas
        self.bgElevated = bgElevated
        self.bgCodePill = bgCodePill
        self.borderSubtle = borderSubtle
        self.fgPrimary = fgPrimary
        self.fgSecondary = fgSecondary
        self.fgSyntaxDim = fgSyntaxDim
        self.accent = accent
        self.link = link
        self.codeInk = codeInk
        self.checkboxDone = checkboxDone
        self.orgTodoFG = orgTodoFG
        self.orgTodoBG = orgTodoBG
        self.orgDoneFG = orgDoneFG
        self.orgDoneBG = orgDoneBG
        self.ghostFG = ghostFG
        self.ghostBG = ghostBG
        self.ghostBorder = ghostBorder
        self.danger = danger

        #if canImport(UIKit)
        self.uiBgCanvas = UIColor(bgCanvas)
        self.uiBgElevated = UIColor(bgElevated)
        self.uiBgCodePill = UIColor(bgCodePill)
        self.uiBorderSubtle = UIColor(borderSubtle)
        self.uiFgPrimary = UIColor(fgPrimary)
        self.uiFgSecondary = UIColor(fgSecondary)
        self.uiFgSyntaxDim = UIColor(fgSyntaxDim)
        self.uiAccent = UIColor(accent)
        self.uiLink = UIColor(link)
        self.uiCodeInk = UIColor(codeInk)
        self.uiCheckboxDone = UIColor(checkboxDone)
        self.uiOrgTodoFG = UIColor(orgTodoFG)
        self.uiOrgTodoBG = UIColor(orgTodoBG)
        self.uiOrgDoneFG = UIColor(orgDoneFG)
        self.uiOrgDoneBG = UIColor(orgDoneBG)
        self.uiGhostFG = UIColor(ghostFG)
        self.uiGhostBG = UIColor(ghostBG)
        self.uiGhostBorder = UIColor(ghostBorder)
        self.uiDanger = UIColor(danger)
        #endif
    }

    public static func == (lhs: ScratchbufPalette, rhs: ScratchbufPalette) -> Bool {
        lhs.isDark == rhs.isDark
            && lhs.isHighContrast == rhs.isHighContrast
            && lhs.bgCanvas == rhs.bgCanvas
            && lhs.bgElevated == rhs.bgElevated
            && lhs.bgCodePill == rhs.bgCodePill
            && lhs.borderSubtle == rhs.borderSubtle
            && lhs.fgPrimary == rhs.fgPrimary
            && lhs.fgSecondary == rhs.fgSecondary
            && lhs.fgSyntaxDim == rhs.fgSyntaxDim
            && lhs.accent == rhs.accent
            && lhs.link == rhs.link
            && lhs.codeInk == rhs.codeInk
            && lhs.checkboxDone == rhs.checkboxDone
            && lhs.orgTodoFG == rhs.orgTodoFG
            && lhs.orgTodoBG == rhs.orgTodoBG
            && lhs.orgDoneFG == rhs.orgDoneFG
            && lhs.orgDoneBG == rhs.orgDoneBG
            && lhs.ghostFG == rhs.ghostFG
            && lhs.ghostBG == rhs.ghostBG
            && lhs.ghostBorder == rhs.ghostBorder
            && lhs.danger == rhs.danger
    }

    public static func resolve(
        theme: ScratchbufThemeID,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        oledBlack: Bool = false
    ) -> ScratchbufPalette {
        let effective: ScratchbufThemeID = switch theme {
        case .auto: colorScheme == .dark ? .tokyoNight : .daylight
        default: theme
        }
        let isHC = contrast == .increased

        let shared = ScratchbufWidgetPalette.resolve(
            theme: effective,
            oledBlack: oledBlack,
            colorScheme: colorScheme,
            contrast: contrast
        )
        let surfaces = ThemeSurfaceSpec.spec(for: effective)
        let dark = shared.isDark

        let elevated = (dark && oledBlack) ? Color(hex: 0x121319) : Color(hex: surfaces.bgElevated)
        let codePill = (dark && oledBlack) ? Color(hex: 0x1A1C26) : Color(hex: surfaces.bgCodePill)
        let border = (dark && oledBlack)
            ? Color.white.opacity(isHC ? 0.32 : 0.14)
            : Color(hex: surfaces.border).opacity(isHC ? 0.95 : 0.65)

        // Polarity-adapted WCAG AA/AAA Amber ghost colors (never low-contrast bright yellow on light paper)
        let gFG = shared.ghost
        let gBG = dark
            ? Color(hex: 0xFBBF24).opacity(0.14)
            : Color(hex: 0xF59E0B).opacity(0.14)
        let gBorder = dark
            ? Color(hex: 0xFBBF24).opacity(0.38)
            : Color(hex: 0xB45309).opacity(0.36)

        return ScratchbufPalette(
            isDark: dark,
            isHighContrast: isHC,
            bgCanvas: shared.bg,
            bgElevated: elevated,
            bgCodePill: codePill,
            borderSubtle: border,
            fgPrimary: shared.fg,
            fgSecondary: shared.muted,
            fgSyntaxDim: Color(hex: isHC ? surfaces.fgSecondaryFallback : surfaces.fgSyntaxDim),
            accent: shared.accent,
            link: Color(hex: dark ? (isHC ? 0x99C0FF : 0x7EB2FF) : (isHC ? 0x0F3F99 : 0x1A4FA8)),
            codeInk: Color(hex: dark ? (isHC ? 0xDEC9FF : 0xCAA9FF) : (isHC ? 0x4C1D95 : 0x5B21B6)),
            checkboxDone: Color(hex: dark ? 0x4ADE80 : 0x046C4E),
            orgTodoFG: Color(hex: dark ? (isHC ? 0xFFB3C1 : 0xFF91A4) : (isHC ? 0x8F1111 : 0xA81616)),
            orgTodoBG: Color(hex: dark ? 0xFB7185 : 0xDC2626).opacity(dark ? 0.16 : 0.11),
            orgDoneFG: Color(hex: dark ? (isHC ? 0x6EE7B7 : 0x4ADE80) : (isHC ? 0x024A33 : 0x046546)),
            orgDoneBG: Color(hex: dark ? 0x34D399 : 0x10B981).opacity(dark ? 0.15 : 0.12),
            ghostFG: gFG,
            ghostBG: gBG,
            ghostBorder: gBorder,
            danger: Color(hex: dark ? (isHC ? 0xFCA5A5 : 0xFF8B8B) : (isHC ? 0x8F1111 : 0xA81616))
        )
    }

    public static func swatchColors(for theme: ScratchbufThemeID) -> (bg: Color, fg: Color, accent: Color, ghost: Color) {
        let info = ScratchbufThemeSwatchHelper.swatchInfo(for: theme)
        return (bg: info.bg, fg: info.fg, accent: info.accent, ghost: info.ghost)
    }
}

private struct ThemeSurfaceSpec: Sendable {
    let bgElevated: UInt32
    let bgCodePill: UInt32
    let border: UInt32
    let fgSecondaryFallback: UInt32
    let fgSyntaxDim: UInt32

    static func spec(for theme: ScratchbufThemeID) -> ThemeSurfaceSpec {
        switch theme {
        case .auto, .tokyoNight:
            ThemeSurfaceSpec(bgElevated: 0x1F202E, bgCodePill: 0x24283B, border: 0x3B4261, fgSecondaryFallback: 0xA6AEC7, fgSyntaxDim: 0x8E97B4)
        case .daylight:
            ThemeSurfaceSpec(bgElevated: 0xF1EFE8, bgCodePill: 0xEAE6DC, border: 0xD6D3CB, fgSecondaryFallback: 0x4E5260, fgSyntaxDim: 0x575B6B)
        case .gruvbox:
            ThemeSurfaceSpec(bgElevated: 0x32302F, bgCodePill: 0x3C3836, border: 0x504945, fgSecondaryFallback: 0xC9BA9E, fgSyntaxDim: 0xAE9F8E)
        case .nord:
            ThemeSurfaceSpec(bgElevated: 0x353C4A, bgCodePill: 0x3B4252, border: 0x4C566A, fgSecondaryFallback: 0xD8DEE9, fgSyntaxDim: 0xA8B5C9)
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

// MARK: - Single-Layer iOS 26 Liquid Glass Surface Helper

public struct ScratchbufGlassSurfaceModifier: ViewModifier {
    let palette: ScratchbufPalette
    let cornerRadius: CGFloat?
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public func body(content: Content) -> some View {
        if let radius = cornerRadius {
            applySurface(to: content, shape: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            applySurface(to: content, shape: Capsule())
        }
    }

    @ViewBuilder
    private func applySurface<S: InsettableShape>(to content: Content, shape: S) -> some View {
        if reduceTransparency || palette.isHighContrast {
            content
                .background(
                    shape
                        .fill(palette.bgElevated)
                        .overlay(shape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
                )
        } else {
            let glass: Glass = interactive ? .regular.interactive() : .regular
            content
                .glassEffect(glass, in: shape)
        }
    }
}

// MARK: - Regular-Width Trailing Sheet Presentation Modifier (iPadOS 27+)

public struct ScratchbufTrailingSheetModifier: ViewModifier {
    let horizontalSizeClass: UserInterfaceSizeClass?

    public init(horizontalSizeClass: UserInterfaceSizeClass?) {
        self.horizontalSizeClass = horizontalSizeClass
    }

    public func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27, *), horizontalSizeClass == .regular {
            content
                .presentationPlacement(.trailing)
                .presentationBackgroundInteraction(.enabled)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// Applies a single-layer iOS 26 `.regular` Liquid Glass surface (Capsule when `cornerRadius == nil`,
    /// continuous RoundedRectangle otherwise), automatically honoring Reduce Transparency and Increase Contrast.
    public func scratchbufGlassSurface(
        palette: ScratchbufPalette,
        cornerRadius: CGFloat? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(ScratchbufGlassSurfaceModifier(palette: palette, cornerRadius: cornerRadius, interactive: interactive))
    }

    /// Docks sheets to the trailing edge ONLY on regular-width screens (iPadOS 27+) while keeping `*scratch*`
    /// interactive underneath, never leaking onto compact iPhones and falling back cleanly on iOS 26.
    /// Pass the parent view's `@Environment(\.horizontalSizeClass)` (iPadOS overrides inner sheet sizeClass to `.compact`).
    public func scratchbufTrailingSheet(horizontalSizeClass: UserInterfaceSizeClass?) -> some View {
        modifier(ScratchbufTrailingSheetModifier(horizontalSizeClass: horizontalSizeClass))
    }
}
