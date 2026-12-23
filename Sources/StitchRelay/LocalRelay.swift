import Foundation

/// In-process transport for tests and local development. Keep one relay per simulation.
public actor LocalRelay: RelayTransport {
    private struct Lobby {
        let room: Room
        var peers: [UUID: AsyncStream<Message>.Continuation] = [:]
    }
    private var rooms: [UUID: Lobby] = [:]
    public init() {}

    public func create(capacity: Int = 2) throws -> Session {
        guard capacity >= 2 else { throw RelayError.invalidCapacity }
        let room = Room(id: UUID(), host: UUID(), capacity: capacity)
        rooms[room.id] = Lobby(room: room)
        return attach(room, room.host)
    }

    public func join(_ id: UUID) throws -> Session {
        guard let lobby = rooms[id] else { throw RelayError.unknownRoom }
        guard lobby.peers.count < lobby.room.capacity else { throw RelayError.roomFull }
        return attach(lobby.room, UUID())
    }

    private func attach(_ room: Room, _ player: UUID) -> Session {
        let (stream, channel) = AsyncStream<Message>.makeStream()
        rooms[room.id]?.peers[player] = channel
        channel.onTermination = { [weak self] _ in
            Task { await self?.remove(room.id, player) }
        }
        return Session(room: room, playerID: player, messages: stream,
                       transmit: { try await self.broadcast($0) },
                       disconnect: { await self.remove(room.id, player) })
    }

    private func broadcast(_ message: Message) throws {
        guard let peers = rooms[message.roomID]?.peers,
              peers[message.sender] != nil else { throw RelayError.disconnected }
        for (id, channel) in peers where id != message.sender {
            channel.yield(message)
        }
    }

    private func remove(_ id: UUID, _ player: UUID) {
        if rooms[id]?.room.host == player {
            rooms.removeValue(forKey: id)?.peers.values.forEach { $0.finish() }
        } else {
            rooms[id]?.peers.removeValue(forKey: player)?.finish()
        }
    }
}
