# StitchRelay 0.2.0

The Local tab provides a local multiplayer simulation for Swift 6, iOS 16+ and macOS 13+. Both players run in one process. No server, accounts or external dependencies are required.

## Try it

Open Examples/RelayDemo/RelayDemo.xcodeproj in Xcode and select an iPhone simulator. Select Local. Roll as Host and then as Guest. Each roll should appear in the other seat’s received history exactly once. Run `swift test` in the package root for routing, lifecycle and serialization tests.

## Integrate a game

In Xcode, add the local package directory containing Package.swift and link StitchRelay to the game target. Keep a shared LocalRelay for the match. Call this example from an async throwing context.

```swift
import StitchRelay

struct Move: Codable, Sendable { let turn: Int }

func example() async throws {
    let relay: any RelayTransport = LocalRelay()
    let host = try await relay.create(capacity: 2)
    let guest = try await relay.join(host.room.id)
    try await guest.send(Move(turn: 1))
    var incoming = host.messages.makeAsyncIterator()
    if let message = await incoming.next() {
        let move = try message.decode(Move.self)
        print(message.sender, move.turn)
    }
    await host.leave()
}
```

## Session contract

RelayTransport creates and joins rooms. LocalRelay serializes membership changes and broadcasts through an actor. Capacity includes the host. A guest leaving frees a seat. The host leaving closes the room and finishes every stream. Use one reader per session and explicitly await leave on exit. Cancelling a pending stream read can disconnect the seat.

The game owns turn order, authorization, validation and state. A successful send queues a message for current peers without echoing to the sender. It provides no receipt. Local streams use unbounded memory buffers for small test messages. Avoid high-frequency traffic.

## Format and roadmap

Room JSON contains id and host UUIDs and integer capacity. Session handles stay local. Message JSON contains version (1), id, roomID, sender (UUIDs) and payload (base64 JSON bytes). Decode rejects unsupported versions. Use a Codable enum to distinguish different game events.

## Pairing in 0.2.0

Use two devices with clocks set automatically. Open Pair on both. Create an invitation on the host. Scan it on the guest, then scan the guest reply on the host. Check that the room IDs match. You can also share and paste each link through a trusted channel. The custom links are parsed inside the app. They do not auto-launch it.

The app stores a device key in the local Keychain. Each app should supply its own service name. An invitation lasts five minutes and can be accepted once. Reset discards the in-memory exchange. The guest cannot tell whether the host has accepted until a transport delivers a response.

```swift
let host = try DeviceIdentity.persistent(service: "com.example.game")
let invitation = try host.invite(roomID: UUID())
// On a separate device, use its own identity and the scanned URL.
let guest = DeviceIdentity()
let response = try guest.respond(to: invitation.link)
// Host scans response.reply.
let channel = try await invitation.accept(response.reply)
let packet = try channel.seal("ready")
let received = try response.channel.open(packet, as: String.self)
```

Trust depends on scanning the intended player's screen or using an authenticated channel for both links. Codes carry stable public keys. Avoid public posting. CryptoKit provides Curve25519 key agreement, HKDF-SHA256 and ChaChaPoly for directional payloads. There is no forward secrecy, replay tracking, proof of receipt or durable peer roster. Do not use the prototype for sensitive data. The pairing demo is independent of LocalRelay. The next milestone is moving sealed packets between devices and confirming the handshake.

Use semantic version tags when publishing. Before 1.0, minor releases may change the API. Envelope versions evolve independently.
