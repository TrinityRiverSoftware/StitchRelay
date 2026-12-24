# ``StitchRelay``

Exchange typed messages with nearby Apple devices, host a multiplayer room or keep two small collections synchronized.

## Overview

Choose the smallest API that fits your app. Use ``LocalRelay`` for in-process tests. Use ``NearbyLink`` for a two-player session, ``NearbyRoom`` for a host and up to seven guests, or ``SyncedStore`` when edits must survive relaunches.

All nearby modes require local network access. No account or cloud service is involved. Treat invitations as private credentials. Keep the owner of a link, room or store alive until explicitly closing it.

## Topics

### Guides

- <doc:GettingStarted>
- <doc:Lifecycle>

### Nearby connections

- ``DeviceIdentity``
- ``HostInvitation``
- ``PairedChannel``
- ``PairingApproval``
- ``NearbyLink``
- ``PairingError``

### Multiplayer rooms

- ``NearbyRoom``
- ``RoomPlayer``
- ``Room``
- ``RoomError``

### Persistent synchronization

- ``SyncedStore``
- ``StoreError``

### Local simulation

- ``LocalRelay``
- ``RelayTransport``
- ``Message``
- ``Session``
- ``RelayError``
