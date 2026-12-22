// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Timeline Provider

struct ScratchbufPreviewEntry: TimelineEntry {
    let date: Date
    let items: [SharedPreviewLine]
    let themeID: ScratchbufThemeID
    let oledBlack: Bool
    let isPrivacyLocked: Bool

    var lines: [String] {
        items.map(\.text)
    }
}

struct ScratchbufPreviewProvider: TimelineProvider {
    func placeholder(in context: Context) -> ScratchbufPreviewEntry {
        let sampleLines = [
            "# Weekend Notes",
            "rent = $1,850",
            "rent + $240 = $2,090",
            "- [ ] Pick up groceries",
        ]
        let sampleItems = sampleLines.enumerated().map { offset, line in
            SharedPreviewLine(lineIndex: offset, rawLine: line)
        }
        return ScratchbufPreviewEntry(
            date: Date(),
            items: sampleItems,
            themeID: .tokyoNight,
            oledBlack: false,
            isPrivacyLocked: false
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (ScratchbufPreviewEntry) -> Void) {
        let entry = loadEntry()
        if context.isPreview && entry.items.isEmpty && !entry.isPrivacyLocked {
            completion(placeholder(in: context))
        } else {
            completion(entry)
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ScratchbufPreviewEntry>) -> Void) {
        let entry = loadEntry()
        completion(Timeline(entries: [entry], policy: .never))
    }

    private func loadEntry() -> ScratchbufPreviewEntry {
        let composed = ScratchbufIPCStore.composedPreviewItems()
        return ScratchbufPreviewEntry(
            date: Date(),
            items: composed.items,
            themeID: composed.themeID,
            oledBlack: composed.oledBlack,
            isPrivacyLocked: composed.isPrivacyLocked
        )
    }
}

// MARK: - Widget View

private struct ScratchbufPreviewWidgetView: View {
    let entry: ScratchbufPreviewEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @ScaledMetric(relativeTo: .title2) private var circularGlyphSize: CGFloat = 24

    private var palette: ScratchbufWidgetPalette {
        ScratchbufWidgetPalette.resolve(
            theme: entry.themeID,
            oledBlack: entry.oledBlack,
            colorScheme: colorScheme,
            contrast: contrast
        )
    }

    private var usesCustomPalette: Bool {
        showsContainerBackground && widgetRenderingMode == .fullColor && !isLuminanceReduced
    }

    private var effectivePrimaryColor: Color {
        usesCustomPalette ? palette.fg : .primary
    }

    private var effectiveMutedColor: Color {
        usesCustomPalette ? palette.muted : .secondary
    }

    private var effectiveAccentColor: Color {
        usesCustomPalette ? palette.accent : .primary
    }

    private var isAccessoryFamily: Bool {
        switch family {
        case .accessoryCircular, .accessoryInline, .accessoryRectangular: true
        default: false
        }
    }

    private var isExtraLargePortrait: Bool {
        if #available(iOS 27, *) {
            return family == .systemExtraLargePortrait
        }
        return false
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Text(";;")
                        .font(.system(size: circularGlyphSize * 0.85, weight: .bold, design: .monospaced))
                        .minimumScaleFactor(0.7)
                        .widgetAccentable()
                        .accessibilityLabel("Open *scratch*")
                }

            case .accessoryInline:
                if entry.isPrivacyLocked {
                    Label("*scratch* Locked", systemImage: "lock.fill")
                } else if let lastLine = entry.lines.last {
                    Label(lastLine, systemImage: "doc.plaintext")
                        .privacySensitive()
                } else {
                    Label("*scratch*", systemImage: "doc.plaintext")
                }

            case .accessoryRectangular:
                AccessoryRectangularContentView(entry: entry)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            default:
                homeScreenBody
            }
        }
        .widgetURL(URL(string: "scratchbuf://open"))
        .containerBackground(for: .widget) {
            if isAccessoryFamily || !usesCustomPalette {
                Color.clear
            } else {
                palette.bg
            }
        }
    }

    private var homeScreenBody: some View {
        HomeScreenWidgetBodyView(
            entry: entry,
            family: family,
            isExtraLargePortrait: isExtraLargePortrait,
            effectivePrimaryColor: effectivePrimaryColor,
            effectiveMutedColor: effectiveMutedColor,
            effectiveAccentColor: effectiveAccentColor
        )
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

private struct AccessoryRectangularContentView: View {
    let entry: ScratchbufPreviewEntry

    @ScaledMetric(relativeTo: .caption2) private var accessoryLineSize: CGFloat = 11

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("*scratch*")
                .font(.system(size: accessoryLineSize, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .widgetAccentable()
            if entry.isPrivacyLocked {
                Label("*scratch* Locked", systemImage: "lock.fill")
                    .font(.system(size: accessoryLineSize, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Group {
                    if entry.lines.isEmpty {
                        Text("Tap to jot a note…")
                            .font(.system(size: accessoryLineSize, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        ForEach(Array(entry.lines.suffix(2).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: accessoryLineSize, design: .monospaced))
                                .monospacedDigit()
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HomeScreenWidgetBodyView: View {
    let entry: ScratchbufPreviewEntry
    let family: WidgetFamily
    let isExtraLargePortrait: Bool
    let effectivePrimaryColor: Color
    let effectiveMutedColor: Color
    let effectiveAccentColor: Color

    @ScaledMetric(relativeTo: .caption) private var headerSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) private var headerSizeXL: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var smallLineSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption) private var regularLineSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .caption) private var checkboxIconSize: CGFloat = 12

    private var supportsInteractiveCheckboxes: Bool {
        family == .systemMedium || family == .systemLarge || isExtraLargePortrait
    }

    private var defaultMaxVisibleLines: Int {
        if isExtraLargePortrait {
            return 18
        }
        switch family {
        case .systemSmall: return 4
        case .systemMedium: return 5
        case .systemLarge: return 12
        default: return 3
        }
    }

    private var hasVisibleInteractiveCheckboxes: Bool {
        supportsInteractiveCheckboxes
            && entry.items.suffix(defaultMaxVisibleLines).contains { $0.checkboxState != nil }
    }

    private var maxVisibleLines: Int {
        guard hasVisibleInteractiveCheckboxes else {
            return defaultMaxVisibleLines
        }
        if isExtraLargePortrait {
            return 15
        }
        switch family {
        case .systemMedium: return 4
        case .systemLarge: return 10
        default: return defaultMaxVisibleLines
        }
    }

    private var latestVisibleItems: [SharedPreviewLine] {
        Array(entry.items.suffix(maxVisibleLines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isExtraLargePortrait ? 8 : 6) {
            Text("*scratch*")
                .font(.system(size: isExtraLargePortrait ? headerSizeXL : headerSize, weight: .bold, design: .monospaced))
                .foregroundStyle(effectiveAccentColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .widgetAccentable()

            if entry.isPrivacyLocked {
                Spacer(minLength: 0)
                VStack(alignment: .center, spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: isExtraLargePortrait ? headerSizeXL + 4 : headerSize + 4, weight: .semibold))
                        .foregroundStyle(effectiveAccentColor)
                        .widgetAccentable()
                    Text("*scratch* Locked")
                        .font(.system(size: isExtraLargePortrait ? headerSizeXL : headerSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(effectiveMutedColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else if entry.items.isEmpty {
                Spacer(minLength: 0)
                Text("Tap to open *scratch*…")
                    .font(.system(size: isExtraLargePortrait ? headerSizeXL : headerSize, design: .monospaced))
                    .foregroundStyle(effectiveMutedColor)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: isExtraLargePortrait ? 5 : 3) {
                    ForEach(latestVisibleItems) { item in
                        if supportsInteractiveCheckboxes, let checked = item.checkboxState {
                            checkboxRow(for: item, checked: checked)
                        } else {
                            let isHeading = isHeadingLine(item.text)
                            Text(item.text)
                                .font(.system(size: family == .systemSmall ? smallLineSize : regularLineSize, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(isHeading ? effectiveAccentColor : effectivePrimaryColor)
                                .widgetAccentable(isHeading)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .privacySensitive()
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, isExtraLargePortrait ? 2 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func checkboxRow(for item: SharedPreviewLine, checked: Bool) -> some View {
        let taskText = ScratchbufCodec.strippedCheckboxText(item.text)
        Button(
            intent: ToggleScratchCheckboxIntent(
                lineIndex: item.lineIndex,
                lineHash: item.lineHash,
                targetChecked: !checked
            )
        ) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: checkboxIconSize, weight: .medium))
                    .foregroundStyle(checked ? effectiveAccentColor : effectiveMutedColor)
                    .widgetAccentable()
                Text(taskText.isEmpty ? " " : taskText)
                    .font(.system(size: regularLineSize, design: .monospaced))
                    .monospacedDigit()
                    .strikethrough(checked)
                    .foregroundStyle(checked ? effectiveMutedColor : effectivePrimaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(taskText.isEmpty ? "Checkbox" : taskText)
        .accessibilityValue(checked ? "Checked" : "Unchecked")
    }

    private func isHeadingLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("#") || trimmed.hasPrefix("*")
    }
}

// MARK: - Widget Configuration

struct ScratchbufPreviewWidget: Widget {
    static let kind = ScratchbufBranding.previewWidgetKind

    private static var supportedFamilies: [WidgetFamily] {
        var families: [WidgetFamily] = [
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryInline,
            .accessoryRectangular,
        ]
        if #available(iOS 27, *) {
            families.append(.systemExtraLargePortrait)
        }
        return families
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: ScratchbufPreviewProvider()) { entry in
            ScratchbufPreviewWidgetView(entry: entry)
        }
        .configurationDisplayName("*scratch* Buffer")
        .description("Glance at the latest lines of your persistent *scratch* buffer and jump right back in.")
        .supportedFamilies(Self.supportedFamilies)
    }
}
