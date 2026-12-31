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

    @State private var selectedNearbyPeerForPIN: NearbyPairablePeer?
    @State private var showHostPINSheet = false
    @State private var showDirectPINPairSheet = false
    @State private var showQRScanner = false
    @State private var showLocalQR = false
    @State private var showManualURISheet = false
    @State private var showRemoteManualGroup = false
    @State private var showAdvancedGroup = false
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
        withPairingSheets(withSyncObservers(listContent))
    }

    private var listContent: some View {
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

            if let pending = peerSyncManager.pendingPairingConfirmation, !pending.isResponder {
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

            PeerSyncNearbySection(
                peerSyncManager: peerSyncManager,
                palette: palette,
                onPairNearbyPeer: { peer in
                    haptics.subtleTap()
                    ensurePeerSyncEnabled()
                    peerSyncManager.resetPairingProgress()
                    selectedNearbyPeerForPIN = peer
                },
                onShowPairingCode: {
                    haptics.subtleTap()
                    ensurePeerSyncEnabled()
                    peerSyncManager.startShowingPairingPIN(preferences: preferences, store: store)
                    showHostPINSheet = true
                }
            )

            if !peerSyncManager.pairedPeers.isEmpty || preferences.peerSyncEnabled {
                PeerSyncPairedDevicesSection(
                    peerSyncManager: peerSyncManager,
                    preferences: preferences,
                    palette: palette,
                    onSyncNow: {
                        haptics.subtleTap()
                        peerSyncManager.syncNow()
                    },
                    onEditDetails: { peer in
                        haptics.subtleTap()
                        editingEndpointsPeer = peer
                    },
                    onRequestUnpair: { peer in
                        haptics.warning()
                        pendingUnpairPeer = peer
                    }
                )
            }

            PeerSyncRemoteManualSection(
                isExpanded: $showRemoteManualGroup,
                palette: palette,
                onScanQR: {
                    haptics.subtleTap()
                    ensurePeerSyncEnabled()
                    peerSyncManager.resetPairingProgress()
                    showQRScanner = true
                },
                onShowMyQR: {
                    haptics.subtleTap()
                    ensurePeerSyncEnabled()
                    peerSyncManager.startShowingMyQR(preferences: preferences, store: store)
                    showLocalQR = true
                },
                onPairByDirectPIN: {
                    haptics.subtleTap()
                    ensurePeerSyncEnabled()
                    peerSyncManager.resetPairingProgress()
                    showDirectPINPairSheet = true
                },
                onManualURI: {
                    haptics.subtleTap()
                    ensurePeerSyncEnabled()
                    showManualURISheet = true
                }
            )

            PeerSyncAdvancedSection(
                isExpanded: $showAdvancedGroup,
                preferences: preferences,
                peerSyncManager: peerSyncManager,
                palette: palette
            )
        }
        .scrollContentBackground(.hidden)
        .background(palette.bgCanvas)
        .navigationTitle("Peer Sync")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func ensurePeerSyncEnabled() {
        if !preferences.peerSyncEnabled {
            preferences.peerSyncEnabled = true
        }
        peerSyncManager.resumeIfEnabled(store: store, preferences: preferences, isPrivacyLocked: false)
    }

    private func withSyncObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: preferences.peerSyncEnabled) { _, _ in
                peerSyncManager.updateTransports(store: store, preferences: preferences, isPrivacyLocked: false)
            }
            .onChange(of: preferences.peerSyncMdnsEnabled) { _, _ in
                peerSyncManager.updateTransports(store: store, preferences: preferences, isPrivacyLocked: false)
            }
            .onChange(of: preferences.peerSyncBluetoothEnabled) { _, enabled in
                peerSyncManager.updateBluetoothEnabled(enabled)
            }
            .onDisappear {
                peerSyncManager.stopShowingMyQR()
                peerSyncManager.stopShowingPairingPIN()
                if peerSyncManager.pendingPairingConfirmation != nil, !peerSyncManager.isPairingInProgress {
                    peerSyncManager.cancelActivePairing()
                }
            }
    }

    private func withPairingSheets<Content: View>(_ content: Content) -> some View {
        content
            .sheet(item: $selectedNearbyPeerForPIN, onDismiss: {
                peerSyncManager.resetPairingProgress()
            }) { peer in
                NearbyPINEntrySheet(
                    peer: peer,
                    store: store,
                    preferences: preferences,
                    peerSyncManager: peerSyncManager,
                    palette: palette,
                    onClose: {
                        selectedNearbyPeerForPIN = nil
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationBackground(palette.bgCanvas)
            }
            .sheet(isPresented: $showHostPINSheet, onDismiss: {
                peerSyncManager.stopShowingPairingPIN()
                peerSyncManager.resetPairingProgress()
            }) {
                ShowPairingCodeSheet(
                    store: store,
                    preferences: preferences,
                    peerSyncManager: peerSyncManager,
                    palette: palette,
                    onClose: {
                        showHostPINSheet = false
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationBackground(palette.bgCanvas)
            }
            .sheet(isPresented: $showDirectPINPairSheet, onDismiss: {
                peerSyncManager.resetPairingProgress()
            }) {
                DirectPINPairSheet(
                    store: store,
                    preferences: preferences,
                    peerSyncManager: peerSyncManager,
                    palette: palette,
                    onClose: {
                        showDirectPINPairSheet = false
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationBackground(palette.bgCanvas)
            }
            .sheet(isPresented: $showQRScanner, onDismiss: {
                peerSyncManager.resetPairingProgress()
            }) {
                QRScannerSheet(
                    peerSyncManager: peerSyncManager,
                    palette: palette,
                    onScannedURI: { uri, fromCameraQR in
                        peerSyncManager.startPairingWithURI(
                            uri,
                            fromCameraQR: fromCameraQR,
                            preferences: preferences,
                            store: store
                        )
                    },
                    onDismiss: {
                        showQRScanner = false
                    }
                )
                .presentationBackground(palette.bgCanvas)
            }
            .sheet(isPresented: $showLocalQR, onDismiss: {
                peerSyncManager.stopShowingMyQR()
                peerSyncManager.resetPairingProgress()
            }) {
                LocalPairingQRSheet(
                    store: store,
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
                        peerSyncManager.startPairingWithURI(
                            uri,
                            fromCameraQR: false,
                            preferences: preferences,
                            store: store
                        )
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
                    Text(verbatim: "Remove \"\(peer.name)\" (\(peer.shortID)) and delete its pairwise key from this device's Keychain?")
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
            Toggle("Peer Sync", isOn: $preferences.peerSyncEnabled)
                .listRowBackground(palette.bgElevated)
        } footer: {
            Text(verbatim: "Direct post-quantum encrypted sync (ML-KEM-1024) · No cloud")
        }
    }
}

// MARK: - Calm Saved-Copy Banner Section

private struct PeerSyncConflictBannerSection: View {
    let message: String
    let palette: ScratchbufPalette
    let onOpenArchives: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(verbatim: message)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.fgPrimary)
                } icon: {
                    Image(systemName: "doc.on.doc.fill")
                        .foregroundStyle(palette.accent)
                }

                HStack(spacing: 12) {
                    Button("View Saved Copy", action: onOpenArchives)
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

// MARK: - Section 2: Nearby (Primary Zero-QR Flow)

private struct PeerSyncNearbySection: View {
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette
    let onPairNearbyPeer: @MainActor (NearbyPairablePeer) -> Void
    let onShowPairingCode: @MainActor () -> Void

    var body: some View {
        Section("Nearby") {
            if peerSyncManager.nearbyPairablePeers.isEmpty {
                Text("Open Settings → Peer Sync on your other device on the same Wi-Fi.")
                    .font(.footnote)
                    .foregroundStyle(palette.fgSecondary)
                    .listRowBackground(palette.bgElevated)
            } else {
                ForEach(peerSyncManager.nearbyPairablePeers) { peer in
                    NearbyPeerRow(
                        peer: peer,
                        palette: palette,
                        onPair: { onPairNearbyPeer(peer) }
                    )
                    .listRowBackground(palette.bgElevated)
                }
            }

            Button(action: onShowPairingCode) {
                Label("Show Pairing Code", systemImage: "number.square")
                    .font(.subheadline.weight(.medium))
            }
            .listRowBackground(palette.bgElevated)
        }
    }
}

private struct NearbyPeerRow: View {
    let peer: NearbyPairablePeer
    let palette: ScratchbufPalette
    let onPair: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer")
                .font(.title3)
                .foregroundStyle(peer.readyToPair ? palette.accent : palette.fgSecondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.fgPrimary)
                    .lineLimit(1)
                Text(peer.readyToPair ? "Ready to pair" : "Nearby on Wi-Fi")
                    .font(.caption)
                    .foregroundStyle(peer.readyToPair ? palette.accent : palette.fgSecondary)
            }

            Spacer(minLength: 8)

            Button(action: onPair) {
                Text("Pair")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(palette.accent)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Section 3: Paired Devices

private struct PeerSyncPairedDevicesSection: View {
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let onSyncNow: @MainActor () -> Void
    let onEditDetails: @MainActor (PairedPeerRecord) -> Void
    let onRequestUnpair: @MainActor (PairedPeerRecord) -> Void

    var body: some View {
        Section {
            if peerSyncManager.pairedPeers.isEmpty {
                Text("No paired devices yet.")
                    .font(.footnote)
                    .foregroundStyle(palette.fgSecondary)
                    .listRowBackground(palette.bgElevated)
            } else {
                ForEach(peerSyncManager.pairedPeers) { peer in
                    PairedPeerRowView(
                        peer: peer,
                        transports: peerSyncManager.transportFlags(for: peer, preferences: preferences),
                        palette: palette,
                        onEditDetails: { onEditDetails(peer) },
                        onUnpair: { onRequestUnpair(peer) }
                    )
                    .listRowBackground(palette.bgElevated)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Unpair", role: .destructive) {
                            onRequestUnpair(peer)
                        }
                    }
                }

                Button(action: onSyncNow) {
                    HStack(spacing: 8) {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if peerSyncManager.status == .syncing {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(peerSyncManager.status == .syncing)
                .listRowBackground(palette.bgElevated)
            }
        } header: {
            Text(peerSyncManager.pairedPeers.isEmpty ? "Paired Devices" : "Paired Devices (\(peerSyncManager.pairedPeers.count))")
        }
    }
}

private struct PairedPeerRowView: View {
    let peer: PairedPeerRecord
    let transports: PeerTransportFlags
    let palette: ScratchbufPalette
    let onEditDetails: @MainActor () -> Void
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

            HStack(spacing: 16) {
                Button("Details & Safety Words…", action: onEditDetails)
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

// MARK: - Section 4: Remote or Manual Pairing (Collapsed by Default)

private struct PeerSyncRemoteManualSection: View {
    @Binding var isExpanded: Bool
    let palette: ScratchbufPalette
    let onScanQR: @MainActor () -> Void
    let onShowMyQR: @MainActor () -> Void
    let onPairByDirectPIN: @MainActor () -> Void
    let onManualURI: @MainActor () -> Void

    var body: some View {
        Section {
            DisclosureGroup("Remote or Manual Pairing…", isExpanded: $isExpanded) {
                Button(action: onScanQR) {
                    Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                }

                Button(action: onShowMyQR) {
                    Label("Show This Device's QR", systemImage: "qrcode")
                }

                Button(action: onPairByDirectPIN) {
                    Label("Pair by IP / Tailscale + PIN", systemImage: "network")
                }

                Button(action: onManualURI) {
                    Label("Enter Pairing URI Manually", systemImage: "link")
                }
            }
            .listRowBackground(palette.bgElevated)
        }
    }
}

// MARK: - Section 5: Advanced (Collapsed by Default)

private struct PeerSyncAdvancedSection: View {
    @Binding var isExpanded: Bool
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette

    @State private var deviceNameRefreshTask: Task<Void, Never>?
    @State private var hasPendingDeviceNameRefresh = false

    private var transportSummary: String {
        if let port = peerSyncManager.listeningPort {
            return "TCP port \(port) · \(peerSyncManager.discoveredLANPeerIDs.count) nearby on LAN"
        }
        return peerSyncManager.status.badgeText
    }

    var body: some View {
        Section {
            DisclosureGroup("Advanced", isExpanded: $isExpanded) {
                Toggle("LAN Auto-Discovery (mDNS)", isOn: $preferences.peerSyncMdnsEnabled)

                Toggle(isOn: $preferences.peerSyncBluetoothEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bluetooth LE Proximity Sync")
                        Text("Offline nearby sync via L2CAP CoC")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                }

                LabeledContent("Device Name") {
                    TextField(
                        peerSyncManager.effectiveDeviceName(preferences: preferences),
                        text: $preferences.peerSyncDeviceName
                    )
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(palette.fgPrimary)
                    .submitLabel(.done)
                    .onSubmit {
                        commitDeviceNameRefresh()
                    }
                    .onChange(of: preferences.peerSyncDeviceName) { _, _ in
                        scheduleDeviceNameRefresh()
                    }
                    .onDisappear {
                        if hasPendingDeviceNameRefresh {
                            commitDeviceNameRefresh()
                        } else {
                            deviceNameRefreshTask?.cancel()
                            deviceNameRefreshTask = nil
                        }
                    }
                }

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

                LabeledContent("Transport") {
                    Text(verbatim: transportSummary)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(palette.fgSecondary)
                }
            }
            .listRowBackground(palette.bgElevated)
        }
    }

    private func scheduleDeviceNameRefresh() {
        hasPendingDeviceNameRefresh = true
        deviceNameRefreshTask?.cancel()
        deviceNameRefreshTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            commitDeviceNameRefresh()
        }
    }

    private func commitDeviceNameRefresh() {
        deviceNameRefreshTask?.cancel()
        deviceNameRefreshTask = nil
        hasPendingDeviceNameRefresh = false
        peerSyncManager.refreshBonjourAdvertisement(deviceName: preferences.peerSyncDeviceName)
    }
}

// MARK: - Manual URI 6-Word SAS Verification Card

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

// MARK: - Joiner 6-Digit PIN Entry Sheet (Auto-Submits on 6th Digit)

private struct NearbyPINEntrySheet: View {
    let peer: NearbyPairablePeer
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette
    let onClose: @MainActor () -> Void

    @State private var digits: String = ""
    @State private var autoDismissTask: Task<Void, Never>?
    @FocusState private var isPinFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                switch peerSyncManager.pairingProgress {
                case .idle:
                    pinEntryBody
                case .connecting:
                    PairingProgressCard(
                        title: "Connecting to \(peer.name)…",
                        subtitle: "Establishing direct LAN channel",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )
                case .securing:
                    PairingProgressCard(
                        title: "Securing (ML-KEM-1024)…",
                        subtitle: "Post-quantum hybrid key exchange",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )
                case .syncing:
                    PairingProgressCard(
                        title: "Syncing *scratch*…",
                        subtitle: "Merging buffers safely",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )
                case .succeeded(let name, _):
                    PairingProgressCard(
                        title: "Paired & synced",
                        subtitle: name,
                        isSpinner: false,
                        tint: palette.checkboxDone,
                        palette: palette
                    )
                case .failed(let message):
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(palette.danger)
                        Text(verbatim: message)
                            .font(.subheadline)
                            .foregroundStyle(palette.fgPrimary)
                            .multilineTextAlignment(.center)
                        Button {
                            digits = ""
                            peerSyncManager.resetPairingProgress()
                            isPinFocused = true
                        } label: {
                            Text("Try Again")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                                .frame(minWidth: 160, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                    }
                    .padding(.top, 20)
                }

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bgCanvas)
            .navigationTitle("Pair with \(peer.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        autoDismissTask?.cancel()
                        peerSyncManager.cancelActivePairing()
                        onClose()
                    }
                }
            }
            .onAppear {
                isPinFocused = true
            }
            .onChange(of: peerSyncManager.pairingProgress) { _, newStep in
                if case .succeeded = newStep {
                    #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    autoDismissTask?.cancel()
                    autoDismissTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1100))
                        guard !Task.isCancelled else { return }
                        onClose()
                    }
                }
            }
            .onDisappear {
                autoDismissTask?.cancel()
                autoDismissTask = nil
            }
        }
    }

    private var pinEntryBody: some View {
        VStack(spacing: 18) {
            Text(verbatim: "Enter the 6-digit code shown on \(peer.name)")
                .font(.subheadline)
                .foregroundStyle(palette.fgSecondary)
                .multilineTextAlignment(.center)

            PINDigitSlotsView(digits: digits, palette: palette)
                .onTapGesture {
                    isPinFocused = true
                }

            TextField("6-digit code", text: $digits)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($isPinFocused)
                .opacity(0.01)
                .frame(width: 1, height: 1)
                .accessibilityLabel("6-digit pairing code")
                .onChange(of: digits) { _, newValue in
                    let filtered = String(newValue.filter(\.isASCII).filter(\.isNumber).prefix(6))
                    if filtered != newValue {
                        digits = filtered
                    }
                    if filtered.count == 6 {
                        isPinFocused = false
                        peerSyncManager.pairWithNearbyPeer(
                            peer,
                            pin: filtered,
                            preferences: preferences,
                            store: store
                        )
                    }
                }

            Text("Post-quantum encrypted (SPAKE2 + ML-KEM-1024)")
                .font(.caption)
                .foregroundStyle(palette.fgSecondary)
        }
        .padding(.top, 12)
    }
}

private struct PINDigitSlotsView: View {
    let digits: String
    let palette: ScratchbufPalette

    private var chars: [Character] { Array(digits) }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { idx in
                    slot(at: idx)
                }
            }
            HStack(spacing: 8) {
                ForEach(3..<6, id: \.self) { idx in
                    slot(at: idx)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code entry: \(digits.count) of 6 digits entered")
    }

    private func slot(at index: Int) -> some View {
        let char: String = index < chars.count ? String(chars[index]) : ""
        let isActive = (index == chars.count)
        return Text(char.isEmpty ? " " : char)
            .font(.system(size: 28, weight: .bold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(palette.fgPrimary)
            .frame(width: 42, height: 54)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isActive ? palette.accent : palette.fgSecondary.opacity(0.25),
                        lineWidth: isActive ? 2 : 1
                    )
            )
    }
}

// MARK: - Host 6-Digit PIN Display Sheet

private struct ShowPairingCodeSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette
    let onClose: @MainActor () -> Void

    @State private var autoDismissTask: Task<Void, Never>?

    private func formattedPIN(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                switch peerSyncManager.pairingProgress {
                case .idle:
                    if let pin = peerSyncManager.activePairingPIN {
                        VStack(spacing: 14) {
                            Text("Pairing Code")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.fgSecondary)
                                .textCase(.uppercase)

                            Text(verbatim: formattedPIN(pin))
                                .font(.system(size: 46, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(palette.fgPrimary)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 16)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(palette.bgElevated)
                                )
                                .accessibilityLabel("Pairing code \(pin.map(String.init).joined(separator: " "))")

                            if let expiresAt = peerSyncManager.activePairingPINExpiresAt {
                                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                    let remaining = max(0, Int(expiresAt.timeIntervalSince(ctx.date)))
                                    Text(remaining > 0 ? "Waiting for your other device · \(remaining)s" : "Code expired")
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(remaining > 0 ? palette.fgSecondary : palette.danger)
                                }
                            }

                            Text("Single-use code · Post-quantum encrypted (ML-KEM-1024). Visible on Wi-Fi only while this sheet is open.")
                                .font(.caption)
                                .foregroundStyle(palette.fgSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }
                        .padding(.top, 12)
                    } else {
                        ProgressView("Generating Code…")
                            .padding(.top, 36)
                    }

                case .connecting, .securing:
                    PairingProgressCard(
                        title: "Securing (ML-KEM-1024)…",
                        subtitle: "Verifying pairing code & post-quantum key exchange",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )

                case .syncing:
                    PairingProgressCard(
                        title: "Syncing *scratch*…",
                        subtitle: "Merging buffers safely",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )

                case .succeeded(let name, _):
                    PairingProgressCard(
                        title: "Paired & synced",
                        subtitle: name,
                        isSpinner: false,
                        tint: palette.checkboxDone,
                        palette: palette
                    )

                case .failed(let message):
                    VStack(spacing: 14) {
                        Image(systemName: "number.square")
                            .font(.system(size: 36))
                            .foregroundStyle(palette.fgSecondary)
                        Text(verbatim: message)
                            .font(.subheadline)
                            .foregroundStyle(palette.fgPrimary)
                            .multilineTextAlignment(.center)
                        Button {
                            peerSyncManager.startShowingPairingPIN(preferences: preferences, store: store)
                        } label: {
                            Label("New Code", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                                .frame(minWidth: 160, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                    }
                    .padding(.top, 20)
                }

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bgCanvas)
            .navigationTitle("Show Pairing Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onClose)
                }
            }
            .onChange(of: peerSyncManager.pairingProgress) { _, newStep in
                if case .succeeded = newStep {
                    #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    autoDismissTask?.cancel()
                    autoDismissTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1100))
                        guard !Task.isCancelled else { return }
                        onClose()
                    }
                }
            }
            .onDisappear {
                autoDismissTask?.cancel()
                autoDismissTask = nil
                peerSyncManager.stopShowingPairingPIN()
            }
        }
    }
}

// MARK: - Direct IP / Tailscale + PIN Pairing Sheet

private struct DirectPINPairSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var preferences: ScratchbufPreferences
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette
    let onClose: @MainActor () -> Void

    @State private var endpointText = ""
    @State private var pinText = ""
    @State private var autoDismissTask: Task<Void, Never>?

    private var canSubmit: Bool {
        !endpointText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pinText.filter(\.isASCII).filter(\.isNumber).count == 6
    }

    var body: some View {
        NavigationStack {
            Group {
                switch peerSyncManager.pairingProgress {
                case .idle:
                    List {
                        Section {
                            TextField("100.64.0.10:41820 or [fd00::1]:41820", text: $endpointText)
                                .font(.system(.footnote, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .listRowBackground(palette.bgElevated)

                            TextField("6-digit code", text: $pinText)
                                .font(.system(.title3, design: .monospaced, weight: .semibold))
                                .monospacedDigit()
                                .keyboardType(.numberPad)
                                .onChange(of: pinText) { _, newValue in
                                    let filtered = String(newValue.filter(\.isASCII).filter(\.isNumber).prefix(6))
                                    if filtered != newValue {
                                        pinText = filtered
                                    }
                                }
                                .listRowBackground(palette.bgElevated)
                        } header: {
                            Text("Host & Pairing Code")
                        } footer: {
                            Text("Pair across Tailscale, WireGuard, or direct LAN IP using the 6-digit code shown on the other device.")
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(palette.bgCanvas)

                case .connecting:
                    PairingProgressCard(
                        title: "Connecting…",
                        subtitle: endpointText,
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )
                    .padding(24)

                case .securing:
                    PairingProgressCard(
                        title: "Securing (ML-KEM-1024)…",
                        subtitle: "Post-quantum hybrid key exchange",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )
                    .padding(24)

                case .syncing:
                    PairingProgressCard(
                        title: "Syncing *scratch*…",
                        subtitle: "Merging buffers safely",
                        isSpinner: true,
                        tint: palette.accent,
                        palette: palette
                    )
                    .padding(24)

                case .succeeded(let name, _):
                    PairingProgressCard(
                        title: "Paired & synced",
                        subtitle: name,
                        isSpinner: false,
                        tint: palette.checkboxDone,
                        palette: palette
                    )
                    .padding(24)

                case .failed(let message):
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(palette.danger)
                        Text(verbatim: message)
                            .font(.subheadline)
                            .foregroundStyle(palette.fgPrimary)
                            .multilineTextAlignment(.center)
                        Button {
                            pinText = ""
                            peerSyncManager.resetPairingProgress()
                        } label: {
                            Text("Try Again")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                                .frame(minWidth: 160, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                    }
                    .padding(24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.bgCanvas)
            .navigationTitle("Pair by IP + PIN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        autoDismissTask?.cancel()
                        peerSyncManager.cancelActivePairing()
                        onClose()
                    }
                }
                if peerSyncManager.pairingProgress == .idle {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Pair") {
                            peerSyncManager.pairWithDirectEndpoint(
                                endpointText,
                                pin: pinText,
                                preferences: preferences,
                                store: store
                            )
                        }
                        .disabled(!canSubmit)
                    }
                }
            }
            .onChange(of: peerSyncManager.pairingProgress) { _, newStep in
                if case .succeeded = newStep {
                    #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    autoDismissTask?.cancel()
                    autoDismissTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1100))
                        guard !Task.isCancelled else { return }
                        onClose()
                    }
                }
            }
            .onDisappear {
                autoDismissTask?.cancel()
                autoDismissTask = nil
            }
        }
    }
}

private struct PairingProgressCard: View {
    let title: String
    let subtitle: String
    let isSpinner: Bool
    let tint: Color
    let palette: ScratchbufPalette

    var body: some View {
        VStack(spacing: 14) {
            if isSpinner {
                ProgressView()
                    .controlSize(.large)
                    .tint(tint)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(tint)
            }
            Text(verbatim: title)
                .font(.headline)
                .foregroundStyle(palette.fgPrimary)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.footnote)
                    .foregroundStyle(palette.fgSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(palette.bgElevated)
        )
    }
}

// MARK: - Show Local Device QR Code Sheet (Responder Mode)

private struct LocalPairingQRSheet: View {
    @Bindable var store: ScratchbufStore
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    @Bindable var preferences: ScratchbufPreferences
    let palette: ScratchbufPalette
    let onClose: @MainActor () -> Void

    @State private var autoDismissTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if case .syncing = peerSyncManager.pairingProgress {
                        PairingProgressCard(
                            title: "Syncing *scratch*…",
                            subtitle: "Merging buffers safely",
                            isSpinner: true,
                            tint: palette.accent,
                            palette: palette
                        )
                    } else if case .succeeded(let name, _) = peerSyncManager.pairingProgress {
                        PairingProgressCard(
                            title: "Paired & synced",
                            subtitle: name,
                            isSpinner: false,
                            tint: palette.checkboxDone,
                            palette: palette
                        )
                    } else if let pending = peerSyncManager.pendingPairingConfirmation {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(palette.accent)
                            Text("Securing & Waiting for Other Device…")
                                .font(.headline)
                                .foregroundStyle(palette.accent)
                            Text("If your other device pasted the URI manually, verify these 6 words match:")
                                .font(.footnote)
                                .foregroundStyle(palette.fgSecondary)
                                .multilineTextAlignment(.center)
                            Text(verbatim: pending.sasWords.joined(separator: "  "))
                                .font(.system(.title3, design: .monospaced, weight: .bold))
                                .foregroundStyle(palette.fgPrimary)
                                .multilineTextAlignment(.center)
                                .padding()
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(palette.bgElevated)
                                )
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
                                peerSyncManager.startShowingMyQR(preferences: preferences, store: store)
                            } label: {
                                Label("Regenerate", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                        }
                    } else if peerSyncManager.isGeneratingLocalQR {
                        ProgressView("Generating QR Code…")
                            .padding(.top, 40)
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "qrcode")
                                .font(.system(size: 40))
                                .foregroundStyle(palette.fgSecondary)
                                .accessibilityHidden(true)

                            Text(peerSyncManager.pairingErrorMessage ?? "QR code expired")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(
                                    peerSyncManager.pairingErrorMessage != nil
                                        ? palette.danger
                                        : palette.fgSecondary
                                )
                                .multilineTextAlignment(.center)

                            Button {
                                peerSyncManager.startShowingMyQR(preferences: preferences, store: store)
                            } label: {
                                Label("Regenerate", systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.isDark ? palette.bgCanvas : .white)
                                    .frame(minWidth: 160, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)
                        }
                        .padding(.top, 32)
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
            .onChange(of: peerSyncManager.pairingProgress) { _, newStep in
                if case .succeeded = newStep {
                    #if canImport(UIKit)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    autoDismissTask?.cancel()
                    autoDismissTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1100))
                        guard !Task.isCancelled else { return }
                        onClose()
                    }
                }
            }
            .onDisappear {
                autoDismissTask?.cancel()
                autoDismissTask = nil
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

// MARK: - Peer Details, Safety Words & Direct Remote Endpoints Sheet

private struct PeerEndpointsSheet: View {
    let peerID: String
    let peerName: String
    @Bindable var peerSyncManager: ScratchbufPeerSyncManager
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss
    @State private var newEndpoint = ""
    @State private var errorMsg: String?

    private var peerRecord: PairedPeerRecord? {
        peerSyncManager.pairedPeers.first(where: { $0.peerID == peerID })
    }

    private var endpoints: [String] {
        peerRecord?.endpoints ?? []
    }

    private var safetyWordsList: [String] {
        guard let peer = peerRecord,
              let words = peerSyncManager.safetyWords(for: peer),
              !words.isEmpty else {
            return []
        }
        return words.split(separator: " ").map(String.init)
    }

    private let wordColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    var body: some View {
        NavigationStack {
            List {
                if !safetyWordsList.isEmpty {
                    Section {
                        LazyVGrid(columns: wordColumns, spacing: 8) {
                            ForEach(Array(safetyWordsList.enumerated()), id: \.offset) { index, word in
                                HStack(spacing: 6) {
                                    Text("\(index + 1).")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.fgSecondary)
                                    Text(verbatim: word)
                                        .font(.system(.subheadline, design: .monospaced, weight: .semibold))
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
                        .padding(.vertical, 4)
                        .listRowBackground(palette.bgElevated)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Safety words: \(safetyWordsList.joined(separator: ", "))")
                    } header: {
                        Text("Safety Words")
                    } footer: {
                        Text("Compare these 6 words on both devices anytime to verify you are connected to the right device.")
                    }
                }

                Section {
                    HStack {
                        TextField("100.64.0.10:41820 or [fd00::1]:41820", text: $newEndpoint)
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
