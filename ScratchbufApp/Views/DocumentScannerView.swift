// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import PDFKit
import SwiftUI
import UIKit
import VisionKit

/// SwiftUI wrapper around VisionKit's `VNDocumentCameraViewController` that renders
/// scanned pages into a temporary PDF file off the main actor and enforces the
/// attachment size cap.
public struct DocumentScannerView: UIViewControllerRepresentable {
    /// Returns `true` on devices whose camera hardware supports VisionKit document scanning.
    public static var isSupported: Bool {
        VNDocumentCameraViewController.isSupported
    }

    /// Errors produced while converting scanned pages into a staged temporary PDF.
    public enum ScanRenderError: LocalizedError, Sendable, Equatable {
        case emptyScan
        case pdfGenerationFailed
        case exceedsAttachmentLimit(maxBytes: Int)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .emptyScan:
                return "No pages were scanned."
            case .pdfGenerationFailed:
                return "Could not create a PDF from the scanned pages."
            case .exceedsAttachmentLimit(let maxBytes):
                let limitMB = max(1, maxBytes / (1024 * 1024))
                return "Scanned PDF exceeds the \(limitMB) MB attachment limit."
            case .writeFailed(let message):
                return message
            }
        }
    }

    public let onScanCompleted: @MainActor (URL) -> Void
    public let onCancel: @MainActor () -> Void
    public let onError: @MainActor (String) -> Void

    public init(
        onScanCompleted: @escaping @MainActor (URL) -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        self.onScanCompleted = onScanCompleted
        self.onCancel = onCancel
        self.onError = onError
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            onScanCompleted: onScanCompleted,
            onCancel: onCancel,
            onError: onError
        )
    }

    public func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    public func updateUIViewController(
        _ uiViewController: VNDocumentCameraViewController,
        context: Context
    ) {
        context.coordinator.onScanCompleted = onScanCompleted
        context.coordinator.onCancel = onCancel
        context.coordinator.onError = onError
    }

    /// Renders `images` into a temporary `.pdf` file and validates that its byte count
    /// does not exceed `maxBytes`. Safe to invoke off the main actor.
    public nonisolated static func renderPDFToTemporaryFile(
        from images: [UIImage],
        maxBytes: Int = ScratchbufDocumentIO.maxAttachmentBytes
    ) throws -> URL {
        guard !images.isEmpty else {
            throw ScanRenderError.emptyScan
        }

        let pdfDocument = PDFDocument()
        var insertedCount = 0
        for image in images {
            if let page = PDFPage(image: image) {
                pdfDocument.insert(page, at: insertedCount)
                insertedCount += 1
            }
        }

        guard insertedCount > 0, let pdfData = pdfDocument.dataRepresentation() else {
            throw ScanRenderError.pdfGenerationFailed
        }

        guard pdfData.count <= maxBytes else {
            throw ScanRenderError.exceedsAttachmentLimit(maxBytes: maxBytes)
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-scan-\(UUID().uuidString).pdf")
        do {
            try pdfData.write(to: tempURL, options: [.atomic])
            return tempURL
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw ScanRenderError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        var onScanCompleted: @MainActor (URL) -> Void
        var onCancel: @MainActor () -> Void
        var onError: @MainActor (String) -> Void

        init(
            onScanCompleted: @escaping @MainActor (URL) -> Void,
            onCancel: @escaping @MainActor () -> Void,
            onError: @escaping @MainActor (String) -> Void
        ) {
            self.onScanCompleted = onScanCompleted
            self.onCancel = onCancel
            self.onError = onError
        }

        nonisolated public func documentCameraViewControllerDidCancel(
            _ controller: VNDocumentCameraViewController
        ) {
            Task { @MainActor in
                self.onCancel()
            }
        }

        nonisolated public func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: any Error
        ) {
            let message = error.localizedDescription
            Task { @MainActor in
                self.onError(message)
            }
        }

        nonisolated public func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            // Extract `UIImage` values synchronously here because `VNDocumentCameraScan`
            // is not `Sendable`, whereas `UIImage` is `Sendable`.
            let images: [UIImage] = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            guard !images.isEmpty else {
                Task { @MainActor in
                    self.onError(ScanRenderError.emptyScan.localizedDescription)
                }
                return
            }

            Task.detached(priority: .userInitiated) {
                do {
                    let pdfURL = try DocumentScannerView.renderPDFToTemporaryFile(from: images)
                    await MainActor.run {
                        self.onScanCompleted(pdfURL)
                    }
                } catch {
                    let message = error.localizedDescription
                    await MainActor.run {
                        self.onError(message)
                    }
                }
            }
        }
    }
}
