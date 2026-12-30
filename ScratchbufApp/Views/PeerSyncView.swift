// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Peer Sync Settings View

public struct PeerSyncView: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let haptics: HapticsEngine
    let palette: ScratchbufPalette

    @State private var showQRScanner = false
    @State private var showLocalQR = false
    @State private var showManualURISheet = false
    @State private var editingEndpointsPeer: PairedPeerRecord?
    @State private var pendingUnpairPeer: PairedPeerRecord?

    public init(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        peerSyncManager: ScratchbufPeerSyncManager,
        haptics: HapticsEngine,
        palette: ScratchbufPalette
    ) {
        self.store = store
        self.preferences = preferences
        self.peerSyncManager = peerSyncManager
        self.haptics = haptics
        self.palette = palette
    }

    public var body: some View {
        List {
            PeerSyncMasterSection(
                preferences: preferences,
                palette: palette
            )

            if let conflictMsg = peerSyncManager.conflictBannerMessage {
                PeerSyncConflictBannerSection(
                    message: conflictMsg,
                    palette: palette,
                    onOpenArchives: {
                        store.requestOpenArchives()
                    },
                    onDismiss: {
                        peerSyncManager.dismissConflictBanner()
                    }
                )
            }

            if let pending = peerSyncManager.pendingPairingConfirmation {
                PeerSyncSASConfirmationSection(
                    confirmation: pending,
                    isBusy: peerSyncManager.isPairingInProgress,
                    palette: palette,
                    onConfirm: {
                        haptics.commitSuccess()
                        peerSyncManager.confirmActivePairing()
                    },
                    onCancel: {
                        haptics.subtleTap()
                        peerSyncManager.cancelActivePairing()
                    }
                )
            }

            if preferences.peerSyncEnabled {
                PeerSyncStatusAndActionsSection(
                    peerSyncManager: peerSyncManager,
                    haptics: haptics,
                    palette: palette,
                    onSyncNow: {
                        haptics.subtleTap()
                        peerSyncManager.syncNow()
                    },
                    onScanQR: {
                        haptics.subtleTap()
                        showQRScanner = true
                    },
                    onShowMyQR: {
                        haptics.subtleTap()
                        peerSyncManager.startShowingMyQR(preferences: preferences)
                        showLocalQR = true
                    },
                    onManualURI: {
                        haptics.subtleTap()
                        showManualURISheet = true
                    }
                )

                PeerSyncPairedDevicesSection(
                    peerSyncManager: peerSyncManager,
                    preferences: preferences,
                    palette: palette,
                    onEditEndpoints: { peer in
                        haptics.subtleTap()
                        editingEndpointsPeer = peer
                    },
                    onRequestUnpair: { peer in
                        haptics.warning()
                        pendingUnpairPeer = peer
                    }
                )

                PeerSyncTransportsSection(
                    preferences: preferences,
                    peerSyncManager: peerSyncManager,
                    palette: palette
                )
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.bgCanvas)
        .navigationTitle("Peer Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: preferences.peerSyncEnabled) { _, _ in
            peerSyncManager.updateTransports(store: store, preferences: preferences, isPrivacyLocked: false)
        }
        .onChange(of: preferences.peerSyncMdnsEnabled) { _, _ in
            peerSyncManager.updateTransports(store: store, preferences: preferences, isPrivacyLocked: false)
        }
        .onChange(of: preferences.peerSyncBluetoothEnabled) { _, _ in
            peerSyncManager.updateTransports(store: store, preferences: preferences, isPrivacyLocked: false)
        }
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet(
                palette: palette,
                onScannedURI: { uri in
                    showQRScanner = false
                    peerSyncManager.startPairingWithURI(uri, preferences: preferences)
                },
                onCancel: {
                    showQRScanner = false
                }
            )
            .presentationBackground(palette.bgCanvas)
        }
        .sheet(isPresented: $showLocalQR, onDismiss: {
            if peerSyncManager.pendingPairingConfirmation == nil {
                peerSyncManager.stopShowingMyQR()
            }
        }) {
            LocalPairingQRSheet(
                peerSyncManager: peerSyncManager,
                preferences: preferences,
                palette: palette,
                onClose: {
                    showLocalQR = false
                }
            )
            .presentationDetents([.large])
            .presentationBackground(palette.bgCanvas)
        }
        .sheet(isPresented: $showManualURISheet) {
            ManualPairingURISheet(
                palette: palette,
                onSubmit: { uri in
                    showManualURISheet = false
                    peerSyncManager.startPairingWithURI(uri, preferences: preferences)
                },
                onCancel: {
                    showManualURISheet = false
                }
            )
            .presentationDetents([.medium, .large])
            .presentationBackground(palette.bgCanvas)
        }
        .sheet(item: $editingEndpointsPeer) { peer in
            PeerEndpointsSheet(
                peerID: peer.peerID,
                peerName: peer.name,
                peerSyncManager: peerSyncManager,
                palette: palette
            )
            .presentationDetents([.medium, .large])
            .presentationBackground(palette.bgCanvas)
        }
        .alert(
            "Unpair Device?",
            isPresented: Binding(
                get: { pendingUnpairPeer != nil },
                set: { if !$0 { pendingUnpairPeer = nil } }
            )
        ) {
            Button("Unpair", role: .destructive) {
                if let peer = pendingUnpairPeer {
                    peerSyncManager.unpairPeer(peerID: peer.peerID)
                }
                pendingUnpairPeer = nil
            }
            Button("Cancel", role: .cancel) {
                pendingUnpairPeer = nil
            }
        } message: {
            if let peer = pendingUnpairPeer {
                Text(verbatim: "Remove \"\(peer.name)\" (\(peer.shortID)) and delete its pairwise Noise key from this device's Keychain?")
            }
        }
    }
}

// MARK: - Section 1: Master Toggle

private struct PeerSyncMasterSection: View {
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette

    var body: some View {
        Section {
            Toggle("Enable Peer Sync", isOn: $preferences.peerSyncEnabled)
                .listRowBackground(palette.bgElevated)
        } header: {
            Text("Zero-Server Peer Sync")
        } footer: {
            Text(verbatim: "Off by default. Syncs *scratch* directly between your own paired devices with end-to-end Noise encryption and zero cloud servers. Keys stay strictly on this device's Keychain (unlocked only) and pause automatically on Biometric Lock.")
        }
    }
}

// MARK: - Conflict Banner Section

private struct PeerSyncConflictBannerSection: View {
    let message: String
    let palette: ScratchbufPalette
    let onOpenArchives: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(message)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.fgPrimary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.ghostFG)
                }

                HStack(spacing: 12) {
                    Button("Open Archives", action: onOpenArchives)
                        .font(.footnote.weight(.semibold))
                    Spacer()
                    Button("Dismiss", action: onDismiss)
                        .font(.footnote)
                        .foregroundStyle(palette.fgSecondary)
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(palette.bgElevated)
        }
    }
}

// MARK: - Section 2: Status & Quick Actions

private struct PeerSyncStatusAndActionsSection: View {
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let haptics: HapticsEngine
    let palette: ScratchbufPalette
    let onSyncNow: @MainActor () -> Void
    let onScanQR: @MainActor () -> Void
    let onShowMyQR: @MainActor () -> Void
    let onManualURI: @MainActor () -> Void

    private var statusTint: Color {
        switch peerSyncManager.status {
        case .synced: palette.checkboxDone
        case .listening, .syncing: palette.accent
        case .conflict: palette.ghostFG
        case .error: palette.danger
        case .offline: palette.fgSecondary
        }
    }

    var body: some View {
        Section("Status & Pairing") {
            HStack(spacing: 10) {
                Image(systemName: peerSyncManager.status.systemImage)
                    .foregroundStyle(statusTint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peerSyncManager.status.badgeText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.fgPrimary)
                    if let port = peerSyncManager.listeningPort {
                        Text(verbatim: "TCP port \(port) · \(peerSyncManager.discoveredLANPeerIDs.count) nearby on LAN")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(palette.fgSecondary)
                    } else if case .error(let msg) = peerSyncManager.status {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(palette.danger)
                    }
                }
                Spacer()
                if peerSyncManager.status == .syncing || peerSyncManager.isPairingInProgress {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .listRowBackground(palette.bgElevated)

            if let pairingError = peerSyncManager.pairingErrorMessage, !pairingError.isEmpty {
                Text(pairingError)
                    .font(.caption)
                    .foregroundStyle(palette.danger)
                    .listRowBackground(palette.bgElevated)
            }

            Button(action: onSyncNow) {
                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(peerSyncManager.pairedPeers.isEmpty || peerSyncManager.status == .syncing)
            .listRowBackground(palette.bgElevated)

            Button(action: onScanQR) {
                Label("Pair New Device (Scan QR)", systemImage: "qrcode.viewfinder")
            }
            .listRowBackground(palette.bgElevated)

            Button(action: onShowMyQR) {
                Label("Show This Device's QR", systemImage: "qrcode")
            }
            .listRowBackground(palette.bgElevated)

            Button(action: onManualURI) {
                Label("Enter Pairing URI Manually", systemImage: "link")
            }
            .listRowBackground(palette.bgElevated)
        }
    }
}

// MARK: - Section 3: Active Pairing 6-Word SAS Verification Card

private struct PeerSyncSASConfirmationSection: View {
    let confirmation: PendingPairingConfirmation
    let isBusy: Bool
    let palette: ScratchbufPalette
    let onConfirm: @MainActor () -> Void
    let onCancel: @MainActor () -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    private var sasFont: Font {
        #if canImport(UIKit)
        if UIFont(name: "IntelOneMono-Bold", size: 18) != nil {
            return .custom("IntelOneMono-Bold", size: 18, relativeTo: .headline)
        }
        #endif
        return .system(.headline, design: .monospaced, weight: .bold)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label("Verify Pairing Words", systemImage: "checkmark.shield.fill")
                    .font(.headline)
                    .foregroundStyle(palette.accent)

                Text(verbatim: "Confirm that all 6 words below match exactly on \"\(confirmation.peerName)\" before trusting it:")
                    .font(.footnote)
                    .foregroundStyle(palette.fgSecondary)

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(Array(confirmation.sasWords.enumerated()), id: \.offset) { index, word in
                        HStack(spacing: 6) {
                            Text("\(index + 1).")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.fgSecondary)
                            Text(verbatim: word)
                                .font(sasFont)
                                .foregroundStyle(palette.fgPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.bgCodePill)
                        )
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Verification words: \(confirmation.sasWords.joined(separator: ", "))")

                Button(action: onConfirm) {
                    Text(isBusy ? "Confirming…" : "Words Match — Trust Device")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .disabled(isBusy)

                Button("Cancel", role: .destructive, action: onCancel)
                    .frame(maxWidth: .infinity)
                    .disabled(isBusy)
            }
            .padding(.vertical, 6)
            .listRowBackground(palette.bgElevated)
        } header: {
            Text("Pairing Confirmation Required")
        }
    }
}

// MARK: - Section 4: Paired Devices List

private struct PeerSyncPairedDevicesSection: View {
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let onEditEndpoints: @MainActor (PairedPeerRecord) -> Void
    let onRequestUnpair: @MainActor (PairedPeerRecord) -> Void

    var body: some View {
        Section {
            if peerSyncManager.pairedPeers.isEmpty {
                Text("No paired devices yet. Scan a QR code or show this device's QR code to pair.")
                    .font(.footnote)
                    .foregroundStyle(palette.fgSecondary)
                    .listRowBackground(palette.bgElevated)
            } else {
                ForEach(peerSyncManager.pairedPeers) { peer in
                    PairedPeerRowView(
                        peer: peer,
                        transports: peerSyncManager.transportFlags(for: peer, preferences: preferences),
                        palette: palette,
                        onEditEndpoints: { onEditEndpoints(peer) },
                        onUnpair: { onRequestUnpair(peer) }
                    )
                    .listRowBackground(palette.bgElevated)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Unpair", role: .destructive) {
                            onRequestUnpair(peer)
                        }
                    }
                }
            }
        } header: {
            Text("Paired Devices (\(peerSyncManager.pairedPeers.count))")
        }
    }
}

private struct PairedPeerRowView: View {
    let peer: PairedPeerRecord
    let transports: PeerTransportFlags
    let palette: ScratchbufPalette
    let onEditEndpoints: @MainActor () -> Void
    let onUnpair: @MainActor () -> Void

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt
    }()

    private var lastSyncedSummary: String {
        guard peer.lastSeenUnix > 0 else { return "Never synced" }
        let date = Date(timeIntervalSince1970: TimeInterval(peer.lastSeenUnix))
        if Date().timeIntervalSince(date) < 60 {
            return "Synced just now"
        }
        return "Synced \(Self.relativeFormatter.localizedString(for: date, relativeTo: Date()))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(peer.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.fgPrimary)
                Spacer(minLength: 8)
                Text(verbatim: peer.shortID)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(palette.fgSecondary)
            }

            HStack(spacing: 6) {
                Text(lastSyncedSummary)
                    .font(.caption)
                    .foregroundStyle(palette.fgSecondary)
                Spacer(minLength: 4)
                if transports.contains(.lan) {
                    transportBadge("LAN", color: palette.checkboxDone)
                }
                if transports.contains(.direct) {
                    transportBadge("Direct", color: palette.accent)
                }
                if transports.contains(.bluetooth) {
                    transportBadge("BLE", color: palette.codeInk)
                }
            }

            if !peer.endpoints.isEmpty {
                Text(verbatim: peer.endpoints.joined(separator: " · "))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(palette.fgSecondary)
                    .lineLimit(2)
            }

            HStack(spacing: 16) {
                Button("Remote Endpoints…", action: onEditEndpoints)
                    .font(.caption.weight(.medium))
                Spacer()
                Button("Unpair", role: .destructive, action: onUnpair)
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private func transportBadge(_ label: String, color: Color) -> some View {
        Text(verbatim: label)
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(color.opacity(0.14))
            )
    }
}

// MARK: - Section 5: Transports & Identity

private struct PeerSyncTransportsSection: View {
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette

    var body: some View {
        Section {
            Toggle("LAN Auto-Discovery (mDNS)", isOn: $preferences.peerSyncMdnsEnabled)
                .listRowBackground(palette.bgElevated)

            Toggle(isOn: $preferences.peerSyncBluetoothEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bluetooth LE Proximity Sync")
                    Text("Offline nearby sync via L2CAP CoC")
                        .font(.caption)
                        .foregroundStyle(palette.fgSecondary)
                }
            }
            .listRowBackground(palette.bgElevated)

            LabeledContent("Device Name") {
                TextField(
                    peerSyncManager.effectiveDeviceName(preferences: preferences),
                    text: $preferences.peerSyncDeviceName
                )
                .multilineTextAlignment(.trailing)
                .foregroundStyle(palette.fgPrimary)
            }
            .listRowBackground(palette.bgElevated)

            LabeledContent("This Device ID") {
                Button {
                    #if canImport(UIKit)
                    if !peerSyncManager.localPeerID.isEmpty {
                        UIPasteboard.general.string = peerSyncManager.localPeerID
                    }
                    #endif
                } label: {
                    Text(verbatim: peerSyncManager.shortLocalPeerID)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(palette.fgSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy device ID \(peerSyncManager.shortLocalPeerID)")
            }
            .listRowBackground(palette.bgElevated)
        } header: {
            Text("Transports & Identity")
        } footer: {
            Text("Bluetooth LE Proximity Sync is off by default and never requests Bluetooth permission unless enabled. Direct Remote endpoints (Tailscale, WireGuard, IPv6 host:port) work even with mDNS off.")
        }
    }
}

// MARK: - Show Local Device QR Code Sheet (Responder Mode)

private struct LocalPairingQRSheet: View {
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let onClose: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let pending = peerSyncManager.pendingPairingConfirmation {
                        VStack(spacing: 12) {
                            Text("Device Connected — Verify Words")
                                .font(.headline)
                                .foregroundStyle(palette.accent)
                            Text(verbatim: pending.sasWords.joined(separator: "  "))
                                .font(.system(.title3, design: .monospaced, weight: .bold))
                                .foregroundStyle(palette.fgPrimary)
                                .multilineTextAlignment(.center)
                                .padding()
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(palette.bgElevated)
                                )
                            Button {
                                peerSyncManager.confirmActivePairing()
                                onClose()
                            } label: {
                                Text("Words Match — Trust Device")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)
                            Button("Cancel", role: .destructive) {
                                peerSyncManager.cancelActivePairing()
                                onClose()
                            }
                        }
                        .padding()
                    } else if let qr = peerSyncManager.localPairingQR {
                        QRMatrixCanvasView(matrix: qr.matrix)
                            .frame(width: 240, height: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                            .accessibilityLabel("Pairing QR code for \(peerSyncManager.effectiveDeviceName(preferences: preferences))")

                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let remaining = max(0, Int(qr.expiresAt.timeIntervalSince(ctx.date)))
                            Text(remaining > 0 ? "Expires in \(remaining)s" : "Expired — tap Regenerate")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(remaining > 0 ? palette.fgSecondary : palette.danger)
                        }

                        if !qr.endpoints.isEmpty {
                            Text(verbatim: qr.endpoints.joined(separator: "\n"))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(palette.fgSecondary)
                                .multilineTextAlignment(.center)
                        }

                        HStack(spacing: 12) {
                            #if canImport(UIKit)
                            Button {
                                UIPasteboard.general.string = qr.uri
                            } label: {
                                Label("Copy URI", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            #endif

                            Button {
                                peerSyncManager.startShowingMyQR(preferences: preferences)
                            } label: {
                                Label("Regenerate", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        ProgressView("Generating QR Code…")
                            .padding(.top, 40)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background(palette.bgCanvas)
            .navigationTitle("This Device's QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
    }
}

/// Crisp high-contrast black-on-white QR code canvas with a mandatory 4-module quiet zone (ISO/IEC 18004).
private struct QRMatrixCanvasView: View {
    @Environment(\.displayScale) private var displayScale
    let matrix: QRMatrix

    var body: some View {
        Canvas { context, size in
            let quiet = 4
            let totalModules = matrix.size + quiet * 2
            guard totalModules > 0 else { return }

            // Always render pure black modules on pure white paper regardless of dark mode.
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(.white)
            )

            let scale = max(1.0, displayScale)
            let sidePx = floor(min(size.width, size.height) * scale)
            let cellPx = floor(sidePx / CGFloat(totalModules))
            guard cellPx >= 1 else { return }
            let cell = cellPx / scale
            let board = cell * CGFloat(totalModules)
            let originX = floor((size.width - board) * 0.5 * scale) / scale
            let originY = floor((size.height - board) * 0.5 * scale) / scale

            var darkPath = Path()
            for y in 0..<matrix.size {
                for x in 0..<matrix.size where matrix.isDark(x: x, y: y) {
                    let rect = CGRect(
                        x: originX + CGFloat(x + quiet) * cell,
                        y: originY + CGFloat(y + quiet) * cell,
                        width: cell,
                        height: cell
                    )
                    darkPath.addRect(rect)
                }
            }
            context.fill(darkPath, with: .color(.black))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Manual Pairing URI Entry Sheet

private struct ManualPairingURISheet: View {
    let palette: ScratchbufPalette
    let onSubmit: @MainActor (String) -> Void
    let onCancel: @MainActor () -> Void

    @State private var uriText = ""
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("scratchsync://pair/v1?...", text: $uriText, axis: .vertical)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(3...6)
                        .listRowBackground(palette.bgElevated)

                    #if canImport(UIKit)
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            uriText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                            errorMsg = nil
                        }
                    } label: {
                        Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                    }
                    .listRowBackground(palette.bgElevated)
                    #endif

                    if let errorMsg {
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundStyle(palette.danger)
                            .listRowBackground(palette.bgElevated)
                    }
                } header: {
                    Text("Pairing URI")
                } footer: {
                    Text("Paste the pairing URI from your Linux, macOS, or other iOS device.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.bgCanvas)
            .navigationTitle("Enter Pairing URI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair") {
                        let trimmed = uriText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard ScratchbufSyncBridge.isValidPairingURI(trimmed) else {
                            errorMsg = "Invalid pairing URI."
                            return
                        }
                        onSubmit(trimmed)
                    }
                    .disabled(uriText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Per-Peer Direct Remote Endpoints Editor Sheet (Tailscale / WireGuard / IPv6)

private struct PeerEndpointsSheet: View {
    let peerID: String
    let peerName: String
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @State private var newEndpoint = ""
    @State private var errorMsg: String?

    private var endpoints: [String] {
        peerSyncManager.pairedPeers.first(where: { $0.peerID == peerID })?.endpoints ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("100.64.0.10:49210 or [fd00::1]:49210", text: $newEndpoint)
                            .font(.system(.footnote, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Add") {
                            if peerSyncManager.addEndpoint(newEndpoint, forPeerID: peerID) {
                                newEndpoint = ""
                                errorMsg = nil
                            } else {
                                errorMsg = "Enter host:port or [ipv6]:port (port 1–65535)."
                            }
                        }
                        .disabled(newEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .listRowBackground(palette.bgElevated)

                    if let errorMsg {
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundStyle(palette.danger)
                            .listRowBackground(palette.bgElevated)
                    }
                } header: {
                    Text("Add Direct Remote Endpoint")
                } footer: {
                    Text("Add a Tailscale, WireGuard, LAN IP, or IPv6 host:port address for direct encrypted sync without mDNS.")
                }

                Section("Saved Endpoints (\(endpoints.count))") {
                    if endpoints.isEmpty {
                        Text("No direct endpoints saved.")
                            .font(.footnote)
                            .foregroundStyle(palette.fgSecondary)
                            .listRowBackground(palette.bgElevated)
                    } else {
                        ForEach(endpoints, id: \.self) { ep in
                            Text(verbatim: ep)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(palette.fgPrimary)
                                .listRowBackground(palette.bgElevated)
                                .swipeActions(edge: .trailing) {
                                    Button("Delete", role: .destructive) {
                                        peerSyncManager.removeEndpoint(ep, forPeerID: peerID)
                                    }
                                }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.bgCanvas)
            .navigationTitle(peerName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
