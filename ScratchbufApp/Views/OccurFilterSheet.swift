// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Emacs `Occur`-inspired zero-chrome modal sheet that lists all lines matching a search
/// query and/or semantic filter chip (`Open [ ]`, `URLs`, `Math`), with tap-to-jump and
/// one-tap copy of all matching lines.
public struct OccurFilterSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var selectedChip: OccurFilterChip?

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        haptics: HapticsEngine,
        palette: ScratchbufPalette
    ) {
        self.store = store
        self.preferences = preferences
        self.haptics = haptics
        self.palette = palette
    }

    private var matches: [OccurLineMatch] {
        ScratchbufBufferTools.occurMatches(
            in: store.bufferText,
            query: query,
            chip: selectedChip,
            analysis: store.analysis
        )
    }

    public var body: some View {
        let currentMatches = matches
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        NavigationStack {
            VStack(spacing: 0) {
                chipBar

                if currentMatches.isEmpty {
                    Group {
                        if selectedChip == nil && !trimmedQuery.isEmpty {
                            ContentUnavailableView.search(text: query)
                        } else {
                            ContentUnavailableView(
                                "No Matching Lines",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("Try a different search term or filter chip.")
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(currentMatches) { match in
                        Button {
                            jump(to: match)
                        } label: {
                            Group {
                                if dynamicTypeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: "L\(match.lineNumber)")
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(palette.fgSecondary)

                                        Text(verbatim: match.text.isEmpty ? " " : match.text)
                                            .font(.system(.subheadline, design: .monospaced))
                                            .foregroundStyle(palette.fgPrimary)
                                            .lineLimit(3)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                } else {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(verbatim: "L\(match.lineNumber)")
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(palette.fgSecondary)
                                            .frame(minWidth: 36, alignment: .trailing)

                                        Text(verbatim: match.text.isEmpty ? " " : match.text)
                                            .font(.system(.subheadline, design: .monospaced))
                                            .foregroundStyle(palette.fgPrimary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(palette.bgElevated)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgCanvas)
            .navigationTitle("Filter Lines")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Filter matching lines…")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy Matches") {
                        copyMatches(currentMatches)
                    }
                    .disabled(currentMatches.isEmpty)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private var chipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(OccurFilterChip.allCases) { chip in
                    let isSelected = selectedChip == chip
                    Button {
                        haptics.subtleTap()
                        selectedChip = isSelected ? nil : chip
                    } label: {
                        Text(verbatim: chip.title)
                            .font(.footnote.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? palette.accent : palette.fgPrimary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(
                                Capsule()
                                    .fill(isSelected ? palette.accent.opacity(0.18) : palette.bgElevated)
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isSelected ? palette.accent : palette.borderSubtle,
                                        lineWidth: isSelected ? 1.5 : 0.75
                                    )
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(chip == .openTasks ? "Open tasks" : chip.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func jump(to match: OccurLineMatch) {
        haptics.subtleTap()
        // Expand any enclosing collapsed headings before positioning the caret.
        for candidate in store.analysis.headings where candidate.line < match.lineIndex && candidate.subtreeEndLine >= match.lineIndex {
            if store.foldVisibility(for: candidate) != .expanded {
                store.setFoldVisibility(.expanded, for: candidate, preferences: preferences)
            }
        }
        let clamped = min(max(0, match.utf16Offset), (store.bufferText as NSString).length)
        store.liveCursorUTF16 = clamped
        store.liveCursorUtf16Length = 0
        store.requestedCursorLocation = clamped
        store.shouldScrollToRequestedCursor = true
        dismiss()
    }

    private func copyMatches(_ currentMatches: [OccurLineMatch]) {
        guard !currentMatches.isEmpty else { return }
        let joined = currentMatches.map(\.text).joined(separator: "\n")
        #if canImport(UIKit)
        UIPasteboard.general.string = joined
        #endif
        haptics.subtleTap()
        let count = currentMatches.count
        store.showToast("Copied \(count) matching line\(count == 1 ? "" : "s")")
    }
}
