// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
import WidgetKit

// MARK: - Timeline Provider

struct ScratchbufPreviewEntry: TimelineEntry {
    let date: Date
    let lines: [String]
    let themeID: ScratchbufThemeID
    let oledBlack: Bool
}

struct ScratchbufPreviewProvider: TimelineProvider {
    func placeholder(in context: Context) -> ScratchbufPreviewEntry {
        ScratchbufPreviewEntry(
            date: Date(),
            lines: [
                "# Weekend Notes",
                "rent = $1,850",
                "rent + $240 = $2,090",
                "- [ ] Pick up groceries",
            ],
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

    private var palette: ScratchbufWidgetPalette {
        ScratchbufWidgetPalette.resolve(
            theme: entry.themeID,
            oledBlack: entry.oledBlack,
            colorScheme: colorScheme,
            contrast: contrast
        )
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

    private var latestVisibleLines: [String] {
        Array(entry.lines.suffix(visibleLineCount))
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Text("*")
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                }
                .dynamicTypeSize(.xSmall ... .large)

            case .accessoryInline:
                Label(entry.lines.last ?? "*scratch*", systemImage: "asterisk")
                    .dynamicTypeSize(.xSmall ... .large)

            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text("*scratch*")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .widgetAccentable()
                    if entry.lines.isEmpty {
                        Text("Tap to jot a note…")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        ForEach(Array(entry.lines.suffix(2).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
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
                palette.bg
            }
        }
    }

    private var homeScreenBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("*scratch*")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .widgetAccentable()

            if entry.lines.isEmpty {
                Spacer(minLength: 0)
                Text("Tap to open *scratch*…")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.muted)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(latestVisibleLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: family == .systemSmall ? 11.5 : 12.5, design: .monospaced))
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
        return palette.fg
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
        .description("Glance at the latest lines of your persistent *scratch* buffer and jump right back in.")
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
