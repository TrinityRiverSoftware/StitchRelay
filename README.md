# StitchRelay

StitchRelay is an experimental Swift 6 package for local multiplayer sessions and QR-paired games over a shared network. It supports iOS 16+ and macOS 13+. Nearby play requires a local network that permits Bonjour and peer traffic. Internet relaying is not included.

## Try StitchRelay Lab

Open [RelayDemo.xcodeproj](Examples/RelayDemo/RelayDemo.xcodeproj) in Xcode and run the iOS app on an iPhone simulator or device. No account or server is needed.

1. In **Local**, tap each seat to mark both players ready. Readiness is optional.
2. In **Demos**, play tic-tac-toe by alternating turns on one screen. Switch to dice, counter, chat or checklist to send actions as either player.
3. In **Monitor**, add 500 ms of delay and enable **Drop next action**. Return to the board and tap an empty square twice, waiting for the delay between taps. The first attempt leaves the board unchanged. The second places the mark. Inspect the event log for both outcomes.
4. Disconnect in **Local** and reopen. The app creates a fresh room and temporary keys. Demo state and counters live in memory across room changes. Restart the app to clear them.

Each action travels through LocalRelay between two seats in the same process. The shared display updates after the receiving seat decrypts the action. Delivery time includes simulated delay and local processing. The monitor keeps 100 events and omits chat content. The separate **Pair** tab runs an independent two-device match. Monitor controls affect only the single-device demos.

Run `swift test` from the repository root to exercise the library and Lab model. The example model is a test dependency and is excluded from the StitchRelay library product.

## Multiplayer rooms · 0.5.0

Open **Lobby** on two to eight devices on the same local network. Enter a player name on each. The host selects the total number of seats and taps **Create room**, then **Invite next player**. Each guest scans a fresh code in Lobby. The Pair tab uses separate two-player invitations.

1. Optionally enable host approval before creating an invitation. Compare codes and approve the guest.
2. Tap **Ready up** on every device, including the host. With at least two players and no pending invitation, the host can start without filling every seat.
3. Each player rolls once. The highest roll wins and ties are shown. The host can return everyone to the lobby.
4. Swipe left on a guest to remove them. A departure during a round returns everyone to the lobby and clears readiness. Closing the host ends the room.

### Using NearbyRoom

Hold one instance per device on the main actor. Use the same Codable and Sendable game message type on each device.

```swift
let lobby = NearbyRoom<Int>()
let identity = try DeviceIdentity.persistent(service: "com.example.game")
lobby.onMessage = { sender, roll in print(sender, roll) }

// Host only. Observe lobby.invitation and display the URL when published.
try lobby.host(identity: identity, name: "Sam", capacity: 4)
try lobby.invite()

// On a guest instead, call try lobby.join(url, identity: identity, name: "Jo").
// Once admitted, each participant calls try lobby.setReady(true).
// The host calls try lobby.startRound() when lobby.canStart is true.
// During the round, try lobby.send(6) sends a roll to everyone.
```

Observe the published roster, round ID and connection status. For manual admission, use `invite(approval: .manual)`, compare `approvalCode` with the guest’s `verificationCode`, then call `decide(allow:)`. Cancel unused invitations with `cancelInvitation()`. Call `leave()` before discarding the room.

Every guest has an encrypted connection to the host. The host reads and forwards game messages in order to all participants, including the sender. The host assigns sender IDs from the connection. Player names are display labels and can repeat. A device identity can occupy only one seat. Messages are limited to 32 KiB of encoded JSON. Game rules and fair play remain the app’s responsibility. The sample uses client-generated rolls. There is no automatic reconnection, host migration or offline storage.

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

Install the updated demo on both iPhones. Use the same Wi-Fi and automatic clock settings. Open **Pair** on both devices and allow Camera and Local Network access when prompted. The host chooses a mode and taps **Create invitation**. The guest taps **Scan invitation**.

- **Automatic** (default) — scan once and the game starts. Anyone who obtains the invitation and can reach the host can join first. Keep the QR and link private.
- **Host approval** — scan once, compare the guest verification code on both screens and tap **Allow player** or **Decline**. Declining closes the room. Create a fresh invitation to try again.
- **Mutual verification** — the guest shows a reply QR for the host to scan. This also works with the original two-scan flow.

The QR appears once the advertising device has published its room. Share and paste links only through trusted channels. The custom links are parsed inside the app and do not auto-launch it.

The app stores a device key in the local Keychain. Each app should supply its own service name. An invitation lasts five minutes and can be accepted once. Reset discards the in-memory exchange. After both peers confirm their keys, the board appears. The host plays X first. The guest plays O. Only the host can start a rematch after a win or draw. Leaving closes the socket. Keep both apps open during setup. If the connection times out, check the last step shown on each screen.

- **Publishing or looking for a room** — check Local Network access for both apps, use the same Wi-Fi and avoid networks with client isolation.
- **Opening TCP connection** — the service was discovered but the endpoint has not connected.
- **Confirming pairing keys** — TCP connected but the encrypted exchange did not finish.

After a connected match drops, retry on the guest first, then the host. If initial setup fails, reset and create a fresh invitation. Retry keeps the pairing in memory and starts a fresh game. Resetting either app clears that pairing.

### One scan

Run these steps on the main actor. Each device uses its own Keychain identity. Keep the link alive and consume its events as described below.

```swift
// Host
let host = try NearbyLink<Int>.host(identity: identity)
try host.listen()
// Show host.invitation only after receiving .listening.

// Guest, after scanning the URL
let guest = try NearbyLink<Int>.join(scannedURL, identity: identity)
try guest.connect()
```

For manual approval pass `approval: .manual` to `host`. Set `host.onApprovalRequested` before listening. Compare the callback code with `guest.verificationCode` and call `try host.decide(allow: true)` or `try host.decide(allow: false)`. Approval times out after 60 seconds. The QR contains a random single-use key that protects the guest public key during setup. Only the room UUID is advertised through Bonjour.

### Two scans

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

Add `NSLocalNetworkUsageDescription` and the `_stitchrelay._tcp` entry in `NSBonjourServices` to your app, as shown in [Info.plist](Examples/RelayDemo/Info.plist). Add camera usage text if scanning QR codes. For one scan the host listens and the guest connects. For two scans the guest listens and the host connects after accepting the reply. The following example starts a link from an already paired channel. Use the same Codable and Sendable type on both devices.

```swift
@MainActor
func start(channel: PairedChannel, hosting: Bool) throws -> NearbyLink<Int> {
    let link = NearbyLink<Int>(channel: channel)
    if hosting { try link.connect() } else { try link.listen() }
    return link
}
```

Keep the link alive and consume its `events` stream from one task. Wait for `.connected` before calling `try link.send(4)`. Handle `.received(let square)` and `.closed(let reason)`. Call `close()` when leaving. See [NearbyMatch](Examples/RelayDemo/Model/Lab.swift) for a full example.

The listening device advertises a room UUID on the LAN. Both sides exchange encrypted challenges before accepting ordered payloads bound to that connection. Frames are limited to 64 KiB after encryption. A send queues data locally. An invalid frame or a full 128-event buffer closes the connection. The first inbound connection occupies the listener slot during negotiation, so another local client can interrupt setup. Automatic reconnection and offline queues are not provided.

Run `STITCH_BONJOUR_TEST=1 swift test` to include Bonjour discovery, a full game, a rematch and disconnect checks on one Mac. Physical-device testing also exercises camera permissions, local network privacy and the Wi-Fi access point.

Use semantic version tags when publishing. Before 1.0, minor releases may change the API. Envelope versions evolve independently.
