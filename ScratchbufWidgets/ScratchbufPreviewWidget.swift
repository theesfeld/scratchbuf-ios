// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
import WidgetKit

// MARK: - WCAG 2.1 AA Verified Widget Palette Helper

private struct WidgetThemeColors {
    let background: Color
    let text: Color
    let secondary: Color
    let accent: Color
    let ghost: Color
    let isDark: Bool

    static func resolve(
        _ id: ScratchbufThemeID,
        oledBlack: Bool,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast
    ) -> WidgetThemeColors {
        let effective: ScratchbufThemeID = (id == .auto) ? (scheme == .dark ? .tokyoNight : .daylight) : id
        let isHC = contrast == .increased
        switch effective {
        case .daylight:
            return WidgetThemeColors(
                background: Color(red: 0.980, green: 0.976, blue: 0.961),
                text: Color(red: 0.110, green: 0.114, blue: 0.133),
                secondary: isHC ? Color(red: 0.110, green: 0.114, blue: 0.133) : Color(red: 0.306, green: 0.322, blue: 0.376),
                accent: isHC ? Color(red: 0.082, green: 0.231, blue: 0.659) : Color(red: 0.114, green: 0.306, blue: 0.847),
                ghost: isHC ? Color(red: 0.431, green: 0.208, blue: 0.0) : Color(red: 0.541, green: 0.263, blue: 0.0),
                isDark: false
            )
        case .solarizedLight:
            return WidgetThemeColors(
                background: Color(red: 0.992, green: 0.965, blue: 0.890),
                text: Color(red: 0.027, green: 0.212, blue: 0.259),
                secondary: isHC ? Color(red: 0.027, green: 0.212, blue: 0.259) : Color(red: 0.278, green: 0.365, blue: 0.392),
                accent: isHC ? Color(red: 0.051, green: 0.267, blue: 0.439) : Color(red: 0.078, green: 0.369, blue: 0.600),
                ghost: isHC ? Color(red: 0.431, green: 0.208, blue: 0.0) : Color(red: 0.541, green: 0.263, blue: 0.0),
                isDark: false
            )
        case .catppuccin:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.118, green: 0.118, blue: 0.180),
                text: Color(red: 0.804, green: 0.839, blue: 0.957),
                secondary: Color(red: 0.706, green: 0.733, blue: 0.878),
                accent: Color(red: 0.537, green: 0.706, blue: 0.980),
                ghost: Color(red: 0.984, green: 0.749, blue: 0.141),
                isDark: true
            )
        case .gruvbox:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.157, green: 0.157, blue: 0.157),
                text: Color(red: 0.922, green: 0.859, blue: 0.698),
                secondary: Color(red: 0.788, green: 0.729, blue: 0.620),
                accent: Color(red: 0.604, green: 0.757, blue: 0.698),
                ghost: Color(red: 0.984, green: 0.749, blue: 0.141),
                isDark: true
            )
        case .nord:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.180, green: 0.204, blue: 0.251),
                text: Color(red: 0.925, green: 0.937, blue: 0.957),
                secondary: Color(red: 0.847, green: 0.871, blue: 0.914),
                accent: Color(red: 0.596, green: 0.824, blue: 0.890),
                ghost: Color(red: 0.984, green: 0.749, blue: 0.141),
                isDark: true
            )
        case .dracula:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.157, green: 0.165, blue: 0.212),
                text: Color(red: 0.973, green: 0.973, blue: 0.949),
                secondary: Color(red: 0.784, green: 0.784, blue: 0.875),
                accent: Color(red: 0.780, green: 0.635, blue: 1.0),
                ghost: Color(red: 0.984, green: 0.749, blue: 0.141),
                isDark: true
            )
        case .solarizedDark:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.0, green: 0.169, blue: 0.212),
                text: Color(red: 0.918, green: 0.902, blue: 0.851),
                secondary: Color(red: 0.651, green: 0.710, blue: 0.710),
                accent: Color(red: 0.294, green: 0.698, blue: 0.949),
                ghost: Color(red: 0.984, green: 0.749, blue: 0.141),
                isDark: true
            )
        case .tokyoNight, .auto:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.086, green: 0.086, blue: 0.118),
                text: Color(red: 0.894, green: 0.910, blue: 0.961),
                secondary: Color(red: 0.651, green: 0.682, blue: 0.780),
                accent: Color(red: 0.510, green: 0.667, blue: 1.0),
                ghost: Color(red: 0.984, green: 0.749, blue: 0.141),
                isDark: true
            )
        }
    }
}

private extension Font {
    static func scratchWidgetMono(size: CGFloat, weight: Weight = .regular, relativeTo style: TextStyle = .footnote) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "IntelOneMono-Bold"
        case .medium, .semibold: name = "IntelOneMono-Medium"
        default: name = "IntelOneMono-Regular"
        }
        return .custom(name, size: size, relativeTo: style)
    }
}

// MARK: - Timeline Provider

struct ScratchbufPreviewEntry: TimelineEntry {
    let date: Date
    let lines: [String]
    let pinned: String?
    let themeID: ScratchbufThemeID
    let oledBlack: Bool
}

struct ScratchbufPreviewProvider: TimelineProvider {
    func placeholder(in context: Context) -> ScratchbufPreviewEntry {
        ScratchbufPreviewEntry(
            date: Date(),
            lines: [
                "# Weekend Notes",
                "rent = 1850",
                "rent + 240 = 2,090",
                "- [ ] Pick up groceries",
            ],
            pinned: nil,
            themeID: .tokyoNight,
            oledBlack: false
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (ScratchbufPreviewEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ScratchbufPreviewEntry>) -> Void) {
        let entry = loadEntry()
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func loadEntry() -> ScratchbufPreviewEntry {
        let composed = ScratchbufKeychainStore.composedPreviewLines()
        return ScratchbufPreviewEntry(
            date: Date(),
            lines: composed.lines,
            pinned: composed.pinned,
            themeID: composed.themeID,
            oledBlack: composed.oledBlack
        )
    }
}

// MARK: - Widget View

private struct ScratchbufPreviewWidgetView: View {
    let entry: ScratchbufPreviewEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var palette: WidgetThemeColors {
        WidgetThemeColors.resolve(entry.themeID, oledBlack: entry.oledBlack, scheme: colorScheme, contrast: contrast)
    }

    private var isAccessoryFamily: Bool {
        switch family {
        case .accessoryCircular, .accessoryInline, .accessoryRectangular: true
        default: false
        }
    }

    private var visibleLineCount: Int {
        switch family {
        case .systemSmall: return 4
        case .systemMedium: return 5
        case .systemLarge: return 12
        case .accessoryRectangular: return 2
        default: return 3
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Text("*")
                        .font(.scratchWidgetMono(size: 24, weight: .bold, relativeTo: .title2))
                }
                .dynamicTypeSize(.xSmall ... .large)

            case .accessoryInline:
                Label(entry.pinned ?? entry.lines.first ?? "*scratch*", systemImage: "asterisk")
                    .dynamicTypeSize(.xSmall ... .large)

            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text("*scratch*")
                        .font(.scratchWidgetMono(size: 11, weight: .bold, relativeTo: .caption2))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .widgetAccentable()
                    if entry.lines.isEmpty {
                        Text("Tap to jot a note…")
                            .font(.scratchWidgetMono(size: 11, relativeTo: .caption2))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        ForEach(Array(entry.lines.prefix(2).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.scratchWidgetMono(size: 11, relativeTo: .caption2))
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .dynamicTypeSize(.xSmall ... .large)

            default:
                homeScreenBody
            }
        }
        .widgetURL(URL(string: "scratchbuf://open"))
        .containerBackground(for: .widget) {
            if isAccessoryFamily {
                Color.clear
            } else {
                palette.background
            }
        }
    }

    private var homeScreenBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("*scratch*")
                    .font(.scratchWidgetMono(size: 12, weight: .bold, relativeTo: .caption))
                    .foregroundStyle(palette.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .widgetAccentable()
                Spacer(minLength: 4)
                if entry.pinned != nil {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.ghost)
                        .widgetAccentable()
                }
            }

            if entry.lines.isEmpty {
                Spacer(minLength: 0)
                Text("Tap to open *scratch*…")
                    .font(.scratchWidgetMono(size: 12, relativeTo: .caption))
                    .foregroundStyle(palette.secondary)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(entry.lines.prefix(visibleLineCount).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.scratchWidgetMono(size: family == .systemSmall ? 11.5 : 12.5, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(lineColor(for: line))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(.xSmall ... .accessibility1)
    }

    private func lineColor(for line: String) -> Color {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#") || trimmed.hasPrefix("*") {
            return palette.accent
        }
        if trimmed.contains("=") {
            return palette.ghost
        }
        return palette.text
    }
}

// MARK: - Widget Configuration

struct ScratchbufPreviewWidget: Widget {
    static let kind = "com.theesfeld.scratchbuf.preview"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ScratchbufPreviewProvider()) { entry in
            ScratchbufPreviewWidgetView(entry: entry)
        }
        .configurationDisplayName("*scratch* Buffer")
        .description("Glance at the top of your persistent *scratch* buffer and jump right back in.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryInline,
            .accessoryRectangular,
        ])
    }
}
