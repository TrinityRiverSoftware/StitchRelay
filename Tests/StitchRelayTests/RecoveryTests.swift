import Foundation
import Testing
@testable import StitchRelay

@MainActor
private func eventually(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition())
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor struct RecoveryTests {
    @Test func resumeOrderedTraffic() async throws {
        let host = try NearbyLink<Int>.host(identity: .init(), approval: .manual)
        let guest = try NearbyLink<Int>.join(try #require(host.invitation), identity: .init())
        defer { host.close(); guest.close() }
        var approvals = 0
        host.onApprovalRequested = { [weak host] _ in
            approvals += 1
            try? host?.decide(allow: true)
        }
        var moves = [Int](), replies = [Int]()
        let reader = Task {
            for await event in guest.events {
                if case .received(let n) = event { moves.append(n) }
            }
        }
        let other = Task {
            for await event in host.events {
                if case .received(let n) = event { replies.append(n) }
            }
        }
        defer { reader.cancel(); other.cancel() }
        try host.listen()
        try guest.connect()
        try await eventually { host.pairedChannel != nil && guest.pairedChannel != nil }
        for i in 0..<2 {
            try host.send(2*i)
            host.simulateInterruption()
            try host.send(2*i+1)
            try guest.send(i)
            try await eventually { moves.count == 2*i+2 && replies.count == i+1 }
        }
        #expect(moves == [0,1,2,3])
        #expect(replies == [0,1])
        #expect(approvals == 1)
        #expect(!host.isRecovering && !guest.isRecovering)
    }

    @Test func deadlineAndQueueLimit() async throws {
        let host = try NearbyLink<Int>.host(identity: .init())
        let guest = try NearbyLink<Int>.join(try #require(host.invitation), identity: .init())
        defer { host.close(); guest.close() }
        host.recoveryWindow = .milliseconds(300)
        try host.listen()
        try guest.connect()
        try await eventually { host.pairedChannel != nil && guest.pairedChannel != nil }
        host.simulateInterruption()
        for i in 0..<64 { try host.send(i) }
        #expect(throws: NearbyLink<Int>.LinkError.queueFull) { try host.send(65) }
        try await eventually { !host.isRecovering }
        #expect(throws: NearbyLink<Int>.LinkError.unavailable) { try host.send(1) }
    }
}

@testable import LabModel

extension RecoveryTests {
    @Test func preservesBoardAndTurn() async throws {
        let host = NearbyMatch(), guest = NearbyMatch()
        defer { host.reset(); guest.reset() }
        try host.create(.init(), approval: .automatic)
        try await eventually { host.invitation != nil }
        try guest.join(try #require(host.invitation), identity: .init())
        try await eventually { host.connected && guest.connected }
        host.send(.play(4))
        try await eventually { guest.board.cells[4] == "X" }
        guest.simulateInterruption()
        #expect(guest.recovering)
        guest.send(.play(2))
        #expect(guest.board.cells[2].isEmpty)
        try await eventually { !guest.recovering && !host.recovering }
        #expect(guest.connected && host.connected)
        #expect(guest.board.turn == 1 && guest.board.cells[4] == "X")
        guest.send(.play(0))
        try await eventually { host.board.cells[0] == "O" }
        #expect(guest.board.cells == host.board.cells)
    }

    @Test func preservesSeatsAndRound() async throws {
        let host = NearbyRoom<Int>(), guest = NearbyRoom<Int>(), observer = NearbyRoom<Int>()
        defer { guest.leave(); observer.leave(); host.leave() }
        try host.host(identity: .init(), name: "Host", capacity: 3)
        for (index, client) in [guest, observer].enumerated() {
            try host.invite()
            try await eventually { host.invitation != nil }
            try client.join(try #require(host.invitation), identity: .init(), name: "Seat \(index)")
            try await eventually { client.room != nil }
            try client.setReady(true)
        }
        try host.setReady(true)
        try await eventually { host.canStart }
        try host.startRound()
        let token = try #require(host.round)
        let id = try #require(guest.playerID)
        try await eventually { guest.round == token && observer.round == token }
        var moves = [Int]()
        guest.onMessage = { _, move in moves.append(move) }
        try guest.simulateInterruption(for: id)
        try await eventually { observer.reconnecting.contains(id) }
        try host.send(4)
        try guest.send(2)
        try await eventually { moves == [4, 2] && observer.reconnecting.isEmpty }
        #expect(guest.round == token && host.round == token)
        #expect(guest.playerID == id && guest.players == host.players)
        #expect(host.reconnecting.isEmpty && guest.reconnecting.isEmpty)
    }
}
