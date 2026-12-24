import Combine
import Foundation

/// A seat with a display name and readiness. Use the ID, not the name, for game rules.
public struct RoomPlayer: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public fileprivate(set) var ready: Bool
}

/// Validation and lifecycle errors for multiplayer rooms.
public enum RoomError: Error, Equatable {
    case invalidName, hostOnly, unavailable, notReady, invalidPlayer, payloadTooLarge
}

/// The host owns membership, orders game messages and forwards them to all seats.
@MainActor public final class NearbyRoom<Value: Codable & Sendable>: ObservableObject {
    private enum Packet: Codable, Sendable {
        case enter(String)
        case roster(Room, [RoomPlayer], UUID?, Set<UUID>?)
        case ready(Bool)
        case submit(UUID, Value)
        case deliver(UUID, UUID, Value)
    }
    private typealias Link = NearbyLink<Packet>
    private static var prefix: String { "stitchrelay://v2/room#" }
    @Published public private(set) var room: Room?
    @Published public private(set) var players: [RoomPlayer] = []
    @Published public private(set) var round: UUID?
    @Published public private(set) var invitation: URL?
    @Published public private(set) var approvalCode: String?
    @Published public private(set) var verificationCode: String?
    @Published public private(set) var status = ""
    @Published public private(set) var inviting = false
    @Published public private(set) var joining = false
    @Published public private(set) var reconnecting: Set<UUID> = []
    public private(set) var playerID: UUID?
    /// Delivers host-ordered values to every participant, including the sender.
    public var onMessage: ((UUID, Value) -> Void)?
    private var identity: DeviceIdentity?
    private var links: [UUID: Link] = [:]
    private var pending: UUID?
    private var timeout: Task<Void, Never>?
    private var nickname = ""

    public init() {}

    public var isHost: Bool { room != nil && room?.host == playerID }
    /// True for the host when everyone is ready, at least two seats are filled and no admission or recovery is pending.
    public var canStart: Bool {
        isHost && reconnecting.isEmpty && round == nil && !inviting && players.count >= 2 && players.allSatisfy(\.ready)
    }

    private static func name(_ input: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 24, text.utf8.count <= 96,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { throw RoomError.invalidName }
        return text
    }

    /// Creates a host seat. Capacity includes the host and must be between 2 and 8.
    public func host(identity: DeviceIdentity, name: String, capacity: Int = 4) throws {
        guard room == nil, !joining else { throw RoomError.unavailable }
        guard (2...8).contains(capacity) else { throw RelayError.invalidCapacity }
        let label = try Self.name(name)
        let id = UUID()
        self.identity = identity
        playerID = id
        players = [RoomPlayer(id: id, name: label, ready: false)]
        room = Room(id: UUID(), host: id, capacity: capacity)
        status = "Room open"
    }

    /// Publishes a single-use invitation for one available seat. Observe invitation for the URL.
    public func invite(approval: PairingApproval = .automatic) throws {
        guard isHost, let identity, let room else { throw RoomError.hostOnly }
        guard round == nil, !inviting else { throw RoomError.unavailable }
        guard players.count < room.capacity else { throw RelayError.roomFull }
        let link = try Link.host(identity: identity, approval: approval)
        link.purpose = .room
        try link.listen()
        pending = link.roomID
        inviting = true
        status = "Publishing invitation…"
        observe(link)
    }

    /// Begins admission using a private lobby link. Observe room to know when admitted.
    public func join(_ url: URL, identity: DeviceIdentity, name: String) throws {
        guard room == nil, !joining else { throw RoomError.unavailable }
        guard url.absoluteString.utf8.count <= 1024, url.absoluteString.hasPrefix(Self.prefix),
              let raw = URL(string: ScanOffer.prefix + url.absoluteString.dropFirst(Self.prefix.count))
        else { throw PairingError.invalidCode }
        nickname = try Self.name(name)
        let link = try Link.join(raw, identity: identity)
        link.purpose = .room
        try link.connect()
        playerID = link.roomID
        verificationCode = link.verificationCode
        joining = true
        status = "Looking for the host…"
        observe(link)
    }

    /// Accepts or declines the current manual admission request.
    public func decide(allow: Bool) throws {
        guard isHost, let pending, let link = links[pending], approvalCode != nil else { throw RoomError.unavailable }
        if !allow { cancelInvitation(); return }
        try link.decide(allow: true)
        approvalCode = nil
    }

    /// Stops waiting for a new guest without removing existing players.
    public func cancelInvitation() {
        guard let pending else { return }
        links.removeValue(forKey: pending)?.close()
        clearInvitation()
        status = "Invitation cancelled"
    }

    private func clearInvitation() {
        timeout?.cancel()
        timeout = nil
        pending = nil
        inviting = false
        invitation = nil
        approvalCode = nil
    }

    private func observe(_ link: Link) {
        let id = link.roomID
        links[id] = link
        link.onRecoveryChange = { [weak self, weak link] recovering in
            guard let self, self.links[id] === link, self.players.contains(where: { $0.id == id }) else { return }
            if recovering { self.reconnecting.insert(id) }
            else { self.reconnecting.remove(id) }
            self.status = self.round == nil ? "In lobby" : "Round in progress"
            if self.isHost { self.sync() }
        }
        link.onProgress = { [weak self] text in
            guard let self, self.links[id]?.isRecovering == false else { return }
            self.status = text
        }
        link.onApprovalRequested = { [weak self] code in
            self?.invitation = nil
            self?.approvalCode = code
        }
        Task { [weak self, weak link] in
            guard let stream = link?.events else { return }
            for await event in stream {
                guard let self, let link, self.links[id] === link else { return }
                do {
                    switch event {
                    case .listening:
                        guard let raw = link.invitation else { throw RoomError.unavailable }
                        self.invitation = URL(string: Self.prefix + raw.absoluteString.dropFirst(ScanOffer.prefix.count))
                        self.status = "Waiting for one guest"
                    case .connected:
                        self.invitation = nil
                        self.timeout = Task { [weak self] in
                            try? await Task.sleep(for: .seconds(10))
                            guard !Task.isCancelled else { return }
                            self?.drop(id, reason: "Room entry timed out")
                        }
                        if self.joining { try link.send(.enter(self.nickname)) }
                    case .received(let packet): try self.receive(packet, from: id)
                    case .closed(let reason): self.drop(id, reason: reason)
                    }
                } catch { self.drop(id, reason: "Room entry or message rejected") }
            }
        }
    }

    private func receive(_ packet: Packet, from id: UUID) throws {
        if isHost, let room {
            if id == pending {
                guard case .enter(let input) = packet, let key = links[id]?.pairedChannel?.peerKey,
                      !links.contains(where: { $0.key != id && $0.value.admittedPeerKey == key })
                else { throw RoomError.invalidPlayer }
                let name = try Self.name(input)
                clearInvitation()
                players.append(RoomPlayer(id: id, name: name, ready: false))
                status = players.count == room.capacity ? "Room full" : "Room open"
                sync()
                return
            }
            switch packet {
            case .ready(let value):
                if round == nil { try updateReady(id, value) }
            case .submit(let token, let value):
                if token == round { try deliver(value, from: id, token: token) }
            default: throw RoomError.unavailable
            }
        } else {
            switch packet {
            case .roster(let info, let members, let token, let interrupted):
                guard (2...8).contains(info.capacity), members.count <= info.capacity,
                      members.first?.id == info.host, info.host != id,
                      members.contains(where: { $0.id == id }),
                      members.allSatisfy({ (try? Self.name($0.name)) == $0.name }),
                      (interrupted ?? []).isSubset(of: Set(members.map(\.id))),
                      Set(members.map(\.id)).count == members.count,
                      room == nil || room == info else { throw RoomError.invalidPlayer }
                timeout?.cancel()
                joining = false
                verificationCode = nil
                room = info
                players = members
                reconnecting = (interrupted ?? []).subtracting([id])
                if links[id]?.isRecovering == true { reconnecting.insert(id) }
                round = token
                status = token == nil ? "In lobby" : "Round in progress"
            case .deliver(let token, let sender, let value):
                guard token == round, players.contains(where: { $0.id == sender }) else { throw RoomError.invalidPlayer }
                onMessage?(sender, value)
            default: throw RoomError.unavailable
            }
        }
    }

    private func broadcast(_ packet: Packet) {
        for (id, link) in links where id != pending {
            do { try link.send(packet) } catch { link.close() }
        }
    }

    private func sync() {
        if let room { broadcast(.roster(room, players, round, reconnecting)) }
    }

    /// Updates this seat’s readiness before a round.
    public func setReady(_ value: Bool) throws {
        guard let id = playerID, room != nil, round == nil else { throw RoomError.unavailable }
        if isHost { try updateReady(id, value) }
        else { try uplink(.ready(value)) }
    }

    private func updateReady(_ id: UUID, _ value: Bool) throws {
        guard let i = players.firstIndex(where: { $0.id == id }) else { throw RoomError.invalidPlayer }
        players[i].ready = value
        sync()
    }

    /// Starts a host-controlled round when canStart is true.
    public func startRound() throws {
        guard isHost else { throw RoomError.hostOnly }
        guard canStart else { throw RoomError.notReady }
        round = UUID()
        status = "Round in progress"
        sync()
    }

    /// Ends the round and clears readiness for all participants.
    public func endRound() throws {
        guard isHost else { throw RoomError.hostOnly }
        guard round != nil else { throw RoomError.unavailable }
        resetRound()
        sync()
    }

    private func resetRound() {
        round = nil
        for i in players.indices { players[i].ready = false }
        status = "Room open"
    }

    private func uplink(_ packet: Packet) throws {
        guard let playerID, let link = links[playerID] else { throw RelayError.disconnected }
        try link.send(packet)
    }

    /// Submits a move for the current round. The JSON payload limit is 32 KiB.
    public func send(_ value: Value) throws {
        guard let round, let playerID else { throw RoomError.notReady }
        guard try JSONEncoder().encode(value).count <= 32768 else { throw RoomError.payloadTooLarge }
        if isHost { try deliver(value, from: playerID, token: round) }
        else { try uplink(.submit(round, value)) }
    }

    private func deliver(_ value: Value, from id: UUID, token: UUID) throws {
        guard try JSONEncoder().encode(value).count <= 32768 else { throw RoomError.payloadTooLarge }
        broadcast(.deliver(token, id, value))
        onMessage?(id, value)
    }

    /// Removes a guest. A departure during a round returns the remaining players to the lobby.
    public func remove(_ id: UUID) throws {
        guard isHost else { throw RoomError.hostOnly }
        guard id != playerID, players.contains(where: { $0.id == id }) else { throw RoomError.invalidPlayer }
        drop(id, reason: "Player removed")
    }

    private func drop(_ id: UUID, reason: String) {
        guard let link = links.removeValue(forKey: id) else { return }
        link.close()
        reconnecting.remove(id)
        if !isHost { leave() }
        else if pending == id { clearInvitation() }
        else {
            players.removeAll { $0.id == id }
            if round != nil { resetRound() }
            sync()
        }
        status = reason
    }

    /// Drop the selected guest connection to exercise the transport recovery path.
    public func simulateInterruption(for id: UUID) throws {
        guard let link = links[id], players.contains(where: { $0.id == id }),
              link.pairedChannel != nil else { throw RoomError.unavailable }
        link.simulateInterruption()
    }

    /// Leaves the room. When called by the host, all participants disconnect.
    public func leave() {
        reconnecting.removeAll()
        clearInvitation()
        for link in links.values { link.close() }
        links.removeAll()
        players = []
        identity = nil
        verificationCode = nil
        playerID = nil
        joining = false
        room = nil
        round = nil
        status = ""
    }
}
