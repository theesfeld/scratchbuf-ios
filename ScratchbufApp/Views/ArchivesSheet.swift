// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
private enum ArchiveDateFormatting {
    static let rowFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func string(fromISO iso: String) -> String {
        guard let date = ScratchbufCodec.parseRFC3339(iso) else { return iso }
        return rowFormatter.string(from: date)
    }
}

public struct ArchivesSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var showClearAllConfirm = false

    private var filteredSnapshots: [ScratchbufArchiveSnapshot] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return store.archiveStore.snapshots
        }
        return store.archiveStore.snapshots.filter { snapshot in
            snapshot.previewExcerpt.localizedCaseInsensitiveContains(trimmed)
                || snapshot.reasonLabel.localizedCaseInsensitiveContains(trimmed)
                || ArchiveDateFormatting.string(fromISO: snapshot.createdAt).localizedCaseInsensitiveContains(trimmed)
        }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if store.archiveStore.snapshots.isEmpty {
                    ContentUnavailableView {
                        Label("No Snapshots Yet", systemImage: "archivebox")
                    } description: {
                        Text(verbatim: "Tap + to save a manual checkpoint, or clear/replace *scratch* to automatically back up your buffer here.")
                    }
                } else if filteredSnapshots.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(filteredSnapshots) { snapshot in
                            NavigationLink {
                                ArchiveDetailView(
                                    store: store,
                                    snapshot: snapshot,
                                    haptics: haptics,
                                    palette: palette,
                                    onRestore: {
                                        haptics.commitSuccess()
                                        store.restoreArchive(snapshot, preferences: preferences)
                                        dismiss()
                                    },
                                    onAppend: {
                                        haptics.commitSuccess()
                                        store.appendArchiveSnapshot(id: snapshot.id, preferences: preferences)
                                        dismiss()
                                    },
                                    onDelete: {
                                        haptics.warning()
                                        store.deleteArchive(id: snapshot.id)
                                    }
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    LabeledContent {
                                        Text(ArchiveDateFormatting.string(fromISO: snapshot.createdAt))
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(palette.fgSecondary)
                                    } label: {
                                        Text(snapshot.reasonLabel)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(palette.accent)
                                    }
                                    Text(verbatim: snapshot.previewExcerpt.isEmpty ? "(blank)" : snapshot.previewExcerpt)
                                        .font(.system(.footnote, design: .monospaced))
                                        .foregroundStyle(palette.fgPrimary)
                                        .lineLimit(2)
                                    Text("\(snapshot.lineCount) lines · \(snapshot.wordCount) words · \(snapshot.charCount) chars")
                                        .font(.caption2)
                                        .monospacedDigit()
                                        .foregroundStyle(palette.fgSecondary)
                                }
                                .padding(.vertical, 3)
                            }
                            .listRowBackground(palette.bgElevated)
                        }
                        .onDelete { offsets in
                            let current = filteredSnapshots
                            let ids = Set(offsets.compactMap { index -> String? in
                                guard current.indices.contains(index) else { return nil }
                                return current[index].id
                            })
                            guard !ids.isEmpty else { return }
                            haptics.warning()
                            store.deleteArchives(ids: ids)
                        }

                        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Section {
                                Button("Delete All Snapshots", role: .destructive) {
                                    haptics.subtleTap()
                                    showClearAllConfirm = true
                                }
                                .listRowBackground(palette.bgElevated)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgCanvas)
            .navigationTitle("Archive Snapshots")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search snapshots")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        haptics.commitSuccess()
                        store.saveManualSnapshot()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(!store.hasBufferText)
                    .accessibilityLabel("Save manual snapshot of *scratch*")
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog("Delete all archive snapshots?", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
                Button("Delete All", role: .destructive) {
                    haptics.warning()
                    store.clearAllArchives()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

private struct ArchiveDetailView: View {
    let store: ScratchbufStore
    let snapshot: ScratchbufArchiveSnapshot
    let haptics: HapticsEngine
    let palette: ScratchbufPalette
    let onRestore: @MainActor () -> Void
    let onAppend: @MainActor () -> Void
    let onDelete: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loadedContent: String?
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var showDeleteConfirm = false

    private var resolvedContent: String {
        loadedContent ?? ""
    }

    private var formattedBytes: String {
        let byteCount = Int64(resolvedContent.utf8.count)
        return ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ArchiveDateFormatting.string(fromISO: snapshot.createdAt))
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.fgPrimary)

                    Text("\(snapshot.lineCount) lines · \(snapshot.wordCount) words · \(snapshot.charCount) chars\(loadedContent == nil ? "" : " · \(formattedBytes)")")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(palette.fgSecondary)

                    Text(verbatim: "Restoring saves your current *scratch* buffer to Archives automatically.")
                        .font(.caption2)
                        .foregroundStyle(palette.fgSecondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.bgElevated)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                        )
                )

                if loadedContent == nil {
                    ProgressView("Loading snapshot…")
                        .tint(palette.accent)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    Text(verbatim: resolvedContent.isEmpty ? "(blank)" : resolvedContent)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(palette.fgPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
        }
        .background(palette.bgCanvas)
        .navigationTitle(snapshot.reasonLabel)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: snapshot.id) {
            loadedContent = store.loadArchiveText(id: snapshot.id)
        }
        .onDisappear {
            copyResetTask?.cancel()
        }
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = resolvedContent
                    #endif
                    haptics.subtleTap()
                    copied = true
                    copyResetTask?.cancel()
                    copyResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(loadedContent == nil)
            }

            ToolbarSpacer(.flexible, placement: .bottomBar)

            ToolbarItem(placement: .bottomBar) {
                Button {
                    onAppend()
                } label: {
                    Label("Append", systemImage: "text.append")
                }
                .disabled(loadedContent == nil)
                .accessibilityLabel("Append snapshot to *scratch*")
            }

            ToolbarItem(placement: .bottomBar) {
                Button {
                    onRestore()
                } label: {
                    Text("Restore")
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
                .disabled(loadedContent == nil)
                .accessibilityLabel("Restore snapshot to *scratch*")
            }

            ToolbarSpacer(.flexible, placement: .bottomBar)

            ToolbarItem(placement: .bottomBar) {
                Button(role: .destructive) {
                    haptics.subtleTap()
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete snapshot")
            }
        }
        .confirmationDialog("Delete this snapshot?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete Snapshot", role: .destructive) {
                onDelete()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
