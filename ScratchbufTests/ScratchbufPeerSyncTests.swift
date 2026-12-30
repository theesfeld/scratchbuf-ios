// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Testing
@testable import ScratchbufApp

@Suite("ScratchbufSync Rust FFI, Noise Protocol & Peer Sync Manager", .serialized)
struct ScratchbufPeerSyncTests {
    // MARK: - 1. Keypair Generation, Peer ID Determinism & SHA-256

    @Test("Generates non-zero X25519 keypairs with deterministic 32-char lowercase hex peer IDs and redacted debug descriptions")
    func keypairGenerationAndPeerIDDeterminism() throws {
        var kp1 = try ScratchbufSyncBridge.generateKeypair()
        var kp2 = try ScratchbufSyncBridge.generateKeypair()
        defer {
            kp1.zeroizePrivateKey()
            kp2.zeroizePrivateKey()
        }

        #expect(kp1.privateKey.count == ScratchSyncConstants.keyLength)
        #expect(kp1.publicKey.count == ScratchSyncConstants.keyLength)
        #expect(kp1.privateKey != Data(repeating: 0, count: ScratchSyncConstants.keyLength))
        #expect(kp1.publicKey != kp2.publicKey)
        #expect(kp1.peerID.count == 32)
        #expect(kp1.peerID == (try ScratchbufSyncBridge.peerID(for: kp1.publicKey)))
        #expect(kp1.peerID != kp2.peerID)
        #expect(kp1.description.contains("[REDACTED]"))

        let rand = try ScratchbufSyncBridge.randomBytes32()
        #expect(rand.count == ScratchSyncConstants.keyLength)
        #expect(rand != Data(repeating: 0, count: ScratchSyncConstants.keyLength))

        // NIST FIPS 180-4 SHA-256("abc") test vector
        let abcHash = try ScratchbufSyncBridge.sha256Hex(Data("abc".utf8))
        #expect(abcHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // MARK: - 2. Pairing URI Build / Parse Round-Trip & QR Matrix Generation

    @Test("Round-trips pairing URIs and renders valid QR matrices, SVG, UTF-8, and ASCII")
    func pairingURIRoundTripAndQRMatrix() throws {
        var kp = try ScratchbufSyncBridge.generateKeypair()
        var psk = try ScratchbufSyncBridge.randomBytes32()
        defer {
            kp.zeroizePrivateKey()
            ScratchbufSyncBridge.zeroize(&psk)
        }

        let uri = try ScratchbufSyncBridge.buildPairingURI(
            publicKey: kp.publicKey,
            qrPSK: psk,
            deviceName: "TJ's iPhone 17 Pro",
            endpoints: ["192.168.1.42:49210", "[fd00::10]:49210"],
            bleHint: "psm=192",
            expiresUnix: 1_900_000_000
        )
        #expect(uri.hasPrefix("scratchsync://pair/v1?"))
        #expect(ScratchbufSyncBridge.isValidPairingURI(uri))

        var parsed = try ScratchbufSyncBridge.parsePairingURI(uri)
        defer { parsed.zeroizeSecrets() }

        #expect(parsed.publicKey == kp.publicKey)
        #expect(parsed.qrPSK == psk)
        #expect(parsed.peerID == kp.peerID)
        #expect(parsed.deviceName == "TJ's iPhone 17 Pro")
        #expect(parsed.endpoints == ["192.168.1.42:49210", "[fd00::10]:49210"])
        #expect(parsed.bleHint == "psm=192")
        #expect(parsed.expiresUnix == 1_900_000_000)

        // Legacy alias prefix also canonicalizes cleanly
        let aliased = uri.replacingOccurrences(of: "scratchsync://pair/v1?", with: "scratchbuf-pair://v1?")
        #expect(ScratchbufSyncBridge.isValidPairingURI(aliased))
        #expect(!ScratchbufSyncBridge.isValidPairingURI("https://example.com/not-a-pairing-uri"))

        let matrix = try ScratchbufSyncBridge.qrMatrix(for: uri)
        #expect(matrix.size >= 21)
        #expect(matrix.modules.count == matrix.size * matrix.size)
        #expect(matrix.isDark(x: 0, y: 0))

        let svg = try ScratchbufSyncBridge.renderQRSVG(for: uri)
        #expect(svg.hasPrefix("<svg "))
        #expect(svg.contains("fill=\"#FFFFFF\""))

        let utf8 = try ScratchbufSyncBridge.renderQRUTF8(for: uri, ansi: false)
        #expect(!utf8.isEmpty)

        let ascii = try ScratchbufSyncBridge.renderQRASCII(for: uri)
        #expect(ascii.contains("##"))
    }

    // MARK: - 3. Full In-Memory XXpsk3 Pairing Handshake -> SAS -> Identical Session PSK

    @Test("Completes full XXpsk3 pairing handshake with identical 6-word SAS and derived session_psk")
    func fullXXpsk3PairingHandshakeAndSessionPSKDerivation() throws {
        var initiatorKP = try ScratchbufSyncBridge.generateKeypair()
        var responderKP = try ScratchbufSyncBridge.generateKeypair()
        var qrPSK = try ScratchbufSyncBridge.randomBytes32()
        defer {
            initiatorKP.zeroizePrivateKey()
            responderKP.zeroizePrivateKey()
            ScratchbufSyncBridge.zeroize(&qrPSK)
        }

        let initiator = try ScratchPairSession(
            initiatorLocalPrivateKey: initiatorKP.privateKey,
            localPublicKey: initiatorKP.publicKey,
            expectedRemotePublicKey: responderKP.publicKey,
            qrPSK: qrPSK
        )
        let responder = try ScratchPairSession(
            responderLocalPrivateKey: responderKP.privateKey,
            localPublicKey: responderKP.publicKey,
            qrPSK: qrPSK
        )

        // 3-message XXpsk3 handshake
        let msg1 = try initiator.writeHandshake()
        #expect(msg1.count == 48)
        try responder.readHandshake(msg1)

        let msg2 = try responder.writeHandshake()
        try initiator.readHandshake(msg2)

        let msg3 = try initiator.writeHandshake()
        try responder.readHandshake(msg3)

        #expect(initiator.isHandshakeDone)
        #expect(responder.isHandshakeDone)

        // Post-handshake encrypted PairNonce exchange
        let iNonce = try initiator.encryptFrame(msgType: .pairNonce)
        let rDecNonce = try responder.decryptFrame(iNonce)
        #expect(rDecNonce.msgType == .pairNonce)
        #expect(rDecNonce.payload.count == 32)

        let rNonce = try responder.encryptFrame(msgType: .pairNonce)
        let iDecNonce = try initiator.decryptFrame(rNonce)
        #expect(iDecNonce.msgType == .pairNonce)
        #expect(iDecNonce.payload.count == 32)

        // Role-independent 6-word SAS match
        let sasI = try initiator.sasWords()
        let sasR = try responder.sasWords()
        #expect(sasI.count == 6)
        #expect(sasI == sasR)

        // Mutual PairConfirm confirmation
        let iConfirm = try initiator.encryptFrame(msgType: .pairConfirm)
        let rDecConfirm = try responder.decryptFrame(iConfirm)
        #expect(rDecConfirm.msgType == .pairConfirm)

        let rConfirm = try responder.encryptFrame(msgType: .pairConfirm)
        let iDecConfirm = try initiator.decryptFrame(rConfirm)
        #expect(iDecConfirm.msgType == .pairConfirm)

        // Finalized credentials yield identical session_psk (distinct from qr_psk)
        var credsI = try initiator.finalizeCredentials()
        var credsR = try responder.finalizeCredentials()
        defer {
            credsI.zeroizeSecrets()
            credsR.zeroizeSecrets()
        }

        #expect(credsI.peerID == responderKP.peerID)
        #expect(credsR.peerID == initiatorKP.peerID)
        #expect(credsI.remotePublicKey == responderKP.publicKey)
        #expect(credsR.remotePublicKey == initiatorKP.publicKey)
        #expect(credsI.sessionPSK.count == 32)
        #expect(credsI.sessionPSK == credsR.sessionPSK)
        #expect(credsI.sessionPSK != qrPSK)
        #expect(credsI.sasWords == sasI)
        #expect(credsR.sasWords == sasR)
    }

    // MARK: - 4. Full In-Memory IKpsk2 Sync Handshake + SSY1 Transport + Synchronized REKEY

    @Test("Completes IKpsk2 sync handshake, encrypted SSY1 framing, and synchronized REKEY")
    func fullIKpsk2SyncHandshakeTransportAndRekey() throws {
        var alice = try ScratchbufSyncBridge.generateKeypair()
        var bob = try ScratchbufSyncBridge.generateKeypair()
        var sessionPSK = try ScratchbufSyncBridge.randomBytes32()
        defer {
            alice.zeroizePrivateKey()
            bob.zeroizePrivateKey()
            ScratchbufSyncBridge.zeroize(&sessionPSK)
        }

        let initiator = try ScratchSyncSession(
            initiatorLocalPrivateKey: alice.privateKey,
            localPublicKey: alice.publicKey,
            remotePublicKey: bob.publicKey,
            sessionPSK: sessionPSK
        )
        let responder = try ScratchSyncSession(
            responderLocalPrivateKey: bob.privateKey,
            localPublicKey: bob.publicKey
        )

        // 2-message IKpsk2 handshake with deferred PSK lookup
        let msg1 = try initiator.initiatorWriteMsg1()
        #expect(msg1.count == 96)
        let extractedPK = try responder.responderReadMsg1ExtractPeerPK(msg1)
        #expect(extractedPK == alice.publicKey)

        let msg2 = try responder.responderAccept(peerPSK: sessionPSK)
        try initiator.initiatorReadMsg2(msg2)

        // Responder MUST NOT transmit before authenticating Initiator's HELLO
        #expect(throws: ScratchSyncError.invalidState) {
            _ = try responder.encryptFrame(msgType: .syncOffer, payload: Data("{}".utf8))
        }

        // Initiator sends mandatory HELLO (seq 0)
        let helloPayload = Data("{\"peer_id\":\"\(alice.peerID)\"}".utf8)
        let helloCipher = try initiator.encryptFrame(msgType: .hello, payload: helloPayload)
        let decHello = try responder.decryptFrame(helloCipher)
        #expect(decHello.msgType == .hello)
        #expect(decHello.seq == 0)
        #expect(decHello.payload == helloPayload)

        // Bidirectional SSY1 transport frame
        let offerPayload = Data("{\"vv\":{\"\(bob.peerID)\":1}}".utf8)
        let offerCipher = try responder.encryptFrame(msgType: .syncOffer, flags: 0x0002, payload: offerPayload)
        let decOffer = try initiator.decryptFrame(offerCipher)
        #expect(decOffer.msgType == .syncOffer)
        #expect(decOffer.flags == 0x0002)
        #expect(decOffer.seq == 0)
        #expect(decOffer.payload == offerPayload)
        #expect(!initiator.needsRekey)

        // Synchronized REKEY marker + key rotation
        let rekeyCipher = try initiator.encryptFrame(msgType: .rekey)
        try initiator.rekeyOutgoing()
        let decRekey = try responder.decryptFrame(rekeyCipher)
        #expect(decRekey.msgType == .rekey)
        #expect(decRekey.seq == 1)
        try responder.rekeyIncoming()

        // Post-rekey encrypted frame succeeds under rotated keys
        let postPayload = Data("post-rekey-buffer".utf8)
        let postCipher = try initiator.encryptFrame(msgType: .syncBuffer, payload: postPayload)
        let decPost = try responder.decryptFrame(postCipher)
        #expect(decPost.msgType == .syncBuffer)
        #expect(decPost.seq == 2)
        #expect(decPost.payload == postPayload)
    }

    // MARK: - 5. Deterministic 3-Way Merge (Clean & Conflict Archival)

    @Test("Deterministically merges disjoint edits cleanly and archives same-line conflicts with loserHash16")
    func deterministicThreeWayMergeCleanAndConflict() throws {
        let base = "Line 1\nLine 2\nLine 3\n"
        let localClean = "Line 1 (iOS)\nLine 2\nLine 3\n"
        let remoteClean = "Line 1\nLine 2\nLine 3 (Linux)\n"

        let cleanAB = try ScratchbufSyncBridge.mergeText(
            localPeerID: "aaaa1111aaaa1111aaaa1111aaaa1111",
            localText: localClean,
            localVVJSON: "{\"aaaa1111aaaa1111aaaa1111aaaa1111\":1}",
            remotePeerID: "bbbb2222bbbb2222bbbb2222bbbb2222",
            remoteText: remoteClean,
            remoteVVJSON: "{\"bbbb2222bbbb2222bbbb2222bbbb2222\":1}",
            baseText: base
        )
        let cleanBA = try ScratchbufSyncBridge.mergeText(
            localPeerID: "bbbb2222bbbb2222bbbb2222bbbb2222",
            localText: remoteClean,
            localVVJSON: "{\"bbbb2222bbbb2222bbbb2222bbbb2222\":1}",
            remotePeerID: "aaaa1111aaaa1111aaaa1111aaaa1111",
            remoteText: localClean,
            remoteVVJSON: "{\"aaaa1111aaaa1111aaaa1111aaaa1111\":1}",
            baseText: base
        )

        #expect(!cleanAB.isConflict)
        #expect(cleanAB.winnerText == "Line 1 (iOS)\nLine 2\nLine 3 (Linux)\n")
        #expect(cleanAB.winnerText == cleanBA.winnerText)
        #expect(cleanAB.mergedVVJSON == cleanBA.mergedVVJSON)
        #expect(cleanAB.archivedLoserText == nil)
        #expect(cleanAB.loserHash16 == nil)

        // Same-line concurrent collision produces deterministic winner + complete archived loser
        let conflictA = "Line 1 (iOS edit)\nLine 2\nLine 3\n"
        let conflictB = "Line 1 (Linux edit)\nLine 2\nLine 3\n"
        let resAB = try ScratchbufSyncBridge.mergeText(
            localPeerID: "aaaa1111aaaa1111aaaa1111aaaa1111",
            localText: conflictA,
            localVVJSON: "{\"aaaa1111aaaa1111aaaa1111aaaa1111\":2}",
            remotePeerID: "bbbb2222bbbb2222bbbb2222bbbb2222",
            remoteText: conflictB,
            remoteVVJSON: "{\"bbbb2222bbbb2222bbbb2222bbbb2222\":2}",
            baseText: base
        )
        let resBA = try ScratchbufSyncBridge.mergeText(
            localPeerID: "bbbb2222bbbb2222bbbb2222bbbb2222",
            localText: conflictB,
            localVVJSON: "{\"bbbb2222bbbb2222bbbb2222bbbb2222\":2}",
            remotePeerID: "aaaa1111aaaa1111aaaa1111aaaa1111",
            remoteText: conflictA,
            remoteVVJSON: "{\"aaaa1111aaaa1111aaaa1111aaaa1111\":2}",
            baseText: base
        )

        #expect(resAB.isConflict)
        #expect(resBA.isConflict)
        #expect(resAB.winnerText == resBA.winnerText)
        #expect(resAB.archivedLoserText == resBA.archivedLoserText)
        #expect(resAB.loserHash16?.count == 16)
        #expect(resAB.loserHash16 == resBA.loserHash16)
        #expect(resAB.winnerText != resAB.archivedLoserText)
    }

    // MARK: - 6. Security Validators (Attachment Names, mDNS Private-IP Allowlist, Tie-Breaker)

    @Test("Enforces strict attachment filename regex, mDNS private-IP allowlist, and simultaneous-dial tie-breaker")
    func securityValidatorsAndTieBreaker() {
        let validSHA = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        #expect(ScratchbufSyncBridge.validateAttachmentName(validSHA))
        #expect(ScratchbufSyncBridge.validateAttachmentName("\(validSHA).png"))
        #expect(ScratchbufSyncBridge.validateAttachmentName("\(validSHA).pdf"))
        #expect(!ScratchbufSyncBridge.validateAttachmentName("../\(validSHA).png"))
        #expect(!ScratchbufSyncBridge.validateAttachmentName("\(validSHA).PNG"))
        #expect(!ScratchbufSyncBridge.validateAttachmentName("\(validSHA).tar.gz"))
        #expect(!ScratchbufSyncBridge.validateAttachmentName("not-a-sha.png"))

        // Allowed private/LAN/ULA/Link-Local/Tailscale CGNAT IPs
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("192.168.1.42"))
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("10.0.0.5"))
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("172.16.10.20"))
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("169.254.12.34"))
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("100.101.102.103"))
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("fd12:3456:789a::1"))
        #expect(ScratchbufSyncBridge.isAllowedMDNSIP("fe80::1%en0"))

        // Rejected loopback, multicast, unspecified, public IPs
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP("127.0.0.1"))
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP("::1"))
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP("8.8.8.8"))
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP("1.1.1.1"))
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP("0.0.0.0"))
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP("224.0.0.251"))

        // Simultaneous-dial tie-breaker is strictly antisymmetric
        let idA = "11111111111111111111111111111111"
        let idB = "ffffffffffffffffffffffffffffffff"
        #expect(ScratchbufSyncBridge.shouldKeepOutbound(localID: idB, remoteID: idA))
        #expect(!ScratchbufSyncBridge.shouldKeepOutbound(localID: idA, remoteID: idB))
        #expect(!ScratchbufSyncBridge.shouldKeepOutbound(localID: idA, remoteID: idA))
    }

    // MARK: - 7. Peer Sync Manager Preferences Defaults & Biometric Lock Teardown

    @Test("Defaults Peer Sync and BLE to OFF and clears all active runtime state on suspendForLock()")
    @MainActor
    func managerDefaultsAndBiometricLockTeardown() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-peersync-test-\(UUID().uuidString)", isDirectory: true)
        let ipcDir = dir.appendingPathComponent("ipc", isDirectory: true)
        let syncDir = dir.appendingPathComponent("peer-sync", isDirectory: true)
        try? FileManager.default.createDirectory(at: ipcDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        ScratchbufIPCStore.testOverrideContainerURL = ipcDir
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let suiteName = "com.theesfeld.scratchbuf.peersync.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let prefs = ScratchbufPreferences(defaults: defaults)
        #expect(prefs.peerSyncEnabled == false)
        #expect(prefs.peerSyncMdnsEnabled == true)
        #expect(prefs.peerSyncBluetoothEnabled == false)
        #expect(prefs.peerSyncDeviceName.isEmpty)

        let io = ScratchbufDocumentIO(baseDirectory: dir)
        let store = ScratchbufStore(documentIO: io)
        let manager = ScratchbufPeerSyncManager(storageDirectory: syncDir, useInMemoryKeyVault: true)

        // When locked, resumeIfEnabled must stay offline
        prefs.peerSyncEnabled = true
        manager.resumeIfEnabled(store: store, preferences: prefs, isPrivacyLocked: true)
        #expect(manager.status == .offline)
        #expect(manager.listeningPort == nil)

        // When unlocked + enabled, resumeIfEnabled loads identity and generates QR cleanly
        manager.resumeIfEnabled(store: store, preferences: prefs, isPrivacyLocked: false)
        #expect(manager.localPeerID.count == 32)
        #expect(manager.status != .offline)

        manager.startShowingMyQR(preferences: prefs)
        #expect(manager.localPairingQR != nil)
        #expect(manager.localPairingQR?.uri.hasPrefix("scratchsync://pair/v1?") == true)

        // Biometric Lock teardown MUST immediately scrub runtime state, QR, and status
        manager.suspendForLock()
        #expect(manager.status == .offline)
        #expect(manager.listeningPort == nil)
        #expect(manager.blePublishedPSM == nil)
        #expect(manager.localPairingQR == nil)
        #expect(manager.pendingPairingConfirmation == nil)
        #expect(manager.discoveredLANPeerIDs.isEmpty)
    }

    // MARK: - 8. Phase 2 Security Regression Tests (Attachment Integrity, Cumulative Quota, Fail-Closed mDNS)

    @Test("Rejects attachment when filename hash stem does not match SHA-256 of received bytes")
    func attachmentFilenameHashMismatchRejected() throws {
        let payload = Data("content-addressed attachment payload".utf8)
        let actualSHA = try ScratchbufSyncBridge.sha256Hex(payload)
        let forgedSHA = String(repeating: "a", count: 64)
        #expect(actualSHA != forgedSHA)

        // Matching filename stem + declared SHA-256 passes.
        try ScratchbufPeerSyncManager.validateReceivedAttachment(
            expectedName: "\(actualSHA).txt",
            declaredName: "\(actualSHA).txt",
            declaredSHA256: actualSHA,
            declaredBytes: payload.count,
            data: payload,
            existingDirectoryBytes: 0
        )

        // Forged filename stem with attacker's matching declared SHA-256 MUST fail closed with cryptoFailure.
        #expect(throws: ScratchSyncError.cryptoFailure) {
            try ScratchbufPeerSyncManager.validateReceivedAttachment(
                expectedName: "\(forgedSHA).txt",
                declaredName: "\(forgedSHA).txt",
                declaredSHA256: actualSHA,
                declaredBytes: payload.count,
                data: payload,
                existingDirectoryBytes: 0
            )
        }

        // Declared SHA-256 mismatch with valid filename stem MUST also fail closed with cryptoFailure.
        #expect(throws: ScratchSyncError.cryptoFailure) {
            try ScratchbufPeerSyncManager.validateReceivedAttachment(
                expectedName: "\(actualSHA).txt",
                declaredName: "\(actualSHA).txt",
                declaredSHA256: forgedSHA,
                declaredBytes: payload.count,
                data: payload,
                existingDirectoryBytes: 0
            )
        }
    }

    @Test("Enforces cumulative attachment quota across existing files on disk plus incoming bytes")
    func cumulativeAttachmentQuotaRejected() throws {
        let attachDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-quota-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: attachDir) }

        let existingData = Data(repeating: 0x41, count: 1024)
        let existingSHA = try ScratchbufSyncBridge.sha256Hex(existingData)
        try existingData.write(to: attachDir.appendingPathComponent("\(existingSHA).bin"))

        let existingBytes = ScratchbufPeerSyncManager.directoryTotalBytes(at: attachDir)
        #expect(existingBytes == 1024)

        let incomingOK = Data(repeating: 0x42, count: 1024)
        let incomingOKSHA = try ScratchbufSyncBridge.sha256Hex(incomingOK)
        try ScratchbufPeerSyncManager.validateReceivedAttachment(
            expectedName: "\(incomingOKSHA).bin",
            declaredName: "\(incomingOKSHA).bin",
            declaredSHA256: incomingOKSHA,
            declaredBytes: incomingOK.count,
            data: incomingOK,
            existingDirectoryBytes: existingBytes,
            quotaBytes: 2048
        )

        // One byte over cumulative quota (existing 1024 + incoming 1025 > 2048) MUST fail with limitExceeded.
        let incomingOver = Data(repeating: 0x43, count: 1025)
        let incomingOverSHA = try ScratchbufSyncBridge.sha256Hex(incomingOver)
        #expect(throws: ScratchSyncError.limitExceeded) {
            try ScratchbufPeerSyncManager.validateReceivedAttachment(
                expectedName: "\(incomingOverSHA).bin",
                declaredName: "\(incomingOverSHA).bin",
                declaredSHA256: incomingOverSHA,
                declaredBytes: incomingOver.count,
                data: incomingOver,
                existingDirectoryBytes: existingBytes,
                quotaBytes: 2048
            )
        }

        // Also verify default 256 MiB ScratchSyncConstants.maxAttachmentQuota boundary.
        #expect(throws: ScratchSyncError.limitExceeded) {
            try ScratchbufPeerSyncManager.validateReceivedAttachment(
                expectedName: "\(incomingOverSHA).bin",
                declaredName: "\(incomingOverSHA).bin",
                declaredSHA256: incomingOverSHA,
                declaredBytes: incomingOver.count,
                data: incomingOver,
                existingDirectoryBytes: ScratchSyncConstants.maxAttachmentQuota - 1024
            )
        }
    }

    @Test("Enforces fail-closed mDNS resolved IP validator for empty, public, link-local, and RFC1918 addresses")
    func failClosedMDNSIPValidator() {
        // Empty string and public IPs MUST be rejected (fail-closed).
        #expect(!ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP(""))
        #expect(!ScratchbufSyncBridge.isAllowedMDNSIP(""))
        #expect(!ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("8.8.8.8"))
        #expect(!ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("1.1.1.1"))
        #expect(!ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("2001:4860:4860::8888"))

        // Link-local addresses MUST be allowed.
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("169.254.10.20"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("fe80::1"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("fe80::1%en0"))

        // RFC 1918 private LAN addresses MUST be allowed.
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("10.0.0.1"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("172.16.0.1"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP("192.168.1.42"))
    }
}
