# StitchRelay 0.3.0

StitchRelay is an experimental Swift 6 package for local multiplayer sessions and QR pairing. It supports iOS 16+ and macOS 13+. Cross-device message transport is still in development.

## Try StitchRelay Lab

Open [RelayDemo.xcodeproj](Examples/RelayDemo/RelayDemo.xcodeproj) in Xcode and run the iOS app on an iPhone simulator or device. No account or server is needed.

1. In **Room**, tap each seat to mark both players ready. Readiness is optional.
2. In **Demos**, play tic-tac-toe by alternating turns on one screen. Switch to dice, counter, chat or checklist to send actions as either player.
3. In **Monitor**, add 500 ms of delay and enable **Drop next action**. Return to the board and tap an empty square twice, waiting for the delay between taps. The first attempt leaves the board unchanged. The second places the mark. Inspect the event log for both outcomes.
4. Disconnect in **Room** and reopen. The app creates a fresh room and temporary keys. Demo state and counters live in memory across room changes. Restart the app to clear them.

Each action travels through LocalRelay between two seats in the same process. The shared display updates after the receiving seat decrypts the action. Delivery time includes simulated delay and local processing. The monitor keeps 100 events and omits chat content. The separate **Pair** tab uses device identities for QR exchange and does not carry demo moves.

Run `swift test` from the repository root to exercise the library and Lab model. The example model is a test dependency and is excluded from the StitchRelay library product.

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

## Pairing on two devices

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
