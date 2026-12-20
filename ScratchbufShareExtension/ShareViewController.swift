// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// Lightweight Share Sheet extension ("Append to *scratch*") accepting plain text and URLs,
/// enqueueing an atomic `PendingAppendItem` into the shared Keychain group, and refreshing widgets.
@MainActor
final class ShareViewController: UIViewController {
    private var hostingController: UIHostingController<ShareAppendSheet>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        preferredContentSize = CGSize(width: 420, height: 340)

        let sheet = ShareAppendSheet(
            loadContent: { [weak self] in
                await self?.extractSharedPayload() ?? SharedPayload(text: "", url: nil, title: nil, kind: .plainText, uti: nil)
            },
            onAppend: { [weak self] finalText, payload in
                guard let self else { return false }
                let item = PendingAppendItem(
                    sourceTarget: .shareExtension,
                    contentKind: payload.kind,
                    text: finalText,
                    sourceURL: payload.url,
                    sourceTitle: payload.title,
                    sourceUTI: payload.uti
                )
                guard ScratchbufKeychainStore.enqueueAppend(item) else {
                    return false
                }
                WidgetCenter.shared.reloadAllTimelines()
                self.extensionContext?.completeRequest(returningItems: nil)
                return true
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(
                    withError: NSError(domain: "com.theesfeld.scratchbuf.share", code: 0)
                )
            }
        )

        let host = UIHostingController(rootView: sheet)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        self.hostingController = host
    }

    private func extractSharedPayload() async -> SharedPayload {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            return SharedPayload(text: "", url: nil, title: nil, kind: .plainText, uti: nil)
        }

        var foundText: String?
        var foundURL: URL?
        var foundTitle: String?
        var foundUTI: String?

        for item in items {
            if let attrTitle = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrTitle.isEmpty {
                foundTitle = attrTitle
            }
            guard let providers = item.attachments else { continue }
            for provider in providers {
                if foundURL == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(from: provider) {
                        foundURL = url
                        foundUTI = foundUTI ?? UTType.url.identifier
                    }
                }
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadText(from: provider) {
                        foundText = text
                        foundUTI = foundUTI ?? UTType.plainText.identifier
                    }
                }
            }
        }

        let trimmedText = foundText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let urlString = foundURL?.absoluteString

        if !trimmedText.isEmpty, let urlString, !trimmedText.contains(urlString) {
            return SharedPayload(
                text: "\(trimmedText)\n\(urlString)",
                url: urlString,
                title: foundTitle,
                kind: .urlWithText,
                uti: foundUTI
            )
        }
        if !trimmedText.isEmpty {
            return SharedPayload(
                text: trimmedText,
                url: urlString,
                title: foundTitle,
                kind: urlString != nil ? .urlWithText : .plainText,
                uti: foundUTI
            )
        }
        if let urlString {
            let line = foundTitle.map { "\($0) — \(urlString)" } ?? urlString
            return SharedPayload(
                text: line,
                url: urlString,
                title: foundTitle,
                kind: .url,
                uti: foundUTI
            )
        }
        return SharedPayload(text: "", url: nil, title: foundTitle, kind: .plainText, uti: foundUTI)
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let attr = item as? NSAttributedString {
                    continuation.resume(returning: attr.string)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct SharedPayload: Sendable {
    let text: String
    let url: String?
    let title: String?
    let kind: PendingAppendContentKind
    let uti: String?
}

private struct ShareAppendSheet: View {
    let loadContent: @MainActor () async -> SharedPayload
    let onAppend: @MainActor (String, SharedPayload) -> Bool
    let onCancel: @MainActor () -> Void

    @State private var text: String = ""
    @State private var payload = SharedPayload(text: "", url: nil, title: nil, kind: .plainText, uti: nil)
    @State private var isLoaded = false
    @State private var saveError = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("This text will be appended cleanly to your persistent *scratch* buffer.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                if saveError {
                    Text("Could not queue text right now. Please try again.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }

                TextEditor(text: $text)
                    .font(.custom("IntelOneMono-Regular", size: 15, relativeTo: .body))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
            .navigationTitle("Append to *scratch*")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Append") {
                        saveError = !onAppend(text, payload)
                    }
                    .fontWeight(.semibold)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task {
            guard !isLoaded else { return }
            let loaded = await loadContent()
            payload = loaded
            text = loaded.text
            isLoaded = true
        }
    }
}
