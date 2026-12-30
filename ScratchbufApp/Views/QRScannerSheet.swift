// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
import os
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// QR code scanner sheet for Peer Sync pairing, with automatic permission handling
/// and an inline manual pairing URI fallback (including iOS Simulator support).
public struct QRScannerSheet: View {
    let palette: ScratchbufPalette
    let onScannedURI: @MainActor (String) -> Void
    let onCancel: @MainActor () -> Void

    @State private var cameraState: CameraAccessState = .checking
    @State private var manualURI: String = ""
    @State private var validationError: String?
    @State private var showManualEntry: Bool = false

    public init(
        palette: ScratchbufPalette,
        onScannedURI: @escaping @MainActor (String) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.palette = palette
        self.onScannedURI = onScannedURI
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationStack {
            Group {
                if showManualEntry || cameraState == .unavailable || cameraState == .denied {
                    manualEntryBody
                } else if cameraState == .authorized {
                    cameraScannerBody
                } else {
                    ProgressView("Preparing Camera…")
                        .tint(palette.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.bgCanvas)
                }
            }
            .navigationTitle("Pair Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
                if cameraState == .authorized {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(showManualEntry ? "Camera" : "Paste URI") {
                            validationError = nil
                            showManualEntry.toggle()
                        }
                    }
                }
            }
            .task {
                await resolveCameraAuthorization()
            }
        }
    }

    private var cameraScannerBody: some View {
        ZStack(alignment: .bottom) {
            #if canImport(AVFoundation) && canImport(UIKit)
            QRCodeCameraView(onCodeDetected: handleScannedCandidate(_:))
                .ignoresSafeArea(edges: .bottom)
            #else
            palette.bgCanvas
            #endif

            VStack(spacing: 10) {
                if let validationError {
                    Text(validationError)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.danger)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Point camera at the pairing QR code on your other device.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.fgPrimary)
                        .multilineTextAlignment(.center)
                }

                Button {
                    validationError = nil
                    showManualEntry = true
                } label: {
                    Text("Enter Pairing URI Manually")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .scratchbufGlassSurface(palette: palette, cornerRadius: 18, interactive: false)
            .padding(16)
        }
    }

    private var manualEntryBody: some View {
        List {
            if cameraState == .denied {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Camera Access Denied", systemImage: "camera.fill")
                            .font(.headline)
                            .foregroundStyle(palette.fgPrimary)
                        Text("Allow camera access in Settings to scan QR codes, or paste a pairing URI below.")
                            .font(.footnote)
                            .foregroundStyle(palette.fgSecondary)
                        #if canImport(UIKit)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        #endif
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(palette.bgElevated)
                }
            } else if cameraState == .unavailable {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Camera Unavailable", systemImage: "qrcode")
                            .font(.headline)
                            .foregroundStyle(palette.fgPrimary)
                        Text("Paste the pairing URI shown on your other device to pair.")
                            .font(.footnote)
                            .foregroundStyle(palette.fgSecondary)
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(palette.bgElevated)
                }
            }

            Section {
                TextField(
                    "scratchsync://pair/v1?...",
                    text: $manualURI,
                    axis: .vertical
                )
                .font(.system(.footnote, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(3...6)
                .listRowBackground(palette.bgElevated)

                #if canImport(UIKit)
                Button {
                    if let pasted = UIPasteboard.general.string {
                        manualURI = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        validationError = nil
                    }
                } label: {
                    Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                }
                .listRowBackground(palette.bgElevated)
                #endif

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(palette.danger)
                        .listRowBackground(palette.bgElevated)
                }

                Button {
                    submitManualURI()
                } label: {
                    Text("Connect & Verify SAS")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .disabled(manualURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .listRowBackground(palette.bgElevated)
            } header: {
                Text("Pairing URI")
            } footer: {
                Text("Accepts valid ScratchSync v1 pairing URIs generated by *scratch* on Linux, macOS, or iOS.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.bgCanvas)
    }

    private func handleScannedCandidate(_ candidate: String) {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ScratchbufSyncBridge.isValidPairingURI(trimmed) else {
            validationError = "Not a valid *scratch* pairing QR code."
            return
        }
        validationError = nil
        onScannedURI(trimmed)
    }

    private func submitManualURI() {
        let trimmed = manualURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ScratchbufSyncBridge.isValidPairingURI(trimmed) else {
            validationError = "Invalid pairing URI. Expected scratchsync://pair/v1?..."
            return
        }
        validationError = nil
        onScannedURI(trimmed)
    }

    private func resolveCameraAuthorization() async {
        #if canImport(AVFoundation) && canImport(UIKit)
        guard AVCaptureDevice.default(for: .video) != nil else {
            cameraState = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraState = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraState = granted ? .authorized : .denied
        case .denied, .restricted:
            cameraState = .denied
        @unknown default:
            cameraState = .unavailable
        }
        #else
        cameraState = .unavailable
        #endif
    }
}

private enum CameraAccessState: Equatable {
    case checking
    case authorized
    case denied
    case unavailable
}

// MARK: - AVFoundation Camera Preview & Metadata Output

#if canImport(AVFoundation) && canImport(UIKit)
private final class CaptureSessionBox: @unchecked Sendable {
    let session: AVCaptureSession

    init(session: AVCaptureSession) {
        self.session = session
    }
}

private final class QRMetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let didEmit = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let onDetected: @Sendable (String) -> Void

    init(onDetected: @escaping @Sendable (String) -> Void) {
        self.onDetected = onDetected
        super.init()
    }

    func reset() {
        didEmit.withLock { $0 = false }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        for obj in metadataObjects {
            guard let readable = obj as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let stringValue = readable.stringValue else {
                continue
            }
            let isValid = ScratchbufSyncBridge.isValidPairingURI(stringValue)
            if isValid {
                let shouldEmit = didEmit.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldEmit {
                    onDetected(stringValue)
                }
                return
            } else {
                onDetected(stringValue)
                return
            }
        }
    }
}

@MainActor
private final class QRScannerViewController: UIViewController {
    private let sessionBox = CaptureSessionBox(session: AVCaptureSession())
    private let sessionQueue = DispatchQueue(label: "com.theesfeld.scratchbuf.qr.session")
    private let metadataQueue = DispatchQueue(label: "com.theesfeld.scratchbuf.qr.metadata")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let relay: QRMetadataRelay
    private var isConfigured = false

    init(onCodeDetected: @escaping @MainActor (String) -> Void) {
        self.relay = QRMetadataRelay { code in
            Task { @MainActor in
                onCodeDetected(code)
            }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSessionIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        relay.reset()
        let box = sessionBox
        sessionQueue.async {
            if !box.session.isRunning {
                box.session.startRunning()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let box = sessionBox
        sessionQueue.async {
            if box.session.isRunning {
                box.session.stopRunning()
            }
        }
    }

    private func configureSessionIfNeeded() {
        guard !isConfigured else { return }
        isConfigured = true

        let session = sessionBox.session
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        guard let videoDevice = AVCaptureDevice.default(for: .video),
              let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
              session.canAddInput(videoInput) else {
            return
        }
        session.addInput(videoInput)

        let metadataOutput = AVCaptureMetadataOutput()
        guard session.canAddOutput(metadataOutput) else { return }
        session.addOutput(metadataOutput)
        metadataOutput.setMetadataObjectsDelegate(relay, queue: metadataQueue)
        if metadataOutput.availableMetadataObjectTypes.contains(.qr) {
            metadataOutput.metadataObjectTypes = [.qr]
        }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer
    }
}

private struct QRCodeCameraView: UIViewControllerRepresentable {
    let onCodeDetected: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        QRScannerViewController(onCodeDetected: onCodeDetected)
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}
#endif
