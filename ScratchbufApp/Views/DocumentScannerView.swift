// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import PDFKit
import SwiftUI
import UIKit
import VisionKit

/// SwiftUI wrapper around VisionKit's `VNDocumentCameraViewController` that dismisses
/// immediately on Save, downscales & JPEG-compresses scanned pages off the main actor,
/// and enforces the attachment size cap.
public struct DocumentScannerView: UIViewControllerRepresentable {
    /// Maximum pixel dimension along the longest edge before JPEG compression.
    public nonisolated static let defaultMaxLongEdgePixels: CGFloat = 2200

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
    public let onScanStarted: (@MainActor (Int) -> Void)?

    public init(
        onScanCompleted: @escaping @MainActor (URL) -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onError: @escaping @MainActor (String) -> Void,
        onScanStarted: (@MainActor (Int) -> Void)? = nil
    ) {
        self.onScanCompleted = onScanCompleted
        self.onCancel = onCancel
        self.onError = onError
        self.onScanStarted = onScanStarted
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            onScanCompleted: onScanCompleted,
            onCancel: onCancel,
            onError: onError,
            onScanStarted: onScanStarted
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
        context.coordinator.onScanStarted = onScanStarted
    }

    /// Computes aspect-preserving target pixel dimensions capped at `maxLongEdge`.
    public nonisolated static func downscaledPixelSize(
        for pixelSize: CGSize,
        maxLongEdge: CGFloat = defaultMaxLongEdgePixels
    ) -> CGSize {
        let width = max(1, pixelSize.width)
        let height = max(1, pixelSize.height)
        let longEdge = max(width, height)
        guard maxLongEdge > 0, longEdge > maxLongEdge else {
            return CGSize(width: round(width), height: round(height))
        }
        let scale = maxLongEdge / longEdge
        return CGSize(
            width: max(1, round(width * scale)),
            height: max(1, round(height * scale))
        )
    }

    /// Downscales and JPEG-compresses `images` into a temporary `.pdf` file, stepping down
    /// quality/resolution if needed so multi-page scans stay crisp and within `maxBytes`.
    /// Safe to invoke off the main actor.
    public nonisolated static func renderPDFToTemporaryFile(
        from images: [UIImage],
        maxBytes: Int = ScratchbufDocumentIO.maxAttachmentBytes
    ) throws -> URL {
        guard !images.isEmpty else {
            throw ScanRenderError.emptyScan
        }

        // Progressive quality/resolution passes so typical scans stay sharp at 2200px / 0.78
        // while dense multi-page scans automatically step down to stay under the 50 MB cap.
        let passes: [(maxLongEdge: CGFloat, jpegQuality: CGFloat)] = [
            (defaultMaxLongEdgePixels, 0.78),
            (defaultMaxLongEdgePixels, 0.62),
            (1800, 0.50),
            (1500, 0.38)
        ]

        var smallestPDFData: Data?

        for pass in passes {
            guard let candidateData = buildCompressedPDFData(
                from: images,
                maxLongEdge: pass.maxLongEdge,
                jpegQuality: pass.jpegQuality
            ) else {
                continue
            }

            if candidateData.count <= maxBytes {
                smallestPDFData = candidateData
                break
            }
            if smallestPDFData == nil || candidateData.count < (smallestPDFData?.count ?? Int.max) {
                smallestPDFData = candidateData
            }
        }

        guard let pdfData = smallestPDFData else {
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

    private nonisolated static func buildCompressedPDFData(
        from images: [UIImage],
        maxLongEdge: CGFloat,
        jpegQuality: CGFloat
    ) -> Data? {
        let pdfDocument = PDFDocument()
        var insertedCount = 0

        for image in images {
            let page: PDFPage? = autoreleasepool {
                guard let normalized = downscaleAndNormalize(image, maxLongEdge: maxLongEdge) else {
                    return nil
                }
                let compressedImage: UIImage
                if let jpegData = normalized.jpegData(compressionQuality: jpegQuality),
                   let decoded = UIImage(data: jpegData) {
                    compressedImage = decoded
                } else {
                    compressedImage = normalized
                }
                return PDFPage(
                    image: compressedImage,
                    options: [.compressionQuality: NSNumber(value: Double(jpegQuality))]
                ) ?? PDFPage(image: compressedImage)
            }

            if let page {
                pdfDocument.insert(page, at: insertedCount)
                insertedCount += 1
            }
        }

        guard insertedCount > 0 else { return nil }
        return pdfDocument.dataRepresentation()
    }

    private nonisolated static func downscaleAndNormalize(
        _ image: UIImage,
        maxLongEdge: CGFloat
    ) -> UIImage? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let targetSize = downscaledPixelSize(
            for: CGSize(width: pixelWidth, height: pixelHeight),
            maxLongEdge: maxLongEdge
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        format.preferredRange = .standard

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        var onScanCompleted: @MainActor (URL) -> Void
        var onCancel: @MainActor () -> Void
        var onError: @MainActor (String) -> Void
        var onScanStarted: (@MainActor (Int) -> Void)?

        init(
            onScanCompleted: @escaping @MainActor (URL) -> Void,
            onCancel: @escaping @MainActor () -> Void,
            onError: @escaping @MainActor (String) -> Void,
            onScanStarted: (@MainActor (Int) -> Void)?
        ) {
            self.onScanCompleted = onScanCompleted
            self.onCancel = onCancel
            self.onError = onError
            self.onScanStarted = onScanStarted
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
            let pageCount = images.count

            Task { @MainActor in
                guard pageCount > 0 else {
                    self.onError(ScanRenderError.emptyScan.localizedDescription)
                    return
                }

                // Dismiss the scanner sheet immediately; `self` (an `@MainActor` Coordinator)
                // remains strongly retained by the detached task until PDF rendering finishes.
                self.onScanStarted?(pageCount)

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
}
