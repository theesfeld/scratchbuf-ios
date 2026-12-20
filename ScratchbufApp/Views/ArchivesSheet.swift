// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public struct ArchivesSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @State private var showClearAllConfirm = false

    public var body: some View {
        NavigationStack {
            Group {
                if store.archiveStore.snapshots.isEmpty {
                    ContentUnavailableView {
                        Label("No Snapshots Yet", systemImage: "archivebox")
                    } description: {
                        Text("Clearing or replacing *scratch* — or resolving a file sync conflict — automatically saves a lossless backup here.")
                    } actions: {
                        if !store.bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Save Snapshot Now") {
                                haptics.subtleTap()
                                _ = store.saveArchiveSnapshot(
                                    content: store.bufferText,
                                    reason: .manual,
                                    preferences: preferences
                                )
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    List {
                        ForEach(store.archiveStore.snapshots) { snapshot in
                            NavigationLink {
                                ArchiveDetailView(
                                    snapshot: snapshot,
                                    palette: palette,
                                    onRestore: {
                                        haptics.commitSuccess()
                                        store.restoreArchive(snapshot, preferences: preferences)
                                        dismiss()
                                    },
                                    onDelete: {
                                        store.deleteArchive(id: snapshot.id)
                                    }
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    LabeledContent {
                                        Text(formattedDate(snapshot.createdAt))
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(palette.fgSecondary)
                                    } label: {
                                        Text(snapshot.reasonLabel)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(palette.accent)
                                    }
                                    Text(snapshot.previewExcerpt.isEmpty ? "(blank)" : snapshot.previewExcerpt)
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
                            let ids = offsets.map { store.archiveStore.snapshots[$0].id }
                            for id in ids { store.deleteArchive(id: id) }
                        }

                        Section {
                            Button("Delete All Snapshots", role: .destructive) {
                                showClearAllConfirm = true
                            }
                            .listRowBackground(palette.bgElevated)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(palette.bgCanvas)
            .navigationTitle("Archive Snapshots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        haptics.subtleTap()
                        _ = store.saveArchiveSnapshot(
                            content: store.bufferText,
                            reason: .manual,
                            preferences: preferences
                        )
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(store.bufferText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Save snapshot now")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog("Delete all archive snapshots?", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
                Button("Delete All", role: .destructive) { store.clearAllArchives() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func formattedDate(_ iso: String) -> String {
        guard let date = ScratchbufCodec.parseRFC3339(iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct ArchiveDetailView: View {
    let snapshot: ScratchbufArchiveSnapshot
    let palette: ScratchbufPalette
    let onRestore: @MainActor () -> Void
    let onDelete: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var showDeleteConfirm = false

    var body: some View {
        ScrollView {
            Text(snapshot.content)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(palette.fgPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(16)
        }
        .background(palette.bgCanvas)
        .navigationTitle(snapshot.reasonLabel)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = snapshot.content
                    #endif
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }

                Spacer()

                Button("Restore") {
                    onRestore()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Restore snapshot to *scratch*")

                Spacer()

                Button(role: .destructive) {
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
