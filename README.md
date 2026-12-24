# StitchRelay

StitchRelay is an experimental Swift 6 package for local multiplayer sessions and QR-paired games over a shared network. It supports iOS 16+ and macOS 13+. Nearby play requires a local network that permits Bonjour and peer traffic. Internet relaying is not included.

## Install

Requires Swift 6, iOS 16+ or macOS 13+. The package has no external dependencies. It is distributed under the [MIT license](LICENSE). This pre-1.0 release has not had an independent security audit. Review the [security notes](SECURITY.md) before sharing data.

Open the repository as a local Swift package in Xcode or choose **Add Local** in your app’s package dependencies. Link **StitchRelay** for the core API. Add **StitchRelayUI** only if you want the SwiftUI components.

Once the 0.9.0 tag is available on the remote, use the following Swift Package Manager declarations for the GitHub release.

```swift
// Package dependencies
.package(url: "https://github.com/TrinityRiverSoftware/StitchRelay.git", exact: "0.9.0")

// Target dependencies
.product(name: "StitchRelay", package: "StitchRelay"),
.product(name: "StitchRelayUI", package: "StitchRelay")
```

| Goal | Start here |
| --- | --- |
| Try the sample without signing in | [StitchRelay Lab](#try-stitchrelay-lab) |
| Simulate local messages | [LocalRelay](#integrate-a-game) |
| Pair two devices | [NearbyLink](#pairing-on-two-devices) |
| Host a game with 2–8 players | [NearbyRoom](#multiplayer-rooms) |
| Retain data after relaunch | [SyncedStore](#persistent-synchronization) |
| Build an invitation screen | [StitchRelayUI](#swiftui-components) |

Use **Product → Build Documentation** in Xcode or run `Scripts/check-docs.sh`. Read the [core guide](Sources/StitchRelay/StitchRelay.docc/GettingStarted.md), [lifecycle guide](Sources/StitchRelay/StitchRelay.docc/Lifecycle.md) and [UI guide](Sources/StitchRelayUI/StitchRelayUI.docc/StitchRelayUI.md). See the [changelog](CHANGELOG.md) and [contributor instructions](CONTRIBUTING.md).

## SwiftUI components

Add **StitchRelay** and **StitchRelayUI** to your app target in Xcode. The core product remains independent of SwiftUI. The optional UI product supports iOS 16+ and macOS 13+. Camera scanning uses VisionKit on supported iOS devices. Mac and Catalyst apps use pasted links.

| Component | Use |
| --- | --- |
| `RelayQRCode` | Display a high-contrast QR without a share action. |
| `RelayInvitationView` | Display a private QR and optional system share button. Set `allowsSharing: false` to hide sharing. |
| `RelayJoinView` | Accept a scan or pasted link for `.pairing`, `.reply`, `.room` or `.sync`. |
| `RelayScannerView` | Present your own iOS camera sheet. The callback receives raw text or nil on cancellation. |
| `RelayApprovalView` and `RelayVerificationCode` | Let the host and guest compare codes before accepting a join. |
| `RelayStatusView` and `RelaySyncStatusView` | Display connection progress or observe a synced store. |
| `RelayPlayerRow` and `RelayLobbyControls` | Show the roster, invite players, approve guests and start a round. |

### Drop-in lobby example

The parent owns the room, supplies a device identity and handles errors. This view lets a guest join an existing lobby or controls a room already created by the parent.

```swift
import SwiftUI
import StitchRelay
import StitchRelayUI

struct GameLobby: View {
    @ObservedObject var lobby: NearbyRoom<Int>
    let identity: DeviceIdentity
    let name: String
    @State private var failure: String?

    var body: some View {
        List {
            if let room = lobby.room {
                ForEach(lobby.players) { player in
                    RelayPlayerRow(player, in: room, localID: lobby.playerID,
                                   reconnecting: lobby.reconnecting.contains(player.id))
                }
                RelayLobbyControls(lobby) { failure = String(describing: $0) }
            } else if lobby.joining {
                ProgressView(lobby.status)
                if let code = lobby.verificationCode { RelayVerificationCode(code) }
            } else {
                RelayJoinView(.room) { url in
                    do { try lobby.join(url, identity: identity, name: name) }
                    catch { failure = String(describing: error) }
                }
            }
            if let failure { Text(failure) }
        }
    }
}
```

For a custom flow, show `RelayInvitationView(url)` when a link is published. Use `RelayJoinView(.sync) { url in … }` to receive a Sync link. The join view checks the route and hands off the URL after the camera closes. The core API validates the payload, expiration and peer identity. Treat invitations as secrets.

Include `NSCameraUsageDescription` in the host app for scanning. If camera access is unavailable, return to link entry. Use `cameraEnabled: false` for a paste-only view. Nearby connections also require `NSLocalNetworkUsageDescription` and `NSBonjourServices` with `_stitchrelay._tcp`. See the [Lab project](Examples/RelayDemo/RelayDemo.xcodeproj) for the app settings.

## Try StitchRelay Lab

Open [RelayDemo.xcodeproj](Examples/RelayDemo/RelayDemo.xcodeproj) in Xcode and run the iOS app on an iPhone simulator or device. No account or server is needed.

1. In **Local**, tap each seat to mark both players ready. Readiness is optional.
2. In **Demos**, play tic-tac-toe by alternating turns on one screen. Switch to dice, counter, chat or checklist to send actions as either player.
3. In **Local → Monitor**, add 500 ms of delay and enable **Drop next action**. Return to the board and tap an empty square twice, waiting for the delay between taps. The first attempt leaves the board unchanged. The second places the mark. Inspect the event log for both outcomes.
4. Disconnect in **Local** and reopen. The app creates a fresh room and temporary keys. Demo state and counters live in memory across room changes. Restart the app to clear them.

Each action travels through LocalRelay between two seats in the same process. The shared display updates after the receiving seat decrypts the action. Delivery time includes simulated delay and local processing. The monitor keeps 100 events and omits chat content. The separate **Pair** tab runs an independent two-device match. Monitor controls affect only the single-device demos.

Run `swift test` from the repository root to exercise the library and Lab model. The example model is a test dependency and is excluded from the StitchRelay library product.

## Persistent synchronization

Use **Sync** for a two-device saved game and checklist. **Pair** and **Lobby** still manage live games in memory. Sync uses its own invitation and never automatically imports another game.

1. Open Sync on two devices connected to the same local network. Host with **Create sync invitation**, then use **Scan sync invitation** on the other device. Share only with a trusted player. Both devices merge their entire saved collections.
2. Wait for **Up to date** and play a few moves. The host plays X. Both players must be caught up before entering a move.
3. Pause sync on one device. Add items on both devices, check an item, or swipe to delete it. Quit and relaunch the app, then open Sync again. The same device identity restores the pairing and the replicas reconcile automatically. No second scan is required.
4. Use **Simulate interruption** to drop the socket. **Unpair** forgets the connection on this device only. Both devices retain all previously shared data. Unpair on both to stop retries. Pairing with someone new shares the retained items and board with them.

### Using SyncedStore

Use one instance per file, on the main actor. Choose a stable Keychain service and an app-private writable file URL. Keep the same Codable and Sendable value schema on both peers.

```swift
let identity = try DeviceIdentity.persistent(service: "com.example.game")
let saves = try SyncedStore<String>(file: fileURL, identity: identity)
saves.resume() // Restores a saved pairing if present.
try saves.set("complete", forKey: "mission-1")
// First pairing only: call saves.invite() on one device, then display
// saves.invitation once published. Call saves.join(url) on the other.
// Both operations throw. Observe saves.state, saves.detail and saves.values.
```

A change is written atomically before publication. Each replica encrypts its file with a key derived from its own device identity. The file includes the key agreement context for restoring the channel. Losing the Keychain identity makes the file unreadable. Keep the file URL unique to that identity. A failed read or decryption throws without replacing the file.

On reconnect, both sides exchange their latest records one at a time, including deletions. A receiver acknowledges a change after saving it or determining that its own version wins. Each edit increments a logical clock beyond all revisions seen locally. The higher revision wins per key. Equal revisions favor deletion, then the lexicographically greater replica UUID. This order does not depend on device clocks. A later edit that has seen a deletion can restore that key. For independent edits, store each item under its own key. The demo saves the entire move history as one value.

This is for small data sets. Keys are 1–128 UTF-8 bytes, values at most 32 KiB of JSON. Writes rewrite the full encrypted snapshot, and deletion markers are retained. No remote server holds changes. Devices must eventually run together with local connectivity. The Sync tab creates a fresh authenticated stream after a loss and retries while active, independently of the 60-second live game window. It does not provide background execution, multi-party persistence or host migration.

## Automatic recovery

Keep both devices running the updated Lab on the same local network. Start a game, make a move, then tap **Simulate interruption** in Pair or on a Lobby guest. This closes the actual TCP socket while preserving the in-memory session. The devices reconnect without scanning or approving again.

- **Pair** keeps the board visible and pauses input on the reconnecting device. Check that the correct player can take the next turn.
- **Lobby** retains the player ID, readiness and current round. Other players see the interrupted seat. They can continue the round, but the host cannot start a new one while a seat is reconnecting.
- **Leave**, **Remove** and **Close room** end participation. A disconnected peer that cannot receive the leave notice may wait until its own deadline.

### Recovery contract

NearbyLink negotiates recovery during setup. Both peers must support it. A socket error or 12 seconds without traffic triggers rediscovery. Idle connections send heartbeats every four seconds. Retry delays start at one second and double up to four seconds between failed attempts. The overall recovery window is 60 seconds from detection. Reconnecting peers confirm fresh challenges and exchange receive positions before replaying missing messages in order.

Observe `link.isRecovering` or set `link.onRecoveryChange` before connecting. Keep the original events reader running. Successful recovery does not emit another initial connection event. Use `NearbyRoom.reconnecting` to show interrupted seat IDs. A failed recovery ends with a closed event. In a room, a lost guest then frees the seat and ends any active round.

Each link retains up to 64 unacknowledged outbound messages in memory, including messages sent during recovery. A full queue throws `LinkError.queueFull`. If the host cannot forward a room update, it closes the affected link. A receipt confirms acceptance into the remote transport stream only. The game still owns persistence and processing. Recovery cannot restore a terminated app, migrate a host, or guarantee delivery after the window expires.

## Multiplayer rooms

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

Every guest has an encrypted connection to the host. The host reads and forwards game messages in order to all participants, including the sender. The host assigns sender IDs from the connection. Player names are display labels and can repeat. A device identity can occupy only one seat. Messages are limited to 32 KiB of encoded JSON. Game rules and fair play remain the app’s responsibility. The sample uses client-generated rolls. Messages queued for a round that has already ended are ignored by the host.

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

## Local message format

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

Wait for automatic recovery first. If it expires, retry on the guest first, then the host. If initial setup fails, reset and create a fresh invitation. Retry keeps the pairing in memory and starts a fresh game. Resetting either app clears that pairing.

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

Trust depends on scanning the intended player's screen or using an authenticated channel for both links. Codes carry stable public keys. Avoid public posting. CryptoKit provides Curve25519 key agreement, HKDF-SHA256 and ChaChaPoly for directional payloads. Raw PairedChannel payloads have no replay tracking. There is no forward secrecy, application-level delivery receipt or durable peer roster. Do not use the prototype for sensitive data.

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

The listening device advertises a room UUID on the LAN. Both sides exchange encrypted challenges before accepting ordered payloads bound to that connection. Frames are limited to 64 KiB after encryption. A send queues data locally. An invalid frame or a full 128-event buffer closes the connection. The first inbound connection occupies the listener slot during negotiation, so another local client can interrupt setup. The recovery queue is temporary and intended for low-rate game events.

Run `STITCH_BONJOUR_TEST=1 swift test` to include Bonjour discovery, a full game, a rematch, repeated interruptions, queue limits, recovery expiry and disconnect checks on one Mac. Physical-device testing also exercises camera permissions, local network privacy and the Wi-Fi access point.

Use semantic version tags when publishing. Before 1.0, minor releases may change the API. Envelope versions evolve independently.
