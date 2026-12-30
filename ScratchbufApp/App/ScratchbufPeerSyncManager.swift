// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth
#endif
import Darwin
import Foundation
@preconcurrency import Network
import Observation
import os
import Security
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Public Peer Sync UI Models

public enum PeerSyncStatus: Equatable, Sendable {
    case offline
    case listening
    case syncing
    case synced(Date)
    case conflict(String)
    case error(String)

    public var badgeText: String {
        switch self {
        case .offline: "Offline"
        case .listening: "Listening"
        case .syncing: "Syncing…"
        case .synced: "Synced"
        case .conflict: "Conflict"
        case .error: "Error"
        }
    }

    public var systemImage: String {
        switch self {
        case .offline: "antenna.radiowaves.left.and.right.slash"
        case .listening: "antenna.radiowaves.left.and.right"
        case .syncing: "arrow.triangle.2.circlepath"
        case .synced: "checkmark.circle.fill"
        case .conflict: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

public struct PeerTransportFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let lan = PeerTransportFlags(rawValue: 1 << 0)
    public static let direct = PeerTransportFlags(rawValue: 1 << 1)
    public static let bluetooth = PeerTransportFlags(rawValue: 1 << 2)
}

public struct PendingPairingConfirmation: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let peerID: String
    public let peerName: String
    public let sasWords: [String]
    public let endpoints: [String]
    public let bleHint: String?
    public let isResponder: Bool

    public init(
        id: UUID = UUID(),
        peerID: String,
        peerName: String,
        sasWords: [String],
        endpoints: [String],
        bleHint: String?,
        isResponder: Bool
    ) {
        self.id = id
        self.peerID = peerID
        self.peerName = peerName
        self.sasWords = sasWords
        self.endpoints = endpoints
        self.bleHint = bleHint
        self.isResponder = isResponder
    }
}

public struct LocalPairingQRState: Sendable, Equatable {
    public let uri: String
    public let matrix: QRMatrix
    public let expiresAt: Date
    public let endpoints: [String]

    public init(uri: String, matrix: QRMatrix, expiresAt: Date, endpoints: [String]) {
        self.uri = uri
        self.matrix = matrix
        self.expiresAt = expiresAt
        self.endpoints = endpoints
    }
}

// MARK: - Device-Local Keychain Vault (WhenUnlockedThisDeviceOnly, Never iCloud Keychain)

private final class PeerSyncKeychainVault: Sendable {
    private static let service = "com.theesfeld.scratchbuf.sync"
    private static let identityAccount = "com.theesfeld.scratchbuf.sync.identity"
    private static let pskPrefix = "com.theesfeld.scratchbuf.sync.psk."

    private let useInMemoryVault: Bool
    private let memoryStore = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    init(useInMemoryVault: Bool) {
        self.useInMemoryVault = useInMemoryVault
    }

    func loadIdentity() -> SyncKeypair? {
        guard var combined = readItem(account: Self.identityAccount),
              combined.count == ScratchSyncConstants.keyLength * 2 else {
            return nil
        }
        defer { ScratchbufSyncBridge.zeroize(&combined) }
        let priv = Data(combined.prefix(ScratchSyncConstants.keyLength))
        let pub = Data(combined.suffix(ScratchSyncConstants.keyLength))
        guard let pid = try? ScratchbufSyncBridge.peerID(for: pub) else {
            return nil
        }
        return SyncKeypair(privateKey: priv, publicKey: pub, peerID: pid)
    }

    @discardableResult
    func saveIdentity(_ keypair: SyncKeypair) -> Bool {
        var combined = Data()
        combined.reserveCapacity(ScratchSyncConstants.keyLength * 2)
        combined.append(keypair.privateKey)
        combined.append(keypair.publicKey)
        defer { ScratchbufSyncBridge.zeroize(&combined) }
        return upsertItem(combined, account: Self.identityAccount)
    }

    func loadSessionPSK(peerID: String) -> Data? {
        guard let data = readItem(account: Self.pskPrefix + peerID),
              data.count == ScratchSyncConstants.keyLength else {
            return nil
        }
        return data
    }

    @discardableResult
    func saveSessionPSK(_ psk: Data, peerID: String) -> Bool {
        guard psk.count == ScratchSyncConstants.keyLength else { return false }
        return upsertItem(psk, account: Self.pskPrefix + peerID)
    }

    func deleteSessionPSK(peerID: String) {
        deleteItem(account: Self.pskPrefix + peerID)
    }

    func scrubInMemoryVaultIfNeeded() {
        guard useInMemoryVault else { return }
        memoryStore.withLock { store in
            for key in Array(store.keys) {
                if var val = store[key] {
                    ScratchbufSyncBridge.zeroize(&val)
                    store[key] = nil
                }
            }
        }
    }

    private func readItem(account: String) -> Data? {
        if useInMemoryVault {
            return memoryStore.withLock { $0[account] }
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    private func upsertItem(_ data: Data, account: String) -> Bool {
        if useInMemoryVault {
            memoryStore.withLock { $0[account] = data }
            return true
        }
        deleteItem(account: account)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data,
        ]
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    private func deleteItem(account: String) {
        if useInMemoryVault {
            memoryStore.withLock { store in
                if var existing = store.removeValue(forKey: account) {
                    ScratchbufSyncBridge.zeroize(&existing)
                }
            }
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Device-Local Non-Secret Persistence (peers.json, sync_vv.json, base_store/)

private struct BaseStoreIndexDocument: Codable, Sendable {
    var order: [String]
}

private struct PeerSyncLocalStorage: Sendable {
    private static let maxBaseStoreEntries = 32

    let baseDirectory: URL
    private let baseStoreDir: URL
    private let peersURL: URL
    private let vvURL: URL
    private let peerBasesURL: URL
    private let baseIndexURL: URL

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport
                .appendingPathComponent("scratchbuf", isDirectory: true)
                .appendingPathComponent("peer-sync", isDirectory: true)
        }
        self.baseStoreDir = self.baseDirectory.appendingPathComponent("base_store", isDirectory: true)
        self.peersURL = self.baseDirectory.appendingPathComponent("peers.json")
        self.vvURL = self.baseDirectory.appendingPathComponent("sync_vv.json")
        self.peerBasesURL = self.baseDirectory.appendingPathComponent("peer_bases.json")
        self.baseIndexURL = self.baseStoreDir.appendingPathComponent("index.json")

        try? FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.baseStoreDir, withIntermediateDirectories: true)
    }

    func loadPeers() -> [PairedPeerRecord] {
        guard let data = try? Data(contentsOf: peersURL),
              let decoded = try? JSONDecoder().decode([PairedPeerRecord].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(ScratchSyncConstants.maxPeers))
    }

    func savePeers(_ peers: [PairedPeerRecord]) {
        let bounded = Array(peers.prefix(ScratchSyncConstants.maxPeers))
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(bounded) else { return }
        writeAtomic(data, to: peersURL)
    }

    func loadVersionVector() -> [String: UInt64] {
        guard let data = try? Data(contentsOf: vvURL),
              let decoded = try? JSONDecoder().decode([String: UInt64].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func saveVersionVector(_ vv: [String: UInt64]) {
        let filtered = vv.filter { $0.value > 0 }
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(filtered) else { return }
        writeAtomic(data, to: vvURL)
    }

    func encodeVersionVectorJSON(_ vv: [String: UInt64]) -> String {
        let filtered = vv.filter { $0.value > 0 }
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(filtered),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    func parseVersionVectorJSON(_ json: String) -> [String: UInt64] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: UInt64].self, from: data) else {
            return [:]
        }
        return decoded.filter { $0.value > 0 }
    }

    func loadPeerBases() -> [String: String] {
        guard let data = try? Data(contentsOf: peerBasesURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func savePeerBases(_ bases: [String: String]) {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(bases) else { return }
        writeAtomic(data, to: peerBasesURL)
    }

    @discardableResult
    func storeBaseBlob(_ text: String, pinnedHashes: Set<String>) -> String? {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let data = Data(normalized.utf8)
        guard data.count <= ScratchSyncConstants.maxBufferBytes,
              let sha = try? ScratchbufSyncBridge.sha256Hex(data) else {
            return nil
        }

        let blobURL = baseStoreDir.appendingPathComponent("\(sha).txt")
        if !FileManager.default.fileExists(atPath: blobURL.path) {
            writeAtomic(data, to: blobURL)
        }

        var index = loadBaseIndex()
        index.order.removeAll { $0 == sha }
        index.order.append(sha)

        var steps = 0
        while index.order.count > Self.maxBaseStoreEntries && steps <= Self.maxBaseStoreEntries * 2 {
            steps += 1
            let evictIdx = index.order.firstIndex { !pinnedHashes.contains($0) } ?? 0
            if evictIdx < index.order.count {
                let evicted = index.order.remove(at: evictIdx)
                let evictedURL = baseStoreDir.appendingPathComponent("\(evicted).txt")
                try? FileManager.default.removeItem(at: evictedURL)
            } else {
                break
            }
        }
        saveBaseIndex(index)
        return sha
    }

    func loadBaseBlob(sha256: String) -> String? {
        guard Self.isValidSHA256Hex(sha256) else { return nil }
        let url = baseStoreDir.appendingPathComponent("\(sha256).txt")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func recentAncestors(limit: Int = 16) -> [String] {
        Array(loadBaseIndex().order.reversed().prefix(limit))
    }

    func findLCA(remoteAncestors: [String], fallbackHash: String?) -> String? {
        for hash in remoteAncestors {
            if let blob = loadBaseBlob(sha256: hash) {
                return blob
            }
        }
        if let fallbackHash, let blob = loadBaseBlob(sha256: fallbackHash) {
            return blob
        }
        return nil
    }

    private func loadBaseIndex() -> BaseStoreIndexDocument {
        guard let data = try? Data(contentsOf: baseIndexURL),
              let doc = try? JSONDecoder().decode(BaseStoreIndexDocument.self, from: data) else {
            return BaseStoreIndexDocument(order: [])
        }
        return doc
    }

    private func saveBaseIndex(_ doc: BaseStoreIndexDocument) {
        guard let data = try? ScratchbufCodec.makeSortedEncoder().encode(doc) else { return }
        writeAtomic(data, to: baseIndexURL)
    }

    private func writeAtomic(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: url, options: [.atomic])
        #endif
    }

    private static func isValidSHA256Hex(_ s: String) -> Bool {
        guard s.utf8.count == 64 else { return false }
        return s.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 97 && b <= 102)
        }
    }
}

// MARK: - Transport-Agnostic Framed Channel (`[u16_be len][noise_bytes]`)

private protocol FramedByteChannel: Sendable {
    func readExact(_ count: Int, timeoutSeconds: Double) async throws -> Data
    func writeAll(_ data: Data) async throws
    func markAuthenticated()
    func close()
}

private extension FramedByteChannel {
    func markAuthenticated() {}

    func writeOuterFrame(_ noiseBytes: Data, isHandshake: Bool) async throws {
        let minLen = isHandshake ? 1 : ScratchSyncConstants.minTransportBytes
        let maxLen = isHandshake ? ScratchSyncConstants.maxHandshakeBytes : ScratchSyncConstants.maxTransportBytes
        guard noiseBytes.count >= minLen, noiseBytes.count <= maxLen else {
            throw ScratchSyncError.wireFormat
        }
        var packet = Data(capacity: 2 + noiseBytes.count)
        let len16 = UInt16(noiseBytes.count)
        packet.append(UInt8((len16 >> 8) & 0xFF))
        packet.append(UInt8(len16 & 0xFF))
        packet.append(noiseBytes)
        try await writeAll(packet)
    }

    func readOuterFrame(isHandshake: Bool) async throws -> Data {
        let timeoutSeconds: Double = isHandshake ? 5.0 : 15.0
        let prefix = try await readExact(2, timeoutSeconds: timeoutSeconds)
        let len = (Int(prefix[0]) << 8) | Int(prefix[1])
        let minLen = isHandshake ? 1 : ScratchSyncConstants.minTransportBytes
        let maxLen = isHandshake ? ScratchSyncConstants.maxHandshakeBytes : ScratchSyncConstants.maxTransportBytes
        guard len >= minLen, len <= maxLen else {
            throw ScratchSyncError.wireFormat
        }
        return try await readExact(len, timeoutSeconds: timeoutSeconds)
    }
}

private enum TransportChannelError: LocalizedError, Sendable {
    case closed
    case timedOut
    case invalidEndpoint(String)
    case connectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .closed: "Peer connection closed."
        case .timedOut: "Peer connection timed out."
        case .invalidEndpoint(let ep): "Invalid endpoint: \(ep)"
        case .connectionFailed(let msg): msg
        }
    }
}

// MARK: - TCP Framed Channel (`Network.framework` `NWConnection`)

private struct ReadTimeoutState: Sendable {
    var resumed: Bool = false
    var timeoutTask: Task<Void, Never>?
}

private final class TCPFramedChannel: FramedByteChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let onAuthenticatedCallback: (@Sendable () -> Void)?
    private let onCloseCallback: (@Sendable () -> Void)?
    private let authenticatedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let closedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        onAuthenticated: (@Sendable () -> Void)? = nil,
        onClose: (@Sendable () -> Void)? = nil
    ) {
        self.connection = connection
        self.queue = queue
        self.onAuthenticatedCallback = onAuthenticated
        self.onCloseCallback = onClose
    }

    func markAuthenticated() {
        let shouldNotify = authenticatedFlag.withLock { already -> Bool in
            if already { return false }
            already = true
            return true
        }
        if shouldNotify {
            onAuthenticatedCallback?()
        }
    }

    func startAndWaitReady(timeoutSeconds: Double = 8.0) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OSAllocatedUnfairLock<Bool>(initialState: false)
            let resumeOnce: @Sendable (Result<Void, Error>) -> Void = { result in
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }
                switch result {
                case .success:
                    continuation.resume()
                case .failure(let err):
                    continuation.resume(throwing: err)
                }
            }

            self.connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    resumeOnce(.success(()))
                case .failed(let error):
                    resumeOnce(.failure(TransportChannelError.connectionFailed(error.localizedDescription)))
                case .cancelled:
                    resumeOnce(.failure(TransportChannelError.closed))
                default:
                    break
                }
            }
            self.connection.start(queue: self.queue)

            self.queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                let didTimeout = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if didTimeout {
                    self.connection.cancel()
                    continuation.resume(throwing: TransportChannelError.timedOut)
                }
            }
        }
    }

    func readExact(_ count: Int, timeoutSeconds: Double = 15.0) async throws -> Data {
        guard count > 0 else { return Data() }
        if closedFlag.withLock({ $0 }) {
            throw TransportChannelError.closed
        }
        let channel = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                let state = OSAllocatedUnfairLock<ReadTimeoutState>(
                    initialState: ReadTimeoutState()
                )
                let finishOnce: @Sendable (Result<Data, Error>) -> Void = { result in
                    let (won, taskToCancel) = state.withLock { s -> (Bool, Task<Void, Never>?) in
                        if s.resumed { return (false, nil) }
                        s.resumed = true
                        let task = s.timeoutTask
                        s.timeoutTask = nil
                        return (true, task)
                    }
                    taskToCancel?.cancel()
                    guard won else { return }
                    switch result {
                    case .success(let data):
                        continuation.resume(returning: data)
                    case .failure(let err):
                        continuation.resume(throwing: err)
                    }
                }

                let timeoutTask = Task {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    let shouldTimeout = state.withLock { s -> Bool in
                        if s.resumed { return false }
                        s.resumed = true
                        s.timeoutTask = nil
                        return true
                    }
                    if shouldTimeout {
                        channel.close()
                        continuation.resume(throwing: TransportChannelError.timedOut)
                    }
                }

                let alreadyResumed = state.withLock { s -> Bool in
                    if s.resumed { return true }
                    s.timeoutTask = timeoutTask
                    return false
                }
                if alreadyResumed {
                    timeoutTask.cancel()
                }

                channel.connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                    if let error {
                        finishOnce(.failure(TransportChannelError.connectionFailed(error.localizedDescription)))
                        return
                    }
                    guard let data, data.count == count else {
                        finishOnce(.failure(isComplete ? TransportChannelError.closed : ScratchSyncError.wireFormat))
                        return
                    }
                    finishOnce(.success(data))
                }
            }
        } onCancel: {
            channel.close()
        }
    }

    func writeAll(_ data: Data) async throws {
        if closedFlag.withLock({ $0 }) {
            throw TransportChannelError.closed
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OSAllocatedUnfairLock<Bool>(initialState: false)
            self.connection.send(content: data, completion: .contentProcessed { error in
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }
                if let error {
                    continuation.resume(throwing: TransportChannelError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func close() {
        let shouldClose = closedFlag.withLock { already -> Bool in
            if already { return false }
            already = true
            return true
        }
        guard shouldClose else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        onCloseCallback?()
    }
}

// MARK: - BLE L2CAP Stream Framed Channel (`InputStream` / `OutputStream`)

private struct L2CAPStreamPairBox: @unchecked Sendable {
    let input: InputStream
    let output: OutputStream
}

private final class L2CAPStreamFramedChannel: FramedByteChannel, @unchecked Sendable {
    private let streams: L2CAPStreamPairBox
    private let ioQueue: DispatchQueue
    private let closedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(inputStream: InputStream, outputStream: OutputStream) {
        self.streams = L2CAPStreamPairBox(input: inputStream, output: outputStream)
        self.ioQueue = DispatchQueue(label: "com.theesfeld.scratchbuf.ble.l2cap.io.\(UUID().uuidString)")
        self.streams.input.open()
        self.streams.output.open()
    }

    deinit {
        close()
    }

    func readExact(_ count: Int, timeoutSeconds: Double = 15.0) async throws -> Data {
        guard count > 0 else { return Data() }
        let pair = streams
        let flag = closedFlag
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            ioQueue.async {
                let input = pair.input
                var collected = Data(capacity: count)
                var scratch = [UInt8](repeating: 0, count: min(count, 4096))
                let deadlineUptime = ProcessInfo.processInfo.systemUptime + timeoutSeconds
                while collected.count < count {
                    if flag.withLock({ $0 }) {
                        continuation.resume(throwing: TransportChannelError.closed)
                        return
                    }
                    if ProcessInfo.processInfo.systemUptime > deadlineUptime {
                        continuation.resume(throwing: TransportChannelError.timedOut)
                        return
                    }
                    let remaining = count - collected.count
                    let toRead = min(remaining, scratch.count)
                    if input.hasBytesAvailable {
                        let readCount = scratch.withUnsafeMutableBufferPointer { buf -> Int in
                            guard let base = buf.baseAddress else { return -1 }
                            return input.read(base, maxLength: toRead)
                        }
                        if readCount > 0 {
                            collected.append(contentsOf: scratch.prefix(readCount))
                        } else if readCount == 0 {
                            continuation.resume(throwing: TransportChannelError.closed)
                            return
                        } else {
                            let msg = input.streamError?.localizedDescription ?? "L2CAP read failed."
                            continuation.resume(throwing: TransportChannelError.connectionFailed(msg))
                            return
                        }
                    } else {
                        let status = input.streamStatus
                        if status == .atEnd || status == .closed || status == .error {
                            continuation.resume(throwing: TransportChannelError.closed)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                }
                continuation.resume(returning: collected)
            }
        }
    }

    func writeAll(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        let pair = streams
        let flag = closedFlag
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                let output = pair.output
                let bytes = [UInt8](data)
                var offset = 0
                let deadline = Date().addingTimeInterval(15.0)
                while offset < bytes.count {
                    if flag.withLock({ $0 }) {
                        continuation.resume(throwing: TransportChannelError.closed)
                        return
                    }
                    if Date() > deadline {
                        continuation.resume(throwing: TransportChannelError.timedOut)
                        return
                    }
                    if output.hasSpaceAvailable {
                        let written = bytes.withUnsafeBufferPointer { buf -> Int in
                            guard let base = buf.baseAddress else { return -1 }
                            return output.write(base.advanced(by: offset), maxLength: bytes.count - offset)
                        }
                        if written > 0 {
                            offset += written
                        } else {
                            let msg = output.streamError?.localizedDescription ?? "L2CAP write failed."
                            continuation.resume(throwing: TransportChannelError.connectionFailed(msg))
                            return
                        }
                    } else {
                        let status = output.streamStatus
                        if status == .atEnd || status == .closed || status == .error {
                            continuation.resume(throwing: TransportChannelError.closed)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                }
                continuation.resume()
            }
        }
    }

    func close() {
        let shouldClose = closedFlag.withLock { already -> Bool in
            if already { return false }
            already = true
            return true
        }
        guard shouldClose else { return }
        let pair = streams
        ioQueue.async {
            pair.input.close()
            pair.output.close()
        }
    }
}

// MARK: - Transport 1: LAN mDNS Listener & Browser (`Network.framework`)

private final class LANTransportController: @unchecked Sendable {
    private static let maxUnauthenticatedInboundConnections = 4
    private static let maxTotalInboundConnections = 16
    private static let maxDiscoveredPeers = 64

    private let queue = DispatchQueue(label: "com.theesfeld.scratchbuf.peersync.lan")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var activeConnections: [UUID: NWConnection] = [:]
    private var unauthenticatedInboundIDs: Set<UUID> = []
    private var pairedPeerIDs: Set<String> = []
    private var discoveredByPeerID: [String: NWEndpoint] = [:]

    private let onListeningPort: @Sendable (UInt16?) -> Void
    private let onInboundConnection: @Sendable (TCPFramedChannel) -> Void
    private let onDiscoveredPeersUpdated: @Sendable (Set<String>) -> Void

    init(
        onListeningPort: @escaping @Sendable (UInt16?) -> Void,
        onInboundConnection: @escaping @Sendable (TCPFramedChannel) -> Void,
        onDiscoveredPeersUpdated: @escaping @Sendable (Set<String>) -> Void
    ) {
        self.onListeningPort = onListeningPort
        self.onInboundConnection = onInboundConnection
        self.onDiscoveredPeersUpdated = onDiscoveredPeersUpdated
    }

    func updatePairedPeerIDs(_ peerIDs: Set<String>) {
        queue.async { [weak self] in
            self?.pairedPeerIDs = peerIDs
        }
    }

    func start(
        localPeerID: String,
        deviceName: String,
        enableBonjourDiscovery: Bool,
        pairedPeerIDs: Set<String>
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.pairedPeerIDs = pairedPeerIDs

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.enableKeepalive = true
            tcpOptions.connectionTimeout = 8
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.includePeerToPeer = true

            do {
                let newListener = try NWListener(using: params)
                if enableBonjourDiscovery {
                    var txt = NWTXTRecord()
                    txt["v"] = "1"
                    txt["id"] = localPeerID
                    let serviceName = String(deviceName.prefix(48))
                    newListener.service = NWListener.Service(
                        name: serviceName.isEmpty ? "scratchbuf" : serviceName,
                        type: ScratchSyncConstants.bonjourServiceType,
                        domain: nil,
                        txtRecord: txt
                    )
                }

                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.onListeningPort(self.listener?.port?.rawValue)
                    case .failed, .cancelled:
                        self.onListeningPort(nil)
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] conn in
                    guard let self else {
                        conn.cancel()
                        return
                    }
                    // Immediately reject excess unauthenticated/total inbound sockets before reading.
                    guard self.unauthenticatedInboundIDs.count < Self.maxUnauthenticatedInboundConnections,
                          self.activeConnections.count < Self.maxTotalInboundConnections else {
                        conn.cancel()
                        return
                    }
                    let id = UUID()
                    self.activeConnections[id] = conn
                    self.unauthenticatedInboundIDs.insert(id)
                    let channel = TCPFramedChannel(
                        connection: conn,
                        queue: self.queue,
                        onAuthenticated: { [weak self] in
                            self?.queue.async { [weak self] in
                                self?.unauthenticatedInboundIDs.remove(id)
                            }
                        },
                        onClose: { [weak self] in
                            self?.queue.async { [weak self] in
                                self?.unauthenticatedInboundIDs.remove(id)
                                self?.activeConnections.removeValue(forKey: id)
                            }
                        }
                    )
                    conn.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .failed, .cancelled:
                            self?.unauthenticatedInboundIDs.remove(id)
                            self?.activeConnections.removeValue(forKey: id)
                        default:
                            break
                        }
                    }
                    conn.start(queue: self.queue)
                    self.onInboundConnection(channel)
                }

                newListener.start(queue: self.queue)
                self.listener = newListener
            } catch {
                self.onListeningPort(nil)
            }

            if enableBonjourDiscovery {
                let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
                    type: ScratchSyncConstants.bonjourServiceType,
                    domain: nil
                )
                let browseParams = NWParameters()
                browseParams.includePeerToPeer = true
                let newBrowser = NWBrowser(for: descriptor, using: browseParams)
                newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
                    guard let self else { return }
                    var pairedResults: [(String, NWEndpoint)] = []
                    var unknownResults: [(String, NWEndpoint)] = []
                    for result in results {
                        guard case .bonjour(let txt) = result.metadata,
                              let version = txt["v"], version == "1",
                              let remoteID = txt["id"],
                              remoteID.count == 32,
                              remoteID != localPeerID else {
                            continue
                        }
                        if self.pairedPeerIDs.contains(remoteID) {
                            pairedResults.append((remoteID, result.endpoint))
                        } else {
                            unknownResults.append((remoteID, result.endpoint))
                        }
                    }

                    // Cap at 64 entries, always retaining paired peer IDs first so unknown LAN beacons
                    // can never evict paired peers.
                    var updated: [String: NWEndpoint] = [:]
                    for (peerID, endpoint) in pairedResults {
                        if updated.count < Self.maxDiscoveredPeers || updated[peerID] != nil {
                            updated[peerID] = endpoint
                        }
                    }
                    for (peerID, endpoint) in unknownResults {
                        if updated.count >= Self.maxDiscoveredPeers {
                            break
                        }
                        if updated[peerID] == nil {
                            updated[peerID] = endpoint
                        }
                    }
                    self.discoveredByPeerID = updated
                    self.onDiscoveredPeersUpdated(Set(updated.keys))
                }
                newBrowser.start(queue: self.queue)
                self.browser = newBrowser
            }
        }
    }

    func stop() {
        queue.sync {
            stopOnQueue()
        }
    }

    func dialDiscoveredPeer(peerID: String) async throws -> TCPFramedChannel {
        let endpoint: NWEndpoint? = queue.sync {
            discoveredByPeerID[peerID]
        }
        guard let endpoint else {
            throw TransportChannelError.connectionFailed("Peer not currently visible on LAN.")
        }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        let channel = TCPFramedChannel(connection: conn, queue: queue)
        try await channel.startAndWaitReady(timeoutSeconds: 6.0)

        // Enforce strict fail-closed private-IP mDNS allowlist on the resolved remote endpoint.
        guard case .hostPort(let host, _) = conn.currentPath?.remoteEndpoint else {
            channel.close()
            throw ScratchSyncError.cryptoFailure
        }
        let ipString = Self.extractHostString(host)
        guard ScratchbufPeerSyncManager.isAllowedResolvedMDNSIP(ipString) else {
            channel.close()
            throw ScratchSyncError.cryptoFailure
        }
        return channel
    }

    func dialDirectEndpoint(_ endpointString: String) async throws -> TCPFramedChannel {
        guard let parsed = Self.parseHostPort(endpointString),
              let nwPort = NWEndpoint.Port(rawValue: parsed.port) else {
            throw TransportChannelError.invalidEndpoint(endpointString)
        }
        let host = NWEndpoint.Host(parsed.host)
        let conn = NWConnection(host: host, port: nwPort, using: .tcp)
        let channel = TCPFramedChannel(connection: conn, queue: queue)
        try await channel.startAndWaitReady(timeoutSeconds: 8.0)
        return channel
    }

    private func stopOnQueue() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil

        browser?.browseResultsChangedHandler = nil
        browser?.stateUpdateHandler = nil
        browser?.cancel()
        browser = nil

        for conn in activeConnections.values {
            conn.cancel()
        }
        activeConnections.removeAll()
        unauthenticatedInboundIDs.removeAll()
        discoveredByPeerID.removeAll()
        onListeningPort(nil)
    }

    static func parseHostPort(_ raw: String) -> (host: String, port: UInt16)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let afterBracket = trimmed.index(after: closeIdx)
            guard afterBracket < trimmed.endIndex, trimmed[afterBracket] == ":" else { return nil }
            let portStr = String(trimmed[trimmed.index(after: afterBracket)...])
            guard !host.isEmpty, let port = UInt16(portStr), port > 0 else { return nil }
            return (host, port)
        }
        guard let colonIdx = trimmed.lastIndex(of: ":") else { return nil }
        let host = String(trimmed[..<colonIdx])
        let portStr = String(trimmed[trimmed.index(after: colonIdx)...])
        guard !host.isEmpty, !host.contains(":"), let port = UInt16(portStr), port > 0 else {
            return nil
        }
        return (host, port)
    }

    private static func extractHostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let addr):
            return addr.debugDescription
        case .ipv6(let addr):
            return addr.debugDescription
        case .name(let name, _):
            return name
        @unknown default:
            return ""
        }
    }

    /// Enumerates local LAN / ULA / CGNAT IP addresses (`getifaddrs`) filtered by `ScratchbufSyncBridge.isAllowedMDNSIP`.
    static func localPrivateEndpoints(port: UInt16) -> [String] {
        guard port > 0 else { return [] }
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [String] = []
        var seen = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        var steps = 0
        while let current = cursor, steps < 256 {
            steps += 1
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr else {
                continue
            }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let saLen = socklen_t(addr.pointee.sa_len)
            guard getnameinfo(addr, saLen, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let ipBytes = hostBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let ip = String(decoding: ipBytes, as: UTF8.self)
            guard ScratchbufSyncBridge.isAllowedMDNSIP(ip), seen.insert(ip).inserted else {
                continue
            }
            let formatted = (family == AF_INET6) ? "[\(ip)]:\(port)" : "\(ip):\(port)"
            results.append(formatted)
            if results.count >= 8 { break }
        }
        return results
    }
}

// MARK: - Transport 3: Opt-In Bluetooth LE L2CAP CoC (`CoreBluetooth`)

#if canImport(CoreBluetooth)
private final class BLETransportController: NSObject,
    CBCentralManagerDelegate,
    CBPeripheralManagerDelegate,
    CBPeripheralDelegate,
    @unchecked Sendable
{
    private static let serviceUUID = CBUUID(string: ScratchSyncConstants.bleServiceUUID)
    private static let psmCharacteristicUUID = CBUUID(string: ScratchSyncConstants.blePSMCharacteristicUUID)

    private let queue = DispatchQueue(label: "com.theesfeld.scratchbuf.peersync.ble")
    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var publishedPSM: CBL2CAPPSM = 0
    private var psmCharacteristic: CBMutableCharacteristic?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var activeChannels: [L2CAPStreamFramedChannel] = []

    private let onPublishedPSM: @Sendable (UInt16?) -> Void
    private let onInboundChannel: @Sendable (L2CAPStreamFramedChannel) -> Void
    private let onOutboundChannel: @Sendable (L2CAPStreamFramedChannel) -> Void

    init(
        onPublishedPSM: @escaping @Sendable (UInt16?) -> Void,
        onInboundChannel: @escaping @Sendable (L2CAPStreamFramedChannel) -> Void,
        onOutboundChannel: @escaping @Sendable (L2CAPStreamFramedChannel) -> Void
    ) {
        self.onPublishedPSM = onPublishedPSM
        self.onInboundChannel = onInboundChannel
        self.onOutboundChannel = onOutboundChannel
        super.init()
    }

    /// Lazily instantiates `CBCentralManager` and `CBPeripheralManager` ONLY when explicitly called.
    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.centralManager == nil, self.peripheralManager == nil else { return }
            let options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
            self.centralManager = CBCentralManager(delegate: self, queue: self.queue, options: options)
            self.peripheralManager = CBPeripheralManager(delegate: self, queue: self.queue, options: options)
        }
    }

    func triggerScanSweep() {
        queue.async { [weak self] in
            guard let self, let central = self.centralManager, central.state == .poweredOn else { return }
            central.scanForPeripherals(withServices: [Self.serviceUUID], options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: false,
            ])
        }
    }

    func stop() {
        queue.sync {
            centralManager?.stopScan()
            for peripheral in discoveredPeripherals.values {
                centralManager?.cancelPeripheralConnection(peripheral)
            }
            discoveredPeripherals.removeAll()
            centralManager?.delegate = nil
            centralManager = nil

            if publishedPSM != 0 {
                peripheralManager?.unpublishL2CAPChannel(publishedPSM)
                publishedPSM = 0
            }
            peripheralManager?.stopAdvertising()
            peripheralManager?.removeAllServices()
            peripheralManager?.delegate = nil
            peripheralManager = nil
            psmCharacteristic = nil

            for channel in activeChannels {
                channel.close()
            }
            activeChannels.removeAll()
            onPublishedPSM(nil)
        }
    }

    // MARK: CBPeripheralManagerDelegate (Responder / Listener over L2CAP CoC)

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else {
            onPublishedPSM(nil)
            return
        }
        // Noise_IKpsk2 provides mandatory end-to-end AEAD encryption inside the L2CAP CoC stream
        // so pairing never depends on OS Bluetooth PIN dialogues.
        peripheral.publishL2CAPChannel(withEncryption: false)
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didPublishL2CAPChannel PSM: CBL2CAPPSM,
        error: (any Error)?
    ) {
        guard error == nil, PSM > 0 else {
            onPublishedPSM(nil)
            return
        }
        publishedPSM = PSM
        let psmValue = UInt16(PSM)
        let bigEndianPSM = Data([UInt8((psmValue >> 8) & 0xFF), UInt8(psmValue & 0xFF)])
        let characteristic = CBMutableCharacteristic(
            type: Self.psmCharacteristicUUID,
            properties: [.read],
            value: bigEndianPSM,
            permissions: [.readable]
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [characteristic]
        psmCharacteristic = characteristic
        peripheral.removeAllServices()
        peripheral.add(service)
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
        ])
        onPublishedPSM(psmValue)
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        didOpen channel: CBL2CAPChannel?,
        error: (any Error)?
    ) {
        guard error == nil,
              let channel,
              let input = channel.inputStream,
              let output = channel.outputStream else {
            return
        }
        let framed = L2CAPStreamFramedChannel(inputStream: input, outputStream: output)
        activeChannels.append(framed)
        onInboundChannel(framed)
    }

    // MARK: CBCentralManagerDelegate & CBPeripheralDelegate (Initiator over L2CAP CoC)

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: [Self.serviceUUID], options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false,
        ])
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard discoveredPeripherals[peripheral.identifier] == nil else { return }
        discoveredPeripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: (any Error)?
    ) {
        discoveredPeripherals.removeValue(forKey: peripheral.identifier)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: (any Error)?
    ) {
        discoveredPeripherals.removeValue(forKey: peripheral.identifier)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard error == nil, let services = peripheral.services else { return }
        for service in services where service.uuid == Self.serviceUUID {
            peripheral.discoverCharacteristics([Self.psmCharacteristicUUID], for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: (any Error)?
    ) {
        guard error == nil, let chars = service.characteristics else { return }
        for char in chars where char.uuid == Self.psmCharacteristicUUID {
            peripheral.readValue(for: char)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard error == nil,
              characteristic.uuid == Self.psmCharacteristicUUID,
              let value = characteristic.value,
              let psm = Self.decodePSM(value) else {
            return
        }
        peripheral.openL2CAPChannel(CBL2CAPPSM(psm))
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: (any Error)?) {
        guard error == nil,
              let channel,
              let input = channel.inputStream,
              let output = channel.outputStream else {
            return
        }
        let framed = L2CAPStreamFramedChannel(inputStream: input, outputStream: output)
        activeChannels.append(framed)
        onOutboundChannel(framed)
    }

    /// Decodes a 2-byte big-endian dynamic L2CAP PSM (`0x0080...0x00FF`), falling back to
    /// little-endian if the peer encoded a dynamic LE PSM in little-endian order.
    static func decodePSM(_ data: Data) -> UInt16? {
        guard data.count == 2 else { return nil }
        let be = (UInt16(data[0]) << 8) | UInt16(data[1])
        let le = UInt16(data[0]) | (UInt16(data[1]) << 8)
        if be >= 0x0001 && be <= 0x00FF {
            return be
        }
        if le >= 0x0080 && le <= 0x00FF {
            return le
        }
        return be > 0 ? be : nil
    }
}
#endif

// MARK: - Wire JSON Payloads (`SSY1` Inner Messages)

private struct WireHelloPayload: Codable, Sendable {
    let peerID: String
    let name: String
    let protocolVersion: Int

    enum CodingKeys: String, CodingKey {
        case peerID = "peer_id"
        case name
        case protocolVersion = "protocol_version"
    }
}

private struct WireSyncOfferPayload: Codable, Sendable {
    let vv: [String: UInt64]
    let stateSHA256: String
    let recentAncestors: [String]
    let attachments: [String]

    enum CodingKeys: String, CodingKey {
        case vv
        case stateSHA256 = "state_sha256"
        case recentAncestors = "recent_ancestors"
        case attachments
    }
}

private struct WireSyncRequestPayload: Codable, Sendable {
    let wantBuffer: Bool
    let wantAttachments: [String]

    enum CodingKeys: String, CodingKey {
        case wantBuffer = "want_buffer"
        case wantAttachments = "want_attachments"
    }
}

private struct WireSyncBufferPayload: Codable, Sendable {
    let vv: [String: UInt64]
    let recentAncestors: [String]
    let text: String

    enum CodingKeys: String, CodingKey {
        case vv
        case recentAncestors = "recent_ancestors"
        case text
    }
}

private struct WireWantAttachPayload: Codable, Sendable {
    let name: String
}

private struct WireAttachDonePayload: Codable, Sendable {
    let name: String
    let sha256: String
    let bytes: Int
}

private struct WireSyncAckPayload: Codable, Sendable {
    let stateSHA256: String
    let vv: [String: UInt64]

    enum CodingKeys: String, CodingKey {
        case stateSHA256 = "state_sha256"
        case vv
    }
}

// MARK: - Active Pairing Coordination Box

@MainActor
private final class ActivePairingContext {
    let session: ScratchPairSession
    let channel: any FramedByteChannel
    let peerName: String
    let endpoints: [String]
    let bleHint: String?
    let isResponder: Bool

    init(
        session: ScratchPairSession,
        channel: any FramedByteChannel,
        peerName: String,
        endpoints: [String],
        bleHint: String?,
        isResponder: Bool
    ) {
        self.session = session
        self.channel = channel
        self.peerName = peerName
        self.endpoints = endpoints
        self.bleHint = bleHint
        self.isResponder = isResponder
    }

    func teardown() {
        session.close()
        channel.close()
    }
}

// MARK: - MainActor Observable Peer Sync Manager

@MainActor
@Observable
public final class ScratchbufPeerSyncManager {
    public private(set) var status: PeerSyncStatus = .offline
    public private(set) var pairedPeers: [PairedPeerRecord] = []
    public private(set) var localPeerID: String = ""
    public private(set) var listeningPort: UInt16?
    public private(set) var blePublishedPSM: UInt16?
    public private(set) var discoveredLANPeerIDs: Set<String> = []
    public private(set) var pendingPairingConfirmation: PendingPairingConfirmation?
    public private(set) var localPairingQR: LocalPairingQRState?
    public private(set) var isPairingInProgress: Bool = false
    public private(set) var pairingErrorMessage: String?
    public var conflictBannerMessage: String?
    public private(set) var lastSyncedAt: Date?

    @ObservationIgnored private let keychain: PeerSyncKeychainVault
    @ObservationIgnored private let storage: PeerSyncLocalStorage
    @ObservationIgnored private var cachedIdentity: SyncKeypair?
    @ObservationIgnored private var localVV: [String: UInt64] = [:]
    @ObservationIgnored private var peerBases: [String: String] = [:]
    @ObservationIgnored private var isLockedOrSuspended: Bool = false
    @ObservationIgnored private var activeSyncPeerIDs: Set<String> = []

    @ObservationIgnored private weak var boundStore: ScratchbufStore?
    @ObservationIgnored private weak var boundPreferences: ScratchbufPreferences?

    @ObservationIgnored private var lanController: LANTransportController?
    #if canImport(CoreBluetooth)
    @ObservationIgnored private var bleController: BLETransportController?
    #endif

    // Ephemeral responder pairing material (strictly in-memory, NEVER persisted).
    private static let maxResponderPairFailures = 3
    @ObservationIgnored private var responderQRPSK: Data?
    @ObservationIgnored private var responderQRExpiresUptime: TimeInterval?
    @ObservationIgnored private var responderPairFailures: Int = 0
    @ObservationIgnored private var activePairingContext: ActivePairingContext?
    @ObservationIgnored private var pairingTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var debouncedPushTask: Task<Void, Never>?
    @ObservationIgnored private var syncSweepTask: Task<Void, Never>?

    public init(
        storageDirectory: URL? = nil,
        useInMemoryKeyVault: Bool = (ScratchbufIPCStore.testOverrideContainerURL != nil)
    ) {
        self.keychain = PeerSyncKeychainVault(useInMemoryVault: useInMemoryKeyVault)
        self.storage = PeerSyncLocalStorage(baseDirectory: storageDirectory)
        self.pairedPeers = storage.loadPeers()
        self.localVV = storage.loadVersionVector()
        self.peerBases = storage.loadPeerBases()
    }

    public var isListening: Bool {
        listeningPort != nil
    }

    public var shortLocalPeerID: String {
        localPeerID.isEmpty ? "—" : String(localPeerID.prefix(8))
    }

    public func effectiveDeviceName(preferences: ScratchbufPreferences) -> String {
        let custom = preferences.peerSyncDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return String(custom.prefix(64))
        }
        #if canImport(UIKit)
        let modelName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelName.isEmpty {
            return String(modelName.prefix(64))
        }
        #endif
        return "iPhone"
    }

    public func transportFlags(for peer: PairedPeerRecord, preferences: ScratchbufPreferences) -> PeerTransportFlags {
        var flags: PeerTransportFlags = []
        if discoveredLANPeerIDs.contains(peer.peerID) {
            flags.insert(.lan)
        }
        if !peer.endpoints.isEmpty {
            flags.insert(.direct)
        }
        if preferences.peerSyncBluetoothEnabled && (peer.bleHint != nil || blePublishedPSM != nil) {
            flags.insert(.bluetooth)
        }
        return flags
    }

    // MARK: - Lifecycle: Resume & Mandatory Biometric Lock / Background Teardown

    public func resumeIfEnabled(
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        isPrivacyLocked: Bool = false
    ) {
        boundStore = store
        boundPreferences = preferences

        guard !isPrivacyLocked, preferences.peerSyncEnabled else {
            suspendForLock()
            return
        }

        let wasSuspended = isLockedOrSuspended || lanController == nil
        isLockedOrSuspended = false
        pairedPeers = storage.loadPeers()
        localVV = storage.loadVersionVector()
        peerBases = storage.loadPeerBases()

        guard let identity = loadOrCreateIdentity() else {
            status = .error("Could not load device sync identity from Keychain.")
            return
        }
        localPeerID = identity.peerID

        if !store.bufferText.isEmpty {
            let pinned = Set(peerBases.values)
            _ = storage.storeBaseBlob(store.bufferText, pinnedHashes: pinned)
        }

        if wasSuspended {
            startLANTransport(identity: identity, preferences: preferences)
        } else {
            lanController?.updatePairedPeerIDs(Set(pairedPeers.map(\.peerID)))
        }
        updateBluetoothTransport(preferences: preferences)

        if status == .offline {
            status = .listening
        }

        if wasSuspended {
            scheduleSyncSweep()
        }
    }

    /// Immediately cancels all listeners, browsers, active TCP connections, BLE radios/L2CAP streams,
    /// active pairing sessions, and scrubs all in-memory secret keys.
    public func suspendForLock() {
        isLockedOrSuspended = true
        debouncedPushTask?.cancel()
        debouncedPushTask = nil
        syncSweepTask?.cancel()
        syncSweepTask = nil
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil

        cancelActivePairingInternal()
        stopShowingMyQR()

        lanController?.stop()
        lanController = nil
        listeningPort = nil
        discoveredLANPeerIDs.removeAll()

        #if canImport(CoreBluetooth)
        bleController?.stop()
        bleController = nil
        blePublishedPSM = nil
        #endif

        activeSyncPeerIDs.removeAll()

        if var id = cachedIdentity {
            id.zeroizePrivateKey()
            cachedIdentity = nil
        }

        status = .offline
    }

    public func updateTransports(store: ScratchbufStore, preferences: ScratchbufPreferences, isPrivacyLocked: Bool) {
        if isPrivacyLocked || !preferences.peerSyncEnabled {
            suspendForLock()
        } else {
            lanController?.stop()
            lanController = nil
            listeningPort = nil
            resumeIfEnabled(store: store, preferences: preferences, isPrivacyLocked: false)
        }
    }

    // MARK: - Local Buffer Edit Hook (400ms Debounced Push)

    public func handleLocalBufferEdit(
        newText: String,
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        isPrivacyLocked: Bool = false
    ) {
        guard !isPrivacyLocked, !isLockedOrSuspended, preferences.peerSyncEnabled else { return }
        boundStore = store
        boundPreferences = preferences

        guard let identity = loadOrCreateIdentity() else { return }
        localPeerID = identity.peerID
        let next = (localVV[identity.peerID] ?? 0) &+ 1
        localVV[identity.peerID] = max(1, next)
        storage.saveVersionVector(localVV)
        _ = storage.storeBaseBlob(newText, pinnedHashes: Set(peerBases.values))

        guard !pairedPeers.isEmpty else { return }
        debouncedPushTask?.cancel()
        debouncedPushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.isLockedOrSuspended else { return }
            await self.syncAllPeersNow()
        }
    }

    // MARK: - Manual Sync Now & Peer Management

    public func syncNow() {
        guard !isLockedOrSuspended, boundPreferences?.peerSyncEnabled == true else { return }
        #if canImport(CoreBluetooth)
        if boundPreferences?.peerSyncBluetoothEnabled == true {
            bleController?.triggerScanSweep()
        }
        #endif
        scheduleSyncSweep()
    }

    public func addEndpoint(_ rawEndpoint: String, forPeerID peerID: String) -> Bool {
        let trimmed = rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LANTransportController.parseHostPort(trimmed) != nil,
              let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) else {
            return false
        }
        if !pairedPeers[idx].endpoints.contains(trimmed) {
            pairedPeers[idx].endpoints.append(trimmed)
            storage.savePeers(pairedPeers)
        }
        return true
    }

    public func removeEndpoint(_ endpoint: String, forPeerID peerID: String) {
        guard let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) else { return }
        pairedPeers[idx].endpoints.removeAll { $0 == endpoint }
        storage.savePeers(pairedPeers)
    }

    public func unpairPeer(peerID: String) {
        keychain.deleteSessionPSK(peerID: peerID)
        pairedPeers.removeAll { $0.peerID == peerID }
        peerBases.removeValue(forKey: peerID)
        storage.savePeers(pairedPeers)
        storage.savePeerBases(peerBases)
        lanController?.updatePairedPeerIDs(Set(pairedPeers.map(\.peerID)))
    }

    public func dismissConflictBanner() {
        conflictBannerMessage = nil
        if case .conflict = status {
            status = isListening ? .listening : .offline
        }
    }

    // MARK: - Show My QR Code (iOS as Pairing Responder)

    public func startShowingMyQR(preferences: ScratchbufPreferences) {
        guard !isLockedOrSuspended, preferences.peerSyncEnabled else { return }
        pairingErrorMessage = nil
        guard let identity = loadOrCreateIdentity() else {
            pairingErrorMessage = "Could not load local sync identity."
            return
        }
        localPeerID = identity.peerID

        if lanController == nil {
            startLANTransport(identity: identity, preferences: preferences)
        }

        do {
            var ephemeralPSK = try ScratchbufSyncBridge.randomBytes32()
            let port = listeningPort ?? 0
            let endpoints = port > 0 ? LANTransportController.localPrivateEndpoints(port: port) : []
            let bleHint: String? = blePublishedPSM.map { "psm=\($0)" }
            let expiresDate = Date().addingTimeInterval(120)
            let expiresUnix = UInt64(max(1, expiresDate.timeIntervalSince1970))
            let uri = try ScratchbufSyncBridge.buildPairingURI(
                publicKey: identity.publicKey,
                qrPSK: ephemeralPSK,
                deviceName: effectiveDeviceName(preferences: preferences),
                endpoints: endpoints,
                bleHint: bleHint,
                expiresUnix: expiresUnix
            )
            let matrix = try ScratchbufSyncBridge.qrMatrix(for: uri)

            if var oldPSK = responderQRPSK {
                ScratchbufSyncBridge.zeroize(&oldPSK)
            }
            responderQRPSK = ephemeralPSK
            ScratchbufSyncBridge.zeroize(&ephemeralPSK)
            responderQRExpiresUptime = ProcessInfo.processInfo.systemUptime + 120.0
            responderPairFailures = 0
            localPairingQR = LocalPairingQRState(
                uri: uri,
                matrix: matrix,
                expiresAt: expiresDate,
                endpoints: endpoints
            )

            pairingTimeoutTask?.cancel()
            pairingTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self else { return }
                self.stopShowingMyQR()
            }
        } catch {
            pairingErrorMessage = error.localizedDescription
        }
    }

    public func stopShowingMyQR() {
        if var psk = responderQRPSK {
            ScratchbufSyncBridge.zeroize(&psk)
            responderQRPSK = nil
        }
        responderQRExpiresUptime = nil
        responderPairFailures = 0
        localPairingQR = nil
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil
    }

    // MARK: - Scan / Paste Pairing URI (iOS as Pairing Initiator)

    public func startPairingWithURI(_ rawURI: String, preferences: ScratchbufPreferences) {
        guard !isLockedOrSuspended else { return }
        pairingErrorMessage = nil
        cancelActivePairingInternal()

        var parsed: PairingURIInfo
        do {
            parsed = try ScratchbufSyncBridge.parsePairingURI(rawURI)
        } catch {
            pairingErrorMessage = error.localizedDescription
            return
        }

        let nowUnix = UInt64(max(0, Date().timeIntervalSince1970))
        if parsed.expiresUnix < nowUnix {
            parsed.zeroizeSecrets()
            pairingErrorMessage = ScratchSyncError.handshakeExpired.localizedDescription
            return
        }

        guard let identity = loadOrCreateIdentity() else {
            parsed.zeroizeSecrets()
            pairingErrorMessage = "Could not load device sync identity."
            return
        }

        if parsed.peerID == identity.peerID {
            parsed.zeroizeSecrets()
            pairingErrorMessage = "Cannot pair a device with itself."
            return
        }

        isPairingInProgress = true
        let parsedSnapshot = parsed
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInitiatorPairingHandshake(parsed: parsedSnapshot, identity: identity)
        }
    }

    public func confirmActivePairing() {
        guard let context = activePairingContext,
              let pending = pendingPairingConfirmation else {
            return
        }
        isPairingInProgress = true
        pairingErrorMessage = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isPairingInProgress = false
            }
            do {
                let confirmCipher = try context.session.encryptFrame(msgType: .pairConfirm)
                try await context.channel.writeOuterFrame(confirmCipher, isHandshake: false)
                let peerConfirmCipher = try await context.channel.readOuterFrame(isHandshake: false)
                let decoded = try context.session.decryptFrame(peerConfirmCipher)
                guard decoded.msgType == .pairConfirm else {
                    throw ScratchSyncError.wireFormat
                }

                var creds = try context.session.finalizeCredentials()
                defer { creds.zeroizeSecrets() }

                guard self.keychain.saveSessionPSK(creds.sessionPSK, peerID: creds.peerID) else {
                    throw ScratchSyncError.cryptoFailure
                }

                let nowUnix = UInt64(max(0, Date().timeIntervalSince1970))
                let pubBase64 = creds.remotePublicKey.base64EncodedString()
                if let existingIdx = self.pairedPeers.firstIndex(where: { $0.peerID == creds.peerID }) {
                    self.pairedPeers[existingIdx].name = pending.peerName
                    self.pairedPeers[existingIdx].lastSeenUnix = nowUnix
                    for ep in pending.endpoints where !self.pairedPeers[existingIdx].endpoints.contains(ep) {
                        self.pairedPeers[existingIdx].endpoints.append(ep)
                    }
                    if let ble = pending.bleHint {
                        self.pairedPeers[existingIdx].bleHint = ble
                    }
                } else {
                    let record = PairedPeerRecord(
                        peerID: creds.peerID,
                        name: pending.peerName,
                        publicKeyBase64: pubBase64,
                        endpoints: pending.endpoints,
                        bleHint: pending.bleHint,
                        lastSeenUnix: nowUnix,
                        createdUnix: nowUnix
                    )
                    self.pairedPeers.append(record)
                }
                self.storage.savePeers(self.pairedPeers)
                self.lanController?.updatePairedPeerIDs(Set(self.pairedPeers.map(\.peerID)))

                context.teardown()
                self.activePairingContext = nil
                self.pendingPairingConfirmation = nil
                self.stopShowingMyQR()
                self.boundStore?.showToast("Paired with \(pending.peerName)")
                self.scheduleSyncSweep()
            } catch {
                self.cancelActivePairingInternal()
                if context.isResponder {
                    self.recordResponderPairingFailure()
                }
                if self.pairingErrorMessage == nil {
                    self.pairingErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func cancelActivePairing() {
        cancelActivePairingInternal()
        pairingErrorMessage = nil
    }

    private func cancelActivePairingInternal() {
        activePairingContext?.teardown()
        activePairingContext = nil
        pendingPairingConfirmation = nil
        isPairingInProgress = false
    }

    private func runInitiatorPairingHandshake(parsed: PairingURIInfo, identity: SyncKeypair) async {
        var mutableParsed = parsed
        defer {
            mutableParsed.zeroizeSecrets()
        }

        do {
            let channel = try await openPairingChannel(for: mutableParsed)
            let pairSession = try ScratchPairSession(
                initiatorLocalPrivateKey: identity.privateKey,
                localPublicKey: identity.publicKey,
                expectedRemotePublicKey: mutableParsed.publicKey,
                qrPSK: mutableParsed.qrPSK
            )
            // Zeroize qrPSK immediately now that `ScratchPairSession` has absorbed it.
            mutableParsed.zeroizeSecrets()

            // XXpsk3 3-message handshake
            let msg1 = try pairSession.writeHandshake()
            try await channel.writeOuterFrame(msg1, isHandshake: true)

            let msg2 = try await channel.readOuterFrame(isHandshake: true)
            try pairSession.readHandshake(msg2)

            let msg3 = try pairSession.writeHandshake()
            try await channel.writeOuterFrame(msg3, isHandshake: true)

            guard pairSession.isHandshakeDone else {
                channel.close()
                pairSession.close()
                throw ScratchSyncError.cryptoFailure
            }

            // Exchange encrypted PairNonce frames before computing SAS
            let nonceCipher = try pairSession.encryptFrame(msgType: .pairNonce)
            try await channel.writeOuterFrame(nonceCipher, isHandshake: false)

            let remoteNonceCipher = try await channel.readOuterFrame(isHandshake: false)
            let remoteNonceFrame = try pairSession.decryptFrame(remoteNonceCipher)
            guard remoteNonceFrame.msgType == .pairNonce else {
                channel.close()
                pairSession.close()
                throw ScratchSyncError.wireFormat
            }

            let sasWords = try pairSession.sasWords()
            guard sasWords.count == 6 else {
                channel.close()
                pairSession.close()
                throw ScratchSyncError.cryptoFailure
            }

            activePairingContext = ActivePairingContext(
                session: pairSession,
                channel: channel,
                peerName: mutableParsed.deviceName,
                endpoints: mutableParsed.endpoints,
                bleHint: mutableParsed.bleHint,
                isResponder: false
            )
            pendingPairingConfirmation = PendingPairingConfirmation(
                peerID: mutableParsed.peerID,
                peerName: mutableParsed.deviceName,
                sasWords: sasWords,
                endpoints: mutableParsed.endpoints,
                bleHint: mutableParsed.bleHint,
                isResponder: false
            )
            isPairingInProgress = false
        } catch {
            isPairingInProgress = false
            pairingErrorMessage = error.localizedDescription
        }
    }

    private func openPairingChannel(for parsed: PairingURIInfo) async throws -> TCPFramedChannel {
        if let lan = lanController, discoveredLANPeerIDs.contains(parsed.peerID) {
            if let lanChannel = try? await lan.dialDiscoveredPeer(peerID: parsed.peerID) {
                return lanChannel
            }
        }
        let lan = lanController ?? LANTransportController(
            onListeningPort: { _ in },
            onInboundConnection: { _ in },
            onDiscoveredPeersUpdated: { _ in }
        )
        var lastError: Error = TransportChannelError.connectionFailed(
            "Could not reach \(parsed.deviceName). Ensure both devices are on the same network or reachable by endpoint."
        )
        for endpoint in parsed.endpoints {
            do {
                return try await lan.dialDirectEndpoint(endpoint)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: - Internal Transport Lifecycle

    private func loadOrCreateIdentity() -> SyncKeypair? {
        if let cachedIdentity {
            return cachedIdentity
        }
        if let existing = keychain.loadIdentity() {
            cachedIdentity = existing
            return existing
        }
        guard let fresh = try? ScratchbufSyncBridge.generateKeypair(),
              keychain.saveIdentity(fresh) else {
            return nil
        }
        cachedIdentity = fresh
        return fresh
    }

    private func startLANTransport(identity: SyncKeypair, preferences: ScratchbufPreferences) {
        lanController?.stop()
        let controller = LANTransportController(
            onListeningPort: { [weak self] port in
                Task { @MainActor [weak self] in
                    guard let self, !self.isLockedOrSuspended else { return }
                    self.listeningPort = port
                    if port != nil, case .offline = self.status {
                        self.status = .listening
                    }
                    if port != nil,
                       let qr = self.localPairingQR,
                       qr.endpoints.isEmpty,
                       let prefs = self.boundPreferences {
                        self.startShowingMyQR(preferences: prefs)
                    }
                }
            },
            onInboundConnection: { [weak self] channel in
                Task { @MainActor [weak self] in
                    guard let self else {
                        channel.close()
                        return
                    }
                    await self.handleInboundChannel(channel)
                }
            },
            onDiscoveredPeersUpdated: { [weak self] discoveredPeers in
                Task { @MainActor [weak self] in
                    guard let self, !self.isLockedOrSuspended else { return }
                    let previous = self.discoveredLANPeerIDs
                    self.discoveredLANPeerIDs = discoveredPeers
                    let newlyDiscovered = discoveredPeers.subtracting(previous)
                    if !newlyDiscovered.isEmpty,
                       self.pairedPeers.contains(where: { newlyDiscovered.contains($0.peerID) }) {
                        self.scheduleSyncSweep()
                    }
                }
            }
        )
        lanController = controller
        controller.start(
            localPeerID: identity.peerID,
            deviceName: effectiveDeviceName(preferences: preferences),
            enableBonjourDiscovery: preferences.peerSyncMdnsEnabled,
            pairedPeerIDs: Set(pairedPeers.map(\.peerID))
        )
    }

    private func updateBluetoothTransport(preferences: ScratchbufPreferences) {
        #if canImport(CoreBluetooth)
        if preferences.peerSyncEnabled && preferences.peerSyncBluetoothEnabled && !isLockedOrSuspended {
            guard bleController == nil else { return }
            let controller = BLETransportController(
                onPublishedPSM: { [weak self] psm in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isLockedOrSuspended else { return }
                        self.blePublishedPSM = psm
                    }
                },
                onInboundChannel: { [weak self] channel in
                    Task { @MainActor [weak self] in
                        guard let self else {
                            channel.close()
                            return
                        }
                        await self.handleInboundChannel(channel)
                    }
                },
                onOutboundChannel: { [weak self] channel in
                    Task { @MainActor [weak self] in
                        guard let self else {
                            channel.close()
                            return
                        }
                        await self.handleOutboundBLEChannel(channel)
                    }
                }
            )
            bleController = controller
            controller.start()
        } else {
            bleController?.stop()
            bleController = nil
            blePublishedPSM = nil
        }
        #else
        _ = preferences
        #endif
    }

    // MARK: - Inbound Connection Dispatcher (32B XXpsk3 Pairing vs 96B IKpsk2 Sync)

    private func handleInboundChannel(_ channel: any FramedByteChannel) async {
        guard !isLockedOrSuspended,
              boundPreferences?.peerSyncEnabled == true,
              let identity = loadOrCreateIdentity() else {
            channel.close()
            return
        }

        do {
            let firstFrame = try await channel.readOuterFrame(isHandshake: true)
            if firstFrame.count == 32 {
                await handleInboundPairing(msg1: firstFrame, channel: channel, identity: identity)
            } else if firstFrame.count == 96 {
                await handleInboundSync(msg1: firstFrame, channel: channel, identity: identity)
            } else {
                channel.close()
            }
        } catch {
            channel.close()
        }
    }

    private func recordResponderPairingFailure() {
        responderPairFailures += 1
        if responderPairFailures >= Self.maxResponderPairFailures {
            stopShowingMyQR()
            pairingErrorMessage = ScratchSyncError.tooManyAttempts.localizedDescription
        }
    }

    private func handleInboundPairing(
        msg1: Data,
        channel: any FramedByteChannel,
        identity: SyncKeypair
    ) async {
        guard let qrPSK = responderQRPSK,
              let expiresUptime = responderQRExpiresUptime,
              activePairingContext == nil else {
            channel.close()
            return
        }
        guard ProcessInfo.processInfo.systemUptime <= expiresUptime else {
            stopShowingMyQR()
            channel.close()
            return
        }

        var createdSession: ScratchPairSession?
        do {
            let pairSession = try ScratchPairSession(
                responderLocalPrivateKey: identity.privateKey,
                localPublicKey: identity.publicKey,
                qrPSK: qrPSK
            )
            createdSession = pairSession
            try pairSession.readHandshake(msg1)
            let msg2 = try pairSession.writeHandshake()
            try await channel.writeOuterFrame(msg2, isHandshake: true)

            let msg3 = try await channel.readOuterFrame(isHandshake: true)
            try pairSession.readHandshake(msg3)
            guard pairSession.isHandshakeDone else {
                throw ScratchSyncError.cryptoFailure
            }

            let remoteNonceCipher = try await channel.readOuterFrame(isHandshake: false)
            let remoteNonceFrame = try pairSession.decryptFrame(remoteNonceCipher)
            guard remoteNonceFrame.msgType == .pairNonce else {
                throw ScratchSyncError.wireFormat
            }

            let localNonceCipher = try pairSession.encryptFrame(msgType: .pairNonce)
            try await channel.writeOuterFrame(localNonceCipher, isHandshake: false)

            let sasWords = try pairSession.sasWords()
            guard sasWords.count == 6 else {
                throw ScratchSyncError.cryptoFailure
            }

            channel.markAuthenticated()
            activePairingContext = ActivePairingContext(
                session: pairSession,
                channel: channel,
                peerName: "New Paired Device",
                endpoints: [],
                bleHint: nil,
                isResponder: true
            )
            pendingPairingConfirmation = PendingPairingConfirmation(
                peerID: "pending",
                peerName: "New Paired Device",
                sasWords: sasWords,
                endpoints: [],
                bleHint: nil,
                isResponder: true
            )
        } catch {
            createdSession?.close()
            channel.close()
            recordResponderPairingFailure()
        }
    }

    // MARK: - Sync Sweep & Outbound Dialing

    private func scheduleSyncSweep() {
        guard !isLockedOrSuspended, boundPreferences?.peerSyncEnabled == true else { return }
        syncSweepTask?.cancel()
        syncSweepTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.syncAllPeersNow()
        }
    }

    private func syncAllPeersNow() async {
        guard !isLockedOrSuspended,
              boundPreferences?.peerSyncEnabled == true,
              let identity = loadOrCreateIdentity() else {
            return
        }
        let peersSnapshot = pairedPeers
        guard !peersSnapshot.isEmpty else {
            status = isListening ? .listening : .offline
            return
        }

        status = .syncing
        var anySucceeded = false
        var lastErrorMsg: String?

        for peer in peersSnapshot {
            guard !isLockedOrSuspended else { return }
            guard !activeSyncPeerIDs.contains(peer.peerID) else { continue }
            guard let remotePK = peer.publicKeyData,
                  var sessionPSK = keychain.loadSessionPSK(peerID: peer.peerID) else {
                continue
            }
            defer { ScratchbufSyncBridge.zeroize(&sessionPSK) }

            activeSyncPeerIDs.insert(peer.peerID)
            defer { activeSyncPeerIDs.remove(peer.peerID) }

            do {
                let channel = try await dialPeerForSync(peer: peer)
                defer { channel.close() }
                try await runInitiatorSyncSession(
                    peer: peer,
                    remotePK: remotePK,
                    sessionPSK: sessionPSK,
                    identity: identity,
                    channel: channel
                )
                anySucceeded = true
            } catch {
                lastErrorMsg = error.localizedDescription
            }
        }

        guard !isLockedOrSuspended else { return }
        if case .conflict = status {
            return
        }
        if anySucceeded {
            let now = Date()
            lastSyncedAt = now
            status = .synced(now)
        } else if let lastErrorMsg, !discoveredLANPeerIDs.isEmpty {
            status = .error(lastErrorMsg)
        } else {
            status = isListening ? .listening : .offline
        }
    }

    private func dialPeerForSync(peer: PairedPeerRecord) async throws -> TCPFramedChannel {
        if let lan = lanController, discoveredLANPeerIDs.contains(peer.peerID) {
            if let channel = try? await lan.dialDiscoveredPeer(peerID: peer.peerID) {
                return channel
            }
        }
        let lan = lanController ?? LANTransportController(
            onListeningPort: { _ in },
            onInboundConnection: { _ in },
            onDiscoveredPeersUpdated: { _ in }
        )
        var lastError: Error = TransportChannelError.connectionFailed("Peer \(peer.name) is unreachable.")
        for endpoint in peer.endpoints {
            do {
                return try await lan.dialDirectEndpoint(endpoint)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    #if canImport(CoreBluetooth)
    private func handleOutboundBLEChannel(_ channel: L2CAPStreamFramedChannel) async {
        defer { channel.close() }
        guard !isLockedOrSuspended,
              boundPreferences?.peerSyncEnabled == true,
              boundPreferences?.peerSyncBluetoothEnabled == true,
              let identity = loadOrCreateIdentity() else {
            return
        }
        // Try our paired peers over the opened L2CAP channel (most recently seen first).
        let candidates = pairedPeers.sorted { $0.lastSeenUnix > $1.lastSeenUnix }
        guard let peer = candidates.first,
              let remotePK = peer.publicKeyData,
              var sessionPSK = keychain.loadSessionPSK(peerID: peer.peerID) else {
            return
        }
        defer { ScratchbufSyncBridge.zeroize(&sessionPSK) }
        try? await runInitiatorSyncSession(
            peer: peer,
            remotePK: remotePK,
            sessionPSK: sessionPSK,
            identity: identity,
            channel: channel
        )
    }
    #endif

    // MARK: - IKpsk2 Sync Protocol State Machine (Initiator & Responder)

    private func runInitiatorSyncSession(
        peer: PairedPeerRecord,
        remotePK: Data,
        sessionPSK: Data,
        identity: SyncKeypair,
        channel: any FramedByteChannel
    ) async throws {
        let session = try ScratchSyncSession(
            initiatorLocalPrivateKey: identity.privateKey,
            localPublicKey: identity.publicKey,
            remotePublicKey: remotePK,
            sessionPSK: sessionPSK
        )
        defer { session.close() }

        // 1. IKpsk2 2-message handshake (zero 0-RTT payload)
        let msg1 = try session.initiatorWriteMsg1()
        try await channel.writeOuterFrame(msg1, isHandshake: true)

        let msg2 = try await channel.readOuterFrame(isHandshake: true)
        try session.initiatorReadMsg2(msg2)

        // 2. Mandatory HELLO (seq 0)
        let hello = WireHelloPayload(
            peerID: identity.peerID,
            name: boundPreferences.map { effectiveDeviceName(preferences: $0) } ?? "iPhone",
            protocolVersion: 1
        )
        try await sendSyncJSON(session: session, channel: channel, msgType: .hello, value: hello)

        let remoteHelloFrame = try await receiveSyncFrame(session: session, channel: channel)
        guard remoteHelloFrame.msgType == .hello,
              let remoteHello = try? JSONDecoder().decode(WireHelloPayload.self, from: remoteHelloFrame.payload),
              remoteHello.peerID == peer.peerID else {
            throw ScratchSyncError.cryptoFailure
        }

        // 3. Exchange SYNC_OFFER
        let localOffer = makeLocalSyncOffer()
        try await sendSyncJSON(session: session, channel: channel, msgType: .syncOffer, value: localOffer)
        let remoteOfferFrame = try await receiveSyncFrame(session: session, channel: channel)
        guard remoteOfferFrame.msgType == .syncOffer,
              let remoteOffer = try? JSONDecoder().decode(WireSyncOfferPayload.self, from: remoteOfferFrame.payload) else {
            throw ScratchSyncError.wireFormat
        }

        let needBuffer = (remoteOffer.stateSHA256 != localOffer.stateSHA256)
        let missingAttachments = missingAttachmentsFromOffer(remoteOffer.attachments)

        // 4. Send SYNC_REQUEST & Receive Peer's SYNC_REQUEST
        let myReq = WireSyncRequestPayload(wantBuffer: needBuffer, wantAttachments: missingAttachments)
        try await sendSyncJSON(session: session, channel: channel, msgType: .syncRequest, value: myReq)
        let peerReqFrame = try await receiveSyncFrame(session: session, channel: channel)
        guard peerReqFrame.msgType == .syncRequest,
              let peerReq = try? JSONDecoder().decode(WireSyncRequestPayload.self, from: peerReqFrame.payload) else {
            throw ScratchSyncError.wireFormat
        }

        // 5. Exchange SYNC_BUFFER if requested
        if peerReq.wantBuffer {
            try await sendLocalBuffer(session: session, channel: channel)
        }
        if myReq.wantBuffer {
            let remoteBuf = try await receiveRemoteBuffer(session: session, channel: channel)
            applyRemoteBuffer(remotePeerID: peer.peerID, remoteBuffer: remoteBuf)
        }

        // 6. Pull-only attachment transfers (strictly validated + SHA-256 verified)
        try await exchangeRequestedAttachments(
            session: session,
            channel: channel,
            sendList: peerReq.wantAttachments,
            receiveList: myReq.wantAttachments
        )

        // 7. SYNC_ACK + BYE
        let ack = WireSyncAckPayload(
            stateSHA256: currentLocalBufferSHA256(),
            vv: localVV
        )
        try await sendSyncJSON(session: session, channel: channel, msgType: .syncAck, value: ack)
        let remoteAckFrame = try await receiveSyncFrame(session: session, channel: channel)
        guard remoteAckFrame.msgType == .syncAck else {
            throw ScratchSyncError.wireFormat
        }
        try await sendSyncFrame(session: session, channel: channel, msgType: .bye, payload: Data())

        markPeerSynced(peerID: peer.peerID, remoteName: remoteHello.name)
    }

    private func handleInboundSync(
        msg1: Data,
        channel: any FramedByteChannel,
        identity: SyncKeypair
    ) async {
        defer { channel.close() }
        do {
            let session = try ScratchSyncSession(
                responderLocalPrivateKey: identity.privateKey,
                localPublicKey: identity.publicKey
            )
            defer { session.close() }

            let remotePK = try session.responderReadMsg1ExtractPeerPK(msg1)
            let remotePeerID = try ScratchbufSyncBridge.peerID(for: remotePK)

            // Simultaneous-dial tie-breaker: if we already have an active outbound dial to this peer
            // and `shouldKeepOutbound(local, remote)` is true, drop the duplicate inbound channel.
            if activeSyncPeerIDs.contains(remotePeerID),
               ScratchbufSyncBridge.shouldKeepOutbound(localID: identity.peerID, remoteID: remotePeerID) {
                return
            }

            guard let peer = pairedPeers.first(where: { $0.peerID == remotePeerID }),
                  var peerPSK = keychain.loadSessionPSK(peerID: remotePeerID) else {
                // Uniform silent close on unknown/revoked peer.
                return
            }
            defer { ScratchbufSyncBridge.zeroize(&peerPSK) }

            let msg2 = try session.responderAccept(peerPSK: peerPSK)
            try await channel.writeOuterFrame(msg2, isHandshake: true)

            // Mandatory Hello Gate: NEVER emit any state before authenticating initiator's HELLO!
            let helloFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard helloFrame.msgType == .hello,
                  let remoteHello = try? JSONDecoder().decode(WireHelloPayload.self, from: helloFrame.payload),
                  remoteHello.peerID == remotePeerID else {
                return
            }
            channel.markAuthenticated()

            let myHello = WireHelloPayload(
                peerID: identity.peerID,
                name: boundPreferences.map { effectiveDeviceName(preferences: $0) } ?? "iPhone",
                protocolVersion: 1
            )
            try await sendSyncJSON(session: session, channel: channel, msgType: .hello, value: myHello)

            // Exchange SYNC_OFFER
            let remoteOfferFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard remoteOfferFrame.msgType == .syncOffer,
                  let remoteOffer = try? JSONDecoder().decode(WireSyncOfferPayload.self, from: remoteOfferFrame.payload) else {
                return
            }
            let localOffer = makeLocalSyncOffer()
            try await sendSyncJSON(session: session, channel: channel, msgType: .syncOffer, value: localOffer)

            let needBuffer = (remoteOffer.stateSHA256 != localOffer.stateSHA256)
            let missingAttachments = missingAttachmentsFromOffer(remoteOffer.attachments)

            // Receive peer's SYNC_REQUEST & send ours
            let peerReqFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard peerReqFrame.msgType == .syncRequest,
                  let peerReq = try? JSONDecoder().decode(WireSyncRequestPayload.self, from: peerReqFrame.payload) else {
                return
            }
            let myReq = WireSyncRequestPayload(wantBuffer: needBuffer, wantAttachments: missingAttachments)
            try await sendSyncJSON(session: session, channel: channel, msgType: .syncRequest, value: myReq)

            // Symmetric buffer exchange (matches initiator order: peer receives our buffer first if peer wanted it)
            if myReq.wantBuffer {
                let remoteBuf = try await receiveRemoteBuffer(session: session, channel: channel)
                applyRemoteBuffer(remotePeerID: peer.peerID, remoteBuffer: remoteBuf)
            }
            if peerReq.wantBuffer {
                try await sendLocalBuffer(session: session, channel: channel)
            }

            // Symmetric pull-only attachment exchange
            try await exchangeRequestedAttachments(
                session: session,
                channel: channel,
                sendList: peerReq.wantAttachments,
                receiveList: myReq.wantAttachments,
                receiveFirst: true
            )

            let remoteAckFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard remoteAckFrame.msgType == .syncAck else { return }
            let ack = WireSyncAckPayload(
                stateSHA256: currentLocalBufferSHA256(),
                vv: localVV
            )
            try await sendSyncJSON(session: session, channel: channel, msgType: .syncAck, value: ack)

            _ = try? await receiveSyncFrame(session: session, channel: channel) // optional BYE
            markPeerSynced(peerID: peer.peerID, remoteName: remoteHello.name)
            let now = Date()
            lastSyncedAt = now
            if case .conflict = status {
                // Keep conflict banner visible.
            } else {
                status = .synced(now)
            }
        } catch {
            // Silent teardown on malformed/unauthenticated peer frames.
        }
    }

    // MARK: - SSY1 Framing Helpers with Automatic Synchronized REKEY

    private func sendSyncFrame(
        session: ScratchSyncSession,
        channel: any FramedByteChannel,
        msgType: SyncMsgType,
        flags: UInt16 = 0,
        payload: Data
    ) async throws {
        if session.needsRekey && msgType != .rekey && msgType != .bye {
            let rekeyCipher = try session.encryptFrame(msgType: .rekey, flags: 0, payload: Data())
            try await channel.writeOuterFrame(rekeyCipher, isHandshake: false)
            try session.rekeyOutgoing()
        }
        let cipher = try session.encryptFrame(msgType: msgType, flags: flags, payload: payload)
        try await channel.writeOuterFrame(cipher, isHandshake: false)
    }

    private func sendSyncJSON<T: Encodable>(
        session: ScratchSyncSession,
        channel: any FramedByteChannel,
        msgType: SyncMsgType,
        value: T
    ) async throws {
        let encoded = try ScratchbufCodec.makeSortedEncoder().encode(value)
        try await sendSyncFrame(session: session, channel: channel, msgType: msgType, payload: encoded)
    }

    private func receiveSyncFrame(
        session: ScratchSyncSession,
        channel: any FramedByteChannel
    ) async throws -> DecryptedSyncFrame {
        var rekeySteps = 0
        while rekeySteps < 16 {
            rekeySteps += 1
            let cipher = try await channel.readOuterFrame(isHandshake: false)
            let frame = try session.decryptFrame(cipher)
            if frame.msgType == .rekey {
                try session.rekeyIncoming()
                continue
            }
            return frame
        }
        throw ScratchSyncError.limitExceeded
    }

    private func sendLocalBuffer(
        session: ScratchSyncSession,
        channel: any FramedByteChannel
    ) async throws {
        let payload = WireSyncBufferPayload(
            vv: localVV,
            recentAncestors: storage.recentAncestors(),
            text: boundStore?.bufferText ?? ""
        )
        let encoded = try ScratchbufCodec.makeSortedEncoder().encode(payload)
        let chunkSize = 49_152
        var offset = 0
        var chunks = 0
        while offset < encoded.count || chunks == 0 {
            chunks += 1
            guard chunks <= 64 else { throw ScratchSyncError.limitExceeded }
            let end = min(encoded.count, offset + chunkSize)
            let slice = encoded.subdata(in: offset..<end)
            let isFinal = (end >= encoded.count)
            let flags: UInt16 = isFinal ? 0x0002 : 0x0001
            try await sendSyncFrame(session: session, channel: channel, msgType: .syncBuffer, flags: flags, payload: slice)
            offset = end
            if isFinal { break }
        }
    }

    private func receiveRemoteBuffer(
        session: ScratchSyncSession,
        channel: any FramedByteChannel
    ) async throws -> WireSyncBufferPayload {
        var assembled = Data()
        var chunks = 0
        while chunks < 64 {
            chunks += 1
            let frame = try await receiveSyncFrame(session: session, channel: channel)
            guard frame.msgType == .syncBuffer else {
                throw ScratchSyncError.wireFormat
            }
            if assembled.count + frame.payload.count > ScratchSyncConstants.maxBufferBytes + 65_536 {
                throw ScratchSyncError.limitExceeded
            }
            assembled.append(frame.payload)
            if (frame.flags & 0x0002) != 0 || frame.flags == 0 {
                break
            }
        }
        return try JSONDecoder().decode(WireSyncBufferPayload.self, from: assembled)
    }

    // MARK: - Pull-Only Content-Addressed Attachment Exchange

    private func exchangeRequestedAttachments(
        session: ScratchSyncSession,
        channel: any FramedByteChannel,
        sendList: [String],
        receiveList: [String],
        receiveFirst: Bool = false
    ) async throws {
        let safeSend = Array(sendList.filter { ScratchbufSyncBridge.validateAttachmentName($0) }.prefix(ScratchSyncConstants.maxAttachmentsPerSession))
        let safeReceive = Array(receiveList.filter { ScratchbufSyncBridge.validateAttachmentName($0) }.prefix(ScratchSyncConstants.maxAttachmentsPerSession))

        if receiveFirst {
            try await receiveAttachments(safeReceive, session: session, channel: channel)
            try await sendAttachments(safeSend, session: session, channel: channel)
        } else {
            try await sendAttachments(safeSend, session: session, channel: channel)
            try await receiveAttachments(safeReceive, session: session, channel: channel)
        }
    }

    private func sendAttachments(
        _ names: [String],
        session: ScratchSyncSession,
        channel: any FramedByteChannel
    ) async throws {
        guard let attachDir = boundStore?.documentIO.attachmentsDirectory else { return }
        for name in names {
            guard ScratchbufSyncBridge.validateAttachmentName(name) else { continue }
            let fileURL = attachDir.appendingPathComponent(name)
            guard ScratchbufDocumentIO.isContained(fileURL, inside: attachDir),
                  let data = try? Data(contentsOf: fileURL),
                  data.count <= ScratchSyncConstants.maxAttachmentBytes,
                  let sha = try? ScratchbufSyncBridge.sha256Hex(data) else {
                continue
            }
            try await sendSyncJSON(session: session, channel: channel, msgType: .wantAttach, value: WireWantAttachPayload(name: name))
            let chunkSize = 49_152
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + chunkSize)
                let slice = data.subdata(in: offset..<end)
                try await sendSyncFrame(session: session, channel: channel, msgType: .attachChunk, payload: slice)
                offset = end
            }
            try await sendSyncJSON(
                session: session,
                channel: channel,
                msgType: .attachDone,
                value: WireAttachDonePayload(name: name, sha256: sha, bytes: data.count)
            )
        }
    }

    // MARK: - Attachment Security & Fail-Closed mDNS Validators

    nonisolated static func isAllowedResolvedMDNSIP(_ ipString: String) -> Bool {
        !ipString.isEmpty && ScratchbufSyncBridge.isAllowedMDNSIP(ipString)
    }

    nonisolated static func directoryTotalBytes(at directory: URL) -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        let maxEntries = 10_000
        var count = 0
        for url in entries {
            count += 1
            if count > maxEntries { break }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let fileSize = values.fileSize,
                  fileSize > 0 else {
                continue
            }
            total = min(Int64(Int.max), total + Int64(fileSize))
        }
        return Int(total)
    }

    nonisolated static func validateReceivedAttachment(
        expectedName: String,
        declaredName: String,
        declaredSHA256: String,
        declaredBytes: Int,
        data: Data,
        existingDirectoryBytes: Int,
        quotaBytes: Int = ScratchSyncConstants.maxAttachmentQuota
    ) throws {
        guard ScratchbufSyncBridge.validateAttachmentName(expectedName) else {
            throw ScratchSyncError.wireFormat
        }
        guard data.count <= ScratchSyncConstants.maxAttachmentBytes,
              existingDirectoryBytes >= 0,
              Int64(existingDirectoryBytes) + Int64(data.count) <= Int64(quotaBytes) else {
            throw ScratchSyncError.limitExceeded
        }
        guard declaredName == expectedName,
              declaredBytes == data.count,
              let actualSHA = try? ScratchbufSyncBridge.sha256Hex(data),
              actualSHA == declaredSHA256.lowercased(),
              expectedName.hasPrefix(actualSHA) else {
            throw ScratchSyncError.cryptoFailure
        }
    }

    private func receiveAttachments(
        _ names: [String],
        session: ScratchSyncSession,
        channel: any FramedByteChannel
    ) async throws {
        guard let attachDir = boundStore?.documentIO.attachmentsDirectory else { return }
        try? FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)

        var currentDirBytes = Self.directoryTotalBytes(at: attachDir)
        for expectedName in names {
            guard ScratchbufSyncBridge.validateAttachmentName(expectedName) else { continue }
            let startFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard startFrame.msgType == .wantAttach,
                  let header = try? JSONDecoder().decode(WireWantAttachPayload.self, from: startFrame.payload),
                  header.name == expectedName,
                  ScratchbufSyncBridge.validateAttachmentName(header.name) else {
                throw ScratchSyncError.wireFormat
            }

            var fileData = Data()
            var frameCount = 0
            var receivedDone = false
            while frameCount < 1024 {
                frameCount += 1
                let frame = try await receiveSyncFrame(session: session, channel: channel)
                if frame.msgType == .attachChunk {
                    let nextSize = Int64(fileData.count) + Int64(frame.payload.count)
                    if nextSize > Int64(ScratchSyncConstants.maxAttachmentBytes)
                        || Int64(currentDirBytes) + nextSize > Int64(ScratchSyncConstants.maxAttachmentQuota) {
                        throw ScratchSyncError.limitExceeded
                    }
                    fileData.append(frame.payload)
                } else if frame.msgType == .attachDone {
                    let done = try JSONDecoder().decode(WireAttachDonePayload.self, from: frame.payload)
                    try Self.validateReceivedAttachment(
                        expectedName: expectedName,
                        declaredName: done.name,
                        declaredSHA256: done.sha256,
                        declaredBytes: done.bytes,
                        data: fileData,
                        existingDirectoryBytes: currentDirBytes
                    )
                    let destURL = attachDir.appendingPathComponent(expectedName)
                    guard ScratchbufDocumentIO.isContained(destURL, inside: attachDir) else {
                        throw ScratchSyncError.wireFormat
                    }
                    #if os(iOS)
                    let protection: Data.WritingOptions = (boundPreferences?.biometricLockEnabled == true)
                        ? .completeFileProtection
                        : .completeFileProtectionUntilFirstUserAuthentication
                    try fileData.write(to: destURL, options: [.atomic, protection])
                    #else
                    try fileData.write(to: destURL, options: [.atomic])
                    #endif
                    currentDirBytes += fileData.count
                    receivedDone = true
                    break
                } else {
                    throw ScratchSyncError.wireFormat
                }
            }
            guard receivedDone else {
                throw ScratchSyncError.limitExceeded
            }
        }
    }

    // MARK: - Merge & Conflict Archival

    private func makeLocalSyncOffer() -> WireSyncOfferPayload {
        let localAttachments = localContentAddressedAttachments()
        return WireSyncOfferPayload(
            vv: localVV,
            stateSHA256: currentLocalBufferSHA256(),
            recentAncestors: storage.recentAncestors(),
            attachments: localAttachments
        )
    }

    private func currentLocalBufferSHA256() -> String {
        let raw = boundStore?.bufferText ?? ""
        let norm = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return (try? ScratchbufSyncBridge.sha256Hex(Data(norm.utf8))) ?? ""
    }

    private func localContentAddressedAttachments() -> [String] {
        guard let attachDir = boundStore?.documentIO.attachmentsDirectory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: attachDir.path) else {
            return []
        }
        return Array(files.filter { ScratchbufSyncBridge.validateAttachmentName($0) }.sorted().prefix(ScratchSyncConstants.maxAttachmentsPerSession))
    }

    private func missingAttachmentsFromOffer(_ remoteAttachments: [String]) -> [String] {
        let localSet = Set(localContentAddressedAttachments())
        return Array(
            remoteAttachments
                .filter { ScratchbufSyncBridge.validateAttachmentName($0) && !localSet.contains($0) }
                .prefix(ScratchSyncConstants.maxAttachmentsPerSession)
        )
    }

    private func applyRemoteBuffer(remotePeerID: String, remoteBuffer: WireSyncBufferPayload) {
        guard let store = boundStore, let preferences = boundPreferences else { return }
        let localID = localPeerID.isEmpty ? "local" : localPeerID
        let localVVJSON = storage.encodeVersionVectorJSON(localVV)
        let remoteVVJSON = storage.encodeVersionVectorJSON(remoteBuffer.vv)
        let baseText = storage.findLCA(
            remoteAncestors: remoteBuffer.recentAncestors,
            fallbackHash: peerBases[remotePeerID]
        )

        guard let outcome = try? ScratchbufSyncBridge.mergeText(
            localPeerID: localID,
            localText: store.bufferText,
            localVVJSON: localVVJSON,
            remotePeerID: remotePeerID,
            remoteText: remoteBuffer.text,
            remoteVVJSON: remoteVVJSON,
            baseText: baseText
        ) else {
            return
        }

        localVV = storage.parseVersionVectorJSON(outcome.mergedVVJSON)
        storage.saveVersionVector(localVV)

        if let sha = storage.storeBaseBlob(outcome.winnerText, pinnedHashes: Set(peerBases.values)) {
            peerBases[remotePeerID] = sha
            storage.savePeerBases(peerBases)
        }

        if outcome.winnerText != store.bufferText {
            store.applyPeerSyncedBufferText(outcome.winnerText, preferences: preferences)
        }

        if case .conflict(_, _, let archivedLoserText, let loserHash16) = outcome {
            _ = store.saveArchiveSnapshot(
                content: archivedLoserText,
                reason: .syncConflictRemote,
                preferences: preferences
            )
            let msg = "Peer Sync conflict resolved — saved other version (#\(loserHash16.prefix(8))) in Archives."
            conflictBannerMessage = msg
            status = .conflict(msg)
            store.showToast("Peer Sync conflict archived (#\(loserHash16.prefix(8)))")
        }
    }

    private func markPeerSynced(peerID: String, remoteName: String) {
        let nowUnix = UInt64(max(0, Date().timeIntervalSince1970))
        if let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) {
            pairedPeers[idx].lastSeenUnix = nowUnix
            if !remoteName.isEmpty && pairedPeers[idx].name == "New Paired Device" {
                pairedPeers[idx].name = remoteName
            }
            storage.savePeers(pairedPeers)
        }
    }
}
