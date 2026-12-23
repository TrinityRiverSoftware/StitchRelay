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
