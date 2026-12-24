# Connect two players

Publish a private invitation and consume messages from a nearby guest.

## Prepare the app

Use Swift 6 and target iOS 16 or macOS 13 or later. Include a local network usage description and list `_stitchrelay._tcp` in `NSBonjourServices`. Camera scanning also needs a camera usage description. Sandboxed Mac apps need appropriate incoming and outgoing network entitlements.

Pick the same Codable and Sendable message type on both devices. Own the link on the main actor. This example models one connection at a time.

```swift
import Foundation
import StitchRelay

@MainActor
final class Match {
    enum Move: Codable, Sendable { case play(Int) }
    let identity = DeviceIdentity()
    private var link: NearbyLink<Move>?

    func host() throws {
        let session = try NearbyLink<Move>.host(identity: identity)
        try session.listen()
        observe(session)
    }

    func join(_ url: URL) throws {
        let session = try NearbyLink<Move>.join(url, identity: identity)
        try session.connect()
        observe(session)
    }

    private func observe(_ session: NearbyLink<Move>) {
        link = session
        Task { [weak self] in
            for await event in session.events {
                guard let self, self.link === session else { return }
                switch event {
                case .listening:
                    // Display session.invitation privately.
                    break
                case .connected:
                    // Enable game input.
                    break
                case .received(let move):
                    // Validate the turn and apply the move.
                    print(move)
                case .closed:
                    self.link = nil
                }
            }
        }
    }

    func play(_ square: Int) throws {
        guard let link else { throw RelayError.disconnected }
        try link.send(.play(square))
    }

    func leave() {
        link?.close()
        link = nil
    }
}
```

On the host, show the URL only after the listening event. On the guest, pass the scanned URL to the join method. Wait for both connected events before playing. Use the optional StitchRelayUI product for the QR and scanner controls.

## Control admission

Automatic admission accepts the first eligible guest with the invitation. For manual approval, pass `.manual` when hosting. Install an approval callback before listening, compare the guest's code with the displayed host code, then call `decide(allow:)`. A rejected guest needs a new invitation.

For mutual scanning, create a host invitation with ``DeviceIdentity/invite(roomID:)``, have the guest respond, and accept the reply on the host. The guest listens and the host connects in this mode.

See <doc:Lifecycle> for interrupted connections and recovery.
