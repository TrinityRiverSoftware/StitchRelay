# StitchRelay 0.1.0

Phase 1 provides a local multiplayer simulation for Swift 6, iOS 16+ and macOS 13+. Both players run in one process. No server, accounts or external dependencies are required.

## Try it

Open Examples/RelayDemo/RelayDemo.xcodeproj in Xcode and select an iPhone simulator. Roll as Host and then as Guest. Each roll should appear in the other seat’s received history exactly once. Run `swift test` in the package root for routing, lifecycle and serialization tests.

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

Room IDs are public identifiers. This release has no authentication, encryption, QR invitations, networking, replay or persistence. Do not use it to exchange secrets. Next, implement trusted pairing and a network transport, then test two physical devices on separate networks.

Use semantic version tags beginning with 0.1.0 when publishing. Before 1.0, minor releases may change the API. Envelope versions evolve independently.
