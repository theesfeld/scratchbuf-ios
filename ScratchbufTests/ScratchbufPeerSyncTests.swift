// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import Network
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

        // Mandatory Hybrid PQ ML-KEM-1024 exchange (`PAIR_PQ_EK` -> `PAIR_PQ_CT`)
        let pqEK = try initiator.buildPQEKFrame()
        #expect(pqEK.count == ScratchSyncConstants.pairPQFrameLength)
        let pqCT = try responder.processPQEKAndBuildCTFrame(pqEK)
        #expect(pqCT.count == ScratchSyncConstants.pairPQFrameLength)
        try initiator.processPQCTFrame(pqCT)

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

        // Responder MUST NOT transmit before PQ KEM + authenticating Initiator's HELLO
        #expect(throws: ScratchSyncError.invalidState) {
            _ = try responder.encryptFrame(msgType: .syncOffer, payload: Data("{}".utf8))
        }

        // Mandatory per-session ML-KEM-1024 PQ-PFS exchange (`seq = 0`, BEFORE HELLO)
        let pqKemEK = try initiator.buildPQKemEKFrame()
        #expect(pqKemEK.count == ScratchSyncConstants.syncPQFrameLength)
        let pqKemCT = try responder.processPQKemEKAndBuildCTFrame(pqKemEK)
        #expect(pqKemCT.count == ScratchSyncConstants.syncPQFrameLength)
        try initiator.processPQKemCTFrame(pqKemCT)

        // Initiator sends mandatory HELLO (seq 1 under hybrid X25519 ∧ ML-KEM-1024 keys)
        let helloPayload = Data("{\"peer_id\":\"\(alice.peerID)\"}".utf8)
        let helloCipher = try initiator.encryptFrame(msgType: .hello, payload: helloPayload)
        let decHello = try responder.decryptFrame(helloCipher)
        #expect(decHello.msgType == .hello)
        #expect(decHello.seq == 1)
        #expect(decHello.payload == helloPayload)

        // Bidirectional SSY1 transport frame
        let offerPayload = Data("{\"vv\":{\"\(bob.peerID)\":1}}".utf8)
        let offerCipher = try responder.encryptFrame(msgType: .syncOffer, flags: 0x0002, payload: offerPayload)
        let decOffer = try initiator.decryptFrame(offerCipher)
        #expect(decOffer.msgType == .syncOffer)
        #expect(decOffer.flags == 0x0002)
        #expect(decOffer.seq == 1)
        #expect(decOffer.payload == offerPayload)
        #expect(!initiator.needsRekey)

        // Synchronized REKEY marker + key rotation
        let rekeyCipher = try initiator.encryptFrame(msgType: .rekey)
        try initiator.rekeyOutgoing()
        let decRekey = try responder.decryptFrame(rekeyCipher)
        #expect(decRekey.msgType == .rekey)
        #expect(decRekey.seq == 2)
        try responder.rekeyIncoming()

        // Post-rekey encrypted frame succeeds under rotated keys
        let postPayload = Data("post-rekey-buffer".utf8)
        let postCipher = try initiator.encryptFrame(msgType: .syncBuffer, payload: postPayload)
        let decPost = try responder.decryptFrame(postCipher)
        #expect(decPost.msgType == .syncBuffer)
        #expect(decPost.seq == 3)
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

    // MARK: - 9. P0/P1 Regression Tests (Empty-VV Seed, Pre-Merge Symmetry, mDNS Host, parseHostPort, UTF-8 Truncation, SYNC_BUFFER Cap)

    @Test("Seeds localVV to 1 on first sync when buffer is non-empty and reconciles edits made while locked")
    @MainActor
    func emptyVersionVectorSeedAndLockedEditReconciliation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-vvseed-test-\(UUID().uuidString)", isDirectory: true)
        let ipcDir = dir.appendingPathComponent("ipc", isDirectory: true)
        let syncDir = dir.appendingPathComponent("peer-sync", isDirectory: true)
        try FileManager.default.createDirectory(at: ipcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        ScratchbufIPCStore.testOverrideContainerURL = ipcDir
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let suiteName = "com.theesfeld.scratchbuf.vvseed.tests.\(UUID().uuidString)"
        let prefs = ScratchbufPreferences(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
        prefs.peerSyncEnabled = true

        let io = ScratchbufDocumentIO(baseDirectory: dir)
        let store = ScratchbufStore(documentIO: io)
        store.updateBufferText("Pre-existing local notes\n", preferences: prefs)

        let manager = ScratchbufPeerSyncManager(storageDirectory: syncDir, useInMemoryKeyVault: true)
        #expect(manager.currentLocalVersionVectorForTesting().isEmpty)

        // Enabling Peer Sync with non-empty buffer MUST seed localVV[localPeerID] = 1 and persist sync_vv.json.
        manager.resumeIfEnabled(store: store, preferences: prefs, isPrivacyLocked: false)
        let peerID = manager.localPeerID
        #expect(peerID.count == 32)
        #expect(manager.currentLocalVersionVectorForTesting()[peerID] == 1)

        let vvFile = syncDir.appendingPathComponent("sync_vv.json")
        let persistedData = try Data(contentsOf: vvFile)
        let persistedVV = try JSONDecoder().decode([String: UInt64].self, from: persistedData)
        #expect(persistedVV[peerID] == 1)

        // Simulate biometric lock + edit while locked/suspended, then unlock -> localVV MUST increment.
        manager.suspendForLock()
        store.updateBufferText("Pre-existing local notes\nEdited while locked\n", preferences: prefs)
        manager.handleLocalBufferEdit(
            newText: store.bufferText,
            store: store,
            preferences: prefs,
            isPrivacyLocked: true
        )
        manager.resumeIfEnabled(store: store, preferences: prefs, isPrivacyLocked: false)
        #expect(manager.currentLocalVersionVectorForTesting()[peerID] == 2)

        // Coalesced keystroke edits bump once per dirty burst and flush cleanly on demand.
        manager.handleLocalBufferEdit(newText: store.bufferText + "a", store: store, preferences: prefs)
        manager.handleLocalBufferEdit(newText: store.bufferText + "ab", store: store, preferences: prefs)
        #expect(manager.currentLocalVersionVectorForTesting()[peerID] == 3)
        manager.flushPendingVersionVector()
        let flushedVV = try JSONDecoder().decode([String: UInt64].self, from: try Data(contentsOf: vvFile))
        #expect(flushedVV[peerID] == 3)

        manager.suspendForLock()
    }

    @Test("Responder exchanges pre-merge snapshot symmetrically so both peers converge identically and archive conflicts")
    @MainActor
    func responderPreMergeSnapshotSymmetry() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratchbuf-premerge-test-\(UUID().uuidString)", isDirectory: true)
        let ipcDir = dir.appendingPathComponent("ipc", isDirectory: true)
        let syncDir = dir.appendingPathComponent("peer-sync", isDirectory: true)
        try FileManager.default.createDirectory(at: ipcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        ScratchbufIPCStore.testOverrideContainerURL = ipcDir
        defer {
            ScratchbufIPCStore.testOverrideContainerURL = nil
            try? FileManager.default.removeItem(at: dir)
        }

        let suiteName = "com.theesfeld.scratchbuf.premerge.tests.\(UUID().uuidString)"
        let prefs = ScratchbufPreferences(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
        prefs.peerSyncEnabled = true

        let io = ScratchbufDocumentIO(baseDirectory: dir)
        let store = ScratchbufStore(documentIO: io)
        store.updateBufferText("Responder local version\n", preferences: prefs)

        let manager = ScratchbufPeerSyncManager(storageDirectory: syncDir, useInMemoryKeyVault: true)
        manager.resumeIfEnabled(store: store, preferences: prefs, isPrivacyLocked: false)
        let responderID = manager.localPeerID
        let initiatorID = (responderID == String(repeating: "f", count: 32))
            ? String(repeating: "1", count: 32)
            : String(repeating: "f", count: 32)

        let initiatorText = "Initiator conflicting version\n"
        let initiatorVV: [String: UInt64] = [initiatorID: 1]
        let sharedBase = "Shared base line\n"
        let baseSHA = try #require(manager.seedBaseBlobForTesting(sharedBase, peerID: initiatorID))

        let exchange = manager.executeResponderPreMergeExchangeForTesting(
            remotePeerID: initiatorID,
            remoteText: initiatorText,
            remoteVV: initiatorVV,
            remoteAncestors: [baseSHA]
        )

        // Responder MUST have sent its PRE-MERGE text & PRE-MERGE VV (not post-merge!).
        #expect(exchange.sentText == "Responder local version\n")
        #expect(exchange.sentVV == [responderID: 1])
        #expect(exchange.postMergeVV[responderID] == 1)
        #expect(exchange.postMergeVV[initiatorID] == 1)

        // Initiator merges responder's pre-merge snapshot and MUST reach identical winner + conflict archive.
        let initVVJSON = String(decoding: try ScratchbufCodec.makeSortedEncoder().encode(initiatorVV), as: UTF8.self)
        let respSentVVJSON = String(decoding: try ScratchbufCodec.makeSortedEncoder().encode(exchange.sentVV), as: UTF8.self)
        let initiatorOutcome = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: initiatorID,
            localText: initiatorText,
            localVVJSON: initVVJSON,
            localHLC: nil,
            remotePeerID: responderID,
            remoteText: exchange.sentText,
            remoteVVJSON: respSentVVJSON,
            remoteHLC: exchange.sentHLC.isEmpty ? nil : exchange.sentHLC,
            baseText: sharedBase
        )
        #expect(initiatorOutcome.isConflict)
        #expect(initiatorOutcome.winnerText == exchange.postMergeText)
        #expect(manager.conflictBannerMessage != nil)

        manager.suspendForLock()
    }

    @Test("Formats NWEndpoint.Host IPv4 and IPv6 addresses via inet_ntop without interface scope suffixes")
    func extractHostStringFormatsRawAddressesWithoutZone() throws {
        let ipv4 = try #require(IPv4Address("192.168.1.42"))
        let ipv6ULA = try #require(IPv6Address("fd12:3456:789a::1"))
        let ipv6LL = try #require(IPv6Address("fe80::1"))

        let v4Str = ScratchbufPeerSyncManager.formatHostForMDNSCheck(.ipv4(ipv4))
        let ulaStr = ScratchbufPeerSyncManager.formatHostForMDNSCheck(.ipv6(ipv6ULA))
        let llStr = ScratchbufPeerSyncManager.formatHostForMDNSCheck(.ipv6(ipv6LL))

        #expect(v4Str == "192.168.1.42")
        #expect(!v4Str.contains("%"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP(v4Str))

        #expect(ulaStr == "fd12:3456:789a::1")
        #expect(!ulaStr.contains("%"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP(ulaStr))

        #expect(llStr == "fe80::1")
        #expect(!llStr.contains("%"))
        #expect(ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP(llStr))
    }

    @Test("Validates host:port endpoints strictly for IPv4, bracketed IPv6, and DNS hostnames")
    func parseHostPortValidation() {
        // Valid endpoints
        let v4 = ScratchbufPeerSyncManager.parseDirectEndpoint("192.168.1.42:49210")
        #expect(v4?.host == "192.168.1.42" && v4?.port == 49210)

        let v6 = ScratchbufPeerSyncManager.parseDirectEndpoint("[fd00::10]:49210")
        #expect(v6?.host == "fd00::10" && v6?.port == 49210)

        let dns = ScratchbufPeerSyncManager.parseDirectEndpoint("workstation-1.tailnet.ts.net:49210")
        #expect(dns?.host == "workstation-1.tailnet.ts.net" && dns?.port == 49210)

        let singleLabel = ScratchbufPeerSyncManager.parseDirectEndpoint("localhost:8080")
        #expect(singleLabel?.host == "localhost" && singleLabel?.port == 8080)

        // Rejected malformed endpoints
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("foo bar:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("example.com/path:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("[not an ipv6]:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("[fe80::1%en0]:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("-bad.example.com:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("bad-.example.com:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("a..b.com:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint(".example.com:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("999.999.999.999:49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("example.com:0") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("example.com:+49210") == nil)
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint(String(repeating: "a", count: 64) + ".com:49210") == nil)
        let over253 = Array(repeating: String(repeating: "a", count: 50), count: 6).joined(separator: ".")
        #expect(ScratchbufPeerSyncManager.parseDirectEndpoint("\(over253):49210") == nil)
    }

    @Test("Truncates effectiveDeviceName to <= 64 UTF-8 bytes at valid scalar boundaries")
    @MainActor
    func effectiveDeviceNameUTF8ByteTruncation() throws {
        let suiteName = "com.theesfeld.scratchbuf.devname.tests.\(UUID().uuidString)"
        let prefs = ScratchbufPreferences(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
        let manager = ScratchbufPeerSyncManager(useInMemoryKeyVault: true)

        // 20 four-byte emojis = 80 UTF-8 bytes (<= 64 graphemes, so `.prefix(64)` previously failed FFI!).
        prefs.peerSyncDeviceName = String(repeating: "📱", count: 20)
        let truncatedEmoji = manager.effectiveDeviceName(preferences: prefs)
        #expect(truncatedEmoji.utf8.count == 64)
        #expect(truncatedEmoji == String(repeating: "📱", count: 16))

        // 30 three-byte CJK chars = 90 UTF-8 bytes -> truncates cleanly to 21 chars (63 bytes <= 64).
        prefs.peerSyncDeviceName = String(repeating: "漢", count: 30)
        let truncatedCJK = manager.effectiveDeviceName(preferences: prefs)
        #expect(truncatedCJK.utf8.count == 63)

        // Resulting name MUST be accepted by Rust buildPairingURI (`MAX_DEVICE_NAME_BYTES = 64`).
        var kp = try ScratchbufSyncBridge.generateKeypair()
        var psk = try ScratchbufSyncBridge.randomBytes32()
        defer {
            kp.zeroizePrivateKey()
            ScratchbufSyncBridge.zeroize(&psk)
        }
        let uri = try ScratchbufSyncBridge.buildPairingURI(
            publicKey: kp.publicKey,
            qrPSK: psk,
            deviceName: truncatedEmoji,
            endpoints: ["192.168.1.42:49210"],
            expiresUnix: 1_900_000_000
        )
        #expect(ScratchbufSyncBridge.isValidPairingURI(uri))
    }

    @Test("Accepts escaped SYNC_BUFFER JSON > 1 MiB up to 2 MiB + 64 KiB, requires final flag, and caps decoded text at 1 MiB")
    func syncBufferJSONCapAndFinalFlagEnforcement() throws {
        // Construct a ~650 KiB buffer full of newlines whose JSON escapes expand it to > 1.3 MiB
        // (exceeding old 1 MiB + 64 KiB cap while remaining <= 1 MiB decoded UTF-8).
        let text = String(repeating: "\n", count: 650_000)
        #expect(text.utf8.count <= ScratchSyncConstants.maxBufferBytes)

        struct TestSyncBuffer: Encodable {
            let vv: [String: UInt64]
            let recent_ancestors: [String]
            let text: String
        }
        let encoded = try ScratchbufCodec.makeSortedEncoder().encode(
            TestSyncBuffer(vv: ["aaaa1111aaaa1111aaaa1111aaaa1111": 1], recent_ancestors: [], text: text)
        )
        #expect(encoded.count > ScratchSyncConstants.maxBufferBytes + 65_536)
        #expect(encoded.count <= ScratchSyncConstants.maxBufferBytes * 2 + 65_536)

        let chunkSize = 49_152
        var chunks: [(flags: UInt16, payload: Data)] = []
        var offset = 0
        while offset < encoded.count {
            let end = min(encoded.count, offset + chunkSize)
            let isFinal = (end >= encoded.count)
            chunks.append((flags: isFinal ? 0x0002 : 0x0001, payload: encoded[offset..<end]))
            offset = end
        }

        // Complete sequence with final flag succeeds.
        let decoded = try ScratchbufPeerSyncManager.assembleAndDecodeSyncBufferChunks(chunks)
        #expect(decoded.text.utf8.count == 650_000)

        // Missing final flag (all chunks marked 0x0001) MUST fail with limitExceeded.
        let nonFinalChunks = chunks.map { (flags: UInt16(0x0001), payload: $0.payload) }
        #expect(throws: ScratchSyncError.limitExceeded) {
            _ = try ScratchbufPeerSyncManager.assembleAndDecodeSyncBufferChunks(nonFinalChunks)
        }

        // Decoded text exceeding maxBufferBytes (1 MiB + 1 byte) MUST fail with limitExceeded.
        let oversizedText = String(repeating: "x", count: ScratchSyncConstants.maxBufferBytes + 1)
        let oversizedJSON = try ScratchbufCodec.makeSortedEncoder().encode(
            TestSyncBuffer(vv: [:], recent_ancestors: [], text: oversizedText)
        )
        var oversizedChunks: [(flags: UInt16, payload: Data)] = []
        offset = 0
        while offset < oversizedJSON.count {
            let end = min(oversizedJSON.count, offset + chunkSize)
            let isFinal = (end >= oversizedJSON.count)
            oversizedChunks.append((flags: isFinal ? 0x0002 : 0x0001, payload: oversizedJSON[offset..<end]))
            offset = end
        }
        #expect(throws: ScratchSyncError.limitExceeded) {
            _ = try ScratchbufPeerSyncManager.assembleAndDecodeSyncBufferChunks(oversizedChunks)
        }
    }

    // MARK: - 10. Zero-QR SPAKE2 6-Digit PIN + ML-KEM-1024 + IKpsk2 Full Roundtrip

    @Test("Generates CSPRNG 6-digit PINs and completes SPAKE2 -> PAKE XXpsk3 -> ML-KEM-1024 -> IKpsk2 PQ-PFS roundtrip")
    func pakePinPairingAndHybridPQSyncRoundtrip() throws {
        let pin = try ScratchbufSyncBridge.generatePairingPIN()
        #expect(pin.count == ScratchSyncConstants.pinLength)
        #expect(pin.allSatisfy { $0.isASCII && $0.isNumber })

        var alice = try ScratchbufSyncBridge.generateKeypair()
        var bob = try ScratchbufSyncBridge.generateKeypair()
        defer {
            alice.zeroizePrivateKey()
            bob.zeroizePrivateKey()
        }

        // 1. SPAKE2 33-byte wire shares (`0x03 || pA`, `0x03 || pB`)
        let pakeInitiator = try ScratchPakeSession(initiatorPIN: pin)
        #expect(pakeInitiator.localMessage.count == ScratchSyncConstants.pakeMsgLength)
        #expect(pakeInitiator.localMessage.first == ScratchSyncConstants.pakeFrameTag)

        let pakeResponder = try ScratchPakeSession(responderPIN: pin, peerMsg33: pakeInitiator.localMessage)
        #expect(pakeResponder.localMessage.count == ScratchSyncConstants.pakeMsgLength)
        #expect(pakeResponder.localMessage.first == ScratchSyncConstants.pakeFrameTag)

        var resI = try pakeInitiator.finishInitiator(peerMsg33: pakeResponder.localMessage)
        var resR = try pakeResponder.finishResponder()
        defer {
            ScratchbufSyncBridge.zeroize(&resI.pakePSK)
            ScratchbufSyncBridge.zeroize(&resR.pakePSK)
        }

        #expect(resI.pakePSK.count == ScratchSyncConstants.keyLength)
        #expect(resI.pakePSK == resR.pakePSK)
        #expect(resI.prologue.count == ScratchSyncConstants.pakePrologueLength)
        #expect(resI.prologue == resR.prologue)

        // 2. PAKE-bound Noise_XXpsk3 + PAIR_NONCE + ML-KEM-1024 + PAIR_CONFIRM
        let pairI = try ScratchPairSession(
            pakeInitiatorPrivateKey: alice.privateKey,
            pakePSK: resI.pakePSK,
            prologue: resI.prologue
        )
        let pairR = try ScratchPairSession(
            pakeResponderPrivateKey: bob.privateKey,
            pakePSK: resR.pakePSK,
            prologue: resR.prologue
        )

        let msg1 = try pairI.writeHandshake()
        try pairR.readHandshake(msg1)
        let msg2 = try pairR.writeHandshake()
        try pairI.readHandshake(msg2)
        let msg3 = try pairI.writeHandshake()
        try pairR.readHandshake(msg3)
        #expect(pairI.isHandshakeDone && pairR.isHandshakeDone)

        let iNonce = try pairI.encryptFrame(msgType: .pairNonce)
        #expect((try pairR.decryptFrame(iNonce)).msgType == .pairNonce)
        let rNonce = try pairR.encryptFrame(msgType: .pairNonce)
        #expect((try pairI.decryptFrame(rNonce)).msgType == .pairNonce)

        let pqEK = try pairI.buildPQEKFrame()
        let pqCT = try pairR.processPQEKAndBuildCTFrame(pqEK)
        try pairI.processPQCTFrame(pqCT)

        let iConf = try pairI.encryptFrame(msgType: .pairConfirm)
        #expect((try pairR.decryptFrame(iConf)).msgType == .pairConfirm)
        let rConf = try pairR.encryptFrame(msgType: .pairConfirm)
        #expect((try pairI.decryptFrame(rConf)).msgType == .pairConfirm)

        var credsI = try pairI.finalizeCredentials()
        var credsR = try pairR.finalizeCredentials()
        defer {
            credsI.zeroizeSecrets()
            credsR.zeroizeSecrets()
        }
        #expect(credsI.sessionPSK == credsR.sessionPSK)
        #expect(credsI.peerID == bob.peerID)
        #expect(credsR.peerID == alice.peerID)

        // 3. Paired-peer IKpsk2 + ML-KEM-1024 PQ-PFS sync session using derived session_psk
        let syncI = try ScratchSyncSession(
            initiatorLocalPrivateKey: alice.privateKey,
            localPublicKey: alice.publicKey,
            remotePublicKey: bob.publicKey,
            sessionPSK: credsI.sessionPSK
        )
        let syncR = try ScratchSyncSession(
            responderLocalPrivateKey: bob.privateKey,
            localPublicKey: bob.publicKey
        )

        let sMsg1 = try syncI.initiatorWriteMsg1()
        let extractedPK = try syncR.responderReadMsg1ExtractPeerPK(sMsg1)
        #expect(extractedPK == alice.publicKey)
        let sMsg2 = try syncR.responderAccept(peerPSK: credsR.sessionPSK)
        try syncI.initiatorReadMsg2(sMsg2)

        let kemEK = try syncI.buildPQKemEKFrame()
        let kemCT = try syncR.processPQKemEKAndBuildCTFrame(kemEK)
        try syncI.processPQKemCTFrame(kemCT)

        let helloBytes = Data("hello-pq".utf8)
        let helloFrame = try syncI.encryptFrame(msgType: .hello, payload: helloBytes)
        let decHello = try syncR.decryptFrame(helloFrame)
        #expect(decHello.msgType == .hello)
        #expect(decHello.seq == 1)
        #expect(decHello.payload == helloBytes)

        // 4. Mismatched PIN MUST fail PAKE-bound XXpsk3 authentication
        let wrongPIN = (pin == "000000") ? "999999" : "000000"
        let badI = try ScratchPakeSession(initiatorPIN: pin)
        let badR = try ScratchPakeSession(responderPIN: wrongPIN, peerMsg33: badI.localMessage)
        var badResI = try badI.finishInitiator(peerMsg33: badR.localMessage)
        var badResR = try badR.finishResponder()
        defer {
            ScratchbufSyncBridge.zeroize(&badResI.pakePSK)
            ScratchbufSyncBridge.zeroize(&badResR.pakePSK)
        }
        #expect(badResI.pakePSK != badResR.pakePSK)
        let badPairI = try ScratchPairSession(
            pakeInitiatorPrivateKey: alice.privateKey,
            pakePSK: badResI.pakePSK,
            prologue: badResI.prologue
        )
        let badPairR = try ScratchPairSession(
            pakeResponderPrivateKey: bob.privateKey,
            pakePSK: badResR.pakePSK,
            prologue: badResR.prologue
        )
        let b1 = try badPairI.writeHandshake()
        try badPairR.readHandshake(b1)
        let b2 = try badPairR.writeHandshake()
        try badPairI.readHandshake(b2)
        let b3 = try badPairI.writeHandshake()
        #expect(throws: ScratchSyncError.cryptoFailure) {
            try badPairR.readHandshake(b3)
        }
    }

    // MARK: - 11. Identity Safety Words, HLC Tick, Symmetric LCA & SMR-2 Merge v2

    @Test("Computes symmetric 6-word identity safety words regardless of key order")
    func identitySafetyWordsSymmetry() throws {
        var kpA = try ScratchbufSyncBridge.generateKeypair()
        var kpB = try ScratchbufSyncBridge.generateKeypair()
        defer {
            kpA.zeroizePrivateKey()
            kpB.zeroizePrivateKey()
        }

        let wordsAB = try ScratchbufSyncBridge.identitySafetyWords(pkA: kpA.publicKey, pkB: kpB.publicKey)
        let wordsBA = try ScratchbufSyncBridge.identitySafetyWords(pkA: kpB.publicKey, pkB: kpA.publicKey)
        #expect(wordsAB == wordsBA)
        #expect(wordsAB.split(separator: " ").count == 6)
    }

    @Test("Advances HLC monotonically and selects symmetric LCA identically from both sides")
    func hlcTickAndSymmetricLCA() throws {
        let peerA = "aaaa1111aaaa1111aaaa1111aaaa1111"
        let t1 = try ScratchbufSyncBridge.hlcTick(previous: nil, nowUnixMs: 1_700_000_000_000, peerID: peerA)
        let t2 = try ScratchbufSyncBridge.hlcTick(previous: t1, nowUnixMs: 1_700_000_000_000, peerID: peerA)
        let t3 = try ScratchbufSyncBridge.hlcTick(previous: t2, nowUnixMs: 1_700_000_000_500, peerID: peerA)

        #expect(t1.count == ScratchSyncConstants.hlcMaxLength)
        #expect(t2.count == ScratchSyncConstants.hlcMaxLength)
        #expect(t3.count == ScratchSyncConstants.hlcMaxLength)
        #expect(t2 > t1)
        #expect(t3 > t2)

        let h1 = String(repeating: "1", count: 64)
        let h2 = String(repeating: "2", count: 64)
        let h3 = String(repeating: "3", count: 64)
        let h4 = String(repeating: "4", count: 64)

        let lcaAB = try ScratchbufSyncBridge.selectSymmetricLCA(
            localAncestors: [h1, h2, h3],
            remoteAncestors: [h4, h2, h3]
        )
        let lcaBA = try ScratchbufSyncBridge.selectSymmetricLCA(
            localAncestors: [h4, h2, h3],
            remoteAncestors: [h1, h2, h3]
        )
        #expect(lcaAB == h2)
        #expect(lcaAB == lcaBA)

        let disjoint = try ScratchbufSyncBridge.selectSymmetricLCA(
            localAncestors: [h1],
            remoteAncestors: [h4]
        )
        #expect(disjoint == nil)
    }

    @Test("SMR-2 mergeTextV2 handles first-pair dual-content Clean union, concurrent EOF appends, and HLC same-line priority")
    func smr2MergeTextV2Scenarios() throws {
        let peerA = "aaaa1111aaaa1111aaaa1111aaaa1111"
        let peerB = "bbbb2222bbbb2222bbbb2222bbbb2222"
        let vvA = "{\"\(peerA)\":1}"
        let vvB = "{\"\(peerB)\":1}"
        let hlcOld = try ScratchbufSyncBridge.hlcTick(previous: nil, nowUnixMs: 1_700_000_001_000, peerID: peerA)
        let hlcNew = try ScratchbufSyncBridge.hlcTick(previous: nil, nowUnixMs: 1_700_000_009_000, peerID: peerB)

        // 1. First-pair dual-content (`baseText == nil`) produces Clean symmetric union preserving both notes!
        let firstAB = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: peerA,
            localText: "iPhone note\n",
            localVVJSON: vvA,
            localHLC: hlcOld,
            remotePeerID: peerB,
            remoteText: "Linux note\n",
            remoteVVJSON: vvB,
            remoteHLC: hlcNew,
            baseText: nil
        )
        let firstBA = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: peerB,
            localText: "Linux note\n",
            localVVJSON: vvB,
            localHLC: hlcNew,
            remotePeerID: peerA,
            remoteText: "iPhone note\n",
            remoteVVJSON: vvA,
            remoteHLC: hlcOld,
            baseText: nil
        )
        #expect(!firstAB.isConflict)
        #expect(!firstBA.isConflict)
        #expect(firstAB.winnerText == firstBA.winnerText)
        #expect(firstAB.winnerText.contains("iPhone note"))
        #expect(firstAB.winnerText.contains("Linux note"))

        // 2. Concurrent EOF appends (even without trailing newline on base) merge Clean preserving both!
        let baseEOF = "Header\nExisting line"
        let eofA = "Header\nExisting line\nAppend from iOS"
        let eofB = "Header\nExisting line\nAppend from Linux"
        let eofAB = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: peerA,
            localText: eofA,
            localVVJSON: vvA,
            localHLC: hlcOld,
            remotePeerID: peerB,
            remoteText: eofB,
            remoteVVJSON: vvB,
            remoteHLC: hlcNew,
            baseText: baseEOF
        )
        let eofBA = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: peerB,
            localText: eofB,
            localVVJSON: vvB,
            localHLC: hlcNew,
            remotePeerID: peerA,
            remoteText: eofA,
            remoteVVJSON: vvA,
            remoteHLC: hlcOld,
            baseText: baseEOF
        )
        #expect(!eofAB.isConflict)
        #expect(eofAB.winnerText == eofBA.winnerText)
        #expect(eofAB.winnerText.contains("Append from iOS"))
        #expect(eofAB.winnerText.contains("Append from Linux"))

        // 3. Same-line concurrent edit respects HLC priority (newer HLC wins deterministically on both sides!)
        let baseConflict = "Status: draft\nBody line\n"
        let editOld = "Status: iOS older\nBody line\n"
        let editNew = "Status: Linux newer\nBody line\n"
        let confAB = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: peerA,
            localText: editOld,
            localVVJSON: vvA,
            localHLC: hlcOld,
            remotePeerID: peerB,
            remoteText: editNew,
            remoteVVJSON: vvB,
            remoteHLC: hlcNew,
            baseText: baseConflict
        )
        let confBA = try ScratchbufSyncBridge.mergeTextV2(
            localPeerID: peerB,
            localText: editNew,
            localVVJSON: vvB,
            localHLC: hlcNew,
            remotePeerID: peerA,
            remoteText: editOld,
            remoteVVJSON: vvA,
            remoteHLC: hlcOld,
            baseText: baseConflict
        )
        #expect(confAB.isConflict)
        #expect(confBA.isConflict)
        #expect(confAB.winnerText == editNew)
        #expect(confAB.winnerText == confBA.winnerText)
        #expect(confAB.archivedLoserText == editOld)
        #expect(confAB.loserHash16 == confBA.loserHash16)
    }

    // MARK: - 12. NearbyPairablePeer Sorting & Filtering

    @Test("Sorts NearbyPairablePeer with readyToPair first, excludes self and already-paired peers, and deduplicates")
    func nearbyPairablePeerSortingAndFiltering() {
        let localID = String(repeating: "0", count: 32)
        let pairedID = String(repeating: "1", count: 32)
        let peerAlphaID = String(repeating: "a", count: 32)
        let peerBlissID = String(repeating: "b", count: 32)
        let peerZetaID = String(repeating: "c", count: 32)

        let raw: [NearbyPairablePeer] = [
            NearbyPairablePeer(peerID: localID, name: "This iPhone", readyToPair: true),
            NearbyPairablePeer(peerID: pairedID, name: "Already Paired", readyToPair: true),
            NearbyPairablePeer(peerID: peerAlphaID, name: "alpha-box", readyToPair: false),
            NearbyPairablePeer(peerID: peerZetaID, name: "zeta-box", readyToPair: true),
            NearbyPairablePeer(peerID: peerBlissID, name: "bliss", readyToPair: false),
            NearbyPairablePeer(peerID: peerBlissID, name: "bliss", readyToPair: true),
        ]

        let sorted = ScratchbufPeerSyncManager.sortNearbyPairablePeers(
            raw,
            excludingPairedIDs: [pairedID],
            localPeerID: localID
        )

        #expect(sorted.map(\.peerID) == [peerBlissID, peerZetaID, peerAlphaID])
        #expect(sorted.map(\.readyToPair) == [true, true, false])
    }

    // MARK: - 13. HLC Validation & Bonjour Discovery Name Sanitization

    @Test("sanitizedHLC accepts canonical 54-char lowercase HLC and rejects invalid, uppercase, or wrong-length values")
    func sanitizedHLCValidation() throws {
        let peerID = "aaaa1111bbbb2222cccc3333dddd4444"
        let valid = try ScratchbufSyncBridge.hlcTick(
            previous: nil,
            nowUnixMs: 1_700_000_000_123,
            peerID: peerID
        )
        #expect(valid.count == 54)
        #expect(ScratchbufPeerSyncManager.sanitizedHLC(valid) == valid)

        // Nil, empty, arbitrary garbage
        #expect(ScratchbufPeerSyncManager.sanitizedHLC(nil) == "")
        #expect(ScratchbufPeerSyncManager.sanitizedHLC("") == "")
        #expect(ScratchbufPeerSyncManager.sanitizedHLC("invalid") == "")

        // Uppercase hex rejected
        #expect(ScratchbufPeerSyncManager.sanitizedHLC(valid.uppercased()) == "")

        // Wrong length (53 chars and 55 chars) rejected
        #expect(ScratchbufPeerSyncManager.sanitizedHLC(String(valid.dropLast())) == "")
        #expect(ScratchbufPeerSyncManager.sanitizedHLC(valid + "0") == "")

        // Wrong delimiter positions rejected
        let badSep = valid.replacingOccurrences(of: "-", with: "_")
        #expect(ScratchbufPeerSyncManager.sanitizedHLC(badSep) == "")
    }

    @Test("sanitizeDiscoveryName strips ASCII control bytes (< 0x20 and 0x7F) from Bonjour mDNS name TXT values")
    func mDNSNameControlCharStripping() {
        let raw = "\u{1B}[31mLinux\nDesktop\r\u{7F}\u{00}\tBox"
        let sanitized = ScratchbufPeerSyncManager.sanitizeDiscoveryName(raw)
        #expect(sanitized == "[31mLinuxDesktopBox")
        #expect(!sanitized.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F })

        // Control-only or nil returns empty string so caller falls back to "Nearby Device".
        #expect(ScratchbufPeerSyncManager.sanitizeDiscoveryName("\u{1B}\n\r\u{7F}   ") == "")
        #expect(ScratchbufPeerSyncManager.sanitizeDiscoveryName(nil) == "")

        // Preserves valid Unicode names and respects 64-byte UTF-8 cap.
        let clean = "TJ’s MacBook Pro"
        #expect(ScratchbufPeerSyncManager.sanitizeDiscoveryName("  \(clean)  ") == clean)
        let longName = String(repeating: "a", count: 80)
        #expect(ScratchbufPeerSyncManager.sanitizeDiscoveryName(longName).utf8.count == 64)
    }
}
