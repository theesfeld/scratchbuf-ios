// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI

/// Zero-chrome touch drag-reorder sheet for reordering lines within the current
/// blank-line-delimited block (or the full buffer when the current block has fewer than 2 lines).
public struct ArrangeLinesSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @State private var targetRange: NSRange?
    @State private var items: [ArrangeLineItem] = []
    @State private var originalLines: [String] = []
    @State private var isFullBufferScope = false
    @State private var hasLoaded = false
    @State private var loadedBufferRevision: Int64 = -1
    @State private var hasUserReordered = false
    @State private var usesCRLF = false

    private struct ArrangeLineItem: Identifiable, Equatable, Sendable {
        let id: UUID
        let text: String

        init(id: UUID = UUID(), text: String) {
            self.id = id
            self.text = text
        }
    }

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

    public var body: some View {
        NavigationStack {
            Group {
                if items.count < 2 || targetRange == nil {
                    ContentUnavailableView(
                        "Nothing to Arrange",
                        systemImage: "arrow.up.arrow.down",
                        description: Text("Place the cursor in a multi-line list or paragraph to reorder its lines.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(items) { item in
                                HStack(spacing: 10) {
                                    Text(verbatim: item.text.isEmpty ? "(blank line)" : item.text)
                                        .font(.system(.subheadline, design: .monospaced))
                                        .foregroundStyle(item.text.isEmpty ? palette.fgSyntaxDim : palette.fgPrimary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 3)
                                .listRowBackground(palette.bgElevated)
                                .deleteDisabled(true)
                            }
                            .onMove { indices, newOffset in
                                haptics.subtleTap()
                                items.move(fromOffsets: indices, toOffset: newOffset)
                                hasUserReordered = true
                            }
                        } header: {
                            Text(isFullBufferScope ? "Full Buffer" : "Current Block")
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .environment(\.editMode, .constant(.active))
                }
            }
            .background(palette.bgCanvas)
            .navigationTitle("Arrange Lines")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        applyReorder()
                    }
                    .fontWeight(.semibold)
                    .disabled(targetRange == nil || items.count < 2)
                }
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                loadTargetBlock()
            }
            .onChange(of: store.bufferRevision) { _, _ in
                guard hasLoaded, !hasUserReordered else { return }
                loadTargetBlock()
            }
        }
        .interactiveDismissDisabled(hasUserReordered)
    }

    private func loadTargetBlock() {
        loadedBufferRevision = store.bufferRevision
        hasUserReordered = false
        let fullText = store.bufferText
        let nsText = fullText as NSString
        guard nsText.length > 0 else {
            targetRange = nil
            items = []
            originalLines = []
            isFullBufferScope = false
            usesCRLF = false
            return
        }

        let cursorOffset = min(max(0, store.requestedCursorLocation ?? store.liveCursorUTF16), nsText.length)
        if let rawBlockRange = ScratchbufBufferTools.blockRange(in: fullText, around: cursorOffset),
           let cleanBlockRange = Self.normalizedRange(rawBlockRange, in: nsText) {
            let split = Self.splitBlockLines(nsText.substring(with: cleanBlockRange))
            if split.lines.count >= 2 {
                targetRange = cleanBlockRange
                originalLines = split.lines
                items = split.lines.map { ArrangeLineItem(text: $0) }
                isFullBufferScope = false
                usesCRLF = split.usesCRLF
                return
            }
        }

        // Fall back to the full buffer when the block at the cursor has fewer than 2 lines.
        let fullRange = NSRange(location: 0, length: nsText.length)
        if let cleanFullRange = Self.normalizedRange(fullRange, in: nsText) {
            let split = Self.splitBlockLines(nsText.substring(with: cleanFullRange))
            if split.lines.count >= 2 {
                targetRange = cleanFullRange
                originalLines = split.lines
                items = split.lines.map { ArrangeLineItem(text: $0) }
                isFullBufferScope = true
                usesCRLF = split.usesCRLF
                return
            }
        }

        targetRange = nil
        originalLines = []
        items = []
        isFullBufferScope = false
        usesCRLF = false
    }

    private func applyReorder() {
        guard store.bufferRevision == loadedBufferRevision else {
            loadTargetBlock()
            haptics.warning()
            store.showToast("Buffer changed — reloaded lines")
            return
        }
        guard let range = targetRange, items.count >= 2 else {
            dismiss()
            return
        }
        let reordered = items.map(\.text)
        if reordered != originalLines {
            let linesToApply = usesCRLF ? [reordered.joined(separator: "\r\n")] : reordered
            store.applyArrangedBlock(range: range, newLines: linesToApply, preferences: preferences)
            haptics.commitSuccess()
        }
        dismiss()
    }

    private static func splitBlockLines(_ text: String) -> (lines: [String], usesCRLF: Bool) {
        let usesCRLF = text.contains("\r\n")
        let lines = text.components(separatedBy: "\n").map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : line
        }
        return (lines, usesCRLF)
    }

    private static func normalizedRange(_ range: NSRange, in nsText: NSString) -> NSRange? {
        guard range.location >= 0,
              range.length > 0,
              range.location + range.length <= nsText.length else {
            return nil
        }
        var length = range.length
        while length > 0 {
            let ch = nsText.character(at: range.location + length - 1)
            if ch == 0x0A {
                length -= 1
                if length > 0 && nsText.character(at: range.location + length - 1) == 0x0D {
                    length -= 1
                }
            } else if ch == 0x0D {
                length -= 1
            } else {
                break
            }
        }
        guard length > 0 else { return nil }
        return NSRange(location: range.location, length: length)
    }
}
