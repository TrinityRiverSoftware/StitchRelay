import Foundation

public enum RelayError: Error, Equatable {
    case invalidCapacity, roomFull, unknownRoom, disconnected, unsupportedVersion
}

public struct Room: Codable, Sendable, Equatable {
    public let id: UUID
    public let host: UUID
    public let capacity: Int
    public init(id: UUID, host: UUID, capacity: Int) {
        self.id = id
        self.host = host
        self.capacity = capacity
    }
}

public struct Message: Codable, Sendable, Equatable {
    public let version: Int
    public let id: UUID
    public let roomID: UUID
    public let sender: UUID
    public let payload: Data

    public init<T: Encodable>(roomID: UUID, sender: UUID, value: T) throws {
        version = 1
        id = UUID()
        self.roomID = roomID
        self.sender = sender
        payload = try JSONEncoder().encode(value)
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        guard version == 1 else { throw RelayError.unsupportedVersion }
        return try JSONDecoder().decode(type, from: payload)
    }
}

public protocol RelayTransport: Sendable {
    func create(capacity: Int) async throws -> Session
    func join(_ id: UUID) async throws -> Session
}

public struct Session: Sendable {
    public let room: Room
    public let playerID: UUID
    public let messages: AsyncStream<Message>
    private let transmit: @Sendable (Message) async throws -> Void
    private let disconnect: @Sendable () async -> Void

    public init(room: Room, playerID: UUID, messages: AsyncStream<Message>,
                transmit: @escaping @Sendable (Message) async throws -> Void,
                disconnect: @escaping @Sendable () async -> Void) {
        self.room = room
        self.playerID = playerID
        self.messages = messages
        self.transmit = transmit
        self.disconnect = disconnect
    }

    public func send<T: Encodable & Sendable>(_ value: T) async throws {
        try await transmit(Message(roomID: room.id, sender: playerID, value: value))
    }

    public func leave() async { await disconnect() }
}
