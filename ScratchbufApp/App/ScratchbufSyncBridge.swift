// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import os
import ScratchbufSync

// MARK: - Protocol Constants & Enums

public enum ScratchSyncConstants: Sendable {
    public static let keyLength = Int(SCRATCHSYNC_KEY_LEN)
    public static let peerIDHexBufferLength = Int(SCRATCHSYNC_PEER_ID_HEX_BUF_LEN)
    public static let pinLength = Int(SCRATCHSYNC_PIN_LEN)
    public static let pinBufferLength = Int(SCRATCHSYNC_PIN_BUF_LEN)
    public static let pakeMsgLength = Int(SCRATCHSYNC_PAKE_MSG_LEN)
    public static let pakeFrameTag: UInt8 = UInt8(SCRATCHSYNC_PAKE_FRAME_TAG)
    public static let pakePrologueLength = Int(SCRATCHSYNC_PAKE_PROLOGUE_LEN)
    public static let hlcMaxLength = Int(SCRATCHSYNC_HLC_MAX_LEN)
    public static let hlcBufferLength = Int(SCRATCHSYNC_HLC_BUF_LEN)
    public static let xxpsk3Msg1Length = Int(SCRATCHSYNC_XXPSK3_MSG1_LEN)
    public static let ikpsk2Msg1Length = Int(SCRATCHSYNC_IKPSK2_MSG1_LEN)
    public static let mlkem1024EKLength = Int(SCRATCHSYNC_MLKEM1024_EK_LEN)
    public static let mlkem1024CTLength = Int(SCRATCHSYNC_MLKEM1024_CT_LEN)
    public static let pqKemMsgLength = Int(SCRATCHSYNC_PQ_KEM_MSG_LEN)
    public static let ssy1HeaderLength = Int(SCRATCHSYNC_SSY1_HEADER_LEN)
    public static let pairPQFrameLength = Int(SCRATCHSYNC_SSY1_HEADER_LEN) + Int(SCRATCHSYNC_MLKEM1024_EK_LEN) + 16
    public static let syncPQFrameLength = Int(SCRATCHSYNC_SSY1_HEADER_LEN) + Int(SCRATCHSYNC_PQ_KEM_MSG_LEN) + 16
    public static let maxHandshakeBytes = Int(SCRATCHSYNC_MAX_HANDSHAKE_BYTES)
    public static let minTransportBytes = Int(SCRATCHSYNC_MIN_TRANSPORT_BYTES)
    public static let maxTransportBytes = Int(SCRATCHSYNC_MAX_TRANSPORT_BYTES)
    public static let maxBufferBytes = Int(SCRATCHSYNC_MAX_BUFFER_BYTES)
    public static let maxAttachmentBytes = Int(SCRATCHSYNC_MAX_ATTACHMENT_BYTES)
    public static let maxAttachmentsPerSession = Int(SCRATCHSYNC_MAX_ATTACHMENTS_SESSION)
    public static let maxAttachmentQuota = Int(SCRATCHSYNC_MAX_ATTACHMENT_QUOTA)
    public static let maxPeers = Int(SCRATCHSYNC_MAX_PEERS)
    public static let rekeyBytes = Int(SCRATCHSYNC_REKEY_BYTES)
    public static let rekeyFrames = Int(SCRATCHSYNC_REKEY_FRAMES)
    public static let maxSessionBytes = Int(SCRATCHSYNC_MAX_SESSION_BYTES)

    /// Bonjour / mDNS service type advertised & browsed by Peer Sync.
    public static let bonjourServiceType = "_scratchbuf._tcp"

    /// Dedicated ScratchSync Bluetooth LE GATT Service UUID (`"scratchbufsync\x00\x01"`).
    public static let bleServiceUUID = "73637261-7463-6862-7566-73796e630001"

    /// Dedicated ScratchSync Bluetooth LE L2CAP PSM Characteristic UUID (`"scratchbufsync\x00\x02"`).
    public static let blePSMCharacteristicUUID = "73637261-7463-6862-7566-73796e630002"
}

public typealias ScratchSyncMsgType = SyncMsgType

public enum SyncMsgType: UInt8, Sendable, Equatable {
    case pairNonce = 0x01
    case pairConfirm = 0x02
    case pairPqEk = 0x05
    case pairPqCt = 0x06
    case hello = 0x10
    case syncOffer = 0x11
    case syncRequest = 0x12
    case syncBuffer = 0x13
    case wantAttach = 0x14
    case attachChunk = 0x15
    case attachDone = 0x16
    case syncAck = 0x17
    case pqKemEk = 0x18
    case pqKemCt = 0x19
    case rekey = 0x20
    case bye = 0x21
}

public enum ScratchSyncError: LocalizedError, Sendable, Equatable {
    case invalidArgument
    case invalidLength
    case invalidUTF8
    case weakKey
    case rngFailure
    case cryptoFailure
    case handshakeExpired
    case tooManyAttempts
    case invalidState
    case wireFormat
    case sequenceViolation
    case limitExceeded
    case rekeyRequired
    case invalidURI
    case qrError
    case bufferTooSmall
    case closedHandle
    case unknown(Int32)

    public init(statusCode: Int32) {
        switch statusCode {
        case Int32(SCRATCHSYNC_ERR_INVALID_ARGUMENT): self = .invalidArgument
        case Int32(SCRATCHSYNC_ERR_INVALID_LENGTH): self = .invalidLength
        case Int32(SCRATCHSYNC_ERR_INVALID_UTF8): self = .invalidUTF8
        case Int32(SCRATCHSYNC_ERR_WEAK_KEY): self = .weakKey
        case Int32(SCRATCHSYNC_ERR_RNG_FAILURE): self = .rngFailure
        case Int32(SCRATCHSYNC_ERR_CRYPTO_FAILURE): self = .cryptoFailure
        case Int32(SCRATCHSYNC_ERR_HANDSHAKE_EXPIRED): self = .handshakeExpired
        case Int32(SCRATCHSYNC_ERR_TOO_MANY_ATTEMPTS): self = .tooManyAttempts
        case Int32(SCRATCHSYNC_ERR_INVALID_STATE): self = .invalidState
        case Int32(SCRATCHSYNC_ERR_WIRE_FORMAT): self = .wireFormat
        case Int32(SCRATCHSYNC_ERR_SEQUENCE_VIOLATION): self = .sequenceViolation
        case Int32(SCRATCHSYNC_ERR_LIMIT_EXCEEDED): self = .limitExceeded
        case Int32(SCRATCHSYNC_ERR_REKEY_REQUIRED): self = .rekeyRequired
        case Int32(SCRATCHSYNC_ERR_INVALID_URI): self = .invalidURI
        case Int32(SCRATCHSYNC_ERR_QR_ERROR): self = .qrError
        case Int32(SCRATCHSYNC_ERR_BUFFER_TOO_SMALL): self = .bufferTooSmall
        default: self = .unknown(statusCode)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidArgument: "Invalid Peer Sync argument."
        case .invalidLength: "Invalid Peer Sync key or payload length."
        case .invalidUTF8: "Invalid UTF-8 in Peer Sync payload."
        case .weakKey: "Rejected weak or all-zero cryptographic key."
        case .rngFailure: "Operating system CSPRNG failure."
        case .cryptoFailure: "Peer Sync cryptographic authentication failed."
        case .handshakeExpired: "Pairing code expired. Generate a fresh QR code."
        case .tooManyAttempts: "Too many failed pairing attempts. Restart pairing."
        case .invalidState: "Invalid Peer Sync protocol state."
        case .wireFormat: "Malformed Peer Sync wire frame."
        case .sequenceViolation: "Out-of-order Peer Sync frame sequence."
        case .limitExceeded: "Peer Sync protocol size or session limit exceeded."
        case .rekeyRequired: "Peer Sync cipher rekey required."
        case .invalidURI: "Invalid Peer Sync pairing URI."
        case .qrError: "Could not encode pairing QR code."
        case .bufferTooSmall: "Output buffer too small for Peer Sync frame."
        case .closedHandle: "Peer Sync session was closed."
        case .unknown(let code): "Peer Sync protocol error (\(code))."
        }
    }
}

// MARK: - Swift Value Types

public struct SyncKeypair: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var privateKey: Data
    public let publicKey: Data
    public let peerID: String

    public init(privateKey: Data, publicKey: Data, peerID: String) {
        self.privateKey = privateKey
        self.publicKey = publicKey
        self.peerID = peerID
    }

    public var description: String {
        "SyncKeypair(peerID: \(peerID), privateKey: [REDACTED])"
    }

    public var debugDescription: String {
        description
    }

    public mutating func zeroizePrivateKey() {
        ScratchbufSyncBridge.zeroize(&privateKey)
    }
}

public struct PairingURIInfo: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let publicKey: Data
    public var qrPSK: Data
    public let deviceName: String
    public let endpoints: [String]
    public let bleHint: String?
    public let expiresUnix: UInt64
    public let peerID: String

    public init(
        publicKey: Data,
        qrPSK: Data,
        deviceName: String,
        endpoints: [String],
        bleHint: String?,
        expiresUnix: UInt64,
        peerID: String
    ) {
        self.publicKey = publicKey
        self.qrPSK = qrPSK
        self.deviceName = deviceName
        self.endpoints = endpoints
        self.bleHint = bleHint
        self.expiresUnix = expiresUnix
        self.peerID = peerID
    }

    public var description: String {
        "PairingURIInfo(peerID: \(peerID), name: \(deviceName), endpoints: \(endpoints.count), qrPSK: [REDACTED])"
    }

    public var debugDescription: String {
        description
    }

    public mutating func zeroizeSecrets() {
        ScratchbufSyncBridge.zeroize(&qrPSK)
    }
}

public struct PairedPeerRecord: Codable, Identifiable, Sendable, Equatable {
    public let peerID: String
    public var name: String
    public let publicKeyBase64: String
    public var endpoints: [String]
    public var bleHint: String?
    public var lastSeenUnix: UInt64
    public let createdUnix: UInt64

    public var id: String { peerID }

    public var shortID: String {
        String(peerID.prefix(8))
    }

    public var publicKeyData: Data? {
        guard let data = Data(base64Encoded: publicKeyBase64),
              data.count == ScratchSyncConstants.keyLength else {
            return nil
        }
        return data
    }

    enum CodingKeys: String, CodingKey {
        case peerID = "peer_id"
        case name
        case publicKeyBase64 = "public_key_base64"
        case endpoints
        case bleHint = "ble_hint"
        case lastSeenUnix = "last_seen_unix"
        case createdUnix = "created_unix"
    }

    public init(
        peerID: String,
        name: String,
        publicKeyBase64: String,
        endpoints: [String] = [],
        bleHint: String? = nil,
        lastSeenUnix: UInt64 = 0,
        createdUnix: UInt64 = UInt64(max(0, Date().timeIntervalSince1970))
    ) {
        self.peerID = peerID
        self.name = name
        self.publicKeyBase64 = publicKeyBase64
        self.endpoints = endpoints
        self.bleHint = bleHint
        self.lastSeenUnix = lastSeenUnix
        self.createdUnix = createdUnix
    }
}

public struct FinalizedPairCredentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let peerID: String
    public let remotePublicKey: Data
    public var sessionPSK: Data
    public let sasWords: [String]

    public init(
        peerID: String,
        remotePublicKey: Data,
        sessionPSK: Data,
        sasWords: [String]
    ) {
        self.peerID = peerID
        self.remotePublicKey = remotePublicKey
        self.sessionPSK = sessionPSK
        self.sasWords = sasWords
    }

    public var description: String {
        "FinalizedPairCredentials(peerID: \(peerID), sasWords: \(sasWords.count), sessionPSK: [REDACTED])"
    }

    public var debugDescription: String {
        description
    }

    public mutating func zeroizeSecrets() {
        ScratchbufSyncBridge.zeroize(&sessionPSK)
    }
}

public struct QRMatrix: Sendable, Equatable {
    public let size: Int
    public let modules: [UInt8]

    public init(size: Int, modules: [UInt8]) {
        self.size = size
        self.modules = modules
    }

    public func isDark(x: Int, y: Int) -> Bool {
        guard x >= 0, y >= 0, x < size, y < size else { return false }
        let idx = y * size + x
        guard idx < modules.count else { return false }
        return modules[idx] != 0
    }
}

public struct DecryptedPairFrame: Sendable, Equatable {
    public let msgType: SyncMsgType
    public let flags: UInt16
    public let payload: Data

    public init(msgType: SyncMsgType, flags: UInt16, payload: Data) {
        self.msgType = msgType
        self.flags = flags
        self.payload = payload
    }
}

public struct DecryptedSyncFrame: Sendable, Equatable {
    public let msgType: SyncMsgType
    public let flags: UInt16
    public let seq: UInt64
    public let payload: Data

    public init(msgType: SyncMsgType, flags: UInt16, seq: UInt64, payload: Data) {
        self.msgType = msgType
        self.flags = flags
        self.seq = seq
        self.payload = payload
    }
}

public typealias ScratchMergeResult = MergeOutcome

public enum MergeOutcome: Sendable, Equatable {
    case clean(winnerText: String, mergedVVJSON: String, changed: Bool)
    case conflict(
        winnerText: String,
        mergedVVJSON: String,
        archivedLoserText: String,
        loserHash16: String
    )

    public var isConflict: Bool {
        if case .conflict = self { return true }
        return false
    }

    public var changed: Bool {
        switch self {
        case .clean(_, _, let changed): return changed
        case .conflict: return true
        }
    }

    public var winnerText: String {
        switch self {
        case .clean(let winner, _, _): return winner
        case .conflict(let winner, _, _, _): return winner
        }
    }

    public var mergedVVJSON: String {
        switch self {
        case .clean(_, let vv, _): return vv
        case .conflict(_, let vv, _, _): return vv
        }
    }

    public var archivedLoserText: String? {
        switch self {
        case .clean: return nil
        case .conflict(_, _, let loser, _): return loser
        }
    }

    public var loserHash16: String? {
        switch self {
        case .clean: return nil
        case .conflict(_, _, _, let hash16): return hash16
        }
    }
}

// MARK: - Pairing Metadata Wire JSON Decoder

private struct ParsedPairingMetaJSON: Decodable, Sendable {
    let name: String
    let endpoints: [String]
    let bleHint: String?

    enum CodingKeys: String, CodingKey {
        case name
        case endpoints
        case bleHint = "ble_hint"
    }
}

// MARK: - ScratchPakeSession (RFC 9382 SPAKE2 over `edwards25519`)

private struct PakeHandleBox: @unchecked Sendable {
    var handle: OpaquePointer?
}

public final class ScratchPakeSession: Sendable {
    private let state: OSAllocatedUnfairLock<PakeHandleBox>
    public let localMessage: Data

    public init(initiatorPIN: String) throws {
        var msgBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.pakeMsgLength)
        let created: OpaquePointer? = initiatorPIN.withCString { pinCStr in
            msgBuf.withUnsafeMutableBufferPointer { dst in
                scratchpake_new_initiator(pinCStr, dst.baseAddress, dst.count)
            }
        }
        guard let created else {
            throw ScratchSyncError.invalidArgument
        }
        self.state = OSAllocatedUnfairLock(initialState: PakeHandleBox(handle: created))
        self.localMessage = Data(msgBuf)
    }

    public init(responderPIN: String, peerMsg33: Data) throws {
        guard peerMsg33.count == ScratchSyncConstants.pakeMsgLength else {
            throw ScratchSyncError.wireFormat
        }
        var msgBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.pakeMsgLength)
        let created: OpaquePointer? = responderPIN.withCString { pinCStr in
            peerMsg33.withUnsafeBytes { peerRaw in
                msgBuf.withUnsafeMutableBufferPointer { dst in
                    scratchpake_new_responder(
                        pinCStr,
                        peerRaw.bindMemory(to: UInt8.self).baseAddress,
                        peerMsg33.count,
                        dst.baseAddress,
                        dst.count
                    )
                }
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.state = OSAllocatedUnfairLock(initialState: PakeHandleBox(handle: created))
        self.localMessage = Data(msgBuf)
    }

    public static func startInitiator(pin: String) throws -> (session: ScratchPakeSession, msg33: Data) {
        let session = try ScratchPakeSession(initiatorPIN: pin)
        return (session, session.localMessage)
    }

    public static func startResponder(
        pin: String,
        peerMsg33: Data
    ) throws -> (session: ScratchPakeSession, msg33: Data) {
        let session = try ScratchPakeSession(responderPIN: pin, peerMsg33: peerMsg33)
        return (session, session.localMessage)
    }

    deinit {
        close()
    }

    public func close() {
        let ptr = state.withLock { box -> OpaquePointer? in
            let current = box.handle
            box.handle = nil
            return current
        }
        if let ptr {
            scratchpake_free(ptr)
        }
    }

    public func finishInitiator(peerMsg33: Data) throws -> (pakePSK: Data, prologue: Data) {
        guard peerMsg33.count == ScratchSyncConstants.pakeMsgLength else {
            throw ScratchSyncError.wireFormat
        }
        var pskBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var prologueBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.pakePrologueLength)
        defer {
            for idx in pskBuf.indices {
                pskBuf[idx] = 0
            }
        }
        let status: Int32 = state.withLock { box in
            guard let handle = box.handle else {
                return Int32(SCRATCHSYNC_ERR_INVALID_STATE)
            }
            return peerMsg33.withUnsafeBytes { peerRaw in
                pskBuf.withUnsafeMutableBufferPointer { pskDst in
                    prologueBuf.withUnsafeMutableBufferPointer { prolDst in
                        scratchpake_finish_initiator(
                            handle,
                            peerRaw.bindMemory(to: UInt8.self).baseAddress,
                            peerMsg33.count,
                            pskDst.baseAddress,
                            prolDst.baseAddress,
                            prolDst.count
                        )
                    }
                }
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return (pakePSK: Data(pskBuf), prologue: Data(prologueBuf))
    }

    public func finishResponder() throws -> (pakePSK: Data, prologue: Data) {
        var pskBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var prologueBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.pakePrologueLength)
        defer {
            for idx in pskBuf.indices {
                pskBuf[idx] = 0
            }
        }
        let status: Int32 = state.withLock { box in
            guard let handle = box.handle else {
                return Int32(SCRATCHSYNC_ERR_INVALID_STATE)
            }
            return pskBuf.withUnsafeMutableBufferPointer { pskDst in
                prologueBuf.withUnsafeMutableBufferPointer { prolDst in
                    scratchpake_finish_responder(
                        handle,
                        pskDst.baseAddress,
                        prolDst.baseAddress,
                        prolDst.count
                    )
                }
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return (pakePSK: Data(pskBuf), prologue: Data(prologueBuf))
    }
}

// MARK: - ScratchPairSession (`Noise_XXpsk3_25519_ChaChaPoly_BLAKE2s`)

public final class ScratchPairSession: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init(
        initiatorLocalPrivateKey: Data,
        localPublicKey: Data,
        expectedRemotePublicKey: Data,
        qrPSK: Data
    ) throws {
        guard initiatorLocalPrivateKey.count == ScratchSyncConstants.keyLength,
              localPublicKey.count == ScratchSyncConstants.keyLength,
              expectedRemotePublicKey.count == ScratchSyncConstants.keyLength,
              qrPSK.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        let created: OpaquePointer? = initiatorLocalPrivateKey.withUnsafeBytes { privRaw in
            localPublicKey.withUnsafeBytes { pubRaw in
                expectedRemotePublicKey.withUnsafeBytes { expRaw in
                    qrPSK.withUnsafeBytes { pskRaw in
                        scratchpair_new_initiator(
                            privRaw.bindMemory(to: UInt8.self).baseAddress,
                            pubRaw.bindMemory(to: UInt8.self).baseAddress,
                            expRaw.bindMemory(to: UInt8.self).baseAddress,
                            pskRaw.bindMemory(to: UInt8.self).baseAddress
                        )
                    }
                }
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.handle = created
    }

    public init(
        responderLocalPrivateKey: Data,
        localPublicKey: Data,
        qrPSK: Data
    ) throws {
        guard responderLocalPrivateKey.count == ScratchSyncConstants.keyLength,
              localPublicKey.count == ScratchSyncConstants.keyLength,
              qrPSK.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        let created: OpaquePointer? = responderLocalPrivateKey.withUnsafeBytes { privRaw in
            localPublicKey.withUnsafeBytes { pubRaw in
                qrPSK.withUnsafeBytes { pskRaw in
                    scratchpair_new_responder(
                        privRaw.bindMemory(to: UInt8.self).baseAddress,
                        pubRaw.bindMemory(to: UInt8.self).baseAddress,
                        pskRaw.bindMemory(to: UInt8.self).baseAddress
                    )
                }
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.handle = created
    }

    public init(
        pakeInitiatorPrivateKey: Data,
        pakePSK: Data,
        prologue: Data
    ) throws {
        guard pakeInitiatorPrivateKey.count == ScratchSyncConstants.keyLength,
              pakePSK.count == ScratchSyncConstants.keyLength,
              prologue.count == ScratchSyncConstants.pakePrologueLength else {
            throw ScratchSyncError.invalidLength
        }
        let created: OpaquePointer? = pakeInitiatorPrivateKey.withUnsafeBytes { skRaw in
            pakePSK.withUnsafeBytes { pskRaw in
                prologue.withUnsafeBytes { prolRaw in
                    scratchpair_new_pake_initiator(
                        skRaw.bindMemory(to: UInt8.self).baseAddress,
                        pskRaw.bindMemory(to: UInt8.self).baseAddress,
                        prolRaw.bindMemory(to: UInt8.self).baseAddress,
                        prologue.count
                    )
                }
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.handle = created
    }

    public init(
        pakeResponderPrivateKey: Data,
        pakePSK: Data,
        prologue: Data
    ) throws {
        guard pakeResponderPrivateKey.count == ScratchSyncConstants.keyLength,
              pakePSK.count == ScratchSyncConstants.keyLength,
              prologue.count == ScratchSyncConstants.pakePrologueLength else {
            throw ScratchSyncError.invalidLength
        }
        let created: OpaquePointer? = pakeResponderPrivateKey.withUnsafeBytes { skRaw in
            pakePSK.withUnsafeBytes { pskRaw in
                prologue.withUnsafeBytes { prolRaw in
                    scratchpair_new_pake_responder(
                        skRaw.bindMemory(to: UInt8.self).baseAddress,
                        pskRaw.bindMemory(to: UInt8.self).baseAddress,
                        prolRaw.bindMemory(to: UInt8.self).baseAddress,
                        prologue.count
                    )
                }
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.handle = created
    }

    deinit {
        close()
    }

    /// Immediately destroy the native handle and zeroize internal ephemeral pairing secrets.
    public func close() {
        lock.lock()
        let ptr = handle
        handle = nil
        lock.unlock()
        if let ptr {
            scratchpair_free(ptr)
        }
    }

    public var isHandshakeDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return false }
        return scratchpair_is_handshake_done(handle) == 1
    }

    public func writeHandshake() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.maxHandshakeBytes)
        var outLen: Int = 0
        let status = outBuf.withUnsafeMutableBufferPointer { buf in
            scratchpair_write_handshake(handle, buf.baseAddress, buf.count, &outLen)
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func readHandshake(_ message: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let status: Int32 = message.withUnsafeBytes { raw in
            scratchpair_read_handshake(handle, raw.bindMemory(to: UInt8.self).baseAddress, message.count)
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
    }

    public func sasWords() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status = scratchpair_sas_words(handle, &outPtr, &outLen)
        guard status == Int32(SCRATCHSYNC_OK), let ptr = outPtr, outLen > 0 else {
            if let ptr = outPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError(statusCode: status)
        }
        defer { scratchsync_free_bytes(ptr, outLen) }
        let utf8 = String(decoding: UnsafeBufferPointer(start: ptr, count: outLen), as: UTF8.self)
        return utf8.split(separator: " ").map(String.init)
    }

    public func encryptFrame(
        msgType: SyncMsgType,
        flags: UInt16 = 0,
        payload: Data = Data()
    ) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.maxTransportBytes)
        var outLen: Int = 0
        let status: Int32 = payload.withUnsafeBytes { payloadRaw in
            outBuf.withUnsafeMutableBufferPointer { dst in
                scratchpair_encrypt_frame(
                    handle,
                    msgType.rawValue,
                    flags,
                    payloadRaw.bindMemory(to: UInt8.self).baseAddress,
                    payload.count,
                    dst.baseAddress,
                    dst.count,
                    &outLen
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func decryptFrame(_ ciphertext: Data) throws -> DecryptedPairFrame {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var msgTypeRaw: UInt8 = 0
        var flags: UInt16 = 0
        var outBuf = [UInt8](repeating: 0, count: max(64, ciphertext.count))
        var payloadLen: Int = 0
        let status: Int32 = ciphertext.withUnsafeBytes { cipherRaw in
            outBuf.withUnsafeMutableBufferPointer { dst in
                scratchpair_decrypt_frame(
                    handle,
                    cipherRaw.bindMemory(to: UInt8.self).baseAddress,
                    ciphertext.count,
                    &msgTypeRaw,
                    &flags,
                    dst.baseAddress,
                    dst.count,
                    &payloadLen
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        guard let msgType = SyncMsgType(rawValue: msgTypeRaw) else {
            throw ScratchSyncError.wireFormat
        }
        return DecryptedPairFrame(
            msgType: msgType,
            flags: flags,
            payload: Data(outBuf.prefix(payloadLen))
        )
    }

    public func buildPQEKFrame() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.pairPQFrameLength)
        var outLen: Int = 0
        let status = outBuf.withUnsafeMutableBufferPointer { dst in
            scratchpair_build_pq_ek(handle, dst.baseAddress, dst.count, &outLen)
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func processPQEKAndBuildCTFrame(_ frame: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.pairPQFrameLength)
        var outLen: Int = 0
        let status: Int32 = frame.withUnsafeBytes { inRaw in
            outBuf.withUnsafeMutableBufferPointer { dst in
                scratchpair_process_pq_ek_build_ct(
                    handle,
                    inRaw.bindMemory(to: UInt8.self).baseAddress,
                    frame.count,
                    dst.baseAddress,
                    dst.count,
                    &outLen
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func processPQCTFrame(_ frame: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let status: Int32 = frame.withUnsafeBytes { inRaw in
            scratchpair_process_pq_ct(
                handle,
                inRaw.bindMemory(to: UInt8.self).baseAddress,
                frame.count
            )
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
    }

    public func finalizeCredentials() throws -> FinalizedPairCredentials {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var peerIDBuf = [CChar](repeating: 0, count: ScratchSyncConstants.peerIDHexBufferLength)
        var remotePK = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var sessionPSK = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var sasPtr: UnsafeMutablePointer<UInt8>?
        var sasLen: Int = 0
        let status: Int32 = peerIDBuf.withUnsafeMutableBufferPointer { pidBuf in
            remotePK.withUnsafeMutableBufferPointer { pkBuf in
                sessionPSK.withUnsafeMutableBufferPointer { pskBuf in
                    scratchpair_finalize_credentials(
                        handle,
                        pidBuf.baseAddress,
                        pkBuf.baseAddress,
                        pskBuf.baseAddress,
                        &sasPtr,
                        &sasLen
                    )
                }
            }
        }
        defer {
            if let sasPtr {
                scratchsync_free_bytes(sasPtr, sasLen)
            }
            for idx in sessionPSK.indices {
                sessionPSK[idx] = 0
            }
        }
        guard status == Int32(SCRATCHSYNC_OK), let sasPtr, sasLen > 0 else {
            throw ScratchSyncError(statusCode: status)
        }
        let peerIDBytes = peerIDBuf.prefix(32).map { UInt8(bitPattern: $0) }
        let peerID = String(decoding: peerIDBytes, as: UTF8.self)
        let sasText = String(decoding: UnsafeBufferPointer(start: sasPtr, count: sasLen), as: UTF8.self)
        return FinalizedPairCredentials(
            peerID: peerID,
            remotePublicKey: Data(remotePK),
            sessionPSK: Data(sessionPSK),
            sasWords: sasText.split(separator: " ").map(String.init)
        )
    }
}

// MARK: - ScratchSyncSession (`Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s`)

public final class ScratchSyncSession: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var txScratch: [UInt8] = []
    private var rxScratch: [UInt8] = []

    public init(
        initiatorLocalPrivateKey: Data,
        localPublicKey: Data,
        remotePublicKey: Data,
        sessionPSK: Data
    ) throws {
        guard initiatorLocalPrivateKey.count == ScratchSyncConstants.keyLength,
              localPublicKey.count == ScratchSyncConstants.keyLength,
              remotePublicKey.count == ScratchSyncConstants.keyLength,
              sessionPSK.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        let created: OpaquePointer? = initiatorLocalPrivateKey.withUnsafeBytes { privRaw in
            localPublicKey.withUnsafeBytes { pubRaw in
                remotePublicKey.withUnsafeBytes { remRaw in
                    sessionPSK.withUnsafeBytes { pskRaw in
                        scratchsync_new_initiator(
                            privRaw.bindMemory(to: UInt8.self).baseAddress,
                            pubRaw.bindMemory(to: UInt8.self).baseAddress,
                            remRaw.bindMemory(to: UInt8.self).baseAddress,
                            pskRaw.bindMemory(to: UInt8.self).baseAddress
                        )
                    }
                }
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.handle = created
    }

    public init(
        responderLocalPrivateKey: Data,
        localPublicKey: Data
    ) throws {
        guard responderLocalPrivateKey.count == ScratchSyncConstants.keyLength,
              localPublicKey.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        let created: OpaquePointer? = responderLocalPrivateKey.withUnsafeBytes { privRaw in
            localPublicKey.withUnsafeBytes { pubRaw in
                scratchsync_new_responder(
                    privRaw.bindMemory(to: UInt8.self).baseAddress,
                    pubRaw.bindMemory(to: UInt8.self).baseAddress
                )
            }
        }
        guard let created else {
            throw ScratchSyncError.cryptoFailure
        }
        self.handle = created
    }

    deinit {
        close()
    }

    /// Immediately destroy the native Noise transport handle and scrub scratch buffers.
    public func close() {
        lock.lock()
        let ptr = handle
        handle = nil
        if !txScratch.isEmpty {
            txScratch.withUnsafeMutableBytes { buf in
                _ = buf.initializeMemory(as: UInt8.self, repeating: 0)
            }
            txScratch.removeAll(keepingCapacity: false)
        }
        if !rxScratch.isEmpty {
            rxScratch.withUnsafeMutableBytes { buf in
                _ = buf.initializeMemory(as: UInt8.self, repeating: 0)
            }
            rxScratch.removeAll(keepingCapacity: false)
        }
        lock.unlock()
        if let ptr {
            scratchsync_free(ptr)
        }
    }

    public func initiatorWriteMsg1() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.maxHandshakeBytes)
        var outLen: Int = 0
        let status = outBuf.withUnsafeMutableBufferPointer { dst in
            scratchsync_initiator_write_msg1(handle, dst.baseAddress, dst.count, &outLen)
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func responderReadMsg1ExtractPeerPK(_ msg1: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var peerPK = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        let status: Int32 = msg1.withUnsafeBytes { raw in
            peerPK.withUnsafeMutableBufferPointer { dst in
                scratchsync_read_msg1_extract_peer_pk(
                    handle,
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    msg1.count,
                    dst.baseAddress
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(peerPK)
    }

    public func responderAccept(peerPSK: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        guard peerPSK.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.maxHandshakeBytes)
        var outLen: Int = 0
        let status: Int32 = peerPSK.withUnsafeBytes { pskRaw in
            outBuf.withUnsafeMutableBufferPointer { dst in
                scratchsync_responder_accept_with_psk(
                    handle,
                    pskRaw.bindMemory(to: UInt8.self).baseAddress,
                    dst.baseAddress,
                    dst.count,
                    &outLen
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func initiatorReadMsg2(_ msg2: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let status: Int32 = msg2.withUnsafeBytes { raw in
            scratchsync_initiator_read_msg2(
                handle,
                raw.bindMemory(to: UInt8.self).baseAddress,
                msg2.count
            )
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
    }

    public func buildPQKemEKFrame() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.syncPQFrameLength)
        var outLen: Int = 0
        let status = outBuf.withUnsafeMutableBufferPointer { dst in
            scratchsync_build_pq_kem_ek(handle, dst.baseAddress, dst.count, &outLen)
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func processPQKemEKAndBuildCTFrame(_ frame: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var outBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.syncPQFrameLength)
        var outLen: Int = 0
        let status: Int32 = frame.withUnsafeBytes { inRaw in
            outBuf.withUnsafeMutableBufferPointer { dst in
                scratchsync_process_pq_kem_ek_build_ct(
                    handle,
                    inRaw.bindMemory(to: UInt8.self).baseAddress,
                    frame.count,
                    dst.baseAddress,
                    dst.count,
                    &outLen
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(outBuf.prefix(outLen))
    }

    public func processPQKemCTFrame(_ frame: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let status: Int32 = frame.withUnsafeBytes { inRaw in
            scratchsync_process_pq_kem_ct(
                handle,
                inRaw.bindMemory(to: UInt8.self).baseAddress,
                frame.count
            )
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
    }

    public func encryptFrame(
        msgType: SyncMsgType,
        flags: UInt16 = 0,
        payload: Data = Data()
    ) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let neededCap = max(64, min(ScratchSyncConstants.maxTransportBytes, payload.count + 64))
        if txScratch.count < neededCap {
            txScratch = [UInt8](repeating: 0, count: neededCap)
        }
        var outLen: Int = 0
        let status: Int32 = payload.withUnsafeBytes { payloadRaw in
            txScratch.withUnsafeMutableBufferPointer { dst in
                scratchsync_encrypt_ssy1_frame(
                    handle,
                    msgType.rawValue,
                    flags,
                    payloadRaw.bindMemory(to: UInt8.self).baseAddress,
                    payload.count,
                    dst.baseAddress,
                    dst.count,
                    &outLen
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return txScratch.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress, outLen > 0 else { return Data() }
            return Data(bytes: base, count: outLen)
        }
    }

    public func decryptFrame(_ ciphertext: Data) throws -> DecryptedSyncFrame {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        var msgTypeRaw: UInt8 = 0
        var flags: UInt16 = 0
        var seq: UInt64 = 0
        let neededCap = max(64, min(ScratchSyncConstants.maxTransportBytes, ciphertext.count))
        if rxScratch.count < neededCap {
            rxScratch = [UInt8](repeating: 0, count: neededCap)
        }
        var payloadLen: Int = 0
        let status: Int32 = ciphertext.withUnsafeBytes { cipherRaw in
            rxScratch.withUnsafeMutableBufferPointer { dst in
                scratchsync_decrypt_ssy1_frame(
                    handle,
                    cipherRaw.bindMemory(to: UInt8.self).baseAddress,
                    ciphertext.count,
                    &msgTypeRaw,
                    &flags,
                    &seq,
                    dst.baseAddress,
                    dst.count,
                    &payloadLen
                )
            }
        }
        defer {
            if payloadLen > 0 && payloadLen <= rxScratch.count {
                rxScratch.withUnsafeMutableBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    base.update(repeating: 0, count: payloadLen)
                }
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        guard let msgType = SyncMsgType(rawValue: msgTypeRaw) else {
            throw ScratchSyncError.wireFormat
        }
        let payloadData: Data = rxScratch.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress, payloadLen > 0 else { return Data() }
            return Data(bytes: base, count: payloadLen)
        }
        return DecryptedSyncFrame(
            msgType: msgType,
            flags: flags,
            seq: seq,
            payload: payloadData
        )
    }

    public var needsRekey: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return false }
        return scratchsync_needs_rekey(handle) == 1
    }

    public func rekeyOutgoing() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let status = scratchsync_rekey_outgoing(handle)
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
    }

    public func rekeyIncoming() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw ScratchSyncError.closedHandle }
        let status = scratchsync_rekey_incoming(handle)
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
    }
}

// MARK: - Stateless Rust FFI Bridge Helpers

public enum ScratchbufSyncBridge: Sendable {
    /// Overwrites every byte of a sensitive `Data` buffer with zero before releasing storage.
    public static func zeroize(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: data.startIndex..<data.endIndex)
        data.removeAll(keepingCapacity: false)
    }

    /// CoW-safe in-place zeroization for an optional sensitive `Data` property.
    public static func zeroizeOptional(_ data: inout Data?) {
        guard data != nil else { return }
        zeroize(&data!)
        data = nil
    }

    public static func generateKeypair() throws -> SyncKeypair {
        var privBytes = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var pubBytes = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        let status: Int32 = privBytes.withUnsafeMutableBufferPointer { privBuf in
            pubBytes.withUnsafeMutableBufferPointer { pubBuf in
                scratchsync_generate_keypair(privBuf.baseAddress, pubBuf.baseAddress)
            }
        }
        defer {
            for idx in privBytes.indices {
                privBytes[idx] = 0
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        let pubData = Data(pubBytes)
        let pid = try peerID(for: pubData)
        return SyncKeypair(privateKey: Data(privBytes), publicKey: pubData, peerID: pid)
    }

    public static func randomBytes32() throws -> Data {
        var buf = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        let status: Int32 = buf.withUnsafeMutableBufferPointer { dst in
            scratchsync_random_bytes_32(dst.baseAddress)
        }
        defer {
            for idx in buf.indices {
                buf[idx] = 0
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(buf)
    }

    public static func peerID(for publicKey: Data) throws -> String {
        guard publicKey.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        var hexBuf = [CChar](repeating: 0, count: ScratchSyncConstants.peerIDHexBufferLength)
        let status: Int32 = publicKey.withUnsafeBytes { raw in
            hexBuf.withUnsafeMutableBufferPointer { dst in
                scratchsync_peer_id(raw.bindMemory(to: UInt8.self).baseAddress, dst.baseAddress)
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        let bytes = hexBuf.prefix(32).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func sha256(_ data: Data) throws -> Data {
        var out = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        let status: Int32 = data.withUnsafeBytes { raw in
            out.withUnsafeMutableBufferPointer { dst in
                scratchsync_sha256(
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    data.count,
                    dst.baseAddress
                )
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        return Data(out)
    }

    public static func sha256Hex(_ data: Data) throws -> String {
        let digest = try sha256(data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func generatePairingPIN() throws -> String {
        var pinBuf = [CChar](repeating: 0, count: ScratchSyncConstants.pinBufferLength)
        defer {
            for idx in pinBuf.indices {
                pinBuf[idx] = 0
            }
        }
        let status = pinBuf.withUnsafeMutableBufferPointer { dst in
            scratchsync_generate_pin(dst.baseAddress, dst.count)
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        let bytes = pinBuf.prefix(ScratchSyncConstants.pinLength).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func identitySafetyWords(pkA: Data, pkB: Data) throws -> String {
        guard pkA.count == ScratchSyncConstants.keyLength,
              pkB.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        var outBuf = [CChar](repeating: 0, count: 256)
        let status: Int32 = pkA.withUnsafeBytes { rawA in
            pkB.withUnsafeBytes { rawB in
                outBuf.withUnsafeMutableBufferPointer { dst in
                    scratchsync_identity_safety_words(
                        rawA.bindMemory(to: UInt8.self).baseAddress,
                        rawB.bindMemory(to: UInt8.self).baseAddress,
                        dst.baseAddress,
                        dst.count
                    )
                }
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        let bytes = outBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func hlcTick(
        previous: String?,
        nowUnixMs: UInt64,
        peerID: String
    ) throws -> String {
        var outBuf = [CChar](repeating: 0, count: ScratchSyncConstants.hlcBufferLength)
        let status: Int32 = withOptionalCString(previous) { prevPtr in
            peerID.withCString { peerPtr in
                outBuf.withUnsafeMutableBufferPointer { dst in
                    scratchsync_hlc_tick(
                        prevPtr,
                        nowUnixMs,
                        peerPtr,
                        dst.baseAddress,
                        dst.count
                    )
                }
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        let bytes = outBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func selectSymmetricLCA(
        localAncestors: [String],
        remoteAncestors: [String]
    ) throws -> String? {
        let encoder = JSONEncoder()
        let localJSONData = try encoder.encode(Array(localAncestors.prefix(16)))
        let remoteJSONData = try encoder.encode(Array(remoteAncestors.prefix(16)))
        let localJSON = String(decoding: localJSONData, as: UTF8.self)
        let remoteJSON = String(decoding: remoteJSONData, as: UTF8.self)

        var outBuf = [CChar](repeating: 0, count: 65)
        let status: Int32 = localJSON.withCString { localPtr in
            remoteJSON.withCString { remotePtr in
                outBuf.withUnsafeMutableBufferPointer { dst in
                    scratchsync_select_lca_json(
                        localPtr,
                        remotePtr,
                        dst.baseAddress,
                        dst.count
                    )
                }
            }
        }
        guard status == Int32(SCRATCHSYNC_OK) else {
            throw ScratchSyncError(statusCode: status)
        }
        if outBuf[0] == 0 {
            return nil
        }
        let bytes = outBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func withOptionalCString<R>(
        _ value: String?,
        _ body: (UnsafePointer<CChar>?) throws -> R
    ) rethrows -> R {
        if let value {
            return try value.withCString { try body($0) }
        }
        return try body(nil)
    }

    public static func mergeTextV2(
        localPeerID: String,
        localText: String,
        localVVJSON: String,
        localHLC: String?,
        remotePeerID: String,
        remoteText: String,
        remoteVVJSON: String,
        remoteHLC: String?,
        baseText: String?
    ) throws -> ScratchMergeResult {
        let maxMergeOutputBytes = ScratchSyncConstants.maxBufferBytes * 3 + 131_072
        let initialCap = min(
            maxMergeOutputBytes,
            max(4096, localText.utf8.count + remoteText.utf8.count + localVVJSON.utf8.count + remoteVVJSON.utf8.count + 4096)
        )
        var outBuf = [UInt8](repeating: 0, count: initialCap)
        var outLen: Int = 0

        func invokeMerge(_ buffer: inout [UInt8], _ requiredLen: inout Int) -> Int32 {
            localPeerID.withCString { localIDPtr in
                localText.withCString { localTextPtr in
                    localVVJSON.withCString { localVVPtr in
                        withOptionalCString(localHLC) { localHLCPtr in
                            remotePeerID.withCString { remoteIDPtr in
                                remoteText.withCString { remoteTextPtr in
                                    remoteVVJSON.withCString { remoteVVPtr in
                                        withOptionalCString(remoteHLC) { remoteHLCPtr in
                                            withOptionalCString(baseText) { basePtr in
                                                buffer.withUnsafeMutableBufferPointer { dst in
                                                    scratchsync_merge_text_v2(
                                                        localIDPtr,
                                                        localTextPtr,
                                                        localVVPtr,
                                                        localHLCPtr,
                                                        remoteIDPtr,
                                                        remoteTextPtr,
                                                        remoteVVPtr,
                                                        remoteHLCPtr,
                                                        basePtr,
                                                        dst.baseAddress,
                                                        dst.count,
                                                        &requiredLen
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var status = invokeMerge(&outBuf, &outLen)
        if status == Int32(SCRATCHSYNC_ERR_BUFFER_TOO_SMALL) {
            guard outLen >= Int(SCRATCHSYNC_MERGE_RESULT_HEADER_LEN),
                  outLen <= maxMergeOutputBytes else {
                throw ScratchSyncError.limitExceeded
            }
            outBuf = [UInt8](repeating: 0, count: outLen)
            var retryLen: Int = 0
            status = invokeMerge(&outBuf, &retryLen)
            outLen = retryLen
        }
        guard status == Int32(SCRATCHSYNC_OK),
              outLen >= Int(SCRATCHSYNC_MERGE_RESULT_HEADER_LEN),
              outLen <= outBuf.count else {
            throw ScratchSyncError(statusCode: status)
        }
        return try outBuf.withUnsafeBufferPointer { raw in
            try decodeMergeResult(UnsafeBufferPointer(rebasing: raw[0..<outLen]))
        }
    }

    public static func isAllowedMDNSIP(_ ip: String) -> Bool {
        ip.withCString { cstr in
            scratchsync_is_allowed_mdns_ip(cstr) == 1
        }
    }

    public static func validateAttachmentName(_ name: String) -> Bool {
        name.withCString { cstr in
            scratchsync_validate_attachment_name(cstr) == 1
        }
    }

    public static func shouldKeepOutbound(localID: String, remoteID: String) -> Bool {
        localID.withCString { localCStr in
            remoteID.withCString { remoteCStr in
                scratchsync_should_keep_outbound(localCStr, remoteCStr) == 1
            }
        }
    }

    public static func buildPairingURI(
        publicKey: Data,
        qrPSK: Data,
        deviceName: String,
        endpoints: [String] = [],
        bleHint: String? = nil,
        expiresUnix: UInt64
    ) throws -> String {
        guard publicKey.count == ScratchSyncConstants.keyLength,
              qrPSK.count == ScratchSyncConstants.keyLength else {
            throw ScratchSyncError.invalidLength
        }
        let endpointsCSV = endpoints.joined(separator: ",")
        var outLen: Int = 0
        let rawPtr: UnsafeMutablePointer<UInt8>? = publicKey.withUnsafeBytes { pkRaw in
            qrPSK.withUnsafeBytes { pskRaw in
                deviceName.withCString { nameCStr in
                    endpointsCSV.withCString { epCStr in
                        if let bleHint, !bleHint.isEmpty {
                            return bleHint.withCString { bleCStr in
                                scratchsync_build_pairing_uri(
                                    pkRaw.bindMemory(to: UInt8.self).baseAddress,
                                    pskRaw.bindMemory(to: UInt8.self).baseAddress,
                                    nameCStr,
                                    epCStr,
                                    bleCStr,
                                    expiresUnix,
                                    &outLen
                                )
                            }
                        } else {
                            return scratchsync_build_pairing_uri(
                                pkRaw.bindMemory(to: UInt8.self).baseAddress,
                                pskRaw.bindMemory(to: UInt8.self).baseAddress,
                                nameCStr,
                                epCStr,
                                nil,
                                expiresUnix,
                                &outLen
                            )
                        }
                    }
                }
            }
        }
        guard let ptr = rawPtr, outLen > 0 else {
            if let ptr = rawPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError.invalidURI
        }
        defer { scratchsync_free_bytes(ptr, outLen) }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: outLen), as: UTF8.self)
    }

    /// Normalizes legacy `scratchbuf-pair://v1?` aliases to canonical `scratchsync://pair/v1?`.
    public static func canonicalizePairingURI(_ rawURI: String) -> String {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("scratchbuf-pair://v1?") {
            return "scratchsync://pair/v1?" + trimmed.dropFirst("scratchbuf-pair://v1?".count)
        }
        return trimmed
    }

    public static func parsePairingURI(_ rawURI: String) throws -> PairingURIInfo {
        let uri = canonicalizePairingURI(rawURI)
        let uriBytes = Data(uri.utf8)
        var pkBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var pskBuf = [UInt8](repeating: 0, count: ScratchSyncConstants.keyLength)
        var expiresUnix: UInt64 = 0
        var metaPtr: UnsafeMutablePointer<UInt8>?
        var metaLen: Int = 0

        let status: Int32 = uriBytes.withUnsafeBytes { uriRaw in
            pkBuf.withUnsafeMutableBufferPointer { pkDst in
                pskBuf.withUnsafeMutableBufferPointer { pskDst in
                    scratchsync_parse_pairing_uri(
                        uriRaw.bindMemory(to: UInt8.self).baseAddress,
                        uriBytes.count,
                        pkDst.baseAddress,
                        pskDst.baseAddress,
                        &expiresUnix,
                        &metaPtr,
                        &metaLen
                    )
                }
            }
        }
        defer {
            if let metaPtr {
                scratchsync_free_bytes(metaPtr, metaLen)
            }
            for idx in pskBuf.indices {
                pskBuf[idx] = 0
            }
        }
        guard status == Int32(SCRATCHSYNC_OK), let metaPtr, metaLen > 0 else {
            throw ScratchSyncError(statusCode: status)
        }
        let metaData = Data(bytes: metaPtr, count: metaLen)
        let meta: ParsedPairingMetaJSON
        do {
            meta = try JSONDecoder().decode(ParsedPairingMetaJSON.self, from: metaData)
        } catch {
            throw ScratchSyncError.invalidURI
        }
        let pkData = Data(pkBuf)
        let pid = try peerID(for: pkData)
        return PairingURIInfo(
            publicKey: pkData,
            qrPSK: Data(pskBuf),
            deviceName: meta.name,
            endpoints: meta.endpoints,
            bleHint: meta.bleHint,
            expiresUnix: expiresUnix,
            peerID: pid
        )
    }

    public static func isValidPairingURI(_ rawURI: String) -> Bool {
        guard var parsed = try? parsePairingURI(rawURI) else {
            return false
        }
        parsed.zeroizeSecrets()
        return true
    }

    public static func qrMatrix(for uri: String) throws -> QRMatrix {
        let uriBytes = Data(uri.utf8)
        var size: UInt32 = 0
        var outLen: Int = 0
        let rawPtr: UnsafeMutablePointer<UInt8>? = uriBytes.withUnsafeBytes { raw in
            scratchsync_qr_matrix(
                raw.bindMemory(to: UInt8.self).baseAddress,
                uriBytes.count,
                &size,
                &outLen
            )
        }
        guard let ptr = rawPtr, size > 0, outLen == Int(size) * Int(size) else {
            if let ptr = rawPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError.qrError
        }
        defer { scratchsync_free_bytes(ptr, outLen) }
        let modules = Array(UnsafeBufferPointer(start: ptr, count: outLen))
        return QRMatrix(size: Int(size), modules: modules)
    }

    public static func renderQRSVG(for uri: String) throws -> String {
        let uriBytes = Data(uri.utf8)
        var outLen: Int = 0
        let rawPtr: UnsafeMutablePointer<UInt8>? = uriBytes.withUnsafeBytes { raw in
            scratchsync_render_qr_svg(
                raw.bindMemory(to: UInt8.self).baseAddress,
                uriBytes.count,
                &outLen
            )
        }
        guard let ptr = rawPtr, outLen > 0 else {
            if let ptr = rawPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError.qrError
        }
        defer { scratchsync_free_bytes(ptr, outLen) }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: outLen), as: UTF8.self)
    }

    public static func renderQRUTF8(for uri: String, ansi: Bool = false) throws -> String {
        let uriBytes = Data(uri.utf8)
        var outLen: Int = 0
        let rawPtr: UnsafeMutablePointer<UInt8>? = uriBytes.withUnsafeBytes { raw in
            scratchsync_render_qr_utf8(
                raw.bindMemory(to: UInt8.self).baseAddress,
                uriBytes.count,
                ansi ? 1 : 0,
                &outLen
            )
        }
        guard let ptr = rawPtr, outLen > 0 else {
            if let ptr = rawPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError.qrError
        }
        defer { scratchsync_free_bytes(ptr, outLen) }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: outLen), as: UTF8.self)
    }

    public static func renderQRASCII(for uri: String) throws -> String {
        let uriBytes = Data(uri.utf8)
        var outLen: Int = 0
        let rawPtr: UnsafeMutablePointer<UInt8>? = uriBytes.withUnsafeBytes { raw in
            scratchsync_render_qr_ascii(
                raw.bindMemory(to: UInt8.self).baseAddress,
                uriBytes.count,
                &outLen
            )
        }
        guard let ptr = rawPtr, outLen > 0 else {
            if let ptr = rawPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError.qrError
        }
        defer { scratchsync_free_bytes(ptr, outLen) }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: outLen), as: UTF8.self)
    }

    public static func mergeText(
        localPeerID: String,
        localText: String,
        localVVJSON: String,
        remotePeerID: String,
        remoteText: String,
        remoteVVJSON: String,
        baseText: String?
    ) throws -> MergeOutcome {
        let localTextData = Data(localText.utf8)
        let localVVData = Data(localVVJSON.utf8)
        let remoteTextData = Data(remoteText.utf8)
        let remoteVVData = Data(remoteVVJSON.utf8)
        let baseData = baseText.map { Data($0.utf8) }
        var emptyBaseSentinel: UInt8 = 0
        var outLen: Int = 0

        let rawPtr: UnsafeMutablePointer<UInt8>? = localPeerID.withCString { localCStr in
            remotePeerID.withCString { remoteCStr in
                localTextData.withUnsafeBytes { localTextRaw in
                    localVVData.withUnsafeBytes { localVVRaw in
                        remoteTextData.withUnsafeBytes { remoteTextRaw in
                            remoteVVData.withUnsafeBytes { remoteVVRaw in
                                if let baseData {
                                    if baseData.isEmpty {
                                        return withUnsafePointer(to: &emptyBaseSentinel) { sentinelPtr in
                                            scratchsync_merge_text(
                                                localCStr,
                                                localTextRaw.bindMemory(to: UInt8.self).baseAddress,
                                                localTextData.count,
                                                localVVRaw.bindMemory(to: UInt8.self).baseAddress,
                                                localVVData.count,
                                                remoteCStr,
                                                remoteTextRaw.bindMemory(to: UInt8.self).baseAddress,
                                                remoteTextData.count,
                                                remoteVVRaw.bindMemory(to: UInt8.self).baseAddress,
                                                remoteVVData.count,
                                                sentinelPtr,
                                                0,
                                                &outLen
                                            )
                                        }
                                    }
                                    return baseData.withUnsafeBytes { baseRaw in
                                        scratchsync_merge_text(
                                            localCStr,
                                            localTextRaw.bindMemory(to: UInt8.self).baseAddress,
                                            localTextData.count,
                                            localVVRaw.bindMemory(to: UInt8.self).baseAddress,
                                            localVVData.count,
                                            remoteCStr,
                                            remoteTextRaw.bindMemory(to: UInt8.self).baseAddress,
                                            remoteTextData.count,
                                            remoteVVRaw.bindMemory(to: UInt8.self).baseAddress,
                                            remoteVVData.count,
                                            baseRaw.bindMemory(to: UInt8.self).baseAddress,
                                            baseData.count,
                                            &outLen
                                        )
                                    }
                                } else {
                                    return scratchsync_merge_text(
                                        localCStr,
                                        localTextRaw.bindMemory(to: UInt8.self).baseAddress,
                                        localTextData.count,
                                        localVVRaw.bindMemory(to: UInt8.self).baseAddress,
                                        localVVData.count,
                                        remoteCStr,
                                        remoteTextRaw.bindMemory(to: UInt8.self).baseAddress,
                                        remoteTextData.count,
                                        remoteVVRaw.bindMemory(to: UInt8.self).baseAddress,
                                        remoteVVData.count,
                                        nil,
                                        0,
                                        &outLen
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        guard let ptr = rawPtr, outLen >= Int(SCRATCHSYNC_MERGE_RESULT_HEADER_LEN) else {
            if let ptr = rawPtr {
                scratchsync_free_bytes(ptr, outLen)
            }
            throw ScratchSyncError.wireFormat
        }
        defer { scratchsync_free_bytes(ptr, outLen) }

        return try decodeMergeResult(UnsafeBufferPointer(start: ptr, count: outLen))
    }

    private static func decodeMergeResult(_ buf: UnsafeBufferPointer<UInt8>) throws -> MergeOutcome {
        let headerLen = Int(SCRATCHSYNC_MERGE_RESULT_HEADER_LEN)
        guard buf.count >= headerLen,
              buf[0] == 0x53, buf[1] == 0x4D, buf[2] == 0x52, buf[3] == 0x31 else { // "SMR1"
            throw ScratchSyncError.wireFormat
        }
        let outcomeRaw = buf[4]
        let changed = buf[5] != 0
        let wLen = Int(readBEUInt32(buf, offset: 8))
        let vLen = Int(readBEUInt32(buf, offset: 12))
        let lLen = Int(readBEUInt32(buf, offset: 16))
        let hLen = Int(readBEUInt32(buf, offset: 20))

        guard let expectedTotal = checkedSum(headerLen, wLen, vLen, lLen, hLen),
              expectedTotal == buf.count else {
            throw ScratchSyncError.wireFormat
        }

        var off = headerLen
        let winnerText = String(decoding: UnsafeBufferPointer(rebasing: buf[off..<(off + wLen)]), as: UTF8.self)
        off += wLen
        let mergedVVJSON = String(decoding: UnsafeBufferPointer(rebasing: buf[off..<(off + vLen)]), as: UTF8.self)
        off += vLen

        if outcomeRaw == UInt8(SCRATCHSYNC_MERGE_OUTCOME_CLEAN) {
            guard lLen == 0, hLen == 0 else {
                throw ScratchSyncError.wireFormat
            }
            return .clean(winnerText: winnerText, mergedVVJSON: mergedVVJSON, changed: changed)
        } else if outcomeRaw == UInt8(SCRATCHSYNC_MERGE_OUTCOME_CONFLICT) {
            let loserText = String(decoding: UnsafeBufferPointer(rebasing: buf[off..<(off + lLen)]), as: UTF8.self)
            off += lLen
            let hash16 = String(decoding: UnsafeBufferPointer(rebasing: buf[off..<(off + hLen)]), as: UTF8.self)
            return .conflict(
                winnerText: winnerText,
                mergedVVJSON: mergedVVJSON,
                archivedLoserText: loserText,
                loserHash16: hash16
            )
        } else {
            throw ScratchSyncError.wireFormat
        }
    }

    private static func readBEUInt32(_ buf: UnsafeBufferPointer<UInt8>, offset: Int) -> UInt32 {
        (UInt32(buf[offset]) << 24)
            | (UInt32(buf[offset + 1]) << 16)
            | (UInt32(buf[offset + 2]) << 8)
            | UInt32(buf[offset + 3])
    }

    private static func checkedSum(_ values: Int...) -> Int? {
        var total = 0
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value)
            if overflow { return nil }
            total = next
        }
        return total
    }
}
