import Foundation
import Testing
import StitchRelay

@MainActor
private func waitForRoom(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition())
}

@Test @MainActor func roomRules() throws {
    let room = NearbyRoom<Int>()
    #expect(throws: RelayError.invalidCapacity) { try room.host(identity: .init(), name: "A", capacity: 1) }
    #expect(throws: RoomError.invalidName) { try room.host(identity: .init(), name: "  ") }
    try room.host(identity: .init(), name: " Host ")
    #expect(room.players.first?.name == "Host")
    try room.setReady(true)
    #expect(throws: RoomError.notReady) { try room.startRound() }
    #expect(throws: RoomError.notReady) { try room.send(1) }
    let id = try #require(room.playerID)
    #expect(throws: RoomError.invalidPlayer) { try room.remove(id) }
    room.leave()
    #expect(room.players.isEmpty && room.room == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func fourPlayerRoom() async throws {
    let host = NearbyRoom<Int>()
    let clients = [host, NearbyRoom<Int>(), NearbyRoom<Int>(), NearbyRoom<Int>()]
    defer { clients.forEach { $0.leave() } }
    try host.host(identity: .init(), name: "Host", capacity: 4)
    var received = [[Int]](repeating: [], count: 4)
    for (i, client) in clients.enumerated() {
        client.onMessage = { _, value in received[i].append(value) }
        guard i > 0 else { continue }
        try host.invite(approval: i == 2 ? .manual : .automatic)
        try await waitForRoom { host.invitation != nil }
        let link = try #require(host.invitation)
        try client.join(link, identity: .init(), name: "Guest \(i)")
        if i == 2 {
            try await waitForRoom { host.approvalCode != nil }
            #expect(host.approvalCode == client.verificationCode)
            try host.decide(allow: true)
        }
        try await waitForRoom { client.players.count == i + 1 }
    }
    try await waitForRoom { clients.allSatisfy { $0.players == host.players } }
    #expect(throws: RelayError.roomFull) { try host.invite() }
    #expect(throws: RoomError.hostOnly) { try clients[1].startRound() }
    for client in clients { try client.setReady(true) }
    try await waitForRoom { host.canStart }
    try host.startRound()
    try await waitForRoom { clients.allSatisfy { $0.round == host.round } }
    try clients[2].send(6)
    try await waitForRoom { received.allSatisfy { $0 == [6] } }
    try host.send(4)
    try await waitForRoom { received.allSatisfy { $0 == [6, 4] } }
    clients[3].leave()
    try await waitForRoom { clients.prefix(3).allSatisfy { $0.round == nil && $0.players.count == 3 } }
    #expect(host.players.allSatisfy { !$0.ready })
    let id = try #require(clients[1].playerID)
    try host.remove(id)
    try await waitForRoom { clients[1].room == nil && clients[2].players.count == 2 }
    host.leave()
    try await waitForRoom { clients[2].room == nil }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func invitationLifecycle() async throws {
    let host = NearbyRoom<String>(), guest = NearbyRoom<String>(), second = NearbyRoom<String>()
    let device = DeviceIdentity()
    defer { host.leave(); guest.leave(); second.leave() }
    try host.host(identity: .init(), name: "Host")
    try host.invite()
    try await waitForRoom { host.invitation != nil }
    let cancelled = try #require(host.invitation)
    host.cancelInvitation()
    #expect(!host.inviting && host.invitation == nil)
    try host.invite(approval: .manual)
    try await waitForRoom { host.invitation != nil }
    let manual = try #require(host.invitation)
    #expect(cancelled != manual)
    try guest.join(manual, identity: device, name: "Guest")
    try await waitForRoom { host.approvalCode != nil }
    try host.decide(allow: false)
    try await waitForRoom { !guest.joining }
    #expect(guest.room == nil && host.players.count == 1)
    try host.invite()
    try await waitForRoom { host.invitation != nil }
    try guest.join(try #require(host.invitation), identity: device, name: "Guest")
    try await waitForRoom { guest.room != nil }
    try host.invite()
    try await waitForRoom { host.invitation != nil }
    try second.join(try #require(host.invitation), identity: device, name: "Duplicate")
    try await waitForRoom { !second.joining && !host.inviting }
    #expect(second.room == nil && host.players.count == 2)
    try host.setReady(true)
    try guest.setReady(true)
    try await waitForRoom { host.canStart }
    try host.startRound()
    try await waitForRoom { guest.round != nil }
    #expect(throws: RoomError.payloadTooLarge) { try guest.send(String(repeating: "a", count: 32769)) }
    try host.endRound()
    try await waitForRoom { guest.round == nil && guest.players.allSatisfy { !$0.ready } }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func interruptedSeatRemainsReserved() async throws {
    let host = NearbyRoom<Int>(), guest = NearbyRoom<Int>(), duplicate = NearbyRoom<Int>()
    let identity = DeviceIdentity()
    defer { host.leave(); guest.leave(); duplicate.leave() }
    try host.host(identity: .init(), name: "Host")
    try host.invite()
    try await waitForRoom { host.invitation != nil }
    try guest.join(try #require(host.invitation), identity: identity, name: "Guest")
    try await waitForRoom { guest.room != nil }
    let id = try #require(guest.playerID)
    try host.invite()
    try await waitForRoom { host.invitation != nil }
    let next = try #require(host.invitation)
    try host.simulateInterruption(for: id)
    #expect(host.reconnecting.contains(id))
    try duplicate.join(next, identity: identity, name: "Copy")
    try await waitForRoom { !duplicate.joining && !host.inviting }
    #expect(duplicate.room == nil && host.players.count == 2)
    try await waitForRoom { host.reconnecting.isEmpty && guest.reconnecting.isEmpty }
    #expect(guest.playerID == id && guest.players == host.players)
}
