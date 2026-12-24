import Foundation
import Combine
import CryptoKit

/// Record size, format and pairing errors.
public enum StoreError: Error, Equatable {
    case invalidKey, valueTooLarge, unsupportedVersion, invalidRecord, alreadyPaired, busy
}

/// A small two-device replica. Use one live instance per file and stable value types.
@MainActor public final class SyncedStore<Value: Codable & Sendable>: ObservableObject {
    /// Current state of the local replica and its network session.
    public enum State: Equatable, Sendable {
        case local, inviting, connecting, syncing, synced, paused, retrying, failed
    }

    private struct Record: Codable, Sendable {
        let revision: UInt64
        let writer: UUID
        let bytes: Data?

        func wins(over other: Self) -> Bool {
            if revision != other.revision { return revision > other.revision }
            if (bytes == nil) != (other.bytes == nil) { return bytes == nil }
            return writer.uuidString > other.writer.uuidString
        }
    }

    private struct Snapshot: Codable {
        var version = 1
        var writer = UUID()
        var clock: UInt64 = 0
        var records: [String: Record] = [:]
        var pairing: PairingArchive?
    }

    private enum Packet: Codable, Sendable {
        case change(String, Record)
        case saved
        case caughtUp
    }

    private typealias Link = NearbyLink<Packet>
    private static var prefix: String { "stitchrelay://v2/sync#" }
    private let file: URL
    private let identity: DeviceIdentity
    private var disk: Snapshot
    private var link: Link?
    private var retry: Task<Void, Never>?
    private var pending = Set<String>()
    private var outstanding = false
    private var remoteDone = false
    private var connected = false
    private var attempts = 0

    @Published public private(set) var values: [String: Value]
    @Published public private(set) var state: State
    @Published public private(set) var invitation: URL?
    @Published public private(set) var detail = ""
    public var roomID: UUID? { disk.pairing?.room }
    public var isHost: Bool { disk.pairing?.hosting == true }

    /// Opens an encrypted file or starts an empty collection. A different identity cannot open an existing snapshot.
    public init(file: URL, identity: DeviceIdentity) throws {
        self.file = file
        self.identity = identity
        let stored: Snapshot
        if FileManager.default.fileExists(atPath: file.path) {
            let box = try ChaChaPoly.SealedBox(combined: Data(contentsOf: file))
            let data = try ChaChaPoly.open(box, using: identity.storageKey)
            stored = try JSONDecoder().decode(Snapshot.self, from: data)
            guard stored.version == 1 else { throw StoreError.unsupportedVersion }
        } else {
            stored = Snapshot()
        }
        disk = stored
        values = try stored.records.compactMapValues { record in
            try record.bytes.map { try JSONDecoder().decode(Value.self, from: $0) }
        }
        state = stored.pairing == nil ? .local : .paused
    }

    /// Commits a value locally before scheduling delivery. Keys use 1–128 UTF-8 bytes and values use at most 32 KiB of JSON.
    public func set(_ value: Value, forKey key: String) throws {
        try edit(key, bytes: JSONEncoder().encode(value))
    }

    /// Persists a deletion marker so a stale replica cannot revive an older edit.
    public func remove(_ key: String) throws { try edit(key, bytes: nil) }

    private func edit(_ key: String, bytes: Data?) throws {
        guard disk.clock < UInt64.max - 1 else { throw StoreError.invalidRecord }
        let record = Record(revision: disk.clock + 1, writer: disk.writer, bytes: bytes)
        try merge(key, record)
        if connected {
            pending.insert(key)
            if !outstanding { pump() }
        }
    }

    private func merge(_ key: String, _ record: Record) throws {
        guard (1...128).contains(key.utf8.count) else { throw StoreError.invalidKey }
        guard (record.bytes?.count ?? 0) <= 32768 else { throw StoreError.valueTooLarge }
        guard record.revision > 0, record.revision < UInt64.max else { throw StoreError.invalidRecord }
        if let old = disk.records[key], !record.wins(over: old) { return }
        let value = try record.bytes.map { try JSONDecoder().decode(Value.self, from: $0) }
        var next = disk
        next.clock = max(next.clock, record.revision)
        next.records[key] = record
        try commit(next)
        values[key] = value
    }

    private func commit(_ next: Snapshot) throws {
        let data = try JSONEncoder().encode(next)
        let sealed = try ChaChaPoly.seal(data, using: identity.storageKey)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sealed.combined.write(to: file, options: .atomic)
        disk = next
    }

    /// Both replicas keep their existing local data and merge it on first connection.
    public func invite() throws {
        try checkAvailable()
        let host = try Link.host(identity: identity)
        try begin(host, listen: true)
    }

    /// Pairs with one trusted store. Both devices exchange all records, including existing data.
    public func join(_ url: URL) throws {
        try checkAvailable()
        guard url.absoluteString.utf8.count <= 1024, url.absoluteString.hasPrefix(Self.prefix),
              let raw = URL(string: ScanOffer.prefix + url.absoluteString.dropFirst(Self.prefix.count))
        else { throw PairingError.invalidCode }
        try begin(Link.join(raw, identity: identity), listen: false)
    }

    private func checkAvailable() throws {
        guard disk.pairing == nil else { throw StoreError.alreadyPaired }
        guard link == nil else { throw StoreError.busy }
    }

    /// Restores the saved channel and starts reconciliation if a pairing exists.
    public func resume() {
        guard link == nil, let pairing = disk.pairing else { return }
        retry?.cancel()
        do {
            try begin(Link(channel: pairing.restore(using: identity)), listen: pairing.hosting)
        } catch { scheduleRetry(error.localizedDescription) }
    }

    /// End the current socket without sending a leave marker. The durable replica retries.
    public func simulateInterruption() { link?.simulateInterruption() }

    /// Stops network activity while preserving the pairing and local records.
    public func pause() {
        retry?.cancel()
        retry = nil
        endStream()
        state = disk.pairing == nil ? .local : .paused
        detail = ""
    }

    /// Stop syncing this file. Both devices retain all data already received.
    public func unpair() throws {
        var next = disk
        next.pairing = nil
        try commit(next)
        pause()
    }

    private func begin(_ transport: Link, listen: Bool) throws {
        transport.purpose = .sync
        transport.resumeStream = false
        if listen { try transport.listen() } else { try transport.connect() }
        link = transport
        state = .connecting
        detail = listen ? "Waiting for the other device" : "Finding the other device"
        transport.onProgress = { [weak self, weak transport] text in
            guard let self, self.link === transport else { return }
            self.detail = text
        }
        Task { [weak self, weak transport] in
            guard let events = transport?.events else { return }
            for await event in events {
                guard let self, let transport, self.link === transport else { return }
                do {
                    switch event {
                    case .listening:
                        if let raw = transport.invitation {
                            self.invitation = URL(string: Self.prefix + raw.absoluteString.dropFirst(ScanOffer.prefix.count))
                            self.state = .inviting
                            self.detail = "Scan on the other device"
                        }
                    case .connected:
                        guard let channel = transport.pairedChannel else { throw StoreError.invalidRecord }
                        if self.disk.pairing == nil {
                            var next = self.disk
                            next.pairing = channel.archive
                            try self.commit(next)
                        }
                        self.invitation = nil
                        self.attempts = 0
                        self.connected = true
                        self.pending = Set(self.disk.records.keys)
                        self.pump()
                    case .received(let packet): try self.receive(packet)
                    case .closed(let reason): self.scheduleRetry(reason)
                    }
                } catch {
                    self.endStream()
                    self.state = .failed
                    self.detail = "Sync stopped · \(error)"
                }
            }
        }
    }

    private func receive(_ packet: Packet) throws {
        switch packet {
        case .change(let key, let record):
            remoteDone = false
            state = .syncing
            detail = "Saving changes"
            try merge(key, record)
            try link?.send(.saved)
        case .saved:
            guard outstanding else { throw StoreError.invalidRecord }
            outstanding = false
            pump()
        case .caughtUp:
            remoteDone = true
            if !outstanding && pending.isEmpty { markSynced() }
        }
    }

    // One change in flight per direction. Acknowledgment follows the atomic write.
    private func pump() {
        guard connected, let link, !outstanding else { return }
        do {
            state = .syncing
            detail = "Exchanging changes"
            if let key = pending.popFirst(), let record = disk.records[key] {
                try link.send(.change(key, record))
                outstanding = true
            } else {
                try link.send(.caughtUp)
                if remoteDone { markSynced() }
            }
        } catch { scheduleRetry("Delivery interrupted") }
    }

    private func markSynced() {
        state = .synced
        detail = "Up to date"
    }

    private func endStream() {
        let previous = link
        link = nil
        previous?.close()
        connected = false
        outstanding = false
        remoteDone = false
        pending.removeAll()
        invitation = nil
    }

    private func scheduleRetry(_ reason: String) {
        endStream()
        detail = reason
        guard disk.pairing != nil else { state = .failed; return }
        state = .retrying
        let delay = min(15, 1 << min(attempts, 4))
        attempts += 1
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.resume()
        }
    }
}
