import Foundation
import Testing
import StitchRelay

@Test func pairing() async throws {
    let host = DeviceIdentity(), guest = DeviceIdentity()
    let invite = try host.invite(roomID: UUID())
    let answer = try guest.respond(to: invite.link)
    let channel = try await invite.accept(answer.reply)
    #expect(channel.peerKey == guest.publicKey)
    #expect(answer.channel.peerKey == host.publicKey)
    let packet = try channel.seal("ready")
    #expect(try answer.channel.open(packet, as: String.self) == "ready")
    #expect(try channel.open(answer.channel.seal(9), as: Int.self) == 9)
    await #expect(throws: PairingError.consumed) { try await invite.accept(answer.reply) }
}

@Test func invitationScope() async throws {
    let host = DeviceIdentity(), guest = DeviceIdentity()
    let first = try host.invite(roomID: UUID())
    let second = try host.invite(roomID: UUID())
    let answer = try guest.respond(to: first.link)
    await #expect(throws: PairingError.wrongPeer) { try await second.accept(answer.reply) }
    #expect(throws: PairingError.wrongPeer) { try host.respond(to: first.link) }
    #expect(throws: PairingError.invalidCode) { try guest.respond(to: answer.reply) }
}

@Test func expiredInvitationIsRejected() throws {
    let invite = try DeviceIdentity().invite(roomID: UUID())
    let encoded = try #require(invite.link.fragment)
    let data = try #require(Data(base64Encoded: encoded.replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")))
    var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    fields["expires"] = 1
    let expired = try JSONSerialization.data(withJSONObject: fields).base64EncodedString()
    let url = try #require(URL(string: "stitchrelay://v1/invite#" + expired))
    #expect(throws: PairingError.expired) { try DeviceIdentity().respond(to: url) }
}

@Test func simultaneousAcceptanceIsSingleUse() async throws {
    let invite = try DeviceIdentity().invite(roomID: UUID())
    let a = try DeviceIdentity().respond(to: invite.link)
    let b = try DeviceIdentity().respond(to: invite.link)
    let results = await withTaskGroup(of: Bool.self) { group in
        for url in [a.reply, b.reply] {
            group.addTask { (try? await invite.accept(url)) != nil }
        }
        var accepted = 0
        for await success in group where success { accepted += 1 }
        return accepted
    }
    #expect(results == 1)
}
