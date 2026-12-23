import Foundation
import Testing
import StitchRelay

@Test func routing() async throws {
    let relay = LocalRelay()
    let host = try await relay.create()
    let guest = try await relay.join(host.room.id)
    let other = try await relay.create()
    try await host.send(1)
    try await host.send(2)
    try await guest.send(3)
    await host.leave()
    await other.leave()
    var values = [Int]()
    for await message in guest.messages {
        #expect(message.sender == host.playerID)
        values.append(try message.decode(Int.self))
    }
    #expect(values == [1, 2])
    var replies = [Int]()
    for await message in host.messages { replies.append(try message.decode(Int.self)) }
    #expect(replies == [3])
    for await _ in other.messages { Issue.record("Cross-room delivery") }
}

@Test func lifecycle() async throws {
    let relay = LocalRelay()
    await #expect(throws: RelayError.invalidCapacity) { try await relay.create(capacity: 1) }
    let host = try await relay.create()
    let guest = try await relay.join(host.room.id)
    await #expect(throws: RelayError.roomFull) { try await relay.join(host.room.id) }
    await guest.leave()
    await #expect(throws: RelayError.disconnected) { try await guest.send(1) }
    let replacement = try await relay.join(host.room.id)
    await host.leave()
    await #expect(throws: RelayError.disconnected) { try await replacement.send(1) }
    await #expect(throws: RelayError.unknownRoom) { try await relay.join(host.room.id) }
}

@Test func wireFormat() throws {
    let message = try Message(roomID: UUID(), sender: UUID(), value: "ready")
    let data = try JSONEncoder().encode(message)
    #expect(try JSONDecoder().decode(Message.self, from: data) == message)
    #expect(throws: DecodingError.self) { try message.decode(Int.self) }
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["version"] = 2
    let future = try JSONDecoder().decode(Message.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: RelayError.unsupportedVersion) { try future.decode(String.self) }
}
