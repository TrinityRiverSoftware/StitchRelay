import Foundation
import Network
import Testing
@testable import StitchRelay

@MainActor
private func exerciseLink(bonjour: Bool) async throws {
    let offer = try DeviceIdentity().invite(roomID: UUID())
    let reply = try DeviceIdentity().respond(to: offer.link)
    let host = NearbyLink<String>(channel: try await offer.accept(reply.reply))
    let guest = NearbyLink<String>(channel: reply.channel)
    let watchdog = Task {
        try await Task.sleep(for: .seconds(10))
        host.close()
        guest.close()
    }
    defer { watchdog.cancel(); host.close(); guest.close() }
    var incoming = guest.events.makeAsyncIterator()
    var replies = host.events.makeAsyncIterator()
    #expect(throws: NearbyLink<String>.LinkError.self) { try host.send("early") }
    try guest.listen(advertise: bonjour)
    guard case .listening = await incoming.next() else { Issue.record("Listener failed"); return }
    if bonjour {
        try host.connect()
    } else {
        let port = try #require(guest.port)
        try host.connect(to: .hostPort(host: "127.0.0.1", port: port))
    }
    guard case .connected = await replies.next(), case .connected = await incoming.next() else {
        Issue.record("Pair confirmation failed"); return
    }
    #expect(throws: NearbyLink<String>.LinkError.self) { try host.send(String(repeating: "x", count: 70000)) }
    for i in 0..<10 { try host.send("move \(i)") }
    for i in 0..<10 {
        guard case .received(let text) = await incoming.next() else { Issue.record("Missing move"); return }
        #expect(text == "move \(i)")
    }
    try guest.send("reply")
    guard case .received("reply") = await replies.next() else { Issue.record("Missing reply"); return }
    host.close()
    guard case .closed = await incoming.next() else { Issue.record("Missing disconnect"); return }
    #expect(throws: NearbyLink<String>.LinkError.self) { try guest.send("late") }
}

@Test func tcpRoundTrip() async throws { try await exerciseLink(bonjour: false) }

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
func bonjourRoundTrip() async throws { try await exerciseLink(bonjour: true) }

@Test @MainActor func oneScanInvitation() throws {
    let device = DeviceIdentity()
    let host = try NearbyLink<Int>.host(identity: device)
    let url = try #require(host.invitation)
    #expect(throws: PairingError.wrongPeer) { try NearbyLink<Int>.join(url, identity: device) }
    #expect(throws: NearbyLink<Int>.LinkError.self) { try host.decide(allow: true) }
    host.close()
    #expect(host.invitation == nil)
    #expect(throws: NearbyLink<Int>.LinkError.self) { try host.listen() }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STITCH_BONJOUR_TEST"] == "1"))
@MainActor func mismatchedSessionKindsDoNotConnect() async throws {
    let host = try NearbyLink<Int>.host(identity: .init())
    let url = try #require(host.invitation)
    let guest = try NearbyLink<Int>.join(url, identity: .init())
    defer { host.close(); guest.close() }
    host.purpose = .sync
    guest.purpose = .room
    let watchdog = Task {
        try await Task.sleep(for: .seconds(10))
        host.close()
        guest.close()
    }
    defer { watchdog.cancel() }
    try host.listen()
    try guest.connect()
    var rejected = false
    for await event in host.events {
        switch event {
        case .connected, .received: Issue.record("Admitted a peer for another session kind")
        case .closed(let reason): rejected = reason.contains("Invalid")
        case .listening: break
        }
    }
    #expect(rejected)
}
