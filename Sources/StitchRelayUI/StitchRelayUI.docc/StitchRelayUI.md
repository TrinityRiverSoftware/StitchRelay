# ``StitchRelayUI``

Present private invitations, accept links, and display multiplayer and synchronization state with SwiftUI.

## Overview

Import StitchRelay and StitchRelayUI. Keep your game state and session objects in your app. The views report decisions through closures and observe the state you provide.

For a one-scan match, show ``RelayInvitationView`` with the published URL on the host. Use ``RelayJoinView`` on the guest. Pass the resulting URL to the core join method and handle errors. The view checks the link route. Only the core pairing flow confirms the peer.

```swift
import Foundation
import SwiftUI
import StitchRelayUI

struct GuestEntry: View {
    let join: (URL) -> Void

    var body: some View {
        RelayJoinView(.pairing, onJoin: join)
    }
}
```

For a room or shared store select `.room` or `.sync`. A mutual-scan host expects `.reply`. Camera scanning is available on supported iOS devices with camera permission. Use paste entry on macOS, Catalyst or when camera access is unavailable. Never log scanned links.

## Topics

### Invitation display and input

- ``RelayQRCode``
- ``RelayInvitationView``
- ``RelayJoinView``
- ``RelayScannerView``
- ``InvitationKind``

### Admission and players

- ``RelayApprovalView``
- ``RelayVerificationCode``
- ``RelayPlayerRow``
- ``RelayLobbyControls``

### Connection feedback

- ``RelayStatusView``
- ``RelaySyncStatusView``
