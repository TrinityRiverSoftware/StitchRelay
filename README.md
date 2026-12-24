# StitchRelay 0.4.0

StitchRelay is an experimental Swift 6 package for local multiplayer sessions and QR-paired games over a shared network. It supports iOS 16+ and macOS 13+. Nearby play requires a local network that permits Bonjour and peer traffic. Internet relaying is not included.

## Try StitchRelay Lab

Open [RelayDemo.xcodeproj](Examples/RelayDemo/RelayDemo.xcodeproj) in Xcode and run the iOS app on an iPhone simulator or device. No account or server is needed.

1. In **Room**, tap each seat to mark both players ready. Readiness is optional.
2. In **Demos**, play tic-tac-toe by alternating turns on one screen. Switch to dice, counter, chat or checklist to send actions as either player.
3. In **Monitor**, add 500 ms of delay and enable **Drop next action**. Return to the board and tap an empty square twice, waiting for the delay between taps. The first attempt leaves the board unchanged. The second places the mark. Inspect the event log for both outcomes.
4. Disconnect in **Room** and reopen. The app creates a fresh room and temporary keys. Demo state and counters live in memory across room changes. Restart the app to clear them.

Each action travels through LocalRelay between two seats in the same process. The shared display updates after the receiving seat decrypts the action. Delivery time includes simulated delay and local processing. The monitor keeps 100 events and omits chat content. The separate **Pair** tab runs an independent two-device match. Monitor controls affect only the single-device demos.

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

Install the signed demo on two iPhones on the same Wi-Fi with clocks set automatically. Allow Camera and Local Network access when prompted. Open Pair on both. Create an invitation on the host. Scan it on the guest, then scan the guest reply on the host. Check that the room IDs match. You can also share and paste each link through a trusted channel. The custom links are parsed inside the app. They do not auto-launch it.

The app stores a device key in the local Keychain. Each app should supply its own service name. An invitation lasts five minutes and can be accepted once. Reset discards the in-memory exchange. After both peers confirm their keys, the board appears. The host plays X first. The guest plays O. Only the host can start a rematch after a win or draw. Leaving closes the socket. The guest reply appears after Bonjour publishes the room. Keep both apps open during setup. If the connection times out, check the last step shown on each screen.

- **Publishing or looking for a room** — check Local Network access for both apps, use the same Wi-Fi and avoid networks with client isolation.
- **Opening TCP connection** — the service was discovered but the endpoint has not connected.
- **Confirming pairing keys** — TCP connected but the encrypted exchange did not finish.

After both scans, restart the guest connection first, then retry on the host. Retry keeps the pairing in memory and starts a fresh game. Resetting either app clears that pairing.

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

Trust depends on scanning the intended player's screen or using an authenticated channel for both links. Codes carry stable public keys. Avoid public posting. CryptoKit provides Curve25519 key agreement, HKDF-SHA256 and ChaChaPoly for directional payloads. Raw PairedChannel payloads have no replay tracking. There is no forward secrecy, delivery receipt or durable peer roster. Do not use the prototype for sensitive data.

## NearbyLink

Add `NSLocalNetworkUsageDescription` and the `_stitchrelay._tcp` entry in `NSBonjourServices` to your app, as shown in [Info.plist](Examples/RelayDemo/Info.plist). Add camera usage text if scanning QR codes. The guest listens before displaying the reply. The host connects after accepting it. Use the same Codable and Sendable type on both devices.

```swift
@MainActor
func start(channel: PairedChannel, hosting: Bool) throws -> NearbyLink<Int> {
    let link = NearbyLink<Int>(channel: channel)
    if hosting { try link.connect() } else { try link.listen() }
    return link
}
```

Keep the link alive and consume its `events` stream from one task. Wait for `.connected` before calling `try link.send(4)`. Handle `.received(let square)` and `.closed(let reason)`. Call `close()` when leaving. See [NearbyMatch](Examples/RelayDemo/Model/Lab.swift) for a full example.

The guest advertises a room UUID on the LAN. Both sides exchange encrypted challenges before accepting ordered payloads bound to that connection. Frames are limited to 64 KiB after encryption. A send queues data locally. An invalid frame or a full 128-event buffer closes the connection. The first inbound connection occupies the guest slot during negotiation, so another local client can interrupt setup. Automatic reconnection and offline queues are not provided.

Run `STITCH_BONJOUR_TEST=1 swift test` to include Bonjour discovery, a full game, a rematch and disconnect checks on one Mac. Physical-device testing also exercises camera permissions, local network privacy and the Wi-Fi access point.

Use semantic version tags when publishing. Before 1.0, minor releases may change the API. Envelope versions evolve independently.
