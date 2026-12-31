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

/// QR code scanner sheet for Peer Sync pairing, with live One-Scan progress feedback,
/// automatic permission handling, and an inline manual pairing URI fallback.
public struct QRScannerSheet: View {
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette
    let onScannedURI: @MainActor (String, Bool) -> Void
    let onDismiss: @MainActor () -> Void

    @State private var cameraState: CameraAccessState = .checking
    @State private var manualURI: String = ""
    @State private var validationError: String?
    @State private var sessionFailureMessage: String?
    @State private var showManualEntry: Bool = false
    @State private var scanResetToken: Int = 0
    @State private var autoDismissTask: Task<Void, Never>?

    public init(
        peerSyncManager: ScratchbufPeerSyncManager,
        palette: ScratchbufPalette,
        onScannedURI: @escaping @MainActor (String, Bool) -> Void,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.peerSyncManager = peerSyncManager
        self.palette = palette
        self.onScannedURI = onScannedURI
        self.onDismiss = onDismiss
    }

    private var isCameraPairingActive: Bool {
        !showManualEntry && peerSyncManager.pairingProgress != .idle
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
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        autoDismissTask?.cancel()
                        peerSyncManager.cancelActivePairing()
                        onDismiss()
                    }
                }
                if cameraState == .authorized && !isCameraPairingActive {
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
            .onChange(of: peerSyncManager.pairingProgress) { _, newStep in
                guard !showManualEntry else { return }
                if case .succeeded = newStep {
                    #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    autoDismissTask?.cancel()
                    autoDismissTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1100))
                        guard !Task.isCancelled else { return }
                        peerSyncManager.resetPairingProgress()
                        onDismiss()
                    }
                }
            }
            .onDisappear {
                autoDismissTask?.cancel()
                autoDismissTask = nil
            }
        }
    }

    private var cameraScannerBody: some View {
        ZStack(alignment: .bottom) {
            #if canImport(AVFoundation) && canImport(UIKit)
            QRCodeCameraView(
                scanResetToken: scanResetToken,
                onCodeDetected: handleScannedCandidate(_:isValid:),
                onSessionFailed: handleCameraSessionFailure(_:)
            )
            .ignoresSafeArea(edges: .bottom)
            #else
            palette.bgCanvas
            #endif

            if isCameraPairingActive {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }

            cameraOverlayPill
                .padding(16)
        }
        .animation(.easeInOut(duration: 0.2), value: peerSyncManager.pairingProgress)
    }

    @ViewBuilder
    private var cameraOverlayPill: some View {
        switch peerSyncManager.pairingProgress {
        case .idle:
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

        case .connecting:
            qrProgressPill(title: "Connecting…", isSpinner: true, tint: palette.accent)

        case .securing:
            qrProgressPill(title: "Securing (ML-KEM-1024)…", isSpinner: true, tint: palette.accent)

        case .syncing:
            qrProgressPill(title: "Syncing *scratch*…", isSpinner: true, tint: palette.accent)

        case .succeeded(let peerName, _):
            qrProgressPill(
                title: "Paired & synced with \(peerName)",
                isSpinner: false,
                tint: palette.checkboxDone
            )

        case .failed(let message):
            VStack(spacing: 12) {
                Label("Couldn't Pair", systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.danger)

                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(palette.fgPrimary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 12) {
                    Button {
                        validationError = nil
                        peerSyncManager.resetPairingProgress()
                        scanResetToken &+= 1
                    } label: {
                        Text("Scan Again")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)

                    Button {
                        validationError = nil
                        peerSyncManager.resetPairingProgress()
                        showManualEntry = true
                    } label: {
                        Text("Paste URI")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .scratchbufGlassSurface(palette: palette, cornerRadius: 18, interactive: false)
        }
    }

    private func qrProgressPill(title: String, isSpinner: Bool, tint: Color) -> some View {
        HStack(spacing: 12) {
            if isSpinner {
                ProgressView()
                    .tint(tint)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
            }
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.fgPrimary)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .scratchbufGlassSurface(palette: palette, cornerRadius: 18, interactive: false)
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
                        Text(sessionFailureMessage ?? "Paste the pairing URI shown on your other device to pair.")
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

    private func handleScannedCandidate(_ candidate: String, isValid: Bool) {
        guard isValid else {
            validationError = "Not a valid *scratch* pairing QR code."
            return
        }
        validationError = nil
        onScannedURI(candidate, true)
    }

    private func handleCameraSessionFailure(_ message: String) {
        sessionFailureMessage = message
        cameraState = .unavailable
        showManualEntry = true
    }

    private func submitManualURI() {
        let trimmed = manualURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ScratchbufSyncBridge.isValidPairingURI(trimmed) else {
            validationError = "Invalid pairing URI. Expected scratchsync://pair/v1?..."
            return
        }
        validationError = nil
        onScannedURI(trimmed, false)
        onDismiss()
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
    var session: AVCaptureSession?
    var metadataOutput: AVCaptureMetadataOutput?
    var isTornDown: Bool = false

    func teardownOnSessionQueue() {
        isTornDown = true
        metadataOutput?.setMetadataObjectsDelegate(nil, queue: nil)
        metadataOutput = nil
        if let session, session.isRunning {
            session.stopRunning()
        }
        session = nil
    }
}

private final class CaptureSetupResult: @unchecked Sendable {
    let session: AVCaptureSession
    let device: AVCaptureDevice

    init(session: AVCaptureSession, device: AVCaptureDevice) {
        self.session = session
        self.device = device
    }
}

private final class QRMetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private struct State: Sendable {
        var didEmit: Bool = false
        var lastInvalidPayload: String?
        var lastInvalidEmitUptime: TimeInterval = -.greatestFiniteMagnitude
    }

    private static let invalidThrottleInterval: TimeInterval = 1.0

    private let state = OSAllocatedUnfairLock<State>(initialState: State())
    private let onDetected: @Sendable (String, Bool) -> Void

    init(onDetected: @escaping @Sendable (String, Bool) -> Void) {
        self.onDetected = onDetected
        super.init()
    }

    func reset() {
        state.withLock {
            $0.didEmit = false
            $0.lastInvalidPayload = nil
            $0.lastInvalidEmitUptime = -.greatestFiniteMagnitude
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !state.withLock({ $0.didEmit }) else { return }

        for obj in metadataObjects {
            guard let readable = obj as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let stringValue = readable.stringValue else {
                continue
            }
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let isValid = ScratchbufSyncBridge.isValidPairingURI(trimmed)
            if isValid {
                let shouldEmit = state.withLock { current -> Bool in
                    if current.didEmit { return false }
                    current.didEmit = true
                    return true
                }
                if shouldEmit {
                    onDetected(trimmed, true)
                }
                return
            } else {
                let now = ProcessInfo.processInfo.systemUptime
                let shouldEmitInvalid = state.withLock { current -> Bool in
                    if current.didEmit { return false }
                    if current.lastInvalidPayload == trimmed { return false }
                    if (now - current.lastInvalidEmitUptime) < Self.invalidThrottleInterval { return false }
                    current.lastInvalidPayload = trimmed
                    current.lastInvalidEmitUptime = now
                    return true
                }
                if shouldEmitInvalid {
                    onDetected(trimmed, false)
                }
                return
            }
        }
    }
}

@MainActor
private final class QRScannerViewController: UIViewController {
    private let sessionBox = CaptureSessionBox()
    private let sessionQueue = DispatchQueue(label: "com.theesfeld.scratchbuf.qr.session")
    private let metadataQueue = DispatchQueue(label: "com.theesfeld.scratchbuf.qr.metadata")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private let relay: QRMetadataRelay
    private let onSessionFailed: @MainActor @Sendable (String) -> Void
    private var hasStartedConfiguration = false
    private var isVisible = false
    private var isTornDown = false

    init(
        onCodeDetected: @escaping @MainActor (String, Bool) -> Void,
        onSessionFailed: @escaping @MainActor @Sendable (String) -> Void
    ) {
        self.onSessionFailed = onSessionFailed
        self.relay = QRMetadataRelay { code, isValid in
            Task { @MainActor in
                onCodeDetected(code, isValid)
            }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let box = sessionBox
        sessionQueue.async {
            box.teardownOnSessionQueue()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSessionIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        if let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelPreview {
            applyPreviewRotationAngle(angle)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !isTornDown else { return }
        isVisible = true
        relay.reset()
        let box = sessionBox
        sessionQueue.async {
            guard !box.isTornDown, let session = box.session, !session.isRunning else { return }
            session.startRunning()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        let box = sessionBox
        sessionQueue.async {
            if let session = box.session, session.isRunning {
                session.stopRunning()
            }
        }
    }

    func resetScanner() {
        relay.reset()
    }

    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        isVisible = false
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotationCoordinator = nil
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        let box = sessionBox
        sessionQueue.async {
            box.teardownOnSessionQueue()
        }
    }

    private func applyPreviewRotationAngle(_ angle: CGFloat) {
        guard let connection = previewLayer?.connection,
              connection.isVideoRotationAngleSupported(angle) else {
            return
        }
        connection.videoRotationAngle = angle
    }

    private func configureSessionIfNeeded() {
        guard !hasStartedConfiguration, !isTornDown else { return }
        hasStartedConfiguration = true

        let box = sessionBox
        let relay = self.relay
        let metadataQueue = self.metadataQueue
        let failHandler = self.onSessionFailed

        sessionQueue.async { [weak self] in
            guard !box.isTornDown else { return }
            let session = AVCaptureSession()
            session.beginConfiguration()

            guard let videoDevice = AVCaptureDevice.default(for: .video) else {
                session.commitConfiguration()
                Task { @MainActor in
                    failHandler("No camera is available. Paste the pairing URI below instead.")
                }
                return
            }

            let videoInput: AVCaptureDeviceInput
            do {
                videoInput = try AVCaptureDeviceInput(device: videoDevice)
            } catch {
                session.commitConfiguration()
                let message = "Camera could not be started (it may be in use by another app or Split View). Paste the pairing URI below instead."
                Task { @MainActor in
                    failHandler(message)
                }
                return
            }

            guard session.canAddInput(videoInput) else {
                session.commitConfiguration()
                Task { @MainActor in
                    failHandler("Camera input could not be attached. Paste the pairing URI below instead.")
                }
                return
            }
            session.addInput(videoInput)

            let metadataOutput = AVCaptureMetadataOutput()
            guard session.canAddOutput(metadataOutput) else {
                session.commitConfiguration()
                Task { @MainActor in
                    failHandler("QR metadata scanner could not be attached. Paste the pairing URI below instead.")
                }
                return
            }
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(relay, queue: metadataQueue)
            guard metadataOutput.availableMetadataObjectTypes.contains(.qr) else {
                metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
                session.commitConfiguration()
                Task { @MainActor in
                    failHandler("QR code scanning is unsupported on this camera. Paste the pairing URI below instead.")
                }
                return
            }
            metadataOutput.metadataObjectTypes = [.qr]
            session.commitConfiguration()

            box.session = session
            box.metadataOutput = metadataOutput
            let setupResult = CaptureSetupResult(session: session, device: videoDevice)

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.attachConfiguredSession(setupResult)
            }
        }
    }

    private func attachConfiguredSession(_ setup: CaptureSetupResult) {
        guard !isTornDown else {
            let box = sessionBox
            sessionQueue.async {
                box.teardownOnSessionQueue()
            }
            return
        }

        let layer = AVCaptureVideoPreviewLayer(session: setup.session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        let coordinator = AVCaptureDevice.RotationCoordinator(device: setup.device, previewLayer: layer)
        applyPreviewRotationAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.new]
        ) { [weak self] coord, change in
            let angle = change.newValue ?? coord.videoRotationAngleForHorizonLevelPreview
            Task { @MainActor [weak self] in
                self?.applyPreviewRotationAngle(angle)
            }
        }

        if isVisible {
            let box = sessionBox
            sessionQueue.async {
                guard !box.isTornDown, let session = box.session, !session.isRunning else { return }
                session.startRunning()
            }
        }
    }
}

private struct QRCodeCameraView: UIViewControllerRepresentable {
    let scanResetToken: Int
    let onCodeDetected: @MainActor (String, Bool) -> Void
    let onSessionFailed: @MainActor @Sendable (String) -> Void

    final class Coordinator {
        var lastResetToken: Int

        init(lastResetToken: Int) {
            self.lastResetToken = lastResetToken
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(lastResetToken: scanResetToken)
    }

    func makeUIViewController(context: Context) -> QRScannerViewController {
        QRScannerViewController(
            onCodeDetected: onCodeDetected,
            onSessionFailed: onSessionFailed
        )
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        if context.coordinator.lastResetToken != scanResetToken {
            context.coordinator.lastResetToken = scanResetToken
            uiViewController.resetScanner()
        }
    }

    static func dismantleUIViewController(_ uiViewController: QRScannerViewController, coordinator: Coordinator) {
        uiViewController.teardown()
    }
}
#endif
