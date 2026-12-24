import Testing
@testable import LabModel

@Test func boardRules() {
    var board = Board()
    board.play(0, by: 1)
    board.play(-1, by: 0)
    #expect(board.cells[0].isEmpty)
    board.play(0, by: 0)
    board.play(0, by: 1)
    #expect(board.cells[0] == "X")
    for i in [3, 1, 4, 2, 5] { board.play(i, by: board.turn) }
    #expect(board.result == "X wins")
    #expect(board.cells[5].isEmpty)
    board = Board()
    for i in [0,1,2,4,3,5,7,6,8] { board.play(i, by: board.turn) }
    #expect(board.result == "Draw")
}

@MainActor
private func deliver(_ action: Action, from seat: Int, in lab: Lab) async throws {
    await lab.send(action, from: seat)
    let deadline = ContinuousClock.now + .seconds(3)
    while lab.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    try #require(!lab.busy)
}

@Test @MainActor func encryptedLocalDemos() async throws {
    let lab = Lab()
    await lab.connect()
    let original = try #require(lab.room)
    lab.dropNext = true
    try await deliver(.move(0), from: 0, in: lab)
    #expect(lab.board.cells[0].isEmpty)
    #expect(lab.dropped == 1)
    #expect(lab.sent == 0)
    try await deliver(.move(0), from: 0, in: lab)
    try await deliver(.move(1), from: 1, in: lab)
    #expect(lab.board.cells.prefix(2) == ["X", "O"])
    try await deliver(.clear, from: 1, in: lab)
    #expect(lab.board.cells.allSatisfy { $0.isEmpty })
    try await deliver(.chat("test"), from: 1, in: lab)
    try await deliver(.ready, from: 0, in: lab)
    try await deliver(.roll(6), from: 0, in: lab)
    try await deliver(.toggle(2), from: 1, in: lab)
    try await deliver(.count(1), from: 0, in: lab)
    #expect(lab.chat == ["Guest · test"])
    #expect(lab.ready[0])
    #expect(lab.rolls[0] == 6)
    #expect(lab.checked == [2])
    #expect(lab.count == 1)
    #expect(lab.sent == 8 && lab.received == 8)
    await lab.close()
    await lab.send(.count(1), from: 1)
    #expect(lab.sent == 8)
    await lab.connect()
    #expect(lab.room != original)
    #expect(!lab.ready[0])
    try await deliver(.count(-1), from: 1, in: lab)
    #expect(lab.count == 0)
    await lab.close()
}

@MainActor
private func waitForMatch(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition())
}

import Foundation
import StitchRelay

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func nearbyGame() async throws {
    let offer = try DeviceIdentity().invite(roomID: UUID())
    let reply = try DeviceIdentity().respond(to: offer.link)
    let host = NearbyMatch(), guest = NearbyMatch()
    defer { host.reset(); guest.reset() }
    guest.start(reply.channel, host: false)
    host.start(try await offer.accept(reply.reply), host: true)
    try await waitForMatch { host.connected && guest.connected }
    guest.send(.play(8))
    #expect(guest.board.cells[8].isEmpty)
    for (turn, cell) in [0, 3, 1, 4, 2].enumerated() {
        (turn.isMultiple(of: 2) ? host : guest).send(.play(cell))
        try await waitForMatch { !host.board.cells[cell].isEmpty && host.board.cells == guest.board.cells }
    }
    #expect(host.board.result == "X wins" && guest.board.result == "X wins")
    guest.send(.rematch)
    #expect(guest.board.result != nil)
    host.send(.rematch)
    try await waitForMatch { guest.board.result == nil && host.board.cells == guest.board.cells }
    guest.reset()
    try await waitForMatch { host.ended && !host.connected }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func retryWithoutRescanning() async throws {
    let offer = try DeviceIdentity().invite(roomID: UUID())
    let reply = try DeviceIdentity().respond(to: offer.link)
    let accepted = try await offer.accept(reply.reply)
    let host = NearbyMatch(), guest = NearbyMatch()
    defer { host.reset(); guest.reset() }
    for _ in 0..<2 {
        guest.start(reply.channel, host: false)
        try await waitForMatch { guest.published }
        host.start(accepted, host: true)
        try await waitForMatch { host.connected && guest.connected }
        host.send(.play(0))
        try await waitForMatch { guest.board.cells[0] == "X" }
        host.reset()
        try await waitForMatch { guest.ended }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"),
      arguments: ["automatic", "approve", "decline"])
@MainActor func oneScanMatch(_ mode: String) async throws {
    let host = NearbyMatch(), guest = NearbyMatch()
    defer { host.reset(); guest.reset() }
    try host.create(DeviceIdentity(), approval: mode == "automatic" ? .automatic : .manual)
    try await waitForMatch { host.invitation != nil }
    let url = try #require(host.invitation)
    try guest.join(url, identity: DeviceIdentity())
    if mode != "automatic" {
        try await waitForMatch { host.approvalCode != nil }
        #expect(host.approvalCode == guest.guestCode)
        #expect(!host.connected && !guest.connected)
        host.send(.play(4))
        #expect(host.board.cells[4].isEmpty)
        host.decide(mode == "approve")
        if mode == "decline" {
            try await waitForMatch { host.ended && guest.ended }
            #expect(host.retryChannel == nil && guest.retryChannel == nil)
            return
        }
    }
    try await waitForMatch { host.connected && guest.connected }
    #expect(host.activeRoom == guest.activeRoom)
    #expect(host.invitation == nil && host.approvalCode == nil)
    host.send(.play(4))
    try await waitForMatch { guest.board.cells[4] == "X" }
    guest.send(.play(0))
    try await waitForMatch { host.board.cells[0] == "O" }
}
