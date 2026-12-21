// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// Lightweight Share Sheet extension ("Append to *scratch*") accepting plain text, RTF/HTML,
/// URLs, Safari web pages, and UTF-8 data, enqueueing an atomic `PendingAppendItem` into the
/// shared Keychain group, and refreshing widgets.
@MainActor
final class ShareViewController: UIViewController {
    private var hostingController: UIHostingController<ShareAppendSheet>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let sheet = ShareAppendSheet(
            loadContent: { [weak self] in
                await self?.extractSharedText() ?? ""
            },
            onAppend: { [weak self] finalText in
                guard let self else { return false }
                let cleaned = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return false }
                let item = PendingAppendItem(
                    text: cleaned,
                    source: .shareExtension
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

    private func extractSharedText() async -> String {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            return ""
        }

        var foundText: String?
        var foundURL: URL?
        var foundTitle: String?

        for item in items {
            if foundTitle == nil,
               let attrTitle = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !attrTitle.isEmpty {
                foundTitle = attrTitle
            }
            guard let providers = item.attachments else { continue }
            for provider in providers {
                // 1. Safari Web Page property list
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier),
                   let plistResult = await loadPropertyList(from: provider) {
                    if foundURL == nil, let url = plistResult.url {
                        foundURL = url
                    }
                    if foundTitle == nil, let title = plistResult.title {
                        foundTitle = title
                    }
                    if foundText == nil, let text = plistResult.text {
                        foundText = text
                    }
                }

                // 2. Web / File URL
                if foundURL == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(from: provider) {
                        foundURL = url
                    }
                }

                // 3. Plain text
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadPlainText(from: provider) {
                        foundText = text
                    }
                }

                // 4. RTF plain-text extraction
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.rtf.identifier) {
                    if let text = await loadRichText(from: provider, type: .rtf) {
                        foundText = text
                    }
                }

                // 5. HTML plain-text extraction
                if foundText == nil, provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) {
                    if let text = await loadRichText(from: provider, type: .html) {
                        foundText = text
                    }
                }

                // 6. Generic UTF-8 Data fallback
                if foundText == nil, foundURL == nil,
                   provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
                    if let text = await loadUTF8DataFallback(from: provider) {
                        foundText = text
                    }
                }
            }

            if foundText == nil,
               let contentText = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !contentText.isEmpty {
                foundText = contentText
            }
        }

        let trimmedText = foundText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let urlString = foundURL?.absoluteString

        if !trimmedText.isEmpty, let urlString, !trimmedText.contains(urlString) {
            return "\(trimmedText)\n\(urlString)"
        }
        if !trimmedText.isEmpty {
            return trimmedText
        }
        if let urlString {
            if let title = foundTitle, !title.isEmpty, !title.contains(urlString) {
                return "\(title) — \(urlString)"
            }
            return urlString
        }
        return foundTitle ?? ""
    }

    private func loadPropertyList(from provider: NSItemProvider) async -> (url: URL?, title: String?, text: String?)? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { item, _ in
                guard let dict = item as? [AnyHashable: Any] else {
                    continuation.resume(returning: nil)
                    return
                }
                let payload = (dict[NSExtensionJavaScriptPreprocessingResultsKey] as? [AnyHashable: Any]) ?? dict
                let urlStr = (payload["URL"] as? String)
                    ?? (payload["url"] as? String)
                    ?? (payload["href"] as? String)
                let title = (payload["title"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let selection = ((payload["selection"] as? String) ?? (payload["text"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let url = urlStr.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                let cleanTitle = (title?.isEmpty == false) ? title : nil
                let cleanText = (selection?.isEmpty == false) ? selection : nil
                if url != nil || cleanTitle != nil || cleanText != nil {
                    continuation.resume(returning: (url, cleanTitle, cleanText))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines)) {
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

    private func loadPlainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let attr = item as? NSAttributedString {
                    continuation.resume(returning: attr.string)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else if let url = item as? URL, url.isFileURL,
                          let data = try? Data(contentsOf: url),
                          data.count <= 65_536,
                          let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadRichText(from provider: NSItemProvider, type: UTType) async -> String? {
        let rawData: Data? = await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let data = item as? Data {
                    continuation.resume(returning: data)
                } else if let str = item as? String {
                    continuation.resume(returning: Data(str.utf8))
                } else if let url = item as? URL, url.isFileURL,
                          let data = try? Data(contentsOf: url),
                          data.count <= 262_144 {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        guard let rawData, !rawData.isEmpty else { return nil }
        let docType: NSAttributedString.DocumentType = (type == .rtf) ? .rtf : .html
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: docType]
        if type == .html {
            options[.characterEncoding] = String.Encoding.utf8.rawValue
        }
        if let attr = try? NSAttributedString(data: rawData, options: options, documentAttributes: nil) {
            let trimmed = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let utf8 = String(data: rawData, encoding: .utf8) {
            let trimmed = utf8.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private func loadUTF8DataFallback(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.data.identifier, options: nil) { item, _ in
                let data: Data?
                if let raw = item as? Data {
                    data = raw
                } else if let url = item as? URL, url.isFileURL,
                          let fileData = try? Data(contentsOf: url) {
                    data = fileData
                } else {
                    data = nil
                }
                guard let data, !data.isEmpty, data.count <= 65_536,
                      !data.contains(0),
                      let str = String(data: data, encoding: .utf8) else {
                    continuation.resume(returning: nil)
                    return
                }
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: trimmed.isEmpty ? nil : trimmed)
            }
        }
    }
}

private struct ShareAppendSheet: View {
    let loadContent: @MainActor () async -> String
    let onAppend: @MainActor (String) -> Bool
    let onCancel: @MainActor () -> Void

    @State private var text: String = ""
    @State private var isLoaded = false
    @State private var saveErrorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let saveErrorMessage {
                    Text(saveErrorMessage)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }

                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)
                    .padding(.top, saveErrorMessage == nil ? 12 : 0)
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
                        let ok = onAppend(text)
                        saveErrorMessage = ok ? nil : "Could not save to *scratch*. Please try again."
                    }
                    .fontWeight(.semibold)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .task {
            guard !isLoaded else { return }
            text = await loadContent()
            isLoaded = true
        }
    }
}
