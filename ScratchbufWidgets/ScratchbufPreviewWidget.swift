// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI
import WidgetKit

// MARK: - Widget Palette Helper

private struct WidgetThemeColors {
    let background: Color
    let text: Color
    let secondary: Color
    let accent: Color
    let ghost: Color
    let isDark: Bool

    static func resolve(_ id: ScratchbufThemeID, oledBlack: Bool, scheme: ColorScheme) -> WidgetThemeColors {
        let effective: ScratchbufThemeID = (id == .auto) ? (scheme == .dark ? .tokyoNight : .daylight) : id
        switch effective {
        case .daylight:
            return WidgetThemeColors(
                background: Color(red: 0.980, green: 0.976, blue: 0.961),
                text: Color(red: 0.118, green: 0.125, blue: 0.141),
                secondary: Color(red: 0.357, green: 0.376, blue: 0.431),
                accent: Color(red: 0.059, green: 0.388, blue: 0.722),
                ghost: Color(red: 0.678, green: 0.376, blue: 0.0),
                isDark: false
            )
        case .solarizedLight:
            return WidgetThemeColors(
                background: Color(red: 0.992, green: 0.965, blue: 0.890),
                text: Color(red: 0.027, green: 0.212, blue: 0.259),
                secondary: Color(red: 0.345, green: 0.431, blue: 0.459),
                accent: Color(red: 0.149, green: 0.545, blue: 0.824),
                ghost: Color(red: 0.710, green: 0.537, blue: 0.0),
                isDark: false
            )
        case .catppuccin:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.118, green: 0.118, blue: 0.180),
                text: Color(red: 0.804, green: 0.839, blue: 0.957),
                secondary: Color(red: 0.651, green: 0.678, blue: 0.784),
                accent: Color(red: 0.537, green: 0.706, blue: 0.980),
                ghost: Color(red: 0.976, green: 0.886, blue: 0.686),
                isDark: true
            )
        case .gruvbox:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.157, green: 0.157, blue: 0.157),
                text: Color(red: 0.922, green: 0.859, blue: 0.698),
                secondary: Color(red: 0.659, green: 0.600, blue: 0.518),
                accent: Color(red: 0.514, green: 0.647, blue: 0.596),
                ghost: Color(red: 0.980, green: 0.741, blue: 0.184),
                isDark: true
            )
        case .nord:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.180, green: 0.204, blue: 0.251),
                text: Color(red: 0.925, green: 0.937, blue: 0.957),
                secondary: Color(red: 0.565, green: 0.631, blue: 0.718),
                accent: Color(red: 0.533, green: 0.753, blue: 0.816),
                ghost: Color(red: 0.922, green: 0.796, blue: 0.545),
                isDark: true
            )
        case .dracula:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.157, green: 0.165, blue: 0.212),
                text: Color(red: 0.973, green: 0.973, blue: 0.949),
                secondary: Color(red: 0.620, green: 0.659, blue: 0.796),
                accent: Color(red: 0.741, green: 0.576, blue: 0.976),
                ghost: Color(red: 0.945, green: 0.980, blue: 0.549),
                isDark: true
            )
        case .solarizedDark:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.0, green: 0.169, blue: 0.212),
                text: Color(red: 0.576, green: 0.631, blue: 0.631),
                secondary: Color(red: 0.396, green: 0.482, blue: 0.514),
                accent: Color(red: 0.149, green: 0.545, blue: 0.824),
                ghost: Color(red: 0.710, green: 0.537, blue: 0.0),
                isDark: true
            )
        case .tokyoNight, .auto:
            return WidgetThemeColors(
                background: oledBlack ? .black : Color(red: 0.102, green: 0.106, blue: 0.149),
                text: Color(red: 0.753, green: 0.792, blue: 0.961),
                secondary: Color(red: 0.478, green: 0.518, blue: 0.678),
                accent: Color(red: 0.478, green: 0.635, blue: 0.969),
                ghost: Color(red: 0.878, green: 0.686, blue: 0.408),
                isDark: true
            )
        }
    }
}

private extension Font {
    static func scratchWidgetMono(size: CGFloat, weight: Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "IntelOneMono-Bold"
        case .medium, .semibold: name = "IntelOneMono-Medium"
        default: name = "IntelOneMono-Regular"
        }
        return .custom(name, size: size)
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

    private var palette: WidgetThemeColors {
        WidgetThemeColors.resolve(entry.themeID, oledBlack: entry.oledBlack, scheme: colorScheme)
    }

    private var visibleLineCount: Int {
        switch family {
        case .systemSmall: return 5
        case .systemMedium: return 6
        case .systemLarge: return 14
        case .accessoryRectangular: return 2
        default: return 3
        }
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Text("*")
                    .font(.scratchWidgetMono(size: 24, weight: .bold))
            }
            .widgetURL(URL(string: "scratchbuf://open"))

        case .accessoryInline:
            Label(entry.pinned ?? entry.lines.first ?? "*scratch*", systemImage: "asterisk")
                .widgetURL(URL(string: "scratchbuf://open"))

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text("*scratch*")
                    .font(.scratchWidgetMono(size: 11, weight: .bold))
                if entry.lines.isEmpty {
                    Text("Tap to jot a note…")
                        .font(.scratchWidgetMono(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(entry.lines.prefix(2).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.scratchWidgetMono(size: 11))
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(URL(string: "scratchbuf://open"))

        default:
            homeScreenBody
                .widgetURL(URL(string: "scratchbuf://open"))
        }
    }

    private var homeScreenBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("*scratch*")
                    .font(.scratchWidgetMono(size: 12, weight: .bold))
                    .foregroundStyle(palette.accent)
                Spacer(minLength: 4)
                if entry.pinned != nil {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.ghost)
                }
            }

            if entry.lines.isEmpty {
                Spacer(minLength: 0)
                Text("Tap to open *scratch*…")
                    .font(.scratchWidgetMono(size: 12))
                    .foregroundStyle(palette.secondary)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(entry.lines.prefix(visibleLineCount).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.scratchWidgetMono(size: family == .systemSmall ? 11.5 : 12.5))
                            .foregroundStyle(lineColor(for: line))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            palette.background
        }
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
