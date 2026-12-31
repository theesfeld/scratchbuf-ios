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
        case .conflict: "Saved Copy"
        case .error: "Error"
        }
    }

    public var systemImage: String {
        switch self {
        case .offline: "antenna.radiowaves.left.and.right.slash"
        case .listening: "antenna.radiowaves.left.and.right"
        case .syncing: "arrow.triangle.2.circlepath"
        case .synced: "checkmark.circle.fill"
        case .conflict: "doc.on.doc.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}

public struct NearbyPairablePeer: Identifiable, Hashable, Sendable {
    public let peerID: String
    public let name: String
    public let readyToPair: Bool

    public var id: String { peerID }

    public init(peerID: String, name: String, readyToPair: Bool) {
        self.peerID = peerID
        self.name = name
        self.readyToPair = readyToPair
    }
}

public enum PairingProgressStep: Equatable, Sendable {
    case idle
    case connecting
    case securing
    case syncing
    case succeeded(peerName: String, peerID: String)
    case failed(message: String)
}

public struct RecentlyPairedBanner: Equatable, Sendable {
    public let peerID: String
    public let peerName: String

    public init(peerID: String, peerName: String) {
        self.peerID = peerID
        self.peerName = peerName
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
                if var val = store.removeValue(forKey: key) {
                    ScratchbufSyncBridge.zeroize(&val)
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

private struct SyncStateFileDocument: Codable, Sendable {
    var vv: [String: UInt64]
    var hlc: String
}

private struct PeerSyncLocalStorage: Sendable {
    private static let maxBaseStoreEntries = 32

    let baseDirectory: URL
    private let baseStoreDir: URL
    private let peersURL: URL
    private let vvURL: URL
    private let syncStateURL: URL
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
        self.syncStateURL = self.baseDirectory.appendingPathComponent("sync_state.json")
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

    func loadSyncState() -> (vv: [String: UInt64], hlc: String) {
        if let data = try? Data(contentsOf: syncStateURL),
           let decoded = try? JSONDecoder().decode(SyncStateFileDocument.self, from: data) {
            return (
                decoded.vv.filter { $0.value > 0 },
                ScratchbufPeerSyncManager.sanitizedHLC(decoded.hlc)
            )
        }
        return (loadVersionVector(), "")
    }

    func saveSyncState(vv: [String: UInt64], hlc: String) {
        let filtered = vv.filter { $0.value > 0 }
        let doc = SyncStateFileDocument(vv: filtered, hlc: hlc)
        if let stateData = try? ScratchbufCodec.makeSortedEncoder().encode(doc) {
            writeAtomic(stateData, to: syncStateURL)
        }
        if let vvData = try? ScratchbufCodec.makeSortedEncoder().encode(filtered) {
            writeAtomic(vvData, to: vvURL)
        }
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
        Array(loadBaseIndex().order.reversed().filter { hasBaseBlob(sha256: $0) }.prefix(limit))
    }

    func hasBaseBlob(sha256: String) -> Bool {
        guard Self.isValidSHA256Hex(sha256) else { return false }
        let url = baseStoreDir.appendingPathComponent("\(sha256).txt")
        return FileManager.default.fileExists(atPath: url.path)
    }

    func recentAncestorsIncluding(pinnedHash: String?, limit: Int = 16) -> [String] {
        var result = recentAncestors(limit: limit)
        if let pinnedHash,
           Self.isValidSHA256Hex(pinnedHash),
           hasBaseBlob(sha256: pinnedHash),
           !result.contains(pinnedHash) {
            if result.count >= limit && !result.isEmpty {
                result[result.count - 1] = pinnedHash
            } else {
                result.append(pinnedHash)
            }
        }
        return Array(result.prefix(limit))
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
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

    func readOuterFrame(isHandshake: Bool, timeoutSeconds: Double? = nil) async throws -> Data {
        let resolvedTimeout: Double = timeoutSeconds ?? (isHandshake ? 5.0 : 15.0)
        let prefix = try await readExact(2, timeoutSeconds: resolvedTimeout)
        let len = (Int(prefix[0]) << 8) | Int(prefix[1])
        let minLen = isHandshake ? 1 : ScratchSyncConstants.minTransportBytes
        let maxLen = isHandshake ? ScratchSyncConstants.maxHandshakeBytes : ScratchSyncConstants.maxTransportBytes
        guard len >= minLen, len <= maxLen else {
            throw ScratchSyncError.wireFormat
        }
        return try await readExact(len, timeoutSeconds: resolvedTimeout)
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

private struct TimedContinuationState: Sendable {
    var resumed: Bool = false
    var timeoutTask: Task<Void, Never>?
}

private final class CancellationRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled: Bool = false
    private var handler: (@Sendable () -> Void)?

    func setHandler(_ newHandler: @escaping @Sendable () -> Void) {
        lock.lock()
        let alreadyCancelled = cancelled
        if !alreadyCancelled {
            handler = newHandler
        }
        lock.unlock()
        if alreadyCancelled {
            newHandler()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let pending = handler
        handler = nil
        lock.unlock()
        pending?()
    }

    func clear() {
        lock.lock()
        handler = nil
        lock.unlock()
    }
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

    private static func isNonTransientWaitingError(_ error: NWError) -> Bool {
        if case .posix(let code) = error {
            switch code {
            case .ECONNREFUSED, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ECONNRESET, .EACCES, .EPERM:
                return true
            default:
                return false
            }
        }
        return false
    }

    func startAndWaitReady(timeoutSeconds: Double = 8.0) async throws {
        if closedFlag.withLock({ $0 }) {
            throw TransportChannelError.closed
        }
        let channel = self
        let relay = CancellationRelay()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let state = OSAllocatedUnfairLock<TimedContinuationState>(initialState: TimedContinuationState())
                let finishOnce: @Sendable (Result<Void, Error>) -> Void = { result in
                    let (won, taskToCancel) = state.withLock { s -> (Bool, Task<Void, Never>?) in
                        if s.resumed { return (false, nil) }
                        s.resumed = true
                        let task = s.timeoutTask
                        s.timeoutTask = nil
                        return (true, task)
                    }
                    taskToCancel?.cancel()
                    relay.clear()
                    guard won else { return }
                    switch result {
                    case .success:
                        continuation.resume()
                    case .failure(let err):
                        continuation.resume(throwing: err)
                    }
                }

                let timeoutTask = Task {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    channel.close()
                    finishOnce(.failure(TransportChannelError.timedOut))
                }
                let alreadyFinished = state.withLock { s -> Bool in
                    if s.resumed { return true }
                    s.timeoutTask = timeoutTask
                    return false
                }
                if alreadyFinished {
                    timeoutTask.cancel()
                }

                relay.setHandler {
                    channel.close()
                    finishOnce(.failure(CancellationError()))
                }

                channel.connection.stateUpdateHandler = { connState in
                    switch connState {
                    case .ready:
                        finishOnce(.success(()))
                    case .waiting(let error):
                        if Self.isNonTransientWaitingError(error) {
                            channel.close()
                            finishOnce(.failure(TransportChannelError.connectionFailed(error.localizedDescription)))
                        }
                    case .failed(let error):
                        finishOnce(.failure(TransportChannelError.connectionFailed(error.localizedDescription)))
                    case .cancelled:
                        finishOnce(.failure(TransportChannelError.closed))
                    default:
                        break
                    }
                }
                channel.connection.start(queue: channel.queue)
            }
        } onCancel: {
            relay.cancel()
        }
    }

    func readExact(_ count: Int, timeoutSeconds: Double = 15.0) async throws -> Data {
        guard count > 0 else { return Data() }
        if closedFlag.withLock({ $0 }) {
            throw TransportChannelError.closed
        }
        let channel = self
        let relay = CancellationRelay()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                let state = OSAllocatedUnfairLock<TimedContinuationState>(initialState: TimedContinuationState())
                let finishOnce: @Sendable (Result<Data, Error>) -> Void = { result in
                    let (won, taskToCancel) = state.withLock { s -> (Bool, Task<Void, Never>?) in
                        if s.resumed { return (false, nil) }
                        s.resumed = true
                        let task = s.timeoutTask
                        s.timeoutTask = nil
                        return (true, task)
                    }
                    taskToCancel?.cancel()
                    relay.clear()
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
                    channel.close()
                    finishOnce(.failure(TransportChannelError.timedOut))
                }
                let alreadyFinished = state.withLock { s -> Bool in
                    if s.resumed { return true }
                    s.timeoutTask = timeoutTask
                    return false
                }
                if alreadyFinished {
                    timeoutTask.cancel()
                }

                relay.setHandler {
                    channel.close()
                    finishOnce(.failure(CancellationError()))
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
            relay.cancel()
        }
    }

    func writeAll(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        if closedFlag.withLock({ $0 }) {
            throw TransportChannelError.closed
        }
        let channel = self
        let relay = CancellationRelay()
        let timeoutSeconds = 15.0
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let state = OSAllocatedUnfairLock<TimedContinuationState>(initialState: TimedContinuationState())
                let finishOnce: @Sendable (Result<Void, Error>) -> Void = { result in
                    let (won, taskToCancel) = state.withLock { s -> (Bool, Task<Void, Never>?) in
                        if s.resumed { return (false, nil) }
                        s.resumed = true
                        let task = s.timeoutTask
                        s.timeoutTask = nil
                        return (true, task)
                    }
                    taskToCancel?.cancel()
                    relay.clear()
                    guard won else { return }
                    switch result {
                    case .success:
                        continuation.resume()
                    case .failure(let err):
                        continuation.resume(throwing: err)
                    }
                }

                let timeoutTask = Task {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    channel.close()
                    finishOnce(.failure(TransportChannelError.timedOut))
                }
                let alreadyFinished = state.withLock { s -> Bool in
                    if s.resumed { return true }
                    s.timeoutTask = timeoutTask
                    return false
                }
                if alreadyFinished {
                    timeoutTask.cancel()
                }

                relay.setHandler {
                    channel.close()
                    finishOnce(.failure(CancellationError()))
                }

                channel.connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        finishOnce(.failure(TransportChannelError.connectionFailed(error.localizedDescription)))
                    } else {
                        finishOnce(.success(()))
                    }
                })
            }
        } onCancel: {
            relay.cancel()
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

// MARK: - BLE L2CAP Stream Framed Channel (`StreamDelegate`-Driven, Monotonic Deadlines)

private final class L2CAPStreamFramedChannel: NSObject, StreamDelegate, FramedByteChannel, @unchecked Sendable {
    private static let maxPumpIterations = 256
    private static let readChunkSize = 4096

    private struct PendingRead {
        let targetCount: Int
        var collected: Data
        let deadlineUptime: TimeInterval
        let continuation: CheckedContinuation<Data, Error>
    }

    private struct PendingWrite {
        let data: Data
        var offset: Int
        let deadlineUptime: TimeInterval
        let continuation: CheckedContinuation<Void, Error>
    }

    private let inputStream: InputStream
    private let outputStream: OutputStream
    private let onCloseCallback: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var closed: Bool = false
    private var runLoop: CFRunLoop?
    private var pendingRead: PendingRead?
    private var pendingWrite: PendingWrite?
    private var readTimer: Timer?
    private var writeTimer: Timer?
    private var scratchReadBuf = [UInt8](repeating: 0, count: L2CAPStreamFramedChannel.readChunkSize)

    init(
        inputStream: InputStream,
        outputStream: OutputStream,
        onClose: (@Sendable () -> Void)? = nil
    ) {
        self.inputStream = inputStream
        self.outputStream = outputStream
        self.onCloseCallback = onClose
        super.init()

        let thread = Thread { [self] in
            self.runLoopThreadMain()
        }
        thread.name = "com.theesfeld.scratchbuf.ble.l2cap"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    deinit {
        close()
    }

    private func runLoopThreadMain() {
        let currentCFRunLoop = CFRunLoopGetCurrent()
        let currentRunLoop = RunLoop.current

        lock.lock()
        let alreadyClosed = closed
        if !alreadyClosed {
            runLoop = currentCFRunLoop
        }
        lock.unlock()

        if alreadyClosed {
            inputStream.close()
            outputStream.close()
            return
        }

        inputStream.delegate = self
        outputStream.delegate = self
        inputStream.schedule(in: currentRunLoop, forMode: .default)
        outputStream.schedule(in: currentRunLoop, forMode: .default)
        inputStream.open()
        outputStream.open()

        pumpReadOnRunLoop()
        pumpWriteOnRunLoop()

        while true {
            lock.lock()
            let shouldStop = closed
            lock.unlock()
            if shouldStop { break }
            CFRunLoopRunInMode(.defaultMode, 0.25, true)
            checkTimeoutsOnRunLoop()
        }

        invalidateTimersOnRunLoop()
        inputStream.delegate = nil
        outputStream.delegate = nil
        inputStream.remove(from: currentRunLoop, forMode: .default)
        outputStream.remove(from: currentRunLoop, forMode: .default)
        inputStream.close()
        outputStream.close()

        lock.lock()
        runLoop = nil
        lock.unlock()
    }

    private func scheduleOnRunLoop(_ block: @escaping @Sendable () -> Void) {
        lock.lock()
        let rl = runLoop
        lock.unlock()
        guard let rl else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) {
            block()
        }
        CFRunLoopWakeUp(rl)
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        if eventCode.contains(.hasBytesAvailable) {
            pumpReadOnRunLoop()
        }
        if eventCode.contains(.hasSpaceAvailable) {
            pumpWriteOnRunLoop()
        }
        if eventCode.contains(.endEncountered) {
            failAllPending(with: TransportChannelError.closed)
        } else if eventCode.contains(.errorOccurred) {
            let msg = aStream.streamError?.localizedDescription ?? "L2CAP stream error."
            failAllPending(with: TransportChannelError.connectionFailed(msg))
        }
    }

    private func invalidateTimersOnRunLoop() {
        readTimer?.invalidate()
        readTimer = nil
        writeTimer?.invalidate()
        writeTimer = nil
    }

    private func checkTimeoutsOnRunLoop() {
        let now = ProcessInfo.processInfo.systemUptime
        var timedOutRead: CheckedContinuation<Data, Error>?
        var timedOutWrite: CheckedContinuation<Void, Error>?

        lock.lock()
        if let pr = pendingRead, now >= pr.deadlineUptime {
            timedOutRead = pr.continuation
            pendingRead = nil
        }
        if let pw = pendingWrite, now >= pw.deadlineUptime {
            timedOutWrite = pw.continuation
            pendingWrite = nil
        }
        lock.unlock()

        if timedOutRead != nil {
            readTimer?.invalidate()
            readTimer = nil
        }
        if timedOutWrite != nil {
            writeTimer?.invalidate()
            writeTimer = nil
        }
        timedOutRead?.resume(throwing: TransportChannelError.timedOut)
        timedOutWrite?.resume(throwing: TransportChannelError.timedOut)
    }

    private func failAllPending(with error: Error) {
        lock.lock()
        let pr = pendingRead
        pendingRead = nil
        let pw = pendingWrite
        pendingWrite = nil
        lock.unlock()

        invalidateTimersOnRunLoop()
        pr?.continuation.resume(throwing: error)
        pw?.continuation.resume(throwing: error)
    }

    private func pumpReadOnRunLoop() {
        var iterations = 0
        while iterations < Self.maxPumpIterations {
            iterations += 1
            lock.lock()
            if closed {
                let pr = pendingRead
                pendingRead = nil
                lock.unlock()
                readTimer?.invalidate()
                readTimer = nil
                pr?.continuation.resume(throwing: TransportChannelError.closed)
                return
            }
            guard let pr = pendingRead else {
                lock.unlock()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now >= pr.deadlineUptime {
                pendingRead = nil
                lock.unlock()
                readTimer?.invalidate()
                readTimer = nil
                pr.continuation.resume(throwing: TransportChannelError.timedOut)
                return
            }
            let remainingBytes = pr.targetCount - pr.collected.count
            let remainingTime = max(0.01, pr.deadlineUptime - now)
            lock.unlock()

            if readTimer == nil {
                let timer = Timer(timeInterval: remainingTime, repeats: false) { [weak self] _ in
                    self?.checkTimeoutsOnRunLoop()
                }
                RunLoop.current.add(timer, forMode: .default)
                readTimer = timer
            }

            if remainingBytes <= 0 {
                lock.lock()
                let done = pendingRead
                pendingRead = nil
                lock.unlock()
                readTimer?.invalidate()
                readTimer = nil
                if let done {
                    done.continuation.resume(returning: done.collected)
                }
                return
            }

            if inputStream.hasBytesAvailable {
                let toRead = min(remainingBytes, scratchReadBuf.count)
                let readCount = scratchReadBuf.withUnsafeMutableBufferPointer { buf -> Int in
                    guard let base = buf.baseAddress else { return -1 }
                    return inputStream.read(base, maxLength: toRead)
                }
                if readCount > 0 {
                    var completed: PendingRead?
                    lock.lock()
                    if pendingRead != nil {
                        pendingRead?.collected.append(contentsOf: scratchReadBuf.prefix(readCount))
                        if let current = pendingRead, current.collected.count >= current.targetCount {
                            completed = current
                            pendingRead = nil
                        }
                    }
                    lock.unlock()
                    if let completed {
                        readTimer?.invalidate()
                        readTimer = nil
                        completed.continuation.resume(returning: completed.collected)
                        return
                    }
                    continue
                } else if readCount == 0 {
                    failAllPending(with: TransportChannelError.closed)
                    return
                } else {
                    let msg = inputStream.streamError?.localizedDescription ?? "L2CAP read failed."
                    failAllPending(with: TransportChannelError.connectionFailed(msg))
                    return
                }
            }

            let status = inputStream.streamStatus
            if status == .atEnd || status == .closed || status == .error {
                failAllPending(with: TransportChannelError.closed)
            }
            return
        }

        lock.lock()
        let shouldContinue = !closed && pendingRead != nil
        lock.unlock()
        if shouldContinue {
            scheduleOnRunLoop { self.pumpReadOnRunLoop() }
        }
    }

    private func pumpWriteOnRunLoop() {
        var iterations = 0
        while iterations < Self.maxPumpIterations {
            iterations += 1
            lock.lock()
            if closed {
                let pw = pendingWrite
                pendingWrite = nil
                lock.unlock()
                writeTimer?.invalidate()
                writeTimer = nil
                pw?.continuation.resume(throwing: TransportChannelError.closed)
                return
            }
            guard let pw = pendingWrite else {
                lock.unlock()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now >= pw.deadlineUptime {
                pendingWrite = nil
                lock.unlock()
                writeTimer?.invalidate()
                writeTimer = nil
                pw.continuation.resume(throwing: TransportChannelError.timedOut)
                return
            }
            let data = pw.data
            let offset = pw.offset
            let remainingTime = max(0.01, pw.deadlineUptime - now)
            lock.unlock()

            if writeTimer == nil {
                let timer = Timer(timeInterval: remainingTime, repeats: false) { [weak self] _ in
                    self?.checkTimeoutsOnRunLoop()
                }
                RunLoop.current.add(timer, forMode: .default)
                writeTimer = timer
            }

            if offset >= data.count {
                lock.lock()
                let done = pendingWrite
                pendingWrite = nil
                lock.unlock()
                writeTimer?.invalidate()
                writeTimer = nil
                done?.continuation.resume()
                return
            }

            if outputStream.hasSpaceAvailable {
                let remaining = data.count - offset
                let written: Int = data.withUnsafeBytes { raw in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                    return outputStream.write(base.advanced(by: offset), maxLength: remaining)
                }
                if written > 0 {
                    var completed: PendingWrite?
                    lock.lock()
                    if pendingWrite != nil {
                        pendingWrite?.offset += written
                        if let current = pendingWrite, current.offset >= current.data.count {
                            completed = current
                            pendingWrite = nil
                        }
                    }
                    lock.unlock()
                    if let completed {
                        writeTimer?.invalidate()
                        writeTimer = nil
                        completed.continuation.resume()
                        return
                    }
                    continue
                } else {
                    let msg = outputStream.streamError?.localizedDescription ?? "L2CAP write failed."
                    failAllPending(with: TransportChannelError.connectionFailed(msg))
                    return
                }
            }

            let status = outputStream.streamStatus
            if status == .atEnd || status == .closed || status == .error {
                failAllPending(with: TransportChannelError.closed)
            }
            return
        }

        lock.lock()
        let shouldContinue = !closed && pendingWrite != nil
        lock.unlock()
        if shouldContinue {
            scheduleOnRunLoop { self.pumpWriteOnRunLoop() }
        }
    }

    func readExact(_ count: Int, timeoutSeconds: Double = 15.0) async throws -> Data {
        guard count > 0 else { return Data() }
        let channel = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
                channel.lock.lock()
                if channel.closed || channel.pendingRead != nil {
                    channel.lock.unlock()
                    continuation.resume(throwing: TransportChannelError.closed)
                    return
                }
                channel.pendingRead = PendingRead(
                    targetCount: count,
                    collected: Data(capacity: count),
                    deadlineUptime: deadline,
                    continuation: continuation
                )
                channel.lock.unlock()
                channel.scheduleOnRunLoop {
                    channel.pumpReadOnRunLoop()
                }
            }
        } onCancel: {
            channel.close()
        }
    }

    func writeAll(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        let channel = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let deadline = ProcessInfo.processInfo.systemUptime + 15.0
                channel.lock.lock()
                if channel.closed || channel.pendingWrite != nil {
                    channel.lock.unlock()
                    continuation.resume(throwing: TransportChannelError.closed)
                    return
                }
                channel.pendingWrite = PendingWrite(
                    data: data,
                    offset: 0,
                    deadlineUptime: deadline,
                    continuation: continuation
                )
                channel.lock.unlock()
                channel.scheduleOnRunLoop {
                    channel.pumpWriteOnRunLoop()
                }
            }
        } onCancel: {
            channel.close()
        }
    }

    func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let rl = runLoop
        let pr = pendingRead
        pendingRead = nil
        let pw = pendingWrite
        pendingWrite = nil
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
            CFRunLoopWakeUp(rl)
        }
        pr?.continuation.resume(throwing: TransportChannelError.closed)
        pw?.continuation.resume(throwing: TransportChannelError.closed)
        onCloseCallback?()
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
    private var inboundConnectionIDs: Set<UUID> = []
    private var unauthenticatedInboundIDs: Set<UUID> = []
    private var pairedPeerIDs: Set<String> = []
    private var discoveredByPeerID: [String: NWEndpoint] = [:]

    private let onListeningPort: @Sendable (UInt16?) -> Void
    private let onInboundConnection: @Sendable (TCPFramedChannel) -> Void
    private let onDiscoveredPeersUpdated: @Sendable (Set<String>, [NearbyPairablePeer]) -> Void

    init(
        onListeningPort: @escaping @Sendable (UInt16?) -> Void,
        onInboundConnection: @escaping @Sendable (TCPFramedChannel) -> Void,
        onDiscoveredPeersUpdated: @escaping @Sendable (Set<String>, [NearbyPairablePeer]) -> Void
    ) {
        self.onListeningPort = onListeningPort
        self.onInboundConnection = onInboundConnection
        self.onDiscoveredPeersUpdated = onDiscoveredPeersUpdated
    }

    private static func makeTXTRecord(
        localPeerID: String,
        deviceName: String,
        readyToPair: Bool
    ) -> NWTXTRecord {
        var txt = NWTXTRecord()
        txt["v"] = "1"
        txt["id"] = localPeerID
        let truncatedName = ScratchbufPeerSyncManager.truncateUTF8(deviceName, maxBytes: 48)
        txt["name"] = truncatedName.isEmpty ? "scratchbuf" : truncatedName
        if readyToPair {
            txt["pair"] = "1"
        }
        return txt
    }

    func updatePairedPeerIDs(_ peerIDs: Set<String>) {
        queue.async { [weak self] in
            self?.pairedPeerIDs = peerIDs
        }
    }

    func updateBonjourService(
        localPeerID: String,
        deviceName: String,
        enableBonjourDiscovery: Bool,
        readyToPair: Bool = false
    ) {
        queue.async { [weak self] in
            guard let self, let listener = self.listener else { return }
            if enableBonjourDiscovery {
                let txt = Self.makeTXTRecord(
                    localPeerID: localPeerID,
                    deviceName: deviceName,
                    readyToPair: readyToPair
                )
                let serviceName = ScratchbufPeerSyncManager.truncateUTF8(deviceName, maxBytes: 48)
                listener.service = NWListener.Service(
                    name: serviceName.isEmpty ? "scratchbuf" : serviceName,
                    type: ScratchSyncConstants.bonjourServiceType,
                    domain: nil,
                    txtRecord: txt
                )
            } else {
                listener.service = nil
            }
        }
    }

    func start(
        localPeerID: String,
        deviceName: String,
        enableBonjourDiscovery: Bool,
        pairedPeerIDs: Set<String>,
        readyToPair: Bool = false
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
                    let txt = Self.makeTXTRecord(
                        localPeerID: localPeerID,
                        deviceName: deviceName,
                        readyToPair: readyToPair
                    )
                    let serviceName = ScratchbufPeerSyncManager.truncateUTF8(deviceName, maxBytes: 48)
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
                          self.inboundConnectionIDs.count < Self.maxTotalInboundConnections else {
                        conn.cancel()
                        return
                    }
                    let id = UUID()
                    self.activeConnections[id] = conn
                    self.inboundConnectionIDs.insert(id)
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
                                self?.inboundConnectionIDs.remove(id)
                                self?.activeConnections.removeValue(forKey: id)
                            }
                        }
                    )
                    conn.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .failed, .cancelled:
                            self?.unauthenticatedInboundIDs.remove(id)
                            self?.inboundConnectionIDs.remove(id)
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
                    var pairedResults: [(NearbyPairablePeer, NWEndpoint)] = []
                    var readyResults: [(NearbyPairablePeer, NWEndpoint)] = []
                    var otherResults: [(NearbyPairablePeer, NWEndpoint)] = []
                    for result in results {
                        guard case .bonjour(let txt) = result.metadata,
                              let version = txt["v"], version == "1",
                              let remoteID = txt["id"],
                              remoteID.count == 32,
                              remoteID != localPeerID else {
                            continue
                        }
                        let txtName = ScratchbufPeerSyncManager.sanitizeDiscoveryName(txt["name"])
                        let resolvedName: String
                        if !txtName.isEmpty {
                            resolvedName = txtName
                        } else if case .service(let svcName, _, _, _) = result.endpoint {
                            let sanitizedSvc = ScratchbufPeerSyncManager.sanitizeDiscoveryName(svcName)
                            resolvedName = sanitizedSvc.isEmpty ? "Nearby Device" : sanitizedSvc
                        } else {
                            resolvedName = "Nearby Device"
                        }
                        let readyToPair = (txt["pair"] == "1")
                        let peerMeta = NearbyPairablePeer(
                            peerID: remoteID,
                            name: resolvedName,
                            readyToPair: readyToPair
                        )
                        if self.pairedPeerIDs.contains(remoteID) {
                            pairedResults.append((peerMeta, result.endpoint))
                        } else if readyToPair {
                            readyResults.append((peerMeta, result.endpoint))
                        } else {
                            otherResults.append((peerMeta, result.endpoint))
                        }
                    }

                    // Cap at 64 entries, always retaining paired peers first, then ready-to-pair peers.
                    var updated: [String: NWEndpoint] = [:]
                    var metadataByID: [String: NearbyPairablePeer] = [:]
                    for (peerMeta, endpoint) in pairedResults {
                        if updated.count < Self.maxDiscoveredPeers || updated[peerMeta.peerID] != nil {
                            updated[peerMeta.peerID] = endpoint
                            metadataByID[peerMeta.peerID] = peerMeta
                        }
                    }
                    for (peerMeta, endpoint) in readyResults {
                        if updated.count >= Self.maxDiscoveredPeers && updated[peerMeta.peerID] == nil {
                            break
                        }
                        updated[peerMeta.peerID] = endpoint
                        metadataByID[peerMeta.peerID] = peerMeta
                    }
                    for (peerMeta, endpoint) in otherResults {
                        if updated.count >= Self.maxDiscoveredPeers {
                            break
                        }
                        if updated[peerMeta.peerID] == nil {
                            updated[peerMeta.peerID] = endpoint
                            metadataByID[peerMeta.peerID] = peerMeta
                        }
                    }
                    self.discoveredByPeerID = updated
                    self.onDiscoveredPeersUpdated(Set(updated.keys), Array(metadataByID.values))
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
        let connID = UUID()
        queue.sync {
            activeConnections[connID] = conn
        }
        let channel = TCPFramedChannel(
            connection: conn,
            queue: queue,
            onClose: { [weak self] in
                self?.queue.async { [weak self] in
                    self?.activeConnections.removeValue(forKey: connID)
                }
            }
        )
        do {
            try await channel.startAndWaitReady(timeoutSeconds: 6.0)
        } catch {
            channel.close()
            throw error
        }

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
        let connID = UUID()
        queue.sync {
            activeConnections[connID] = conn
        }
        let channel = TCPFramedChannel(
            connection: conn,
            queue: queue,
            onClose: { [weak self] in
                self?.queue.async { [weak self] in
                    self?.activeConnections.removeValue(forKey: connID)
                }
            }
        )
        do {
            try await channel.startAndWaitReady(timeoutSeconds: 8.0)
        } catch {
            channel.close()
            throw error
        }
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
        inboundConnectionIDs.removeAll()
        unauthenticatedInboundIDs.removeAll()
        discoveredByPeerID.removeAll()
        onListeningPort(nil)
    }

    static func parseHostPort(_ raw: String) -> (host: String, port: UInt16)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 265 else { return nil }
        // Reject internal whitespace, slashes, query/fragment/userinfo, or control chars.
        let hasInvalidChar = trimmed.unicodeScalars.contains { scalar in
            !scalar.isASCII
                || scalar.value <= 0x20
                || scalar.value == 0x7F
                || scalar == "/"
                || scalar == "\\"
                || scalar == "?"
                || scalar == "#"
                || scalar == "@"
        }
        guard !hasInvalidChar else { return nil }

        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let afterBracket = trimmed.index(after: closeIdx)
            guard afterBracket < trimmed.endIndex, trimmed[afterBracket] == ":" else { return nil }
            let portStr = String(trimmed[trimmed.index(after: afterBracket)...])
            guard isValidPortString(portStr),
                  let port = UInt16(portStr), port > 0,
                  isValidIPv6Literal(host) else {
                return nil
            }
            return (host, port)
        }

        guard let colonIdx = trimmed.lastIndex(of: ":") else { return nil }
        let host = String(trimmed[..<colonIdx])
        let portStr = String(trimmed[trimmed.index(after: colonIdx)...])
        guard !host.isEmpty,
              !host.contains(":"),
              !host.contains("["),
              !host.contains("]"),
              isValidPortString(portStr),
              let port = UInt16(portStr), port > 0 else {
            return nil
        }
        guard isValidIPv4Literal(host) || isValidDNSHostname(host) else {
            return nil
        }
        return (host, port)
    }

    private static func isValidPortString(_ portStr: String) -> Bool {
        guard !portStr.isEmpty, portStr.utf8.count <= 5 else { return false }
        return portStr.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    private static func isValidIPv4Literal(_ host: String) -> Bool {
        var addr = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }

    private static func isValidIPv6Literal(_ host: String) -> Bool {
        guard !host.isEmpty, !host.contains("%") else { return false }
        var addr = in6_addr()
        return host.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    private static func isValidDNSHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        var allNumericLabels = true
        for label in labels {
            let bytes = label.utf8
            guard !bytes.isEmpty, bytes.count <= 63 else { return false }
            guard bytes.first != 45, bytes.last != 45 else { return false } // no leading/trailing '-'
            var labelAllDigits = true
            for b in bytes {
                let isDigit = (b >= 48 && b <= 57)
                let isUpper = (b >= 65 && b <= 90)
                let isLower = (b >= 97 && b <= 122)
                let isHyphen = (b == 45)
                guard isDigit || isUpper || isLower || isHyphen else { return false }
                if !isDigit {
                    labelAllDigits = false
                }
            }
            if !labelAllDigits {
                allNumericLabels = false
            }
        }
        // Reject malformed dotted numeric strings like "999.999.999.999" that failed inet_pton(AF_INET).
        if labels.count > 1 && allNumericLabels {
            return false
        }
        return true
    }

    static func extractHostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let addr):
            return formatIPv4Raw(addr.rawValue)
        case .ipv6(let addr):
            return formatIPv6Raw(addr.rawValue)
        case .name(let name, _):
            return name
        @unknown default:
            return ""
        }
    }

    static func formatIPv4Raw(_ rawValue: Data) -> String {
        guard rawValue.count == MemoryLayout<in_addr>.size else { return "" }
        var addr = in_addr()
        _ = withUnsafeMutableBytes(of: &addr) { dst in
            rawValue.copyBytes(to: dst)
        }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return ""
        }
        let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func formatIPv6Raw(_ rawValue: Data) -> String {
        guard rawValue.count == MemoryLayout<in6_addr>.size else { return "" }
        var addr = in6_addr()
        _ = withUnsafeMutableBytes(of: &addr) { dst in
            rawValue.copyBytes(to: dst)
        }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else {
            return ""
        }
        let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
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
    private var peripheralPSMByID: [UUID: UInt16] = [:]
    private var activeChannels: [UUID: L2CAPStreamFramedChannel] = [:]

    private let onPublishedPSM: @Sendable (UInt16?) -> Void
    private let onInboundChannel: @Sendable (L2CAPStreamFramedChannel) -> Void
    private let onOutboundChannel: @Sendable (L2CAPStreamFramedChannel, UUID, UInt16) -> Void

    init(
        onPublishedPSM: @escaping @Sendable (UInt16?) -> Void,
        onInboundChannel: @escaping @Sendable (L2CAPStreamFramedChannel) -> Void,
        onOutboundChannel: @escaping @Sendable (L2CAPStreamFramedChannel, UUID, UInt16) -> Void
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
            central.stopScan()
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
            peripheralPSMByID.removeAll()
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

            let channelsToClose = Array(activeChannels.values)
            activeChannels.removeAll()
            for channel in channelsToClose {
                channel.close()
            }
            onPublishedPSM(nil)
        }
    }

    private func disconnectPeripheralOnQueue(_ peripheral: CBPeripheral) {
        let id = peripheral.identifier
        discoveredPeripherals.removeValue(forKey: id)
        peripheralPSMByID.removeValue(forKey: id)
        centralManager?.cancelPeripheralConnection(peripheral)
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
        let channelID = UUID()
        let framed = L2CAPStreamFramedChannel(
            inputStream: input,
            outputStream: output,
            onClose: { [weak self] in
                self?.queue.async { [weak self] in
                    self?.activeChannels.removeValue(forKey: channelID)
                }
            }
        )
        activeChannels[channelID] = framed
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
        peripheralPSMByID.removeValue(forKey: peripheral.identifier)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: (any Error)?
    ) {
        discoveredPeripherals.removeValue(forKey: peripheral.identifier)
        peripheralPSMByID.removeValue(forKey: peripheral.identifier)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard error == nil, let services = peripheral.services,
              let target = services.first(where: { $0.uuid == Self.serviceUUID }) else {
            disconnectPeripheralOnQueue(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.psmCharacteristicUUID], for: target)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: (any Error)?
    ) {
        guard error == nil, let chars = service.characteristics,
              let target = chars.first(where: { $0.uuid == Self.psmCharacteristicUUID }) else {
            disconnectPeripheralOnQueue(peripheral)
            return
        }
        peripheral.readValue(for: target)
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
            disconnectPeripheralOnQueue(peripheral)
            return
        }
        peripheralPSMByID[peripheral.identifier] = psm
        peripheral.openL2CAPChannel(CBL2CAPPSM(psm))
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: (any Error)?) {
        guard error == nil,
              let channel,
              let input = channel.inputStream,
              let output = channel.outputStream else {
            disconnectPeripheralOnQueue(peripheral)
            return
        }
        let channelID = UUID()
        let peripheralID = peripheral.identifier
        let psm = peripheralPSMByID[peripheralID] ?? UInt16(channel.psm)
        let framed = L2CAPStreamFramedChannel(
            inputStream: input,
            outputStream: output,
            onClose: { [weak self] in
                self?.queue.async { [weak self] in
                    guard let self else { return }
                    self.activeChannels.removeValue(forKey: channelID)
                    self.peripheralPSMByID.removeValue(forKey: peripheralID)
                    if let tracked = self.discoveredPeripherals.removeValue(forKey: peripheralID) {
                        self.centralManager?.cancelPeripheralConnection(tracked)
                    }
                }
            }
        )
        activeChannels[channelID] = framed
        onOutboundChannel(framed, peripheralID, psm)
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
    let hlc: String?
    let stateSHA256: String
    let recentAncestors: [String]
    let attachments: [String]

    enum CodingKeys: String, CodingKey {
        case vv
        case hlc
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
    let hlc: String?
    let recentAncestors: [String]
    let text: String

    enum CodingKeys: String, CodingKey {
        case vv
        case hlc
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

// MARK: - Active Pairing & Sync Coordination Boxes

@MainActor
private final class ActivePairingContext {
    let session: ScratchPairSession
    let channel: any FramedByteChannel
    let peerName: String
    let endpoints: [String]
    let bleHint: String?
    let isResponder: Bool
    let expiresUptime: TimeInterval

    init(
        session: ScratchPairSession,
        channel: any FramedByteChannel,
        peerName: String,
        endpoints: [String],
        bleHint: String?,
        isResponder: Bool,
        expiresUptime: TimeInterval = ProcessInfo.processInfo.systemUptime + 120.0
    ) {
        self.session = session
        self.channel = channel
        self.peerName = peerName
        self.endpoints = endpoints
        self.bleHint = bleHint
        self.isResponder = isResponder
        self.expiresUptime = expiresUptime
    }

    func remainingConfirmTimeoutSeconds() -> Double {
        let remaining = expiresUptime - ProcessInfo.processInfo.systemUptime
        return max(15.0, min(120.0, remaining))
    }

    func teardown() {
        session.close()
        channel.close()
    }
}

@MainActor
private final class MutablePairingURIBox {
    var info: PairingURIInfo

    init(_ info: PairingURIInfo) {
        self.info = info
    }
}

@MainActor
private final class ActiveSyncSessionEntry {
    let id: UUID
    let isOutbound: Bool
    var channel: (any FramedByteChannel)?

    init(id: UUID = UUID(), isOutbound: Bool, channel: (any FramedByteChannel)? = nil) {
        self.id = id
        self.isOutbound = isOutbound
        self.channel = channel
    }

    func cancel() {
        channel?.close()
    }
}

private struct LocalBufferSnapshot: Sendable {
    let vv: [String: UInt64]
    let hlc: String
    let stateSHA256: String
    let recentAncestors: [String]
    let text: String
}

// MARK: - MainActor Observable Peer Sync Manager

@MainActor
@Observable
public final class ScratchbufPeerSyncManager {
    private nonisolated static let maxSyncBufferJSONBytes = ScratchSyncConstants.maxBufferBytes * 2 + 65_536
    private nonisolated static let maxConcurrentPeerDials = 4

    public private(set) var status: PeerSyncStatus = .offline
    public private(set) var pairedPeers: [PairedPeerRecord] = []
    public private(set) var nearbyPairablePeers: [NearbyPairablePeer] = []
    public private(set) var localPeerID: String = ""
    public private(set) var listeningPort: UInt16?
    public private(set) var blePublishedPSM: UInt16?
    public private(set) var discoveredLANPeerIDs: Set<String> = []
    public private(set) var pendingPairingConfirmation: PendingPairingConfirmation?
    public private(set) var localPairingQR: LocalPairingQRState?
    public private(set) var isGeneratingLocalQR: Bool = false
    public private(set) var isPairingInProgress: Bool = false
    public private(set) var pairingProgress: PairingProgressStep = .idle
    public private(set) var activePairingPIN: String?
    public private(set) var activePairingPINExpiresAt: Date?
    public private(set) var recentlyPairedBanner: RecentlyPairedBanner?
    public private(set) var pairingErrorMessage: String?
    public var conflictBannerMessage: String?
    public private(set) var lastSyncedAt: Date?

    @ObservationIgnored private let keychain: PeerSyncKeychainVault
    @ObservationIgnored private let storage: PeerSyncLocalStorage
    @ObservationIgnored private let persistQueue = DispatchQueue(
        label: "com.theesfeld.scratchbuf.peersync.persist",
        qos: .utility
    )
    @ObservationIgnored private var cachedIdentity: SyncKeypair?
    @ObservationIgnored private var localVV: [String: UInt64] = [:]
    @ObservationIgnored private var localHLC: String = ""
    @ObservationIgnored private var isVVDirty: Bool = false
    @ObservationIgnored private var lastKnownBufferSHA256: String?
    @ObservationIgnored private var hasUnsyncedLockedEdit: Bool = false
    @ObservationIgnored private var peerBases: [String: String] = [:]
    @ObservationIgnored private var isLockedOrSuspended: Bool = false
    @ObservationIgnored private var activeSyncSessions: [String: ActiveSyncSessionEntry] = [:]
    @ObservationIgnored private var blePeerIDByPeripheral: [UUID: String] = [:]
    @ObservationIgnored private var bleAttemptIndexByPeripheral: [UUID: Int] = [:]
    @ObservationIgnored private var rawDiscoveredLANPeers: [NearbyPairablePeer] = []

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
    @ObservationIgnored private var responderPINBytes: Data?
    @ObservationIgnored private var responderPINExpiresUptime: TimeInterval?
    @ObservationIgnored private var responderPINFailures: Int = 0
    @ObservationIgnored private var isHandlingInboundPake: Bool = false
    @ObservationIgnored private var activePairingPeerIDForSyncNotify: String?
    @ObservationIgnored private var activePairingContext: ActivePairingContext?
    @ObservationIgnored private var pairingTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var pinTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var recentlyPairedBannerTask: Task<Void, Never>?
    @ObservationIgnored private var debouncedPushTask: Task<Void, Never>?
    @ObservationIgnored private var syncSweepTask: Task<Void, Never>?
    @ObservationIgnored private var followUpSyncTask: Task<Void, Never>?

    public init(
        storageDirectory: URL? = nil,
        useInMemoryKeyVault: Bool = (ScratchbufIPCStore.testOverrideContainerURL != nil)
    ) {
        self.keychain = PeerSyncKeychainVault(useInMemoryVault: useInMemoryKeyVault)
        self.storage = PeerSyncLocalStorage(baseDirectory: storageDirectory)
        self.pairedPeers = storage.loadPeers()
        let syncState = storage.loadSyncState()
        self.localVV = syncState.vv
        self.localHLC = syncState.hlc
        self.peerBases = storage.loadPeerBases()
    }

    public var isListening: Bool {
        listeningPort != nil
    }

    public var shortLocalPeerID: String {
        localPeerID.isEmpty ? "—" : String(localPeerID.prefix(8))
    }

    public nonisolated static func sortNearbyPairablePeers(
        _ peers: [NearbyPairablePeer],
        excludingPairedIDs pairedIDs: Set<String>,
        localPeerID: String
    ) -> [NearbyPairablePeer] {
        var uniqueByID: [String: NearbyPairablePeer] = [:]
        for peer in peers {
            guard peer.peerID != localPeerID, !pairedIDs.contains(peer.peerID) else { continue }
            if let existing = uniqueByID[peer.peerID] {
                if peer.readyToPair && !existing.readyToPair {
                    uniqueByID[peer.peerID] = peer
                }
            } else {
                uniqueByID[peer.peerID] = peer
            }
        }
        return uniqueByID.values.sorted { lhs, rhs in
            if lhs.readyToPair != rhs.readyToPair {
                return lhs.readyToPair
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.peerID < rhs.peerID
        }
    }

    private func recomputeNearbyPairablePeers() {
        let pairedIDs = Set(pairedPeers.map(\.peerID))
        nearbyPairablePeers = Self.sortNearbyPairablePeers(
            rawDiscoveredLANPeers,
            excludingPairedIDs: pairedIDs,
            localPeerID: localPeerID
        )
    }

    public func safetyWords(for peer: PairedPeerRecord) -> String? {
        guard let identity = loadOrCreateIdentity(),
              let peerPK = peer.publicKeyData else {
            return nil
        }
        return try? ScratchbufSyncBridge.identitySafetyWords(
            pkA: identity.publicKey,
            pkB: peerPK
        )
    }

    public func resetPairingProgress() {
        pairingProgress = .idle
        pairingErrorMessage = nil
    }

    public func dismissRecentlyPairedBanner() {
        recentlyPairedBannerTask?.cancel()
        recentlyPairedBannerTask = nil
        recentlyPairedBanner = nil
    }

    private func showPostPairNotification(peerID: String, peerName: String) {
        recentlyPairedBannerTask?.cancel()
        recentlyPairedBanner = RecentlyPairedBanner(peerID: peerID, peerName: peerName)
        boundStore?.showToast("Paired & synced with \(peerName)")
        recentlyPairedBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled, let self else { return }
            if self.recentlyPairedBanner?.peerID == peerID {
                self.recentlyPairedBanner = nil
            }
        }
    }

    private static func currentUnixMs() -> UInt64 {
        let seconds = Date().timeIntervalSince1970
        guard seconds > 0 else { return 0 }
        return UInt64(seconds * 1000.0)
    }

    private func tickLocalHLC(peerID: String) {
        guard peerID.count == 32 else { return }
        let prev: String? = localHLC.isEmpty ? nil : localHLC
        if let ticked = try? ScratchbufSyncBridge.hlcTick(
            previous: prev,
            nowUnixMs: Self.currentUnixMs(),
            peerID: peerID
        ) {
            localHLC = ticked
        }
    }

    private var isAdvertisingReadyToPair: Bool {
        activePairingPIN != nil && responderPINBytes != nil
    }

    /// Validates a canonical 54-char Hybrid Logical Clock (`{16 lower-hex}-{4 lower-hex}-{32 lower-hex}`).
    /// Returns the original string if valid, or `""` for `nil`, empty, or malformed input.
    nonisolated static func sanitizedHLC(_ raw: String?) -> String {
        guard let raw else { return "" }
        let bytes = Array(raw.utf8)
        guard bytes.count == 54,
              bytes[16] == 0x2D,
              bytes[21] == 0x2D else {
            return ""
        }
        for i in 0..<54 {
            if i == 16 || i == 21 { continue }
            let b = bytes[i]
            let isLowerHex = (b >= 48 && b <= 57) || (b >= 97 && b <= 102)
            if !isLowerHex {
                return ""
            }
        }
        return raw
    }

    /// Strips all ASCII control bytes (`< 0x20` or `== 0x7F`) from a discovered peer display name,
    /// trims whitespace, and truncates to `maxBytes` UTF-8 bytes on a valid scalar boundary.
    nonisolated static func sanitizeDiscoveryName(_ raw: String?, maxBytes: Int = 64) -> String {
        guard let raw else { return "" }
        let stripped = String(raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v >= 0x20 && v != 0x7F
        })
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return truncateUTF8(trimmed, maxBytes: maxBytes)
    }

    /// Truncates `text` to at most `maxBytes` UTF-8 bytes at a valid Unicode scalar boundary.
    nonisolated static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard text.utf8.count > maxBytes else { return text }
        var endIndex = text.startIndex
        var byteCount = 0
        for scalarIndex in text.unicodeScalars.indices {
            let scalarBytes = text.unicodeScalars[scalarIndex].utf8.count
            if byteCount + scalarBytes > maxBytes {
                break
            }
            byteCount += scalarBytes
            endIndex = text.unicodeScalars.index(after: scalarIndex)
        }
        return String(text[..<endIndex])
    }

    public func effectiveDeviceName(preferences: ScratchbufPreferences) -> String {
        let custom = preferences.peerSyncDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return Self.truncateUTF8(custom, maxBytes: 64)
        }
        #if canImport(UIKit)
        let modelName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !modelName.isEmpty {
            return Self.truncateUTF8(modelName, maxBytes: 64)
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
        persistQueue.sync {}
        pairedPeers = storage.loadPeers()
        if !isVVDirty {
            let syncState = storage.loadSyncState()
            localVV = syncState.vv
            localHLC = syncState.hlc
        }
        peerBases = storage.loadPeerBases()

        guard let identity = loadOrCreateIdentity() else {
            status = .error("Could not load device sync identity from Keychain.")
            return
        }
        localPeerID = identity.peerID
        recomputeNearbyPairablePeers()

        reconcileLocalVersionVectorIfNeeded(store: store, identity: identity)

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

    /// Flushes any dirty in-memory version vector + HLC to `sync_state.json` and `sync_vv.json`
    /// synchronously on the serial persistence queue.
    public func flushPendingVersionVector() {
        guard isVVDirty else { return }
        isVVDirty = false
        let vvSnapshot = localVV
        let hlcSnapshot = localHLC
        let localStorage = storage
        persistQueue.sync {
            localStorage.saveSyncState(vv: vvSnapshot, hlc: hlcSnapshot)
        }
    }

    private func flushPendingVersionVectorAsync() {
        guard isVVDirty else { return }
        isVVDirty = false
        let vvSnapshot = localVV
        let hlcSnapshot = localHLC
        let localStorage = storage
        persistQueue.async {
            localStorage.saveSyncState(vv: vvSnapshot, hlc: hlcSnapshot)
        }
    }

    private func persistVersionVectorSync(_ vv: [String: UInt64]) {
        isVVDirty = false
        let hlcSnapshot = localHLC
        let localStorage = storage
        persistQueue.sync {
            localStorage.saveSyncState(vv: vv, hlc: hlcSnapshot)
        }
    }

    private func reconcileLocalVersionVectorIfNeeded(store: ScratchbufStore, identity: SyncKeypair) {
        let currentSHA = Self.normalizedBufferSHA256(store.bufferText)
        let bufferNonEmpty = !store.bufferText.isEmpty

        if localVV.isEmpty && bufferNonEmpty {
            localVV[identity.peerID] = 1
            tickLocalHLC(peerID: identity.peerID)
            persistVersionVectorSync(localVV)
            _ = storage.storeBaseBlob(store.bufferText, pinnedHashes: Set(peerBases.values))
            lastKnownBufferSHA256 = currentSHA
            hasUnsyncedLockedEdit = false
            return
        }

        let changedWhileSuspended = hasUnsyncedLockedEdit
            || (lastKnownBufferSHA256 != nil && lastKnownBufferSHA256 != currentSHA)
        if changedWhileSuspended {
            let next = (localVV[identity.peerID] ?? 0) &+ 1
            localVV[identity.peerID] = max(1, next)
            tickLocalHLC(peerID: identity.peerID)
            persistVersionVectorSync(localVV)
            hasUnsyncedLockedEdit = false
        }

        if bufferNonEmpty && storage.recentAncestors(limit: 1).isEmpty {
            _ = storage.storeBaseBlob(store.bufferText, pinnedHashes: Set(peerBases.values))
        }
        lastKnownBufferSHA256 = currentSHA
    }

    private func ensureVersionVectorSeededBeforeOffer() {
        flushPendingVersionVector()
        guard let store = boundStore, !store.bufferText.isEmpty else { return }
        guard localVV.isEmpty else { return }
        guard let identity = loadOrCreateIdentity() else { return }
        localPeerID = identity.peerID
        localVV[identity.peerID] = 1
        tickLocalHLC(peerID: identity.peerID)
        persistVersionVectorSync(localVV)
        _ = storage.storeBaseBlob(store.bufferText, pinnedHashes: Set(peerBases.values))
        lastKnownBufferSHA256 = Self.normalizedBufferSHA256(store.bufferText)
    }

    /// Immediately cancels all listeners, browsers, active TCP connections, BLE radios/L2CAP streams,
    /// active pairing sessions, and scrubs all in-memory secret keys.
    public func suspendForLock() {
        flushPendingVersionVector()
        if let store = boundStore {
            lastKnownBufferSHA256 = Self.normalizedBufferSHA256(store.bufferText)
        }
        isLockedOrSuspended = true
        debouncedPushTask?.cancel()
        debouncedPushTask = nil
        syncSweepTask?.cancel()
        syncSweepTask = nil
        followUpSyncTask?.cancel()
        followUpSyncTask = nil
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil
        pinTimeoutTask?.cancel()
        pinTimeoutTask = nil
        dismissRecentlyPairedBanner()

        cancelActivePairingInternal()
        stopShowingMyQR()
        stopShowingPairingPIN()
        pairingProgress = .idle

        for entry in activeSyncSessions.values {
            entry.cancel()
        }
        activeSyncSessions.removeAll()
        blePeerIDByPeripheral.removeAll()
        bleAttemptIndexByPeripheral.removeAll()

        lanController?.stop()
        lanController = nil
        listeningPort = nil
        discoveredLANPeerIDs.removeAll()
        rawDiscoveredLANPeers.removeAll()
        nearbyPairablePeers.removeAll()

        #if canImport(CoreBluetooth)
        bleController?.stop()
        bleController = nil
        blePublishedPSM = nil
        #endif

        cachedIdentity?.zeroizePrivateKey()
        cachedIdentity = nil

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

    /// Starts or stops ONLY the Bluetooth LE transport without restarting LAN or dropping active TCP connections.
    public func updateBluetoothEnabled(_ bluetoothEnabled: Bool) {
        #if canImport(CoreBluetooth)
        let peerSyncActive = (boundPreferences?.peerSyncEnabled ?? (lanController != nil))
        if bluetoothEnabled && peerSyncActive && !isLockedOrSuspended {
            startBluetoothTransportIfNeeded()
        } else {
            stopBluetoothTransport()
        }
        #else
        _ = bluetoothEnabled
        #endif
    }

    /// Refreshes the advertised Bonjour/mDNS device name in-place without dropping active LAN connections.
    public func refreshBonjourAdvertisement(deviceName: String) {
        guard !isLockedOrSuspended,
              !localPeerID.isEmpty,
              let lanController else {
            return
        }
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if !trimmed.isEmpty {
            resolvedName = Self.truncateUTF8(trimmed, maxBytes: 64)
        } else if let prefs = boundPreferences {
            resolvedName = effectiveDeviceName(preferences: prefs)
        } else {
            resolvedName = "iPhone"
        }
        let enableBonjour = boundPreferences?.peerSyncMdnsEnabled ?? true
        lanController.updateBonjourService(
            localPeerID: localPeerID,
            deviceName: resolvedName,
            enableBonjourDiscovery: enableBonjour,
            readyToPair: isAdvertisingReadyToPair
        )
    }

    // MARK: - Local Buffer Edit Hook (400ms Debounced Flush + Push)

    public func handleLocalBufferEdit(
        newText: String,
        store: ScratchbufStore,
        preferences: ScratchbufPreferences,
        isPrivacyLocked: Bool = false
    ) {
        boundStore = store
        boundPreferences = preferences
        guard preferences.peerSyncEnabled else { return }
        if isPrivacyLocked || isLockedOrSuspended {
            hasUnsyncedLockedEdit = true
            return
        }
        _ = newText

        guard let identity = loadOrCreateIdentity() else { return }
        localPeerID = identity.peerID
        tickLocalHLC(peerID: identity.peerID)
        if !isVVDirty {
            let next = (localVV[identity.peerID] ?? 0) &+ 1
            localVV[identity.peerID] = max(1, next)
            isVVDirty = true
        }

        debouncedPushTask?.cancel()
        debouncedPushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.isLockedOrSuspended else { return }
            self.flushPendingVersionVectorAsync()
            guard !self.pairedPeers.isEmpty else { return }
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
        if let active = activeSyncSessions.removeValue(forKey: peerID) {
            active.cancel()
        }
        if recentlyPairedBanner?.peerID == peerID {
            dismissRecentlyPairedBanner()
        }
        blePeerIDByPeripheral = blePeerIDByPeripheral.filter { $0.value != peerID }
        keychain.deleteSessionPSK(peerID: peerID)
        pairedPeers.removeAll { $0.peerID == peerID }
        peerBases.removeValue(forKey: peerID)
        storage.savePeers(pairedPeers)
        storage.savePeerBases(peerBases)
        lanController?.updatePairedPeerIDs(Set(pairedPeers.map(\.peerID)))
        recomputeNearbyPairablePeers()
    }

    public func dismissConflictBanner() {
        conflictBannerMessage = nil
        if case .conflict = status {
            status = isListening ? .listening : .offline
        }
    }

    // MARK: - Zero-QR SPAKE2 6-Digit PIN Pairing (Host & Joiner)

    private func ensurePeerSyncEnabledForPairing(
        preferences: ScratchbufPreferences,
        store: ScratchbufStore?
    ) -> SyncKeypair? {
        if let store {
            boundStore = store
        }
        boundPreferences = preferences
        if !preferences.peerSyncEnabled {
            preferences.peerSyncEnabled = true
        }
        if isLockedOrSuspended {
            isLockedOrSuspended = false
        }
        guard let identity = loadOrCreateIdentity() else {
            return nil
        }
        localPeerID = identity.peerID
        if lanController == nil {
            startLANTransport(identity: identity, preferences: preferences)
        }
        if status == .offline {
            status = .listening
        }
        return identity
    }

    private func updateBonjourPairFlagAdvertisement() {
        guard !isLockedOrSuspended,
              !localPeerID.isEmpty,
              let lanController else {
            return
        }
        let deviceName = boundPreferences.map { effectiveDeviceName(preferences: $0) } ?? "iPhone"
        let enableBonjour = boundPreferences?.peerSyncMdnsEnabled ?? true
        lanController.updateBonjourService(
            localPeerID: localPeerID,
            deviceName: deviceName,
            enableBonjourDiscovery: enableBonjour,
            readyToPair: isAdvertisingReadyToPair
        )
    }

    /// Host PIN pairing: auto-enables LAN if needed, generates a single-use 6-digit CSPRNG PIN,
    /// starts the 120s expiry timer, and advertises `pair=1` in Bonjour TXT until consumed/expired/closed.
    public func startShowingPairingPIN(
        preferences: ScratchbufPreferences,
        store: ScratchbufStore? = nil
    ) {
        pairingErrorMessage = nil
        pairingProgress = .idle
        cancelActivePairingInternal()

        guard ensurePeerSyncEnabledForPairing(preferences: preferences, store: store) != nil else {
            let msg = "Could not load local sync identity."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }

        do {
            let pin = try ScratchbufSyncBridge.generatePairingPIN()
            ScratchbufSyncBridge.zeroizeOptional(&responderPINBytes)
            responderPINBytes = Data(pin.utf8)
            activePairingPIN = pin
            let expiresDate = Date().addingTimeInterval(120)
            activePairingPINExpiresAt = expiresDate
            responderPINExpiresUptime = ProcessInfo.processInfo.systemUptime + 120.0
            responderPINFailures = 0
            updateBonjourPairFlagAdvertisement()

            pinTimeoutTask?.cancel()
            pinTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self else { return }
                self.expirePairingPIN()
            }
        } catch {
            pairingErrorMessage = error.localizedDescription
            pairingProgress = .failed(message: error.localizedDescription)
        }
    }

    private func expirePairingPIN() {
        ScratchbufSyncBridge.zeroizeOptional(&responderPINBytes)
        activePairingPIN = nil
        activePairingPINExpiresAt = nil
        responderPINExpiresUptime = nil
        responderPINFailures = 0
        pinTimeoutTask?.cancel()
        pinTimeoutTask = nil
        updateBonjourPairFlagAdvertisement()
        if pairingProgress == .idle {
            let msg = "Pairing code expired — tap New Code to try again."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
        }
    }

    private func consumeActivePairingPINOnSuccess() {
        ScratchbufSyncBridge.zeroizeOptional(&responderPINBytes)
        activePairingPIN = nil
        activePairingPINExpiresAt = nil
        responderPINExpiresUptime = nil
        responderPINFailures = 0
        pinTimeoutTask?.cancel()
        pinTimeoutTask = nil
        updateBonjourPairFlagAdvertisement()
    }

    private func recordResponderPINFailure() {
        responderPINFailures += 1
        if responderPINFailures >= Self.maxResponderPairFailures {
            stopShowingPairingPIN()
            let msg = "Too many incorrect code attempts. Generate a new code."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
        } else {
            pairingProgress = .idle
        }
    }

    /// Immediately clears & zeroizes the active Host PIN, cancels the timer, and removes `pair=1` from Bonjour TXT.
    public func stopShowingPairingPIN() {
        ScratchbufSyncBridge.zeroizeOptional(&responderPINBytes)
        activePairingPIN = nil
        activePairingPINExpiresAt = nil
        responderPINExpiresUptime = nil
        responderPINFailures = 0
        pinTimeoutTask?.cancel()
        pinTimeoutTask = nil
        updateBonjourPairFlagAdvertisement()
    }

    /// Joiner PIN pairing over Bonjour Nearby Discovery (`_scratchbuf._tcp`).
    public func pairWithNearbyPeer(
        _ peer: NearbyPairablePeer,
        pin: String,
        preferences: ScratchbufPreferences,
        store: ScratchbufStore? = nil
    ) {
        let cleanedPIN = pin.filter(\.isASCII).filter(\.isNumber)
        guard cleanedPIN.count == ScratchSyncConstants.pinLength else {
            let msg = "Enter the 6-digit code shown on \(peer.name)."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }
        guard let identity = ensurePeerSyncEnabledForPairing(preferences: preferences, store: store) else {
            let msg = "Could not load device sync identity."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }
        cancelActivePairingInternal()
        pairingErrorMessage = nil
        isPairingInProgress = true
        pairingProgress = .connecting

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInitiatorPakePairing(
                targetName: peer.name,
                nearbyPeerID: peer.peerID,
                directEndpoint: nil,
                pin: cleanedPIN,
                identity: identity
            )
        }
    }

    /// Joiner PIN pairing to an explicit direct `host:port` (Tailscale / WireGuard / LAN IP).
    public func pairWithDirectEndpoint(
        _ endpoint: String,
        pin: String,
        preferences: ScratchbufPreferences,
        store: ScratchbufStore? = nil
    ) {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedEndpoint = LANTransportController.parseHostPort(trimmedEndpoint) else {
            let msg = "Enter host:port or [ipv6]:port (for example 100.64.0.10:41820)."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }
        let cleanedPIN = pin.filter(\.isASCII).filter(\.isNumber)
        guard cleanedPIN.count == ScratchSyncConstants.pinLength else {
            let msg = "Enter the 6-digit pairing code."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }
        guard let identity = ensurePeerSyncEnabledForPairing(preferences: preferences, store: store) else {
            let msg = "Could not load device sync identity."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }
        cancelActivePairingInternal()
        pairingErrorMessage = nil
        isPairingInProgress = true
        pairingProgress = .connecting

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInitiatorPakePairing(
                targetName: parsedEndpoint.host,
                nearbyPeerID: nil,
                directEndpoint: trimmedEndpoint,
                pin: cleanedPIN,
                identity: identity
            )
        }
    }

    private func formatActionablePairingError(_ error: Error, targetName: String, isPINMode: Bool) -> String {
        if let syncErr = error as? ScratchSyncError {
            if isPINMode && (syncErr == .cryptoFailure || syncErr == .wireFormat) {
                return "Incorrect 6-digit code or pairing was cancelled on \(targetName). Check the code and try again."
            }
            return syncErr.localizedDescription
        }
        if let transportErr = error as? TransportChannelError {
            switch transportErr {
            case .timedOut, .connectionFailed:
                return "Couldn't connect to \(targetName). Make sure both devices are on the same Wi-Fi, allow port 41820 in your firewall, or enable Bluetooth."
            case .closed:
                return isPINMode
                    ? "Connection closed by \(targetName). Check that the 6-digit code matches and is still open."
                    : "Couldn't connect to \(targetName). Make sure both devices are on the same Wi-Fi, allow port 41820 in your firewall, or enable Bluetooth."
            case .invalidEndpoint(let ep):
                return "Invalid address \"\(ep)\". Use host:port (for example 100.64.0.10:41820)."
            }
        }
        return error.localizedDescription
    }

    private func persistPairedPeer(
        creds: FinalizedPairCredentials,
        peerName: String,
        endpoints: [String],
        bleHint: String?
    ) throws -> PairedPeerRecord {
        guard keychain.saveSessionPSK(creds.sessionPSK, peerID: creds.peerID) else {
            throw ScratchSyncError.cryptoFailure
        }
        let nowUnix = UInt64(max(0, Date().timeIntervalSince1970))
        let pubBase64 = creds.remotePublicKey.base64EncodedString()
        let savedRecord: PairedPeerRecord
        if let existingIdx = pairedPeers.firstIndex(where: { $0.peerID == creds.peerID }) {
            if !peerName.isEmpty && peerName != "New Paired Device" {
                pairedPeers[existingIdx].name = peerName
            }
            pairedPeers[existingIdx].lastSeenUnix = nowUnix
            for ep in endpoints where !pairedPeers[existingIdx].endpoints.contains(ep) {
                pairedPeers[existingIdx].endpoints.append(ep)
            }
            if let bleHint {
                pairedPeers[existingIdx].bleHint = bleHint
            }
            savedRecord = pairedPeers[existingIdx]
        } else {
            let record = PairedPeerRecord(
                peerID: creds.peerID,
                name: peerName.isEmpty ? "New Paired Device" : peerName,
                publicKeyBase64: pubBase64,
                endpoints: endpoints,
                bleHint: bleHint,
                lastSeenUnix: nowUnix,
                createdUnix: nowUnix
            )
            pairedPeers.append(record)
            savedRecord = record
        }
        storage.savePeers(pairedPeers)
        lanController?.updatePairedPeerIDs(Set(pairedPeers.map(\.peerID)))
        recomputeNearbyPairablePeers()
        return savedRecord
    }

    private func runImmediatePostPairSync(peer: PairedPeerRecord, identity: SyncKeypair) async -> String {
        pairingProgress = .syncing
        activePairingPeerIDForSyncNotify = peer.peerID
        defer {
            if activePairingPeerIDForSyncNotify == peer.peerID {
                activePairingPeerIDForSyncNotify = nil
            }
        }
        let outcome = await syncSinglePeer(peer: peer, identity: identity)
        if case .success = outcome {
            let now = Date()
            lastSyncedAt = now
            if case .conflict = status {
                // Keep saved-copy notice visible.
            } else {
                status = .synced(now)
            }
        }
        return pairedPeers.first(where: { $0.peerID == peer.peerID })?.name ?? peer.name
    }

    private func waitBrieflyForResponderPostPairSync(peer: PairedPeerRecord, identity: SyncKeypair) async -> String {
        pairingProgress = .syncing
        activePairingPeerIDForSyncNotify = peer.peerID
        defer {
            if activePairingPeerIDForSyncNotify == peer.peerID {
                activePairingPeerIDForSyncNotify = nil
            }
        }
        let didOutboundSync: Bool
        if discoveredLANPeerIDs.contains(peer.peerID),
           case .success = await syncSinglePeer(peer: peer, identity: identity) {
            didOutboundSync = true
        } else {
            didOutboundSync = false
        }
        if !didOutboundSync {
            var steps = 0
            while steps < 25 && !Task.isCancelled && !isLockedOrSuspended {
                steps += 1
                if case .succeeded(_, let succeededID) = pairingProgress, succeededID == peer.peerID {
                    break
                }
                if let updated = pairedPeers.first(where: { $0.peerID == peer.peerID }),
                   updated.name != "New Paired Device" {
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        return pairedPeers.first(where: { $0.peerID == peer.peerID })?.name ?? peer.name
    }

    private func runInitiatorPakePairing(
        targetName: String,
        nearbyPeerID: String?,
        directEndpoint: String?,
        pin: String,
        identity: SyncKeypair
    ) async {
        var openedChannel: TCPFramedChannel?
        var pairSession: ScratchPairSession?
        var pakeSession: ScratchPakeSession?
        defer {
            pakeSession?.close()
            pairSession?.close()
            openedChannel?.close()
            isPairingInProgress = false
        }

        do {
            let channel: TCPFramedChannel
            if let nearbyPeerID, let lan = lanController {
                channel = try await lan.dialDiscoveredPeer(peerID: nearbyPeerID)
            } else if let directEndpoint {
                let lan = lanController ?? LANTransportController(
                    onListeningPort: { _ in },
                    onInboundConnection: { _ in },
                    onDiscoveredPeersUpdated: { _, _ in }
                )
                channel = try await lan.dialDirectEndpoint(directEndpoint)
            } else {
                throw TransportChannelError.connectionFailed("Peer is no longer visible on Wi-Fi.")
            }
            openedChannel = channel

            pairingProgress = .securing

            // 1. RFC 9382 SPAKE2 exchange (33-byte `0x03 || pA` / `0x03 || pB`)
            let pake = try ScratchPakeSession(initiatorPIN: pin)
            pakeSession = pake
            try await channel.writeOuterFrame(pake.localMessage, isHandshake: true)
            let peerPakeMsg = try await channel.readOuterFrame(isHandshake: true)
            var pakeResult = try pake.finishInitiator(peerMsg33: peerPakeMsg)
            defer { ScratchbufSyncBridge.zeroize(&pakeResult.pakePSK) }
            pake.close()

            // 2. PAKE-bound Noise_XXpsk3 handshake
            let session = try ScratchPairSession(
                pakeInitiatorPrivateKey: identity.privateKey,
                pakePSK: pakeResult.pakePSK,
                prologue: pakeResult.prologue
            )
            pairSession = session
            ScratchbufSyncBridge.zeroize(&pakeResult.pakePSK)

            let msg1 = try session.writeHandshake()
            try await channel.writeOuterFrame(msg1, isHandshake: true)
            let msg2 = try await channel.readOuterFrame(isHandshake: true)
            try session.readHandshake(msg2)
            let msg3 = try session.writeHandshake()
            try await channel.writeOuterFrame(msg3, isHandshake: true)
            guard session.isHandshakeDone else {
                throw ScratchSyncError.cryptoFailure
            }

            // 3. Encrypted PAIR_NONCE exchange
            let nonceCipher = try session.encryptFrame(msgType: .pairNonce)
            try await channel.writeOuterFrame(nonceCipher, isHandshake: false)
            let remoteNonceCipher = try await channel.readOuterFrame(isHandshake: false)
            let remoteNonceFrame = try session.decryptFrame(remoteNonceCipher)
            guard remoteNonceFrame.msgType == .pairNonce else {
                throw ScratchSyncError.wireFormat
            }

            // 4. Mandatory Hybrid PQ ML-KEM-1024 exchange (`PAIR_PQ_EK` -> `PAIR_PQ_CT`)
            let pqEK = try session.buildPQEKFrame()
            try await channel.writeOuterFrame(pqEK, isHandshake: false)
            let pqCT = try await channel.readOuterFrame(isHandshake: false)
            try session.processPQCTFrame(pqCT)

            // 5. Auto PAIR_CONFIRM (PIN proof already authenticated the session)
            let confirmCipher = try session.encryptFrame(msgType: .pairConfirm)
            try await channel.writeOuterFrame(confirmCipher, isHandshake: false)
            let peerConfirmCipher = try await channel.readOuterFrame(isHandshake: false, timeoutSeconds: 120.0)
            let decodedConfirm = try session.decryptFrame(peerConfirmCipher)
            guard decodedConfirm.msgType == .pairConfirm else {
                throw ScratchSyncError.wireFormat
            }

            // 6. Finalize hybrid X25519 ∧ ML-KEM-1024 session_psk
            var creds = try session.finalizeCredentials()
            defer { creds.zeroizeSecrets() }
            guard creds.peerID != identity.peerID else {
                throw ScratchSyncError.invalidArgument
            }

            let savedPeer = try persistPairedPeer(
                creds: creds,
                peerName: targetName,
                endpoints: directEndpoint.map { [$0] } ?? [],
                bleHint: nil
            )
            session.close()
            pairSession = nil
            channel.close()
            openedChannel = nil

            let resolvedName = await runImmediatePostPairSync(peer: savedPeer, identity: identity)
            pairingProgress = .succeeded(peerName: resolvedName, peerID: creds.peerID)
            showPostPairNotification(peerID: creds.peerID, peerName: resolvedName)
        } catch {
            let msg = formatActionablePairingError(error, targetName: targetName, isPINMode: true)
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
        }
    }

    // MARK: - Show My QR Code (iOS as Pairing Responder)

    public func startShowingMyQR(
        preferences: ScratchbufPreferences,
        store: ScratchbufStore? = nil
    ) {
        if let store {
            boundStore = store
        }
        guard !isLockedOrSuspended, preferences.peerSyncEnabled else {
            return
        }
        cancelActivePairingInternal()
        isGeneratingLocalQR = true
        defer { isGeneratingLocalQR = false }

        pairingErrorMessage = nil
        pairingProgress = .idle
        guard let identity = loadOrCreateIdentity() else {
            pairingErrorMessage = "Could not load local sync identity."
            return
        }
        localPeerID = identity.peerID

        if lanController == nil {
            startLANTransport(identity: identity, preferences: preferences)
        }

        do {
            let ephemeralPSK = try ScratchbufSyncBridge.randomBytes32()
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

            ScratchbufSyncBridge.zeroizeOptional(&responderQRPSK)
            responderQRPSK = ephemeralPSK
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
                self.expireLocalQR()
            }
        } catch {
            pairingErrorMessage = error.localizedDescription
        }
    }

    private func expireLocalQR() {
        ScratchbufSyncBridge.zeroizeOptional(&responderQRPSK)
        responderQRExpiresUptime = nil
        responderPairFailures = 0
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil
        if pendingPairingConfirmation == nil {
            pairingErrorMessage = "QR code expired — tap Regenerate"
        }
    }

    public func stopShowingMyQR() {
        ScratchbufSyncBridge.zeroizeOptional(&responderQRPSK)
        responderQRExpiresUptime = nil
        responderPairFailures = 0
        localPairingQR = nil
        isGeneratingLocalQR = false
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil
        if activePairingContext?.isResponder == true {
            cancelActivePairingInternal()
        }
    }

    // MARK: - Scan / Paste Pairing URI (iOS as Pairing Initiator)

    public func startPairingWithURI(
        _ rawURI: String,
        fromCameraQR: Bool = false,
        preferences: ScratchbufPreferences,
        store: ScratchbufStore? = nil
    ) {
        pairingErrorMessage = nil
        cancelActivePairingInternal()

        var parsed: PairingURIInfo
        do {
            parsed = try ScratchbufSyncBridge.parsePairingURI(rawURI)
        } catch {
            let msg = error.localizedDescription
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }

        let nowUnix = UInt64(max(0, Date().timeIntervalSince1970))
        if parsed.expiresUnix < nowUnix {
            parsed.zeroizeSecrets()
            let msg = ScratchSyncError.handshakeExpired.localizedDescription
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }

        guard let identity = ensurePeerSyncEnabledForPairing(preferences: preferences, store: store) else {
            parsed.zeroizeSecrets()
            let msg = "Could not load device sync identity."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }

        if parsed.peerID == identity.peerID {
            parsed.zeroizeSecrets()
            let msg = "Cannot pair a device with itself."
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
            return
        }

        isPairingInProgress = true
        pairingProgress = .connecting
        let parsedBox = MutablePairingURIBox(parsed)
        Task { @MainActor [weak self] in
            guard let self else {
                parsedBox.info.zeroizeSecrets()
                return
            }
            await self.runInitiatorPairingHandshake(
                box: parsedBox,
                fromCameraQR: fromCameraQR,
                identity: identity
            )
        }
    }

    public func confirmActivePairing() {
        guard !isPairingInProgress,
              let context = activePairingContext,
              let pending = pendingPairingConfirmation,
              let identity = loadOrCreateIdentity() else {
            return
        }
        isPairingInProgress = true
        pairingErrorMessage = nil
        pairingProgress = .securing

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isPairingInProgress = false
            }
            do {
                let confirmCipher = try context.session.encryptFrame(msgType: .pairConfirm)
                try await context.channel.writeOuterFrame(confirmCipher, isHandshake: false)
                let confirmTimeout = context.remainingConfirmTimeoutSeconds()
                let peerConfirmCipher = try await context.channel.readOuterFrame(
                    isHandshake: false,
                    timeoutSeconds: confirmTimeout
                )
                let decoded = try context.session.decryptFrame(peerConfirmCipher)
                guard decoded.msgType == .pairConfirm else {
                    throw ScratchSyncError.wireFormat
                }

                var creds = try context.session.finalizeCredentials()
                defer { creds.zeroizeSecrets() }

                let savedPeer = try self.persistPairedPeer(
                    creds: creds,
                    peerName: pending.peerName,
                    endpoints: pending.endpoints,
                    bleHint: pending.bleHint
                )

                context.teardown()
                self.activePairingContext = nil
                self.pendingPairingConfirmation = nil
                self.stopShowingMyQR()

                let resolvedName = await self.runImmediatePostPairSync(peer: savedPeer, identity: identity)
                self.pairingProgress = .succeeded(peerName: resolvedName, peerID: creds.peerID)
                self.showPostPairNotification(peerID: creds.peerID, peerName: resolvedName)
            } catch {
                self.cancelActivePairingInternal()
                if context.isResponder {
                    self.recordResponderPairingFailure()
                }
                let msg = self.formatActionablePairingError(error, targetName: pending.peerName, isPINMode: false)
                self.pairingErrorMessage = msg
                self.pairingProgress = .failed(message: msg)
            }
        }
    }

    public func cancelActivePairing() {
        cancelActivePairingInternal()
        pairingErrorMessage = nil
        pairingProgress = .idle
    }

    private func cancelActivePairingInternal() {
        activePairingContext?.teardown()
        activePairingContext = nil
        pendingPairingConfirmation = nil
        isPairingInProgress = false
    }

    private func runInitiatorPairingHandshake(
        box: MutablePairingURIBox,
        fromCameraQR: Bool,
        identity: SyncKeypair
    ) async {
        var openedChannel: TCPFramedChannel?
        var pairSession: ScratchPairSession?
        var handedOff = false
        let targetName = box.info.deviceName
        defer {
            box.info.zeroizeSecrets()
            if !handedOff {
                pairSession?.close()
                openedChannel?.close()
            }
        }

        guard !isLockedOrSuspended else {
            isPairingInProgress = false
            return
        }

        do {
            let channel = try await openPairingChannel(for: box.info)
            openedChannel = channel
            pairingProgress = .securing

            let session = try ScratchPairSession(
                initiatorLocalPrivateKey: identity.privateKey,
                localPublicKey: identity.publicKey,
                expectedRemotePublicKey: box.info.publicKey,
                qrPSK: box.info.qrPSK
            )
            pairSession = session
            // Zeroize qrPSK immediately (unique owner inside box) now that `ScratchPairSession` has absorbed it.
            box.info.zeroizeSecrets()

            // XXpsk3 3-message handshake
            let msg1 = try session.writeHandshake()
            try await channel.writeOuterFrame(msg1, isHandshake: true)

            let msg2 = try await channel.readOuterFrame(isHandshake: true)
            try session.readHandshake(msg2)

            let msg3 = try session.writeHandshake()
            try await channel.writeOuterFrame(msg3, isHandshake: true)

            guard session.isHandshakeDone else {
                throw ScratchSyncError.cryptoFailure
            }

            // Exchange encrypted PairNonce frames before PQ KEM
            let nonceCipher = try session.encryptFrame(msgType: .pairNonce)
            try await channel.writeOuterFrame(nonceCipher, isHandshake: false)

            let remoteNonceCipher = try await channel.readOuterFrame(isHandshake: false)
            let remoteNonceFrame = try session.decryptFrame(remoteNonceCipher)
            guard remoteNonceFrame.msgType == .pairNonce else {
                throw ScratchSyncError.wireFormat
            }

            // Mandatory Hybrid PQ ML-KEM-1024 exchange (`PAIR_PQ_EK` -> `PAIR_PQ_CT`)
            let pqEK = try session.buildPQEKFrame()
            try await channel.writeOuterFrame(pqEK, isHandshake: false)
            let pqCT = try await channel.readOuterFrame(isHandshake: false)
            try session.processPQCTFrame(pqCT)

            let remainingTTL = max(
                15.0,
                min(120.0, TimeInterval(box.info.expiresUnix) - Date().timeIntervalSince1970)
            )

            if fromCameraQR {
                // One-Scan Camera QR: auto-confirm immediately (zero extra taps after scanning!)
                let confirmCipher = try session.encryptFrame(msgType: .pairConfirm)
                try await channel.writeOuterFrame(confirmCipher, isHandshake: false)
                let peerConfirmCipher = try await channel.readOuterFrame(
                    isHandshake: false,
                    timeoutSeconds: remainingTTL
                )
                let decodedConfirm = try session.decryptFrame(peerConfirmCipher)
                guard decodedConfirm.msgType == .pairConfirm else {
                    throw ScratchSyncError.wireFormat
                }

                var creds = try session.finalizeCredentials()
                defer { creds.zeroizeSecrets() }

                let savedPeer = try persistPairedPeer(
                    creds: creds,
                    peerName: box.info.deviceName,
                    endpoints: box.info.endpoints,
                    bleHint: box.info.bleHint
                )
                session.close()
                pairSession = nil
                channel.close()
                openedChannel = nil

                let resolvedName = await runImmediatePostPairSync(peer: savedPeer, identity: identity)
                pairingProgress = .succeeded(peerName: resolvedName, peerID: creds.peerID)
                isPairingInProgress = false
                showPostPairNotification(peerID: creds.peerID, peerName: resolvedName)
            } else {
                // Manual URI paste retains interactive 6-word SAS verification
                let sasWords = try session.sasWords()
                guard sasWords.count == 6 else {
                    throw ScratchSyncError.cryptoFailure
                }

                let expiresUptime = ProcessInfo.processInfo.systemUptime + remainingTTL
                activePairingContext = ActivePairingContext(
                    session: session,
                    channel: channel,
                    peerName: box.info.deviceName,
                    endpoints: box.info.endpoints,
                    bleHint: box.info.bleHint,
                    isResponder: false,
                    expiresUptime: expiresUptime
                )
                handedOff = true
                pendingPairingConfirmation = PendingPairingConfirmation(
                    peerID: box.info.peerID,
                    peerName: box.info.deviceName,
                    sasWords: sasWords,
                    endpoints: box.info.endpoints,
                    bleHint: box.info.bleHint,
                    isResponder: false
                )
                pairingProgress = .idle
                isPairingInProgress = false
            }
        } catch {
            isPairingInProgress = false
            let msg = formatActionablePairingError(error, targetName: targetName, isPINMode: false)
            pairingErrorMessage = msg
            pairingProgress = .failed(message: msg)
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
            onDiscoveredPeersUpdated: { _, _ in }
        )
        var lastError: Error = TransportChannelError.connectionFailed(
            "Could not reach \(parsed.deviceName)."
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
            onDiscoveredPeersUpdated: { [weak self] discoveredPeers, metadata in
                Task { @MainActor [weak self] in
                    guard let self, !self.isLockedOrSuspended else { return }
                    let previous = self.discoveredLANPeerIDs
                    self.discoveredLANPeerIDs = discoveredPeers
                    self.rawDiscoveredLANPeers = metadata
                    self.recomputeNearbyPairablePeers()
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
            pairedPeerIDs: Set(pairedPeers.map(\.peerID)),
            readyToPair: isAdvertisingReadyToPair
        )
    }

    private func updateBluetoothTransport(preferences: ScratchbufPreferences) {
        #if canImport(CoreBluetooth)
        if preferences.peerSyncEnabled && preferences.peerSyncBluetoothEnabled && !isLockedOrSuspended {
            startBluetoothTransportIfNeeded()
        } else {
            stopBluetoothTransport()
        }
        #else
        _ = preferences
        #endif
    }

    #if canImport(CoreBluetooth)
    private func startBluetoothTransportIfNeeded() {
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
            onOutboundChannel: { [weak self] channel, peripheralID, psm in
                Task { @MainActor [weak self] in
                    guard let self else {
                        channel.close()
                        return
                    }
                    await self.handleOutboundBLEChannel(channel, peripheralID: peripheralID, psm: psm)
                }
            }
        )
        bleController = controller
        controller.start()
    }

    private func stopBluetoothTransport() {
        bleController?.stop()
        bleController = nil
        blePublishedPSM = nil
        blePeerIDByPeripheral.removeAll()
        bleAttemptIndexByPeripheral.removeAll()
    }
    #endif

    // MARK: - Inbound Connection Dispatcher (33B SPAKE2 PIN vs 48B XXpsk3 QR vs 96B IKpsk2 Sync)

    private func handleInboundChannel(_ channel: any FramedByteChannel) async {
        guard !isLockedOrSuspended,
              boundPreferences?.peerSyncEnabled == true,
              let identity = loadOrCreateIdentity() else {
            channel.close()
            return
        }

        do {
            let firstFrame = try await channel.readOuterFrame(isHandshake: true)
            if firstFrame.count == ScratchSyncConstants.pakeMsgLength
                && firstFrame.first == ScratchSyncConstants.pakeFrameTag {
                await handleInboundPakePairing(peerMsg33: firstFrame, channel: channel, identity: identity)
            } else if firstFrame.count == ScratchSyncConstants.xxpsk3Msg1Length {
                await handleInboundPairing(msg1: firstFrame, channel: channel, identity: identity)
            } else if firstFrame.count == ScratchSyncConstants.ikpsk2Msg1Length {
                await handleInboundSync(msg1: firstFrame, channel: channel, identity: identity)
            } else {
                channel.close()
            }
        } catch {
            channel.close()
        }
    }

    private func handleInboundPakePairing(
        peerMsg33: Data,
        channel: any FramedByteChannel,
        identity: SyncKeypair
    ) async {
        guard let pinData = responderPINBytes,
              let expiresUptime = responderPINExpiresUptime,
              !isHandlingInboundPake,
              activePairingContext == nil else {
            channel.close()
            return
        }
        guard ProcessInfo.processInfo.systemUptime <= expiresUptime else {
            expirePairingPIN()
            channel.close()
            return
        }

        isHandlingInboundPake = true
        isPairingInProgress = true
        pairingProgress = .securing

        var pakeSession: ScratchPakeSession?
        var pairSession: ScratchPairSession?
        var didAuthenticateMsg3 = false
        defer {
            pakeSession?.close()
            pairSession?.close()
            channel.close()
            isHandlingInboundPake = false
            isPairingInProgress = false
        }

        do {
            let pinString = String(decoding: pinData, as: UTF8.self)
            let pake = try ScratchPakeSession(responderPIN: pinString, peerMsg33: peerMsg33)
            pakeSession = pake
            try await channel.writeOuterFrame(pake.localMessage, isHandshake: true)

            var pakeResult = try pake.finishResponder()
            defer { ScratchbufSyncBridge.zeroize(&pakeResult.pakePSK) }
            pake.close()

            let session = try ScratchPairSession(
                pakeResponderPrivateKey: identity.privateKey,
                pakePSK: pakeResult.pakePSK,
                prologue: pakeResult.prologue
            )
            pairSession = session
            ScratchbufSyncBridge.zeroize(&pakeResult.pakePSK)

            // 3-message PAKE-bound XXpsk3 handshake
            let msg1 = try await channel.readOuterFrame(isHandshake: true)
            try session.readHandshake(msg1)
            let msg2 = try session.writeHandshake()
            try await channel.writeOuterFrame(msg2, isHandshake: true)
            let msg3 = try await channel.readOuterFrame(isHandshake: true)
            try session.readHandshake(msg3)
            guard session.isHandshakeDone else {
                throw ScratchSyncError.cryptoFailure
            }

            // CRITICAL: Single-use PIN consumption STRICTLY AFTER XXpsk3 msg3 succeeds!
            didAuthenticateMsg3 = true
            channel.markAuthenticated()
            consumeActivePairingPINOnSuccess()

            // Encrypted PAIR_NONCE exchange
            let remoteNonceCipher = try await channel.readOuterFrame(isHandshake: false)
            let remoteNonceFrame = try session.decryptFrame(remoteNonceCipher)
            guard remoteNonceFrame.msgType == .pairNonce else {
                throw ScratchSyncError.wireFormat
            }
            let localNonceCipher = try session.encryptFrame(msgType: .pairNonce)
            try await channel.writeOuterFrame(localNonceCipher, isHandshake: false)

            // Mandatory Hybrid PQ ML-KEM-1024 exchange (`PAIR_PQ_EK` -> `PAIR_PQ_CT`)
            let pqEK = try await channel.readOuterFrame(isHandshake: false)
            let pqCT = try session.processPQEKAndBuildCTFrame(pqEK)
            try await channel.writeOuterFrame(pqCT, isHandshake: false)

            // Auto PAIR_CONFIRM (up to remaining 120s TTL)
            let localConfirm = try session.encryptFrame(msgType: .pairConfirm)
            try await channel.writeOuterFrame(localConfirm, isHandshake: false)
            let peerConfirmCipher = try await channel.readOuterFrame(isHandshake: false, timeoutSeconds: 120.0)
            let peerConfirm = try session.decryptFrame(peerConfirmCipher)
            guard peerConfirm.msgType == .pairConfirm else {
                throw ScratchSyncError.wireFormat
            }

            var creds = try session.finalizeCredentials()
            defer { creds.zeroizeSecrets() }
            guard creds.peerID != identity.peerID else {
                throw ScratchSyncError.invalidArgument
            }

            let savedPeer = try persistPairedPeer(
                creds: creds,
                peerName: "New Paired Device",
                endpoints: [],
                bleHint: nil
            )
            session.close()
            pairSession = nil
            channel.close()

            let resolvedName = await waitBrieflyForResponderPostPairSync(peer: savedPeer, identity: identity)
            pairingProgress = .succeeded(peerName: resolvedName, peerID: creds.peerID)
            showPostPairNotification(peerID: creds.peerID, peerName: resolvedName)
        } catch {
            if !didAuthenticateMsg3 {
                recordResponderPINFailure()
            } else {
                let msg = formatActionablePairingError(error, targetName: "other device", isPINMode: true)
                pairingErrorMessage = msg
                pairingProgress = .failed(message: msg)
            }
        }
    }

    private func recordResponderPairingFailure() {
        responderPairFailures += 1
        if responderPairFailures >= Self.maxResponderPairFailures {
            stopShowingMyQR()
            pairingErrorMessage = ScratchSyncError.tooManyAttempts.localizedDescription
        }
    }

    private func makeResponderPairSession(identity: SyncKeypair) throws -> ScratchPairSession? {
        guard let qrPSK = responderQRPSK else { return nil }
        return try ScratchPairSession(
            responderLocalPrivateKey: identity.privateKey,
            localPublicKey: identity.publicKey,
            qrPSK: qrPSK
        )
    }

    private func handleInboundPairing(
        msg1: Data,
        channel: any FramedByteChannel,
        identity: SyncKeypair
    ) async {
        guard responderQRPSK != nil,
              let expiresUptime = responderQRExpiresUptime,
              activePairingContext == nil else {
            channel.close()
            return
        }
        guard ProcessInfo.processInfo.systemUptime <= expiresUptime else {
            expireLocalQR()
            channel.close()
            return
        }

        var createdSession: ScratchPairSession?
        do {
            guard let pairSession = try makeResponderPairSession(identity: identity) else {
                channel.close()
                return
            }
            createdSession = pairSession
            pairingProgress = .securing
            isPairingInProgress = true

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

            // Mandatory Hybrid PQ ML-KEM-1024 exchange (`PAIR_PQ_EK` -> `PAIR_PQ_CT`)
            let pqEK = try await channel.readOuterFrame(isHandshake: false)
            let pqCT = try pairSession.processPQEKAndBuildCTFrame(pqEK)
            try await channel.writeOuterFrame(pqCT, isHandshake: false)

            let sasWords = try pairSession.sasWords()
            guard sasWords.count == 6 else {
                throw ScratchSyncError.cryptoFailure
            }

            channel.markAuthenticated()
            let remainingTTL = max(15.0, min(120.0, expiresUptime - ProcessInfo.processInfo.systemUptime))
            ScratchbufSyncBridge.zeroizeOptional(&responderQRPSK)
            responderQRExpiresUptime = nil
            pairingTimeoutTask?.cancel()
            pairingTimeoutTask = nil

            let ctx = ActivePairingContext(
                session: pairSession,
                channel: channel,
                peerName: "New Paired Device",
                endpoints: [],
                bleHint: nil,
                isResponder: true,
                expiresUptime: ProcessInfo.processInfo.systemUptime + remainingTTL
            )
            activePairingContext = ctx
            // Display 6 SAS words while auto-sending Responder PAIR_CONFIRM & waiting up to 120s
            // (instant for One-Scan Camera QR; stays visible for manual-paste peers!).
            pendingPairingConfirmation = PendingPairingConfirmation(
                peerID: "pending",
                peerName: "New Paired Device",
                sasWords: sasWords,
                endpoints: [],
                bleHint: nil,
                isResponder: true
            )

            let localConfirm = try pairSession.encryptFrame(msgType: .pairConfirm)
            try await channel.writeOuterFrame(localConfirm, isHandshake: false)

            let peerConfirmCipher = try await channel.readOuterFrame(
                isHandshake: false,
                timeoutSeconds: remainingTTL
            )
            let decodedConfirm = try pairSession.decryptFrame(peerConfirmCipher)
            guard decodedConfirm.msgType == .pairConfirm else {
                throw ScratchSyncError.wireFormat
            }

            var creds = try pairSession.finalizeCredentials()
            defer { creds.zeroizeSecrets() }

            let savedPeer = try persistPairedPeer(
                creds: creds,
                peerName: "New Paired Device",
                endpoints: [],
                bleHint: nil
            )

            ctx.teardown()
            activePairingContext = nil
            pendingPairingConfirmation = nil
            stopShowingMyQR()
            isPairingInProgress = false

            let resolvedName = await waitBrieflyForResponderPostPairSync(peer: savedPeer, identity: identity)
            pairingProgress = .succeeded(peerName: resolvedName, peerID: creds.peerID)
            showPostPairNotification(peerID: creds.peerID, peerName: resolvedName)
        } catch {
            createdSession?.close()
            channel.close()
            if activePairingContext?.isResponder == true {
                activePairingContext = nil
                pendingPairingConfirmation = nil
            }
            isPairingInProgress = false
            recordResponderPairingFailure()
            if pairingErrorMessage == nil {
                let msg = formatActionablePairingError(error, targetName: "other device", isPINMode: false)
                pairingErrorMessage = msg
                pairingProgress = .failed(message: msg)
            }
        }
    }

    // MARK: - Sync Sweep & Bounded Concurrent Outbound Dialing

    private func scheduleSyncSweep() {
        guard !isLockedOrSuspended, boundPreferences?.peerSyncEnabled == true else { return }
        syncSweepTask?.cancel()
        syncSweepTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.syncAllPeersNow()
        }
    }

    private func scheduleFollowUpSyncSweep() {
        guard !isLockedOrSuspended, boundPreferences?.peerSyncEnabled == true else { return }
        followUpSyncTask?.cancel()
        followUpSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, !self.isLockedOrSuspended else { return }
            await self.syncAllPeersNow()
        }
    }

    private func syncSinglePeer(peer: PairedPeerRecord, identity: SyncKeypair) async -> Result<Void, Error>? {
        guard !Task.isCancelled, !isLockedOrSuspended else { return nil }
        guard activeSyncSessions[peer.peerID] == nil else { return nil }
        guard let remotePK = peer.publicKeyData,
              var sessionPSK = keychain.loadSessionPSK(peerID: peer.peerID) else {
            return nil
        }
        defer { ScratchbufSyncBridge.zeroize(&sessionPSK) }

        let entry = ActiveSyncSessionEntry(isOutbound: true)
        activeSyncSessions[peer.peerID] = entry
        defer {
            if activeSyncSessions[peer.peerID]?.id == entry.id {
                activeSyncSessions.removeValue(forKey: peer.peerID)
            }
        }

        do {
            let channel = try await dialPeerForSync(peer: peer)
            defer { channel.close() }
            // Check if preempted by an inbound tie-breaker or lock while dialing.
            guard !Task.isCancelled,
                  !isLockedOrSuspended,
                  activeSyncSessions[peer.peerID]?.id == entry.id else {
                return nil
            }
            entry.channel = channel
            try await runInitiatorSyncSession(
                peer: peer,
                remotePK: remotePK,
                sessionPSK: sessionPSK,
                identity: identity,
                channel: channel
            )
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private enum PeerSyncAttemptOutcome: Sendable {
        case skipped
        case succeeded
        case failed(String)
    }

    private func runPeerSyncAttempt(
        peer: PairedPeerRecord,
        identity: LocalDeviceIdentity
    ) async -> PeerSyncAttemptOutcome {
        guard let outcome = await syncSinglePeer(peer: peer, identity: identity) else {
            return .skipped
        }
        switch outcome {
        case .success:
            return .succeeded
        case .failure(let err):
            return .failed(err.localizedDescription)
        }
    }

    private func syncAllPeersNow() async {
        guard !isLockedOrSuspended,
              boundPreferences?.peerSyncEnabled == true,
              let identity = loadOrCreateIdentity() else {
            return
        }
        flushPendingVersionVector()
        let peersSnapshot = pairedPeers
        guard !peersSnapshot.isEmpty else {
            status = isListening ? .listening : .offline
            return
        }

        status = .syncing
        var anySucceeded = false
        var lastErrorMsg: String?

        // Dial independent peers concurrently (bounded to maxConcurrentPeerDials) while serializing
        // all state mutations and buffer merges on @MainActor.
        await withTaskGroup(of: PeerSyncAttemptOutcome.self) { group in
            var nextIdx = 0
            let initialBatch = min(Self.maxConcurrentPeerDials, peersSnapshot.count)
            while nextIdx < initialBatch {
                let peer = peersSnapshot[nextIdx]
                nextIdx += 1
                group.addTask { [weak self] in
                    guard let self else { return .skipped }
                    return await self.runPeerSyncAttempt(peer: peer, identity: identity)
                }
            }

            while let outcome = await group.next() {
                switch outcome {
                case .skipped:
                    break
                case .succeeded:
                    anySucceeded = true
                case .failed(let message):
                    lastErrorMsg = message
                }
                if nextIdx < peersSnapshot.count && !isLockedOrSuspended && !Task.isCancelled {
                    let peer = peersSnapshot[nextIdx]
                    nextIdx += 1
                    group.addTask { [weak self] in
                        guard let self else { return .skipped }
                        return await self.runPeerSyncAttempt(peer: peer, identity: identity)
                    }
                }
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
            onDiscoveredPeersUpdated: { _, _ in }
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
    private func selectBLECandidatePeer(peripheralID: UUID, psm: UInt16) -> PairedPeerRecord? {
        let available = pairedPeers.filter { activeSyncSessions[$0.peerID] == nil }
        guard !available.isEmpty else { return nil }

        // 1. Prefer previously matched peer for this BLE peripheral identifier.
        if let knownPeerID = blePeerIDByPeripheral[peripheralID],
           let known = available.first(where: { $0.peerID == knownPeerID }) {
            return known
        }

        // 2. Prefer peer whose paired `bleHint` matches the discovered PSM (when unique or unattempted).
        let psmHint = "psm=\(psm)"
        let ordered = available.sorted { lhs, rhs in
            let lhsMatches = (lhs.bleHint == psmHint)
            let rhsMatches = (rhs.bleHint == psmHint)
            if lhsMatches != rhsMatches {
                return lhsMatches
            }
            return lhs.lastSeenUnix > rhs.lastSeenUnix
        }

        let attemptIdx = bleAttemptIndexByPeripheral[peripheralID] ?? 0
        return ordered[attemptIdx % ordered.count]
    }

    private func handleOutboundBLEChannel(
        _ channel: L2CAPStreamFramedChannel,
        peripheralID: UUID,
        psm: UInt16
    ) async {
        defer { channel.close() }
        guard !isLockedOrSuspended,
              boundPreferences?.peerSyncEnabled == true,
              boundPreferences?.peerSyncBluetoothEnabled == true,
              let identity = loadOrCreateIdentity() else {
            return
        }
        guard let peer = selectBLECandidatePeer(peripheralID: peripheralID, psm: psm),
              let remotePK = peer.publicKeyData,
              var sessionPSK = keychain.loadSessionPSK(peerID: peer.peerID) else {
            return
        }
        defer { ScratchbufSyncBridge.zeroize(&sessionPSK) }

        let entry = ActiveSyncSessionEntry(isOutbound: true, channel: channel)
        activeSyncSessions[peer.peerID] = entry
        defer {
            if activeSyncSessions[peer.peerID]?.id == entry.id {
                activeSyncSessions.removeValue(forKey: peer.peerID)
            }
        }

        do {
            try await runInitiatorSyncSession(
                peer: peer,
                remotePK: remotePK,
                sessionPSK: sessionPSK,
                identity: identity,
                channel: channel
            )
            blePeerIDByPeripheral[peripheralID] = peer.peerID
            bleAttemptIndexByPeripheral.removeValue(forKey: peripheralID)
            let now = Date()
            lastSyncedAt = now
            if case .conflict = status {
                // Preserve visible conflict banner.
            } else {
                status = .synced(now)
            }
        } catch {
            // Advance candidate rotation so multi-peer BLE tries the next paired peer on reconnect.
            if blePeerIDByPeripheral[peripheralID] == peer.peerID {
                blePeerIDByPeripheral.removeValue(forKey: peripheralID)
            }
            let nextAttempt = (bleAttemptIndexByPeripheral[peripheralID] ?? 0) + 1
            bleAttemptIndexByPeripheral[peripheralID] = nextAttempt
        }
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

        // 1b. Mandatory per-session Hybrid PQ-PFS ML-KEM-1024 exchange (`seq = 0`, BEFORE HELLO)
        let pqKemEK = try session.buildPQKemEKFrame()
        try await channel.writeOuterFrame(pqKemEK, isHandshake: false)
        let pqKemCT = try await channel.readOuterFrame(isHandshake: false)
        try session.processPQKemCTFrame(pqKemCT)

        // 2. Mandatory HELLO (`seq = 1` under hybrid X25519 ∧ ML-KEM-1024 keys)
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

        // 3. Freeze preSyncSnapshot BEFORE making local SYNC_OFFER (prevents live-edit races!)
        let preSyncSnapshot = captureLocalBufferSnapshot(forPeerID: peer.peerID)
        let localOffer = makeLocalSyncOffer(from: preSyncSnapshot)
        try await sendSyncJSON(session: session, channel: channel, msgType: .syncOffer, value: localOffer)
        let remoteOfferFrame = try await receiveSyncFrame(session: session, channel: channel)
        guard remoteOfferFrame.msgType == .syncOffer,
              let remoteOffer = try? JSONDecoder().decode(WireSyncOfferPayload.self, from: remoteOfferFrame.payload) else {
            throw ScratchSyncError.wireFormat
        }

        let needBuffer = (remoteOffer.stateSHA256 != preSyncSnapshot.stateSHA256)
        let missingAttachments = missingAttachmentsFromOffer(remoteOffer.attachments)

        // 4. Send SYNC_REQUEST & Receive Peer's SYNC_REQUEST
        let myReq = WireSyncRequestPayload(wantBuffer: needBuffer, wantAttachments: missingAttachments)
        try await sendSyncJSON(session: session, channel: channel, msgType: .syncRequest, value: myReq)
        let peerReqFrame = try await receiveSyncFrame(session: session, channel: channel)
        guard peerReqFrame.msgType == .syncRequest,
              let peerReq = try? JSONDecoder().decode(WireSyncRequestPayload.self, from: peerReqFrame.payload) else {
            throw ScratchSyncError.wireFormat
        }

        // 5. Exchange SYNC_BUFFER if requested (or merge VV/HLC + pin base on equal-text short-circuit)
        if peerReq.wantBuffer {
            try await sendLocalBuffer(session: session, channel: channel, snapshot: preSyncSnapshot)
        }
        if myReq.wantBuffer {
            let remoteBuf = try await receiveRemoteBuffer(session: session, channel: channel)
            applyRemoteBuffer(
                remotePeerID: peer.peerID,
                remoteBuffer: remoteBuf,
                preSyncSnapshot: preSyncSnapshot
            )
        } else {
            handleEqualTextShortCircuit(
                remotePeerID: peer.peerID,
                remoteOffer: remoteOffer,
                snapshot: preSyncSnapshot
            )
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

            guard let peer = pairedPeers.first(where: { $0.peerID == remotePeerID }),
                  var peerPSK = keychain.loadSessionPSK(peerID: remotePeerID) else {
                // Uniform silent close on unknown/revoked peer.
                return
            }
            defer { ScratchbufSyncBridge.zeroize(&peerPSK) }

            let msg2 = try session.responderAccept(peerPSK: peerPSK)
            try await channel.writeOuterFrame(msg2, isHandshake: true)

            // Mandatory per-session Hybrid PQ-PFS ML-KEM-1024 exchange (`seq = 0`, BEFORE HELLO)
            let pqKemEK = try await channel.readOuterFrame(isHandshake: false)
            let pqKemCT = try session.processPQKemEKAndBuildCTFrame(pqKemEK)
            try await channel.writeOuterFrame(pqKemCT, isHandshake: false)

            // Mandatory Hello Gate (`seq = 1` under hybrid X25519 ∧ ML-KEM-1024 keys):
            // NEVER emit any state or preempt an active session before authenticating initiator's HELLO!
            let helloFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard helloFrame.msgType == .hello,
                  let remoteHello = try? JSONDecoder().decode(WireHelloPayload.self, from: helloFrame.payload),
                  remoteHello.peerID == remotePeerID else {
                return
            }
            channel.markAuthenticated()

            // Symmetric active-session acquisition & deterministic simultaneous-dial tie-breaker
            // (runs strictly post-authentication so a replayed IKpsk2 msg 1 can never preempt a live session).
            if let existing = activeSyncSessions[remotePeerID] {
                if !existing.isOutbound {
                    return
                }
                if ScratchbufSyncBridge.shouldKeepOutbound(localID: identity.peerID, remoteID: remotePeerID) {
                    return
                }
                existing.cancel()
                activeSyncSessions.removeValue(forKey: remotePeerID)
            }
            let entry = ActiveSyncSessionEntry(isOutbound: false, channel: channel)
            activeSyncSessions[remotePeerID] = entry
            defer {
                if activeSyncSessions[remotePeerID]?.id == entry.id {
                    activeSyncSessions.removeValue(forKey: remotePeerID)
                }
            }

            let myHello = WireHelloPayload(
                peerID: identity.peerID,
                name: boundPreferences.map { effectiveDeviceName(preferences: $0) } ?? "iPhone",
                protocolVersion: 1
            )
            try await sendSyncJSON(session: session, channel: channel, msgType: .hello, value: myHello)

            // Exchange SYNC_OFFER using frozen preSyncSnapshot
            let remoteOfferFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard remoteOfferFrame.msgType == .syncOffer,
                  let remoteOffer = try? JSONDecoder().decode(WireSyncOfferPayload.self, from: remoteOfferFrame.payload) else {
                return
            }
            let preSyncSnapshot = captureLocalBufferSnapshot(forPeerID: peer.peerID)
            let localOffer = makeLocalSyncOffer(from: preSyncSnapshot)
            try await sendSyncJSON(session: session, channel: channel, msgType: .syncOffer, value: localOffer)

            let needBuffer = (remoteOffer.stateSHA256 != preSyncSnapshot.stateSHA256)
            let missingAttachments = missingAttachmentsFromOffer(remoteOffer.attachments)

            // Receive peer's SYNC_REQUEST & send ours
            let peerReqFrame = try await receiveSyncFrame(session: session, channel: channel)
            guard peerReqFrame.msgType == .syncRequest,
                  let peerReq = try? JSONDecoder().decode(WireSyncRequestPayload.self, from: peerReqFrame.payload) else {
                return
            }
            let myReq = WireSyncRequestPayload(wantBuffer: needBuffer, wantAttachments: missingAttachments)
            try await sendSyncJSON(session: session, channel: channel, msgType: .syncRequest, value: myReq)

            // Exchange buffers using frozen preSyncSnapshot (or equal-text short-circuit!)
            var receivedRemoteBuffer: WireSyncBufferPayload?
            if myReq.wantBuffer {
                receivedRemoteBuffer = try await receiveRemoteBuffer(session: session, channel: channel)
            }
            if peerReq.wantBuffer {
                try await sendLocalBuffer(session: session, channel: channel, snapshot: preSyncSnapshot)
            }
            if let remoteBuf = receivedRemoteBuffer {
                applyRemoteBuffer(
                    remotePeerID: peer.peerID,
                    remoteBuffer: remoteBuf,
                    preSyncSnapshot: preSyncSnapshot
                )
            } else {
                handleEqualTextShortCircuit(
                    remotePeerID: peer.peerID,
                    remoteOffer: remoteOffer,
                    snapshot: preSyncSnapshot
                )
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

    private func captureLocalBufferSnapshot(forPeerID remotePeerID: String? = nil) -> LocalBufferSnapshot {
        ensureVersionVectorSeededBeforeOffer()
        let text = boundStore?.bufferText ?? ""
        let pinnedHash = remotePeerID.flatMap { peerBases[$0] }
        let ancestors = storage.recentAncestorsIncluding(pinnedHash: pinnedHash, limit: 16)
        return LocalBufferSnapshot(
            vv: localVV,
            hlc: localHLC,
            stateSHA256: Self.normalizedBufferSHA256(text),
            recentAncestors: ancestors,
            text: text
        )
    }

    private func sendLocalBuffer(
        session: ScratchSyncSession,
        channel: any FramedByteChannel,
        snapshot: LocalBufferSnapshot? = nil
    ) async throws {
        let snap = snapshot ?? captureLocalBufferSnapshot()
        let payload = WireSyncBufferPayload(
            vv: snap.vv,
            hlc: snap.hlc.isEmpty ? nil : snap.hlc,
            recentAncestors: snap.recentAncestors,
            text: snap.text
        )
        let encoded = try ScratchbufCodec.makeSortedEncoder().encode(payload)
        guard encoded.count <= Self.maxSyncBufferJSONBytes else {
            throw ScratchSyncError.limitExceeded
        }
        let chunkSize = 49_152
        var offset = 0
        var chunks = 0
        while offset < encoded.count || chunks == 0 {
            chunks += 1
            guard chunks <= 64 else { throw ScratchSyncError.limitExceeded }
            let end = min(encoded.count, offset + chunkSize)
            let slice = encoded[offset..<end]
            let isFinal = (end >= encoded.count)
            let flags: UInt16 = isFinal ? 0x0002 : 0x0001
            try await sendSyncFrame(session: session, channel: channel, msgType: .syncBuffer, flags: flags, payload: slice)
            offset = end
            if isFinal { break }
        }
    }

    private nonisolated static func decodeValidatedSyncBuffer(from assembled: Data) throws -> WireSyncBufferPayload {
        let decoded = try JSONDecoder().decode(WireSyncBufferPayload.self, from: assembled)
        guard decoded.text.utf8.count <= ScratchSyncConstants.maxBufferBytes else {
            throw ScratchSyncError.limitExceeded
        }
        return decoded
    }

    private func receiveRemoteBuffer(
        session: ScratchSyncSession,
        channel: any FramedByteChannel
    ) async throws -> WireSyncBufferPayload {
        var assembled = Data()
        var chunks = 0
        var didReceiveFinal = false
        while chunks < 64 {
            chunks += 1
            let frame = try await receiveSyncFrame(session: session, channel: channel)
            guard frame.msgType == .syncBuffer else {
                throw ScratchSyncError.wireFormat
            }
            if assembled.count + frame.payload.count > Self.maxSyncBufferJSONBytes {
                throw ScratchSyncError.limitExceeded
            }
            assembled.append(frame.payload)
            if (frame.flags & 0x0002) != 0 || frame.flags == 0 {
                didReceiveFinal = true
                break
            }
        }
        guard didReceiveFinal else {
            throw ScratchSyncError.limitExceeded
        }
        return try Self.decodeValidatedSyncBuffer(from: assembled)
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
        guard !names.isEmpty else { return }
        guard let attachDir = boundStore?.documentIO.attachmentsDirectory else {
            throw ScratchSyncError.invalidState
        }
        for name in names {
            guard ScratchbufSyncBridge.validateAttachmentName(name) else {
                throw ScratchSyncError.wireFormat
            }
            let fileURL = attachDir.appendingPathComponent(name)
            guard ScratchbufDocumentIO.isContained(fileURL, inside: attachDir) else {
                throw ScratchSyncError.wireFormat
            }
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                throw TransportChannelError.connectionFailed("Requested attachment \(name) is missing or unreadable.")
            }
            guard data.count <= ScratchSyncConstants.maxAttachmentBytes else {
                throw ScratchSyncError.limitExceeded
            }
            let sha = try ScratchbufSyncBridge.sha256Hex(data)
            try await sendSyncJSON(session: session, channel: channel, msgType: .wantAttach, value: WireWantAttachPayload(name: name))
            let chunkSize = 49_152
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + chunkSize)
                let slice = data[offset..<end]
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

    // MARK: - Attachment Security, Host Parsing & Fail-Closed mDNS Validators

    nonisolated static func isAllowedResolvedMDNSIP(_ ipString: String) -> Bool {
        !ipString.isEmpty && ScratchbufSyncBridge.isAllowedMDNSIP(ipString)
    }

    nonisolated static func formatHostForMDNSCheck(_ host: NWEndpoint.Host) -> String {
        LANTransportController.extractHostString(host)
    }

    nonisolated static func parseDirectEndpoint(_ raw: String) -> (host: String, port: UInt16)? {
        LANTransportController.parseHostPort(raw)
    }

    nonisolated static func assembleAndDecodeSyncBufferChunks(
        _ chunks: [(flags: UInt16, payload: Data)]
    ) throws -> (vv: [String: UInt64], recentAncestors: [String], text: String) {
        var assembled = Data()
        var count = 0
        var didReceiveFinal = false
        for chunk in chunks {
            count += 1
            if count > 64 {
                throw ScratchSyncError.limitExceeded
            }
            if assembled.count + chunk.payload.count > Self.maxSyncBufferJSONBytes {
                throw ScratchSyncError.limitExceeded
            }
            assembled.append(chunk.payload)
            if (chunk.flags & 0x0002) != 0 || chunk.flags == 0 {
                didReceiveFinal = true
                break
            }
        }
        guard didReceiveFinal else {
            throw ScratchSyncError.limitExceeded
        }
        let decoded = try decodeValidatedSyncBuffer(from: assembled)
        return (decoded.vv, decoded.recentAncestors, decoded.text)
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
        guard !names.isEmpty else { return }
        guard let attachDir = boundStore?.documentIO.attachmentsDirectory else {
            throw ScratchSyncError.invalidState
        }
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

    // MARK: - Merge & Conflict Archival (SMR-2)

    private func makeLocalSyncOffer(from snapshot: LocalBufferSnapshot) -> WireSyncOfferPayload {
        let localAttachments = localContentAddressedAttachments()
        return WireSyncOfferPayload(
            vv: snapshot.vv,
            hlc: snapshot.hlc.isEmpty ? nil : snapshot.hlc,
            stateSHA256: snapshot.stateSHA256,
            recentAncestors: snapshot.recentAncestors,
            attachments: localAttachments
        )
    }

    private func handleEqualTextShortCircuit(
        remotePeerID: String,
        remoteOffer: WireSyncOfferPayload,
        snapshot: LocalBufferSnapshot
    ) {
        var mergedVV = localVV
        for (peerID, counter) in remoteOffer.vv where counter > 0 {
            mergedVV[peerID] = max(mergedVV[peerID] ?? 0, counter)
        }
        let localSafeHLC = Self.sanitizedHLC(localHLC)
        let remoteHLC = Self.sanitizedHLC(remoteOffer.hlc)
        let mergedHLC = max(localSafeHLC, remoteHLC)
        if mergedVV != localVV || mergedHLC != localHLC {
            localVV = mergedVV
            localHLC = mergedHLC
            persistVersionVectorSync(localVV)
        }
        if let sha = storage.storeBaseBlob(snapshot.text, pinnedHashes: Set(peerBases.values)) {
            peerBases[remotePeerID] = sha
            storage.savePeerBases(peerBases)
        }
    }

    private nonisolated static func normalizedBufferSHA256(_ raw: String) -> String {
        let norm = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return (try? ScratchbufSyncBridge.sha256Hex(Data(norm.utf8))) ?? ""
    }

    private func currentLocalBufferSHA256() -> String {
        Self.normalizedBufferSHA256(boundStore?.bufferText ?? "")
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

    private func applyRemoteBuffer(
        remotePeerID: String,
        remoteBuffer: WireSyncBufferPayload,
        preSyncSnapshot: LocalBufferSnapshot
    ) {
        guard let store = boundStore, let preferences = boundPreferences else { return }
        let localID = localPeerID.isEmpty ? "local" : localPeerID
        let localVVJSON = storage.encodeVersionVectorJSON(preSyncSnapshot.vv)
        let remoteVVJSON = storage.encodeVersionVectorJSON(remoteBuffer.vv)
        let snapshotHLC = Self.sanitizedHLC(preSyncSnapshot.hlc)
        let remoteHLC = Self.sanitizedHLC(remoteBuffer.hlc)
        let lcaSHA = (try? ScratchbufSyncBridge.selectSymmetricLCA(
            localAncestors: preSyncSnapshot.recentAncestors,
            remoteAncestors: remoteBuffer.recentAncestors
        )) ?? nil
        let baseText = lcaSHA.flatMap { storage.loadBaseBlob(sha256: $0) }

        guard let initialOutcome = try? ScratchbufSyncBridge.mergeTextV2(
            localPeerID: localID,
            localText: preSyncSnapshot.text,
            localVVJSON: localVVJSON,
            localHLC: snapshotHLC.isEmpty ? nil : snapshotHLC,
            remotePeerID: remotePeerID,
            remoteText: remoteBuffer.text,
            remoteVVJSON: remoteVVJSON,
            remoteHLC: remoteHLC.isEmpty ? nil : remoteHLC,
            baseText: baseText
        ) else {
            return
        }

        let initialMergedHLC = max(snapshotHLC, remoteHLC)
        var mergedVV = storage.parseVersionVectorJSON(initialOutcome.mergedVVJSON)
        var mergedHLC = max(Self.sanitizedHLC(localHLC), initialMergedHLC)
        var finalOutcome = initialOutcome

        // CAS-reconcile if the user typed live edits into `store.bufferText` while network sync was awaiting.
        let liveText = store.bufferText
        if liveText != preSyncSnapshot.text {
            let preCounter = preSyncSnapshot.vv[localID] ?? 0
            if (localVV[localID] ?? 0) <= preCounter {
                localVV[localID] = preCounter &+ 1
                tickLocalHLC(peerID: localID)
            }
            let liveHLC = Self.sanitizedHLC(localHLC)
            let liveVVJSON = storage.encodeVersionVectorJSON(localVV)
            if let reconciled = try? ScratchbufSyncBridge.mergeTextV2(
                localPeerID: localID,
                localText: liveText,
                localVVJSON: liveVVJSON,
                localHLC: liveHLC.isEmpty ? nil : liveHLC,
                remotePeerID: remotePeerID,
                remoteText: initialOutcome.winnerText,
                remoteVVJSON: initialOutcome.mergedVVJSON,
                remoteHLC: initialMergedHLC.isEmpty ? nil : initialMergedHLC,
                baseText: preSyncSnapshot.text
            ) {
                mergedVV = storage.parseVersionVectorJSON(reconciled.mergedVVJSON)
                finalOutcome = reconciled
            }
            mergedHLC = max(liveHLC, mergedHLC)
        }

        localVV = mergedVV
        localHLC = mergedHLC
        persistVersionVectorSync(localVV)

        if let sha = storage.storeBaseBlob(initialOutcome.winnerText, pinnedHashes: Set(peerBases.values)) {
            peerBases[remotePeerID] = sha
            storage.savePeerBases(peerBases)
        }
        let didMidSyncReconcileDiverge = (finalOutcome.winnerText != initialOutcome.winnerText)
        if didMidSyncReconcileDiverge {
            _ = storage.storeBaseBlob(finalOutcome.winnerText, pinnedHashes: Set(peerBases.values))
        }

        if finalOutcome.winnerText != store.bufferText {
            store.applyPeerSyncedBufferText(finalOutcome.winnerText, preferences: preferences)
        }
        lastKnownBufferSHA256 = Self.normalizedBufferSHA256(finalOutcome.winnerText)
        hasUnsyncedLockedEdit = false

        var archivedLosers: [String] = []
        if case .conflict(_, _, let initialLoser, _) = initialOutcome {
            archivedLosers.append(initialLoser)
        }
        if case .conflict(_, _, let finalLoser, _) = finalOutcome,
           !archivedLosers.contains(finalLoser) {
            archivedLosers.append(finalLoser)
        }
        if !archivedLosers.isEmpty {
            for loserText in archivedLosers {
                _ = store.saveArchiveSnapshot(
                    content: loserText,
                    reason: .syncConflictRemote,
                    preferences: preferences
                )
            }
            let msg = "Both devices edited the same lines offline — kept newer edit & saved other copy in Archives"
            conflictBannerMessage = msg
            status = .conflict(msg)
            store.showToast("Both devices edited the same lines — saved other copy in Archives")
        }

        if didMidSyncReconcileDiverge {
            scheduleFollowUpSyncSweep()
        }
    }

    // MARK: - Internal Testability Hooks

    func currentLocalVersionVectorForTesting() -> [String: UInt64] {
        localVV
    }

    func currentLocalHLCForTesting() -> String {
        localHLC
    }

    func seedBaseBlobForTesting(_ text: String, peerID: String) -> String? {
        guard let sha = storage.storeBaseBlob(text, pinnedHashes: Set(peerBases.values)) else {
            return nil
        }
        peerBases[peerID] = sha
        storage.savePeerBases(peerBases)
        return sha
    }

    func executeResponderPreMergeExchangeForTesting(
        remotePeerID: String,
        remoteText: String,
        remoteVV: [String: UInt64],
        remoteAncestors: [String],
        remoteHLC: String? = nil
    ) -> (sentText: String, sentVV: [String: UInt64], sentHLC: String, postMergeText: String, postMergeVV: [String: UInt64]) {
        let preSyncSnapshot = captureLocalBufferSnapshot(forPeerID: remotePeerID)
        let remotePayload = WireSyncBufferPayload(
            vv: remoteVV,
            hlc: remoteHLC,
            recentAncestors: remoteAncestors,
            text: remoteText
        )
        // Mirrors handleInboundSync: responder sends preSyncSnapshot before calling applyRemoteBuffer.
        let sentText = preSyncSnapshot.text
        let sentVV = preSyncSnapshot.vv
        let sentHLC = preSyncSnapshot.hlc
        applyRemoteBuffer(
            remotePeerID: remotePeerID,
            remoteBuffer: remotePayload,
            preSyncSnapshot: preSyncSnapshot
        )
        return (sentText, sentVV, sentHLC, boundStore?.bufferText ?? "", localVV)
    }

    private func markPeerSynced(peerID: String, remoteName: String) {
        let nowUnix = UInt64(max(0, Date().timeIntervalSince1970))
        var resolvedName = remoteName
        if let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) {
            pairedPeers[idx].lastSeenUnix = nowUnix
            if !remoteName.isEmpty && pairedPeers[idx].name == "New Paired Device" {
                pairedPeers[idx].name = remoteName
            }
            resolvedName = pairedPeers[idx].name
            storage.savePeers(pairedPeers)
        }
        if activePairingPeerIDForSyncNotify == peerID, pairingProgress == .syncing {
            pairingProgress = .succeeded(
                peerName: resolvedName.isEmpty ? "Paired Device" : resolvedName,
                peerID: peerID
            )
        }
    }
}
