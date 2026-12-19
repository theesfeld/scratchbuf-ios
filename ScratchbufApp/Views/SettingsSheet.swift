// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI

public struct SettingsSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette
    let onOpenArchives: @MainActor () -> Void
    let onLinkSyncFile: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var themeColumns: [GridItem] {
        let minWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 160 : 104
        return [GridItem(.adaptive(minimum: minWidth), spacing: 10)]
    }

    private var isLightThemeSelected: Bool {
        preferences.themeID == .daylight || preferences.themeID == .solarizedLight
    }

    public var body: some View {
        NavigationStack {
            List {
                // Section 1: Writing Modes
                Section {
                    adaptiveChoiceRow(title: "Formatting") {
                        Picker("Formatting", selection: $preferences.formatMode) {
                            ForEach(ScratchbufFormatMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    Toggle("Inline '=' Ghost Math", isOn: $preferences.ghostMathEnabled)
                        .listRowBackground(palette.bgElevated)

                    if preferences.ghostMathEnabled {
                        Picker("Ghost Answer Color", selection: $preferences.ghostColor) {
                            ForEach(ScratchbufGhostColor.allCases) { color in
                                Text(color.displayName).tag(color)
                            }
                        }
                        .listRowBackground(palette.bgElevated)

                        adaptiveChoiceRow(title: "Thousands Grouping") {
                            Picker("Thousands Grouping", selection: $preferences.thousandsSep) {
                                ForEach(ScratchbufThousandsSep.allCases) { sep in
                                    Text(sep.displayName).tag(sep)
                                }
                            }
                        }
                        .listRowBackground(palette.bgElevated)
                    }
                } header: {
                    Text("Writing Modes")
                } footer: {
                    Text("Choose one formatting mode: None (raw plain text), Markdown (default), or Org-Mode (* heading folding, Collapse/Expand All, and task states). Offline currency reference rates: \(ScratchbufBranding.offlineFXDate).")
                }

                // Section 2: Appearance & Typography
                Section("Appearance & Typography") {
                    LazyVGrid(columns: themeColumns, spacing: 10) {
                        ForEach(ScratchbufThemeID.allCases) { theme in
                            themeSwatchCard(theme)
                        }
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(palette.bgElevated)

                    if !isLightThemeSelected {
                        Toggle("Pure-Black OLED Mode", isOn: $preferences.oledBlack)
                            .listRowBackground(palette.bgElevated)
                    }

                    adaptiveChoiceRow(title: "Liquid Glass Finish") {
                        Picker("Liquid Glass Finish", selection: $preferences.glassFinish) {
                            ForEach(ScratchbufGlassFinish.allCases) { finish in
                                Text(finish.displayName).tag(finish)
                            }
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    Picker("Font", selection: $preferences.fontChoice) {
                        ForEach(ScratchbufFontChoice.allCases) { font in
                            Text(font.displayName).tag(font)
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Font Size") {
                            Text("\(Int(preferences.fontSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(palette.fgSecondary)
                        }
                        Slider(value: $preferences.fontSize, in: 13...24, step: 1) {
                            Text("Font Size")
                        }
                        .accessibilityValue("\(Int(preferences.fontSize)) points")
                    }
                    .listRowBackground(palette.bgElevated)

                    adaptiveChoiceRow(title: "Line Spacing") {
                        Picker("Line Spacing", selection: $preferences.lineSpacing) {
                            ForEach(ScratchbufLineSpacing.allCases) { sp in
                                Text(sp.displayName).tag(sp)
                            }
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    Toggle("Match App Icon to Theme", isOn: $preferences.matchIconToTheme)
                        .listRowBackground(palette.bgElevated)
                }

                // Section 3: Feedback, Storage & Optional Sync
                Section {
                    Toggle("Haptic Feedback", isOn: $preferences.hapticsEnabled)
                        .listRowBackground(palette.bgElevated)

                    adaptiveChoiceRow(title: "Action Acoustics") {
                        Picker("Action Acoustics", selection: $preferences.keyAcoustics) {
                            ForEach(ScratchbufKeyAcoustics.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                    }
                    .listRowBackground(palette.bgElevated)

                    Toggle("iCloud / Files Sync", isOn: $preferences.icloudSyncEnabled)
                        .listRowBackground(palette.bgElevated)

                    if preferences.icloudSyncEnabled {
                        Button {
                            onLinkSyncFile()
                        } label: {
                            LabeledContent {
                                Text(store.syncState.linkedFilename ?? "Choose File…")
                                    .foregroundStyle(palette.fgSecondary)
                            } label: {
                                Label("Linked Sync File", systemImage: "icloud")
                            }
                        }
                        .listRowBackground(palette.bgElevated)

                        if store.syncState.bookmarkDataBase64 != nil {
                            if let errMsg = store.syncState.lastErrorMessage, !errMsg.isEmpty {
                                Text(errMsg)
                                    .font(.caption)
                                    .foregroundStyle(palette.danger)
                                    .listRowBackground(palette.bgElevated)
                            }

                            Button("Sync Now") {
                                store.syncWithLinkedFile(preferences: preferences)
                            }
                            .listRowBackground(palette.bgElevated)

                            Button("Unlink Sync File", role: .destructive) {
                                store.unlinkSyncFile()
                            }
                            .listRowBackground(palette.bgElevated)
                        }
                    }

                    Button {
                        onOpenArchives()
                    } label: {
                        LabeledContent {
                            Text("\(store.archiveStore.snapshots.count) / \(ScratchbufBranding.maxArchives)")
                                .monospacedDigit()
                                .foregroundStyle(palette.fgSecondary)
                        } label: {
                            Label("Archive Snapshots", systemImage: "archivebox")
                        }
                    }
                    .listRowBackground(palette.bgElevated)
                } header: {
                    Text("Storage, Sync & Feedback")
                } footer: {
                    Text("iCloud / Files Sync is off by default — *scratch* is stored locally on this device and always persists across launches. Turn sync on to link a .txt, .md, or .org file in iCloud Drive or Files.")
                }

                // Footer Copyleft attribution (vector symbol, zero tofu)
                Section {
                    VStack(spacing: 4) {
                        CopyleftNoticeRow(font: .caption2, color: palette.fgSecondary)
                        Text(ScratchbufBranding.licenseName)
                            .font(.caption2)
                            .foregroundStyle(palette.fgSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.bgCanvas)
            .navigationTitle("Appearance & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    @ViewBuilder
    private func adaptiveChoiceRow<Content: View>(title: String, @ViewBuilder picker: () -> Content) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            picker()
                .pickerStyle(.menu)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(palette.fgPrimary)
                picker()
                    .pickerStyle(.segmented)
                    .labelsHidden()
            }
            .padding(.vertical, 2)
        }
    }

    private func themeSwatchCard(_ theme: ScratchbufThemeID) -> some View {
        let swatch = ScratchbufPalette.swatchColors(for: theme)
        let isSelected = preferences.themeID == theme
        return Button {
            haptics.subtleTap()
            preferences.themeID = theme
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Circle().fill(swatch.accent).frame(width: 8, height: 8)
                    Circle().fill(swatch.ghost).frame(width: 8, height: 8)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(swatch.accent)
                    }
                }
                Text("5+5= 10")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(swatch.ghost)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(theme.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(swatch.fg)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(swatch.bg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? swatch.accent : palette.borderSubtle, lineWidth: isSelected ? 2 : 0.75)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.displayName) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
