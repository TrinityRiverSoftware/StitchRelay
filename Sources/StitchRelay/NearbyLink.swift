import Foundation
import CryptoKit
import Network
import OSLog

/// An ordered, encrypted session for one paired room.
/// Retain the link until close(). Create a new link after disconnection.
@MainActor public final class NearbyLink<Value: Codable & Sendable> {
    /// Stream events for first connection, incoming values and terminal closure.
    public enum Event: Sendable {
        case listening, connected, received(Value), closed(String)
    }

    public enum LinkError: Error { case unavailable, oversized, invalidFrame, queueFull }

    /// Consume once from one task. Keep that reader running during recovery.
    public let events: AsyncStream<Event>
    private let output: AsyncStream<Event>.Continuation
    private var channel: PairedChannel?
    private var offer: ScanOffer?
    private var reply: Data?
    private var manual = false
    private var pending = false
    public let roomID: UUID
    /// A private single-use host URL. Display it only after the listening event.
    public private(set) var invitation: URL?
    public private(set) var verificationCode: String?
    /// Compare this code with the guest before calling decide(allow:).
    public var onApprovalRequested: ((String) -> Void)?
    // The room must still reserve this identity while its socket is offline.
    var admittedPeerKey: Data? { established && !ended ? channel?.peerKey : nil }

    enum Purpose: String, Codable { case pair, room, sync }
    var purpose: Purpose = .pair

    public var pairedChannel: PairedChannel? { ready ? channel : nil }
    /// Called on interruption and again when ordered delivery resumes.
    public var onRecoveryChange: ((Bool) -> Void)?
    public private(set) var isRecovering = false
    private var challenge = UUID()
    private var advertising = false
    private var supportsRecovery = true
    private var established = false
    private var generation = 0
    private var recoveryName: String?
    private var heartbeat: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var attempts = 0
    private var lastSeen = ContinuousClock.now
    private var acknowledged = 0
    private var outbox: [Data] = []
    private var awaitingResume = false
    // Durable replicas open a fresh stream and reconcile disk records after loss.
    var resumeStream = true
    var recoveryWindow: Duration = .seconds(60)
    private var peerChallenge: UUID?
    /// Optional setup updates for presenting connection progress without exposing pairing data.
    public var onProgress: ((String) -> Void)?
    private var browser: NWBrowser?
    private var stage = "Network setup"
    private var parameters: NWParameters {
        let options = NWParameters.tcp
        options.includePeerToPeer = true
        return options
    }

    private func progress(_ message: String) {
        guard !ended, !ready else { return }
        stage = message
        Logger(subsystem: "StitchRelay", category: "Nearby").info("\(message, privacy: .private)")
        onProgress?(message)
    }

    private func waiting(_ error: NWError) {
        progress("Waiting for local network access (\(error)). Check Settings → Privacy & Security → Local Network.")
    }

    private var listener: NWListener?
    private var socket: NWConnection?
    private var timer: Task<Void, Never>?
    private var started = false
    private var ended = false
    private var ready = false
    private var sent = 0
    private var received = 0
    private let queue = DispatchQueue(label: "StitchRelay.Nearby")
    private var service: String { "_stitchrelay._tcp" }
    private var name: String { recoveryName ?? roomID.uuidString }
    var port: NWEndpoint.Port? { listener?.port }

    private enum Frame: Codable {
        case hello(UUID, recovery: Bool?, purpose: Purpose?)
        case resume(UUID, Int)
        case receipt(UUID, Int)
        case heartbeat(UUID)
        case goodbye(UUID)
        case confirm(UUID)
        case payload(UUID, Int, Value)
    }

    public convenience init(channel: PairedChannel) {
        self.init(roomID: channel.roomID, channel: channel)
    }

    private init(roomID: UUID, channel: PairedChannel?) {
        self.roomID = roomID
        self.channel = channel
        (events, output) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(128))
        output.onTermination = { [weak self] _ in Task { @MainActor in self?.close() } }
    }

    /// Call listen() and wait for .listening before displaying invitation.
    public static func host(identity: DeviceIdentity, approval: PairingApproval = .automatic) throws -> NearbyLink {
        let offer = try ScanOffer(device: identity, room: UUID(), approval: approval)
        let link = NearbyLink(roomID: offer.room, channel: nil)
        link.offer = offer
        link.invitation = offer.url
        link.manual = approval == .manual
        return link
    }

    /// Call connect() on the returned guest link.
    public static func join(_ invitation: URL, identity: DeviceIdentity) throws -> NearbyLink {
        let (channel, packet) = try ScanOffer.respond(invitation, device: identity)
        let link = NearbyLink(channel: channel)
        link.reply = packet
        link.verificationCode = fingerprint(identity.publicKey)
        return link
    }

    private static func fingerprint(_ key: Data) -> String {
        SHA256.hash(data: key).prefix(4).map { String(format: "%02X", $0) }.joined()
    }

    /// Resolve the pending request. Declining ends the link.
    public func decide(allow: Bool) throws {
        guard pending, !ended, let peerChallenge else { throw LinkError.unavailable }
        pending = false
        guard allow else { finish("Join request declined"); return }
        try write(.confirm(peerChallenge))
        connected()
    }

    /// Advertise the host for one scan or the guest for mutual verification.
    public func listen() throws { try listen(advertise: true) }

    func listen(advertise: Bool) throws {
        guard !started, !ended, reply == nil else { throw LinkError.unavailable }
        advertising = advertise
        if !advertise { supportsRecovery = false }
        let epoch = generation
        let server = try NWListener(using: parameters)
        started = true
        listener = server
        if advertise {
            progress("Publishing the room on Bonjour…")
            server.service = .init(name: name, type: service)
            server.serviceRegistrationUpdateHandler = { [weak self] change in
                guard case .add(let endpoint) = change,
                      case .service(let registered, _, _, _) = endpoint else { return }
                Task { @MainActor in
                    guard let self, self.generation == epoch, !self.ended, self.socket == nil else { return }
                    guard registered == self.name else {
                        self.lost("Room name already in use. Create a new invitation.")
                        return
                    }
                    if !self.isRecovering { self.emit(.listening) }
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.generation == epoch, !self.ended, self.socket == nil else { connection.cancel(); return }
                self.attach(connection)
            }
        }
        server.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == epoch, self.listener != nil else { return }
                switch state {
                case .ready where !advertise: self.emit(.listening)
                case .waiting(let error): self.waiting(error)
                case .failed(let error): self.lost(error.localizedDescription)
                default: break
                }
            }
        }
        server.start(queue: queue)
        timeout(seconds: 300)
    }

    /// Resolve the other participant’s advertised service.
    public func connect() throws {
        guard !started, !ended, offer == nil else { throw LinkError.unavailable }
        started = true
        progress("Looking for the other player on the local network…")
        let epoch = generation
        let search = NWBrowser(for: .bonjour(type: service, domain: nil), using: parameters)
        browser = search
        search.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == epoch, self.browser != nil else { return }
                switch state {
                case .waiting(let error): self.waiting(error)
                case .failed(let error): self.lost("Bonjour discovery failed (\(error))")
                default: break
                }
            }
        }
        search.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self, self.generation == epoch, let browser = self.browser, !self.ended else { return }
                for result in results {
                    guard case .service(let found, _, _, _) = result.endpoint, found == self.name else { continue }
                    self.browser = nil
                    browser.cancel()
                    self.attach(NWConnection(to: result.endpoint, using: self.parameters))
                    return
                }
            }
        }
        search.start(queue: queue)
        timeout(seconds: 60)
    }

    func connect(to endpoint: NWEndpoint) throws {
        guard !started, !ended, offer == nil else { throw LinkError.unavailable }
        started = true
        supportsRecovery = false
        attach(NWConnection(to: endpoint, using: .tcp))
    }

    private func timeout(seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.lost("Timed out. Last step: \(self.stage)")
        }
    }

    private func attach(_ connection: NWConnection) {
        progress("Room found. Opening TCP connection…")
        socket = connection
        let epoch = generation
        timeout(seconds: isRecovering ? 8 : 30)
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == epoch, !self.ended else { return }
                switch state {
                case .waiting(let error): self.waiting(error)
                case .ready:
                    self.progress("TCP connected. Confirming pairing keys…")
                    do {
                        if let reply = self.reply {
                            try self.sendPacket(reply)
                            self.reply = nil
                            self.timeout(seconds: 90)
                        }
                        if self.channel != nil { try self.write(.hello(self.challenge, recovery: self.supportsRecovery, purpose: self.purpose)) }
                        self.read(4, header: true)
                    } catch { self.finish("Handshake failed") }
                case .failed(let error): self.lost(error.localizedDescription)
                default: break
                }
            }
        }
        connection.start(queue: queue)
    }

    /// Queues a value for the peer. Handle queueFull while waiting for receipts.
    public func send(_ value: Value) throws {
        guard !ended, ready || isRecovering, let channel else { throw LinkError.unavailable }
        guard outbox.count < 64 else { throw LinkError.queueFull }
        let frame = Frame.payload(peerChallenge ?? challenge, sent, value)
        let bytes = try channel.seal(frame)
        guard bytes.count <= 65536 else { throw LinkError.oversized }
        if supportsRecovery { outbox.append(try JSONEncoder().encode(value)) }
        if ready { try sendPacket(bytes) }
        sent += 1
    }

    private func write(_ frame: Frame) throws {
        guard let channel else { throw LinkError.unavailable }
        try sendPacket(channel.seal(frame))
    }

    private func sendPacket(_ bytes: Data) throws {
        guard let socket else { throw LinkError.unavailable }
        guard bytes.count <= 65536 else { throw LinkError.oversized }
        var size = UInt32(bytes.count).bigEndian
        let packet = withUnsafeBytes(of: &size) { Data($0) } + bytes
        let epoch = generation
        socket.send(content: packet, completion: .contentProcessed { [weak self] error in
            if let error { Task { @MainActor in if self?.generation == epoch { self?.lost(error.localizedDescription) } } }
        })
    }

    private func read(_ count: Int, header: Bool) {
        let epoch = generation
        socket?.receive(minimumIncompleteLength: count, maximumLength: count) {
            [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, self.generation == epoch, !self.ended else { return }
                guard let bytes, bytes.count == count else {
                    self.lost(error?.localizedDescription ?? "Peer disconnected")
                    return
                }
                do {
                    if header {
                        let size = bytes.reduce(0) { $0 * 256 + Int($1) }
                        guard (1...65536).contains(size) else { throw LinkError.invalidFrame }
                        self.read(size, header: false)
                    } else {
                        if let offer = self.offer {
                            self.channel = try offer.accept(bytes)
                            self.offer = nil
                            self.invitation = nil
                            try self.write(.hello(self.challenge, recovery: self.supportsRecovery, purpose: self.purpose))
                        } else if let channel = self.channel {
                            try self.accept(channel.open(bytes, as: Frame.self))
                        } else { throw LinkError.invalidFrame }
                        self.read(4, header: true)
                    }
                    if complete && self.generation == epoch { self.lost("Peer disconnected") }
                } catch { self.finish("Invalid or unauthenticated packet") }
            }
        }
    }

    private func accept(_ frame: Frame) throws {
        lastSeen = .now
        switch frame {
        case .hello(let nonce, let recover, let remotePurpose) where peerChallenge == nil:
            // Older versions omit the purpose. Two current peers must agree before admission.
            if let remotePurpose, remotePurpose != purpose { throw LinkError.invalidFrame }
            if established && recover != true { throw LinkError.invalidFrame }
            supportsRecovery = supportsRecovery && recover == true
            peerChallenge = nonce
            if !manual { try write(.confirm(nonce)) }
        case .confirm(let nonce) where !ready && !awaitingResume && !pending && peerChallenge != nil && nonce == challenge:
            if isRecovering, let peerChallenge {
                awaitingResume = true
                try write(.resume(peerChallenge, received))
            } else if manual, let channel {
                pending = true
                timeout(seconds: 60)
                progress("Waiting for host approval…")
                onApprovalRequested?(Self.fingerprint(channel.peerKey))
            } else { connected() }
        case .resume(let nonce, let count) where awaitingResume && nonce == challenge:
            guard let peerChallenge else { throw LinkError.invalidFrame }
            try acknowledge(count)
            for (offset, bytes) in outbox.enumerated() {
                let value = try JSONDecoder().decode(Value.self, from: bytes)
                try write(.payload(peerChallenge, acknowledged + offset, value))
            }
            connected()
        case .receipt(let nonce, let count) where ready && supportsRecovery && nonce == challenge:
            try acknowledge(count)
        case .heartbeat(let nonce) where ready && supportsRecovery && nonce == challenge:
            break
        case .goodbye(let nonce) where ready && nonce == challenge:
            finish("Peer left")
        case .payload(let nonce, let sequence, let value)
            where ready && nonce == challenge && sequence == received:
            received += 1
            emit(.received(value))
            if supportsRecovery, let peerChallenge, !ended { try write(.receipt(peerChallenge, received)) }
        default: throw LinkError.invalidFrame
        }
    }

    private func connected() {
        ready = true
        established = true
        awaitingResume = false
        manual = false
        attempts = 0
        expiry?.cancel()
        timer?.cancel()
        listener?.cancel()
        listener = nil
        if supportsRecovery { watchConnection() }
        if isRecovering {
            isRecovering = false
            onRecoveryChange?(false)
        } else { emit(.connected) }
    }

    private func emit(_ event: Event) {
        if case .dropped = output.yield(event) { finish("Event buffer full") }
    }

    private func acknowledge(_ count: Int) throws {
        guard count >= acknowledged, count <= sent else { throw LinkError.invalidFrame }
        outbox.removeFirst(count - acknowledged)
        acknowledged = count
    }

    private func watchConnection() {
        lastSeen = .now
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, self.ready, !self.ended, let peer = self.peerChallenge else { return }
                if self.lastSeen.duration(to: .now) >= .seconds(12) {
                    self.lost("Heartbeat timed out")
                    return
                }
                do { try self.write(.heartbeat(peer)) } catch { self.lost("Heartbeat failed") }
            }
        }
    }

    /// Interrupt this socket without leaving the session, for diagnostics.
    public func simulateInterruption() {
        if ready && supportsRecovery { lost("Simulated interruption") }
    }

    private func lost(_ reason: String) {
        guard !ended else { return }
        guard established, supportsRecovery, resumeStream else { finish(reason); return }
        generation += 1
        heartbeat?.cancel()
        timer?.cancel()
        retry?.cancel()
        socket?.cancel()
        socket = nil
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
        ready = false
        if !isRecovering {
            // Keep the same rendezvous name even if a resume handshake is interrupted.
            if recoveryName == nil { recoveryName = (advertising ? challenge : peerChallenge)?.uuidString }
            isRecovering = true
            let window = recoveryWindow
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: window) } catch { return }
                self?.finish("Recovery window expired")
            }
            onRecoveryChange?(true)
        }
        awaitingResume = false
        peerChallenge = nil
        challenge = UUID()
        let delay = min(4, 1 << min(attempts, 2))
        attempts += 1
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !self.ended, self.isRecovering else { return }
            self.started = false
            do {
                if self.advertising { try self.listen() } else { try self.connect() }
            } catch { self.lost("Retry failed") }
        }
    }

    /// Ends this session and cancels local retries. Create another link for a new game.
    public func close() {
        if ready, supportsRecovery, let peerChallenge, let socket {
            // Flush the final encrypted leave marker before cancelling the stream.
            try? write(.goodbye(peerChallenge))
            self.socket = nil
            socket.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in socket.cancel() })
        }
        finish("Closed")
    }

    private func finish(_ reason: String) {
        guard !ended else { return }
        Logger(subsystem: "StitchRelay", category: "Nearby").info("Closed: \(reason, privacy: .private)")
        ended = true
        generation += 1
        ready = false
        isRecovering = false
        heartbeat?.cancel()
        retry?.cancel()
        expiry?.cancel()
        outbox.removeAll()
        offer = nil
        invitation = nil
        reply = nil
        browser?.cancel()
        browser = nil
        timer?.cancel()
        listener?.cancel()
        listener = nil
        socket?.cancel()
        socket = nil
        output.yield(.closed(reason))
        output.finish()
    }
}
