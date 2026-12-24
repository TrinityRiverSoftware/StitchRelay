import Foundation
import CryptoKit
import Network
import OSLog

/// A single, ordered, encrypted TCP connection for one paired room.
/// Retain the link until close(). Create a new link after disconnection.
@MainActor public final class NearbyLink<Value: Codable & Sendable> {
    public enum Event: Sendable {
        case listening, connected, received(Value), closed(String)
    }

    public enum LinkError: Error { case unavailable, oversized, invalidFrame }

    public let events: AsyncStream<Event>
    private let output: AsyncStream<Event>.Continuation
    private var channel: PairedChannel?
    private var offer: ScanOffer?
    private var reply: Data?
    private var manual = false
    private var pending = false
    public let roomID: UUID
    public private(set) var invitation: URL?
    public private(set) var verificationCode: String?
    public var onApprovalRequested: ((String) -> Void)?
    public var pairedChannel: PairedChannel? { ready ? channel : nil }
    private let challenge = UUID()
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
        Logger(subsystem: "StitchRelay", category: "Nearby").info("\(message, privacy: .public)")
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
    private var name: String { roomID.uuidString }
    var port: NWEndpoint.Port? { listener?.port }

    private enum Frame: Codable {
        case hello(UUID)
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
                    guard let self, !self.ended, self.socket == nil else { return }
                    guard registered == self.name else {
                        self.finish("Room name already in use. Create a new invitation.")
                        return
                    }
                    self.emit(.listening)
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, !self.ended, self.socket == nil else { connection.cancel(); return }
                self.attach(connection)
            }
        }
        server.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.listener != nil else { return }
                switch state {
                case .ready where !advertise: self.emit(.listening)
                case .waiting(let error): self.waiting(error)
                case .failed(let error): self.finish(error.localizedDescription)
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
        let search = NWBrowser(for: .bonjour(type: service, domain: nil), using: parameters)
        browser = search
        search.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.browser != nil else { return }
                switch state {
                case .waiting(let error): self.waiting(error)
                case .failed(let error): self.finish("Bonjour discovery failed (\(error))")
                default: break
                }
            }
        }
        search.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self, let browser = self.browser, !self.ended else { return }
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
        attach(NWConnection(to: endpoint, using: .tcp))
    }

    private func timeout(seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.finish("Timed out. Last step: \(self.stage)")
        }
    }

    private func attach(_ connection: NWConnection) {
        progress("Room found. Opening TCP connection…")
        socket = connection
        timeout(seconds: 30)
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, !self.ended else { return }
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
                        if self.channel != nil { try self.write(.hello(self.challenge)) }
                        self.read(4, header: true)
                    } catch { self.finish("Handshake failed") }
                case .failed(let error): self.finish(error.localizedDescription)
                default: break
                }
            }
        }
        connection.start(queue: queue)
    }

    public func send(_ value: Value) throws {
        guard ready, !ended, let peerChallenge else { throw LinkError.unavailable }
        try write(.payload(peerChallenge, sent, value))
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
        socket.send(content: packet, completion: .contentProcessed { [weak self] error in
            if let error { Task { @MainActor in self?.finish(error.localizedDescription) } }
        })
    }

    private func read(_ count: Int, header: Bool) {
        socket?.receive(minimumIncompleteLength: count, maximumLength: count) {
            [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                guard let bytes, bytes.count == count else {
                    self.finish(error?.localizedDescription ?? "Peer disconnected")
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
                            try self.write(.hello(self.challenge))
                        } else if let channel = self.channel {
                            try self.accept(channel.open(bytes, as: Frame.self))
                        } else { throw LinkError.invalidFrame }
                        self.read(4, header: true)
                    }
                    if complete { self.finish("Peer disconnected") }
                } catch { self.finish("Invalid or unauthenticated packet") }
            }
        }
    }

    private func accept(_ frame: Frame) throws {
        switch frame {
        case .hello(let nonce) where peerChallenge == nil:
            peerChallenge = nonce
            if !manual { try write(.confirm(nonce)) }
        case .confirm(let nonce) where !ready && !pending && peerChallenge != nil && nonce == challenge:
            if manual, let channel {
                pending = true
                timeout(seconds: 60)
                progress("Waiting for host approval…")
                onApprovalRequested?(Self.fingerprint(channel.peerKey))
            } else { connected() }
        case .payload(let nonce, let sequence, let value)
            where ready && nonce == challenge && sequence == received:
            received += 1
            emit(.received(value))
        default: throw LinkError.invalidFrame
        }
    }

    private func connected() {
        ready = true
        timer?.cancel()
        listener?.cancel()
        listener = nil
        emit(.connected)
    }

    private func emit(_ event: Event) {
        if case .dropped = output.yield(event) { finish("Event buffer full") }
    }

    public func close() { finish("Closed") }

    private func finish(_ reason: String) {
        guard !ended else { return }
        Logger(subsystem: "StitchRelay", category: "Nearby").info("Closed: \(reason, privacy: .public)")
        ended = true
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
