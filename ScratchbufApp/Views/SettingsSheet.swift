// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI

public struct SettingsSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette
    let onOpenArchives: () -> Void
    let onLinkSyncFile: () -> Void

    @Environment(\.dismiss) private var dismiss

    private let themeColumns = [GridItem(.adaptive(minimum: 100), spacing: 10)]

    public var body: some View {
        NavigationStack {
            List {
                // Section 1: Writing Modes
                Section {
                    Toggle("Markdown Formatting", isOn: $preferences.markdownEnabled)
                    Toggle("Org-Mode (Folding & Task States)", isOn: $preferences.orgModeEnabled)
                    Toggle("Inline '=' Ghost Math", isOn: $preferences.ghostMathEnabled)

                    if preferences.ghostMathEnabled {
                        Picker("Ghost Answer Color", selection: $preferences.ghostColor) {
                            ForEach(ScratchbufGhostColor.allCases) { color in
                                Text(color.displayName).tag(color)
                            }
                        }
                        Picker("Thousands Grouping", selection: $preferences.thousandsSep) {
                            ForEach(ScratchbufThousandsSep.allCases) { sep in
                                Text(sep.displayName).tag(sep)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    Text("Writing Modes")
                } footer: {
                    Text("Markdown is on by default for subtle plain-text styling. Turn Org-Mode on to unlock * heading folding, Collapse/Expand All, and task checkboxes. Offline currency reference rates snapshot: \(ScratchbufBranding.offlineFXDate).")
                }

                // Section 2: Appearance & Typography
                Section("Appearance & Typography") {
                    LazyVGrid(columns: themeColumns, spacing: 10) {
                        ForEach(ScratchbufThemeID.allCases) { theme in
                            themeSwatchCard(theme)
                        }
                    }
                    .padding(.vertical, 6)

                    Toggle("Pure-Black OLED Mode", isOn: $preferences.oledBlack)

                    Picker("Liquid Glass Finish", selection: $preferences.glassFinish) {
                        ForEach(ScratchbufGlassFinish.allCases) { finish in
                            Text(finish.displayName).tag(finish)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Font", selection: $preferences.fontChoice) {
                        ForEach(ScratchbufFontChoice.allCases) { font in
                            Text(font.displayName).tag(font)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Font Size")
                            Spacer()
                            Text("\(Int(preferences.fontSize)) pt")
                                .monospacedDigit()
                                .foregroundStyle(palette.fgSecondary)
                        }
                        Slider(value: $preferences.fontSize, in: 13...24, step: 1)
                    }

                    Picker("Line Spacing", selection: $preferences.lineSpacing) {
                        ForEach(ScratchbufLineSpacing.allCases) { sp in
                            Text(sp.displayName).tag(sp)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("Match App Icon to Theme", isOn: $preferences.matchIconToTheme)
                }

                // Section 3: Pasting, Feedback & Sync
                Section {
                    Toggle("Strip Rich HTML on Paste", isOn: $preferences.stripRichHTMLOnPaste)
                    Toggle("Haptic Feedback", isOn: $preferences.hapticsEnabled)

                    Picker("Key Acoustics", selection: $preferences.keyAcoustics) {
                        ForEach(ScratchbufKeyAcoustics.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("iCloud / Files Sync", isOn: $preferences.icloudSyncEnabled)

                    if preferences.icloudSyncEnabled {
                        Button {
                            onLinkSyncFile()
                        } label: {
                            HStack {
                                Label("Linked Sync File", systemImage: "icloud")
                                Spacer()
                                Text(store.syncState.linkedFilename ?? "Choose File…")
                                    .foregroundStyle(palette.fgSecondary)
                            }
                        }

                        if store.syncState.status == .active || store.syncState.status == .conflictResolved {
                            Button("Sync Now") {
                                store.syncWithLinkedFile(preferences: preferences)
                            }
                            Button("Unlink Sync File", role: .destructive) {
                                store.unlinkSyncFile()
                            }
                        }
                    }

                    Button {
                        onOpenArchives()
                    } label: {
                        HStack {
                            Label("Archive Snapshots", systemImage: "archivebox")
                            Spacer()
                            Text("\(store.archiveStore.snapshots.count) / \(ScratchbufBranding.maxArchives)")
                                .monospacedDigit()
                                .foregroundStyle(palette.fgSecondary)
                        }
                    }
                } header: {
                    Text("Pasting, Storage & Sync")
                } footer: {
                    Text("iCloud / Files Sync is off by default — *scratch* is stored locally on this device and always persists across launches. Turn sync on to link a .txt, .md, or .org file in iCloud Drive or Files.")
                }

                // Footer Copyleft attribution (vector symbol, zero tofu)
                Section {
                    VStack(spacing: 4) {
                        CopyleftNoticeRow(font: .caption2, color: palette.fgSecondary)
                        Text(ScratchbufBranding.licenseName)
                            .font(.caption2)
                            .foregroundStyle(palette.fgSyntaxDim)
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
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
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
                Text(theme.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(swatch.fg)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        .accessibilityLabel("\(theme.displayName) theme\(isSelected ? ", selected" : "")")
    }
}
